import AppKit
import CoralParts
import Foundation
import Observation

/// Each project's permission switches (I2, Figma C2): the running agents' own, and the New agents default that
/// each agent Coral starts later copies. A change to a running agent's switch rewrites its rules file at once,
/// so its next tool call already sees it. Kept in Coral Terminal's own `permissions.json`.
///
/// What an agent gets is not the person's switches alone but every rule source merged (F.8, `RuleSources`): a
/// switch the company's profile turns off stays off, can't be flipped here, and every rules file and start holds
/// it.
@MainActor
@Observable
final class PermissionsStore {
    /// One running agent's switches.
    struct AgentEntry: Codable, Equatable {
        /// `AgentKind`'s raw value, so an unknown kind in the file is skipped, not fatal.
        var kind: String
        var rules: PermissionRules
        /// What the agent started with, when Coral started it: its own settings hide those for the whole run.
        var startRules: PermissionRules?
        /// The tools that got server flags at start (Codex and Copilot only flag the ones they have).
        var startServers: Set<String>?
        /// Whether the guard was attached at start. False: every change waits for the next start.
        var liveGuard: Bool?
    }

    /// One project's switches.
    struct ProjectEntry: Codable, Equatable {
        var newAgents = PermissionRules()
        var agents: [String: AgentEntry] = [:]
    }

    private struct FileContents: Codable {
        var version: Int
        var projects: [String: ProjectEntry]
    }

    /// By expanded, standardized project path.
    private var projects: [String: ProjectEntry] = [:]
    /// Nil: kept in memory only (the sample).
    @ObservationIgnored private let fileURL: URL?
    /// Nil: no rules files are written (the sample and tests).
    @ObservationIgnored private let agentGuard: AgentGuard?
    /// SW: the agents whose last start had a settings file of its own (`withWords`).
    @ObservationIgnored private var ownWordsAgents: Set<String> = []
    /// Reads the company's rules again; nil: they never change (tests).
    @ObservationIgnored private let readManaged: (@Sendable () -> ManagedRules)?
    @ObservationIgnored private var activeObserver: NSObjectProtocol?

    /// The company's rules (F.8), merged over every agent's switches.
    private(set) var managed: ManagedRules

    /// `fileURL` nil keeps everything in memory; `guard` nil writes no rules files. `managed` is read now and
    /// again each time the app becomes active (`reloadManaged`).
    init(fileURL: URL?, guard: AgentGuard?, managed: (@Sendable () -> ManagedRules)? = nil) {
        self.fileURL = fileURL
        agentGuard = `guard`
        readManaged = managed
        self.managed = managed?() ?? .none
        if let fileURL { projects = Self.load(fileURL) }
        if managed != nil {
            activeObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.reloadManaged() }
            }
        }
    }

    /// The app's store: `permissions.json` in Coral Terminal's folder, the default guard and the company's profile.
    static let app = PermissionsStore(fileURL: AgentGuard.appSupportFolder.appendingPathComponent("permissions.json"),
                                      guard: .default, managed: { ManagedRules.current() })

    /// The sample connections' store: in memory, no guard, so the sample's switches never reach a real file.
    /// Picked whenever the sample shows, however it was turned on (`store(sample:)`). It shows the company's
    /// rules too, so a sample managed file can be seen in the grid.
    static let sample = PermissionsStore(fileURL: nil, guard: nil, managed: { ManagedRules.current() })

    /// The store for what the window shows now: the sample's while the sample connections show.
    static func store(sample: Bool) -> PermissionsStore { sample ? .sample : .app }

    /// Why the last switch couldn't be saved, in plain words; nil once a change goes through.
    private(set) var lastWriteError: String?

    static let writeErrorText = "Couldn't save this switch. Coral Terminal couldn't write its rules file."

    /// The person's own switches for a column. What the agent gets is `effectiveRules`.
    func rules(_ column: PermissionColumn, project: String) -> PermissionRules {
        let entry = projects[Self.key(project)]
        switch column {
        case .newAgents: return entry?.newAgents ?? PermissionRules()
        // An agent the store doesn't know yet shows the New agents switches it gets on its first change.
        case .agent(let id): return entry?.agents[id]?.rules ?? entry?.newAgents ?? PermissionRules()
        }
    }

    /// Every source merged for a column: what the page shows and what the agent gets.
    func effectiveRules(_ column: PermissionColumn, project: String) -> EffectiveRules {
        RuleSources.merge(person: rules(column, project: project), managed: managed)
    }

    /// Turns one switch on or off. A switch a source the person can't change turned off (the company's) stays as
    /// it is, and nothing is saved. For a running agent its rules file is rewritten before this returns. An
    /// agent the project doesn't have yet starts from the New agents switches when `kind` is given (a tab
    /// Coral didn't start, until T2.4 starts every agent), and is ignored otherwise. When the rules file can't
    /// be written the switch stays as it was, nothing is saved, and `lastWriteError` says so.
    func set(_ target: PermissionTarget, on: Bool, column: PermissionColumn, project: String,
             kind: AgentKind? = nil) {
        guard effectiveRules(column, project: project).lockedBy(target) == nil else { return }
        let key = Self.key(project)
        var entry = projects[key] ?? ProjectEntry()
        switch column {
        case .newAgents:
            entry.newAgents.set(target, on: on)
        case .agent(let id):
            if entry.agents[id] == nil, let kind, AgentGuard.isValidAgentID(id) {
                entry.agents[id] = AgentEntry(kind: kind.rawValue, rules: entry.newAgents)
            }
            guard var agent = entry.agents[id] else { return }
            agent.rules.set(target, on: on)
            entry.agents[id] = agent
            if let kind = AgentKind(rawValue: agent.kind) {
                do {
                    try writeRules(id: id, kind: kind, rules: merged(agent.rules).rules,
                                   servers: agent.startServers ?? [])
                } catch {
                    lastWriteError = Self.writeErrorText
                    return
                }
            }
        }
        if lastWriteError != nil { lastWriteError = nil }
        guard entry != projects[key] else { return }
        projects[key] = entry
        save()
    }

    /// Registers an agent Coral is starting: a new one copies the project's New agents switches, one starting
    /// again (same id) keeps its own; its rules file is written, and the result says what to add to its start. Without a guard, or when the file can't be
    /// written, the agent still starts with what is off hidden, and changes apply from its next start.
    /// `words` (SW, docs/36 §6.2): a Claude start's working words. They go in a settings file of this start's own
    /// (`AgentGuard.writeAgentSettings`), the exact text of the shared file it would have used plus `spinnerVerbs`;
    /// the shared files never hold them. A file that can't be written means no words, never a start without the guard.
    func startAgent(id: String, kind: AgentKind, project: String, servers: Set<String>,
                    codexTrust: CodexHookTrust.Entry?, hooks: AgentHooks.Launch? = nil,
                    words: SpinnerSetting? = nil) -> PermissionLaunch {
        let key = Self.key(project)
        var entry = projects[key] ?? ProjectEntry()
        // The company's rules as they are now, not as they were when the app last became active.
        reloadManaged()
        let own = entry.agents[id]?.rules ?? entry.newAgents
        // The agent starts with every source merged; its entry keeps the person's own switches.
        let rules = merged(own).rules
        guard AgentGuard.isValidAgentID(id) else {
            return PermissionLaunch.withoutGuard(kind: kind, rules: rules, servers: servers).adding(hooks, kind: kind)
        }
        // An id belongs to one project.
        for other in projects.keys where other != key && projects[other]?.agents[id] != nil {
            projects[other]?.agents[id] = nil
        }
        var launch: PermissionLaunch
        if kind != .shell, let agentGuard, (try? agentGuard.install()) != nil,
           (try? agentGuard.writeRules(agentID: id, kind: kind, rules: rules, servers: servers)) != nil {
            launch = PermissionLaunch.make(kind: kind, agentID: id, rules: rules, guard: agentGuard,
                                           servers: servers, codexTrust: codexTrust)
        } else {
            launch = PermissionLaunch.withoutGuard(kind: kind, rules: rules, servers: servers)
        }
        launch = launch.adding(hooks, kind: kind)
        // No words and no file of its own from an earlier start: no file work at all (E).
        if kind == .claudeCode, let agentGuard, words != nil || ownWordsAgents.contains(id) {
            launch = Self.withWords(words, launch: launch, id: id, guard: agentGuard, hooks: hooks)
            if launch.ownWords { ownWordsAgents.insert(id) } else { ownWordsAgents.remove(id) }
        }
        entry.agents[id] = AgentEntry(kind: kind.rawValue, rules: own, startRules: rules, startServers: servers,
                                      liveGuard: kind == .shell ? nil : launch.liveGuard)
        projects[key] = entry
        save()
        return launch
    }

    /// The start with its own settings file holding `words`, when it has words and its `--settings` names one of
    /// Coral's two shared files; else the start as it is (an earlier start's own file of this agent removed).
    static func withWords(_ words: SpinnerSetting?, launch: PermissionLaunch, id: String, guard agentGuard: AgentGuard,
                          hooks: AgentHooks.Launch?) -> PermissionLaunch {
        agentGuard.removeAgentSettings(agentID: id)
        guard let words, let path = launch.settingsPath else { return launch }
        let base: String?
        if path == agentGuard.claudeSettingsURL.path {
            base = agentGuard.claudeSettingsText
        } else if let hooks, path == hooks.hooks.claudeSettingsURL.path {
            base = hooks.hooks.claudeSettingsText()
        } else if let hooks, path == hooks.hooks.claudeIslandSettingsURL.path {
            base = hooks.hooks.claudeSettingsText(includeCoralHook: false)
        } else {
            base = nil
        }
        guard let base, let url = try? agentGuard.writeAgentSettings(agentID: id, base: base, spinner: words) else { return launch }
        var with = launch
        with.arguments = PermissionLaunch.setting("--settings", to: url.path, in: launch.arguments)
        with.ownWords = true
        return with
    }

    /// What makes one agent's switch hold, as it is now.
    enum Enforcement: Equatable {
        /// The guard (or the agent's own settings) holds it: at once, as strong as `PermissionStrength.of` says.
        case live(PermissionStrength)
        /// It holds once Coral starts the agent again.
        case nextStart
        /// Nothing Coral has will ever hold it for this agent.
        case none
    }

    /// What holds this agent's switch. An agent Coral didn't start: a switch that is off holds from the start
    /// Coral gives it. Started without the guard: Codex's CLIs and the servers Codex got no flag for never hold,
    /// other changes since the start wait for the next one. With the guard: everything holds at once, except
    /// turning back on what the agent's own settings hid at start. A secret was taken out of the environment at
    /// start (every kind, Codex too), so it waits for the next start when it is on now but was off then, and
    /// without the guard any change waits. A shell: nothing holds. `kind` stands in for a tab the store doesn't
    /// know yet.
    func enforcement(_ target: PermissionTarget, agent id: String, project: String,
                     kind fallback: AgentKind? = nil) -> Enforcement {
        let entry = projects[Self.key(project)]
        let agent = entry?.agents[id]
        guard let kind = agent.flatMap({ AgentKind(rawValue: $0.kind) }) ?? fallback else { return .live(.strong) }
        if kind == .shell { return .none }
        // pi started without its guard (the guard's folder couldn't be written): no flag holds anything for it.
        if kind == .pi, agent?.liveGuard == false {
            if case .secret = target {} else { return .none }
        }
        let strength = PermissionStrength.of(target, kind: kind)
        let now = effectiveRules(.agent(id), project: project).allows(target)
        guard let agent, let startRules = agent.startRules else { return now ? .live(strength) : .nextStart }
        // Read as the guard reads it, names ignoring case, so a company's "supabase" matches the agent's "Supabase".
        let start = RuleSources.merge([RuleLayer(source: .coral, rules: startRules)])
        let servers = agent.startServers ?? []
        if case .secret = target {
            if agent.liveGuard == false { return now != start.allows(target) ? .nextStart : .live(strength) }
            return now && !start.allows(target) ? .nextStart : .live(strength)
        }
        if agent.liveGuard == false {
            switch (kind, target) {
            case (.codex, .cli): return .none
            case (.codex, .tool(let s)), (.codex, .action(let s, _)):
                if !PermissionLaunch.flagsServer(s, kind: .codex, servers: servers) { return .none }
            default: break
            }
            return now != start.allows(target) ? .nextStart : .live(strength)
        }
        guard now, !start.allows(target) else { return .live(strength) }
        switch (kind, target) {
        case (.codex, .cli): return .live(strength)
        case (_, .tool(let s)), (_, .action(let s, _)):
            return PermissionLaunch.flagsServer(s, kind: kind, servers: servers) ? .nextStart : .live(strength)
        default: return .nextStart
        }
    }

    /// Whether this agent's switch, as it is now, only takes effect when the agent starts again.
    func waitsForNextStart(_ target: PermissionTarget, agent id: String, project: String) -> Bool {
        enforcement(target, agent: id, project: project) == .nextStart
    }

    /// Whether Coral started this agent with its guard attached.
    func isGuarded(agent id: String, project: String) -> Bool {
        guard let agent = projects[Self.key(project)]?.agents[id] else { return false }
        return agent.startRules != nil && agent.liveGuard != false
    }

    /// The sample only: takes a tab as if Coral had started it with its guard and its switches as they are now,
    /// so the sample's labels read as Figma C2 has them. Nothing is written.
    func adoptForSample(id: String, kind: AgentKind, project: String, servers: Set<String>) {
        let key = Self.key(project)
        var entry = projects[key] ?? ProjectEntry()
        let rules = entry.agents[id]?.rules ?? entry.newAgents
        entry.agents[id] = AgentEntry(kind: kind.rawValue, rules: rules, startRules: merged(rules).rules,
                                      startServers: servers, liveGuard: kind == .shell ? nil : true)
        projects[key] = entry
        save()
    }

    /// Forgets an agent that ended: its switches and its guard folder.
    func endAgent(id: String) {
        var changed = false
        for key in projects.keys where projects[key]?.agents[id] != nil {
            projects[key]?.agents[id] = nil
            changed = true
        }
        // Its folder goes with its rules and its own settings file (SW).
        if AgentGuard.isValidAgentID(id) { try? agentGuard?.removeAgent(id) }
        ownWordsAgents.remove(id)
        if changed { save() }
    }

    func kind(ofAgent id: String) -> AgentKind? {
        for entry in projects.values {
            if let agent = entry.agents[id] { return AgentKind(rawValue: agent.kind) }
        }
        return nil
    }

    // MARK: Sources

    private func merged(_ person: PermissionRules) -> EffectiveRules {
        RuleSources.merge(person: person, managed: managed)
    }

    /// Whether no agent may start now: the company's rules, read again, are there but can't be read (F.8). A
    /// start right after this uses the rules just read.
    func refusesAgentStarts() -> Bool {
        reloadManaged()
        return managed == .unreadable
    }

    /// Reads the company's rules again. When they changed, every agent Coral started with its guard gets its rules
    /// file rewritten at once, so a company's change reaches running agents on their next call.
    func reloadManaged() {
        guard let readManaged else { return }
        let fresh = readManaged()
        guard fresh != managed || managedWritesPending else { return }
        managed = fresh
        // A file that couldn't be written is tried again on the next read, and the page says so meanwhile.
        managedWritesPending = false
        for entry in projects.values {
            for (id, agent) in entry.agents where agent.startRules != nil && agent.liveGuard != false {
                guard let kind = AgentKind(rawValue: agent.kind) else { continue }
                do {
                    try writeRules(id: id, kind: kind, rules: merged(agent.rules).rules,
                                   servers: agent.startServers ?? [])
                } catch {
                    managedWritesPending = true
                }
            }
        }
        lastWriteError = managedWritesPending ? Self.writeErrorText : nil
    }

    /// A running agent's rules file missed the company's last change.
    @ObservationIgnored private var managedWritesPending = false

    // MARK: Files

    /// Throws when the file can't be written; the last rules stay in place then.
    private func writeRules(id: String, kind: AgentKind, rules: PermissionRules, servers: Set<String>) throws {
        guard kind != .shell, let agentGuard else { return }
        try agentGuard.writeRules(agentID: id, kind: kind, rules: rules, servers: servers)
    }

    private func save() {
        guard let fileURL else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(FileContents(version: 1, projects: projects)) else { return }
        let folder = fileURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: folder.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
        }
        try? SecureFiles.writeAtomically(data, to: fileURL)
    }

    /// The saved projects. A file this version can't read is copied to `<name>.bad` and the store starts empty;
    /// the file itself is left until the first change.
    private static func load(_ url: URL) -> [String: ProjectEntry] {
        guard (try? SecureFiles.checkFile(url)) == true, let data = SecureFiles.read(url) else { return [:] }
        if let file = try? JSONDecoder().decode(FileContents.self, from: data), file.version == 1 {
            return file.projects
        }
        let bad = url.appendingPathExtension("bad")
        try? SecureFiles.writeAtomically(data, to: bad)
        return [:]
    }

    /// The path as the store keys it: `~` expanded, then standardized.
    static func key(_ project: String) -> String {
        (ConnectionsStore.expand(project) as NSString).standardizingPath
    }
}
