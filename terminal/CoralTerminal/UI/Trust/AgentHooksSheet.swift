import SwiftUI

/// T3.5: turning Coral's agent hooks on (`AgentHooks`), asked before anything is written (Figma "Hook consent ·
/// T3.5", A). Says what it does, what it changes (nothing in the agents' own settings but Antigravity's one entry), where it runs and what it may
/// answer, then Not now or Turn on (the default). The window's keys drive it, as they do the S6 sheet: ↵ presses the
/// button with the ring (Turn on when it opens), Esc is Not now, Tab and ⇧Tab move the ring
/// (`WorkspaceUI.hooksSheetFocus`).
struct AgentHooksSheet: View {
    let ui: WorkspaceUI
    let notNow: () -> Void
    let turnOn: () -> Void

    static let title = "Show what your agents are doing?"
    static let line = "Coral Terminal gives its hook to each agent it runs here, so tabs show working, done and needs "
        + "you, and asks come as cards."
    static let facts: [(label: String, value: String)] = [
        // Antigravity reads hooks only from its own file: one entry there, the rest of the file untouched.
        ("Changes", "Nothing in your agents\u{2019} settings, except one \u{201C}coral\u{201D} entry in Antigravity\u{2019}s hooks file"),
        ("Runs in", "Claude Code, Codex, Copilot and OpenCode in Coral Terminal tabs; Antigravity wherever it runs"),
        ("Answers", "An agent\u{2019}s ask only when you answer its card"),
    ]
    static let after = "Turn off any time in Settings \u{203A} Agents."

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Self.title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(Self.line)
                .font(TypeScale.body)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 7) {
                ForEach(Self.facts, id: \.label) { fact in
                    GridRow {
                        Text(fact.label)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.textTertiary)
                            .frame(width: 80, alignment: .leading)
                        Text(fact.value)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.overlay(0.035), in: .rect(cornerRadius: 9))
            .padding(.top, 4)
            Text(Self.after)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                SheetChoiceButton(title: "Not now", key: "esc", style: .plain,
                                  focused: ui.hooksSheetFocus == .notNow, action: notNow)
                SheetChoiceButton(title: "Turn on", key: "↵", style: .coral,
                                  focused: ui.hooksSheetFocus == .turnOn, action: turnOn)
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
        .accessibilityLabel(Self.title)
        .onAppear {
            ui.hooksSheetFocus = .turnOn
            ui.announce("\(Self.title) \(Self.line)")
        }
    }
}
