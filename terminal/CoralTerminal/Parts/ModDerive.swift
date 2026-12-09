import CoralKit
import CoralParts
import Foundation
import Observation

/// The marks on tabs (I3, `export function marks(data)`): by tab, each mod's mark, drawn by Coral (`TabMarkView`).
/// Declarative: each time a mod's marks for a project are worked out again, what it gave there before is replaced.
/// One for the app: tab ids are unique across windows.
@MainActor
@Observable
final class TabMarks {
    static let shared = TabMarks()

    struct Placed: Equatable {
        let mod: String
        /// The project's id, where the mod has its yes.
        let project: String
        let mark: ModMarks.Mark
        /// The mod's name as Coral shows it ("GitHub", or "community mod" for one that would pass for Coral's).
        var name: String = ""
        /// Coral's own mod: its mark wins on a tab another mod marks too.
        var bundled = false
    }

    /// By tab id, then mod id.
    private(set) var byTab: [String: [String: Placed]] = [:]
    /// A click on a mark: the press goes to whoever opens its link (the mod's `opens: ["links"]`, the broker). Nil
    /// opens nothing.
    @ObservationIgnored var opener: (@MainActor (Placed) -> Void)?

    /// The mark a tab shows: one at a time, Coral's own mod's first, then the first by id, so which one never jumps
    /// between draws.
    func mark(for tab: String) -> Placed? {
        byTab[tab]?.values.min { a, b in a.bundled != b.bundled ? a.bundled : a.mod < b.mod }
    }

    /// One mod's mark on a tab, for its own ask's "PR #42".
    func mark(for tab: String, mod: String) -> Placed? { byTab[tab]?[mod] }

    /// What `mod` marks in `project` now, by tab: everything it marked there before goes.
    func set(_ marks: [String: ModMarks.Mark], mod: String, project: String, name: String = "", bundled: Bool = false) {
        var next = byTab
        for (tab, placed) in next where placed[mod]?.project == project && marks[tab] == nil {
            next[tab]?[mod] = nil
            if next[tab]?.isEmpty == true { next[tab] = nil }
        }
        for (tab, mark) in marks {
            next[tab, default: [:]][mod] = Placed(mod: mod, project: project, mark: mark, name: name, bundled: bundled)
        }
        if next != byTab { byTab = next }
    }

    /// The mod is off or gone, or its yes in a project went: its marks there (or everywhere) go.
    func clear(mod: String, project: String? = nil) {
        set([:], mod: mod, project: project ?? "")
        guard project == nil else { return }
        var next = byTab
        for tab in next.keys { next[tab]?[mod] = nil }
        next = next.filter { !$0.value.isEmpty }
        if next != byTab { byTab = next }
    }

    /// Every mod and project something is marked for.
    var placed: Set<ModDataFeed.Target> {
        Set(byTab.values.flatMap { $0.values.map { ModDataFeed.Target(mod: $0.mod, project: $0.project) } })
    }

    /// A click on a tab's mark, or on an ask's "PR #42" (`mod`: that mod's own mark, never another's).
    func open(_ tab: String, mod: String? = nil) {
        guard let placed = mod.map({ mark(for: tab, mod: $0) }) ?? mark(for: tab) else { return }
        opener?(placed)
    }
}

/// Calls a mod's `marks(data)` and `sends(data)` (I3) whenever its data in a project changes, and hands what they give
/// to Coral: marks to `TabMarks`, offers to `ModSends`, which asks the person. Their data is the mod's own data entries
/// in that project (`ModDataFeed.values`) with `runs`; they run only while the feed runs there (a copy shows with a
/// yes, or a `while: "open"` command and a yes), so nothing is marked or offered in a project without one. What they
/// give is read strictly (`ModMarks`): only tabs of that project, everything else dropped and written to the mod's `.log`.
@MainActor
final class ModDerive {
    weak var manager: PartsManager?
    private(set) var marks: TabMarks
    private(set) var sends: ModSends
    /// Targets whose data changed while a derive for them was on its way: they derive again after it.
    private var again: Set<ModDataFeed.Target> = []
    private var deriving: Set<ModDataFeed.Target> = []
    private var watchingProjects = false

    init(manager: PartsManager, marks: TabMarks = .shared, sends: ModSends = .shared) {
        self.manager = manager
        self.marks = marks
        self.sends = sends
    }

    static func register(_ manager: PartsManager) {
        let derive = ModDerive(manager: manager)
        manager.derive = derive
        // After the manager's own: the copies draw, then the marks and offers are worked out from the same values.
        let drawn = manager.feed.changed
        manager.feed.changed = { [weak derive] target in
            drawn?(target)
            derive?.changed(target)
        }
        manager.whenSynced { [weak derive] in derive?.synced() }
        manager.whenUnloaded { [weak derive] mod in derive?.unloaded(mod) }
        manager.whenRemoved { [weak derive] mod in derive?.removed(mod) }
        derive.use(marks: derive.marks, sends: derive.sends)
    }

    /// Where its marks and asks go: the app's own, or a test's.
    func use(marks: TabMarks, sends: ModSends) {
        self.marks = marks
        self.sends = sends
        marks.opener = { [weak self] placed in self?.open(placed) }
        sends.manifests = { [weak manager = self.manager] mod in manager?.manifest(of: mod) }
    }

    // MARK: Working them out

    /// The mod's data in a project changed: its marks and offers there are worked out again (once at a time).
    func changed(_ target: ModDataFeed.Target) {
        guard let manager, !(manager.derives[target.mod] ?? []).isEmpty else { return }
        guard !deriving.contains(target) else {
            again.insert(target)
            return
        }
        deriving.insert(target)
        Task { @MainActor [weak self] in
            await self?.derive(target)
            guard let self else { return }
            self.deriving.remove(target)
            if self.again.remove(target) != nil { self.changed(target) }
        }
    }

    private func runs(_ target: ModDataFeed.Target) -> Bool {
        guard let feed = manager?.feed else { return false }
        return feed.active.contains(target) || feed.open.contains(target)
    }

    /// What each target was last worked out from, as JSON: the same data again (a run that only flipped `loading`)
    /// calls neither export.
    private var lastData: [ModDataFeed.Target: String] = [:]
    /// Each tab's commits, as Coral last read them, by tab id.
    private var heads: [String: (folder: String, at: Date, commits: [String])] = [:]
    /// How long a tab's commits are taken as read.
    var headsFresh: TimeInterval = 10

    func derive(_ target: ModDataFeed.Target) async {
        guard let manager, let manifest = manager.manifest(of: target.mod), runs(target) else { return }
        let exports = manager.derives[target.mod] ?? []
        let projectTabs = manager.projectTabs(target.project)
        // Commits only for a mod that may send to an agent or read git anyway: no other mod learns them.
        let seesHeads = manifest.powers.agents.contains("send") || manifest.powers.reads.contains("git")
        let tabHeads = seesHeads ? await commits(of: projectTabs.map(\.id)) : [:]
        guard runs(target) else { return }
        var values = Self.withoutLoading(manager.feed.values(target))
        // Coral's own, never the mod's: each tab's local HEAD and upstream tip, and for Coral's own mod the gh login.
        if seesHeads { values["heads"] = .object(tabHeads.mapValues { .array($0.map(JSONValue.string)) }) }
        if manager.isBundled(target.mod), case .signedIn(let login?) = GitHubSetup.shared.login { values["login"] = .string(login) }
        guard let data = String(data: RunnerCoding.encode(JSONValue.object(values)), encoding: .utf8) else { return }
        guard lastData[target] != data else { return }
        lastData[target] = data
        let reply = await manager.client.derive(part: target.mod, data: data)
        // Its yes may have gone, or the mod changed, while it ran: what it gave is for nobody now.
        guard runs(target), manager.manifest(of: target.mod) == manifest else { return }
        guard reply.status == .ok else {
            log(target.mod, "marks and sends did not run: \(reply.error ?? reply.status.rawValue)")
            return
        }
        let tabs = Set(manager.projectTabs(target.project).map(\.id))
        if exports.contains("marks") {
            let read = ModMarks.marks(Self.json(reply.marks))
            var kept: [String: ModMarks.Mark] = [:], elsewhere = 0
            for (tab, mark) in read.byTab {
                guard tabs.contains(tab) else {
                    elsewhere += 1
                    continue
                }
                if let mark { kept[tab] = mark }
            }
            let bundled = manager.isBundled(target.mod)
            let sender = bundled && target.mod == ModSender.github.id
                ? ModSender.github : ModSender(id: target.mod, name: manifest.name, author: manifest.author?.name)
            marks.set(kept, mod: target.mod, project: target.project, name: sender.name, bundled: bundled)
            let problems = read.problems + (elsewhere > 0 ? ["marks: \(elsewhere) tab(s) not in this project were dropped"] : [])
            log(target.mod, problems)
        }
        if exports.contains("sends") {
            let read = ModMarks.sends(Self.json(reply.sends))
            let folder = manager.projectFolder?(target.project)
            let result = sends.offers(read.byTab, mod: target.mod, manifest: manifest, bundled: manager.isBundled(target.mod),
                                      project: target.project, folder: folder, tabs: tabs, heads: tabHeads,
                                      logs: manager.feed.jobLogs(target))
            manager.feed.setJobs(target, result.jobs)
            let problems = read.problems + result.problems
            log(target.mod, problems)
        }
    }

    /// The data with every `loading` flag dropped: a run starting changes nothing a mark or an offer reads.
    static func withoutLoading(_ values: [String: JSONValue]) -> [String: JSONValue] {
        func strip(_ value: JSONValue) -> JSONValue {
            guard case .object(var object) = value else { return value }
            object["loading"] = nil
            return .object(object.mapValues(strip))
        }
        var out = values
        if let status = out[ModData.statusKey] { out[ModData.statusKey] = strip(status) }
        return out
    }

    /// Each tab's commits (`TabHeads`), read off the main actor in its own folder (the broker's `tabFolders`), kept for
    /// `headsFresh`.
    private func commits(of tabs: [String]) async -> [String: [String]] {
        guard let broker = manager?.broker else { return [:] }
        var out: [String: [String]] = [:]
        var toRead: [(String, String)] = []
        let now = Date()
        for tab in tabs {
            guard let folder = broker.tabFolders(tab)?.folder else { continue }
            if let known = heads[tab], known.folder == folder, now.timeIntervalSince(known.at) < headsFresh {
                out[tab] = known.commits
            } else {
                toRead.append((tab, folder))
            }
        }
        guard !toRead.isEmpty else { return out }
        let read = await Task.detached { toRead.map { ($0.0, $0.1, TabHeads.read($0.1)) } }.value
        for (tab, folder, commits) in read {
            heads[tab] = (folder, Date(), commits)
            out[tab] = commits
        }
        return out
    }

    private static func json(_ text: String?) -> JSONValue? {
        guard let text, let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    private func log(_ mod: String, _ text: String) { log(mod, [text]) }

    /// A record each: a mod's words inside one never start a line of their own (`PartFiles.log`).
    private func log(_ mod: String, _ lines: [String]) {
        guard let manager else { return }
        PartFiles.log(lines: lines, for: mod, in: manager.folder)
    }

    // MARK: What holds

    /// What may run was worked out again: a mod's marks and asks go from every project where it no longer runs
    /// (its yes taken back, Don't allow, a pause, the window closed). The projects windows hold are watched, so a
    /// project opened or closed works it out again too.
    func synced() {
        guard let manager else { return }
        let running = manager.feed.active.union(manager.feed.open)
        for target in marks.placed where !runs(target) { marks.clear(mod: target.mod, project: target.project) }
        sends.keepOnly { runs(ModDataFeed.Target(mod: $0, project: $1)) }
        // Its yes taken back, a pause, the mod off: what it holds for the agents in that project goes too.
        for target in lastRunning.subtracting(running) {
            sends.cancelHeld(mod: target.mod, tabs: Set(manager.projectTabs(target.project).map(\.id)))
            lastData[target] = nil
        }
        lastRunning = running
        for mod in askWhenLoaded where manager.isBundled(mod) {
            askWhenLoaded.remove(mod)
            askForOpenProject(mod)
        }
        watchProjects()
    }

    /// Coral's own mods just turned on (`GitHubSetup`): once loaded, the card asks in the project the person is in.
    var askWhenLoaded: Set<String> = []

    private var lastRunning: Set<ModDataFeed.Target> = []

    /// The project the person is in (the window in front), for Coral's own mod: turned on, or Show on the hint, the
    /// consent card asks there and only there, never carried over from another project's yes (I3, B1). Every other
    /// project turns on from its own switch in Settings › Integrations.
    func askForOpenProject(_ mod: String) {
        guard let manager, let consent = manager.consent, manager.isBundled(mod), let manifest = manager.manifest(of: mod),
              let folder = GitHubSetup.openProjectFolder() else { return }
        Task { @MainActor in
            guard await GitHubRemoteCache.shared.check(folder) else { return }
            consent.shown(manifest, project: folder, carryOver: false)
        }
    }

    private func watchProjects() {
        guard let manager, !watchingProjects else { return }
        watchingProjects = true
        _ = withObservationTracking { manager.knownProjects() } onChange: { [weak self] in
            Task { @MainActor in
                self?.watchingProjects = false
                self?.manager?.syncFeeds()
            }
        }
    }

    /// The mod is off or gone: its marks and asks go with it.
    /// Put away (removed, or off): its marks and asks go; what it kept stays.
    func unloaded(_ mod: String) {
        marks.clear(mod: mod)
        sends.unloaded(mod)
        sends.cancelHeld(mod: mod, tabs: nil)
        lastData = lastData.filter { $0.key.mod != mod }
        lastRunning = lastRunning.filter { $0.mod != mod }
    }

    /// Removed for good: what the person said to its sends goes too.
    func removed(_ mod: String) {
        sends.removed(mod)
    }

    /// A click on a mark: its link opens only when the mod has `opens: ["links"]` and its yes there (the broker
    /// checks, and logs it), and only http or https.
    func open(_ placed: TabMarks.Placed) {
        guard let manager, let url = placed.mark.url, let manifest = manager.manifest(of: placed.mod),
              manifest.powers.opens.contains("links"), let folder = manager.projectFolder?(placed.project),
              let scheme = URL(string: url)?.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
        _ = manager.broker?.openLink(url, for: manifest, project: folder)
    }
}
