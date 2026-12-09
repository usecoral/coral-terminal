import AppKit
import SwiftUI

/// The lines between a layout's pieces that a person drags (P4.2 step L4, `docs/36` §10.10): one in the room between
/// two children of a row or a column (`LayoutFrames.handles`), over the pieces and under whatever opens from the bar.
/// Nothing shows in a build that places no views, nor over a layout that only shows behind the list.
struct LayoutLines: View {
    let frames: LayoutFrames
    let ui: WorkspaceUI
    /// The window's measures as the frames were solved with, and its size: what a drag is held by.
    let measures: LayoutFrames.Measures
    let size: CGSize

    var body: some View {
        ZStack(alignment: .topLeading) {
            if ui.layoutLinesDrag {
                ForEach(frames.handles) { handle in
                    LayoutLine(handle: handle,
                               moved: { ui.dragLayoutLine($0, by: $1, measures: measures, window: size) },
                               ended: { ui.endLayoutDrag() },
                               reset: { ui.resetLayoutLine(handle) },
                               step: { ui.nudgeLayoutLine(handle, by: $0, measures: measures, window: size) })
                        .frame(width: handle.rect.width, height: handle.rect.height)
                        .offset(x: handle.rect.minX, y: handle.rect.minY)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        #if DEBUG
        // For `-SampleLineDrag`: the lines as the window has them now.
        .onChange(of: frames.handles, initial: true) { _, handles in ui.sampleLines = (handles, measures, size) }
        #endif
    }
}

/// One line: drag it to size the two pieces beside it, as the gap between a tab's two sides moves (`SplitGap`). A
/// short bar shows on hover and while held, and a double-click puts back the sizes the layout's file says. VoiceOver
/// adjusts it in steps of 16 points, and so do the arrow keys once keyboard navigation has reached it (Full Keyboard
/// Access): a click never takes the keyboard from the terminal.
private struct LayoutLine: View {
    let handle: LayoutFrames.Handle
    /// The line as it was when the drag began, and how far the pointer has gone since.
    let moved: (LayoutFrames.Handle, CGFloat) -> Void
    let ended: () -> Void
    let reset: () -> Void
    let step: (CGFloat) -> Void

    @State private var hovering = false
    /// While it is held: the line as the drag began, with the two lengths it had then. A gesture's own state, so it
    /// is let go when the drag is cancelled as well as when it ends (the app left for another, an alert).
    @GestureState private var start: LayoutFrames.Handle?
    @State private var cursorPushed = false

    /// How far one press of VoiceOver's adjust moves it.
    static let stride: CGFloat = 16

    var body: some View {
        let held = start != nil
        Capsule()
            .fill(Theme.splitFocus)
            .frame(width: handle.across ? 3 : 36, height: handle.across ? 36 : 3)
            .opacity(hovering || held ? 1 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
            .animation(Motion.hover, value: hovering || held)
            .onHover { over in
                hovering = over
                if over { pushCursor() } else if !held { popCursor() }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .updating($start) { _, start, _ in
                        if start == nil { start = handle }
                    }
                    .onChanged { value in
                        moved(start ?? handle, handle.across ? value.translation.width : value.translation.height)
                    })
            // Ended or cancelled: where the line was left is kept either way.
            .onChange(of: held) { _, held in
                guard !held else { return }
                ended()
                if !hovering { popCursor() }
            }
            .simultaneousGesture(TapGesture(count: 2).onEnded { reset() })
            .onDisappear { popCursor() }
            .focusable(true, interactions: .activate)
            .onKeyPress(keys: handle.across ? [.leftArrow, .rightArrow] : [.upArrow, .downArrow]) { press in
                step(press.key == .leftArrow || press.key == .upArrow ? -Self.stride : Self.stride)
                return .handled
            }
            .accessibilityElement()
            .accessibilityLabel("Layout divider")
            .accessibilityValue("\(Int(handle.lengthBefore.rounded())) points \(handle.across ? "on the left" : "above")")
            .accessibilityHint("Double-click to put back the layout's own sizes")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: step(Self.stride)
                case .decrement: step(-Self.stride)
                @unknown default: break
                }
            }
    }

    private func pushCursor() {
        guard !cursorPushed else { return }
        (handle.across ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push()
        cursorPushed = true
    }

    private func popCursor() {
        guard cursorPushed else { return }
        NSCursor.pop()
        cursorPushed = false
    }
}
