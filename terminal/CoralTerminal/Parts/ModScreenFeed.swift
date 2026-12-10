import CoralKit
import CoralParts
import Foundation

/// Screen reading's data entries (docs/39 section 7.1, Lane F):
/// `screens: { screen: "agents" | "tabs" | "open" | <a tab's id>, lines: 40, every: "2s" }` hands the view
/// `Record<tabId, { text, lines, at, cut } | { error }>` under its key.
///
/// One clock per copy on screen (an `open` entry reads its own window's open tab). A copy's entries read only while
/// it shows, its mod declares `reads: ["screens"]` and has the person's yes in the copy's project (not paused, not off,
/// not Don't allow), and the Mac is awake (P2.8's feed rules, worked out again each time the manager syncs). Then each
/// entry reads when the copy first shows, every `every` (never under `everyFloor`; none: only then and on a refresh),
/// and on `data.refresh` with its key, at most once in `refreshGap`. When any of that stops holding, the clock stops
/// and what it read is dropped from the copy's data. The reads themselves, their checks and their log are
/// `ScreenReader`'s; the runner only ever gets the text put into the copy's data here.
@MainActor
final class ModScreenFeed {
    struct Entry: Equatable, Sendable {
        let key: String
        let which: ScreenReader.Which
        let lines: Int
        /// Seconds between reads; nil reads only on showing and on a refresh.
        let every: Int?
    }

    /// No entry reads on its own more often than this, whatever `every` says.
    static let everyFloor = 2
    static let defaultLines = 40
    /// Screen entries one mod may have.
    static let maxEntries = 4
    /// A refresh of an entry asked again within this many seconds reads nothing.
    static let refreshGap: Double = 2

    /// A mod's `screen` entries, and what was dropped or changed and why, a line each for its `.log`.
    static func entries(_ read: ModData.Read) -> (entries: [Entry], problems: [String]) {
        var entries: [Entry] = [], problems: [String] = []
        for other in read.others where other.kind == "screen" {
            let shown = PartFinding.plain(other.key, limit: 40)
            guard entries.count < maxEntries else {
                problems.append("data.\(shown): \(maxEntries) screen entries at most; this one reads nothing")
                continue
            }
            guard let field = other.fields["screen"]?.string, let which = ScreenReader.Which(field) else {
                problems.append("data.\(shown): screen is \"agents\", \"tabs\", \"open\" or a tab's id (a UUID)")
                continue
            }
            if let unknown = other.fields.keys.sorted().first(where: { !["screen", "lines", "every"].contains($0) }) {
                problems.append("data.\(shown): \(PartFinding.plain(unknown, limit: 40)) is not a screen entry's; it has screen, lines and every")
            }
            var lines = defaultLines
            let bounds = ScreenReader.Limits().lines
            if let given = other.fields["lines"] {
                if case .number(let n) = given, n.rounded() == n, n >= Double(bounds.lowerBound), n <= Double(bounds.upperBound) {
                    lines = Int(n)
                } else {
                    problems.append("data.\(shown): lines is a whole number from \(bounds.lowerBound) to \(bounds.upperBound); it reads \(defaultLines)")
                }
            }
            var every: Int?
            if let given = other.fields["every"] {
                if let seconds = seconds(given) {
                    if seconds < everyFloor {
                        problems.append("data.\(shown): every is \(everyFloor)s at least; it reads every \(everyFloor)s")
                    }
                    every = max(seconds, everyFloor)
                } else {
                    problems.append("data.\(shown): every is a time, as \"2s\", \"30s\" or \"5m\"; it reads only when shown and on data.refresh")
                }
            }
            entries.append(Entry(key: other.key, which: which, lines: lines, every: every))
        }
        return (entries, problems)
    }

    /// `"2s"`, `"5m"`, `"1h"` or a whole number of seconds, at most a day; 0 is a time too, under every floor.
    static func seconds(_ value: JSONValue) -> Int? {
        let seconds: Int?
        switch value {
        case .number(let n) where n.rounded() == n && n >= 0 && n <= 86_400: seconds = Int(n)
        case .string(let text):
            guard let unit = text.last, let n = Int(text.dropLast()), n >= 0, n <= 86_400, text.dropLast().allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            switch unit {
            case "s": seconds = n
            case "m": seconds = n * 60
            case "h": seconds = n * 3600
            default: seconds = nil
            }
        default: seconds = nil
        }
        return seconds.flatMap { $0 <= 86_400 ? $0 : nil }
    }

    /// What one copy's clock reads for: the same while it runs; anything else starts it over.
    struct Spec: Equatable {
        let mod: String
        let project: String
        let window: AnyHashable?
        let entries: [Entry]
        let manifest: PartManifest
    }

    private weak var manager: PartsManager?
    let reader: ScreenReader
    var now: () -> Date = { Date() }
    /// Waits this many seconds; throws when the wait is cancelled. Tests put a clock of their own here.
    var sleep: @MainActor (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }

    private(set) var specs: [String: Spec] = [:]
    private var loops: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    /// What each copy's entries read last, by key.
    private var values: [String: [String: JSONValue]] = [:]
    private var versions: [String: Int] = [:]
    /// When each copy's entry is due next; one asked by a refresh is due now.
    private var due: [String: [String: Date]] = [:]
    private var lastRefresh: [String: Date] = [:]
    /// The read each mod's problems were written for: once per version.
    private var said: [String: ModData.Read] = [:]
    /// Each project a mod was let read, by mod and the project's real folder: when its grant there is gone (the yes
    /// taken back), what the mod kept and shared is forgotten (`PartsManager.yesTakenBack`).
    private var admitted: Set<[String]> = []
    /// The refusal last written to each copy's `.log`, so a sync doesn't write the same line again.
    private var refusalSaid: [String: String] = [:]
    /// Reads made, by copy (tests read it).
    private(set) var reads: [String: Int] = [:]

    init(_ manager: PartsManager, reader: ScreenReader) {
        self.manager = manager
        self.reader = reader
    }

    // MARK: Each manager's feed

    private static var feeds: [ObjectIdentifier: ModScreenFeed] = [:]

    static func register(_ manager: PartsManager) {
        guard let reader = ScreenReader.of(manager) else { return }
        let feed = ModScreenFeed(manager, reader: reader)
        feeds[ObjectIdentifier(manager)] = feed
        manager.provide(ModDataProvider(version: { feed.version(of: $0) }, values: { feed.values(for: $0) }))
        manager.whenSynced { feed.synced() }
        manager.whenUnloaded { feed.forget($0) }
        // A screen entry's key is taken here even when it read nothing now (asked again too soon, no yes): it is no
        // run's, so the view's runs aren't told of it.
        manager.whenRefreshed { [weak manager] _, copy, key in
            let read = feed.refresh(copy, key: key)
            guard let key else { return read }
            return manager?.modCopy(copy)?.read.others.contains { $0.kind == "screen" && $0.key == key } ?? read
        }
    }

    static func of(_ manager: PartsManager) -> ModScreenFeed? { feeds[ObjectIdentifier(manager)] }

    // MARK: What a copy gets

    func version(of copy: ModCopy) -> Int { versions[copy.name] ?? 0 }

    /// Each screen entry's last read, `{}` until one came or while it can't read.
    func values(for copy: ModCopy) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        for other in copy.read.others where other.kind == "screen" {
            out[other.key] = values[copy.name]?[other.key] ?? .object([:])
        }
        return out
    }

    // MARK: When it reads

    /// What may read was worked out again: the clocks of copies that may read now start, the others stop.
    func synced() {
        guard let manager else { return }
        var next: [String: Spec] = [:]
        for name in manager.isStopped ? [] : manager.shownCopies {
            guard let copy = manager.modCopy(name), copy.read.others.contains(where: { $0.kind == "screen" }) else { continue }
            let (entries, problems) = Self.entries(copy.read)
            if said[copy.mod] != copy.read {
                said[copy.mod] = copy.read
                for problem in problems { PartFiles.log(problem + "\n", for: copy.mod, in: manager.folder) }
            }
            guard !manager.feed.asleep, !entries.isEmpty, let project = copy.project else { continue }
            // The yes, the project's root and the log are checked here, on every sync, never on every read.
            if let refusal = reader.admit(copy.manifest, project: project, place: place(project)) {
                // Said in `.log` once per copy and reason, again only after it changed.
                if refusalSaid[name] != refusal {
                    refusalSaid[name] = refusal
                    PartFiles.log("data: no screen is read in \(PartFinding.plain(place(project), limit: 60)): \(refusal)\n", for: copy.mod, in: manager.folder)
                }
                continue
            }
            refusalSaid[name] = nil
            if let real = manager.projectFolder?(project).flatMap(RealPath.of) { admitted.insert([copy.mod, real]) }
            next[name] = Spec(mod: copy.mod, project: project, window: copy.window, entries: entries, manifest: copy.manifest)
        }
        let shown = Set(manager.shownCopies)
        refusalSaid = refusalSaid.filter { shown.contains($0.key) }
        for (name, spec) in specs where next[name] != spec { stop(name) }
        for (name, spec) in next where specs[name] != spec { start(name, spec) }
        takenBack()
    }

    /// A project the mod read in whose grant is gone: the person took the yes back (a pause or Don't allow keeps it).
    private func takenBack() {
        guard let manager, let store = manager.broker?.store else { return }
        for pair in admitted where store.grant(mod: pair[0], project: pair[1]) == nil {
            admitted.remove(pair)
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
        // What it read is no one's once it can't read: off screen, no yes, asleep.
        if values.removeValue(forKey: name) != nil {
            versions[name, default: 0] += 1
            manager?.providedDataChanged(copies: [name])
        }
        if !specs.values.contains(where: { $0.mod == spec.mod }) { reader.flush(mod: spec.mod) }
    }

    /// The mod is gone: nothing of it reads or is kept.
    func forget(_ mod: String) {
        for (name, spec) in specs where spec.mod == mod { stop(name) }
        said[mod] = nil
        admitted = admitted.filter { $0[0] != mod }
        reader.flush(mod: mod)
    }

    /// `data.refresh` for this copy: the entry with `key` (all of them when nil) reads now. False when nothing did: no
    /// such entry, it can't read now, or it was asked within `refreshGap`.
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

    /// Whether a copy's clock runs (tests read it).
    func ticking(_ name: String) -> Bool { loops[name] != nil }

    private func loop(_ name: String) async {
        while !Task.isCancelled, let spec = specs[name] {
            // Coral stopped reading the folder: nothing of a view's runs on its own after it.
            guard manager?.isStopped == false else { return }
            let time = now()
            for entry in spec.entries {
                guard let at = due[name]?[entry.key], at <= time else { continue }
                readOnce(name, spec, entry)
                due[name]?[entry.key] = entry.every.map { time.addingTimeInterval(Double($0)) } ?? .distantFuture
            }
            guard let next = due[name]?.values.min(), next < .distantFuture else { return }
            do { try await sleep(max(0, next.timeIntervalSince(now()))) } catch { return }
        }
    }

    private func readOnce(_ name: String, _ spec: Spec, _ entry: Entry) {
        guard let manager else { return }
        reads[name, default: 0] += 1
        let tabs = reader.read(mod: spec.manifest, project: spec.project, place: place(spec.project), window: spec.window, which: entry.which,
                               lines: entry.lines) ?? [:]
        let old = values[name]?[entry.key]
        // The same text read again keeps when it was first read: no draw for a clock that saw nothing new.
        guard old.map(Self.withoutTimes) != Self.withoutTimes(.object(tabs)) else { return }
        values[name, default: [:]][entry.key] = .object(tabs)
        versions[name, default: 0] += 1
        manager.providedDataChanged(copies: [name])
    }

    /// An entry's value with every tab's `at` left out.
    static func withoutTimes(_ value: JSONValue) -> JSONValue {
        guard case .object(let tabs) = value else { return value }
        return .object(tabs.mapValues { tab in
            guard case .object(var fields) = tab else { return tab }
            fields["at"] = nil
            return .object(fields)
        })
    }
}
