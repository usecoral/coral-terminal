import CoralKit
import CoralParts
import Foundation

/// K14 · a mod asks a model (docs/39 section 18), the app's side: `ask(prompt, { system, parse, onResult })` from
/// `coral/host` (act `ai.ask`), on any event, answered to `onResult` as `{ ok, text, value, agent, model, ms, cut }` or
/// `{ ok: false, error }`.
///
/// The person's own Claude Code answers (`AgentAsk`); Claude Code only (the user, 2026-11-16: Codex reads the person's
/// AGENTS.md and skill lists whatever its flags). The mod names no agent and no model. Needs `agents: ["ask"]` and the person's yes in the copy's
/// project (the card's amber "Ask Claude with text it writes" row). Limits: one ask at a time per mod, 4 at once for all
/// mods, 30 an hour per mod and 100 an hour for all (the defaults keys `ModAskPerModHour` and `ModAskAllHour` change
/// them, 1 to 1000), 16 KB in, 64 KB back, 60 s. An ask is stopped (its process group killed) when the copy is hidden,
/// the mod is removed, a new version loads or its yes goes. The power log has each ask's agent, model, sizes and time;
/// the prompt and the answer go only in the mod's own `.log`.
@MainActor
final class ModAsks {
    struct Limits {
        var perModHour = 30
        var allHour = 100
        var atOnce = 4
        var ask = AgentAsk.Limits()
    }

    /// The defaults keys a person (or, later, Settings) sets.
    enum Key {
        static let perModHour = "ModAskPerModHour"
        static let allHour = "ModAskAllHour"
        static let claudeModel = "ModAskClaudeModel"
    }

    var limits = Limits()
    /// The agents on this Mac. Tests put fake ones here; never the real CLIs.
    /// Nil while Coral is still looking (the catalog's first read hasn't ended).
    var installed: @MainActor () -> [InstalledAgent]? = {
        guard AgentCatalog.shared.hasLoaded else {
            AgentCatalog.shared.refresh()
            return nil
        }
        return AgentCatalog.shared.installed
    }
    var defaults: UserDefaults = .standard
    var home: String = FileManager.default.homeDirectoryForCurrentUser.path
    /// The person's login PATH (for a CLI that starts `node` or a version manager by name).
    var searchPath: @MainActor () async -> [String]? = { await InstalledAgents.loginPATH() }
    var inherited: [String: String] = ProcessInfo.processInfo.environment
    var tempBase: String = NSTemporaryDirectory()
    var now: () -> Date = { Date() }

    private weak var manager: PartsManager?

    private struct Running {
        let token: UUID
        /// The copy that asked; nil for Coral's own ask for a mod's working words (SW).
        let copy: String?
        /// The project's id, or for a working-words ask the project's real folder.
        let project: String
        let version: PartVersion
        let cancel: CommandSpawn.Cancel
        var why: String?
    }

    /// The ask each mod has going, by mod.
    private var running: [String: Running] = [:]
    private var startedAt: [String: [Date]] = [:]
    private var allStarted: [Date] = []
    /// Asks started, by mod (tests read it).
    private(set) var asked: [String: Int] = [:]

    init(_ manager: PartsManager?) {
        self.manager = manager
    }

    private static let instances = NSMapTable<PartsManager, ModAsks>.weakToStrongObjects()

    static func of(_ manager: PartsManager) -> ModAsks? { instances.object(forKey: manager) }

    static func register(_ manager: PartsManager) {
        let asks = ModAsks(manager)
        instances.setObject(asks, forKey: manager)
        manager.handle("ai.ask") { [weak asks] effect, context in asks?.ask(effect, context) ?? .refused("Coral is closing") }
        manager.whenSynced { [weak asks] in asks?.synced() }
        manager.whenUnloaded { [weak asks] in asks?.stop($0, why: "the mod was put away") }
        manager.whenYesTakenBack { [weak asks] in asks?.stop($0, why: "its yes was taken back") }
    }

    // MARK: Which agent

    /// The Claude Code that answers. Never another agent, whatever else is on this Mac.
    static func claude(installed: [InstalledAgent]) -> Result<InstalledAgent, BrokerRefusal> {
        guard let found = installed.first(where: { $0.kind == .claudeCode }) else {
            return .failure(BrokerRefusal("Claude Code isn't on this Mac", counts: false, retryable: true))
        }
        return .success(found)
    }

    /// The agent the card names ("Ask Claude …"), or nil when none would answer now.
    func agentName() -> String? {
        guard let installed = installed() else { return nil }
        return (try? Self.claude(installed: installed).get()).map { _ in AgentAsk.agentName }
    }


    private func cap(_ key: String, _ fallback: Int) -> Int {
        guard defaults.object(forKey: key) != nil else { return fallback }
        return min(1000, max(1, defaults.integer(forKey: key)))
    }

    private var model: String {
        if let chosen = defaults.string(forKey: Key.claudeModel), AgentModelLists.isSafeID(chosen) { return chosen }
        return AgentAsk.claudeSmallModel
    }

    // MARK: The act

    func ask(_ effect: ModEffect, _ context: ModEffectContext) -> ModEffectOutcome {
        let onResult = effect.args["onResult"]?.string
        let mod = context.mod
        let prompt = effect.args["prompt"]?.string ?? ""
        let system = effect.args["system"]?.string
        let inBytes = prompt.utf8.count + (system?.utf8.count ?? 0)
        var summary = "ask · text \(inBytes) bytes"
        guard let manager, !manager.isStopped, let broker = manager.broker else { return refused(context, onResult, "Coral is closing") }
        guard let parse = effect.args["parse"]?.string, parse == "text" || parse == "json" else {
            return refused(context, onResult, "parse is \"text\" or \"json\"")
        }
        guard let project = context.project, let folder = manager.projectFolder?(project) else {
            return refused(context, onResult, "a mod asks only where it shows in a project")
        }
        if case .failure(let refusal) = broker.checkAsk(context.manifest, project: folder, summary: summary) {
            return refused(context, onResult, refusal.reason)
        }
        func refuse(_ reason: String, retryable: Bool = false) -> ModEffectOutcome {
            refused(context, onResult, broker.refuseAsk(mod, summary: summary, BrokerRefusal(reason, counts: false, retryable: retryable)).reason)
        }
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return refuse("the prompt is empty") }
        guard !prompt.unicodeScalars.contains("\0"), system?.unicodeScalars.contains("\0") != true else { return refuse("the text holds a NUL") }
        guard inBytes <= limits.ask.inputBytes else { return refuse("the prompt and system text are \(limits.ask.inputBytes / 1024) KB at most") }
        guard let agents = installed() else { return refuse("Coral is still looking for your agents; ask again in a moment", retryable: true) }
        let found: InstalledAgent
        switch Self.claude(installed: agents) {
        case .failure(let refusal): return refuse(refusal.reason, retryable: true)
        case .success(let claude): found = claude
        }
        let model = model, name = AgentAsk.agentName
        summary = "ask \(name) · \(model) · text \(inBytes) bytes"
        guard let executable = AgentAsk.runnable(found.executable.path) else {
            return refuse("Claude Code at \(found.executable.path) can't be run by Coral")
        }
        if let over = admit(mod) { return refuse(over, retryable: true) }
        guard let askFolder = AgentAsk.makeFolder(in: tempBase) else {
            return refuse("Coral couldn't make a folder to ask in", retryable: true)
        }

        let token = UUID(), cancel = CommandSpawn.Cancel()
        running[mod] = Running(token: token, copy: context.copy, project: project, version: context.manifest.version, cancel: cancel)
        startedAt[mod, default: []].append(now())
        allStarted.append(now())
        asked[mod, default: 0] += 1
        let logFolder = manager.folder
        PartFiles.log("ask: \(name) (\(model)), \(inBytes) bytes:\n\(system.map { $0 + "\n\n" } ?? "")\(prompt)\n",
                      for: mod, in: logFolder)
        let argv = AgentAsk.claudeArguments(model: model)
        let input = AgentAsk.input(system: system, prompt: prompt)
        let limits = limits.ask, home = home, inherited = inherited, answer = context.answer
        let started = now()
        Task { [weak self] in
            var path = [found.executable.deletingLastPathComponent().path, (executable as NSString).deletingLastPathComponent]
            path += await self?.searchPath() ?? ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
            let invocation = AgentAsk.Invocation(executable: executable, argv: argv,
                                                  environment: AgentAsk.environment(home: home, path: path, folder: askFolder, inherited: inherited),
                                                  model: model, input: input)
            let notes = NoteBox()
            let result = await Task.detached(priority: .utility) { () -> Result<AgentAsk.Reply, AgentAsk.Failure> in
                guard !cancel.fired else {
                    // Stopped before it ran: the folder `run` would have removed goes here.
                    try? FileManager.default.removeItem(atPath: askFolder)
                    return .failure(.cancelled)
                }
                return AgentAsk.run(invocation, limits: limits, cancel: cancel, note: { notes.add($0) })
            }.value
            for line in notes.lines { PartFiles.log("ask: \(line)\n", for: mod, in: logFolder) }
            self?.finished(mod, token: token, result, summary: summary, model: model, parse: parse, started: started,
                           onResult: onResult, answer: answer)
        }
        return .done
    }

    private func finished(_ mod: String, token: UUID, _ result: Result<AgentAsk.Reply, AgentAsk.Failure>, summary: String,
                          model: String, parse: String, started: Date, onResult: String?,
                          answer: @MainActor (String, JSONValue) -> Bool) {
        guard let entry = running[mod], entry.token == token else { return }
        running[mod] = nil
        guard let manager, let broker = manager.broker else { return }
        let seconds = now().timeIntervalSince(started)
        let took = String(format: "%.1f s", seconds)
        // Stopped while it ended on its own (hidden, its yes taken back): nothing reaches the mod.
        let result = entry.why == nil ? result : .failure(.cancelled)
        switch result {
        case .success(let reply):
            let bytes = reply.text.utf8.count
            broker.noteAsk(mod, .ran, summary: summary, reason: "answer \(bytes) bytes in \(took)", bytes: bytes)
            PartFiles.log("answer from \(AgentAsk.agentName), \(bytes) bytes in \(took):\n\(reply.text)\n", for: mod, in: manager.folder)
            guard let onResult else { return }
            var value = JSONValue.null
            if parse == "json" {
                guard let read = AgentAsk.json(reply.text) else {
                    _ = answer(onResult, Self.failure("the answer is not JSON", text: reply.text))
                    return
                }
                value = read
            }
            _ = answer(onResult, .object(["ok": .bool(true), "text": .string(reply.text), "value": value, "agent": .string(AgentAsk.agentName),
                                          "model": .string(model), "ms": .number((seconds * 1000).rounded()),
                                          "cut": .bool(reply.cut)]))
        case .failure(.cancelled):
            broker.noteAsk(mod, .stopped, summary: summary, reason: "stopped after \(took): \(entry.why ?? "Coral stopped it")")
        case .failure(.timedOut):
            let reason = "no answer in \(Int(limits.ask.seconds)) s"
            broker.noteAsk(mod, .timedOut, summary: summary, reason: reason)
            if let onResult { _ = answer(onResult, Self.failure(reason)) }
        case .failure(.said(let reason)):
            broker.noteAsk(mod, .failed, summary: summary, reason: reason)
            if let onResult { _ = answer(onResult, Self.failure(reason)) }
        }
    }

    // MARK: Claude's working words (SW, docs/36 §6.2 3)

    /// Coral's own words for a working-words ask: always these, never the mod's. The mod's `spinner.ask` is the prompt.
    static let spinnerSystem = """
    Write short phrases for a spinner that shows while a coding agent works, in the style the request below asks for. \
    Reply with a JSON array of 30 strings and nothing else. Each string is shown alone, so it is one whole phrase: never \
    split one joke or idea across two strings. Each is one line of 2 to 60 characters: plain words, \
    no links, no addresses, no commands, no code, no emoji sequences, no quotes of the request. Never mention approving, \
    permissions, passwords, tokens, secrets, logging in, Coral, Claude or Anthropic.
    """

    /// Coral asks the person's own Claude Code for a mod's working words, as K14's asks do: the same checks (the
    /// `ask` power and the mod's yes in `folder`, a real project folder), the same caps (counted as one of the mod's
    /// asks), the same sealed run, the same power log line. Only the mod's `ask` text goes, as the prompt, under
    /// Coral's fixed system text; nothing about the person, their projects or their tabs. The answer's text, for
    /// `SpinnerWords.answer`; a refusal or failure as its reason.
    /// `started` is called once the ask passed every check and cap and really runs.
    func askForWords(_ manifest: PartManifest, folder: String, prompt: String,
                     started: @MainActor () -> Void = {}) async -> Result<String, WordsAskFailure> {
        let mod = manifest.id, system = Self.spinnerSystem
        let inBytes = prompt.utf8.count + system.utf8.count
        var summary = "working words · text \(inBytes) bytes"
        guard let manager, !manager.isStopped, let broker = manager.broker else { return .failure(WordsAskFailure("Coral is closing")) }
        if case .failure(let refusal) = broker.checkAsk(manifest, project: folder, summary: summary) { return .failure(WordsAskFailure(refusal.reason)) }
        // `soon`: a refusal that clears by itself in a moment (Coral still looking, another ask going); any other
        // (no Claude, the hourly cap) is tried again only after an hour (review round 2, J).
        func refuse(_ reason: String, retryable: Bool = false, soon: Bool = false) -> Result<String, WordsAskFailure> {
            .failure(WordsAskFailure(broker.refuseAsk(mod, summary: summary, BrokerRefusal(reason, counts: false, retryable: retryable)).reason,
                                     soon: soon))
        }
        guard let real = RealPath.of(folder) else { return refuse("the project's folder is gone") }
        // Like a view's ask: never while Don't allow holds there, the mod is off, or another version runs.
        if let consent = manager.consent, consent.gate(mod: mod, realProject: real) == .off { return refuse("Don't allow holds in this project") }
        guard manager.manifest(of: mod) == manifest else { return refuse("the mod is off, or another version of it runs") }
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return refuse("the prompt is empty") }
        guard !prompt.unicodeScalars.contains("\0") else { return refuse("the text holds a NUL") }
        guard prompt.count <= SpinnerWords.askMax, inBytes <= limits.ask.inputBytes else { return refuse("the ask text is too long") }
        guard let agents = installed() else { return refuse("Coral is still looking for your agents", retryable: true, soon: true) }
        let found: InstalledAgent
        switch Self.claude(installed: agents) {
        case .failure(let refusal): return refuse(refusal.reason, retryable: true)
        case .success(let claude): found = claude
        }
        let model = model, name = AgentAsk.agentName
        summary = "working words · ask \(name) · \(model) · text \(inBytes) bytes"
        guard let executable = AgentAsk.runnable(found.executable.path) else {
            return refuse("Claude Code at \(found.executable.path) can't be run by Coral")
        }
        if let over = admit(mod) { return refuse(over, retryable: true, soon: !over.contains("an hour")) }
        guard let askFolder = AgentAsk.makeFolder(in: tempBase) else {
            return refuse("Coral couldn't make a folder to ask in", retryable: true, soon: true)
        }

        let token = UUID(), cancel = CommandSpawn.Cancel()
        running[mod] = Running(token: token, copy: nil, project: real, version: manifest.version, cancel: cancel)
        startedAt[mod, default: []].append(now())
        allStarted.append(now())
        asked[mod, default: 0] += 1
        started()
        let logFolder = manager.folder
        PartFiles.log("working words: asked \(name) (\(model)), \(inBytes) bytes:\n\(prompt)\n", for: mod, in: logFolder)
        var path = [found.executable.deletingLastPathComponent().path, (executable as NSString).deletingLastPathComponent]
        path += await searchPath() ?? ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let invocation = AgentAsk.Invocation(executable: executable, argv: AgentAsk.claudeArguments(model: model),
                                              environment: AgentAsk.environment(home: home, path: path, folder: askFolder, inherited: inherited),
                                              model: model, input: AgentAsk.input(system: system, prompt: prompt))
        let limits = limits.ask, started = now()
        let notes = NoteBox()
        let result = await Task.detached(priority: .utility) { () -> Result<AgentAsk.Reply, AgentAsk.Failure> in
            guard !cancel.fired else {
                try? FileManager.default.removeItem(atPath: askFolder)
                return .failure(.cancelled)
            }
            return AgentAsk.run(invocation, limits: limits, cancel: cancel, note: { notes.add($0) })
        }.value
        for line in notes.lines { PartFiles.log("working words: \(line)\n", for: mod, in: logFolder) }
        guard let entry = running[mod], entry.token == token else { return .failure(WordsAskFailure("stopped")) }
        running[mod] = nil
        let took = String(format: "%.1f s", now().timeIntervalSince(started))
        switch entry.why == nil ? result : .failure(.cancelled) {
        case .success(let reply):
            let bytes = reply.text.utf8.count
            broker.noteAsk(mod, .ran, summary: summary, reason: "answer \(bytes) bytes in \(took)", bytes: bytes)
            PartFiles.log("working words: answer from \(name), \(bytes) bytes in \(took):\n\(reply.text)\n", for: mod, in: logFolder)
            return .success(reply.text)
        case .failure(.cancelled):
            broker.noteAsk(mod, .stopped, summary: summary, reason: "stopped after \(took): \(entry.why ?? "Coral stopped it")")
            return .failure(WordsAskFailure("stopped"))
        case .failure(.timedOut):
            let reason = "no answer in \(Int(limits.seconds)) s"
            broker.noteAsk(mod, .timedOut, summary: summary, reason: reason)
            return .failure(WordsAskFailure(reason))
        case .failure(.said(let reason)):
            broker.noteAsk(mod, .failed, summary: summary, reason: reason)
            return .failure(WordsAskFailure(reason))
        }
    }

    private func refused(_ context: ModEffectContext, _ onResult: String?, _ reason: String) -> ModEffectOutcome {
        if let onResult { _ = context.answer(onResult, Self.failure(reason)) }
        return .refused(reason)
    }

    static func failure(_ reason: String, text: String? = nil) -> JSONValue {
        var fields: [String: JSONValue] = ["ok": .bool(false), "error": .string(PartFinding.plain(reason, limit: 300))]
        if let text { fields["text"] = .string(text) }
        return .object(fields)
    }

    /// Takes one of the mod's asks, or says which limit holds it back.
    private func admit(_ mod: String) -> String? {
        let time = now()
        startedAt[mod] = (startedAt[mod] ?? []).filter { time.timeIntervalSince($0) < 3600 }
        allStarted = allStarted.filter { time.timeIntervalSince($0) < 3600 }
        if running[mod] != nil { return "one ask at a time; wait for the answer" }
        if running.count >= limits.atOnce { return "\(limits.atOnce) asks at once for all mods at most; try again in a moment" }
        let perMod = cap(Key.perModHour, limits.perModHour), all = cap(Key.allHour, limits.allHour)
        if startedAt[mod, default: []].count >= perMod { return "\(perMod) asks an hour at most" }
        if allStarted.count >= all { return "\(all) asks an hour for all mods at most" }
        return nil
    }

    // MARK: Stopping

    /// Stops the mod's ask, if it has one going: its process group is killed within a quarter second.
    func stop(_ mod: String, why: String) {
        guard running[mod] != nil, running[mod]?.why == nil else { return }
        running[mod]?.why = why
        running[mod]?.cancel.fire()
    }

    /// An ask whose copy is no longer shown, whose mod has a new version or lost its yes, is stopped.
    func synced() {
        guard let manager else { return }
        let shown = Set(manager.shownCopies)
        for (mod, entry) in running {
            guard let copy = entry.copy else {
                // Coral's ask for working words: the mod still on, the same version, not paused, no Don't allow, its
                // yes still there (`spinnerAllowed`, the rule a start goes by).
                if manager.isStopped { stop(mod, why: "Coral's views stopped") }
                else if manager.manifest(of: mod)?.version != entry.version { stop(mod, why: "the mod changed or went") }
                else if let manifest = manager.manifest(of: mod), !manager.spinnerAllowed(manifest, realProject: entry.project) {
                    stop(mod, why: "it may no longer change the words here")
                }
                continue
            }
            if manager.isStopped { stop(mod, why: "Coral's views stopped") }
            else if !shown.contains(copy) { stop(mod, why: "the view was hidden") }
            else if manager.modCopy(copy)?.manifest.version != entry.version { stop(mod, why: "a new version of the mod loaded") }
            else if !manager.hasYes(mod, project: entry.project) { stop(mod, why: "its yes was taken back") }
        }
    }

    /// Whether the mod has an ask going (tests read it).
    func isAsking(_ mod: String) -> Bool { running[mod] != nil }
}

/// Lines a run left for the `.log`, from the run's thread.
private final class NoteBox: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [String] = []
    func add(_ line: String) { lock.withLock { kept.append(line) } }
    var lines: [String] { lock.withLock { kept } }
}
