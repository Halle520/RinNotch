import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class ImageEditorPanel: NSPanel {
    private static let slot = EditorSlot<ImageEditorPanel>()

    static func open(_ clip: ClipImage) {
        guard let data = clip.pngData(), let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = Foreground.upright(source) else {
            NSSound.beep()
            return
        }
        let panel = ImageEditorPanel(contentRect: CGRect(x: 0, y: 0, width: 900, height: 620),
                                     styleMask: [.titled, .closable, .resizable],
                                     backing: .buffered, defer: false)
        panel.title = L("Sửa ảnh", "Edit Image") + " — Notcha"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.titlebarAppearsTransparent = true
        panel.backgroundColor = .black
        panel.contentView = NSHostingView(rootView: ImageEditor(original: image))
        panel.center()
        slot.replace(with: panel) { $0.close() }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    override func close() {
        super.close()
        Self.slot.closed(self)
    }
}

private enum MarkTool: String, CaseIterable {
    case keep = "paintbrush", erase = "eraser"
    case blur = "drop", text = "textformat", arrow = "arrow.up.right"
    case rectangle = "rectangle", ellipse = "circle", line = "line.diagonal"

    var name: String {
        switch self {
        case .keep: L("Giữ lại", "Keep")
        case .erase: L("Xóa", "Erase")
        case .blur: L("Làm mờ vùng", "Blur")
        case .text: L("Chữ", "Text")
        case .arrow: L("Mũi tên", "Arrow")
        case .rectangle: L("Hình chữ nhật", "Rectangle")
        case .ellipse: L("Hình tròn", "Ellipse")
        case .line: L("Đường thẳng", "Line")
        }
    }
}

private struct Mark {
    let tool: MarkTool
    let start, end: CGPoint
    let color: Color
    let text: String

    var filter: BlurFilter = .box
    var points: [CGPoint] = []
    var diameter: CGFloat = 0

    var region: BlurRegion {
        BlurRegion(filter: filter, shape: points.isEmpty ? .rectangle(rect) : .stroke(points, diameter: diameter))
    }

    var rect: CGRect {
        CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y).standardized
    }

    func draw(in context: inout GraphicsContext, size: CGSize) {
        let transform = CGAffineTransform(scaleX: size.width, y: size.height)
        let a = start.applying(transform), b = end.applying(transform)
        let box = rect.applying(transform)
        let width = max(size.width, size.height) / 300
        var path = Path()
        switch tool {
        case .keep, .erase: return
        case .blur:
            if let first = points.first {
                let d = diameter * max(size.width, size.height)
                path.move(to: first.applying(transform))
                for p in points { path.addLine(to: p.applying(transform)) }
                context.stroke(path, with: .color(.white.opacity(0.4)),
                               style: StrokeStyle(lineWidth: d, lineCap: .round, lineJoin: .round))
                return
            }
            context.stroke(Path(box), with: .color(.white), style: StrokeStyle(lineWidth: width, dash: [width * 2]))
            return
        case .text:
            context.draw(Text(text).font(.system(size: width * 9, weight: .bold)).foregroundColor(color),
                         at: a, anchor: .topLeading)
            return
        case .rectangle: path.addRect(box)
        case .ellipse: path.addEllipse(in: box)
        case .arrow, .line:
            path.move(to: a)
            path.addLine(to: b)
            if tool == .arrow {
                let angle = atan2(b.y - a.y, b.x - a.x)
                let length = min(width * 6, hypot(b.x - a.x, b.y - a.y) / 2)
                for theta in [angle - 0.5, angle + 0.5] {
                    path.move(to: b)
                    path.addLine(to: CGPoint(x: b.x - length * cos(theta), y: b.y - length * sin(theta)))
                }
            }
        }
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }
}

private struct ImageEditor: View {
    let original: CGImage
    private struct ImageSnapshot: Equatable {
        let effects: ImageEffects
        let automatic: CGImage?
        let strokes: [CutoutStroke]

        func render(original: CGImage, maxSide: CGFloat? = nil) -> CGImage? {
            guard let automatic else { return effects.render(original, maxSide: maxSide) }
            guard let image = CutoutStroke.composite(original: original, automatic: automatic,
                                                     strokes: strokes, maxSide: maxSide) else { return nil }
            if !strokes.isEmpty && effects == ImageEffects() { return image }
            return effects.render(image, maxSide: maxSide)
        }
    }
    @State private var preview: CGImage?
    @State private var previewBase: CGImage?
    private var cutout: CGImage? { history.current.cutout }
    @State private var detection: Foreground.Detection?
    @State private var selected = IndexSet()
    private enum RemovalResult {
        case detected(Foreground.Detection)
        case applied(CGImage)
    }
    @State private var request: UUID?
    @State private var removalError: String?
    private var base: CGImage { cutout ?? original }
    private var snapshot: ImageSnapshot {
        ImageSnapshot(effects: effects, automatic: cutout, strokes: history.current.strokes)
    }
    private struct PreviewRequest: Equatable {
        let document: ImageSnapshot
        let painting: Bool
    }
    @State private var viewport = EditorViewport()
    @State private var stroke: CutoutStroke?
    @State private var cursor: CGPoint?
    @State private var correctionSize = 0.04
    private var correcting: Bool { history.current.removed && (tool == .keep || tool == .erase) }
    private var imageSize: CGSize { CGSize(width: original.width, height: original.height) }
    private var longSide: CGFloat { max(imageSize.width, imageSize.height) }
    private var pixels: CGFloat { max(1, (correctionSize * longSide).rounded()) }
    @State private var tool = MarkTool.blur
    @State private var color = Color.red
    @State private var label = ""
    private struct Document {
        var marks = [Mark]()
        var filters = ImageEffects()
        var cutout: CGImage?
        var removed: Bool { cutout != nil }
        var strokes = [CutoutStroke]()
    }
    @State private var history = EditHistory(Document())
    @State private var blurFilter = BlurFilter.box
    @State private var brush = false
    @State private var diameter = 0.06
    @FocusState private var typing: Bool
    private var marks: [Mark] { history.current.marks }
    @State private var draft: Mark?
    @State private var failed = false
    @State private var copied = false
    @State private var exporting = false

    private var effects: ImageEffects {
        var value = history.current.filters
        value.regions = marks.filter { $0.tool == .blur }.map(\.region)
        return value
    }

    var body: some View {
        Group {
            if let detection {
                subjectPicker(detection)
            } else {
                editorControls
            }
        }
        .padding().frame(minWidth: 720, minHeight: 440)
        .background(.black)
        .environment(\.colorScheme, .dark)
        .task(id: request) { [token = request] in
            guard let token, token == request, !Task.isCancelled else { return }
            let job = Task.detached(priority: .userInitiated) { [original, detection, selected] in
                if let detection { return RemovalResult.applied(try detection.extract(selected)) }
                return RemovalResult.detected(try Foreground.detect(original))
            }
            let result = await withTaskCancellationHandler {
                await job.result
            } onCancel: { job.cancel() }
            guard !Task.isCancelled, request == token else { return }
            cancelRemoval()
            switch result {
            case .success(.detected(let result)):
                selected = result.instances.count == 1 ? result.instances : []
                detection = result
            case .success(.applied(let image)):
                setCutout(image)
            case .failure(Foreground.Failure.noSubject):
                removalError = L("Không tìm thấy chủ thể", "No subject found")
            case .failure:
                removalError = L("Không thể tách nền", "Couldn’t remove background")
            }
        }
        .onChange(of: history.current.removed) { _, removed in
            tool = removed ? .keep : .blur
        }
        .task(id: PreviewRequest(document: snapshot, painting: stroke != nil)) {
            let document = snapshot
            let painting = stroke != nil
            if !painting && !correcting { try? await Task.sleep(for: .milliseconds(80)) }
            // Sample the latest path after each frame. Cancelling on every mouse
            // move can starve the preview when filters take longer than one event.
            var last: CutoutStroke?
            repeat {
                guard !Task.isCancelled else { return }
                let current = stroke
                if painting && current == last {
                    try? await Task.sleep(for: .milliseconds(16))
                    continue
                }
                last = current
                let frame = ImageSnapshot(effects: document.effects, automatic: document.automatic,
                                          strokes: document.strokes + (current.map { [$0] } ?? []))
                let job = Task.detached(priority: .userInitiated) { [original] in
                    frame.render(original: original, maxSide: 1800)
                }
                let result = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
                guard !Task.isCancelled else { return }
                previewBase = frame.automatic
                preview = result
                failed = result == nil
            } while painting
        }
    }

    private var editorControls: some View {
        VStack(spacing: 12) {
            HStack {
                HStack(spacing: 3) {
                    ForEach(MarkTool.allCases.filter { $0 != .keep && $0 != .erase }, id: \.self) { mode in
                        Button { tool = mode } label: {
                            Image(systemName: mode.rawValue).frame(width: 20)
                        }
                        .help(mode.name).accessibilityLabel(mode.name)
                        .buttonStyle(.borderedProminent)
                        .tint(tool == mode ? Color.accentColor : .gray.opacity(0.4))
                    }
                }
                ColorPicker("", selection: $color, supportsOpacity: false).labelsHidden().disabled(tool == .blur || correcting)
                Spacer()
                Button(L("Hoàn tác", "Undo")) { cancelRemoval(); history.undo() }
                    .keyboardShortcut(typing ? nil : KeyboardShortcut("z"))
                    .disabled(!history.canUndo)
                Button(L("Làm lại", "Redo")) { cancelRemoval(); history.redo() }
                    .keyboardShortcut(typing ? nil : KeyboardShortcut("z", modifiers: [.command, .shift]))
                    .disabled(!history.canRedo)
                Button(L("Đặt lại", "Reset")) { cancelRemoval(); history.edit { $0 = Document() } }
            }
            if history.current.removed { correctionControls }
            if correcting {
                Text(tool == .keep
                     ? L("Tô để giữ chi tiết từ ảnh gốc", "Paint to recover details from the original")
                     : L("Tô để xóa thành vùng trong suốt", "Paint to erase to transparency"))
                    .foregroundStyle(.secondary)
            } else if tool == .text {
                TextField(L("Nhập chữ rồi bấm lên ảnh", "Enter text, then click the image"), text: $label).focused($typing)
            } else if tool == .blur {
                HStack(spacing: 12) {
                    Picker(L("Làm mờ", "Blur"), selection: $blurFilter) {
                        Text(L("Hộp", "Box")).tag(BlurFilter.box)
                        Text("Gaussian").tag(BlurFilter.gaussian)
                    }.pickerStyle(.segmented).fixedSize()
                    Picker(L("Vùng", "Area"), selection: $brush) {
                        Text(L("Chữ nhật", "Rectangle")).tag(false)
                        Text(L("Cọ", "Brush")).tag(true)
                    }.pickerStyle(.segmented).fixedSize()
                    if brush {
                        Slider(value: $diameter, in: 0.005...0.25) { Text(L("Cỡ cọ", "Size")) }
                            .frame(maxWidth: 180)
                    }
                }
            } else {
                Text(tool.name + " · " + L("Kéo trên ảnh", "Drag on the image")).foregroundStyle(.secondary)
            }
            editingCanvas
            HStack(spacing: 18) {
                slider(L("Độ bão hòa", "Saturation"), \.saturation, 0...2)
                slider(L("Sắc độ", "Hue"), \.hue, -Double.pi...Double.pi)
                slider(L("Tương phản", "Contrast"), \.contrast, 0...2)
                slider(L("Nhiễu hạt", "Grain"), \.grain, 0...1)
            }
            HStack {
                if exporting {
                    ProgressView().controlSize(.small)
                } else if request != nil {
                    ProgressView().controlSize(.small)
                    Button(L("Hủy", "Cancel"), action: cancelRemoval)
                } else {
                    Button {
                        removalError = nil
                        if cutout == nil { request = UUID() }
                        else { setCutout(nil) }
                    } label: {
                        Label(history.current.removed ? L("Khôi phục nền", "Restore Background") : L("Tách nền", "Remove Background"),
                              systemImage: "person.crop.rectangle")
                    }
                }
                if let removalError { Text(removalError).foregroundStyle(.orange) }
                else if failed { Text(L("Không thể xử lý ảnh", "Couldn’t process image")).foregroundStyle(.red) }
                if copied { Text(L("Đã chép", "Copied")).foregroundStyle(.secondary) }
                Spacer()
                Button(L("Lưu PNG…", "Save PNG…"), action: save).disabled(request != nil || exporting).keyboardShortcut("s")
                Button(L("Sao chép", "Copy"), action: copyImage).disabled(request != nil || exporting)
                    .keyboardShortcut(typing ? nil : KeyboardShortcut("c"))
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private func subjectPicker(_ detection: Foreground.Detection) -> some View {
        let overlay = detection.labels.highlight(selected)
        return VStack(spacing: 12) {
            Text(L("Bấm vào từng chủ thể để chọn hoặc bỏ chọn", "Click subjects to select or deselect them"))
                .font(.headline)
            canvas { context, rect in
                context.draw(Image(decorative: original, scale: 1), in: rect)
                if let overlay { context.draw(Image(decorative: overlay, scale: 1), in: rect) }
            } edit: { drag, ended, size in
                let a = drag.startLocation, b = drag.location
                guard ended, hypot(a.x - b.x, a.y - b.y) < 4, request == nil,
                      let id = detection.labels.subject(at: b, in: size) else { return }
                if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
            }
            HStack {
                Label(L("Đã chọn", "Selected") + " \(selected.count)/\(detection.instances.count)",
                      systemImage: "checkmark.circle.fill").foregroundStyle(.mint)
                Button(L("Chọn tất cả", "Select All")) { selected = detection.instances }
                    .disabled(request != nil || selected == detection.instances)
                Spacer()
                if request != nil { ProgressView().controlSize(.small) }
                Button(L("Hủy", "Cancel"), action: cancelRemoval).keyboardShortcut(.cancelAction)
                Button(L("Áp dụng", "Apply")) { request = UUID() }
                    .disabled(request != nil || selected.isEmpty).keyboardShortcut(.defaultAction)
            }
        }
    }

    private func cancelDrag() {
        stroke = nil
        draft = nil
    }

    private func canvas(draw: @escaping (inout GraphicsContext, CGRect) -> Void,
                        edit: @escaping (EditorInput.Drag, Bool, CGSize) -> Void) -> some View {
        GeometryReader { outer in
            let size = CGSize(width: outer.size.width, height: max(0, outer.size.height - 26))
            VStack(spacing: 6) {
                let layout = viewport.layout(size, imageSize)
                Canvas { context, _ in
                    context.clip(to: Path(layout.image))
                    draw(&context, layout.image)
                }
                .overlay {
                    EditorInput(layout: layout, navigate: { factor, point, delta in
                        viewport.navigate(in: size, source: imageSize, factor: factor, anchor: point, delta: delta)
                    }, hover: { cursor = $0 }, cancel: cancelDrag) { drag, ended in
                        edit(drag, ended, layout.image.size)
                    }
                }
                .onChange(of: size) { cancelDrag() }
                .onDisappear { cancelDrag(); cursor = nil }
                .frame(height: size.height).clipped().background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
                HStack {
                    Text(L("Chụm để thu phóng · Cuộn để di chuyển", "Pinch to zoom · Scroll to pan"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button { zoom(by: 1 / 1.25, size: size) } label: { Image(systemName: "minus.magnifyingglass") }
                        .help(L("Thu nhỏ", "Zoom Out")).keyboardShortcut("-")
                    Text("\(Int((viewport.zoom * 100).rounded()))%").monospacedDigit().frame(width: 52)
                    Button { zoom(by: 1.25, size: size) } label: { Image(systemName: "plus.magnifyingglass") }
                        .help(L("Phóng to", "Zoom In")).keyboardShortcut("=")
                    Button(L("Vừa khung", "Fit")) { cancelDrag(); viewport = EditorViewport() }
                        .keyboardShortcut("0")
                }.controlSize(.small).frame(height: 20)
            }
        }
    }

    private func zoom(by factor: CGFloat, size: CGSize) {
        cancelDrag()
        viewport.navigate(in: size, source: imageSize, factor: factor)
    }

    private var editingCanvas: some View {
        canvas { context, rect in
            if history.current.removed {
                let tile: CGFloat = 12
                let visible = context.clipBoundingRect
                var checks = Path()
                for row in Int(visible.minY / tile)...Int(visible.maxY / tile) {
                    for col in Int(visible.minX / tile)...Int(visible.maxX / tile) where (row + col).isMultiple(of: 2) {
                        checks.addRect(CGRect(x: CGFloat(col)*tile, y: CGFloat(row)*tile, width: tile, height: tile))
                    }
                }
                context.fill(checks, with: .color(.white.opacity(0.12)))
            }
            if correcting {
                context.opacity = 0.32
                context.draw(Image(decorative: original, scale: 1), in: rect)
                context.opacity = 1
            }
            let image = previewBase === cutout ? (preview ?? base) : base
            context.draw(Image(decorative: image, scale: 1), in: rect)
            var annotations = context
            annotations.translateBy(x: rect.minX, y: rect.minY)
            for mark in marks where mark.tool != .blur { mark.draw(in: &annotations, size: rect.size) }
            draft?.draw(in: &annotations, size: rect.size)
            if correcting || (tool == .blur && brush), let cursor, rect.contains(cursor) {
                let d = correcting ? pixels * rect.width / imageSize.width : diameter * max(rect.width, rect.height)
                let ring = Path(ellipseIn: CGRect(x: cursor.x - d/2, y: cursor.y - d/2, width: d, height: d))
                context.stroke(ring, with: .color(.black), lineWidth: 3)
                context.stroke(ring, with: .color(.white), lineWidth: 1)
                if correcting {
                    context.draw(Text(tool == .keep ? "+" : "−").bold().foregroundColor(.white), at: cursor)
                }
            }
        } edit: { drag, ended, size in
            if correcting { correction(drag, ended, size) }
            else { drawing(drag, ended, size) }
        }
    }

    private var correctionControls: some View {
        HStack {
            ForEach([MarkTool.keep, .erase], id: \.self) { mode in
                Button { tool = mode } label: { Label(mode.name, systemImage: mode.rawValue) }
                    .buttonStyle(.borderedProminent)
                    .tint(tool == mode ? Color.accentColor : .gray.opacity(0.4))
            }
            if correcting {
                Slider(value: $correctionSize, in: min(0.2, 1 / longSide)...0.3) {
                    Text(L("Cỡ cọ", "Size"))
                }.frame(maxWidth: 200)
                Text("\(Int(pixels)) px").monospacedDigit()
                Button(L("Xem trước", "Preview")) { tool = .blur }
            }
            Spacer()
            Button(L("Đặt lại cọ", "Reset Brushes")) {
                history.edit { $0.strokes.removeAll() }
            }.disabled(history.current.strokes.isEmpty)
        }
    }

    private func correction(_ drag: EditorInput.Drag, _ ended: Bool, _ size: CGSize) {
        func updated(_ drag: EditorInput.Drag, _ previous: CutoutStroke?) -> CutoutStroke {
            func pixel(_ location: CGPoint) -> CGPoint {
                let p = CutoutStroke.point(location, canvas: size, image: imageSize)
                return pixels == 1 ? CGPoint(x: floor(p.x) + 0.5, y: floor(p.y) + 0.5) : p
            }
            var value = previous ?? CutoutStroke(mode: tool == .keep ? .keep : .erase, diameter: pixels,
                points: [pixel(drag.startLocation)])
            let point = pixel(drag.location)
            if value.points.last != point { value.points.append(point) }
            return value
        }
        if !ended { stroke = updated(drag, stroke); return }
        let completed = updated(drag, stroke)
        stroke = nil
        history.groupChanges(false)
        history.edit { $0.strokes.append(completed) }
    }

    private func cancelRemoval() {
        detection = nil
        selected = []
        request = nil
        removalError = nil
    }

    private func setCutout(_ image: CGImage?) {
        history.groupChanges(false)
        history.edit {
            $0.cutout = image
            $0.strokes.removeAll()
        }
    }

    private func slider(_ name: String, _ key: WritableKeyPath<ImageEffects, Double>, _ range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading) {
            Text(name).font(.caption)
            Slider(value: Binding(
                get: { history.current.filters[keyPath: key] },
                set: { value in
                    guard history.current.filters[keyPath: key] != value else { return }
                    history.edit { $0.filters[keyPath: key] = value }
                }
            ), in: range, onEditingChanged: { history.groupChanges($0) }).accessibilityLabel(name)
        }
    }

    private func artwork(_ image: CGImage, draft: Mark? = nil, annotations: [Mark]? = nil) -> some View {
        let marks = annotations ?? self.marks
        return ZStack {
            Image(decorative: image, scale: 1).resizable()
            Canvas { context, size in
                for mark in marks where mark.tool != .blur { mark.draw(in: &context, size: size) }
                draft?.draw(in: &context, size: size)
            }
        }.clipped()
    }

    private func drawing(_ drag: EditorInput.Drag, _ ended: Bool, _ size: CGSize) {
        func unit(_ p: CGPoint) -> CGPoint {
            CGPoint(x: min(1, max(0, p.x / size.width)), y: min(1, max(0, p.y / size.height)))
        }
        func mark(_ drag: EditorInput.Drag, previous: Mark?) -> Mark {
            var result = Mark(tool: tool, start: unit(drag.startLocation), end: unit(drag.location), color: color, text: label)
            if tool == .blur {
                result.filter = blurFilter
                if brush {
                    result.diameter = diameter
                    result.points = previous?.points ?? [result.start]
                    result.points.append(result.end)
                }
            }
            return result
        }
        if !ended { draft = mark(drag, previous: draft); return }
        typing = false
        let m = mark(drag, previous: draft)
        draft = nil
        switch tool {
        case .blur where brush: break
        case .text: guard !label.isEmpty else { return }
        case .line, .arrow: guard m.start != m.end else { return }
        default: guard !m.rect.isEmpty else { return }
        }
        history.edit { $0.marks.append(m) }
    }

    // Snapshot the document before yielding. Only the SwiftUI overlay requires the main actor.
    private func export(to url: URL?) {
        guard !exporting, request == nil, detection == nil else { return }
        exporting = true
        removalError = nil
        let input = original
        let document = snapshot
        let overlay = marks.filter { $0.tool != .blur }
        Task { @MainActor in
            defer { exporting = false }
            guard let filtered = await Task.detached(priority: .userInitiated, operation: {
                document.render(original: input)
            }).value else { failed = true; return }
            let output: CGImage
            if overlay.isEmpty {
                output = filtered
            } else {
                let renderer = ImageRenderer(content: artwork(filtered, annotations: overlay)
                    .frame(width: CGFloat(input.width), height: CGFloat(input.height)))
                guard let rendered = renderer.cgImage else { failed = true; return }
                output = rendered
            }
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    guard let png = NSBitmapImageRep(cgImage: output).representation(using: .png, properties: [:])
                    else { throw CocoaError(.fileWriteUnknown) }
                    if let url { try png.write(to: url, options: .atomic) }
                    return png
                }.value
                failed = false
                if url == nil { putOnClipboard(data) }
            } catch { NSApp.presentError(error) }
        }
    }

    private func copyImage() { export(to: nil) }

    private func putOnClipboard(_ data: Data) {
        guard let image = ClipImage.make(data: data, persist: true),
              let watcher = ClipboardWatcher.shared else { failed = true; return }
        let item = ClipItem(kind: .image(image), sourceID: Bundle.main.bundleIdentifier, sourceName: "Notcha")
        watcher.reinsert(item)
        watcher.restore(item)
        failed = false
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Notcha.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        export(to: url)
    }
}
