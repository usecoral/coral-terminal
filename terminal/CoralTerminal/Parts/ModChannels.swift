import CoralKit
import CoralParts
import Foundation

/// K4 · `shared` within one mod and channels between mods (docs/39 sections 4.1 to 4.3, Lane C).
///
/// - `setShared(key, value)`: every copy of the same mod reads it back as `data.shared[key]` (`shared(key)`); no other
///   mod sees it (section 4.2: herdr's is every mod's). `null` forgets the key. At most `sharedBytes` per mod. Kept
///   across restarts as herdr keeps it (a gallery mod's watchlist lives there): each value's JSON in `mod_store` under
///   `ModStore.sharedCopy`, written with `localStorage` (`ModStore.Kept`), read back the first time the mod's copies
///   need it. Forgotten with the mod, and when a screens yes is taken back, as `localStorage` is.
/// - Channels are memory only: gone when Coral quits.
/// - A channel is its publisher's: named `<its id>/<name>`, published only by that mod and only when it declares it
///   under `channels.publish`. A value stays in the project of the copy that published it: a copy of a mod that
///   declares it under `channels.subscribe`, shown in that project and with its yes there (subscribing is on the
///   card), reads the last value as `data.channels[channel]` (`null` until one came). A value is at most
///   `channelBytes`, a mod's values in all at most `publishedBytes`; a channel takes a value every `channelSpacing` and
///   a mod every `modSpacing`, the latest waiting winning. A value goes when its publisher is off, paused or without its
///   yes there, or a new version no longer publishes on it. A channel carries no power and no activation.
/// - Neither needs an activation (section 1.2).
@MainActor
enum ModChannels {
    nonisolated static let sharedBytes = 256 * 1024
    nonisolated static let channelBytes = 64 * 1024
    nonisolated static let publishedBytes = 256 * 1024
    nonisolated static let perSecond = 10
    nonisolated static let keyBytes = 1024

    static func register(_ manager: PartsManager, kept: ModStore.Kept? = nil) {
        let state = State(manager, kept: kept)
        manager.handle("shared.set") { effect, context in state.setShared(effect, context) }
        manager.handle("channel.publish") { effect, context in state.publish(effect, context) }
        manager.provide(ModDataProvider(version: { state.version(of: $0) }, values: { state.values(for: $0) }))
        manager.whenUnloaded { state.forget($0) }
        // A screens yes taken back (docs/39 section 7.2, Lane F): what it shared may hold what it read.
        manager.whenYesTakenBack { state.forget($0) }
        manager.whenSynced { state.synced() }
    }

    /// The size a value takes as data: its JSON.
    nonisolated static func bytes(_ value: JSONValue) -> Int { RunnerCoding.encode(value).count }

    @MainActor
    final class State {
        /// A channel's value lives in one project.
        struct Slot: Hashable {
            let channel: String
            let project: String
        }

        struct Value: Equatable {
            let value: JSONValue
            let from: String
            let bytes: Int
        }

        private weak var manager: PartsManager?
        /// Where shared values are kept across restarts; nil keeps them in memory only (a test of channels alone).
        private let kept: ModStore.Kept?
        /// The mods whose kept values were read into `shared`, from the store of `kept`'s `loadedFrom` generation.
        private var loaded: Set<String> = []
        private var loadedFrom = 0
        /// Each mod's shared values, by key, with each one's bytes and the mod's total.
        private var shared: [String: [String: JSONValue]] = [:]
        private var sharedSizes: [String: [String: Int]] = [:]
        private var sharedTotal: [String: Int] = [:]
        private var sharedVersion: [String: Int] = [:]
        /// Each channel's last value in each project, and the bytes each mod's values take.
        private(set) var values: [Slot: Value] = [:]
        private var published: [String: Int] = [:]
        private var slotVersion: [Slot: Int] = [:]
        /// When each channel and each mod last took a value, and the latest one waiting for its turn.
        private var lastSlot: [Slot: ContinuousClock.Instant] = [:]
        private var lastMod: [String: ContinuousClock.Instant] = [:]
        private var waiting: [Slot: Value] = [:]
        private var timers: Set<Slot> = []
        /// Whether each subscriber copy has its yes in its project, as last worked out, and a version for when it turns.
        private var yes: [String: (project: String?, holds: Bool)] = [:]
        private var yesVersion: [String: Int] = [:]
        /// How long a channel waits between values, and a mod between any of its values.
        var channelSpacing = Duration.milliseconds(1000 / ModChannels.perSecond)
        var modSpacing = Duration.milliseconds(1000 / (2 * ModChannels.perSecond))

        init(_ manager: PartsManager, kept: ModStore.Kept? = nil) {
            self.manager = manager
            self.kept = kept
        }

        /// Reads what the mod shared in an earlier launch, once per store. A value that no longer reads as JSON, past
        /// the mod's room, or already set in memory (this launch's wins) is left out. A store that can't be read is
        /// tried again next time.
        private func load(_ mod: String) {
            guard let kept else { return }
            let values = kept.shared(mod)
            if kept.generation != loadedFrom {
                loaded = []
                loadedFrom = kept.generation
            }
            guard !loaded.contains(mod), let values else { return }
            loaded.insert(mod)
            for (key, json) in values.sorted(by: { $0.key < $1.key }) where shared[mod]?[key] == nil {
                guard let value = RunnerCoding.decode(JSONValue.self, from: Data(json.utf8)), value != .null else { continue }
                let size = key.utf8.count + json.utf8.count
                guard sharedTotal[mod, default: 0] + size <= ModChannels.sharedBytes else { continue }
                shared[mod, default: [:]][key] = value
                sharedSizes[mod, default: [:]][key] = size
                sharedTotal[mod, default: 0] += size
            }
        }

        func version(of copy: ModCopy) -> Int {
            var version = sharedVersion[copy.mod, default: 0] &+ yesVersion[copy.name, default: 0]
            if let project = copy.project {
                for channel in copy.manifest.channels.subscribe { version = version &+ slotVersion[Slot(channel: channel, project: project), default: 0] }
            }
            return version
        }

        func values(for copy: ModCopy) -> [String: JSONValue] {
            load(copy.mod)
            var subscribed: [String: JSONValue] = [:]
            let reads = copy.project != nil && holdsYes(copy)
            for channel in Set(copy.manifest.channels.subscribe) {
                subscribed[channel] = reads ? values[Slot(channel: channel, project: copy.project!)]?.value ?? .null : .null
            }
            return ["shared": .object(shared[copy.mod] ?? [:]), "channels": .object(subscribed)]
        }

        /// The subscriber's yes in its project, worked out once per project (and again on every `synced`).
        private func holdsYes(_ copy: ModCopy) -> Bool {
            if let known = yes[copy.name], known.project == copy.project { return known.holds }
            let holds = manager?.hasYes(copy.mod, project: copy.project) ?? false
            yes[copy.name] = (copy.project, holds)
            return holds
        }

        // MARK: shared

        func setShared(_ effect: ModEffect, _ context: ModEffectContext) -> ModEffectOutcome {
            guard let raw = effect.args["key"]?.string, let value = effect.args["value"] else { return .refused("a key and a value") }
            let key = ModStore.normalized(raw)
            guard !key.isEmpty, key.utf8.count <= ModChannels.keyBytes else { return .refused("a key is 1 to \(ModChannels.keyBytes) bytes") }
            let mod = context.mod
            load(mod)
            let old = sharedSizes[mod]?[key] ?? 0
            if value == .null {
                guard shared[mod]?[key] != nil else { return .done }
                shared[mod]?[key] = nil
                sharedSizes[mod]?[key] = nil
                sharedTotal[mod, default: 0] -= old
                kept?.keepShared(mod, key: key, json: nil)
            } else {
                if shared[mod]?[key] == value { return .done }
                let size = key.utf8.count + ModChannels.bytes(value)
                let total = sharedTotal[mod, default: 0] - old + size
                guard total <= ModChannels.sharedBytes else { return .refused("a mod shares at most \(ModChannels.sharedBytes / 1024) KB in all") }
                shared[mod, default: [:]][key] = value
                sharedSizes[mod, default: [:]][key] = size
                sharedTotal[mod] = total
                kept?.keepShared(mod, key: key, json: String(decoding: RunnerCoding.encode(value), as: UTF8.self))
            }
            sharedVersion[mod, default: 0] += 1
            redraw { $0.mod == mod }
            return .done
        }

        // MARK: Channels

        func publish(_ effect: ModEffect, _ context: ModEffectContext) -> ModEffectOutcome {
            guard let channel = effect.args["channel"]?.string, let value = effect.args["value"] else { return .refused("a channel and a value") }
            let plain = PartFinding.plain(channel, limit: 96)
            // Its own channel, declared: no mod publishes on another's.
            guard PartManifest.channelOwner(channel) == context.mod else { return .refused("\(plain) is another mod's channel") }
            guard context.manifest.channels.publish.contains(channel) else { return .refused("\(plain) is not under channels.publish in mod.json") }
            guard let project = context.project else { return .refused("this copy shows no project, so it shares with none") }
            guard manager?.hasYes(context.mod, project: project) == true else { return .refused("it has no yes in this project yet") }
            let bytes = ModChannels.bytes(value)
            guard bytes <= ModChannels.channelBytes else { return .refused("a channel's value is at most \(ModChannels.channelBytes / 1024) KB") }
            let slot = Slot(channel: channel, project: project)
            let total = published[context.mod, default: 0] - (values[slot]?.bytes ?? 0) + bytes
            guard total <= ModChannels.publishedBytes else { return .refused("a mod publishes at most \(ModChannels.publishedBytes / 1024) KB in all") }
            let next = Value(value: value, from: context.mod, bytes: bytes)
            if let due = due(slot, mod: context.mod), due > .now {
                // Too soon: it goes at its turn, unless a later one takes its place first.
                waiting[slot] = next
                arm(slot, at: due)
            } else {
                deliver(slot, next)
            }
            return .done
        }

        /// When the slot may take its next value: after its channel's spacing and its mod's. Nil: now.
        private func due(_ slot: Slot, mod: String) -> ContinuousClock.Instant? {
            [lastSlot[slot].map { $0 + channelSpacing }, lastMod[mod].map { $0 + modSpacing }].compactMap { $0 }.max()
        }

        private func arm(_ slot: Slot, at due: ContinuousClock.Instant) {
            guard timers.insert(slot).inserted else { return }
            Task { [weak self] in
                try? await Task.sleep(until: due, clock: .continuous)
                guard let self else { return }
                self.timers.remove(slot)
                guard let next = self.waiting[slot] else { return }
                // Another of its mod's channels may have taken the turn since: wait again.
                if let later = self.due(slot, mod: next.from), later > .now { return self.arm(slot, at: later) }
                self.deliver(slot, next)
            }
        }

        private func deliver(_ slot: Slot, _ next: Value) {
            // Whatever waited is older than this one: the latest always wins.
            waiting[slot] = nil
            let now = ContinuousClock.now
            lastSlot[slot] = now
            lastMod[next.from] = now
            // Its mod may have lost the channel or its room while it waited.
            let total = published[next.from, default: 0] - (values[slot]?.bytes ?? 0) + next.bytes
            guard total <= ModChannels.publishedBytes else { return }
            if values[slot] == next { return }
            published[next.from] = total
            values[slot] = next
            slotVersion[slot, default: 0] += 1
            redraw { $0.project == slot.project && $0.manifest.channels.subscribe.contains(slot.channel) }
        }

        private func drop(_ slot: Slot) {
            waiting[slot] = nil
            guard let gone = values.removeValue(forKey: slot) else { return }
            published[gone.from, default: 0] -= gone.bytes
            slotVersion[slot, default: 0] += 1
            redraw { $0.project == slot.project && $0.manifest.channels.subscribe.contains(slot.channel) }
        }

        /// Whether `mod` may still have a value on `slot`: it runs, still publishes on it, and has its yes there.
        private func live(_ mod: String, _ slot: Slot) -> Bool {
            guard let manager, manager.manifest(of: mod)?.channels.publish.contains(slot.channel) == true else { return false }
            return manager.hasYes(mod, project: slot.project)
        }

        /// What may run was worked out again: a publisher that is off, paused, without its yes or no longer publishing
        /// on a channel loses its values there (a waiting one too); a subscriber whose yes turned is drawn again.
        func synced() {
            for (slot, value) in values where !live(value.from, slot) { drop(slot) }
            for (slot, value) in waiting where !live(value.from, slot) { waiting[slot] = nil }
            guard let manager else { return }
            for (name, known) in yes {
                guard let copy = manager.modCopy(name) else {
                    yes[name] = nil
                    continue
                }
                let holds = manager.hasYes(copy.mod, project: copy.project)
                guard holds != known.holds || copy.project != known.project else { continue }
                yes[name] = (copy.project, holds)
                yesVersion[name, default: 0] += 1
                manager.providedDataChanged(copies: [name])
            }
        }

        /// The mod is gone: what it shared, and what it published on any channel, go with it. Only the copies that
        /// read one of its channels draw again.
        func forget(_ mod: String) {
            // Read again from what is kept, which `ModStore` forgot too.
            loaded.remove(mod)
            shared[mod] = nil
            sharedSizes[mod] = nil
            sharedTotal[mod] = nil
            sharedVersion[mod, default: 0] += 1
            lastMod[mod] = nil
            published[mod] = nil
            for (slot, value) in waiting where value.from == mod { waiting[slot] = nil }
            for name in yes.keys where name == mod || name.hasPrefix(mod + ".b.") { yes[name] = nil }
            for (slot, value) in values where value.from == mod {
                values[slot] = nil
                slotVersion[slot, default: 0] += 1
                redraw { $0.project == slot.project && $0.manifest.channels.subscribe.contains(slot.channel) }
            }
            // Its own copies draw without what it shared (a yes taken back: it may hold what it read).
            redraw { $0.mod == mod }
        }

        private func redraw(_ which: (ModCopy) -> Bool) {
            guard let manager else { return }
            let copies = manager.shownCopies.filter { manager.modCopy($0).map(which) ?? false }
            if !copies.isEmpty { manager.providedDataChanged(copies: Set(copies)) }
        }
    }
}
