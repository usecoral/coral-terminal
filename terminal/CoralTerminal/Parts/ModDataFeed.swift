import AppKit
import CoralKit
import CoralParts
import Foundation
import Observation

/// The live half of a view's `data` (P2.8, docs/36 §5, §7.3, §8.2): runs each `{ run: "gh pr list", parse: "json" }`
/// entry through the broker, and keeps what it gave for the view.
///
/// One feed per mod and project (`Target`): every copy of the mod shown in that project reads the same values, and a
/// command runs once for all of them. A target runs only while it is `active`, which the manager decides: a copy of
/// the mod is on screen there, the mod has the person's yes for its powers there, and it isn't paused. Then each entry
/// runs:
/// - when it first shows;
/// - on its command's `every` from `mod.json`, never under the floor (`PartManifest.everyFloor`), with a little added
///   at random so boards don't run on the same second, and longer after each failure;
/// - when the view asks (`data.refresh`), at most once in `refreshGap` per entry.
/// Only a command with `every` feeds data (`PartPowers.dataRefusal`): the card says it runs on its own, so nothing
/// runs on showing that the person wasn't told of; any other entry is dropped when the mod loads, with a line saying
/// why. Nothing runs while the Mac sleeps, while no copy shows, or after a refusal that asking again won't change (not
/// `retryable`), until the mod or its yes changes, or a refresh. At most `atOnce` of one mod's data runs go at a time, so a button's run still has room
/// under the broker's two.
///
/// What a run gives is data only: parsed as JSON, lines or text (`ModData.value`), never run, and held to
/// `ModData.valueBytes`. The broker does every check a pressed run gets (`scheduled: true`).
///
/// Two kinds of entry run more than once a target (docs/39 section 2.4; the user, 2026-11-14):
/// - `each: "agents" | "tabs"` runs once per tab of the target's project (at most `ModData.maxTabs`, in the sidebar's
///   order), each on the entry's own `every`, with `$branch`, `$tab` and `$name` filled from Coral's model and the tab
///   named in the request, so the broker can run it in that tab's folder (`cwd: "tab"`). Its value is a map by tab id;
///   a tab that closed is gone from it, and one with no branch for a `$branch` entry is `null` and runs nothing.
/// - `scope: "granted"` runs in every project the mod has a yes in (`granted`), while a copy of it shows anywhere with
///   a yes. Its value, in each shown target, is a map by project id of exactly those projects: a project whose yes
///   was taken back leaves the map, and what it gave is dropped, at once.
@MainActor
final class ModDataFeed {
    struct Target: Hashable, Sendable {
        let mod: String
        /// The project's id: where the copies show, and where the command runs.
        let project: String
    }

    /// A tab of a target's project, as an `each` entry reads it.
    struct Tab: Equatable, Sendable {
        let id: String
        let agent: Bool
        let branch: String
        let name: String
    }

    /// One run a target plans: an entry, or one tab's run of an `each` entry. `slot` is what its state is kept by.
    /// `job`: the Actions job a `$job` entry fetches for its tab (I3); a run for another job is for nobody.
    private struct Unit: Equatable {
        let run: ModData.Run
        let slot: String
        let tab: Tab?
        var job: String? = nil
    }

    struct Limits {
        /// No entry runs on its own more often than this, whatever `every` says.
        var floor = Double(PartManifest.everyFloor)
        /// Up to this share of `every` is added to each wait.
        var jitter = 0.1
        /// A failing entry waits `every` doubled for each failure in a row, up to this.
        var longestWait: Double = 3600
        /// A refresh of an entry asked again within this runs nothing.
        var refreshGap: Double = 2
        /// One mod's data runs at once.
        var atOnce = 1
        /// The most projects a granted entry runs in.
        var grantedProjects = 32
        /// What refreshes may start for one mod in `refreshWindow` seconds, counted part by part (each tab, each
        /// project), so a view asking on its clock can't keep a command running across every project.
        var refreshParts = 64
        var refreshWindow: Double = 60
    }

    private struct Slot {
        var value: JSONValue
        var error: String?
        var updatedAt: Date?
        /// The last run that ended: its exit code, the start of its stderr, whether its output was cut to fit.
        var code: Int?
        var stderr = ""
        var truncated = false
        /// When the last run started.
        var lastRun: Date?
        var failures = 0
        /// Refused for good (not `retryable`): it runs again only after a refresh, a new version or a new yes.
        var refused = false
        /// Due before its `every`: first shown, a refresh, a new yes, a new job. Never before the floor after `lastRun`.
        var dueNow = true
        /// What was added at random to the wait after `lastRun`.
        var extra: Double = 0
        /// Its value's size as JSON, for the cap on a keyed entry's whole map.
        var bytes = 0

        init(_ run: ModData.Run) { value = ModData.placeholder(run.parse) }

        func status(loading: Bool) -> JSONValue {
            ModData.status(loading: loading, error: error, updatedAt: updatedAt, code: code, stderr: stderr, truncated: truncated)
        }

        /// What it gave and how that went, gone; its clock (when it last ran, what was added at random, its failures)
        /// kept, so dropping a value never lets it run sooner than its floor. `due`: it runs again as soon as the
        /// floor allows (it was for another job, tab or branch); else it keeps its time.
        mutating func blank(_ run: ModData.Run, due: Bool) {
            var fresh = Slot(run)
            fresh.lastRun = lastRun
            fresh.extra = extra
            fresh.failures = failures
            fresh.dueNow = due || dueNow
            self = fresh
        }
    }

    /// Runs a command for a target: the manager hands it to the broker with the mod's manifest and the project's
    /// folder. Nil runs nothing.
    var run: (@MainActor (_ target: Target, _ request: CommandRequest) async -> Result<CommandReply, BrokerRefusal>)?
    /// A target's values changed: its copies on screen are drawn again.
    var changed: (@MainActor (Target) -> Void)?
    /// The tabs of a target's project, in the sidebar's order. Read inside an observation: a tab opened, closed or
    /// moved to another branch plans the target again.
    var tabs: @MainActor (Target) -> [Tab] = { _ in [] }
    /// The Mac went to sleep or woke: the views' ticks stop or start with it.
    var sleepChanged: (@MainActor () -> Void)?
    /// An entry's error changed to a new one: for the mod's `.log`.
    var failed: (@MainActor (_ target: Target, _ key: String, _ reason: String) -> Void)?
    var limits = Limits()
    var now: () -> Date = { Date() }
    var random: (ClosedRange<Double>) -> Double = { Double.random(in: $0) }
    /// Waits this many seconds; throws when the wait is cancelled. Tests put a clock of their own here.
    var sleep: @MainActor (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }

    private(set) var asleep = false
    /// Where a copy shows with a yes: every entry but the granted ones runs here.
    private(set) var active: Set<Target> = []
    /// Where a `scope: "granted"` entry runs: each project the mod has a yes in, while a copy of it is active anywhere.
    private(set) var granted: Set<Target> = []
    /// Where a command with `while: "open"` runs with no copy on screen (I3): each project a window holds where the
    /// mod has a yes, isn't off and isn't paused. Only those entries run here; the rest still wait for a copy.
    private(set) var open: Set<Target> = []
    /// The job each tab's `$job` entry fetches (I3), set from the mod's own `sends` offers by tab id: a tab with none
    /// runs nothing for that entry.
    private(set) var jobs: [Target: [String: String]] = [:]
    private var watchingTabs: Set<Target> = []
    /// The tabs each target last planned with: a change to anything else of a tab (its title, its status) plans nothing.
    private var lastTabs: [Target: [Tab]] = [:]
    /// When each entry was last refreshed, by target and key: a refresh spaces the whole entry (every tab, every
    /// project), not each part on its own.
    private var entryRefreshed: [String: Date] = [:]
    /// The parts each mod's refreshes started, and when, within `refreshWindow`.
    private var refreshSpent: [String: [Date]] = [:]
    /// Whether a granted target's yes still holds now (`PartsManager` checks the grant, the gate, the pause and that a
    /// window still holds the project). Read before a granted part is shown or stored: a yes taken back counts at
    /// once, before the next `update`.
    var grantHolds: @MainActor (Target) -> Bool = { _ in true }
    /// Whether the mod still has its yes in a project at all (its grant, its consent), whether or not a window holds the
    /// project or the mod is paused: when it goes, what the mod gave there is dropped (its clocks stay).
    var yesGiven: @MainActor (Target) -> Bool = { _ in true }
    /// Runs started for each target (tests read it).
    private(set) var started: [Target: Int] = [:]
    private var specs: [String: (read: ModData.Read, every: [String: Int], whileOpen: Set<String>)] = [:]
    private var slots: [Target: [String: Slot]] = [:]
    /// Each target's one loop while it has one. `sleep`: the wait it sleeps now, which a `wake` cuts short; `woken`:
    /// cut short on purpose, not by the clock.
    private var clocks: [Target: (sleep: Task<Void, any Error>?, woken: Bool)] = [:]
    /// The slot each target's loop waits a turn for, or runs: that slot is `loading`.
    private var busy: [Target: String] = [:]
    private var running: [String: Int] = [:]
    private var turns: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var observers: [NSObjectProtocol] = []
    /// Goes up with every change to a target's values: what a copy last drew with is still good while it is the same.
    private(set) var versions: [Target: Int] = [:]

    // MARK: What each mod reads

    func hasRuns(_ mod: String) -> Bool { !(specs[mod]?.read.runs.isEmpty ?? true) }
    /// Whether one of the mod's entries runs in every project with a yes.
    func hasGranted(_ mod: String) -> Bool { specs[mod]?.read.runs.contains { $0.scope == .granted } ?? false }
    private func running(_ target: Target) -> Bool { active.contains(target) || granted.contains(target) || open.contains(target) }
    /// Whether the mod has an entry that runs while its project is open (I3).
    func hasWhileOpen(_ mod: String) -> Bool { !(specs[mod]?.whileOpen.isEmpty ?? true) }
    /// Whether a target's own entries are planned: a copy shows there, or it runs while open.
    private func plans(_ target: Target) -> Bool { active.contains(target) || open.contains(target) }

    /// A version of the mod loaded: what its `data` runs, with each command's `every` from its manifest. An entry
    /// that names no command, or one that can't feed data (no `every`, a job, a tab), is dropped; the reasons come back
    /// for the mod's `.log`. An entry that is the same as before keeps its value; any other starts over. Refusals are
    /// forgotten: the mod may ask for something else now.
    @discardableResult
    func setSpec(_ mod: String, _ given: ModData.Read, manifest: PartManifest) -> [String] {
        var read = given, every: [String: Int] = [:], whileOpen: Set<String> = [], problems: [String] = []
        // A job's log has exactly one entry that fetches it: two `$job` entries, and neither runs (as `mods check` says).
        let clash = ModData.withoutJobClash(given.runs)
        read.runs = clash.runs
        if let problem = clash.problem { problems.append(problem) }
        read.runs = read.runs.filter { run in
            // One rule with `mods check` (`ModData.entry`): what is dropped here, the check names.
            switch ModData.entry(run, in: manifest.powers) {
            case .failure(let dropped):
                problems.append(dropped.message)
                return false
            case .success(let index):
                let entry = manifest.powers.runs[index]
                every[run.key] = entry.every
                if entry.whileOpen { whileOpen.insert(run.key) }
                return true
            }
        }
        let old = specs[mod]?.read.runs ?? []
        specs[mod] = read.runs.isEmpty ? nil : (read, every, whileOpen)
        for target in slots.keys where target.mod == mod {
            var kept: [String: Slot] = [:]
            for run in read.runs where old.first(where: { $0.key == run.key }) == run {
                for (slotKey, var slot) in slots[target] ?? [:] where Self.entry(of: slotKey) == run.key {
                    // Its clock kept, failures included: a new version runs nothing sooner than the old one would.
                    slot.refused = false
                    kept[slotKey] = slot
                }
            }
            slots[target] = kept
        }
        for target in active.union(granted).union(open) where target.mod == mod { wake(target) }
        for target in slots.keys where target.mod == mod { bump(target) }
        return problems
    }

    /// A yes was given or taken back: refusals are forgotten and those entries run at once (the broker says again
    /// what still holds).
    func clearRefusals() {
        for target in Array(slots.keys) {
            for key in slots[target].map({ Array($0.keys) }) ?? [] where slots[target]?[key]?.refused == true {
                slots[target]?[key]?.refused = false
                slots[target]?[key]?.failures = 0
                // A new yes: it runs now (after its floor), not a whole `every` later.
                slots[target]?[key]?.dueNow = true
            }
        }
        // What every copy shows may have changed with it (`grantHolds`), and a loop that ended for want of a yes
        // starts again where one holds now.
        for target in Set(slots.keys).union(active).union(granted).union(open) { touched(target) }
        for target in active.union(granted).union(open) { wake(target) }
    }

    /// The jobs each tab's `$job` entry fetches now (I3), from the mod's own `sends`. A tab whose job changed loses
    /// what its entry gave (it was another job's log) and runs as soon as its floor allows: its clock is the tab's,
    /// whatever job it fetched. A tab with none runs nothing for it.
    func setJobs(_ target: Target, _ next: [String: String]) {
        let before = jobs[target] ?? [:]
        guard before != next else { return }
        jobs[target] = next.isEmpty ? nil : next
        guard let spec = specs[target.mod] else { return }
        for run in spec.read.runs where Self.needsJob(run) {
            for (tab, job) in before where next[tab] != job {
                slots[target]?[Self.slotKey(run.key, tab: tab)]?.blank(run, due: true)
            }
        }
        touched(target)
        wake(target)
    }

    /// The log each tab's `$job` entry fetched for the job it fetches now, by tab id: only a run that ended well, for
    /// that job (a tab's value is dropped when its job changes, and a run for another job is for nobody).
    func jobLogs(_ target: Target) -> [String: (job: String, text: String)] {
        guard let spec = specs[target.mod], let jobs = jobs[target] else { return [:] }
        var out: [String: (job: String, text: String)] = [:]
        for run in spec.read.runs where Self.needsJob(run) {
            for (tab, job) in jobs {
                guard let slot = slots[target]?[Self.slotKey(run.key, tab: tab)], slot.updatedAt != nil else { continue }
                switch slot.value {
                case .string(let text): out[tab] = (job, text)
                case .array(let lines): out[tab] = (job, lines.compactMap(\.string).joined(separator: "\n"))
                default: continue
                }
            }
        }
        return out
    }

    /// Whether an entry is filled with `$job`.
    static func needsJob(_ run: ModData.Run) -> Bool { ModData.fillsJob(run) }

    /// A target's values changed. What a granted entry gives shows in every shown target of the mod: those go up too.
    private func bump(_ target: Target) {
        guard specs[target.mod] != nil else { return }
        versions[target, default: 0] += 1
        guard hasGranted(target.mod) else { return }
        for other in active where other.mod == target.mod && other != target { versions[other, default: 0] += 1 }
    }

    /// `bump`, and the copies that show it are drawn again.
    private func touched(_ target: Target) {
        guard specs[target.mod] != nil else { return }
        bump(target)
        changed?(target)
        guard hasGranted(target.mod) else { return }
        for other in active where other.mod == target.mod && other != target { changed?(other) }
    }

    /// The slot a unit's state is kept by: the entry's key, then the tab's id for an `each` entry.
    static func slotKey(_ key: String, tab: String?) -> String { tab.map { key + "\u{0}" + $0 } ?? key }
    static func entry(of slot: String) -> String { String(slot.split(separator: "\u{0}", maxSplits: 1, omittingEmptySubsequences: false).first ?? "") }

    /// What a target runs now: its own entries while a copy shows there, its granted ones while it is granted; an
    /// `each` entry once per tab.
    private func units(_ target: Target) -> [Unit] {
        guard let spec = specs[target.mod] else { return [] }
        var out: [Unit] = []
        for run in spec.read.runs {
            if run.scope == .granted {
                if granted.contains(target) { out.append(Unit(run: run, slot: run.key, tab: nil)) }
                continue
            }
            // While no copy shows, only what runs while the project is open (I3).
            guard active.contains(target) || (open.contains(target) && spec.whileOpen.contains(run.key)) else { continue }
            guard let each = run.each else {
                out.append(Unit(run: run, slot: run.key, tab: nil))
                continue
            }
            let needsBranch = run.values.values.contains { $0.string == "$branch" }
            let needsJob = Self.needsJob(run)
            for tab in eachTabs(target, each) where !needsBranch || !tab.branch.isEmpty {
                let job = jobs[target]?[tab.id]
                if needsJob, job == nil { continue }
                out.append(Unit(run: run, slot: Self.slotKey(run.key, tab: tab.id), tab: tab, job: needsJob ? job : nil))
            }
        }
        return out
    }

    /// The tabs an `each` entry runs for, observed: a change plans the target again.
    private func eachTabs(_ target: Target, _ each: ModData.Each) -> [Tab] {
        var all: [Tab] = []
        if watchingTabs.contains(target) {
            all = tabs(target)
        } else {
            watchingTabs.insert(target)
            all = withObservationTracking { tabs(target) } onChange: { [weak self] in
                Task { @MainActor in self?.tabsChanged(target) }
            }
            // Watched again after a time unwatched (it was hidden): what changed meanwhile is settled on the next turn,
            // never in the middle of a draw.
            if let last = lastTabs[target], last != all {
                Task { @MainActor [weak self] in self?.reconcile(target) }
            }
        }
        if lastTabs[target] == nil { lastTabs[target] = all }
        return Array(all.filter { each == .tabs || $0.agent }.prefix(ModData.maxTabs))
    }

    /// The target's tabs changed: what a closed tab gave is dropped, a new tab runs, the copies draw again.
    func tabsChanged(_ target: Target) {
        watchingTabs.remove(target)
        // Hidden: nothing is wiped and nothing watched; the next draw watches again and settles what changed.
        guard specs[target.mod] != nil, plans(target) else { return }
        // Read again (observed again), and compared: only a tab opened, closed, moved, renamed or on another branch
        // plans anything. A title or a status changing every second costs a compare.
        watchingTabs.insert(target)
        let now = withObservationTracking { tabs(target) } onChange: { [weak self] in
            Task { @MainActor in self?.tabsChanged(target) }
        }
        settle(target, now: now)
    }

    /// What changed in the target's tabs since it last planned, settled: a tab closed, moved past the cap, renamed or
    /// on another branch loses what it showed (a run on its way included: what it gives is for the old tab and is
    /// dropped), a new one runs, the copies draw again.
    private func reconcile(_ target: Target) {
        guard specs[target.mod] != nil, plans(target) else { return }
        settle(target, now: tabs(target))
    }

    private func settle(_ target: Target, now: [Tab]) {
        let before = lastTabs[target]
        lastTabs[target] = now
        guard now != before else { return }
        let old = Dictionary((before ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let current = Set(units(target).map(\.slot))
        let runs = specs[target.mod]?.read.runs ?? []
        if var held = slots[target] {
            for key in Array(held.keys) where key.contains("\u{0}") {
                let tabID = String(key.split(separator: "\u{0}", maxSplits: 1).last ?? "")
                // Closed: gone, with its clock.
                guard let tab = now.first(where: { $0.id == tabID }), let run = runs.first(where: { $0.key == Self.entry(of: key) }) else {
                    held[key] = nil
                    continue
                }
                // On another branch or renamed: what it showed was for the old one, so it starts over and runs as soon
                // as its floor allows. Past the cap, or with nothing to run (no branch, no job): nothing shows, and
                // nothing of it counts against the entry's cap. Either way the tab keeps its clock.
                if old[tabID] != nil && old[tabID] != tab {
                    held[key]?.blank(run, due: true)
                } else if !current.contains(key) {
                    held[key]?.blank(run, due: false)
                }
            }
            slots[target] = held
        }
        touched(target)
        wake(target)
    }

    /// The mod is gone: nothing of it runs or is kept.
    func forget(_ mod: String) {
        specs[mod] = nil
        for target in slots.keys where target.mod == mod { slots[target] = nil }
        let mine = active.union(granted).union(open).filter { $0.mod == mod }
        active = active.filter { $0.mod != mod }
        granted = granted.filter { $0.mod != mod }
        open = open.filter { $0.mod != mod }
        jobs = jobs.filter { $0.key.mod != mod }
        watchingTabs = watchingTabs.filter { $0.mod != mod }
        lastTabs = lastTabs.filter { $0.key.mod != mod }
        entryRefreshed = entryRefreshed.filter { !$0.key.hasPrefix(mod + "\u{0}") }
        refreshSpent[mod] = nil
        versions = versions.filter { $0.key.mod != mod }
        started = started.filter { $0.key.mod != mod }
        // Their loops end at once if they sleep, else when their run or turn ends.
        for target in mine { wake(target) }
    }

    /// What a copy of the mod in this target gets beside the pane's data: each entry's value (or its placeholder) and
    /// `runs`, how each went. Empty for a mod whose data runs nothing.
    func values(_ target: Target) -> [String: JSONValue] {
        guard let spec = specs[target.mod] else { return [:] }
        var out: [String: JSONValue] = [:], status: [String: JSONValue] = [:]
        // Its own yes not holding now (taken back, the window closed, paused): nothing it gave shows.
        let holds = grantHolds(target)
        for run in spec.read.runs {
            if let each = run.each {
                // By tab id, for the tabs of the project now; a tab with no branch for a `$branch` entry is null.
                let tabs = plans(target) && holds ? eachTabs(target, each) : []
                let parts = tabs.map { tab in
                    let key = Self.slotKey(run.key, tab: tab.id)
                    return (tab.id, slots[target]?[key], busy[target] == key)
                }
                (out[run.key], status[run.key]) = Self.keyed(run, parts, partsKey: "tabs")
            } else if run.scope == .granted {
                // By project id, of exactly the projects with a yes, and only for a copy that shows with one itself.
                let projects = active.contains(target) && holds
                    ? granted.filter { $0.mod == target.mod && grantHolds($0) }.sorted { $0.project < $1.project } : []
                let parts = projects.map { ($0.project, slots[$0]?[run.key], busy[$0] == run.key) }
                (out[run.key], status[run.key]) = Self.keyed(run, parts, partsKey: "projects")
            } else {
                let slot = holds ? slots[target]?[run.key] ?? Slot(run) : Slot(run)
                out[run.key] = slot.value
                status[run.key] = slot.status(loading: holds && busy[target] == run.key)
            }
        }
        out[ModData.statusKey] = .object(status)
        return out
    }

    /// A keyed entry's value (a map of each part's value, `null` for one that hasn't run) and its status: loading
    /// while any part loads, the first part's error, the latest update, and each part's own status under `partsKey`.
    /// The whole map is held to `ModData.valueBytes` as one value is: past it, the parts that don't fit are `null`
    /// and the entry says `truncated`.
    private static func keyed(_ run: ModData.Run, _ parts: [(String, Slot?, Bool)], partsKey: String) -> (JSONValue, JSONValue) {
        var values: [String: JSONValue] = [:], statuses: [String: JSONValue] = [:]
        var bytes = 0, cut = false
        for (id, slot, loading) in parts {
            var value: JSONValue = slot?.updatedAt == nil ? .null : slot?.value ?? .null
            if let slot, value != .null {
                if bytes + slot.bytes > ModData.valueBytes {
                    value = .null
                    cut = true
                } else {
                    bytes += slot.bytes
                }
            }
            values[id] = value
            if let slot { statuses[id] = slot.status(loading: loading) }
        }
        let held = parts.compactMap(\.1)
        let status = ModData.status(loading: parts.contains(where: \.2), error: held.lazy.compactMap(\.error).first,
                                    updatedAt: held.compactMap(\.updatedAt).max(), truncated: cut || held.contains(where: \.truncated),
                                    parts: [partsKey: .object(statuses)])
        return (.object(values), status)
    }

    /// For a copy with no project: the placeholders.
    func placeholders(_ mod: String) -> [String: JSONValue] {
        specs[mod].map { ModData.placeholders($0.read) } ?? [:]
    }

    // MARK: When it runs

    /// The targets that may run now. The ones that left stop (a run on its way ends; nothing new starts); the ones
    /// that came start.
    /// `grantedTargets`: where the granted entries run (each project the mod has a yes in). One that leaves loses what
    /// its granted entries gave, at once: a yes taken back takes that project out of every copy's data.
    func update(active next: Set<Target>, granted grantedNextAll: Set<Target> = [], open openNext: Set<Target> = []) {
        let next = next.filter { specs[$0.mod] != nil }
        let openNext = openNext.filter { hasWhileOpen($0.mod) }
        // A granted entry runs only while a copy of its mod shows with a yes somewhere.
        let shownMods = Set(next.map(\.mod))
        // At most `grantedProjects` a mod, by project id, so which ones is the same from one sync to the next.
        var grantedNext = Set<Target>()
        for (_, targets) in Dictionary(grouping: grantedNextAll.filter { hasGranted($0.mod) && shownMods.contains($0.mod) }, by: \.mod) {
            grantedNext.formUnion(targets.sorted { $0.project < $1.project }.prefix(limits.grantedProjects))
        }
        let wasActive = active, wasGranted = granted, wasOpen = open
        let before = active.union(granted).union(open)
        // A project that closed, or whose yes went, keeps no job to fetch: its offers come again when it is back.
        for target in open.subtracting(openNext) where !next.contains(target) { jobs[target] = nil }
        active = next
        granted = grantedNext
        open = openNext
        let after = active.union(granted).union(open)
        // Left: its loop ends (at once if it sleeps; a run on its way ends first), and its copies draw again.
        for target in before.subtracting(after) {
            wake(target)
            touched(target)
        }
        // What a project whose yes went gave is no one's now, whatever entry gave it; its clocks stay, so a yes given
        // again runs nothing early. One that only stopped (no copy shows, its window closed, paused) keeps its values
        // too, hidden while `grantHolds` says no.
        for target in Array(slots.keys) where !after.contains(target) && !yesGiven(target) {
            guard let runs = specs[target.mod]?.read.runs, var held = slots[target] else { continue }
            for key in Array(held.keys) {
                if let run = runs.first(where: { $0.key == Self.entry(of: key) }) { held[key]?.blank(run, due: false) } else { held[key] = nil }
            }
            slots[target] = held
            touched(target)
        }
        // Came, or runs other entries now (shown, granted, or both): planned again. The rest keep their clocks.
        for target in after where wasActive.contains(target) != active.contains(target) || wasGranted.contains(target) != granted.contains(target)
            || wasOpen.contains(target) != open.contains(target) {
            wake(target)
        }
        // A project came into or left a granted entry's map: every shown copy of that mod draws again.
        let moved = wasGranted.symmetricDifference(granted).union(wasActive.symmetricDifference(active))
        for mod in Set(moved.map(\.mod)) where hasGranted(mod) {
            for target in active where target.mod == mod { touched(target) }
        }
    }

    /// The view asked (`data.refresh`): the entry (or all of them) runs now, a refusal forgotten. False when nothing
    /// ran: the target isn't on screen with a yes, no entry has that key, or it was asked within `refreshGap`.
    @discardableResult
    func refresh(_ target: Target, key: String? = nil) -> Bool {
        guard active.contains(target), !asleep, specs[target.mod] != nil else { return false }
        var any = false
        // Its own entries, each tab's of an `each` one, and a granted one in every project it runs in.
        let mine = units(target).filter { $0.run.scope != .granted }.map { (target, $0) }
        let wide = granted.filter { $0.mod == target.mod }.flatMap { other in units(other).filter { $0.run.scope == .granted }.map { (other, $0) } }
        var touchedTargets: Set<Target> = []
        let at = now()
        if entryRefreshed.count > 512 { entryRefreshed = entryRefreshed.filter { at.timeIntervalSince($0.value) < limits.refreshGap } }
        var spent = (refreshSpent[target.mod] ?? []).filter { at.timeIntervalSince($0) < limits.refreshWindow }
        let all = (mine + wide).filter { key == nil || $0.1.run.key == key }
        for run in specs[target.mod]?.read.runs ?? [] where key == nil || run.key == key {
            let parts = all.filter { $0.1.run.key == run.key }
            // An entry with nothing to run now (no tab, no project) spends nothing.
            guard !parts.isEmpty else { continue }
            let entry = target.mod + "\u{0}" + (run.scope == .granted ? "*" : target.project) + "\u{0}" + run.key
            if let last = entryRefreshed[entry], at.timeIntervalSince(last) < limits.refreshGap { continue }
            // The whole fan-out counts: tabs times projects, against the mod's budget for the window.
            guard spent.count + parts.count <= limits.refreshParts else { continue }
            entryRefreshed[entry] = at
            spent += Array(repeating: at, count: parts.count)
            for (where_, unit) in parts {
                var slot = slots[where_]?[unit.slot] ?? Slot(unit.run)
                slot.dueNow = true
                slot.refused = false
                slot.failures = 0
                slots[where_, default: [:]][unit.slot] = slot
                touchedTargets.insert(where_)
                any = true
            }
        }
        refreshSpent[target.mod] = spent
        for each in touchedTargets { wake(each) }
        return any
    }

    /// Whatever the Mac does, nothing runs while it sleeps; on waking, what came due runs.
    func watchSleep() {
        guard observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        for (name, sleeping) in [(NSWorkspace.willSleepNotification, true), (NSWorkspace.didWakeNotification, false)] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setAsleep(sleeping) }
            })
        }
    }

    func setAsleep(_ sleeping: Bool) {
        guard asleep != sleeping else { return }
        asleep = sleeping
        sleepChanged?()
        // Asleep: each loop ends (at once if it sleeps). Awake: what came due runs.
        for target in active.union(granted).union(open) { wake(target) }
    }

    /// Something changed what the target runs: its loop plans again. One that sleeps wakes now; one waiting a turn
    /// keeps its place in the line and plans when the turn comes; one running plans when the run ends. A target with
    /// no loop that may run gets one. A loop ends only when it plans and finds its target hidden, asleep or forgotten,
    /// its yes gone, or nothing due on its own.
    private func wake(_ target: Target) {
        if let clock = clocks[target] {
            guard let sleep = clock.sleep else { return }
            clocks[target]?.woken = true
            sleep.cancel()
            return
        }
        guard mayRun(target) else { return }
        clocks[target] = (nil, false)
        Task { [weak self] in await self?.loop(target) }
    }

    private func mayRun(_ target: Target) -> Bool { running(target) && !asleep && specs[target.mod] != nil }

    /// Whether any target's clock runs: something will run on its own later.
    var isTicking: Bool { clocks.keys.contains(where: mayRun) }

    private func loop(_ target: Target) async {
        defer { clocks[target] = nil }
        while mayRun(target), let (key, at) = next(target) {
            let wait = at.timeIntervalSince(now())
            if wait > 0 {
                let sleeping = Task { try await self.sleep(wait) }
                clocks[target] = (sleeping, false)
                let slept = (try? await sleeping.value) != nil
                let woken = clocks[target]?.woken ?? false
                clocks[target] = (nil, false)
                // The wait ran out, or something woke it: it plans again. Cut short by anything else (a test's clock
                // that ends): its clock stops.
                guard slept || woken else { return }
                continue
            }
            // Due now: one of the mod's places. The loop keeps its place in the line whatever changes meanwhile, and
            // plans again once it has it, so nothing it was woken for is lost and nobody goes to the back of the line.
            // Shown as loading while it waits; drawn only when it really waits, as the run draws anyway.
            busy[target] = key
            let waited = await turn(target.mod)
            if waited { touched(target) }
            guard mayRun(target), let (due, when) = next(target), when <= now() else {
                busy[target] = nil
                if waited { touched(target) }
                release(target.mod)
                continue
            }
            let ran = await runOnce(target, due)
            release(target.mod)
            // Its yes is gone: nothing more runs until a sync or a change of yes wakes it.
            guard ran else {
                busy[target] = nil
                if waited { touched(target) }
                return
            }
        }
    }

    /// The entry due first, and when; nil when none will be due on its own.
    private func next(_ target: Target) -> (String, Date)? {
        guard let spec = specs[target.mod] else { return nil }
        var best: (String, Date)?
        for unit in units(target) {
            let run = unit.run
            let slot = slots[target]?[unit.slot] ?? Slot(run)
            guard !slot.refused else { continue }
            let at: Date
            if let last = slot.lastRun, slot.dueNow {
                // Due early (a refresh, a new yes, a new job, a tab on another branch): never before the floor.
                at = max(now(), last.addingTimeInterval(limits.floor))
            } else if slot.dueNow || slot.lastRun == nil {
                at = now()
            } else if let last = slot.lastRun, let every = spec.every[run.key] {
                var interval = max(Double(every), limits.floor)
                if slot.failures > 0 { interval = min(interval * pow(2, Double(min(slot.failures, 16))), max(limits.longestWait, interval)) }
                at = last.addingTimeInterval(interval + slot.extra)
            } else {
                continue
            }
            if best == nil || at < best!.1 { best = (unit.slot, at) }
        }
        return best
    }

    /// Runs one unit, with the mod's place in hand. What it gives is stored only when the mod still has its yes there
    /// and the unit is the same (the entry, under any version that kept it as it was; its tab; its job). False when
    /// it ran nothing for want of a yes.
    private func runOnce(_ target: Target, _ key: String) async -> Bool {
        // Every entry runs only with the target's yes, checked now, not at the last sync.
        guard let unit = units(target).first(where: { $0.slot == key }), grantHolds(target) else { return false }
        let run = unit.run
        var slot = slots[target]?[key] ?? Slot(run)
        slot.dueNow = false
        slot.lastRun = now()
        slot.extra = specs[target.mod]?.every[key].map { random(0...limits.jitter) * max(Double($0), limits.floor) } ?? 0
        slots[target, default: [:]][key] = slot
        busy[target] = key
        started[target, default: 0] += 1
        touched(target)

        var request = CommandRequest(["run": .string(run.run), "values": .object(Self.filled(run.values, tab: unit.tab, job: unit.job))])
            ?? CommandRequest(run: run.run)
        request.keepTail = run.keepTail
        // Coral's own: the tab it runs for, so the broker finds its folder. Never anything the mod wrote.
        request.tab = unit.tab?.id
        // A run in another project than a copy shows in: the broker holds it to a command that says so.
        request.everyProject = run.scope == .granted
        let result = await self.run?(target, request) ?? .failure(BrokerRefusal("nothing runs commands here", counts: false))
        busy[target] = nil

        // Gone or changed while it ran (the entry, its tab, its job, its yes): what it gave is for nobody. Its slot,
        // where the entry and tab still are, keeps the clock this run set: nothing above deletes one of those.
        guard units(target).first(where: { $0.slot == key }) == unit, grantHolds(target), var done = slots[target]?[key] else {
            touched(target)
            return true
        }
        let before = done.error
        switch result {
        case .success(.output(let stdout, let stderr, let code, let cut)) where code == 0:
            done.code = 0
            done.stderr = Self.start(of: stderr)
            done.truncated = cut || (run.keepTail && stdout.count > ModData.valueBytes / 2)
            switch ModData.value(of: stdout, as: run.parse, keepTail: run.keepTail) {
            case .success(let value):
                let bytes = (try? JSONEncoder().encode(value).count) ?? ModData.valueBytes
                if run.keyed, heldBytes(of: run, besides: (target, key)) + bytes > ModData.valueBytes {
                    // Past the whole entry's cap: this part keeps nothing, so memory holds what a view can be shown.
                    done.value = ModData.placeholder(run.parse)
                    done.bytes = 0
                    done.updatedAt = nil
                    done.truncated = true
                    done.error = "the whole of data.\(run.key) is over \(ModData.valueBytes / 1024) KB"
                } else {
                    done.value = value
                    done.bytes = bytes
                    done.error = nil
                    done.updatedAt = now()
                }
                done.failures = 0
            case .failure(let failure):
                done.error = failure.reason
                done.failures += 1
            }
        case .success(.output(_, let stderr, let code, _)):
            done.code = Int(code)
            done.stderr = Self.start(of: stderr)
            let said = String(decoding: stderr.prefix(4096), as: UTF8.self).split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            done.error = PartFinding.plain("exit \(code)" + (said.isEmpty ? "" : ": " + said), limit: 200)
            done.failures += 1
        case .success:
            done.error = "data runs only a command that ends"
            done.refused = true
        case .failure(let refusal):
            done.error = PartFinding.plain(refusal.reason, limit: 200)
            // Asking again on a clock would only be refused again, unless the broker says it may pass.
            if refusal.retryable { done.failures += 1 } else { done.refused = true }
        }
        slots[target]?[key] = done
        if let error = done.error, error != before { failed?(target, run.key, error) }
        touched(target)
        return true
    }

    /// What a keyed entry's other parts hold now, as JSON bytes: its other tabs in this target, or the same entry in
    /// the mod's other granted projects.
    private func heldBytes(of run: ModData.Run, besides part: (Target, String)) -> Int {
        var total = 0
        for (target, held) in slots where target.mod == part.0.mod {
            // Only parts that can show: this target's units, or the projects the granted entry runs in now.
            guard run.scope == .granted ? granted.contains(target) : target == part.0 else { continue }
            let live = Set(units(target).map(\.slot))
            for (key, slot) in held where Self.entry(of: key) == run.key && !(target == part.0 && key == part.1) && live.contains(key) {
                total += slot.bytes
            }
        }
        return total
    }

    /// An `each` entry's values with Coral's words filled from the tab: `$branch`, `$tab`, `$name`. The broker still
    /// holds each to its slot's type, as any value.
    static func filled(_ values: [String: JSONValue], tab: Tab?, job: String? = nil) -> [String: JSONValue] {
        guard let tab else { return values }
        return values.mapValues { value in
            switch value.string {
            case "$branch": .string(tab.branch)
            case "$tab": .string(tab.id)
            case "$name": .string(tab.name)
            // Digits the mod's offer named, held to the slot's type by the broker as any value.
            case "$job": job.map(JSONValue.string) ?? value
            default: value
            }
        }
    }

    /// The start of a run's stderr, as text, for `runs.<key>.stderr`.
    static func start(of stderr: Data) -> String {
        String(decoding: stderr.prefix(ModData.stderrBytes), as: UTF8.self)
    }

    // MARK: Turns

    /// One of the mod's places. True when it had to wait in line for it.
    private func turn(_ mod: String) async -> Bool {
        if running[mod, default: 0] < limits.atOnce {
            running[mod, default: 0] += 1
            return false
        }
        await withCheckedContinuation { turns[mod, default: []].append($0) }
        return true
    }

    /// For tests: how many of the mod's loops wait a turn.
    func waiting(_ mod: String) -> Int { turns[mod]?.count ?? 0 }

    private func release(_ mod: String) {
        if var waiting = turns[mod], !waiting.isEmpty {
            // The place passes straight to the next: the count stays.
            let next = waiting.removeFirst()
            turns[mod] = waiting.isEmpty ? nil : waiting
            next.resume()
        } else {
            running[mod] = max(0, running[mod, default: 1] - 1)
        }
    }

    /// For tests: returns when no data run is on its way.
    func settle() async {
        for _ in 0..<1_000 where !busy.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
    }
}
