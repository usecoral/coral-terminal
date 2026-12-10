import CoralKit
import CoralParts
import Foundation

/// K7 · the `file`, `list` and `watch` entries of a view's `data`, and `watchFolder` (docs/39 section 6.1, Lane E), in
/// the style of `ModDataFeed`. Everything is read through `ModFiles`, under its rules and limits.
///
/// - `readme: { file: "README.md", parse: "text" }`: the text (`null` until read, or when it can't be), read when a copy
///   shows in a project and again when it changes on disk; `in` and `parse` as `readFile`'s.
/// - `docs: { list: "docs/*.md" }`: `[{ path, size, modified }]`, `[]` until read.
/// - `src: { watch: "src/" }`: `{ seq, paths }`, `seq` going up on each change under the folder, `paths` what changed.
/// - `watchFolder(path, { in, onChange })`: `onEvent(onChange, { id, paths, truncated })` after each change, until
///   `unwatch(id)`, the copy starts over or its project changes.
///
/// At most 16 watches a mod (`watchFolder` and `watch` entries together). Changes are gathered for 250 ms and told
/// once; `.git` and what the mod may not read are never told. A runtime that starts over counts its ids from `w1`
/// again, so a copy's watches end when it does (`PartsManager.CopyChange.restarted`), and an id that comes again
/// is taken for the same.
@MainActor
final class ModFileFeed {
    /// One `watchFolder`.
    private final class Watch {
        let key: String
        let mod: String
        let copy: String
        let id: String
        let project: String?
        let manifest: PartManifest
        let root: ModFiles.Root
        let folder: [String]
        let onChange: String
        let answer: @MainActor (String, JSONValue) -> Bool
        var watcher: FolderWatcher?
        var pending: Set<String> = []
        var dropped = 0
        var flush: Task<Void, Never>?

        init(key: String, mod: String, copy: String, id: String, project: String?, manifest: PartManifest, root: ModFiles.Root, folder: [String],
             onChange: String, answer: @escaping @MainActor (String, JSONValue) -> Bool) {
            self.key = key
            self.mod = mod
            self.copy = copy
            self.id = id
            self.project = project
            self.manifest = manifest
            self.root = root
            self.folder = folder
            self.onChange = onChange
            self.answer = answer
        }
    }

    /// A mod's data entries in one project (or none, for one that reads only its own folder).
    struct Target: Hashable {
        let mod: String
        let project: String?
    }

    /// What a target's entries hold now, and the watchers that keep them so.
    private final class Feed {
        var version = 1
        var values: [String: JSONValue] = [:]
        var watchers: [String: FolderWatcher] = [:]
        /// Each root's folder, by its real path, resolved once when the feed starts (and again on a yes given or taken).
        var roots: [String: ModFiles.Root] = [:]
        /// Each entry's root, and its path as the disk has it (links and letter case resolved): what a change is matched
        /// against.
        var entryRoot: [String: String] = [:]
        var resolved: [String: [String]] = [:]
        var dirty: Set<String> = []
        var flush: Task<Void, Never>?
        var retry: Task<Void, Never>?
        var grantsSeen = -1
        /// The paths changed under each `watch` entry since its last read: this feed's own, never another mod's.
        var pending: [String: Set<String>] = [:]
    }

    private weak var manager: PartsManager?
    private let files: ModFiles
    private var watches: [String: Watch] = [:]
    private var highest: [String: Int] = [:]
    private var feeds: [Target: Feed] = [:]

    private static let instances = NSMapTable<PartsManager, ModFileFeed>.weakToStrongObjects()

    init(manager: PartsManager, files: ModFiles) {
        self.manager = manager
        self.files = files
    }

    static func of(_ manager: PartsManager) -> ModFileFeed? { instances.object(forKey: manager) }

    static func register(_ manager: PartsManager) {
        guard let files = ModFiles.of(manager) else { return }
        let feed = ModFileFeed(manager: manager, files: files)
        instances.setObject(feed, forKey: manager)
        manager.handle("file.watch") { [weak feed] effect, context in feed?.watch(effect, context) ?? .refused("Coral is closing") }
        manager.handle("file.unwatch") { [weak feed] effect, context in feed?.unwatch(effect, context) ?? .refused("Coral is closing") }
        manager.provide(ModDataProvider(
            version: { [weak feed] copy in feed?.version(copy) ?? 0 },
            values: { [weak feed] copy in feed?.values(copy) ?? [:] }))
        manager.observeCopies { [weak feed] change in
            switch change {
            case .synced: feed?.sync()
            case .restarted(let copy): feed?.restarted(copy)
            case .removed(let mod), .unloaded(let mod): feed?.removed(mod)
            }
        }
    }

    // MARK: watchFolder

    func watch(_ effect: ModEffect, _ context: ModEffectContext) -> ModEffectOutcome {
        guard let key = ModEffectShape.watchKey(effect, in: context), let id = effect.args["id"]?.string else { return .refused("no id") }
        // The runner counts `w1`, `w2`, … from its start: an id at or under the last one seen is a runtime that started
        // over without being told here (a reload of every mod after the runner's process ended).
        if let number = Int(id.dropFirst()), id.hasPrefix("w") {
            if number <= highest[context.copy, default: 0] { restarted(context.copy) }
            highest[context.copy] = number
        }
        guard let onChange = effect.args["onChange"]?.string else { return .refused("watchFolder needs onChange, the event that hears each change") }
        // K12a: herdr's `on`, this Mac only.
        if let other = ModMachine.refusal(effect.args["on"], key: "on") { return .refused(other) }
        guard watchCount(context.mod) - (watches[key] == nil ? 0 : 1) < ModFileRules.watchesPerMod else {
            return .refused("a mod watches at most \(ModFileRules.watchesPerMod) folders; unwatch one first")
        }
        guard let place = ModFilePlace(effect.args["in"]?.string ?? "project"), !isDropped(place) else {
            return .refused("in is \"project\", \"data\" or \"picked:<id>\" for a watch")
        }
        let path = effect.args["path"]?.string ?? ""
        let resolved = files.root(place, mod: context.manifest, project: context.project).flatMap { root in
            files.readable(path, in: root, folder: true).map { (root, $0) }
        }
        if place == .project { files.noteProject(mod: context.mod, power: "reads.files", summary: "watch " + path, resolved.map { _ in 0 }) }
        let root: ModFiles.Root, folder: [String]
        switch resolved {
        case .failure(let refusal): return .refused(refusal.reason)
        case .success(let found): (root, folder) = found
        }
        let url = URL(fileURLWithPath: root.path + (folder.isEmpty ? "" : "/" + folder.joined(separator: "/")), isDirectory: true)
        var info = stat()
        // Not through a link: the data folder's parts are as given, and a project's are already resolved.
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return .refused("not a folder (a link is never watched through)") }
        drop(key)
        let watch = Watch(key: key, mod: context.mod, copy: context.copy, id: id, project: context.project, manifest: context.manifest, root: root, folder: folder,
                          onChange: onChange, answer: context.answer)
        watch.watcher = FolderWatcher(url) { [weak self, weak watch] paths in
            guard let self, let watch else { return }
            self.changed(watch, paths)
        }
        guard watch.watcher != nil else { return .refused("the folder can't be watched") }
        watches[key] = watch
        return .done
    }

    func unwatch(_ effect: ModEffect, _ context: ModEffectContext) -> ModEffectOutcome {
        guard let key = ModEffectShape.watchKey(effect, in: context) else { return .refused("no id") }
        drop(key)
        return .done
    }

    private func isDropped(_ place: ModFilePlace) -> Bool {
        if case .dropped = place { return true }
        return false
    }

    /// The folders `mod` watches: its `watchFolder`s and, while its entries are read, its `watch` entries.
    private func watchCount(_ mod: String) -> Int {
        let entries = feeds.keys.contains { $0.mod == mod } ? (manager?.modCopy(mod)?.read.others.filter { $0.kind == "watch" }.count ?? 0) : 0
        return watches.values.filter { $0.mod == mod }.count + min(entries, ModFileRules.watchesPerMod)
    }

    private func drop(_ key: String) {
        guard let watch = watches.removeValue(forKey: key) else { return }
        watch.flush?.cancel()
        watch.watcher = nil
    }

    /// For tests: how many folders a copy watches now.
    func watching(copy: String) -> Int { watches.values.filter { $0.copy == copy }.count }

    /// The paths under `watch`'s folder the mod may hear about, from what FSEvents said, gathered and told once.
    private func changed(_ watch: Watch, _ paths: [String]) {
        let told = tellable(paths, root: watch.root, under: watch.folder)
        guard !told.isEmpty else { return }
        // Held to 1,000 paths a batch, the rest only counted: a large install under a watch stays a small event.
        for path in told where watch.pending.count < 1_000 { watch.pending.insert(path) }
        watch.dropped += max(told.count - 1_000, 0)
        guard watch.flush == nil else { return }
        watch.flush = Task { [weak self, weak watch] in
            try? await Task.sleep(for: ModFileRules.coalesce)
            guard let self, let watch, !Task.isCancelled else { return }
            watch.flush = nil
            let pending = watch.pending.sorted(), more = watch.dropped > 0
            watch.pending = []
            watch.dropped = 0
            self.deliver(watch, pending, more: more)
        }
    }

    private func deliver(_ watch: Watch, _ paths: [String], more: Bool = false) {
        // Only with its yes there still (a project's), and while the copy is the same version in the same project, which
        // `answer` holds to: false from it ends the watch.
        // A picked folder is resolved again too: one moved or swapped for a link since is not what the person picked.
        if watch.root.place != .data, case .failure = files.root(watch.root.place, mod: watch.manifest, project: watch.project) { return drop(watch.key) }
        let shown = Array(paths.prefix(200))
        let payload: JSONValue = .object(["id": .string(watch.id), "paths": .array(shown.map(JSONValue.string)),
                                          "truncated": .bool(more || paths.count > shown.count)])
        if !watch.answer(watch.onChange, payload) { drop(watch.key) }
    }

    /// What of `paths` (absolute, as FSEvents says them) is inside `root` under `folder` and may be told: never `.git`,
    /// what the deny list holds, Coral's own write in progress, or what the mod's glob doesn't cover. Relative, sorted.
    func tellable(_ paths: [String], root: ModFiles.Root, under folder: [String]) -> [String] {
        var told: Set<String> = []
        // FSEvents can say 100,000 paths at once (an install): only the first 5,000 of a batch are looked at.
        for path in paths.prefix(5_000) {
            // FSEvents says real paths; only one that doesn't start with the folder's is resolved (a gone file, by its folder).
            let real = path.hasPrefix(root.path + "/") ? path
                : RealPath.of((path as NSString).deletingLastPathComponent).map { $0 + "/" + (path as NSString).lastPathComponent } ?? path
            guard real.hasPrefix(root.path + "/") else { continue }
            let parts = real.dropFirst(root.path.count + 1).split(separator: "/").map(String.init)
            guard parts.count > folder.count, Array(parts.prefix(folder.count)) == folder,
                  !parts.contains(where: { ModFileRules.fold($0) == ".git" || ModFileRules.readDenied($0) || $0.hasPrefix(".coral-write-") }) else { continue }
            if let grants = root.grants, !ModFileRules.covers(grants.reads, parts) { continue }
            told.insert(parts.joined(separator: "/"))
        }
        return told.sorted()
    }

    // MARK: The copies' lives

    func restarted(_ copy: String) {
        for key in watches.keys where watches[key]?.copy == copy { drop(key) }
        highest[copy] = nil
        // A mod's own copy starting over may be a new version, with other entries: its feeds start again from it.
        let stale = feeds.keys.filter { $0.mod == copy }
        for target in stale { stop(target) }
        if !stale.isEmpty { sync() }
    }

    func removed(_ mod: String) {
        for key in watches.keys where watches[key]?.mod == mod { drop(key) }
        highest = highest.filter { $0.key != mod && !$0.key.hasPrefix(mod + ".b.") }
        for target in feeds.keys where target.mod == mod { stop(target) }
    }

    // MARK: Data entries

    nonisolated static let kinds: Set<String> = ["file", "list", "watch"]

    private func entries(_ copy: ModCopy) -> [ModData.Other] { copy.read.others.filter { Self.kinds.contains($0.kind) } }

    func version(_ copy: ModCopy) -> Int {
        guard !entries(copy).isEmpty else { return 0 }
        return feeds[Target(mod: copy.mod, project: copy.project)]?.version ?? 0
    }

    func values(_ copy: ModCopy) -> [String: JSONValue] {
        let list = entries(copy)
        guard !list.isEmpty else { return [:] }
        let feed = feeds[Target(mod: copy.mod, project: copy.project)]
        var values: [String: JSONValue] = [:]
        for entry in list { values[entry.key] = feed?.values[entry.key] ?? Self.placeholder(entry) }
        return values
    }

    /// What an entry holds before it is read, and when it can't be: also what an edit's first draw gets (`PartTrial`).
    nonisolated static func placeholder(_ entry: ModData.Other) -> JSONValue {
        switch entry.kind {
        case "list": .array([])
        case "watch": .object(["seq": .number(0), "paths": .array([])])
        default: .null
        }
    }

    /// The placeholders of every `file`, `list` and `watch` entry of `read`, by key.
    nonisolated static func placeholders(_ read: ModData.Read) -> [String: JSONValue] {
        var values: [String: JSONValue] = [:]
        for entry in read.others where kinds.contains(entry.kind) { values[entry.key] = placeholder(entry) }
        return values
    }

    /// Which mods' entries are read now: a copy on screen in a project (or none), not off or asked about there.
    func sync() {
        guard let manager else { return }
        var active: [Target: ModCopy] = [:]
        for name in manager.shownCopies {
            guard let copy = manager.modCopy(name), !entries(copy).isEmpty, manager.gate(of: name) == .open else { continue }
            active[Target(mod: copy.mod, project: copy.project)] = copy
        }
        for target in feeds.keys where active[target] == nil { stop(target) }
        let grants = manager.broker?.grantsVersion ?? 0
        for (target, copy) in active {
            if let feed = feeds[target], feed.grantsSeen == grants { continue }
            if feeds[target] != nil { stop(target) }
            start(target, copy, grants: grants)
        }
    }

    private func stop(_ target: Target) {
        guard let feed = feeds.removeValue(forKey: target) else { return }
        feed.flush?.cancel()
        feed.retry?.cancel()
        feed.watchers = [:]
    }

    private func start(_ target: Target, _ copy: ModCopy, grants: Int) {
        let feed = Feed()
        feed.grantsSeen = grants
        feeds[target] = feed
        for entry in entries(copy) {
            guard let root = try? root(of: entry, copy).get() else { continue }
            feed.roots[root.path] = root
            feed.entryRoot[entry.key] = root.path
        }
        for path in feed.roots.keys {
            feed.watchers[path] = FolderWatcher(URL(fileURLWithPath: path, isDirectory: true)) { [weak self, weak feed] paths in
                guard let self, let feed else { return }
                self.changed(target, feed, root: path, paths)
            }
        }
        refresh(target, feed, keys: Set(entries(copy).map(\.key)), changed: [:])
    }

    private func root(of entry: ModData.Other, _ copy: ModCopy) -> Result<ModFiles.Root, BrokerRefusal> {
        guard let place = ModFilePlace(entry.fields["in"]?.string ?? "project") else {
            return .failure(BrokerRefusal("in is \"project\", \"data\" or \"picked:<id>\""))
        }
        if case .dropped = place { return .failure(BrokerRefusal("a dropped file is read with readFile, not a data entry")) }
        return files.root(place, mod: copy.manifest, project: copy.project)
    }

    /// A batch from one root's watcher: what may be told is worked out once, then matched against each entry's path
    /// as the disk has it.
    private func changed(_ target: Target, _ feed: Feed, root path: String, _ paths: [String]) {
        guard let root = feed.roots[path], let copy = copyOf(target) else { return }
        let told = tellable(paths, root: root, under: [])
        guard !told.isEmpty else { return }
        for entry in entries(copy) where feed.entryRoot[entry.key] == path {
            let hits: [String]
            switch entry.kind {
            case "file":
                // Before the first read nothing is resolved yet: any change in its folder reads it.
                guard let parts = feed.resolved[entry.key] else { hits = told; break }
                hits = told.filter { $0 == parts.joined(separator: "/") }
            default:
                let prefix = (feed.resolved[entry.key] ?? []).joined(separator: "/")
                hits = prefix.isEmpty ? told : told.filter { $0.hasPrefix(prefix + "/") }
            }
            guard !hits.isEmpty else { continue }
            feed.dirty.insert(entry.key)
            if entry.kind == "watch", feed.pending[entry.key, default: []].count < 1_000 { feed.pending[entry.key, default: []].formUnion(hits.prefix(1_000)) }
        }
        guard !feed.dirty.isEmpty, feed.flush == nil else { return }
        feed.flush = Task { [weak self, weak feed] in
            try? await Task.sleep(for: ModFileRules.coalesce)
            guard let self, let feed, !Task.isCancelled else { return }
            feed.flush = nil
            let dirty = feed.dirty, pending = feed.pending
            feed.dirty = []
            feed.pending = [:]
            self.refresh(target, feed, keys: dirty, changed: pending)
        }
    }

    private func copyOf(_ target: Target) -> ModCopy? {
        guard let manager else { return nil }
        return manager.shownCopies.lazy.compactMap { manager.modCopy($0) }.first { $0.mod == target.mod && $0.project == target.project }
    }

    /// One entry's read, as the file work hands it back.
    private struct Outcome: Sendable {
        var value: Result<JSONValue, BrokerRefusal>
        var resolved: [String]?
        var bytes = 0
        var listed = false
    }

    /// Reads `keys` again, the file work off the main thread, and tells the copies whose data changed. A read the minute's
    /// budget held back keeps the last value and is tried again when the minute is over.
    private func refresh(_ target: Target, _ feed: Feed, keys: Set<String>, changed: [String: Set<String>]) {
        guard let copy = copyOf(target), feeds[target] === feed else { return }
        var jobs: [(entry: ModData.Other, root: ModFiles.Root?, previous: JSONValue?)] = []
        for entry in entries(copy) where keys.contains(entry.key) {
            jobs.append((entry, feed.entryRoot[entry.key].flatMap { feed.roots[$0] }, feed.values[entry.key]))
        }
        let watched = Set(entries(copy).filter { $0.kind == "watch" }
            .prefix(ModFileRules.watchesPerMod - min(watches.values.filter { $0.mod == target.mod }.count, ModFileRules.watchesPerMod)).map(\.key))
        let room = files.room(for: copy.mod) ?? 0
        let mod = copy.mod
        let work = jobs.map { Job(entry: $0.entry, root: $0.root, previous: $0.previous) }
        Task { [weak self, weak feed] in
            let outcomes = await Self.readAll(work, changed: changed, watched: watched, room: room)
            guard let self, let feed, self.feeds[target] === feed else { return }
            self.apply(outcomes, jobs.map { ($0.entry, $0.root) }, target: target, feed: feed, mod: mod)
        }
    }

    private struct Job: Sendable {
        let entry: ModData.Other
        let root: ModFiles.Root?
        let previous: JSONValue?
    }

    /// Every entry's file work, off the main thread.
    @concurrent nonisolated private static func readAll(_ jobs: [Job], changed: [String: Set<String>], watched: Set<String>, room: Int) async -> [String: Outcome] {
        var outcomes: [String: Outcome] = [:]
        var left = room
        for job in jobs {
            outcomes[job.entry.key] = read(job.entry, job.root, previous: job.previous, changed: changed[job.entry.key] ?? [],
                                           watched: watched.contains(job.entry.key), room: left)
            left -= outcomes[job.entry.key]?.bytes ?? 0
        }
        return outcomes
    }

    /// The file work of one entry: no state, no main thread.
    nonisolated private static func read(_ entry: ModData.Other, _ root: ModFiles.Root?, previous: JSONValue?, changed: Set<String>,
                                         watched: Bool, room: Int) -> Outcome {
        guard let root else { return Outcome(value: .failure(BrokerRefusal("its folder can't be used here", counts: false))) }
        let path = entry.fields[entry.kind]?.string ?? ""
        switch entry.kind {
        case "file":
            guard let parse = ModData.Parse(rawValue: entry.fields["parse"]?.string ?? "text") else {
                return Outcome(value: .failure(BrokerRefusal("parse is \"text\", \"json\" or \"lines\"", counts: false)))
            }
            let resolved = try? root.readable(path).get()
            let loaded = root.load(path, room: room)
            let bytes = (try? loaded.get().count) ?? 0
            return Outcome(value: loaded.flatMap { ModFiles.parsed($0, parse, cap: ModData.valueBytes).map(\.value) }, resolved: resolved, bytes: bytes)
        case "list":
            let base = (try? ModFileRules.parts(path).get()).map { Array($0.prefix { !$0.contains("*") && !$0.contains("?") }.prefix(max($0.count - 1, 0))) }
            let listed = root.list(path).map { found -> JSONValue in
                .array(found.map { .object(["path": .string($0.parts.joined(separator: "/")), "size": .number(Double($0.size)),
                                            "modified": .string(ModData.iso($0.modified))]) })
            }
            return Outcome(value: listed, resolved: base, listed: true)
        default:
            guard watched else { return Outcome(value: .failure(BrokerRefusal("a mod watches at most \(ModFileRules.watchesPerMod) folders", counts: false))) }
            let resolved = root.readable(path, folder: true)
            guard case .success(let parts) = resolved else { return Outcome(value: resolved.map { _ in .null }) }
            let seq: Double = if case .number(let n)? = previous?["seq"] { n } else { 0 }
            guard let previous, !changed.isEmpty else {
                return Outcome(value: .success(previous ?? .object(["seq": .number(0), "paths": .array([])])), resolved: parts)
            }
            return Outcome(value: .success(.object(["seq": .number(seq + 1), "paths": .array(changed.sorted().prefix(200).map(JSONValue.string))])),
                           resolved: parts)
        }
    }

    /// Back on the main actor: the minute's bytes, the power log (coalesced, never toward the pause), the values.
    private func apply(_ outcomes: [String: Outcome], _ jobs: [(entry: ModData.Other, root: ModFiles.Root?)], target: Target, feed: Feed, mod: String) {
        guard let manager else { return }
        var any = false
        var retry = false
        for (entry, root) in jobs {
            guard let outcome = outcomes[entry.key] else { continue }
            if let resolved = outcome.resolved { feed.resolved[entry.key] = resolved }
            let path = entry.fields[entry.kind]?.string ?? ""
            let said = Self.said(outcome.value)
            let logged = shouldLog(target, entry.key, said)
            if let root, entry.kind != "watch" {
                if outcome.listed {
                    files.finishList(path, in: root, mod: mod, outcome.value.map { _ in 0 }, logged: logged, scheduled: true)
                } else {
                    files.finishRead(path, in: root, mod: mod, outcome.value.map { _ in outcome.bytes }, logged: logged, scheduled: true)
                }
            }
            let value: JSONValue
            switch outcome.value {
            case .success(let found): value = found
            case .failure(let refusal) where refusal.retryable:
                // Held back by the minute's budget: the last good value stays until it is read again.
                retry = true
                continue
            case .failure(let refusal):
                if logged { PartFiles.log("data.\(entry.key) was not read: \(PartFinding.plain(refusal.reason, limit: 200))\n", for: mod, in: manager.folder) }
                value = Self.placeholder(entry)
            }
            if feed.values[entry.key] != value {
                feed.values[entry.key] = value
                any = true
            }
        }
        if retry {
            for (entry, _) in jobs where outcomes[entry.key].map({ if case .failure(let r) = $0.value { r.retryable } else { false } }) == true {
                feed.dirty.insert(entry.key)
            }
            if feed.retry == nil {
                feed.retry = Task { [weak self, weak feed] in
                    try? await Task.sleep(for: .seconds(61))
                    guard let self, let feed, !Task.isCancelled else { return }
                    feed.retry = nil
                    let dirty = feed.dirty
                    feed.dirty = []
                    self.refresh(target, feed, keys: dirty, changed: [:])
                }
            }
        }
        guard any else { return }
        feed.version += 1
        manager.providedDataChanged(copies: Set(manager.shownCopies.filter { manager.modCopy($0)?.mod == target.mod }))
    }

    private static func said(_ value: Result<JSONValue, BrokerRefusal>) -> String {
        switch value {
        case .success: "ok"
        case .failure(let refusal): refusal.reason
        }
    }

    /// The last line written for each entry's reads, by mod, project and key, kept across a feed's restarts: the same
    /// outcome again within an hour is not written again.
    private var logged: [String: (at: Date, outcome: String)] = [:]

    private func shouldLog(_ target: Target, _ key: String, _ outcome: String) -> Bool {
        let id = [target.mod, target.project ?? "", key].joined(separator: "\u{0}"), now = Date()
        if let last = logged[id], last.outcome == outcome, now.timeIntervalSince(last.at) < 3600 { return false }
        logged[id] = (now, outcome)
        if logged.count > 4_096 { logged = logged.filter { now.timeIntervalSince($0.value.at) < 3600 } }
        return true
    }
}
