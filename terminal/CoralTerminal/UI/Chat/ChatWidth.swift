import AppKit
import SwiftUI

/// How wide the conversation is, the same in every chat: Settings' number, or the one under the pointer while an
/// edge is dragged. A drag writes to Settings once, when it is let go.
@MainActor @Observable
final class ChatWidth {
    static let shared = ChatWidth()

    /// The message box and the cards over it reach this far past the column on each side.
    nonisolated static let overhang: CGFloat = 20
    /// A drag this close to the default lands on it.
    nonisolated static let snap: CGFloat = 8

    /// The width under the pointer, while an edge is held.
    private(set) var live: CGFloat?

    var column: CGFloat { live ?? CGFloat(TerminalSettings.shared.chatWidth) }
    /// The message box and the cards in its bar.
    var bar: CGFloat { column + Self.overhang * 2 }

    func drag(to width: CGFloat) {
        guard width != live else { return }
        if width == CGFloat(TerminalSettings.defaultChatWidth), live != nil {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        }
        live = width
    }

    func endDrag() {
        guard let live else { return }
        TerminalSettings.shared.chatWidth = Double(live)
        self.live = nil
    }

    /// The widest the column gets in a pane.
    nonisolated static func room(paneWidth: CGFloat) -> CGFloat {
        min(CGFloat(TerminalSettings.chatWidths.upperBound), paneWidth - ChatTranscript.margin * 2)
    }

    /// Whether a pane has room to change it at all.
    nonisolated static func adjusts(paneWidth: CGFloat) -> Bool {
        room(paneWidth: paneWidth) > CGFloat(TerminalSettings.chatWidths.lowerBound)
    }

    /// The column stays centered, so an edge moved `outward` widens it by twice that.
    nonisolated static func dragged(from start: CGFloat, outward: CGFloat, paneWidth: CGFloat) -> CGFloat {
        let low = CGFloat(TerminalSettings.chatWidths.lowerBound)
        let width = min(max(start + outward * 2, low), max(low, room(paneWidth: paneWidth))).rounded()
        let usual = CGFloat(TerminalSettings.defaultChatWidth)
        return abs(width - usual) <= snap && usual <= room(paneWidth: paneWidth) ? usual : width
    }
}

/// The place on screen a drag keeps: how far down which entry the top of the view was.
struct ChatHold: Equatable {
    static let markID = "chat-hold"

    let entry: String
    let fraction: CGFloat

    /// The entry at `top`, or the first one under it when `top` falls between two.
    static func at(_ top: CGFloat, in frames: [String: CGRect]) -> ChatHold? {
        guard let hit = frames.filter({ $0.value.maxY > top && $0.value.height > 0 })
            .min(by: { $0.value.minY < $1.value.minY }) else { return nil }
        return ChatHold(entry: hit.key, fraction: max(0, (top - hit.value.minY) / hit.value.height))
    }
}

/// Where each entry sits in the column. Not observed: it is only read as a drag starts.
@MainActor
final class ChatEntryFrames {
    var frames: [String: CGRect] = [:]
}

/// The point a `ChatHold` names, inside its entry, so it moves with the text as the entry wraps again.
struct ChatHoldMark: View {
    let fraction: CGFloat

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                Color.clear.frame(height: proxy.size.height * fraction)
                Color.clear.frame(height: 1).id(ChatHold.markID)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The conversation's two edges, in line with the message box's sides: a short bar shows on hover and while held.
/// Drag for the width, double-click for the default. VoiceOver adjusts it in steps of 40.
struct ChatWidthEdges: View {
    let paneWidth: CGFloat
    /// A drag is starting: note the place to keep.
    let began: () -> Void
    let ended: () -> Void

    static let hit: CGFloat = 8

    @State private var hovering: HorizontalEdge?
    @State private var held: HorizontalEdge?
    @State private var start: CGFloat?
    @State private var cursorPushed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var width: ChatWidth { .shared }
    private var column: CGFloat { ChatTranscript.columnWidth(paneWidth: paneWidth, wanted: width.column) }

    var body: some View {
        HStack(spacing: column + ChatWidth.overhang * 2 - Self.hit) {
            edge(.leading)
            edge(.trailing)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDisappear {
            if held != nil { finish() }
            setCursor(false)
        }
    }

    private func edge(_ side: HorizontalEdge) -> some View {
        let shown = held != nil || hovering != nil
        return Capsule()
            .fill(held == side ? Theme.coral : Theme.hairline(0.28))
            .frame(width: 4, height: 44)
            // Both show: they move together. The one under the pointer is the stronger.
            .opacity(!shown ? 0 : (held ?? hovering) == side ? 1 : 0.5)
            .scaleEffect(shown || reduceMotion ? 1 : 0.8)
            .animation(Motion.hover, value: hovering)
            .animation(Motion.hover, value: held)
            .frame(width: Self.hit)
            .frame(maxHeight: .infinity)
            .overlay {
                EdgeGrip(dragged: { drag(side, by: $0) }, ended: finish, doubleClicked: reset)
            }
            .onHover { over in
                if over { hovering = side } else if hovering == side { hovering = nil }
                setCursor(over || held != nil)
            }
            .tip("Drag to resize · double-click for the default width")
            .accessibilityElement()
            .accessibilityLabel("Chat width")
            .accessibilityValue("\(Int(column)) points")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: set(column + 40)
                case .decrement: set(column - 40)
                @unknown default: break
                }
            }
    }

    private func drag(_ side: HorizontalEdge, by moved: CGFloat) {
        let from = start ?? column
        if start == nil {
            start = from
            held = side
            began()
        }
        width.drag(to: ChatWidth.dragged(from: from, outward: side == .trailing ? moved : -moved, paneWidth: paneWidth))
        setCursor(true)
    }

    private func finish() {
        width.endDrag()
        start = nil
        held = nil
        ended()
        setCursor(hovering != nil)
    }

    private func reset() {
        withAnimation(reduceMotion ? nil : Motion.standard) {
            TerminalSettings.shared.chatWidth = TerminalSettings.defaultChatWidth
        }
    }

    private func set(_ wanted: CGFloat) {
        TerminalSettings.shared.chatWidth = Double(min(wanted, ChatWidth.room(paneWidth: paneWidth)))
    }

    private func setCursor(_ on: Bool) {
        guard on != cursorPushed else { return }
        if on { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        cursorPushed = on
    }
}

/// Hears an edge's drag and double-click straight from AppKit: SwiftUI's own drag over a scroll view moved nothing in
/// the tests on macOS 26, and did on 27.
private struct EdgeGrip: NSViewRepresentable {
    /// How far the pointer is from where it went down.
    let dragged: @MainActor (CGFloat) -> Void
    let ended: @MainActor () -> Void
    let doubleClicked: @MainActor () -> Void

    final class Grip: NSView {
        var grip: EdgeGrip?
        private var from: CGFloat?
        private var moved = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        /// Never moves the window instead.
        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                from = nil
                grip?.doubleClicked()
            } else {
                from = event.locationInWindow.x
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let from else { return }
            let by = event.locationInWindow.x - from
            guard moved || abs(by) >= 1 else { return }
            moved = true
            grip?.dragged(by)
        }

        override func mouseUp(with event: NSEvent) {
            from = nil
            guard moved else { return }
            moved = false
            grip?.ended()
        }
    }

    func makeNSView(context: Context) -> Grip { Grip() }
    func updateNSView(_ view: Grip, context: Context) { view.grip = self }
}
