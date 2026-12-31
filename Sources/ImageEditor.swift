import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class ImageEditorPanel: NSPanel {
    private static let slot = EditorSlot<ImageEditorPanel>()

    static func open(_ clip: ClipImage) {
        guard let data = clip.pngData(), let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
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
    case blur = "drop", text = "textformat", arrow = "arrow.up.right"
    case rectangle = "rectangle", ellipse = "circle", line = "line.diagonal"

    var name: String {
        switch self {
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
    @State private var preview: CGImage?
    @State private var tool = MarkTool.blur
    @State private var color = Color.red
    @State private var label = ""
    private struct Document {
        var marks = [Mark]()
        var filters = ImageEffects()
    }
    @State private var history = EditHistory(Document())
    @State private var blurFilter = BlurFilter.box
    @State private var brush = false
    @State private var diameter = 0.06
    @FocusState private var typing: Bool
    private var marks: [Mark] { history.current.marks }
    @GestureState private var draft: Mark?
    @State private var failed = false
    @State private var copied = false

    private var effects: ImageEffects {
        var value = history.current.filters
        value.regions = marks.filter { $0.tool == .blur }.map(\.region)
        return value
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Picker("", selection: $tool) {
                    ForEach(MarkTool.allCases, id: \.self) { mode in
                        Image(systemName: mode.rawValue).help(mode.name).accessibilityLabel(mode.name).tag(mode)
                    }
                }.pickerStyle(.segmented).labelsHidden().frame(width: 300)
                ColorPicker("", selection: $color, supportsOpacity: false).labelsHidden().disabled(tool == .blur)
                Spacer()
                Button(L("Hoàn tác", "Undo")) { history.undo() }
                    .keyboardShortcut(typing ? nil : KeyboardShortcut("z"))
                    .disabled(!history.canUndo)
                Button(L("Làm lại", "Redo")) { history.redo() }
                    .keyboardShortcut(typing ? nil : KeyboardShortcut("z", modifiers: [.command, .shift]))
                    .disabled(!history.canRedo)
                Button(L("Đặt lại", "Reset")) { history.edit { $0 = Document() } }
            }
            if tool == .text {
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
            GeometryReader { geo in
                let scale = min(geo.size.width / CGFloat(original.width), geo.size.height / CGFloat(original.height))
                let size = CGSize(width: CGFloat(original.width) * scale, height: CGFloat(original.height) * scale)
                artwork(preview ?? original, draft: draft)
                    .frame(width: size.width, height: size.height)
                    .contentShape(Rectangle())
                    .gesture(drawing(size))
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
            }.background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
            HStack(spacing: 18) {
                slider(L("Độ bão hòa", "Saturation"), \.saturation, 0...2)
                slider(L("Sắc độ", "Hue"), \.hue, -Double.pi...Double.pi)
                slider(L("Tương phản", "Contrast"), \.contrast, 0...2)
                slider(L("Nhiễu hạt", "Grain"), \.grain, 0...1)
            }
            HStack {
                if failed { Text(L("Không thể xử lý ảnh", "Couldn’t process image")).foregroundStyle(.red) }
                if copied { Text(L("Đã chép", "Copied")).foregroundStyle(.secondary) }
                Spacer()
                Button(L("Lưu PNG…", "Save PNG…"), action: save).keyboardShortcut("s")
                Button(L("Sao chép", "Copy"), action: copyImage)
                    .keyboardShortcut(typing ? nil : KeyboardShortcut("c"))
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding().frame(minWidth: 720, minHeight: 440)
        .background(.black)
        .environment(\.colorScheme, .dark)
        .task(id: effects) {
            let snapshot = effects
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated) { [original] in
                snapshot.render(original, maxSide: 1800)
            }.value
            guard !Task.isCancelled else { return }
            preview = result
            failed = result == nil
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

    private func artwork(_ image: CGImage, draft: Mark? = nil) -> some View {
        ZStack {
            Image(decorative: image, scale: 1).resizable()
            Canvas { context, size in
                for mark in marks where mark.tool != .blur { mark.draw(in: &context, size: size) }
                draft?.draw(in: &context, size: size)
            }
        }.clipped()
    }

    private func drawing(_ size: CGSize) -> some Gesture {
        func unit(_ p: CGPoint) -> CGPoint {
            CGPoint(x: min(1, max(0, p.x / size.width)), y: min(1, max(0, p.y / size.height)))
        }
        func mark(_ drag: DragGesture.Value, previous: Mark?) -> Mark {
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
        return DragGesture(minimumDistance: 0)
            .updating($draft) { drag, state, _ in state = mark(drag, previous: state) }
            .onEnded { drag in
                typing = false
                let m = mark(drag, previous: draft)
                switch tool {
                case .blur where brush: break
                case .text: guard !label.isEmpty else { return }
                case .line, .arrow: guard m.start != m.end else { return }
                default: guard !m.rect.isEmpty else { return }
                }
                history.edit { $0.marks.append(m) }
            }
    }

    private func png() -> Data? {
        guard let filtered = effects.render(original) else { return nil }
        let renderer = ImageRenderer(content: artwork(filtered)
            .frame(width: CGFloat(original.width), height: CGFloat(original.height)))
        guard let output = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: output).representation(using: .png, properties: [:])
    }

    private func copyImage() {
        guard let data = png(), let image = ClipImage.make(data: data, persist: true),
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
        guard let data = png() else { failed = true; return }
        do { try data.write(to: url, options: .atomic); failed = false }
        catch { NSApp.presentError(error) }
    }
}
