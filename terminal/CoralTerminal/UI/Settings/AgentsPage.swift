import AppKit
import SwiftUI

/// ST3 Agents: the agents Coral found on this Mac, how asks reach you, and a way to look again.
struct AgentsPage: View {
    var catalog = AgentCatalog.shared
    var updates = TerminalAgentUpdates.app
    @Bindable private var settings = TerminalSettings.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var refreshing = false
    /// Coral's agent hooks (T3.5), as the switch file says.
    @State private var hooksOn = AgentHooks.default.isOn
    /// Changing Coral by asking: the agents found here and what is in each one's skills folder now.
    @State private var skillPlaces: [AgentSkills.Place] = []
    @State private var skillStates: [AgentSkills.Agent: AgentSkills.State] = [:]

    /// The per-project yeses for agents starting agents (AS4), newest last, with Revoke.
    @State private var grants: [Grant] = []
    /// LP13: the projects whose agents may use the preview, with Stop allowing.
    @State private var previewGrants: [Grant] = []

    nonisolated static let grantsRow = "agents.startGrants"
    nonisolated static let previewGrantsRow = "agents.previewGrants"

    struct Grant: Identifiable, Equatable {
        let id: String
        let name: String
        let since: String
    }

    init() {}

    var body: some View {
        SettingsPageView(page: .agents) {
            SettingsBox {
                ForEach(InstalledAgents.kinds, id: \.self) { kind in
                    agentRow(kind)
                    if kind != InstalledAgents.kinds.last { SettingsDivider() }
                }
            }
            .animation(Motion.standard, value: catalog.installed)
            .animation(Motion.standard, value: catalog.hasLoaded)
            .animation(Motion.standard, value: updates.items)
            SettingsSection("Context") {
                SettingsMenuRow(id: TerminalSettings.Key.handOffAt, selection: settingsAnimated($settings.handOffAt, reduceMotion: reduceMotion)) {
                    ForEach(TerminalSettings.handOffMarks, id: \.self) { Text("\($0)%").tag($0) }
                    Divider()
                    Text("Off").tag(TerminalSettings.handOffOff)
                }
            }
            SettingsSection("Updates") {
                SettingsToggleRow(id: TerminalSettings.Key.agentUpdates,
                                  isOn: settingsAnimated($settings.agentUpdates, reduceMotion: reduceMotion))
            }
            SettingsSection("Agents starting agents") {
                SettingsToggleRow(id: TerminalSettings.Key.agentsStartAgents,
                                  isOn: settingsAnimated($settings.agentsStartAgents, reduceMotion: reduceMotion))
                SettingsDivider()
                SettingsRow(Self.grantsRow) {
                    if grants.isEmpty { trailingWord("None yet").transition(.opacity) }
                }
                if !grants.isEmpty {
                    ForEach(grants) { grant in
                        SettingsDivider()
                        SettingsRow(id: "\(Self.grantsRow).\(grant.id)", label: grant.name, detail: grant.since) {
                            CTButton("Revoke") { revoke(grant) }
                                .accessibilityLabel("Revoke for \(grant.name)")
                        }
                        .transition(.opacity)
                    }
                }
            }
            .animation(reduceMotion ? nil : Motion.standard, value: grants)
            SettingsSection("Agents in the preview") {
                SettingsRow(Self.previewGrantsRow) {
                    if previewGrants.isEmpty { trailingWord("None yet").transition(.opacity) }
                }
                ForEach(previewGrants) { grant in
                    SettingsDivider()
                    SettingsRow(id: "\(Self.previewGrantsRow).\(grant.id)", label: grant.name, detail: grant.since) {
                        CTButton("Stop allowing") {
                            PrivacyActions.revokePreview(project: grant.id, settings)
                            withAnimation(reduceMotion ? nil : Motion.standard) { loadGrants() }
                        }
                        .accessibilityLabel("Stop allowing for \(grant.name)")
                    }
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : Motion.standard, value: previewGrants)
            SettingsSection("Asks and answers") {
                SettingsToggleRow(id: "agents.hooks", isOn: hooksBinding)
                SettingsDivider()
                SettingsRow("agents.whenCoralOpen") { CoralIslandStatus() }
                SettingsDivider()
                SettingsRow("agents.ownSettings") { trailingWord("Always kept") }
            }
            if PartsManager.shared.isAvailable, !skillPlaces.isEmpty {
                SettingsSection("Changing Coral by asking") {
                    ForEach(skillPlaces) { place in
                        skillRow(place)
                        if place.agent != skillPlaces.last?.agent { SettingsDivider() }
                    }
                }
                .animation(Motion.standard, value: skillStates)
            }
            SettingsBox {
                SettingsRow("agents.refresh") {
                    CTButton(refreshing ? "Looking…" : "Refresh") { refresh() }
                        .disabled(refreshing)
                        .accessibilityLabel(refreshing ? "Looking for agents" : "Look for agents again")
                }
            }
        }
        .task {
            catalog.refresh()
            updates.check()
        }
        .onChange(of: settings.agentUpdates) { _, on in if on { updates.check() } }
        .onAppear {
            loadGrants()
            hooksOn = AgentHooks.default.isOn
            loadSkills()
        }
        // A window's sheet turned them on.
        .onReceive(NotificationCenter.default.publisher(for: AgentHooks.changed)) { _ in
            hooksOn = AgentHooks.default.isOn
        }
    }

    private func agentRow(_ kind: AgentKind) -> some View {
        let found = catalog.installed(kind)
        return SettingsRow(id: "agents.\(kind.rawValue)", label: kind.displayName, detail: detail(kind, found)) {
            AgentIcon(kind: kind, size: 24)
        } trailing: {
            if found != nil {
                HStack(spacing: 10) {
                    StatusWord(word: "Found", color: Theme.done)
                    updateTrailing(kind)
                }
                .transition(.opacity)
            } else if catalog.hasLoaded {
                CTButton("How to install") { NSWorkspace.shared.open(InstalledAgents.installURL(kind)) }
                    .accessibilityLabel("How to install \(kind.displayName)")
                    .transition(.opacity)
            }
        }
    }

    /// Update while a newer version is out (Figma UP4), how a run of it goes, or nothing.
    @ViewBuilder
    private func updateTrailing(_ kind: AgentKind) -> some View {
        if updates.enabled, let item = updates.item(kind) {
            switch item.phase {
            case nil:
                CTButton("Update") { updates.update([kind]) }
                    .disabled(updates.running)
                    .accessibilityLabel("Update \(kind.displayName) to \(item.latest)")
                    .transition(.opacity)
            case .waiting?, .updating?:
                ProgressView().controlSize(.small)
                    .accessibilityLabel("Updating \(kind.displayName)")
                    .transition(.opacity)
            case .updated?, .failed(.notYet)?:
                EmptyView()
            case .failed?:
                CTButton("Run in Terminal") { updates.runInTerminal(kind) }
                    .accessibilityLabel("Update \(kind.displayName) in a Terminal")
                    .transition(.opacity)
            }
        }
    }

    /// "2.1.311 · ~/.local/bin/claude", with "2.1.327 is out" while one is (Figma UP4), "Not found on this Mac", or
    /// "Looking…" before the first read ends.
    private func detail(_ kind: AgentKind, _ found: InstalledAgent?) -> String {
        if let found {
            let out = updates.enabled ? updates.item(kind).flatMap { item -> String? in
                switch item.phase {
                case nil: "\(item.latest) is out"
                case .waiting?, .updating?: "updating to \(item.latest)"
                case .updated(let version)?: "updated to \(version ?? item.latest)"
                case .failed(.notYet)?: "\(item.latest) isn't on Homebrew yet"
                case .failed(let failure)?: failure == .password ? "update needs your password" : "couldn't update"
                }
            } : nil
            return [found.version, out, Project.shownPath(found.executable.path)].compactMap { $0 }.joined(separator: " · ")
        }
        return catalog.hasLoaded ? "Not found on this Mac" : "Looking…"
    }

    /// Turning it on here is the person's own choice, with the row's line saying what it does; the window's sheet
    /// asks the same. Off removes only the switch.
    private var hooksBinding: Binding<Bool> {
        Binding(get: { hooksOn }, set: { on in
            guard (try? AgentHooks.default.setOn(on)) != nil else { return }
            withAnimation(Motion.standard) { hooksOn = on }
            NotificationCenter.default.post(name: AgentHooks.changed, object: nil)
            if on { Task { await AgentHooks.refreshForThisMac() } }
        })
    }

    // MARK: Changing Coral by asking

    /// A switch while the file is missing or Coral's own (on for current or older). The person's own file, or an
    /// unusual one, says so instead: Coral touches neither.
    private func skillRow(_ place: AgentSkills.Place) -> some View {
        SettingsRow(id: SettingsIndex.skillRowID(place.agent), label: place.agent.name, detail: place.shownPath) {
            switch skillStates[place.agent] ?? .missing {
            case .edited:
                StatusWord(word: "Yours, kept", color: Theme.textTertiary)
                    .transition(.opacity)
            case .unsafe:
                StatusWord(word: "Can't write here", color: Theme.needsText)
                    .transition(.opacity)
            case .missing, .current, .outdated:
                Toggle("", isOn: skillBinding(place))
                    .toggleStyle(.switch)
                    .tint(Theme.coral)
                    .labelsHidden()
                    .controlSize(.small)
                    .accessibilityLabel(place.agent.name)
                    .accessibilityHint("Each switch adds one file that tells that agent where Coral's guide is.")
                    .transition(.opacity)
            }
        }
    }

    /// Turning it on is the person's own choice, with the path in plain sight; off removes only Coral's own file.
    private func skillBinding(_ place: AgentSkills.Place) -> Binding<Bool> {
        Binding(get: {
            let state = skillStates[place.agent]
            return state == .current || state == .outdated
        }, set: { on in
            SkillOfferFlow.shared.turn(on, for: place)
            loadSkills()
        })
    }

    /// Reads every agent's skills folder again. Nothing at all in a build that doesn't run it.
    private func loadSkills() {
        let found = SkillOfferFlow.shared.states()
        withAnimation(reduceMotion ? nil : Motion.standard) {
            skillPlaces = found.map(\.place)
            skillStates = Dictionary(uniqueKeysWithValues: found.map { ($0.place.agent, $0.state) })
        }
    }

    // MARK: Agents starting agents

    /// The projects whose yes is kept, named as the database has them (a project removed since goes with its yes).
    private func loadGrants() {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        grants = settings.agentStartGrants().map { grant in
            Grant(id: grant.project, name: grant.name ?? "A project not in Coral now",
                  since: "Allowed " + formatter.string(from: grant.granted))
        }
        previewGrants = settings.previewGrants().map { grant in
            Grant(id: grant.project, name: grant.name ?? "A project not in Coral now",
                  since: "Allowed " + formatter.string(from: grant.granted))
        }
    }

    /// Takes the yes back: the next start there asks again.
    private func revoke(_ grant: Grant) {
        PrivacyActions.revokeAgentStarts(project: grant.id, settings)
        withAnimation(reduceMotion ? nil : Motion.standard) { loadGrants() }
    }

    private func trailingWord(_ word: String) -> some View {
        Text(word)
            .font(TypeScale.caption)
            .foregroundStyle(Theme.textSecondary)
    }

    private func refresh() {
        refreshing = true
        Task {
            await catalog.refreshNow()
            refreshing = false
        }
    }
}
