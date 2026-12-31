// swiftc Sources/{EditorViewport,Foreground,ImageEffects}.swift Tests/EditorViewportTests.swift -o /tmp/viewport
import AppKit

@main
struct EditorViewportTests {
    final class Event: NSEvent {
        override var locationInWindow: CGPoint { CGPoint(x: 150, y: 125) }
        override var magnification: CGFloat { 1 }
        override var phase: NSEvent.Phase { [] }
        override var momentumPhase: NSEvent.Phase { [] }
        override var hasPreciseScrollingDeltas: Bool { true }
        override var scrollingDeltaX: CGFloat { -20.5 }
        override var scrollingDeltaY: CGFloat { 10 }
    }

    @MainActor static func main() throws {
        let size = CGSize(width: 400, height: 300)
        let source = CGSize(width: 1600, height: 800)
        var view = EditorViewport()
        func layout() -> EditorViewport.Layout { view.layout(size, source) }
        func pixel(_ p: CGPoint) -> CGPoint {
            CutoutStroke.point(layout().local(p), canvas: layout().image.size, image: source)
        }
        precondition(layout().image == CGRect(x: 0, y: 50, width: 400, height: 200))
        var edits = 0, commits = 0, cancellations = 0
        let input = EditorInput(layout: layout(), navigate: { factor, p, delta in
            view.navigate(in: size, source: source, factor: factor, anchor: p, delta: delta)
        }, hover: { _ in }, cancel: { cancellations += 1 }, edit: { _, ended in
            edits += 1
            if ended { commits += 1 }
        })
        let surface = EditorInput.Surface(input)
        surface.frame = layout().bounds
        let event = Event()
        let anchor = surface.convert(event.locationInWindow, from: nil)
        let before = pixel(anchor)
        surface.mouseDown(with: event)
        surface.magnify(with: event)
        surface.mouseUp(with: event)
        precondition(view.zoom == 2 && pixel(anchor) == before)
        surface.scrollWheel(with: event)
        precondition(edits == 1 && commits == 0 && cancellations == 2)
        let moved = CGPoint(x: anchor.x - 20.5, y: anchor.y + 10)
        precondition(pixel(moved) == before)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 16, 8, kCVPixelFormatType_OneComponent8, nil, &buffer)
        let mask = buffer!
        CVPixelBufferLockBaseAddress(mask, [])
        let bytes = CVPixelBufferGetBaseAddress(mask)!
        memset(bytes, 0, CVPixelBufferGetBytesPerRow(mask) * 8)
        bytes.storeBytes(of: UInt8(7), toByteOffset: Int(before.y / 100) * CVPixelBufferGetBytesPerRow(mask)
                         + Int(before.x / 100), as: UInt8.self)
        CVPixelBufferUnlockBaseAddress(mask, [])
        let labels = try Foreground.Labels(mask)
        precondition(labels.subject(at: layout().local(moved), in: layout().image.size) == 7)
        view.navigate(in: size, source: source, factor: 100, delta: CGSize(width: -1e6, height: 1e6))
        precondition(view.zoom == EditorViewport.maximum && layout().image.maxX == 400 && layout().image.minY == 0)
        view.navigate(in: size, source: source, factor: 0.01)
        precondition(view.zoom == 1 && layout().image == input.layout.image)
        view.navigate(in: size, source: source, factor: 1.25, delta: CGSize(width: 100, height: 100))
        precondition(layout().image.midY == 150 && layout().image.minX == 0)
        print("Pinch, pan, drag cancellation, correction coordinates, subject hit, limits and fit passed")
    }
}
