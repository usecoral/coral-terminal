import SwiftUI

/// docs/42 item 1: a question about a worktree just made, while its start waits. "Copy your .env files?" (Ask each
/// time) offers Don't copy or Copy. "Run this repo's setup?" shows the exact command and offers Not now or Run it,
/// which answers only once the card has been up a moment (`WorkspaceUI.worktreeArm`): a command from a repo file never
/// runs on a key pressed before the person saw it. The window's keys drive it as S6's: ↵ presses the ringed button,
/// Esc is no, Tab and ⇧Tab move the ring (`WorkspaceUI.envSheetFocus`).
struct WorktreeAskSheet: View {
    let ask: TabStarter.WorktreeAsk
    let ui: WorkspaceUI
    let answer: (Bool) -> Void

    static let envTitle = "Copy your .env files?"
    static let setupTitle = "Run this repo's setup?"

    private var title: String { ask.isSetup ? Self.setupTitle : Self.envTitle }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Text(Self.body(ask))
                .font(TypeScale.body)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if case .setup(let found) = ask.kind {
                ScrollView {
                    Text(found.command)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.textPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(maxHeight: 220)
                .fixedSize(horizontal: false, vertical: true)
                .background(Theme.overlay(0.05), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.1), lineWidth: 1))
                .accessibilityLabel("Command: \(found.command)")
                if let more = Self.linesNote(found.command) {
                    Text(more)
                        .font(TypeScale.rowSubtitle)
                        .foregroundStyle(Theme.needsText)
                }
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                SheetChoiceButton(title: ask.isSetup ? "Not now" : "Don't copy", key: "esc", style: .plain,
                                  focused: ui.envSheetFocus == .skip) { answer(false) }
                SheetChoiceButton(title: ask.isSetup ? "Run it" : "Copy", key: "↵", style: .coral,
                                  focused: ui.envSheetFocus == .copy) { yes() }
                    .opacity(!ask.isSetup || ui.worktreeArm.armedShown ? 1 : 0.55)
            }
            .padding(.top, 10)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 20)
        .frame(width: 460, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 14).fill(Theme.card)
                .shadow(color: Theme.popoverShadow, radius: 18, y: 6)
        }
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel(title)
        .onAppear {
            ui.envSheetFocus = .copy
            // Each card arms anew, even when it takes the place of one still fading out.
            ui.worktreeArmFor = ask.id
            ui.worktreeArm.shown = true
            ui.worktreeArm.rearm()
            ui.announce("\(title) \(Self.body(ask))")
        }
        .onDisappear {
            guard ui.worktreeArmFor == ask.id else { return }
            ui.worktreeArmFor = nil
            ui.worktreeArm.shown = false
        }
    }

    private func yes() {
        if ask.isSetup, !ui.worktreeArm.canPress {
            ui.worktreeArm.rearm()
        } else {
            answer(true)
        }
    }

    /// "14 lines. Scroll to read them all." past the lines the box shows at once, so none hides below it.
    static func linesNote(_ command: String) -> String? {
        let lines = command.split(separator: "\n", omittingEmptySubsequences: false).count
        return lines > 12 ? "\(lines) lines. Scroll to read them all." : nil
    }

    /// Env: "Git leaves .env, site/.env out of wt/fix-login." Past 4 files: the first 3 and "2 more".
    /// Setup: "From conductor.json. It runs in wt/fix-login before the agent starts, and in later worktrees until the
    /// command changes."
    static func body(_ ask: TabStarter.WorktreeAsk) -> String {
        switch ask.kind {
        case .envFiles(let files):
            let shown = files.count > 4 ? Array(files.prefix(3)) + ["\(files.count - 3) more"] : files
            return "Git leaves \(shown.joined(separator: ", ")) out of \(ask.branch)."
        case .setup(let found):
            return "From \(found.source.rawValue). It runs in \(ask.branch) before the agent starts, "
                + "and in later worktrees until the command changes."
        }
    }
}
