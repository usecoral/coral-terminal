import CoralParts
import SwiftUI

/// Coral's ask for a mod's offer, over the agent tab's message box (Figma I3.2 `1512:15679`, busy `1512:16162`, D4.1
/// folded `1513:16745`, the trust card's words for a community mod `1513:16264`). Everything it says is Coral's: the
/// mod gave fields, and the box shows the exact text that would be typed. Nothing goes until the person presses Tell
/// (or Return while the ask holds the keyboard), and neither arms for `armDelay` after it is first drawn, so a Return
/// meant for something else never answers it. Esc is Not now. The card rises 8 pt as it comes; with Reduce Motion
/// it fades.
struct ModSendAskView: View {
    let ask: ModSends.Ask
    let tab: TabItem
    let sends: ModSends
    let announce: (String) -> Void

    static let armDelay: TimeInterval = 0.8

    @State private var armed = false
    @State private var expanded = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var busy: Bool { tab.status == .working }
    private var agent: String { tab.agentName }
    private var senderName: String { ask.send.sender.name }

    /// Who the agent's maker is, for "Claude Code sends it to Anthropic".
    static func company(_ kind: AgentKind) -> (agent: String, company: String)? {
        switch kind {
        case .claudeCode: ("Claude Code", "Anthropic")
        case .codex: ("Codex", "OpenAI")
        case .copilot: ("Copilot", "GitHub")
        case .antigravity: ("Antigravity", "Google")
        // OpenCode and pi send to whichever provider the person set up.
        case .openCode, .pi, .shell: nil
        }
    }

    private var title: String {
        if ask.trust { return "Let \u{201C}\(ModConsentText.name(senderName))\u{201D} send to \(agent)?" }
        return busy ? "CI failed. Tell \(agent) when it stops?" : "CI failed. Tell \(agent)?"
    }

    /// "build-next / build failed at “Run tests” on b0c7d60, the PR's head": Coral's words around the mod's fields,
    /// each cleaned (`ModMarks.plain`).
    private var failedLine: String {
        let check = ModMarks.plain(ask.ci.check, limit: 80)
        let step = ask.ci.step.map { ModMarks.plain($0, limit: 60) }.flatMap { $0.isEmpty ? nil : $0 }
        let at = step.map { " at \u{201C}\($0)\u{201D}" } ?? ""
        return "\(check) failed\(at) on \(ask.ci.commit.prefix(7)), the PR's head"
    }

    private var lines: [String] { ask.send.text.components(separatedBy: "\n") }
    private var secrets: Int { ask.secrets }

    private var tellTitle: String {
        if ask.trust { return "Allow" }
        return busy ? "Tell when it stops" : "Tell \(agent)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .contentTransition(.opacity)
            if !ask.trust {
                HStack(spacing: 6) {
                    Icon(.cancelCircle, size: 13)
                        .foregroundStyle(Theme.failure)
                    Text(failedLine)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(2)
                }
                .accessibilityElement(children: .combine)
            }
            preview
            facts
            if ask.firstUse {
                HStack(spacing: 8) {
                    Icon(.informationCircle, size: 13)
                        .foregroundStyle(Theme.textSecondary)
                    Text("First time \(senderName) writes to \(agent). Later sends ask here too.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.textSecondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.overlay(0.05), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.08), lineWidth: 1))
            }
            buttons
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: AskStyle.maxWidth, alignment: .leading)
        .floatingCard(cornerRadius: 14, hairline: busy ? Theme.cardHairline : Theme.failure.opacity(0.35), shadowRadius: 10, shadowY: 4)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.return) {
            guard armed else { return .handled }
            tell()
            return .handled
        }
        .onKeyPress(.escape) {
            notNow()
            return .handled
        }
        .task(id: ask.id) {
            armed = false
            try? await Task.sleep(for: .seconds(Self.armDelay))
            withAnimation(Motion.hover) { armed = true }
        }
        .onAppear { announce("\(senderName) asks: \(title)") }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(senderName) asks: \(title)")
        .accessibilityAction(named: tellTitle) { if armed { tell() } }
        .accessibilityAction(named: ask.trust ? "Don't allow" : "Not now") { notNow() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            ModSendGlyph(sender: ask.send.sender, size: 15)
            Text(ask.send.sender.provenance == .bundled ? senderName : "\(senderName) · Community mod")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.textStrong)
            Spacer(minLength: 8)
            if !ask.trust {
                Button { TabMarks.shared.open(ask.tab, mod: ask.mod) } label: {
                    HStack(spacing: 4) {
                        Text("PR #\(ask.ci.pr)")
                        Icon(.arrowUpRight, size: 11)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(PressStyle())
                .tip("Open PR #\(ask.ci.pr) on GitHub")
                .accessibilityLabel("Open PR \(ask.ci.pr)")
            }
        }
    }

    /// The exact text, five lines folded or all of it scrolling past 240 pt; anything that would draw nothing shows
    /// as <U+XXXX>.
    private var preview: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(ask.trust ? "IT WILL SEND" : "What \(agent) will get")
                    .font(.system(size: ask.trust ? 11 : 12, weight: ask.trust ? .semibold : .medium))
                    .foregroundStyle(Theme.textSecondary)
                Text(ModSendWords.counts(lines: ask.send.lines, bytes: ask.send.bytes, hidden: ask.send.hidden))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textTertiary)
                Spacer(minLength: 8)
                Button {
                    withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : Motion.standard) { expanded.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text(expanded ? "Show less" : "Show all")
                        Icon(.unfoldMore, size: 11)
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Theme.overlay(0.07), in: .rect(cornerRadius: 6))
                }
                .buttonStyle(PressStyle())
                .accessibilityHint("Shows the exact text")
            }
            ScrollView {
                Text(AgentSendText.visible(expanded ? ask.send.text : lines.prefix(5).joined(separator: "\n")))
                    .font(TypeScale.mono(11.5))
                    .lineSpacing(4)
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .environment(\.layoutDirection, .leftToRight)
            }
            .frame(maxHeight: expanded ? 240 : nil)
            .fixedSize(horizontal: false, vertical: !expanded)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.sheetField, in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.06), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("The exact text")
    }

    @ViewBuilder private var facts: some View {
        let maker = Self.company(tab.kind)
        if ask.trust {
            VStack(alignment: .leading, spacing: 7) {
                Text("THEN")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                fact(.tick, "Typed when \(agent) is free, never mid-turn")
                fact(.tick, "Marked \u{201C}from \(senderName)\u{201D} in the tab")
                if let maker { fact(.arrowRight, "\(maker.agent) sends it to \(maker.company)") }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.overlay(0.04), in: .rect(cornerRadius: 8))
        } else if secrets > 0 || maker != nil {
            HStack(spacing: 16) {
                if secrets > 0 { fact(.shield, secrets == 1 ? "1 secret hidden" : "\(secrets) secrets hidden", tint: Theme.doneText) }
                if let maker { fact(.arrowRight, "\(maker.agent) sends it to \(maker.company)") }
            }
        }
    }

    private func fact(_ icon: HugeIcon, _ text: String, tint: Color = Theme.textSecondary) -> some View {
        HStack(spacing: 6) {
            Icon(icon, size: 12)
                .foregroundStyle(tint)
            Text(text)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var footnote: String {
        if ask.trust { return "Asks once for \(agent)." }
        if busy { return "\(agent) is working. Never typed mid-turn." }
        if !armed { return "Tell arms in a moment" }
        return "Asks once for this commit"
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            if ask.trust {
                CTButton("Don't allow", key: "esc", action: notNow)
                CTButton(tellTitle, key: "↵", style: .coral, action: { if armed { tell() } })
                    .opacity(armed ? 1 : 0.55)
            } else {
                CTButton(tellTitle, key: "↵", style: .primary, action: { if armed { tell() } })
                    .opacity(armed ? 1 : 0.55)
                CTButton("Not now", key: "esc", action: notNow)
                Menu {
                    Button("Copy the message") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(ask.send.text, forType: .string)
                    }
                    Divider()
                    Button("Never for this repo") { never() }
                    Text("Turn it back on in Settings \u{203A} Integrations")
                } label: {
                    Text("\u{22EF}")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 28, height: 24)
                        .background(Theme.overlay(0.06), in: .rect(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.hairline(0.08), lineWidth: 1))
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel("More")
            }
            Spacer(minLength: 8)
            Text(footnote)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .contentTransition(.opacity)
        }
        .animation(Motion.hover, value: armed)
    }

    private func tell() {
        sends.tell(ask.id)
        announce(busy ? "Sends to \(agent) when it stops" : "Sending to \(agent)")
    }

    private func notNow() {
        sends.notNow(ask.id)
        announce("Not sent")
    }

    private func never() {
        sends.never(ask.id)
        announce("\(senderName) won't ask in this project again")
    }
}

extension ModSendAskView {
    /// In: up from the box, as the waiting strip comes. Out: a fade and a 4 pt drop. With Reduce Motion, a cross-fade.
    static func transition(reduceMotion: Bool) -> AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(insertion: .opacity.combined(with: .offset(y: 8)).combined(with: .scale(scale: 0.98)),
                           removal: .opacity.combined(with: .offset(y: 4)))
    }
}
