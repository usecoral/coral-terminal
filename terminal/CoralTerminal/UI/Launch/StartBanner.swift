import SwiftUI

/// S5: the agent didn't start, above the tab's terminal. A banner block (`coral/banner`): an amber wash with its
/// dot, what happened in plain words, Dismiss (⌘.) and Try again (⌘R), both from anywhere in the tab. It never takes the keyboard on its
/// own: a failure can land seconds later, while the user types in the shell. Reached by Tab, Esc and ↵ work.
struct StartBanner: View {
    /// "Claude Code didn't start"
    let title: String
    /// `StartFailure.line(folderShown:)`
    let line: String
    let dismiss: () -> Void
    let tryAgain: () -> Void
    /// Says the banner to VoiceOver when it shows (`WorkspaceUI.announce`).
    let announce: (String) -> Void

    @FocusState private var focused: Bool

    var body: some View {
        BannerBlock(tint: Theme.needs, title: title, line: line, focus: $focused) {
            CTButton("Dismiss", key: "⌘.", action: dismiss)
                .accessibilityLabel("Dismiss")
            CTButton("Try again", key: "⌘R", style: .coral, action: tryAgain)
                .accessibilityLabel("Try again")
        }
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
        .onKeyPress(.return) {
            tryAgain()
            return .handled
        }
        .onAppear { announce("\(title). \(line)") }
    }
}
