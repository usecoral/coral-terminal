import SwiftUI

// Peek (K3+, herdr's `terminal.peek`; Figma K3+.3): another tab's terminal, looked at over the canvas without switching
// to it. Coral draws it, whoever opened it: a mod's press gets the same card with "Opened by <mod>", and the mod never
// sees what it shows. Text only, read twice a second from the tab's own terminal; it never takes the keys, so nothing
// typed lands in the peeked tab. ⌘↩ or Open switches to the tab; Esc, a click outside or the tab going closes it.

/// The card over the canvas, centered. A click outside it closes it.
struct PeekLayer: View {
    let ui: WorkspaceUI
    let actions: CoralActions
    let store: SurfaceStore

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let peek = ui.peek, let tab = actions.workspace.tabs.first(where: { $0.id == peek.tab }) {
                    // No dim: only the trust layer dims the window, so nothing a mod opens can pass for Coral's asks.
                    Color.clear
                        .contentShape(.rect)
                        .onTapGesture { ui.closePeek() }
                        .accessibilityHidden(true)
                        .transition(.opacity)
                    PeekCard(tab: tab, by: peek.by, project: actions.workspace.projects.first { $0.id == tab.projectID }?.name,
                             store: store, secretAsk: { actions.workspace.ask(for: tab.id)?.content.isSecret == true }) {
                        ui.closePeek()
                        actions.perform(.tabFocus(tab.id))
                    } close: {
                        ui.closePeek()
                    }
                    .frame(width: min(max(proxy.size.width * 0.6, 420), proxy.size.width - 48),
                           height: min(max(proxy.size.height * 0.6, 280), proxy.size.height - 96))
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        // Another tab or project opened (a click on a row, ⌃N): the peek was about what showed before.
        .onChange(of: actions.workspace.selectedTabID) { ui.closePeek() }
        .onChange(of: actions.workspace.selectedProjectID) { ui.closePeek() }
        // An agent's ask came in: a peek a mod opened gives way, so nothing covers where the person answers.
        .onChange(of: actions.workspace.totalNeedsCount) { old, new in
            if new > old, ui.peek?.by != nil { ui.closePeek() }
        }
        // The peeked tab closed: nothing is left to look at.
        .onChange(of: ui.peek.map { id in actions.workspace.tabs.contains { $0.id == id.tab } }) { _, there in
            if there == false { ui.closePeek() }
        }
    }
}

/// Coral's name row, the terminal's last lines, and Open.
struct PeekCard: View {
    let tab: TabItem
    let by: String?
    let project: String?
    let store: SurfaceStore
    /// Whether the tab's ask is a secret question right now.
    var secretAsk: () -> Bool = { false }
    let open: () -> Void
    let close: () -> Void

    /// The most lines it shows: the bottom of the screen, where the prompt and the newest output are.
    static let lines = 80

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if tab.isAgent {
                    AgentMark(kind: tab.kind, status: tab.status, background: tab.inBackground, size: 22)
                }
                Text(tab.isAgent ? tab.agentName : tab.title)
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                if let project {
                    Text(project)
                        .font(TypeScale.rowSubtitle)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if let by {
                    Text("Opened by \(by)")
                        .font(TypeScale.rowSubtitle)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
            Rectangle().fill(Theme.hairline(0.07)).frame(height: 1)
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                let shown = Self.text(of: tab.id, in: store, secretAsk: secretAsk)
                ScrollView {
                    Text(shown.text)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(shown.plain ? Theme.textSecondary : Theme.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.disabled)
                        .padding(14)
                }
                .defaultScrollAnchor(.bottom)
                .accessibilityLabel(shown.plain ? "Terminal text" : shown.text)
            }
            Rectangle().fill(Theme.hairline(0.07)).frame(height: 1)
            HStack(spacing: 12) {
                Text("esc closes")
                    .font(TypeScale.rowSubtitle)
                    .foregroundStyle(Theme.textTertiary)
                    .accessibilityHidden(true)
                Spacer(minLength: 8)
                Button(action: open) {
                    HStack(spacing: 6) {
                        Text("Open")
                        Keycap("⌘↩")
                    }
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Open \(tab.isAgent ? tab.agentName : tab.title)")
            }
            .padding(.horizontal, 16)
            .frame(height: 40)
        }
        .floatingCard(cornerRadius: 14, hairline: Theme.popoverHairline, shadow: Theme.popoverShadow, shadowRadius: 18,
                      shadowY: 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Peek at \(tab.isAgent ? tab.agentName : tab.title)")
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { close() }
    }

    /// What the card shows of the tab: its screen's last lines, or why it shows none. `plain`: it is the terminal's own
    /// text. Hidden as a mod's screen read is (Lane F): while a password is typed, or a secret ask is up.
    /// `secretAsk`: the tab's ask is a secret question now (`AskRequest.content.isSecret`). Hidden is checked again
    /// once the text is read, so a prompt that turned secure while it was read shows nothing of it.
    static func text(of tab: String, in store: SurfaceStore, secretAsk: () -> Bool = { false }) -> (text: String, plain: Bool) {
        let hidden = ("Hidden while a password is typed. Open the tab to see it.", false)
        guard let surface = store.existing(tab) else { return ("Not drawn yet. Open it to see it.", false) }
        func hides() -> Bool { surface.waitsForPassword || SecretAsks.shared.hides(tab) || secretAsk() }
        if hides() { return hidden }
        guard let text = surface.activeText() else { return ("Nothing to show yet", false) }
        if hides() { return hidden }
        return (lastLines(text, Self.lines), true)
    }

    /// The last `count` lines, trailing blank lines dropped (a screen is padded below its prompt).
    static func lastLines(_ text: String, _ count: Int) -> String {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        while let last = lines.last, last.allSatisfy(\.isWhitespace) { lines.removeLast() }
        return lines.suffix(count).joined(separator: "\n")
    }
}
