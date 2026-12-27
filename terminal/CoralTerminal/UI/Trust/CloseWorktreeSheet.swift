import SwiftUI

/// S6: closing a tab whose start made a worktree. Says what removing it would lose, then Cancel, Remove
/// worktree or Keep worktree (the default). The window's keys drive it: ↵ presses the button with the ring
/// (Keep when it opens), Esc cancels, Tab and ⇧Tab move the ring (`WorkspaceUI.closeSheetFocus`).
struct CloseWorktreeSheet: View {
    let ask: TabStarter.CloseAsk
    let ui: WorkspaceUI
    let cancel: () -> Void
    let remove: () -> Void
    let keep: () -> Void

    static let title = "Remove the worktree too?"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Self.title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Text(Self.body(ask))
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                if !ask.counted {
                    ProgressView()
                        .controlSize(.small)
                        .transition(.opacity)
                        .accessibilityLabel("Counting changes")
                }
            }
            .animation(Motion.standard, value: ask.counted)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                SheetChoiceButton(title: "Cancel", key: "esc", style: .plain,
                                  focused: ui.closeSheetFocus == .cancel, action: cancel)
                SheetChoiceButton(title: "Remove worktree", key: nil, style: .destructive,
                                  focused: ui.closeSheetFocus == .remove, action: remove)
                SheetChoiceButton(title: "Keep worktree", key: "↵", style: .coral,
                                  focused: ui.closeSheetFocus == .keep, action: keep)
            }
            .padding(.top, 10)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 20)
        .frame(width: 440, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 14).fill(Theme.card)
                .shadow(color: Theme.popoverShadow, radius: 18, y: 6)
        }
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel(Self.title)
        .onAppear {
            ui.closeSheetFocus = .keep
            ui.announce("\(Self.title) \(Self.body(ask))")
        }
    }

    /// What removing it would lose: "wt/search-p95 has 3 changes not committed. Removing it deletes them.",
    /// then the tabs that close with it.
    static func body(_ ask: TabStarter.CloseAsk) -> String {
        let branch = ask.worktree.branch
        let lost: String
        if let n = ask.uncommitted {
            lost = n == 0 ? "\(branch) has nothing left to commit."
                : "\(branch) has \(n) \(n == 1 ? "change" : "changes") not committed. Removing it deletes them."
        } else {
            // Counted, and git couldn't say: never as if there were nothing to lose.
            lost = ask.counted ? "\(branch) may have changes not committed. Removing it deletes them." : branch
        }
        guard let others = othersLine(ask) else { return lost }
        return lost + " " + others
    }

    /// "Terminal is open in it too, and closes with it." Several: "Terminal, Docs are open in it too, and close
    /// with it." Nil when no other tab is open in the worktree.
    static func othersLine(_ ask: TabStarter.CloseAsk) -> String? {
        let titles = ask.otherTitles
        guard !titles.isEmpty else { return nil }
        let one = titles.count == 1
        return "\(titles.joined(separator: ", ")) \(one ? "is" : "are") open in it too, and \(one ? "closes" : "close") with it."
    }
}

/// A sheet button with the keyboard ring the window's Tab moves: Cancel (a soft wash), Remove worktree (red
/// text), Keep worktree (coral). 13 medium, 30 tall, its key after the title. The trust layer's sheets share it.
struct SheetChoiceButton: View {
    enum Style { case plain, destructive, coral }

    let title: String
    let key: String?
    let style: Style
    let focused: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(textColor)
                if let key { Keycap(key, onCoral: style == .coral) }
            }
            .padding(.leading, 14)
            .padding(.trailing, key == nil ? 14 : 10)
            .frame(height: 30)
            .background(fill, in: .rect(cornerRadius: 8))
            .overlay {
                if style != .coral {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.1), lineWidth: 1)
                }
            }
            // The keyboard ring: outside the button, so it reads on the coral one too.
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Theme.coral, lineWidth: 2)
                    .padding(-3)
                    .opacity(focused ? 1 : 0)
            }
            .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(PressStyle())
        .fixedSize()
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .animation(Motion.hover, value: focused)
        .accessibilityLabel(title)
        .accessibilityAddTraits(focused ? .isSelected : [])
    }

    private var textColor: Color {
        switch style {
        case .plain: Theme.textPrimary
        case .destructive: Theme.diffRemoved
        case .coral: Theme.onCoral
        }
    }

    private var fill: Color {
        switch style {
        case .plain, .destructive: Theme.overlay(hovering ? 0.09 : 0.06)
        case .coral: Theme.coral.opacity(hovering ? 0.88 : 1)
        }
    }
}
