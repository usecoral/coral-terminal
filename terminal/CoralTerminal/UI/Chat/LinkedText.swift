import AppKit
import SwiftUI

/// Selectable text whose links show the hand under the pointer. SwiftUI gives all selectable text the text cursor,
/// links too. Pressing a link and selecting across it stay the text's own.
struct LinkedText: View {
    let text: AttributedString
    @Environment(\.chatStaticRender) private var isStatic

    init(_ text: AttributedString) { self.text = text }

    private struct Link: TextAttribute {}

    var body: some View {
        let hasLinks = !isStatic && text.runs.contains { $0.link != nil }
        (hasLinks ? Self.marked(text) : Text(text))
            .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                if hasLinks {
                    GeometryReader { geo in
                        LinkCursor(rects: layouts.flatMap { Self.rects($0, in: geo) })
                    }
                    .accessibilityHidden(true)
                }
            }
    }

    /// The same text, its links marked so their places can be found once it is laid out.
    private static func marked(_ text: AttributedString) -> Text {
        text.runs[\.link].reduce(Text(verbatim: "")) { out, run in
            let piece = Text(AttributedString(text[run.1]))
            return out + (run.0 == nil ? piece : piece.customAttribute(Link()))
        }
    }

    private static func rects(_ found: Text.LayoutKey.Value.Element, in geo: GeometryProxy) -> [CGRect] {
        let origin = geo[found.origin]
        return found.layout.flatMap { line in
            line.filter { $0[Link.self] != nil }.map { $0.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y) }
        }
    }
}

/// The hand over `rects`; the pointer's presses go through to the text under it.
struct LinkCursor: NSViewRepresentable {
    let rects: [CGRect]

    func makeNSView(context: Context) -> Area { Area() }
    func updateNSView(_ view: Area, context: Context) { view.rects = rects }

    final class Area: NSView {
        var rects: [CGRect] = []
        private(set) var over = false

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                                           owner: self))
        }

        override func mouseEntered(with event: NSEvent) { moved(event) }
        override func mouseMoved(with event: NSEvent) { moved(event) }
        override func cursorUpdate(with event: NSEvent) { moved(event) }
        override func mouseExited(with event: NSEvent) { leave(to: .arrow) }

        private func moved(_ event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            guard rects.contains(where: { $0.contains(point) }) else { return leave(to: .iBeam) }
            over = true
            NSCursor.pointingHand.set()
            // Again once the text under it has had the same event: it sets the text cursor.
            DispatchQueue.main.async { [weak self] in
                if self?.over == true { NSCursor.pointingHand.set() }
            }
        }

        /// Off the link: the hand goes, unless something else has set its own cursor already.
        private func leave(to cursor: NSCursor) {
            guard over else { return }
            over = false
            if NSCursor.current == .pointingHand { cursor.set() }
        }

        override func viewWillMove(toWindow window: NSWindow?) {
            super.viewWillMove(toWindow: window)
            if window == nil { leave(to: .arrow) }
        }
    }
}
