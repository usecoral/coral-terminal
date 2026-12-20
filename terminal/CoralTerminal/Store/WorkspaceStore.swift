import AppKit
import SwiftUI
import Foundation
import Observation
import os
import TerminalKit

/// The real workspace (T2.1 to T2.3, brought forward by T0.5): the window's projects, groups and tabs, loaded from
/// the database at launch and saved on every change, with each tab's pty-host session so a relaunch after a crash or
/// a force quit reattaches it. Quitting still ends every shell (the user, 2026-11-08), so after ⌘Q each tab comes
/// back with a new shell in its folder.
enum WorkspaceStore {
    private static let log = Logger(subsystem: "app.usecoral.Terminal", category: "workspace")

    /// What a launch brings back: the window's data, the launches of the agents still running, and for each tab the
    /// session to reattach (alive in a host) and the folder a new shell starts in.
    struct Restored {
        var snapshot: WorkspaceSnapshot
        var launches: [String: TabLaunch] = [:]
        var sessions: [String: UUID] = [:]
        var folders: [String: String] = [:]
        /// Tabs that were put away when saved, with when. Never a tab that needs you.
        var putAway: [String: Date] = [:]
        /// AS9: the snoozed ones among them, with when they come back; Keep in the list; last activity.
        var snoozed: [String: Date] = [:]
        var kept: Set<String> = []
        var active: [String: Date] = [:]
        var reasons: [String: AutoAwayReason] = [:]
    }

    /// The live state a save reads, by tab id where keyed.
    struct Live {
        var projects: [Project]
        var groups: [TabGroup]
        var tabs: [TabItem]
        var launches: [String: TabLaunch]
        /// Where each tab's shell started (the store's prepared folder).
        var folders: [String: String]
        /// Each tab's host session: its surface's, else the one saved for it while its surface isn't made yet.
        var sessions: [String: UUID]
        /// Each agent tab's own session id as the window follows it now (Copy resume command's): a Codex id its hooks
        /// reported, a new one after /clear. Wins over the id the agent was started with.
        var agentSessions: [String: String] = [:]
        /// The tabs put away now, with when, so a relaunch keeps them in the fold.
        var putAway: [String: Date] = [:]
        /// AS9: snoozes, Keep in the list and last activity, by tab.
        var snoozed: [String: Date] = [:]
        var kept: Set<String> = []
        var active: [String: Date] = [:]
        var reasons: [String: AutoAwayReason] = [:]
    }

    // MARK: The window

    /// The one window on the saved workspace, while it is open.
    @MainActor private static weak var window: WorkspaceWindowController?

    /// The window on the saved workspace while it is open (the menu bar's Recently Closed reads its list).
    @MainActor static var openWindowController: WorkspaceWindowController? { window }

    /// Opens the window on the saved workspace, or brings it forward when it is open: projects, groups and tabs from
    /// the database, each tab's session reattached when a host still runs it. A Debug run asking for the sample
    /// (`usesSample`) gets a window on it instead, and saves nothing.
    @MainActor
    @discardableResult
    static func openWindow() -> WorkspaceWindowController {
        #if DEBUG
        if usesSample { return WorkspaceWindowController.open(source: SampleWorkspace()) }
        #endif
        if let window {
            window.window.makeKeyAndOrderFront(nil)
            return window
        }
        guard let database = TerminalSettings.shared.database ?? (try? TerminalDatabase.inMemory()) else {
            return WorkspaceWindowController.open(source: Snapshot(WorkspaceSnapshot(projects: [], groups: [], tabs: [],
                                                                                    asks: [:], inspectors: [:])))
        }
        // Off the way to the first window; reads already skip what it removes. A lead's message the last window still
        // held is never typed now: its queue went with that window (MS0.2b).
        let opened = Date()
        Task.detached(priority: .utility) {
            do {
                try database.pruneRecentlyClosed()
                try database.pruneFaceMessages()
            } catch {
                log.error("Couldn't prune Recently closed: \(String(describing: error), privacy: .public)")
            }
            // On its own: a prune that failed must not leave these held, which `read` would call not typed forever.
            do {
                let dropped = try database.dropHeldFaceMessages(before: opened)
                if dropped > 0 { log.notice("Dropped \(dropped, privacy: .public) agent messages still held when Coral closed") }
            } catch {
                log.error("Couldn't drop held agent messages: \(String(describing: error), privacy: .public)")
            }
            // The pasted images of tabs that are in neither the window nor Recently closed any more go too (T5.7).
            if let kept = PastedImageStore.keptTabs(in: database) {
                await MainActor.run { PastedImageStore.sweepApp(keeping: kept) }
            }
        }
        let rows: WorkspaceRows
        do {
            rows = try database.workspaceRows()
        } catch {
            log.error("Couldn't read the workspace: \(String(describing: error), privacy: .public)")
            rows = WorkspaceRows()
        }
        let ids = Set(rows.panes.compactMap { $0.hostSession.flatMap(UUID.init(uuidString:)) })
        let alive = census(ids)
        for (session, route) in alive { PTYHostClient.remember(session, route: route) }
        // Restore agents? (T4.2): after the Mac restarted, the tabs it ended are offered back. A run that ended on a
        // force quit or crash ended nothing (the host kept every tab), so it only gets a note.
        let memory = RestoreMemory(defaults: .standard)
        // Only this run's first window reads how the last run ended: later opens find this run's own mark.
        let firstOpen = !launchNoted
        launchNoted = true
        let crashed = firstOpen && memory.lastRunEndedUnexpectedly
        var boot = BootClock.bootTime()
        var lastLaunch = memory.lastLaunch
        #if DEBUG
        // Debug: `-PretendRestart 1` offers as if the Mac had just restarted (a tagged build's own data only).
        if LaunchArgument.integer("PretendRestart") == 1 {
            boot = Date().addingTimeInterval(-90)
            lastLaunch = .distantPast
        }
        #endif
        let pending = memory.pending
        // The login records are read only when this launch can offer after a restart.
        let restarted = pending == nil && boot != nil && lastLaunch != nil && boot! > lastLaunch!
        let offer = RestoreOffer.decide(rows: rows, alive: Set(alive.keys), boot: boot,
                                        downAt: restarted ? boot.flatMap(BootClock.downTime(before:)) : nil,
                                        lastLaunch: lastLaunch, pending: pending)
        if firstOpen { memory.launched(offer: offer) }
        if !quitWatched {
            quitWatched = true
            NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                                   queue: .main) { _ in RestoreMemory(defaults: .standard).quitting() }
        }
        let restored = restore(rows, alive: Set(alive.keys), offered: Set(offer?.tabs ?? []))
        let model = WorkspaceModel(source: Snapshot(restored.snapshot))
        for (tab, launch) in restored.launches { model.setLaunch(launch, for: tab) }
        apply(restored, to: model)
        // The sidebar opens as it was left: All or a project, All's sort and the order of its one list.
        let defaults = UserDefaults.standard
        model.restoreScope(all: defaults.bool(forKey: allShownKey),
                           sort: defaults.string(forKey: allSortKey).flatMap(AllSort.init(rawValue:)) ?? .byProject,
                           list: defaults.stringArray(forKey: allListKey) ?? [],
                           projectsAZ: defaults.object(forKey: projectsAZKey) as? Bool ?? true,
                           project: defaults.string(forKey: openProjectKey),
                           openTabs: defaults.dictionary(forKey: openTabsKey) as? [String: String] ?? [:])
        model.scopeChanged = { [weak model] in
            guard let model else { return }
            defaults.set(model.allShown, forKey: allShownKey)
            defaults.set(model.allSort.rawValue, forKey: allSortKey)
            defaults.set(model.listOrder, forKey: allListKey)
            defaults.set(model.projectsAZ, forKey: projectsAZKey)
        }
        model.openChanged = { [weak model] in
            guard let model else { return }
            defaults.set(model.selectedProjectID, forKey: openProjectKey)
            defaults.set(model.openTabsByProject, forKey: openTabsKey)
        }
        let controller = WorkspaceWindowController.open(actions: CoralActions(model: model)) { store in
            for (tab, folder) in restored.folders {
                if let session = restored.sessions[tab] {
                    store.restore(tab, session: session, folder: folder)
                } else {
                    store.prepare(tab, folder: folder, line: nil)
                }
            }
        }
        let saver = WorkspaceSaver(database: database, model: model, surfaces: controller.store, saved: rows,
                                   sessions: restored.sessions)
        saver.projectsDeleted = { PastedImageStore.sweepApp(by: database) }
        // Recently closed (T4.3): the menus list this database's closed tabs, and a tab saves the session its agent
        // reports, so a reopened or restored tab resumes the conversation it last had.
        let closedList = controller.ui.recentlyClosed
        closedList.source = database
        closedList.refresh()
        saver.tabsClosed = { [weak closedList] in closedList?.refresh() }
        saver.agentSession = { [weak controller] tab in controller?.savedSession(tab) }
        controller.agentSessionChanged = { [weak saver] in saver?.schedule() }
        saver.start()
        controller.servers.start()
        controller.closed = { [weak controller] in
            saver.finish()
            controller?.servers.stopWatching()
            controller?.closedRestore?()
        }
        if let offer {
            let ask = RestoreAgents(offer: offer, starter: controller.starter, memory: memory)
            ask.onFinish = { [weak ui = controller.ui] in
                withAnimation(Motion.standard) { ui?.restoreAgents = nil }
            }
            controller.ui.restoreAgents = ask
            controller.closedRestore = { ask.stop() }
            log.notice("Restore: offering \(offer.tabs.count, privacy: .public) tabs after a restart")
        } else if crashed, !alive.isEmpty {
            model.showToast(Toast(text: "After a force quit or crash: nothing to restore. Agents kept running.",
                                  dot: true))
        }
        window = controller
        #if MISSIONS
        // MS1.4 and MS1.5 at launch, now that the window holds the host's sessions: recovery reads which tabs still
        // run from the host (`alive`), and the guard's leads and briefs follow the store again (MS2).
        if firstOpen {
            do {
                let done = try AgentActs.shared.missionsLaunched(liveTabs: Set(restored.sessions.keys))
                if !done.recovered.interrupt.isEmpty || !done.recovered.requeue.isEmpty || !done.swept.isEmpty {
                    log.notice("Missions: \(done.recovered.interrupt.count, privacy: .public) interrupted, \(done.recovered.requeue.count, privacy: .public) steps requeued, \(done.swept.count, privacy: .public) folders swept")
                }
            } catch {
                log.error("Couldn't recover missions: \(String(describing: error), privacy: .public)")
            }
        }
        #endif
        return controller
    }

    @MainActor private static var quitWatched = false
    /// This run noted its launch (`RestoreMemory.launched`).
    @MainActor private static var launchNoted = false

    private static let allShownKey = "CoralTerminalAllShown"
    private static let allSortKey = "CoralTerminalAllSort"
    private static let allListKey = "CoralTerminalAllListOrder"
    private static let projectsAZKey = "CoralTerminalProjectsAZ"
    private static let openProjectKey = "CoralTerminalOpenProject"
    private static let openTabsKey = "CoralTerminalOpenTabs"

    #if DEBUG
    /// Debug: `-SampleWorkspace YES`, or any other `-Sample…` switch (they show fixtures on the sample's tabs), opens
    /// the sample. `-SampleWorkspace NO` wins. The switches that only change where files are or how the window looks
    /// leave the saved workspace.
    static var usesSample: Bool {
        let keys = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain).keys
        return usesSample(arguments: Set(keys), sampleWorkspace: LaunchArgument.string("SampleWorkspace"))
    }

    static func usesSample(arguments: Set<String>, sampleWorkspace: String?) -> Bool {
        if let sampleWorkspace { return ["1", "yes", "true"].contains(sampleWorkspace.lowercased()) }
        let real: Set<String> = ["SampleDatabase", "SampleConfigFolder", "SampleAppearance"]
        return arguments.contains { $0.hasPrefix("Sample") && !real.contains($0) }
    }
    #endif

    /// A snapshot handed over as it is.
    struct Snapshot: WorkspaceSource {
        let value: WorkspaceSnapshot
        init(_ value: WorkspaceSnapshot) { self.value = value }
        func snapshot() -> WorkspaceSnapshot { value }
    }

    // MARK: Loading

    /// The fold, snoozes, ticks and activity of `restored` onto a new window's model, in the order that keeps a snooze
    /// that woke at launch counted as active now.
    @MainActor
    static func apply(_ restored: Restored, to model: WorkspaceModel) {
        model.restorePutAway(restored.putAway)
        model.restoreKept(restored.kept, active: restored.active, reasons: restored.reasons)
        model.restoreSnoozed(restored.snoozed)
    }

    /// The rows as the window shows them. A pane whose session is in `alive` reattaches; any other tab gets a new
    /// shell, and an agent tab whose session is gone comes back as a Terminal tab (its agent isn't running). An agent
    /// tab in `offered` (Restore agents?, T4.2) stays an agent tab, as it was when the Mac restarted, with a launch
    /// waiting to resume its session (`TabLaunch.awaitsRestore`) until the sheet is answered; nothing runs in it yet.
    static func restore(_ rows: WorkspaceRows, alive: Set<UUID>, offered: Set<String> = [], now: Date = Date()) -> Restored {
        let folders = Dictionary(rows.projects.map { ($0.id, $0.folder) }, uniquingKeysWith: { a, _ in a })
        let projects = rows.projects.map { p in
            Project(id: p.id, name: p.name, path: Project.shownPath(p.folder), color: RGB(hex: UInt32(p.color & 0xFFFFFF)),
                    pinned: p.pinned, folder: p.folder)
        }
        let groups = rows.groups.filter { folders[$0.projectID] != nil }.map { g in
            TabGroup(id: g.id, projectID: g.projectID, name: g.name, tint: GroupTint(rawValue: g.tint) ?? .none)
        }
        let groupIDs = Set(groups.map(\.id))
        var panes: [String: PaneRecord] = [:]
        for pane in rows.panes where panes[pane.tabID] == nil { panes[pane.tabID] = pane }
        var restored = Restored(snapshot: WorkspaceSnapshot(projects: projects, groups: groups, tabs: [], asks: [:],
                                                            inspectors: [:]))
        for record in rows.tabs {
            guard let projectFolder = folders[record.projectID] else { continue }
            // A build room's tab is never saved (P8.8); one found anyway doesn't come back: its room is gone.
            if RoomTab.isInRoom(record.cwd) { continue }
            let session = panes[record.id]?.hostSession.flatMap(UUID.init(uuidString:))
            let live = session.map(alive.contains) ?? false
            let agentKind = record.agentKind.flatMap(AgentKind.init(rawValue:)).flatMap { $0 == .shell ? nil : $0 }
            let waiting = record.kind == .agent && !live && offered.contains(record.id) ? agentKind : nil
            let running = record.kind == .agent && live ? agentKind : nil
            let shown = running ?? waiting
            let branch = record.branch ?? ""
            // A reattached agent keeps the state it was saved with (working, done, needs you), so an update's relaunch
            // doesn't blank every row; its file's next turn (`checkTurn`) or its next hook moves it on from there.
            let status = shown == nil ? .idle : record.state.flatMap(AgentStatus.init(rawValue:)) ?? .idle
            var tab = TabItem(
                id: record.id, projectID: record.projectID,
                groupID: record.groupID.flatMap { groupIDs.contains($0) ? $0 : nil }, title: record.title,
                kind: shown ?? .shell, agentName: shown.map { record.agentName ?? $0.displayName } ?? AgentKind.shell.displayName,
                model: shown == nil ? nil : record.model, branch: branch, status: status,
                detail: shown == nil ? branch : "", pinned: record.pinned, last: "", next: nil,
                lastSeen: shownTime(record.lastSeen, now: now), since: shown == nil ? nil : record.stateSince)
            tab.textStep = TabItem.textStep(record.textStep ?? 0)
            tab.startedBy = record.startedBy
            tab.startedTask = record.startedTask
            tab.startedRun = record.startedRun
            tab.continuedFromTab = record.continuedFrom
            // A tab that needs you is never in the fold, whatever the file says.
            if let away = record.putAwayAt, status != .needsYou {
                restored.putAway[record.id] = away
                if let until = record.snoozedUntil { restored.snoozed[record.id] = until }
                if let reason = record.putAwayReason.flatMap(AutoAwayReason.init(saved:)) { restored.reasons[record.id] = reason }
            }
            if record.keepInList { restored.kept.insert(record.id) }
            // A row from before AS9 has none: it counts from this launch, so an update puts nothing away at once.
            if let active = record.lastActive { restored.active[record.id] = active }
            restored.snapshot.tabs.append(tab)
            restored.folders[record.id] = record.cwd
            if live, let session { restored.sessions[record.id] = session }
            let worktree = record.worktree.flatMap { path in
                record.worktreeRepo.map { Worktree(repo: $0, path: path, branch: branch) }
            }
            if let waiting {
                restored.launches[record.id] = TabLaunch(
                    kind: waiting, agentName: tab.agentName, projectFolder: projectFolder, workingFolder: record.cwd,
                    task: "", model: record.modelID, sessionID: record.sessionID, resumes: record.sessionID,
                    worktree: worktree, scriptID: nil, state: .awaitingRestore)
            } else if let running {
                // Typed: the agent runs in a shell that stays, so when it exits the tab turns back into a Terminal
                // (T0.15), whether it was typed or started from the card. A started agent still in its live session
                // keeps the run its lead may act on (MS0.2: after an app restart every child left its lead's tree);
                // another agent typed there later gives way as before (`AgentTrees.keepsLineage`).
                restored.launches[record.id] = TabLaunch(
                    kind: running, agentName: tab.agentName, projectFolder: projectFolder, workingFolder: record.cwd,
                    task: record.title, model: record.modelID, sessionID: record.sessionID, worktree: worktree,
                    scriptID: record.startedBy == nil ? nil : record.startedRun, state: .started, typed: true)
            } else if let worktree {
                // A Terminal tab in its own worktree keeps it, so closing the tab still offers to remove it.
                restored.launches[record.id] = TabLaunch(
                    kind: .shell, agentName: tab.agentName, projectFolder: projectFolder, workingFolder: record.cwd,
                    task: record.title, model: nil, sessionID: nil, worktree: worktree, scriptID: nil, state: .plain)
            }
        }
        return restored
    }

    /// "now", "18:40", "yesterday 18:40", "3 Nov" (the time in the Mac's own format): when a tab was last seen, as
    /// its hover card says it.
    static func shownTime(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if abs(now.timeIntervalSince(date)) < 60 { return "now" }
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return time }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "yesterday \(time)"
        }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }

    // MARK: Saving

    /// The live state as rows. Only projects with a folder on this Mac are kept (a sample project has none). Times
    /// carry over from `previous`; a row that changed is last seen `now`. A Terminal tab keeps the agent fields its
    /// row had (an agent tab whose agent ended), so a later restore can still resume that session.
    static func rows(_ live: Live, previous: WorkspaceRows, now: Date = Date()) -> WorkspaceRows {
        let oldProjects = Dictionary(previous.projects.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let oldTabs = Dictionary(previous.tabs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var rows = WorkspaceRows()
        var folders: [String: String] = [:]
        for (i, project) in live.projects.enumerated() {
            guard let folder = project.folder else { continue }
            folders[project.id] = folder
            rows.projects.append(ProjectRecord(id: project.id, folder: folder, name: project.name, color: hex(project.color),
                                               pinned: project.pinned, position: i,
                                               created: oldProjects[project.id]?.created ?? now))
        }
        var groupPositions: [String: Int] = [:]
        var kept = Set<String>()
        for group in live.groups where folders[group.projectID] != nil {
            let position = groupPositions[group.projectID, default: 0]
            groupPositions[group.projectID] = position + 1
            kept.insert(group.id)
            rows.groups.append(GroupRecord(id: group.id, projectID: group.projectID, name: group.name,
                                           tint: group.tint.rawValue, position: position))
        }
        var tabPositions: [String: Int] = [:]
        for tab in live.tabs {
            guard let projectFolder = folders[tab.projectID] else { continue }
            let launch = live.launches[tab.id]
            // A build room's tab (P8.8) is never kept: no Restore, no Reopen, no Recently closed.
            if launch?.room != nil { continue }
            let position = tabPositions[tab.projectID, default: 0]
            tabPositions[tab.projectID] = position + 1
            let old = oldTabs[tab.id]
            let agent = tab.kind != .shell
            let cwd = launch?.workingFolder ?? live.folders[tab.id] ?? old?.cwd ?? projectFolder
            var record = TabRecord(
                id: tab.id, projectID: tab.projectID, groupID: tab.groupID.flatMap { kept.contains($0) ? $0 : nil },
                position: position, title: tab.title, kind: agent ? .agent : .shell,
                agentKind: agent ? tab.kind.rawValue : old?.agentKind,
                sessionID: agent ? live.agentSessions[tab.id] ?? launch?.sessionID : old?.sessionID,
                transcriptPath: old?.transcriptPath, cwd: cwd, branch: tab.branch.isEmpty ? nil : tab.branch,
                worktree: launch?.worktree?.path ?? (agent ? nil : old?.worktree), pinned: tab.pinned,
                created: old?.created ?? now, lastSeen: old?.lastSeen ?? now,
                agentName: agent ? tab.agentName : old?.agentName, model: agent ? tab.model : nil,
                modelID: agent ? launch?.model : old?.modelID,
                worktreeRepo: launch?.worktree?.repo ?? (agent ? nil : old?.worktreeRepo),
                state: agent ? tab.status.rawValue : nil, stateSince: agent ? tab.since : nil,
                textStep: tab.textStep == 0 ? nil : tab.textStep, startedBy: tab.startedBy,
                startedTask: tab.startedTask.map { String($0.prefix(TabItem.startedTaskLimit)) },
                continuedFrom: tab.continuedFromTab, putAwayAt: live.putAway[tab.id], startedRun: tab.startedRun,
                snoozedUntil: live.putAway[tab.id] == nil ? nil : live.snoozed[tab.id], keepInList: live.kept.contains(tab.id),
                lastActive: live.active[tab.id] ?? old?.lastActive,
                putAwayReason: live.putAway[tab.id] == nil ? nil : live.reasons[tab.id]?.saved)
            // A state change alone isn't the tab being seen: it is saved without moving lastSeen.
            if let old, record.withState(of: old) != old { record.lastSeen = now }
            rows.tabs.append(record)
            if let session = live.sessions[tab.id] {
                rows.panes.append(PaneRecord(id: tab.id, tabID: tab.id, position: 0, cwd: cwd,
                                             hostSession: session.uuidString))
            }
        }
        return rows
    }

    /// What to write to go from `old` to `new`. A tab that went while its project stays was closed (it goes to
    /// Recently closed); a project that went takes its groups, tabs and panes with it.
    static func change(from old: WorkspaceRows, to new: WorkspaceRows) -> WorkspaceChange {
        func changed<R: StoreRecord>(_ new: [R], _ old: [R], id: (R) -> String) -> [R] {
            let before = Dictionary(old.map { (id($0), $0) }, uniquingKeysWith: { a, _ in a })
            return new.filter { before[id($0)] != $0 }
        }
        func gone<R>(_ old: [R], _ new: [R], id: (R) -> String) -> [String] {
            let now = Set(new.map(id))
            return old.map(id).filter { !now.contains($0) }
        }
        let deletedProjects = gone(old.projects, new.projects, id: \.id)
        let projectsGone = Set(deletedProjects)
        let tabsGone = Set(gone(old.tabs, new.tabs, id: \.id))
        return WorkspaceChange(
            projects: changed(new.projects, old.projects, id: \.id),
            groups: changed(new.groups, old.groups, id: \.id),
            tabs: changed(new.tabs, old.tabs, id: \.id),
            panes: changed(new.panes, old.panes, id: \.id),
            closedTabs: old.tabs.filter { tabsGone.contains($0.id) && !projectsGone.contains($0.projectID) }.map(\.id),
            deletedPanes: gone(old.panes, new.panes, id: \.id).filter { !tabsGone.contains($0) },
            deletedGroups: old.groups.filter { g in !new.groups.contains { $0.id == g.id } && !projectsGone.contains(g.projectID) }
                .map(\.id),
            deletedProjects: deletedProjects)
    }

    /// 0xRRGGBB from a color made with `RGB(hex:)`.
    static func hex(_ color: RGB) -> Int {
        func byte(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return byte(color.r) << 16 | byte(color.g) << 8 | byte(color.b)
    }

    // MARK: Hosts

    /// The sessions of `ids` a host still runs, and through which: the bundle's socket host (never started for this)
    /// and, with the agent enabled, the agent's host (launchd starts it for the question; with no session it exits
    /// idle again). Both are asked at once, each answering within about 2 s or counting as none.
    nonisolated static func census(_ ids: Set<UUID>) -> [UUID: PTYHostClient.Route] {
        guard !ids.isEmpty else { return [:] }
        let socket = OSAllocatedUnfairLock<[UUID]?>(initialState: nil)
        let agent = OSAllocatedUnfairLock<[UUID]?>(initialState: nil)
        let group = DispatchGroup()
        DispatchQueue.global(qos: .userInitiated).async(group: group) {
            let listed = PTYHostClient.socketHostSessions()
            socket.withLock { $0 = listed }
        }
        DispatchQueue.global(qos: .userInitiated).async(group: group) {
            let listed = PTYHostClient.agentHostSessions()
            agent.withLock { $0 = listed }
        }
        group.wait()
        var found: [UUID: PTYHostClient.Route] = [:]
        for id in socket.withLock({ $0 }) ?? [] where ids.contains(id) { found[id] = .socket }
        for id in agent.withLock({ $0 }) ?? [] where ids.contains(id) && found[id] == nil { found[id] = .xpc }
        log.notice("Reattach: \(found.count, privacy: .public) of \(ids.count, privacy: .public) saved sessions still run")
        return found
    }
}

/// Saves the window's projects, groups and tabs on every change (T0.5), one transaction per turn of the main loop,
/// so a force quit or crash right after a change keeps it. Stops for good when the window loads other data (the
/// Sample menu's Reset), so a sample never overwrites the real workspace.
@MainActor
final class WorkspaceSaver {
    private static let log = Logger(subsystem: "app.usecoral.Terminal", category: "workspace")

    private let database: TerminalDatabase
    private weak var model: WorkspaceModel?
    private weak var surfaces: SurfaceStore?
    private var saved: WorkspaceRows
    /// Sessions saved for tabs whose surface isn't made yet, so a tab not shown since launch keeps its session.
    private var savedSessions: [String: UUID]
    private var scheduled = false
    private var stopped = false
    private var quitObserver: NSObjectProtocol?
    /// Told after a save that deleted a project: its tabs and its Recently closed went with it, and so does what
    /// is kept on disk for them (pasted images, T5.7). Closing a tab never calls it: that one is in Recently closed.
    var projectsDeleted: (() -> Void)?
    /// The agent's own session id the window follows for a tab (`Live.agentSessions`), so a closed or restored tab
    /// resumes the conversation it last had.
    var agentSession: ((TabItem) -> String?)?
    /// Told after a save that put tabs in Recently closed.
    var tabsClosed: (() -> Void)?

    init(database: TerminalDatabase, model: WorkspaceModel, surfaces: SurfaceStore, saved: WorkspaceRows,
         sessions: [String: UUID]) {
        self.database = database
        self.model = model
        self.surfaces = surfaces
        self.saved = saved
        savedSessions = sessions
    }

    /// Starts following the model and the surfaces, and saves once now (a tab that came back as a Terminal tab).
    func start() {
        model?.reloaded = { [weak self] in self?.stop() }
        surfaces?.sessionMade = { [weak self] _, _ in self?.schedule() }
        quitObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // A removed project's Undo ends with Coral: it goes from the database now (K3+).
                self?.model?.forgetAllRemoved()
                self?.saveNow()
            }
        }
        observe()
        saveNow()
    }

    /// Saves what is pending and stops (the window closed).
    func finish() {
        model?.forgetAllRemoved()
        saveNow()
        stop()
    }

    private func stop() {
        guard !stopped else { return }
        stopped = true
        if let quitObserver { NotificationCenter.default.removeObserver(quitObserver) }
        quitObserver = nil
    }

    private func observe() {
        guard !stopped, let model else { return }
        withObservationTracking {
            _ = model.projects
            _ = model.groups
            _ = model.tabs
            _ = model.launches
            _ = model.removedForUndo
            _ = model.putAwayTabs
            _ = model.snoozedUntil
            _ = model.keptInList
            _ = model.awayReasons
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.observe()
                self?.schedule()
            }
        }
    }

    /// Saves on the next turn of the main loop. Also told when a tab's agent reports a session id.
    func schedule() {
        guard !stopped, !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { MainActor.assumeIsolated { self.saveNow() } }
    }

    func saveNow() {
        scheduled = false
        guard !stopped, let model, let surfaces else { return }
        var sessions = savedSessions
        var folders: [String: String] = [:]
        var agentSessions: [String: String] = [:]
        for tab in model.tabs {
            if let session = surfaces.session(of: tab.id) { sessions[tab.id] = session }
            if let folder = surfaces.folder(for: tab.id) { folders[tab.id] = folder }
            if tab.isAgent, let id = agentSession?(tab) { agentSessions[tab.id] = id }
        }
        // A project removed while its Undo can bring it back is kept (K3+): its closed tabs stay in Recently closed.
        let pending = model.removedForUndo
        let live = WorkspaceStore.Live(projects: model.projects + pending.map(\.project),
                                       groups: model.groups + pending.flatMap(\.groups), tabs: model.tabs,
                                       launches: model.launches, folders: folders, sessions: sessions,
                                       agentSessions: agentSessions, putAway: model.putAwayTabs,
                                       snoozed: model.snoozedUntil, kept: model.keptInList, active: model.lastActive,
                                       reasons: model.awayReasons)
        let rows = WorkspaceStore.rows(live, previous: saved)
        let change = WorkspaceStore.change(from: saved, to: rows)
        guard !change.isEmpty else { return }
        do {
            try database.apply(change, at: Date())
            saved = rows
            if !change.deletedProjects.isEmpty { projectsDeleted?() }
            if !change.closedTabs.isEmpty || !change.deletedProjects.isEmpty { tabsClosed?() }
            savedSessions = sessions.filter { id, _ in model.tabs.contains { $0.id == id } }
        } catch {
            Self.log.error("Couldn't save the workspace: \(String(describing: error), privacy: .public)")
            // The next save diffs against what the file holds, so one failed change doesn't fail every later one.
            if let rows = try? database.workspaceRows() { saved = rows }
        }
    }
}
