import SwiftUI
import AppKit

struct EditorViewport {
    static let maximum: CGFloat = 12
    private(set) var zoom: CGFloat = 1
    // Normalized image point at the viewport center, retained across layout changes.
    private var center = CGPoint(x: 0.5, y: 0.5)

    struct Layout {
        let bounds: CGRect
        let image: CGRect

        func local(_ point: CGPoint) -> CGPoint {
            CGPoint(x: point.x - image.minX, y: point.y - image.minY)
        }
    }

    func layout(_ size: CGSize, _ source: CGSize) -> Layout {
        let scale = max(0.000001, min(size.width / source.width, size.height / source.height)) * zoom
        let w = source.width * scale, h = source.height * scale
        func origin(_ span: CGFloat, _ length: CGFloat, _ fraction: CGFloat) -> CGFloat {
            if length <= span { return (span - length) / 2 }
            return min(0, max(span - length, span / 2 - length * fraction))
        }
        return Layout(bounds: CGRect(origin: .zero, size: size),
                      image: CGRect(x: origin(size.width, w, center.x), y: origin(size.height, h, center.y),
                                    width: w, height: h))
    }

    mutating func navigate(in size: CGSize, source: CGSize, factor: CGFloat = 1,
                           anchor: CGPoint? = nil, delta: CGSize = .zero) {
        let before = layout(size, source).image
        let p = anchor ?? CGPoint(x: size.width / 2, y: size.height / 2)
        let previous = zoom
        zoom = min(Self.maximum, max(1, zoom * factor))
        if zoom == 1 { self = Self(); return }
        let ratio = zoom / previous
        func fraction(_ span: CGFloat, _ start: CGFloat, _ length: CGFloat,
                      _ pivot: CGFloat, _ shift: CGFloat) -> CGFloat {
            let margin = min(0.5, span / (2 * length * ratio))
            let origin = pivot + (start - pivot) * ratio + shift
            return min(1 - margin, max(margin, (span / 2 - origin) / (length * ratio)))
        }
        center = CGPoint(x: fraction(size.width, before.minX, before.width, p.x, delta.width),
                         y: fraction(size.height, before.minY, before.height, p.y, delta.height))
    }
}

// Keep mouse and trackpad sequences in one responder. Navigation invalidates
// the entire current drag, including its eventual mouse-up.
struct EditorInput: NSViewRepresentable {
    struct Drag {
        let startLocation, location: CGPoint
    }
    let layout: EditorViewport.Layout
    let navigate: (CGFloat, CGPoint, CGSize) -> Void
    let hover: (CGPoint?) -> Void
    let cancel: () -> Void
    let edit: (Drag, Bool) -> Void

    func makeNSView(context: Context) -> Surface { Surface(self) }
    func updateNSView(_ view: Surface, context: Context) {
        if view.input.layout.image != layout.image { view.start = nil }
        view.input = self
    }

    final class Surface: NSView {
        var input: EditorInput
        var start: CGPoint?
        private var navigating = false
        override var isFlipped: Bool { true }

        init(_ input: EditorInput) {
            self.input = input
            super.init(frame: .zero)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect,
                .mouseMoved, .mouseEnteredAndExited], owner: self))
        }
        required init?(coder: NSCoder) { fatalError() }
        private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
        override func mouseEntered(with event: NSEvent) { input.hover(point(event)) }
        override func mouseMoved(with event: NSEvent) { input.hover(point(event)) }
        override func mouseExited(with event: NSEvent) { input.hover(nil) }
        override func mouseDown(with event: NSEvent) {
            let p = point(event)
            guard !navigating, input.layout.image.contains(p) else { return }
            start = input.layout.local(p)
            mouseDragged(with: event)
        }
        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            let p = point(event)
            input.hover(p)
            input.edit(Drag(startLocation: start, location: input.layout.local(p)), false)
        }
        override func mouseUp(with event: NSEvent) {
            guard let start else { return }
            self.start = nil
            input.edit(Drag(startLocation: start, location: input.layout.local(point(event))), true)
        }
        private func move(_ event: NSEvent, factor: CGFloat = 1, delta: CGSize = .zero) {
            start = nil
            input.cancel()
            navigating = !event.phase.intersection([.began, .changed, .stationary]).isEmpty
            let p = point(event)
            input.hover(p)
            input.navigate(factor, p, delta)
        }
        override func magnify(with event: NSEvent) { move(event, factor: 1 + event.magnification) }
        override func scrollWheel(with event: NSEvent) {
            if start != nil && !event.momentumPhase.isEmpty { return }
            let unit: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
            move(event, delta: CGSize(width: event.scrollingDeltaX * unit, height: event.scrollingDeltaY * unit))
        }
    }
}
