import CoralKit
import CoralParts
import Foundation
import TerminalKit

/// K8 · agents' conversations and usage for mods (docs/39 section 14), the app's side:
/// - `listSessions`, `readSession` and `searchSessions` from `coral/host` (acts `sessions.list`, `sessions.messages`,
///   `sessions.search`): reads on any event, each answered to its `onResult`;
/// - the data entries `{ transcript: "agents" | "open" | <tab id>, entries, every }` and `{ usage: … , every }`: read while
///   a copy shows, every `every` (never under the floors), on `data.refresh`, `{}` until the first read.
///
/// Every one needs `reads: ["transcripts"]` (token use alone: `"usage"`) and the person's yes in the copy's project;
/// what is read, and its checks and log, are `TranscriptReader`'s. When the yes is taken back, what the mod read is
/// dropped and what it kept or shared is forgotten, as for a screen read (Lane F's review).
@MainActor
final class ModTranscripts {
    enum Kind: String, Equatable, Sendable {
        case transcript, usage

        var power: TranscriptReader.Power { self == .transcript ? .transcripts : .usage }
        /// No entry of this kind reads on its own more often than this.
        var floor: Int { self == .transcript ? 5 : 10 }
    }

    struct Entry: Equatable, Sendable {
        let key: String
        let kind: Kind
        let which: TranscriptReader.Which
        let entries: Int
        let every: Int?
    }

    static let defaultEntries = 20
    /// Transcript and usage entries one mod may have, together.
    static let maxEntries = 4
    static let refreshGap: Double = 2

    /// A mod's `transcript` and `usage` entries, and what was dropped or changed and why, a line each for its `.log`.
    static func entries(_ read: ModData.Read, bounds: ClosedRange<Int> = TranscriptReader.Limits().entries) -> (entries: [Entry], problems: [String]) {
        var entries: [Entry] = [], problems: [String] = []
        for other in read.others {
            guard let kind = Kind(rawValue: other.kind) else { continue }
            let shown = PartFinding.plain(other.key, limit: 40)
            guard entries.count < maxEntries else {
                problems.append("data.\(shown): \(maxEntries) transcript and usage entries at most; this one reads nothing")
                continue
            }
            guard let field = other.fields[kind.rawValue]?.string, let which = TranscriptReader.Which(field) else {
                problems.append("data.\(shown): \(kind.rawValue) is \"agents\", \"open\" or a tab's id (a UUID)")
                continue
            }
            let known = kind == .transcript ? ["transcript", "entries", "every"] : ["usage", "every"]
            if let unknown = other.fields.keys.sorted().first(where: { !known.contains($0) }) {
                problems.append("data.\(shown): \(PartFinding.plain(unknown, limit: 40)) is not a \(kind.rawValue) entry's; it has \(known.joined(separator: ", "))")
            }
            var count = defaultEntries
            if kind == .transcript, let given = other.fields["entries"] {
                if case .number(let n) = given, n.rounded() == n, n >= Double(bounds.lowerBound), n <= Double(bounds.upperBound) {
                    count = Int(n)
                } else {
                    problems.append("data.\(shown): entries is a whole number from \(bounds.lowerBound) to \(bounds.upperBound); it reads \(defaultEntries)")
                }
            }
            var every: Int?
            if let given = other.fields["every"] {
                if let seconds = ModScreenFeed.seconds(given) {
                    if seconds < kind.floor { problems.append("data.\(shown): every is \(kind.floor)s at least; it reads every \(kind.floor)s") }
                    every = max(seconds, kind.floor)
                } else {
                    problems.append("data.\(shown): every is a time, as \"10s\" or \"5m\"; it reads only when shown and on data.refresh")
                }
            }
            entries.append(Entry(key: other.key, kind: kind, which: which, entries: count, every: every))
        }
        return (entries, problems)
    }

    struct Spec: Equatable {
        let mod: String
        let project: String
        let place: String
        let window: AnyHashable?
        let entries: [Entry]
        let manifest: PartManifest
    }

    private weak var manager: PartsManager?
    let reader: TranscriptReader
    var now: () -> Date = { Date() }
    var sleep: @MainActor (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }

    private(set) var specs: [String: Spec] = [:]
    private var loops: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    private var values: [String: [String: JSONValue]] = [:]
    private var versions: [String: Int] = [:]
    private var due: [String: [String: Date]] = [:]
    private var lastRefresh: [String: Date] = [:]
    private var said: [String: ModData.Read] = [:]
    private var admitted: Set<[String]> = []
    /// Each mod's acts still reading, cancelled when its yes goes or it is removed.
    private var acts: [String: [UUID: Task<Void, Never>]] = [:]
    private var refusalSaid: [String: String] = [:]
    /// Reads made, by copy (tests read it).
    private(set) var reads: [String: Int] = [:]

    init(_ manager: PartsManager?, reader: TranscriptReader) {
        self.manager = manager
        self.reader = reader
    }

    private static var feeds: [ObjectIdentifier: ModTranscripts] = [:]

    static func register(_ manager: PartsManager) {
        TranscriptReader.register(manager)
        guard let reader = TranscriptReader.of(manager) else { return }
        let feed = ModTranscripts(manager, reader: reader)
        feeds[ObjectIdentifier(manager)] = feed
        for kind in ["sessions.list", "sessions.messages", "sessions.search"] {
            manager.handle(kind) { [weak feed] effect, context in feed?.act(effect, context) ?? .refused("Coral is closing") }
        }
        manager.provide(ModDataProvider(version: { [weak feed] in feed?.version(of: $0) ?? 0 }, values: { [weak feed] in feed?.values(for: $0) ?? [:] }))
        manager.whenSynced { [weak feed] in feed?.synced() }
        manager.whenUnloaded { [weak feed] in feed?.forget($0) }
        manager.whenRefreshed { [weak feed, weak manager] _, copy, key in
            let read = feed?.refresh(copy, key: key) ?? false
            guard let key else { return read }
            return manager?.modCopy(copy)?.read.others.contains { Kind(rawValue: $0.kind) != nil && $0.key == key } ?? read
        }
    }

    static func of(_ manager: PartsManager) -> ModTranscripts? { feeds[ObjectIdentifier(manager)] }

    // MARK: Acts

    func act(_ effect: ModEffect, _ context: ModEffectContext) -> ModEffectOutcome {
        let onResult = effect.args["onResult"]?.string
        let mod = context.mod
        guard let manager else { return refused(context, onResult, "Coral is closing") }
        let what: String
        switch effect.kind {
        case "sessions.list": what = "listSessions"
        case "sessions.messages": what = "readSession"
        default: what = "searchSessions"
        }
        guard TranscriptReader.Power.transcripts.declared(in: context.manifest.powers) else {
            return refused(context, onResult, reader.refuseAct(mod: mod, summary: what, BrokerRefusal(TranscriptReader.Words.noPower)))
        }
        guard let project = context.project, let folder = manager.projectFolder?(project), let root = RealPath.of(folder) else {
            return refused(context, onResult, "a mod reads conversations only where it shows in a project")
        }
        let place = (folder as NSString).lastPathComponent
        if let reason = reader.admit(context.manifest, project: project, place: place) { return refused(context, onResult, reason) }
        let limits = reader.limits
        // The values, held to their bounds before anything is read.
        func number(_ key: String, _ bounds: ClosedRange<Int>, _ fallback: Int) -> Int? {
            guard let given = effect.args[key], given != .null else { return fallback }
            guard case .number(let n) = given, n.rounded() == n, n >= Double(bounds.lowerBound), n <= Double(bounds.upperBound) else { return nil }
            return Int(n)
        }
        var limit = 0
        var id = "", text = ""
        switch effect.kind {
        case "sessions.list":
            guard let n = number("limit", limits.sessions, 30) else { return refused(context, onResult, "limit is a whole number from 1 to \(limits.sessions.upperBound)") }
            limit = n
        case "sessions.messages":
            guard let n = number("limit", limits.pageEntries, 50) else { return refused(context, onResult, "limit is a whole number from 1 to \(limits.pageEntries.upperBound)") }
            limit = n
            id = effect.args["session"]?.string ?? ""
            // An id Coral could never hand over: the mod made it up.
            guard AgentSessionEvent.isValidID(id) else {
                return refused(context, onResult, reader.refuseAct(mod: mod, summary: what, BrokerRefusal("that is not a session's id")))
            }
        default:
            guard let n = number("limit", limits.hits, 20) else { return refused(context, onResult, "limit is a whole number from 1 to \(limits.hits.upperBound)") }
            limit = n
            text = effect.args["text"]?.string ?? ""
            guard limits.query.contains(text.count) else {
                return refused(context, onResult, "the words to find are \(limits.query.lowerBound) to \(limits.query.upperBound) characters")
            }
        }
        if let over = reader.take(mod, search: effect.kind == "sessions.search") {
            return refused(context, onResult, reader.refuseAct(mod: mod, summary: what, BrokerRefusal(over, counts: false, retryable: true)))
        }
        admitted.insert([mod, root])
        guard let scope = reader.scope(project) else { reader.done(mod); return refused(context, onResult, TranscriptReader.Words.noFolder) }
        let before = effect.args["before"]?.string
        let answer = context.answer, reader = reader, kind = effect.kind, window = context.window
        let count = limit, sessionID = id, words = text
        let token = UUID()
        let task = Task { [weak self] in
            defer {
                reader.done(mod)
                self?.acts[mod]?[token] = nil
            }
            guard let sessions = await reader.projectSessions(project: project, scope: scope, window: window) else {
                if !Task.isCancelled, let onResult { _ = answer(onResult, TranscriptReader.failure(TranscriptReader.Words.busy)) }
                return
            }
            var summary: String
            let value: JSONValue
            switch kind {
            case "sessions.list":
                let chosen = Array(sessions.prefix(count))
                value = await TranscriptReader.offMain { .object(["ok": .bool(true), "sessions": .array(chosen.map { TranscriptReader.listed($0, limits: limits) })]) }
                summary = "sessions · \(chosen.count) listed"
            case "sessions.messages":
                guard let session = sessions.first(where: { $0.id == sessionID }) else {
                    // An id it was handed that is gone now: said, and never counted (only a made-up id counts).
                    let reason = reader.refuseAct(mod: mod, summary: what, BrokerRefusal(TranscriptReader.Words.unknownSession, counts: false))
                    if !Task.isCancelled, reader.stillAllowed(mod, project: project), let onResult { _ = answer(onResult, TranscriptReader.failure(reason)) }
                    return
                }
                value = await TranscriptReader.offMain { TranscriptReader.page(session, before: before, entries: count, limits: limits) }
                summary = "messages · 1 session · \(value["entries"]?.array?.count ?? 0) entries"
            default:
                guard let found = await reader.search(words, in: sessions, limit: count, mod: mod, project: project) else { return }
                value = found
                var searched = 0
                if case .number(let n)? = value["searched"] { searched = Int(n) }
                summary = "search for \(words.count) characters · \(searched) sessions · \(value["hits"]?.array?.count ?? 0) hits"
            }
            // The yes, a pause and a cancel are checked again right before anything is handed over.
            guard !Task.isCancelled, self != nil, reader.stillAllowed(mod, project: project) else { return }
            reader.noteAct(mod: mod, place: place, summary: summary, bytes: TranscriptReader.size(value))
            if let onResult { _ = answer(onResult, value) }
        }
        acts[mod, default: [:]][token] = task
        return .done
    }

    private func refused(_ context: ModEffectContext, _ onResult: String?, _ reason: String) -> ModEffectOutcome {
        if let onResult { _ = context.answer(onResult, TranscriptReader.failure(reason)) }
        return .refused(reason)
    }

    // MARK: Data entries

    func version(of copy: ModCopy) -> Int { versions[copy.name] ?? 0 }

    func values(for copy: ModCopy) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        for other in copy.read.others where Kind(rawValue: other.kind) != nil {
            out[other.key] = values[copy.name]?[other.key] ?? .object([:])
        }
        return out
    }

    func synced() {
        guard let manager else { return }
        var next: [String: Spec] = [:]
        for name in manager.isStopped ? [] : manager.shownCopies {
            guard let copy = manager.modCopy(name), copy.read.others.contains(where: { Kind(rawValue: $0.kind) != nil }) else { continue }
            let (entries, problems) = Self.entries(copy.read, bounds: reader.limits.entries)
            if said[copy.mod] != copy.read {
                said[copy.mod] = copy.read
                for problem in problems { PartFiles.log(problem + "\n", for: copy.mod, in: manager.folder) }
            }
            guard !manager.feed.asleep, !entries.isEmpty, let project = copy.project else { continue }
            let place = place(project)
            // Each power on its own: a mod with `usage` alone still gets its usage entries.
            var allowed: [Entry] = []
            var refusal: String?
            for power in Set(entries.map(\.kind.power)).sorted(by: { $0.rawValue < $1.rawValue }) {
                if let reason = reader.admit(copy.manifest, project: project, place: place, power: power) {
                    refusal = reason
                } else {
                    allowed += entries.filter { $0.kind.power == power }
                }
            }
            if let refusal, refusalSaid[name] != refusal {
                refusalSaid[name] = refusal
                PartFiles.log("data: no conversation is read in \(PartFinding.plain(place, limit: 60)): \(refusal)\n", for: copy.mod, in: manager.folder)
            }
            if refusal == nil { refusalSaid[name] = nil }
            guard !allowed.isEmpty else { continue }
            if let real = manager.projectFolder?(project).flatMap(RealPath.of) { admitted.insert([copy.mod, real]) }
            next[name] = Spec(mod: copy.mod, project: project, place: place, window: copy.window,
                              entries: entries.filter { allowed.contains($0) }, manifest: copy.manifest)
        }
        let shown = Set(manager.shownCopies)
        refusalSaid = refusalSaid.filter { shown.contains($0.key) }
        for (name, spec) in specs where next[name] != spec { stop(name) }
        for (name, spec) in next where specs[name] != spec { start(name, spec) }
        takenBack()
    }

    /// A project the mod read in whose grant is gone: what it kept and shared is forgotten (`PartsManager.yesTakenBack`).
    private func takenBack() {
        guard let manager, let store = manager.broker?.store else { return }
        for pair in admitted where store.grant(mod: pair[0], project: pair[1]) == nil {
            admitted.remove(pair)
            cancelActs(of: pair[0])
            reader.flush(mod: pair[0])
            manager.yesTakenBack(pair[0])
        }
    }

    private func place(_ project: String) -> String {
        manager?.projectFolder?(project).map { ($0 as NSString).lastPathComponent } ?? project
    }

    private func start(_ name: String, _ spec: Spec) {
        specs[name] = spec
        due[name] = Dictionary(uniqueKeysWithValues: spec.entries.map { ($0.key, now()) })
        restart(name)
    }

    private func stop(_ name: String) {
        guard let spec = specs.removeValue(forKey: name) else { return }
        loops.removeValue(forKey: name)?.task.cancel()
        due[name] = nil
        reads[name] = nil
        lastRefresh = lastRefresh.filter { !$0.key.hasPrefix(name + "\u{0}") }
        if values.removeValue(forKey: name) != nil {
            versions[name, default: 0] += 1
            manager?.providedDataChanged(copies: [name])
        }
        if !specs.values.contains(where: { $0.mod == spec.mod }) { reader.flush(mod: spec.mod) }
    }

    func forget(_ mod: String) {
        for (name, spec) in specs where spec.mod == mod { stop(name) }
        said[mod] = nil
        admitted = admitted.filter { $0[0] != mod }
        cancelActs(of: mod)
        reader.forget(mod: mod)
    }

    private func cancelActs(of mod: String) {
        for task in (acts.removeValue(forKey: mod) ?? [:]).values { task.cancel() }
    }

    func refresh(_ name: String, key: String?) -> Bool {
        guard let spec = specs[name] else { return false }
        var any = false
        for entry in spec.entries where key == nil || entry.key == key {
            let slot = name + "\u{0}" + entry.key
            if let last = lastRefresh[slot], now().timeIntervalSince(last) < Self.refreshGap { continue }
            lastRefresh[slot] = now()
            due[name]?[entry.key] = now()
            any = true
        }
        if any { restart(name) }
        return any
    }

    private func restart(_ name: String) {
        loops.removeValue(forKey: name)?.task.cancel()
        guard specs[name] != nil else { return }
        let id = UUID()
        loops[name] = (id, Task { [weak self] in
            await self?.loop(name)
            if self?.loops[name]?.id == id { self?.loops[name] = nil }
        })
    }

    func ticking(_ name: String) -> Bool { loops[name] != nil }

    private func loop(_ name: String) async {
        while !Task.isCancelled, let spec = specs[name] {
            guard manager?.isStopped == false else { return }
            let time = now()
            for entry in spec.entries {
                guard let at = due[name]?[entry.key], at <= time else { continue }
                due[name]?[entry.key] = entry.every.map { time.addingTimeInterval(Double($0)) } ?? .distantFuture
                await readOnce(name, spec, entry)
                guard !Task.isCancelled, specs[name] == spec else { return }
            }
            guard let next = due[name]?.values.min(), next < .distantFuture else { return }
            do { try await sleep(max(0, next.timeIntervalSince(now()))) } catch { return }
        }
    }

    private func readOnce(_ name: String, _ spec: Spec, _ entry: Entry) async {
        reads[name, default: 0] += 1
        let tabs: [String: JSONValue]
        switch entry.kind {
        case .transcript:
            tabs = await reader.readConversations(mod: spec.mod, project: spec.project, place: spec.place, window: spec.window, which: entry.which,
                                                  entries: entry.entries) ?? [:]
        case .usage:
            tabs = await reader.readUsage(mod: spec.mod, project: spec.project, place: spec.place, window: spec.window, which: entry.which) ?? [:]
        }
        // Only for the copy that still reads the same, with the yes still there.
        guard specs[name] == spec, manager?.hasYes(spec.mod, project: spec.project) == true else { return }
        let old = values[name]?[entry.key]
        guard old.map(ModScreenFeed.withoutTimes) != ModScreenFeed.withoutTimes(.object(tabs)) else { return }
        values[name, default: [:]][entry.key] = .object(tabs)
        versions[name, default: 0] += 1
        manager?.providedDataChanged(copies: [name])
    }
}
