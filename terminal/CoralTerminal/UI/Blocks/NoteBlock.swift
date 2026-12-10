import SwiftUI

/// `coral/note`: one quiet line: "Nothing needs you" in body text, or a small hint under a list ("↵ opens the first",
/// "3 blocks"). Taken from the needs-you menu's empty line and its hint.
struct NoteBlock: View {
    enum Style: Equatable, Sendable {
        /// Body text, secondary: what a list says when it is empty.
        case body
        /// Small, tertiary: a hint or a count.
        case small
    }

    let text: String
    var style: Style = .body
    /// A count: its digits roll when it changes (Reduce Motion: they swap); otherwise the words crossfade.
    var numeric = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(text)
            .font(style == .body ? TypeScale.body : TypeScale.small)
            .foregroundStyle(style == .body ? Theme.textSecondary : Theme.textTertiary)
            .contentTransition(numeric && !reduceMotion ? .numericText() : .opacity)
    }
}
