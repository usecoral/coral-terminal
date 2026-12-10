import CoralKit
import Foundation
import Observation

/// Newer versions of the agents' CLIs (Figma UP1–UP7): what npm says is out for each agent found on this Mac, how to
/// update it where it lives (the Island's commands, `AgentUpdates`), and the run of those commands, one at a time, in
/// the background. The top bar's Updates button and its card, and Settings › Agents, read this.
@MainActor
@Observable
final class TerminalAgentUpdates {
    /// How an update went.
    enum Phase: Equatable {
        /// In the queue behind another.
        case waiting
        case updating
        /// Done: the version now installed (nil when `--version` didn't say).
        case updated(String?)
        case failed(Failure)
    }

    enum Failure: Equatable {
        /// The command wanted a password or had no permission to write (a global npm needing sudo).
        case password
        /// Anything else: no network, a lock, a crash.
        case other
        /// It ran, but the install's own source doesn't have the new version yet (Homebrew lags npm).
        case notYet
    }

    /// One agent with a newer version out, or one whose update ran this time the card was open.
    struct Item: Identifiable, Equatable {
        let kind: AgentKind
        let installed: String
        let latest: String
        let command: String
        var phase: Phase?

        var id: AgentKind { kind }
        var package: String? { AgentUpdates.npmPackage(Self.coralKind(kind)) }

        /// The terminal's agent as CoralKit names it.
        static func coralKind(_ kind: AgentKind) -> CoralKit.AgentKind { CoralKit.AgentKind(rawValue: kind.rawValue) ?? .unknown }
    }

    /// What npm last said is out, by package.
    private(set) var latest: [String: String]
    /// How each found agent updates, by kind; missing when Coral can't update that install (bun, Volta, a copy).
    private(set) var commands: [AgentKind: String] = [:]
    /// Versions the person skipped, by package: that version stays hidden, the next one shows.
    private(set) var skipped: [String: String]
    /// The run of updates this time: each agent's phase, kept until the card closes after the run ends.
    private(set) var phases: [AgentKind: Phase] = [:]
    /// The order rows are shown in while a run lasts, so a finished row doesn't jump.
    private(set) var runOrder: [AgentKind] = []
    /// The sample: invented versions, and updates that only pretend.
    let isSample: Bool

    /// Opens a Home Terminal with a command, titled; `run`: it runs at once, else it waits at the prompt. Each window
    /// adds its own (`addOpener`); the newest still open is used.
    typealias Opener = (_ command: String, _ title: String, _ run: Bool) -> Bool
    @ObservationIgnored private var openers: [(owner: () -> AnyObject?, open: Opener)] = []

    func addOpener(_ owner: AnyObject, _ open: @escaping Opener) {
        openers.removeAll { $0.owner() == nil }
        openers.append(({ [weak owner] in owner }, open))
    }

    @ObservationIgnored private let catalog: AgentCatalog
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let fetch: @Sendable (URL) async -> Data?
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var queue: [AgentKind] = []
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var cardShown = false
    @ObservationIgnored private var sampleItems: [Item] = []
    /// Update commands by executable path: an install's command is worked out once (it may ask npm for its prefix).
    @ObservationIgnored private var commandCache: [String: String?] = [:]

    static let latestKey = "CoralTerminalAgentLatest"
    static let latestAtKey = "CoralTerminalAgentLatestAt"
    static let skippedKey = "CoralTerminalAgentSkipped"
    /// npm is asked at most once a day; the agents' own versions are read again every hour, and on every look.
    static let latestTTL: TimeInterval = 24 * 3600
    static let lookEvery: TimeInterval = 3600
    /// An update gets this long before it is stopped.
    static let runTimeout: Duration = .seconds(600)

    init(catalog: AgentCatalog, defaults: UserDefaults = .standard, isSample: Bool = false,
         fetch: @escaping @Sendable (URL) async -> Data? = TerminalAgentUpdates.urlSessionFetch) {
        self.catalog = catalog
        self.defaults = defaults
        self.isSample = isSample
        self.fetch = fetch
        latest = defaults.dictionary(forKey: Self.latestKey) as? [String: String] ?? [:]
        skipped = defaults.dictionary(forKey: Self.skippedKey) as? [String: String] ?? [:]
    }

    /// The app's, shared by every window and Settings. In Debug `-SampleUpdates NAME` shows the Figma states.
    static let app: TerminalAgentUpdates = {
        #if DEBUG
        if let name = LaunchArgument.string("SampleUpdates"), let sample = SampleUpdates(rawValue: name) {
            return sample.make()
        }
        #endif
        return TerminalAgentUpdates(catalog: .shared)
    }()

    // MARK: Reading

    /// Settings › Agents › Show agent updates.
    var enabled: Bool { TerminalSettings.shared.agentUpdates }

    /// Every agent behind, plus every agent in this run, in a steady order.
    var items: [Item] {
        if isSample { return sampleItems }
        var out: [Item] = []
        for kind in InstalledAgents.kinds {
            guard let agent = catalog.installed(kind), let installed = agent.version,
                  let package = AgentUpdates.npmPackage(Item.coralKind(kind)), let command = commands[kind] else { continue }
            let phase = phases[kind]
            guard let newest = latest[package] else { continue }
            let behind = AgentUpdates.isNewer(newest, than: installed) && skipped[package] != newest
            if behind || phase != nil {
                out.append(Item(kind: kind, installed: installed, latest: newest, command: command, phase: phase))
            }
        }
        guard !runOrder.isEmpty else { return out }
        return out.sorted { (runOrder.firstIndex(of: $0.kind) ?? .max, $0.kind.order) < (runOrder.firstIndex(of: $1.kind) ?? .max, $1.kind.order) }
    }

    /// Rows still to do: not updated yet (failed ones count, they still need doing; one not out on its source yet
    /// doesn't, there is nothing to do).
    var pending: [Item] {
        items.filter {
            switch $0.phase {
            case .updated?, .failed(.notYet)?: false
            default: true
            }
        }
    }

    /// An update is running or waiting.
    var running: Bool { items.contains { $0.phase == .updating || $0.phase == .waiting } }

    /// Update all is offered (its button, and ↵ on the card): nothing runs and a run hasn't left a single row to finish.
    var offersUpdateAll: Bool {
        let rows = pending
        guard !running, !rows.isEmpty else { return false }
        return !items.contains { $0.phase != nil } || rows.count > 1
    }

    /// "2 of 3" while a run lasts: the one running, of the rows in this run.
    var progress: (current: Int, total: Int)? {
        guard running else { return nil }
        let run = items.filter { $0.phase != nil }
        let finished = run.filter { $0.phase != .waiting && $0.phase != .updating }.count
        return (min(finished + 1, run.count), run.count)
    }

    /// The bar shows its button.
    var showsButton: Bool { enabled && (!pending.isEmpty || running) }

    /// What's out for `kind`, when it's behind and Coral can update it (Settings › Agents' row).
    func item(_ kind: AgentKind) -> Item? { items.first { $0.kind == kind } }

    // MARK: Looking

    /// At launch: a first look once the agents are found, then every hour while the app runs.
    func start() {
        guard !isSample, timer == nil, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.lookEvery, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        Task {
            // The window and its agents come first.
            try? await Task.sleep(for: .seconds(8))
            check()
        }
    }

    /// Reads which agents are here and how each updates, and asks npm what's out when the last answer is a day old
    /// (`force`: now). Off in Settings: nothing is asked.
    func check(force: Bool = false) {
        guard !isSample, enabled, checkTask == nil else { return }
        checkTask = Task { [weak self] in
            guard let self else { return }
            if force || !catalog.hasLoaded { await catalog.refreshNow() } else { catalog.refresh() }
            let found = catalog.installed
            var next: [AgentKind: String] = [:]
            for agent in found {
                let key = agent.executable.path
                let command: String?
                if let cached = commandCache[key] { command = cached } else {
                    command = await Self.command(for: agent)
                    commandCache[key] = command
                }
                if let command { next[agent.kind] = command }
            }
            commands = next
            let stale = (defaults.object(forKey: Self.latestAtKey) as? Date).map { Date().timeIntervalSince($0) > Self.latestTTL } ?? true
            let packages = found.filter { next[$0.kind] != nil }.compactMap { AgentUpdates.npmPackage(Item.coralKind($0.kind)) }
            if force || stale || packages.contains(where: { latest[$0] == nil }) {
                var fresh = latest
                var answered = 0
                for package in packages {
                    guard let url = AgentUpdates.registryURL(package), let data = await fetch(url),
                          let version = AgentUpdates.parseLatest(data) else { continue }
                    fresh[package] = version
                    answered += 1
                }
                latest = fresh
                defaults.set(fresh, forKey: Self.latestKey)
                // Offline: no answer keeps the old date, so the next look asks again.
                if answered > 0 { defaults.set(Date(), forKey: Self.latestAtKey) }
            }
            checkTask = nil
        }
    }

    /// The command that updates `agent` where it lives, or nil.
    nonisolated static func command(for agent: InstalledAgent) async -> String? {
        let kind = Item.coralKind(agent.kind)
        let package = AgentUpdates.npmPackage(kind)
        let executable = agent.executable.path
        let resolved = agent.executable.resolvingSymlinksInPath().path
        let home = NSHomeDirectory()
        var prefix: String?
        if AgentUpdates.needsNpmPrefix(npmPackage: package, isClaudeCode: kind == .claudeCode, resolved: resolved, home: home) {
            prefix = await npmPrefix(near: executable)
        }
        return AgentUpdates.updateCommand(npmPackage: package, isClaudeCode: kind == .claudeCode, executable: executable,
                                          resolved: resolved, home: home, npmPrefix: prefix,
                                          isExecutable: { FileManager.default.isExecutableFile(atPath: $0) })?.command
    }

    /// `npm prefix -g`, from the npm next to `executable`, else the login shell's.
    nonisolated private static func npmPrefix(near executable: String) async -> String? {
        let sibling = (executable as NSString).deletingLastPathComponent + "/npm"
        let npm: URL? = if FileManager.default.isExecutableFile(atPath: sibling) {
            URL(fileURLWithPath: sibling)
        } else {
            InstalledAgents.locate("npm", in: await InstalledAgents.loginPATH() ?? [])
        }
        guard let npm,
              let run = await ConnectionsReader.runCLI(npm, ["prefix", "-g"], .seconds(5), environment: await environment(for: npm.path),
                                                        cap: 4096), run.status == 0 else { return nil }
        let prefix = run.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix.hasPrefix("/") ? prefix : nil
    }

    /// The executable's own folder first (an nvm `node` beside its `npm`), then the login shell's PATH.
    nonisolated private static func environment(for executable: String) async -> [String: String] {
        let login = await InstalledAgents.loginPATH() ?? []
        let base = ConnectionsReader.cliEnvironment()["PATH"].map { $0.split(separator: ":").map(String.init) } ?? []
        let path = ([(executable as NSString).deletingLastPathComponent] + login + base)
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return ["PATH": path.joined(separator: ":")]
    }

    // MARK: Updating

    /// Update all: every row still to do, in the order shown.
    func updateAll() { update(pending.map(\.kind)) }

    /// Queues `kinds` and runs them one at a time (npm locks its global folder).
    func update(_ kinds: [AgentKind]) {
        let rows = items
        let fresh = kinds.filter { kind in
            guard rows.contains(where: { $0.kind == kind }), phases[kind] != .updating, phases[kind] != .waiting else { return false }
            if case .updated = phases[kind] { return false }
            return true
        }
        guard !fresh.isEmpty else { return }
        if runOrder.isEmpty { runOrder = rows.map(\.kind) }
        for kind in fresh { phases[kind] = .waiting }
        queue += fresh
        if isSample { sampleItems = sampleItems.map { var i = $0; i.phase = phases[i.kind]; return i } }
        guard runTask == nil else { return }
        runTask = Task { [weak self] in
            while let self, !self.queue.isEmpty {
                let kind = self.queue.removeFirst()
                await self.run(kind)
            }
            self?.runTask = nil
            self?.finishIfHidden()
        }
    }

    private func run(_ kind: AgentKind) async {
        guard let item = items.first(where: { $0.kind == kind }) else {
            phases[kind] = nil
            return
        }
        setPhase(.updating, for: kind)
        if isSample {
            try? await Task.sleep(for: .seconds(2))
            setPhase(kind == .openCode ? .failed(.password) : .updated(item.latest), for: kind)
            return
        }
        guard let agent = catalog.installed(kind) else {
            setPhase(.failed(.other), for: kind)
            return
        }
        let result = await ConnectionsReader.runCLI(URL(fileURLWithPath: "/bin/sh"), ["-c", "exec " + item.command], Self.runTimeout,
                                                    environment: await Self.environment(for: agent.executable.path),
                                                    cap: 64 * 1024)
        guard let result, result.status == 0 else {
            setPhase(.failed(Self.failure(result)), for: kind)
            return
        }
        let now = await InstalledAgents.version(of: agent.executable)
        // The install's own source may not have it yet (Homebrew lags npm): skip that version, so the button doesn't
        // keep asking for an update that can't come.
        if let now, !AgentUpdates.isNewer(now, than: item.installed) {
            if let package = item.package { skip(package: package, version: item.latest) }
            setPhase(.failed(.notYet), for: kind)
            return
        }
        setPhase(.updated(now), for: kind)
        catalog.refresh(force: true)
    }

    /// Password or permission words in what the command said, else a plain failure.
    nonisolated static func failure(_ result: CLIResult?) -> Failure {
        guard let result else { return .other }
        let said = (result.out + "\n" + result.err).lowercased()
        let words = ["eacces", "eperm", "permission denied", "password", "sudo", "a terminal is required", "not writable"]
        return words.contains { said.contains($0) } ? .password : .other
    }

    private func setPhase(_ phase: Phase, for kind: AgentKind) {
        phases[kind] = phase
        if isSample { sampleItems = sampleItems.map { var i = $0; if i.kind == kind { i.phase = phase }; return i } }
    }

    /// Run in Terminal: a Home Terminal running the same command, so its password prompt is the person's own. The row
    /// leaves the run; the next look sees the new version.
    func runInTerminal(_ kind: AgentKind) {
        guard let item = items.first(where: { $0.kind == kind }) else { return }
        let (command, run) = Self.terminalCommand(item)
        guard isSample || openers.reversed().contains(where: { $0.owner() != nil && $0.open(command, "Update \(kind.displayName)", run) })
        else { return }
        phases[kind] = nil
        if isSample { sampleItems.removeAll { $0.kind == kind } }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            self?.check()
        }
    }

    /// What Run in Terminal opens with. A global npm without write rights needs sudo: the command waits at the prompt
    /// with `sudo` before it, for the person to run and type their password. Anything else runs at once, so its error
    /// shows.
    nonisolated static func terminalCommand(_ item: Item) -> (command: String, run: Bool) {
        if item.phase == .failed(.password), item.command.contains(" install -g ") { return ("sudo " + item.command, false) }
        return (item.command, true)
    }

    // MARK: Skipping

    /// Hides this version of `kind`; the next one shows again.
    func skip(_ kind: AgentKind) {
        guard let item = items.first(where: { $0.kind == kind }), item.phase != .updating, item.phase != .waiting else { return }
        phases[kind] = nil
        queue.removeAll { $0 == kind }
        if isSample { sampleItems.removeAll { $0.kind == kind } }
        if let package = item.package { skip(package: package, version: item.latest) }
    }

    func skipAll() { for item in pending { skip(item.kind) } }

    private func skip(package: String, version: String) {
        skipped[package] = version
        defaults.set(skipped, forKey: Self.skippedKey)
    }

    // MARK: The card

    /// Open: look again (npm only when a day old). Closed: a finished run's rows go.
    func setCardShown(_ shown: Bool) {
        cardShown = shown
        if shown { check() } else { finishIfHidden() }
    }

    private func finishIfHidden() {
        guard !cardShown, !running else { return }
        phases = phases.filter {
            switch $0.value {
            case .updated, .failed(.notYet): false
            default: true
            }
        }
        if phases.isEmpty { runOrder = [] }
        if isSample { sampleItems.removeAll { if case .updated = $0.phase { true } else { false } } }
    }

    nonisolated static let urlSessionFetch: @Sendable (URL) async -> Data? = { url in
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    #if DEBUG
    /// The sample's rows: set once by `SampleUpdates`.
    func setSample(_ rows: [Item]) { sampleItems = rows }
    #endif
}

private extension AgentKind {
    /// Menu order, for rows outside a run's order.
    var order: Int { InstalledAgents.kinds.firstIndex(of: self) ?? .max }
}

// MARK: Sample

#if DEBUG
/// `-SampleUpdates NAME` (Debug): the Figma states with invented versions. Nothing is asked or run.
enum SampleUpdates: String {
    /// UP1: Claude Code, Codex and OpenCode behind.
    case three
    /// UP2: Update all pressed: Claude Code updating, Codex done, OpenCode waiting.
    case updating
    /// UP3: OpenCode needs a password, the others done.
    case failed

    @MainActor func make() -> TerminalAgentUpdates {
        let updates = TerminalAgentUpdates(catalog: .shared, defaults: UserDefaults(suiteName: "CoralTerminalSampleUpdates") ?? .standard,
                                           isSample: true)
        let rows: [(AgentKind, String, String)] = [(.claudeCode, "2.1.326", "2.1.327"), (.codex, "0.169.0", "0.170.0"),
                                                   (.openCode, "2.0.25", "2.3.2")]
        let phases: [TerminalAgentUpdates.Phase?] = switch self {
        case .three: [nil, nil, nil]
        case .updating: [.updating, .updated("0.170.0"), .waiting]
        case .failed: [.updated("2.1.327"), .updated("0.170.0"), .failed(.password)]
        }
        updates.setSample(zip(rows, phases).map { row, phase in
            TerminalAgentUpdates.Item(kind: row.0, installed: row.1, latest: row.2, command: "npm install -g sample@latest", phase: phase)
        })
        return updates
    }
}
#endif
