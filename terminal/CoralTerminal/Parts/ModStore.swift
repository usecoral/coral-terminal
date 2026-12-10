import AppKit
import CoralKit
import CoralParts
import Foundation
import GRDB

/// K4 · `localStorage` kept per copy (docs/39 section 4, Lane C). What a copy sets is kept in `terminal.sqlite`
/// (`mod_store`), by the mod, the copy's key (`copyKey`) and the key, and reaches the runner as `stored` in the copy's
/// data, so `getItem` reads it with no wait. Strings only, as the browser's; plain text in the database.
///
/// - Each mod's values are read once, into memory, with their bytes counted; a write changes memory and is written
///   through to the database within `flushDelay` (and when Coral quits). Nothing is read or summed per write.
/// - Quotas (section 4.3): a value at most `valueBytes`, a key 1 to `keyBytes` (as NFC), a mod's keys and values in all
///   at most `modBytes`. A write past one is refused and written to the mod's `.log` by the dispatcher. A mod whose
///   values could not be read keeps nothing until they can: a write is refused, never counted from zero.
/// - It needs no activation (section 1.2): a tick may keep where a canvas was scrolled to.
/// - Forgotten with the mod (`ModPowerStore.forgetKept`, from `PartBroker.forget`; memory by `whenRemoved`); taking a
///   yes back keeps it.
@MainActor
enum ModStore {
    nonisolated static let valueBytes = 64 * 1024
    nonisolated static let keyBytes = 1024
    nonisolated static let modBytes = 1024 * 1024
    /// The copy key of a view's own copy (docs/39 section 4.1).
    nonisolated static let ownCopy = "_"
    /// What `setShared` keeps under, beside the copies' own (`ModChannels`): no copy key starts with `~`. Its rows
    /// count toward `ModChannels.sharedBytes`, not `modBytes`.
    nonisolated static let sharedCopy = "~shared"
    /// The longest a write waits in memory before it is in the database.
    static var flushDelay = Duration.seconds(1)
    /// Posted to write every waiting value now (tests; Coral's quit uses `willTerminateNotification`).
    static let flushNow = Notification.Name("ModStore.flushNow")

    @discardableResult
    static func register(_ manager: PartsManager) -> Kept {
        let kept = Kept(manager)
        manager.handle("store.set") { effect, context in kept.set(effect, context) }
        manager.handle("store.remove") { effect, context in kept.remove(effect, context) }
        manager.provide(ModDataProvider(version: { kept.version(of: $0) }, values: { ["stored": kept.stored(for: $0)] }))
        manager.whenRemoved { kept.forget($0) }
        // A screens yes taken back (docs/39 section 7.2, Lane F): what the mod kept may hold what it read there.
        manager.whenYesTakenBack { kept.forgetValues($0) }
        for name in [flushNow, NSApplication.willTerminateNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak kept] _ in
                MainActor.assumeIsolated { kept?.flush() }
            }
        }
        return kept
    }

    /// What a copy's values are kept under: the block's id in the layout; for a block with none, its place in the
    /// tree (`@_0_1`, the root `@_`, never the view's own `_`); for a menu, the notices and a pane's header, what it is
    /// without the window's serial (`@_m`, `@_n`, `@_h0`), so they keep across launches and windows; `_` for the view's
    /// own copy.
    nonisolated static func copyKey(block: String?) -> String {
        guard let block else { return ownCopy }
        // An id the layout gave it: lowercase letters, digits and dashes, never starting with `_`.
        guard block.hasPrefix("_") else { return block }
        for place in ["_m_", "_n_", "_h0_", "_h1_"] where block.hasPrefix(place) {
            let serial = block.dropFirst(place.count)
            if !serial.isEmpty, serial.allSatisfy(\.isASCII), serial.allSatisfy(\.isNumber) { return "@" + place.dropLast() }
        }
        return "@" + block
    }

    nonisolated static func copyKey(of copy: ModCopy) -> String { copyKey(block: copy.block) }

    /// A copy's key from its runner name, the way `ModCopy.block` is made from it.
    nonisolated static func copyKey(mod: String, name: String) -> String {
        copyKey(block: name.hasPrefix(mod + ".b.") ? String(name.dropFirst(mod.count + 3)) : nil)
    }

    /// The key as it is kept: NFC, so a key typed two ways is one key in the database too.
    nonisolated static func normalized(_ key: String) -> String { key.precomposedStringWithCanonicalMapping }

    /// Why `key` can't be kept under, if it can't.
    nonisolated static func problem(key: String) -> String? {
        guard !key.isEmpty, key.utf8.count <= keyBytes else { return "a key is 1 to \(keyBytes) bytes" }
        return nil
    }

    nonisolated static func bytes(_ key: String, _ value: String) -> Int { key.utf8.count + value.utf8.count }

    /// One manager's kept values: read once per mod, counted, written through.
    @MainActor
    final class Kept {
        private weak var manager: PartsManager?
        /// Where values go when the manager's broker has no database (a build or a test without one): memory only.
        private let memory = MemoryKeptStore()
        /// The store the cache below was read from: another one (a broker set later) starts the cache over.
        private var source: ModKeptStore?
        private struct Entry {
            var values: [String: [String: String]] = [:]
            var bytes = 0
        }
        private var cache: [String: Entry] = [:]
        /// What waits to be written, by mod, copy and key; nil removes.
        private var dirty: [String: [String: [String: String?]]] = [:]
        private var flushing: Task<Void, Never>?
        private var versions: [String: Int] = [:]
        /// Bumped when the store is another one (a broker set later): what was read from the last one is stale.
        private(set) var generation = 0

        init(_ manager: PartsManager) { self.manager = manager }

        private var store: ModKeptStore {
            let now = (manager?.broker?.store as? ModKeptStore) ?? memory
            if let source, source !== now {
                flush()
                cache = [:]
                generation += 1
            }
            source = now
            return now
        }

        /// The mod's values, read once; nil when they could not be read (it then keeps nothing new).
        private func entry(_ mod: String) -> Entry? {
            let store = store
            if let entry = cache[mod] { return entry }
            guard let read = try? store.keptAll(mod: mod) else { return nil }
            var entry = Entry(values: read)
            entry.bytes = read.filter { $0.key != ModStore.sharedCopy }.values.reduce(0) { $0 + $1.reduce(0) { $0 + ModStore.bytes($1.key, $1.value) } }
            cache[mod] = entry
            return entry
        }

        func version(of copy: ModCopy) -> Int { versions[copy.mod, default: 0] }

        func stored(for copy: ModCopy) -> JSONValue {
            .object((entry(copy.mod)?.values[ModStore.copyKey(of: copy)] ?? [:]).mapValues(JSONValue.string))
        }

        func set(_ effect: ModEffect, _ context: ModEffectContext) -> ModEffectOutcome {
            guard let raw = effect.args["key"]?.string, let value = effect.args["value"]?.string else { return .refused("a key and a text value") }
            let key = ModStore.normalized(raw)
            if let problem = ModStore.problem(key: key) { return .refused(problem) }
            guard value.utf8.count <= ModStore.valueBytes else { return .refused("a kept value is at most \(ModStore.valueBytes / 1024) KB") }
            guard var entry = entry(context.mod) else { return .refused("what it kept could not be read, so nothing new is kept") }
            let copy = ModStore.copyKey(mod: context.mod, name: context.copy)
            let old = entry.values[copy]?[key]
            if old == value { return .done }
            let total = entry.bytes - (old.map { ModStore.bytes(key, $0) } ?? 0) + ModStore.bytes(key, value)
            guard total <= ModStore.modBytes else { return .refused("a mod keeps at most \(ModStore.modBytes / 1024 / 1024) MB in all") }
            entry.values[copy, default: [:]][key] = value
            entry.bytes = total
            cache[context.mod] = entry
            changed(context.mod, copy: copy, key: key, value: value)
            return .done
        }

        func remove(_ effect: ModEffect, _ context: ModEffectContext) -> ModEffectOutcome {
            guard let raw = effect.args["key"]?.string else { return .refused("a key") }
            let key = ModStore.normalized(raw)
            if let problem = ModStore.problem(key: key) { return .refused(problem) }
            guard var entry = entry(context.mod) else { return .refused("what it kept could not be read, so nothing is removed") }
            let copy = ModStore.copyKey(mod: context.mod, name: context.copy)
            guard let old = entry.values[copy]?[key] else { return .done }
            entry.values[copy]?[key] = nil
            if entry.values[copy]?.isEmpty == true { entry.values[copy] = nil }
            entry.bytes -= ModStore.bytes(key, old)
            cache[context.mod] = entry
            changed(context.mod, copy: copy, key: key, value: nil)
            return .done
        }

        // MARK: shared, kept

        /// What the mod shared in an earlier launch, by key, as each value's JSON; nil when it can't be read.
        func shared(_ mod: String) -> [String: String]? {
            _ = store  // first, so a switch of store shows in `generation` before the caller reads it
            return entry(mod).map { $0.values[ModStore.sharedCopy] ?? [:] }
        }

        /// Keeps one shared value (its JSON), or forgets it (nil): written with the rest, within `flushDelay`. The
        /// copies are drawn again by `ModChannels`, which holds the values; nothing here counts them.
        func keepShared(_ mod: String, key: String, json: String?) {
            guard var entry = entry(mod) else { return }
            if entry.values[ModStore.sharedCopy]?[key] == json { return }
            entry.values[ModStore.sharedCopy, default: [:]][key] = json
            if entry.values[ModStore.sharedCopy]?.isEmpty == true { entry.values[ModStore.sharedCopy] = nil }
            cache[mod] = entry
            dirty[mod, default: [:]][ModStore.sharedCopy, default: [:]][key] = .some(json)
            schedule()
        }

        /// The mod is gone: the database forgot its rows already (`PartBroker.forget`); what waited to be written and
        /// what memory held go too, so nothing of it is written back.
        func forget(_ mod: String) {
            cache[mod] = nil
            dirty[mod] = nil
            memory.forget(mod: mod)
            versions[mod, default: 0] += 1
        }

        /// Forgets every value the mod kept, in memory and in the database, but nothing else of it (its picked folders,
        /// its grants): a yes taken back for what it may have kept (docs/39 section 7.2).
        func forgetValues(_ mod: String) {
            let store = store
            let rows = (try? store.keptAll(mod: mod)) ?? [:]
            var gone = rows.flatMap { copy, values in values.keys.map { ModKeptChange(mod: mod, copy: copy, key: $0, value: nil) } }
            for (copy, values) in dirty[mod] ?? [:] { for key in values.keys where rows[copy]?[key] == nil { gone.append(ModKeptChange(mod: mod, copy: copy, key: key, value: nil)) } }
            dirty[mod] = nil
            cache[mod] = Entry()
            if !gone.isEmpty { try? store.write(gone) }
            versions[mod, default: 0] += 1
            manager?.providedDataChanged()
        }

        /// Every mod (the launch's first scan found its folder gone).
        func forgetAll(except kept: Set<String>) {
            for mod in Set(cache.keys).union(dirty.keys) where !kept.contains(mod) { forget(mod) }
        }

        /// Writes what waits, in one transaction. What could not be written stays in memory and is tried again.
        func flush() {
            flushing?.cancel()
            flushing = nil
            guard !dirty.isEmpty, let target = source else { return }
            var changes: [ModKeptChange] = []
            for (mod, copies) in dirty {
                for (copy, keys) in copies {
                    for (key, value) in keys { changes.append(ModKeptChange(mod: mod, copy: copy, key: key, value: value)) }
                }
            }
            do {
                try target.write(changes)
                dirty = [:]
            } catch {
                schedule()
            }
        }

        private func schedule() {
            guard flushing == nil else { return }
            let delay = ModStore.flushDelay
            flushing = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                self?.flushing = nil
                self?.flush()
            }
        }

        private func changed(_ mod: String, copy: String, key: String, value: String?) {
            dirty[mod, default: [:]][copy, default: [:]][key] = .some(value)
            schedule()
            versions[mod, default: 0] += 1
            guard let manager else { return }
            // Only the copies of this mod: another mod's data never changed.
            let copies = manager.shownCopies.filter { manager.modCopy($0)?.mod == mod }
            if !copies.isEmpty { manager.providedDataChanged(copies: Set(copies)) }
        }
    }
}

/// One kept value written or removed (nil).
struct ModKeptChange: Equatable, Sendable {
    let mod: String
    let copy: String
    let key: String
    let value: String?
}

/// Where kept values live: `terminal.sqlite` (`mod_store`) in the app, memory in a build or a test without it.
protocol ModKeptStore: AnyObject, Sendable {
    /// Everything one mod kept, by copy and key. Throws when it can't be read.
    func keptAll(mod: String) throws -> [String: [String: String]]
    /// Writes every change at once, or none.
    func write(_ changes: [ModKeptChange]) throws
}

final class MemoryKeptStore: ModKeptStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: [String: [String: String]]] = [:]

    func keptAll(mod: String) throws -> [String: [String: String]] { lock.withLock { values[mod] ?? [:] } }

    func write(_ changes: [ModKeptChange]) throws {
        lock.withLock {
            for change in changes {
                values[change.mod, default: [:]][change.copy, default: [:]][change.key] = change.value
                if values[change.mod]?[change.copy]?.isEmpty == true { values[change.mod]?[change.copy] = nil }
            }
        }
    }

    func forget(mod: String) { lock.withLock { values[mod] = nil } }
}

extension TerminalDatabase: ModKeptStore {
    func keptAll(mod: String) throws -> [String: [String: String]] {
        let rows = try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT copy, key, value FROM mod_store WHERE mod = ?", arguments: [mod])
        }
        var values: [String: [String: String]] = [:]
        for row in rows { values[row["copy"], default: [:]][row["key"]] = row["value"] as String }
        return values
    }

    func write(_ changes: [ModKeptChange]) throws {
        let now = Date().timeIntervalSince1970
        try writer.write { db in
            for change in changes {
                if let value = change.value {
                    try db.execute(sql: """
                        INSERT INTO mod_store (mod, copy, key, value, updated) VALUES (?, ?, ?, ?, ?)
                        ON CONFLICT (mod, copy, key) DO UPDATE SET value = excluded.value, updated = excluded.updated
                        """, arguments: [change.mod, change.copy, change.key, value, now])
                } else {
                    try db.execute(sql: "DELETE FROM mod_store WHERE mod = ? AND copy = ? AND key = ?", arguments: [change.mod, change.copy, change.key])
                }
            }
        }
    }
}
