import AppKit
import CoralParts
import SwiftUI

/// Settings › Mods (Figma D3.1 and D3.5 the list, D3.2 and D3.6 one mod; H2b Your Coral): every mod the person added,
/// from their agent, by hand or from the gallery, each with its switch and its page; then History and the way back to
/// Coral's own. Only where Parts run. Coral's own mods aren't listed (decided 2026-11-14; GitHub is in Integrations).
struct ModsPage: View {
    nonisolated static let historyRow = "mods.history"
    nonisolated static let backRow = "mods.backToDefault"
    nonisolated static let listRow = "mods.list"

    @State private var entries: [ModEntry] = []
    @State private var loaded = false
    /// The mod whose page shows. Debug: `-CoralTerminalMod <id>` opens its page there, for captures.
    @State private var detail: String? = {
        #if DEBUG
        return LaunchArgument.string("CoralTerminalMod")
        #else
        return nil
        #endif
    }()
    @State private var version = 0
    /// Switches flipped here, shown at once until the list reads them back (no snap back while the scan runs).
    @State private var flipped: [String: Bool] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var manager: PartsManager { .shared }

    /// What changes the list: a load, a failure, a pause, a yes given or taken back.
    private var signature: [String] {
        manager.parts.map { "\($0.key):\($0.value.problem?.text ?? "")" }.sorted()
            + PartBroker.shared.paused.sorted() + ["\(PartBroker.shared.grantsVersion)", "\(version)"]
    }

    var body: some View {
        ZStack {
            if let id = detail, var entry = entries.first(where: { $0.id == id }) {
                let _ = flipped[id].map { entry.isOn = $0 }
                ModDetailPage(entry: entry, back: { go(nil) }, changed: { version += 1 }, flip: { on in
                    flipped[id] = on
                    ModSwitch.setOn(id, on)
                    version += 1
                }, removed: {
                    go(nil)
                    version += 1
                })
                .transition(push(front: true))
                .zIndex(1)
            } else {
                list
                    .transition(push(front: false))
            }
        }
        .clipped()
        .task(id: signature) {
            let fresh = await ModsList.entries(layout: YoursLayout.shared.shown)
            // A newer reload started meanwhile: its answer is the one to show.
            guard !Task.isCancelled else { return }
            entries = fresh
            flipped = [:]
            loaded = true
        }
        .onAppear {
            SettingsWindowController.shared.state.setGoBack(for: .mods) {
                guard detail != nil else { return false }
                go(nil)
                return true
            }
        }
        .onDisappear { SettingsWindowController.shared.state.clearGoBack(for: .mods) }
        .animation(.easeInOut(duration: 0.2), value: PartHistory.shared.baselines.running)
    }

    private func go(_ id: String?) {
        withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.9)) { detail = id }
    }

    private func push(front: Bool) -> AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(insertion: .move(edge: front ? .trailing : .leading).combined(with: .opacity),
                           removal: .move(edge: front ? .trailing : .leading).combined(with: .opacity))
    }

    private var list: some View {
        let window = Self.window
        return SettingsPageView(page: .mods) {
            if !PartHistory.shared.baselines.running {
                Text(HistoryPanelModel.offWords)
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textSecondary)
                    .transition(.opacity)
            } else {
                SettingsSection(loaded ? (entries.count == 1 ? "1 mod" : "\(entries.count) mods") : "Mods") {
                    if loaded, entries.isEmpty {
                        if HerdrBringIn.isBuilt {
                            // P8.8 (Figma D17.1c): the two ways to a first mod.
                            SettingsRow(id: Self.listRow, label: "No mods yet", detail: Self.emptyLine) {
                                HStack(spacing: 8) {
                                    CTButton("Make one…") { Self.makeOne() }
                                        .fixedSize()
                                    CTButton("Import…") { WorkspaceUI.openHerdrFromSettings() }
                                        .fixedSize()
                                }
                            }
                        } else {
                            SettingsRow(id: Self.listRow, label: "None yet", detail: "Ask your agent for one, or install one from the gallery.") {
                                EmptyView()
                            }
                        }
                    }
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { SettingsDivider() }
                        ModListRow(entry: flipped[entry.id].map { on in var shown = entry; shown.isOn = on; return shown } ?? entry,
                                   open: { go(entry.id) }, flip: { on in
                            flipped[entry.id] = on
                            ModSwitch.setOn(entry.id, on)
                            version += 1
                        })
                    }
                    // Under a list that has mods, the same two ways in as the empty one: importing a repo by its link
                    // (a Coral share or a herdr one) is never only for a first mod.
                    if loaded, !entries.isEmpty, HerdrBringIn.isBuilt {
                        SettingsDivider()
                        SettingsRow(id: Self.addRow, label: "Add a mod", detail: Self.addLine) {
                            HStack(spacing: 8) {
                                CTButton("Make one…") { Self.makeOne() }
                                    .fixedSize()
                                CTButton("Import…") { WorkspaceUI.openHerdrFromSettings() }
                                    .fixedSize()
                            }
                        }
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: entries)
                SettingsSection("Your Coral") {
                    SettingsRow(Self.historyRow) {
                        CTButton("Open…") { Self.openHistory() }
                            .disabled(window == nil)
                            .fixedSize()
                            .accessibilityLabel("Open History")
                    }
                    SettingsDivider()
                    Button { Self.backToDefault() } label: {
                        // No key cap: ⌃⌥⇧Esc is the window's way home, which is another action.
                        SettingsRow(Self.backRow) { EmptyView() }
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(SettingsIndex.row(Self.backRow)?.label ?? "Back to Coral's own")
                    .accessibilityHint(SettingsIndex.row(Self.backRow)?.detail ?? "")
                }
                .transition(.opacity)
            }
        }
    }

    /// The front workspace window, else any.
    static var window: WorkspaceWindowController? {
        WorkspaceWindowController.current ?? WorkspaceWindowController.all.first
    }

    static let emptyLine = "Ask your agent for one, or import one from GitHub or herdr."
    /// The row under a list that has mods.
    nonisolated static let addRow = "mods.add"
    static let addLine = "Ask your agent, or import one from a GitHub link."

    /// Make one…: Coral's request box over the front workspace window (`yours.ask`), which comes forward.
    static func makeOne() {
        guard let controller = window else { return }
        controller.window.makeKeyAndOrderFront(nil)
        controller.actions.perform(.yoursAsk)
    }

    /// History over the front workspace window, which comes forward.
    static func openHistory() {
        guard let controller = window else { return }
        controller.window.makeKeyAndOrderFront(nil)
        controller.actions.perform(.historyOpen)
    }

    /// Back to Coral's own (`PartHistory.backToDefault`), said in the window's toast.
    static func backToDefault() {
        let controller = window
        Task { @MainActor in
            let result = await PartHistory.shared.backToDefault()
            controller?.ui.sayHistory(result)
        }
    }
}

/// The tile: the mod's first letter on a faint square.
struct ModTile: View {
    let letter: String
    var size: CGFloat = 28

    var body: some View {
        Text(letter)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(Theme.textSecondary)
            .frame(width: size, height: size)
            .background(Theme.overlay(0.08), in: .rect(cornerRadius: size / 4))
            .accessibilityHidden(true)
    }
}

/// "Runs gh", "Internet" (amber: it reaches past this Mac), "Asks Claude" (amber, with the alert mark: the person's usage).
struct ModPowerTag: View {
    static let asksClaude = "Asks \(AgentAsk.agentName)"
    let words: String

    var body: some View {
        let loud = words == "Internet" || words == Self.asksClaude
        HStack(spacing: 3) {
            if words == Self.asksClaude { Icon(.alert, size: 10).accessibilityHidden(true) }
            Text(words)
        }
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(loud ? Theme.needsText : Theme.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(loud ? Theme.needs.opacity(0.14) : Theme.overlay(0.08), in: .rect(cornerRadius: 4))
            .lineLimit(1)
            .fixedSize()
    }
}

extension ModEntry.Tone {
    var color: Color {
        switch self {
        case .plain: Theme.textTertiary
        case .warning: Theme.needsText
        case .error: Theme.failure
        }
    }
}

/// SW2.3 (Figma `1825:3067`): a mod that changes Claude's working words shows one of them, as Claude's line would, and
/// one line of where its words stand, in place of its subtitle (an error or a pause still wins).
@MainActor
struct ModWordsLines: Equatable {
    enum Mark: Equatable { case none, alert, info }
    /// Cleaned words only (`ModSpinner.status`); Claude's own word when the mod's can't show.
    var word: String
    /// Coral when its words show; quiet when Claude shows its own.
    var live: Bool
    var line: String
    var tone: ModEntry.Tone
    var mark: Mark

    /// Claude's own word, shown when the mod's don't reach Claude.
    static let claudesOwn = "Dilly-dallying"
    static let ownWords = "\(AgentAsk.agentName) shows its own words"

    static func of(_ entry: ModEntry, spinner: ModSpinner? = .shared, consent: ModConsent = .shared, broker: PartBroker = .shared,
                   now: Date = Date()) -> ModWordsLines? {
        guard entry.state == nil, let manifest = entry.manifest, manifest.spinner != nil else { return nil }
        let status = spinner?.status(manifest)
        let word = status?.word ?? ModConsentText.preview(manifest)?.word
        guard entry.isOn else {
            return ModWordsLines(word: word ?? claudesOwn, live: false, line: "Off \u{00B7} " + ownWords, tone: .plain, mark: .none)
        }
        let allowed = broker.store.grantedProjects(mod: manifest.id).contains { broker.validGrant(manifest, project: $0) != nil }
        guard allowed else {
            // A mod with a view is asked where it shows, never at a Claude start (code review, 4).
            let line = !ModConsent.asksWhenAdded(manifest) ? "Asks where it shows"
                : consent.settledWhenAdded(manifest) ? "Not allowed \u{00B7} " + ownWords : "Waits for your yes"
            return ModWordsLines(word: word ?? claudesOwn, live: false, line: line, tone: .plain, mark: .none)
        }
        switch status?.state {
        case .refused?:
            return ModWordsLines(word: claudesOwn, live: false, line: "Your \(AgentAsk.agentName) version didn't take these words", tone: .plain, mark: .info)
        case .notClaudeCode?:
            return ModWordsLines(word: claudesOwn, live: false, line: "Works with Claude Code installed directly", tone: .plain, mark: .info)
        case .fresh?:
            return ModWordsLines(word: word ?? claudesOwn, live: word != nil, line: "Fresh words ready", tone: .plain, mark: .none)
        case .asks(let at)?:
            let when = at.map { "asked " + RecentlyClosed.ago($0, now: now) } ?? "not asked yet"
            return ModWordsLines(word: word ?? claudesOwn, live: word != nil, line: "Uses your \(AgentAsk.agentName) usage \u{00B7} " + when,
                                 tone: .warning, mark: .alert)
        case .file(let count)?:
            return ModWordsLines(word: word ?? claudesOwn, live: word != nil, line: (count == 1 ? "1 word" : "\(count) words") + " from its file",
                                 tone: .plain, mark: .none)
        case nil:
            return ModWordsLines(word: word ?? claudesOwn, live: word != nil, line: "On", tone: .plain, mark: .none)
        }
    }
}

/// One mod in the list (D3.1): tile, name and its line, badges, switch, and the way to its page.
private struct ModListRow: View {
    let entry: ModEntry
    let open: () -> Void
    let flip: (Bool) -> Void
    @State private var hovering = false

    var body: some View {
        let line = entry.subtitle
        let words = ModWordsLines.of(entry)
        HStack(spacing: 12) {
            ModTile(letter: entry.letter)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.name)
                    .font(TypeScale.body)
                    .foregroundStyle(entry.isOn ? Theme.textPrimary : Theme.textSecondary)
                if let words {
                    // Claude's line as it would read: the mark and the word, in monospace, one line.
                    Text("\u{273B} \(words.word)\u{2026}")
                        .font(TypeScale.mono(12))
                        .foregroundStyle(words.live ? Theme.coralText : Theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .contentTransition(.opacity)
                    HStack(spacing: 4) {
                        switch words.mark {
                        case .alert: Icon(.alert, size: 11).accessibilityHidden(true)
                        case .info: Icon(.informationCircle, size: 11).accessibilityHidden(true)
                        case .none: EmptyView()
                        }
                        Text(words.line).lineLimit(1).truncationMode(.tail)
                    }
                    .font(TypeScale.rowSubtitle)
                    .foregroundStyle(words.tone == .warning ? ModEntry.Tone.warning.color : Theme.textTertiary)
                    .contentTransition(.opacity)
                } else {
                    Text(line.words)
                        .font(TypeScale.rowSubtitle)
                        .foregroundStyle(line.tone.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .contentTransition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 4) {
                ForEach(entry.badges, id: \.self) { ModPowerTag(words: $0) }
            }
            Toggle("", isOn: Binding(get: { entry.isOn }, set: flip))
                .toggleStyle(.switch)
                .tint(Theme.coral)
                .labelsHidden()
                .controlSize(.small)
                .disabled(!PartsRunnerClient.isAvailable)
                .accessibilityLabel(entry.name)
            Icon(.arrowRight, size: 12)
                .foregroundStyle(Theme.textTertiary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.overlay(hovering ? 0.03 : 0))
        .contentShape(.rect)
        .onTapGesture(perform: open)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(words.map { "\(entry.name), \(AgentAsk.agentName) shows \($0.word), \($0.line)" } ?? "\(entry.name), \(line.words)")
        .accessibilityValue(entry.isOn ? "On" : "Off")
        .accessibilityAction(named: "Open \(entry.name)'s page", open)
        .accessibilityAction(named: entry.isOn ? "Turn off" : "Turn on") { flip(!entry.isOn) }
    }
}
