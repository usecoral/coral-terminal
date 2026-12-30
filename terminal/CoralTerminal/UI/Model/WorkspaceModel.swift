import Foundation
import Observation
import SwiftUI
import TerminalKit

/// How the sidebar lists a project's tabs.
enum SidebarMode: String, Sendable {
    case groups, byState
}

/// Names the window gives tabs and groups.
enum TabNames {
    /// The name a new group starts with, until it is renamed in place.
    static let newGroup = "New group"
    /// The title of an agent started with no task, until the agent names its session.
    static let newSession = "New session"

    /// A tab title from a task: its first six words, first letter capitalized, no trailing punctuation.
    static func title(fromTask task: String) -> String {
        let words = task.split(whereSeparator: \.isWhitespace).prefix(6)
        var title = words.joined(separator: " ")
        while let last = title.unicodeScalars.last, CharacterSet.punctuationCharacters.contains(last) {
            title.unicodeScalars.removeLast()
        }
        guard let first = title.first else { return "" }
        return first.uppercased() + title.dropFirst()
    }
}

extension AgentStatus {
    /// A hook state as a tab's status: an agent that ended leaves the tab idle.
    init(_ state: AgentHookState) {
        self = switch state {
        case .working: .working
        case .needsYou: .needsYou
        case .done: .done
        case .idle, .gone: .idle
        }
    }
}

/// A short note at the bottom of the main pane (screen 2): "New Claude Code in … · filed under …".
struct Toast: Identifiable, Equatable, Sendable {
    let id = UUID()
    var text: String
    /// A green dot before the text: all is well (Restore's "nothing to restore", T4.2).
    var dot = false
    /// "Move", with its key, or nil for a plain note.
    var action: String?
    var key: String?
    /// The tab the action applies to (Move: the tab that was just filed).
    var tabID: String?
    /// Its pill opens `tabID` (Open, AS9's woke early).
    var opensTab = false
    /// Raised by this tab's changes view (Undid, Sending): it shows at the bottom of the changes, or of their
    /// window, where the action was.
    var changesTab: String?
    /// Where it shows: at the bottom of the canvas, or of the sidebar when the action happened there (U.5).
    var place: ToastPlace = .canvas
    /// Its pill undoes the last move of a tab or group (`undoMove`).
    var undoesMove = false
    /// How long it shows. While the pointer is over it, it stays (`WorkspaceModel.holdToast`).
    var seconds: Double = 5
    /// A plain notice (L11, Figma L11.3): a move, a tab opened, an undo, a switch. Only these may be drawn by a
    /// layout's notices mod; every other is Coral's own (Figma L11.4), so one added later is Coral's until it is
    /// marked, and nothing that names a path, the clipboard, an ask or an agent's reply reaches a mod.
    var plain = false
    /// A second pill after the action (V1.2, Figma G4: "History" after "Undo ⌘Z"), run through the window's
    /// `toastSecondAction`. Only a change's toast has one, and only where History runs.
    var second: String?
    /// herdr's `level` for a layout's notices mod. Every plain notice is news, not a failure.
    var level: String { "info" }
}

extension Toast {
    /// Send on a sample tab: there's no agent behind it.
    static let sampleSendText = "This is a sample. Start an agent in a real project to send."
}

enum ToastPlace: Sendable {
    case canvas, sidebar
}

/// One window's state. Every change goes through a method here, inside `withAnimation`, so a change made
/// from a menu or a timer animates the same way as a click (product rule: abrupt swaps are bugs).
@MainActor
@Observable
final class WorkspaceModel {
    private(set) var projects: [Project]
    private(set) var groups: [TabGroup]
    private(set) var tabs: [TabItem]
    /// The ask each tab waits on, by tab id.
    private(set) var asks: [String: AskRequest]
    private(set) var inspectors: [String: TabInspector]
    /// Lines said in sessions, for the search box.
    private(set) var sessionHits: [SessionHit]
    /// What the start card started in each tab of a real project (T2.4), by tab id. Such a tab shows its
    /// Terminal face only.
    private(set) var launches: [String: TabLaunch] = [:]
    /// Tabs shown side by side (T1.2). A tab is in one pair at most, and a pair's right tab sits right under its left
    /// in the sidebar; a move that parts them ends the pair.
    private(set) var splits: [TabSplit] = []

    private(set) var selectedProjectID: String {
        // In the same transaction as the switch, so the rows slide with it.
        didSet {
            guard oldValue != selectedProjectID else { return }
            openChanged?()
            usedProject(selectedProjectID)
            sawProject()
            selectionMoved(from: selectedTabByProject[oldValue])
            // Home has no list of its own: its Terminals show in All.
            if allAvailable, isHome(selectedProjectID) { allShown = true }
            // One project's list replaces another's: a new list comes in. To, from and inside All the rows glide.
            if !allShown, !leavingAll { listEpoch += 1 }
            // A rename in the header or a row ends with the switch, keeping what was typed (as a click away does):
            // the field goes with the switch before it can save.
            if let id = renamingProjectID {
                renameProject(id, to: projectDraft ?? "")
            }
        }
    }
    /// Projects by when they were last the current one, newest first. Only the list's order: ⌃1 to ⌃9 stay each
    /// project's own place in `projects` (product rule: nothing reorders shortcuts on its own).
    private(set) var recentProjectIDs: [String] = []

    private func usedProject(_ id: String) {
        guard !id.isEmpty else { return }
        recentProjectIDs.removeAll { $0 == id }
        recentProjectIDs.insert(id, at: 0)
    }

    /// Projects as the list shows them: the current one first, then the rest by when they were last used, then
    /// any not used yet in their own order. Each with its place in `listedProjects`, which its ⌃ key names.
    var projectsByRecent: [(index: Int, project: Project)] {
        let rank = Dictionary(recentProjectIDs.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return listedProjects.enumerated().map { (index: $0.offset, project: $0.element) }.sorted { a, b in
            let ra = a.project.id == selectedProjectID ? -1 : rank[a.project.id] ?? Int.max
            let rb = b.project.id == selectedProjectID ? -1 : rank[b.project.id] ?? Int.max
            return ra != rb ? ra < rb : a.index < b.index
        }
    }

    /// The open tab of each project, so switching back lands where you were.
    private var selectedTabByProject: [String: String] = [:]
    /// The tabs opened in this window, oldest first, for Back and Forward (⌃⌘← and ⌃⌘→), as a browser's history: a
    /// tab opened after going back drops the ones ahead. Across projects, at most `visitLimit`.
    @ObservationIgnored private var visits: [String] = []
    /// Where in `visits` the window stands.
    @ObservationIgnored private var visitIndex = -1
    @ObservationIgnored private var visitPending = false
    /// Inside Back or Forward, which place themselves in `visits`.
    @ObservationIgnored private var steppingVisits = false
    private static let visitLimit = 100
    var sidebarMode: SidebarMode = .groups
    private(set) var collapsedGroups: Set<String> = []
    /// Put away (Figma PA1 to PA5, herdr's `tab.settle`): tabs taken off the list while they keep running, with when.
    /// Lists fold them into one "Put away" row at their foot; ⌃Tab and the moves skip them. Opening one, or its agent
    /// needing you, brings it back. Saved with the tab, so a relaunch keeps the fold (`restorePutAway`).
    private(set) var putAwayTabs: [String: Date] = [:]
    /// The open "Put away" folds: a project's id, or `PutAwayFold.all` for All by state and as one list.
    private(set) var openPutAwayFolds: Set<String> = []
    /// Snooze (AS9): put-away tabs that come back on their own at a time; `.distantFuture` waits until woken. A tab
    /// here is always in `putAwayTabs` too. Saved with the tab (`restoreSnoozed`).
    private(set) var snoozedUntil: [String: Date] = [:] {
        didSet { if oldValue != snoozedUntil { armSnoozeAlarm() } }
    }
    /// Tabs that came back from a snooze on their own, and why: the row's alarm clock until the tab is opened.
    private(set) var woke: [String: SnoozeWake] = [:]
    /// "Keep in the list" (AP1): the automatic rules never put these away. Saved with the tab.
    private(set) var keptInList: Set<String> = []
    /// Why each tab put itself away (AP2), while it is in the fold.
    private(set) var awayReasons: [String: AutoAwayReason] = [:]
    /// When something last happened on each tab: a state change, a new title, the tab opened. Idle tabs put themselves
    /// away from it (AP1). Saved with the tab; not observed, so a busy tab never redraws the list for it.
    @ObservationIgnored private(set) var lastActive: [String: Date] = [:]
    /// Wakes for the earliest snooze (`wakeDueSnoozes`).
    @ObservationIgnored private var snoozeAlarm: Task<Void, Never>?
    /// Each tab's PR as the rules last saw it, this run: only a change from open to merged seen live puts a tab away.
    /// A missing mark (the mod not loaded) leaves the last state as it was.
    @ObservationIgnored private var lastPR: [String: PRMark] = [:]

    /// The home folder, absolute with links resolved: the folder of Home, the built-in project that holds the
    /// Terminals opened with no project (All's ⌘T). Home has no row in Projects; its tabs show in All.
    @ObservationIgnored let homeFolder: String
    /// All (Figma "All · 1" to "All · 4"): the sidebar lists every project's tabs instead of one project's. The open
    /// project is still the open tab's (`selectedProjectID`), so the canvas reads as before.
    private(set) var allShown = false {
        didSet {
            guard oldValue != allShown else { return }
            sawProject()
            scopeChanged?()
        }
    }
    /// Projects whose agents all finished while another project showed: the Projects row's green dot. Opening the
    /// project clears it.
    private(set) var unseenDone: Set<String> = []

    /// The project on screen has been seen: its finish needs no dot.
    private func sawProject() {
        guard !allShown, unseenDone.contains(selectedProjectID) else { return }
        withAnimation(Motion.status) { _ = unseenDone.remove(selectedProjectID) }
    }

    /// Whether `project`'s agents all finished since it was last open.
    func finishedUnseen(_ project: String) -> Bool { unseenDone.contains(project) && activity(project) == .done }
    /// How All lists them, picked in its header's menu and kept.
    private(set) var allSort: AllSort = .byProject {
        didSet { if oldValue != allSort { scopeChanged?() } }
    }
    /// Projects A→Z (All's menu, the default): the Projects list, ⌃1 to ⌃9 and All's sections go by name, pinned ones
    /// first. Off: your own order. Moving a project while on keeps the A→Z order with the move and turns it off.
    private(set) var projectsAZ = true {
        didSet { if oldValue != projectsAZ { scopeChanged?() } }
    }
    /// All by project: the projects whose section is folded.
    private(set) var collapsedSections: Set<String> = []
    /// The order of All's one list, yours to change by dragging: a new tab goes on top, and tabs not in it yet
    /// follow in All by project's order. Kept with the scope.
    private(set) var listOrder: [String] = [] {
        didSet { if oldValue != listOrder { scopeChanged?() } }
    }
    /// Names the sidebar's list: it changes when one project's list replaces another's, so the new one slides in.
    /// It holds across All showing or going, where the same rows glide to their new places instead.
    private(set) var listEpoch = 0
    /// Inside `selectProject` while it leaves All.
    @ObservationIgnored private var leavingAll = false
    /// Whether the window has a place for All: the sidebar's list. With tabs on top there is none, so All never
    /// shows there and Home is a project like the others, with its place in the strip's project list.
    private(set) var allAvailable = true
    /// Told when All shows or goes, or its sort changes (the window keeps both for next time).
    @ObservationIgnored var scopeChanged: (() -> Void)?
    /// Told when the open project or a project's open tab changes (the window keeps them, so a relaunch opens there).
    @ObservationIgnored var openChanged: (() -> Void)?
    /// The tab whose title is being edited in place.
    var renamingTabID: String?
    /// The group whose name is being edited in place (a new group, U.5).
    var renamingGroupID: String?
    /// The project whose name is being edited in place (R.8): the current one in the sidebar's header, any other in
    /// its Projects row.
    var renamingProjectID: String?
    /// The rename was asked for on its Projects row, so it happens there, the current project's too.
    private(set) var renamingProjectInList = false
    /// Group suggestions put off with Not now (T2.6): by project and branch, the tabs it was about. It comes back only
    /// when another tab joins the branch. Kept for this launch.
    private(set) var dismissedSuggestions: [String: Set<String>] = [:]
    /// T2.11: the repo a plain Terminal is offered as a project, on a card under its row (`RepoWatch`).
    private(set) var repoOffer: RepoOffer?
    /// The repo each Home agent writes in, links resolved (`AgentRepoWatch`): it may move to a project holding it.
    private(set) var agentRepos: [String: String] = [:]
    /// What its field holds now, so a switch that takes the field away keeps it.
    @ObservationIgnored private var projectDraft: String?
    private(set) var toast: Toast?
    /// How tabs and groups were arranged before each move, newest last, for ⌘Z (U.5), with the project the
    /// move happened in.
    private var undoStack: [(project: String, arrangement: Arrangement, at: ContinuousClock.Instant)] = []

    /// A real ask the session host holds (T3.4): its host id and coral-hook's envelope, for the reply.
    private struct HeldCard {
        var askID: UUID
        var payload: [UInt8]
        var request: AskRequest
        /// The agent's own screen asks too, so the card stays while the tab shows Terminal (`HeldAskCard.agentAsksToo`).
        var agentAsksToo: Bool
    }
    /// The real ask each tab shows, by tab id. Its card is `asks[tab]` while the ids match.
    @ObservationIgnored private var held: [String: HeldCard] = [:]
    /// Real asks waiting behind the one a tab shows, oldest first.
    @ObservationIgnored private var heldQueue: [String: [HeldCard]] = [:]
    /// The most real asks that wait behind a tab's card, as many as the host holds for one session. Past it an ask
    /// goes back to the agent.
    static let maxWaitingAsks = 16
    /// Answers sent from a card, by answer id: the ask and what was chosen, for the toast once the host says.
    @ObservationIgnored private var sentAnswers: [UUID: (askID: UUID, line: String)] = [:]
    /// Asks answered here whose end the host hasn't announced yet: their end needs no toast of its own.
    @ObservationIgnored private var answeredHere: Set<UUID> = []
    /// The host's last word on each tab's agent, and when that state began (R.5): as the host says (`said`), or from
    /// a host that doesn't (before v9) when it was first heard. Kept while a card holds the tab at Needs you.
    @ObservationIgnored private var hostStates: [String: (status: AgentStatus, since: Date, said: Bool)] = [:]
    /// R.5: when the turn of each tab that waits on you began, so an ask in the middle doesn't start its count again.
    @ObservationIgnored private var turnStarts: [String: Date] = [:]
    /// R.5: wakes when the next row's time changes its words.
    @ObservationIgnored private var timesWake: Task<Void, Never>?
    /// The time rows count to. Tests set it.
    @ObservationIgnored var clock: () -> Date = { Date() }
    /// Sends a reply for a held ask through the host and returns the answer's id (`AgentLink.answer`); nil (or no
    /// sender) when there is no link, and the answer can't go anywhere.
    @ObservationIgnored var sendHeldAnswer: ((_ askID: UUID, _ reply: Data) -> UUID?)?
    /// Hands a held ask back to the agent unanswered, so its own prompt asks it (`AgentLink.release`): one this
    /// window shows no card for, or whose answer couldn't be sent.
    @ObservationIgnored var releaseHeldAsk: ((_ askID: UUID) -> Void)?
    /// Wraps each change to a tab's launch (`setLaunch`): the window applies it and tells the tabs whose face it
    /// moved. nil applies it as is.
    @ObservationIgnored var launchChange: ((_ tab: String, _ apply: () -> Void) -> Void)?
    /// Told after a tab closes (the window drops its chat session).
    @ObservationIgnored var tabClosed: ((String) -> Void)?
    /// Told after a tab moved to another project (`moveTab(_:toProject:…)`): the window takes a Terminal's shell there.
    /// An agent's tab is told too; nothing may be typed into it.
    @ObservationIgnored var tabChangedProject: ((String) -> Void)?
    /// Told before `reload` replaces everything (the saved workspace stops saving, so a sample never overwrites it).
    @ObservationIgnored var reloaded: (() -> Void)?

    init(source: some WorkspaceSource, homeFolder: String = Worktrees.canonical(NSHomeDirectory())) {
        let s = source.snapshot()
        let ordered = Self.pinnedFirst(s.projects, home: homeFolder)
        self.homeFolder = homeFolder
        projects = ordered
        groups = s.groups
        tabs = s.tabs
        asks = s.asks
        inspectors = s.inspectors
        sessionHits = s.sessionHits
        selectedProjectID = Self.firstProject(ordered, home: homeFolder)
        selectedTabByProject = Self.firstTabs(s)
        allShown = isHome(selectedProjectID)
        refreshTimes()
    }

    /// Pinned projects first; the source order holds within pinned and within unpinned. The home folder's project
    /// is Home, whatever it was named when it was added.
    private static func pinnedFirst(_ projects: [Project], home: String) -> [Project] {
        (projects.filter(\.pinned) + projects.filter { !$0.pinned }).map { project in
            guard project.folder == home else { return project }
            var project = project
            project.name = Project.homeName
            project.path = "~"
            return project
        }
    }

    /// The project a window opens on: the first with a row in Projects, else Home, else none.
    private static func firstProject(_ projects: [Project], home: String) -> String {
        (projects.first { $0.folder != home } ?? projects.first)?.id ?? ""
    }

    private static func firstTabs(_ s: WorkspaceSnapshot) -> [String: String] {
        var first: [String: String] = [:]
        for project in s.projects {
            if let tab = s.tabs.first(where: { $0.projectID == project.id }) { first[project.id] = tab.id }
        }
        return first
    }

    /// Starts over from a fresh snapshot (the Sample menu's Reset), animated like any other change.
    func reload(from source: some WorkspaceSource) {
        reloaded?()
        // Like the saved workspace itself: what a sample shows is never kept as the real window's scope.
        scopeChanged = nil
        openChanged = nil
        let s = source.snapshot()
        let ordered = Self.pinnedFirst(s.projects, home: homeFolder)
        withAnimation(Motion.standard) {
            projects = ordered
            groups = s.groups
            tabs = s.tabs
            asks = s.asks
            inspectors = s.inspectors
            sessionHits = s.sessionHits
            selectedProjectID = Self.firstProject(ordered, home: homeFolder)
            selectedTabByProject = Self.firstTabs(s)
            sidebarMode = .groups
            collapsedGroups = []
            putAwayTabs = [:]
            openPutAwayFolds = []
            snoozedUntil = [:]
            woke = [:]
            keptInList = []
            awayReasons = [:]
            allShown = allAvailable && isHome(selectedProjectID)
            allSort = .byProject
            collapsedSections = []
            listOrder = []
            renamingTabID = nil
            renamingGroupID = nil
            renamingProjectID = nil
            dismissedSuggestions = [:]
            repoOffer = nil
            agentRepos = [:]
            toast = nil
            undoStack = []
            launches = [:]
            splits = []
            removedForUndo = []
        }
        // Their tabs are gone, so their ends find nothing to take down: nothing to remember.
        for card in held.values { releaseHeldAsk?(card.askID) }
        for card in heldQueue.values.joined() { releaseHeldAsk?(card.askID) }
        held = [:]
        heldQueue = [:]
        answeredHere = []
        sentAnswers = [:]
        hostStates = [:]
        turnStarts = [:]
        lastActive = [:]
        lastPR = [:]
        refreshTimes()
    }

    // MARK: Reading

    var selectedProject: Project? { projects.first { $0.id == selectedProjectID } }

    /// Home, once a Terminal was opened with no project (or the home folder was added as one).
    var homeProjectID: String? { projects.first { $0.folder == homeFolder }?.id }

    func isHome(_ project: String) -> Bool { !project.isEmpty && homeProjectID == project }

    /// The projects with a row in Projects, in the order of their ⌃ keys: every one but Home.
    var listedProjects: [Project] {
        let listed = allAvailable ? projects.filter { $0.folder != homeFolder } : projects
        guard projectsAZ else { return listed }
        // Home (listed only with no sidebar list) leads, as in All.
        return listed.sorted { a, b in
            if isHome(a.id) != isHome(b.id) { return isHome(a.id) }
            if a.pinned != b.pinned { return a.pinned }
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
    }

    var selectedTabID: String? { selectedTabByProject[selectedProjectID] }
    /// Each project's open tab, by project id (the window keeps it for next time).
    var openTabsByProject: [String: String] { selectedTabByProject }

    var selectedTab: TabItem? { selectedTabID.flatMap { id in tabs.first { $0.id == id } } }

    func tabs(in project: String) -> [TabItem] { tabs.filter { $0.projectID == project } }

    func groups(in project: String) -> [TabGroup] { groups.filter { $0.projectID == project } }

    func tabs(inGroup group: String) -> [TabItem] { tabs.filter { $0.groupID == group } }

    /// Tabs of a project that sit under no group.
    func looseTabs(in project: String) -> [TabItem] { tabs.filter { $0.projectID == project && $0.groupID == nil } }

    func group(_ id: String?) -> TabGroup? { id.flatMap { id in groups.first { $0.id == id } } }

    func isCollapsed(_ group: String) -> Bool { collapsedGroups.contains(group) }

    func needsCount(_ project: String) -> Int { tabs.count { $0.projectID == project && $0.status == .needsYou } }

    /// The strongest state in a project, for the rail: needs you, then working, then done. nil when every
    /// tab is idle or there are none, which dims the tile.
    func activity(_ project: String) -> AgentStatus? {
        tabs(in: project).map(\.status).filter { $0 != .idle }.min { $0.rank < $1.rank }
    }

    /// Whether a working project only has work its agents left running after their turns (BG-A): its mark is softer.
    func onlyInBackground(_ project: String) -> Bool {
        activity(project) == .working && !tabs(in: project).contains { $0.status == .working && $0.inBackground == nil }
    }

    /// Tabs that need you across every project: the "Needs you" count.
    var totalNeedsCount: Int { tabs.count { $0.status == .needsYou } }

    /// A project's tabs in the order the sidebar lists them (loose tabs first, then each group's), ignoring folds.
    func sidebarOrder(_ project: String) -> [TabItem] {
        var out = looseTabs(in: project)
        for group in groups(in: project) { out += tabs(inGroup: group.id) }
        return out
    }

    // MARK: Put away (PA1 to PA5)

    func isPutAway(_ id: String) -> Bool { putAwayTabs[id] != nil }

    /// The fold as the last run left it. Only tabs that exist and don't need you: opening a tab, or an agent needing
    /// you, brings it back, so neither stays away across a relaunch.
    func restorePutAway(_ saved: [String: Date]) {
        putAwayTabs = saved.filter { id, _ in tabs.contains { $0.id == id } && !needsYou(id) }
    }

    /// Waits on the person: Needs you, or an ask up on it. Such a tab is never put away.
    private func needsYou(_ id: String) -> Bool {
        asks[id] != nil || tabs.first { $0.id == id }?.status == .needsYou
    }

    /// When a tab was put away (herdr's `settled_at`); nil while it is in the list.
    func putAwayAt(_ id: String) -> Date? { putAwayTabs[id] }

    /// `list` without the tabs put away: what a list draws above its fold.
    func shown(_ list: [TabItem]) -> [TabItem] {
        putAwayTabs.isEmpty ? list : list.filter { putAwayTabs[$0.id] == nil }
    }

    /// A project's put-away tabs: its fold's rows. Snoozed ones first (AS9), each part in sidebar order.
    func putAway(in project: String) -> [TabItem] {
        guard !putAwayTabs.isEmpty else { return [] }
        let away = sidebarOrder(project).filter { putAwayTabs[$0.id] != nil }
        return away.filter { snoozedUntil[$0.id] != nil } + away.filter { snoozedUntil[$0.id] == nil }
    }

    /// Every put-away tab, in All by project's order: the fold of All by state and All as one list.
    func putAwayEverywhere() -> [TabItem] {
        putAwayTabs.isEmpty ? [] : allSections().flatMap(\.tabs).filter { putAwayTabs[$0.id] != nil }
    }

    func isPutAwayFoldOpen(_ fold: String) -> Bool { openPutAwayFolds.contains(fold) }

    func togglePutAwayFold(_ fold: String) {
        withAnimation(Motion.standard) {
            if openPutAwayFolds.contains(fold) { openPutAwayFolds.remove(fold) } else { openPutAwayFolds.insert(fold) }
        }
    }

    /// Puts a tab away (the tab menu, ⌘., `tab.settle`): off the list, still running. A pair goes away whole, as it
    /// shows as one. The open tab hands the canvas to its neighbor in the list, as a close does. One step for ⌘Z,
    /// announced with Undo at `announce` (nil: no toast). False when there is no such tab or it is put away already.
    @discardableResult
    func putAway(_ id: String, announce: ToastPlace? = nil) -> Bool {
        guard let tab = tabs.first(where: { $0.id == id }), putAwayTabs[id] == nil else { return false }
        let ids = sides(of: id)
        // An agent that needs you never waits in the fold (PA4): not put away while it asks, by anyone.
        guard !ids.contains(where: needsYou) else {
            if announce != nil { showToast(Toast(text: "\(tab.title) needs you. Answer it first.")) }
            return false
        }
        var before = arrangement()
        before.putAway = ids
        let order = visibleTabOrder()
        let now = clock()
        withAnimation(Motion.standard) {
            if ids.contains(where: { selectedTabByProject[tab.projectID] == $0 }) {
                // Its neighbor in the list on screen, else in its own project; with none the project's home shows.
                let at = order.firstIndex(of: id) ?? 0
                let rest = order.filter { !ids.contains($0) }
                let next = rest.isEmpty ? nil : rest[min(at, rest.count - 1)]
                let other = next.flatMap { n in tabs.first { $0.id == n } }
                let own = shown(sidebarOrder(tab.projectID)).first { !ids.contains($0.id) }?.id
                // As a close does: All's next row may be another project's, and the window goes there.
                setOpenTab(other?.projectID == tab.projectID ? next : own, in: tab.projectID)
                if allShown, tab.projectID == selectedProjectID, let other, other.projectID != tab.projectID {
                    selectedProjectID = other.projectID
                    setOpenTab(other.id, in: other.projectID)
                }
            }
            for each in ids { putAwayTabs[each] = now }
            if renamingTabID.map(ids.contains) == true { renamingTabID = nil }
        }
        // In All the tab was in sight wherever its project is: ⌘Z there brings it back.
        pushUndo(before, project: allShown ? selectedProjectID : tab.projectID)
        if let announce {
            let name = ids.count == 2 ? "2 tabs" : tab.title
            showToast(Toast(text: "\(name) put away", action: "Undo", key: "⌘Z", place: announce, undoesMove: true))
        }
        return true
    }

    /// Brings a put-away tab back to its place in the list (`tab.unsettle`, a click in the fold), its pair with it.
    /// False when it isn't put away.
    @discardableResult
    func bringBack(_ id: String) -> Bool {
        guard putAwayTabs[id] != nil else { return false }
        let ids = sides(of: id)
        withAnimation(Motion.standard) { for each in ids { cameBack(each) } }
        return true
    }

    /// Brings back every put-away tab of the list on screen (⌘K, the strip's menu), snoozed ones too. False when there
    /// were none.
    @discardableResult
    func bringAllBack() -> Bool {
        let ids = (allShown ? putAwayEverywhere() : putAway(in: selectedProjectID)).map(\.id)
        guard !ids.isEmpty else { return false }
        withAnimation(Motion.standard) { for id in ids { cameBack(id) } }
        return true
    }

    /// Out of the fold, with what the fold kept of it. Called inside the change's own animation.
    private func cameBack(_ id: String) {
        putAwayTabs[id] = nil
        snoozedUntil[id] = nil
        awayReasons[id] = nil
        // Back in the list is something happening: the idle rule counts again from now.
        lastActive[id] = clock()
    }

    /// The tabs that go away and come back with `id`: its pair, or itself.
    func sides(of id: String) -> [String] {
        split(of: id).map { [$0.left, $0.right] } ?? [id]
    }

    // MARK: Snooze (AS9)

    func isSnoozed(_ id: String) -> Bool { snoozedUntil[id] != nil }

    /// When a snoozed tab comes back; `.distantFuture` until it is woken. Nil when it isn't snoozed.
    func snoozeTime(_ id: String) -> Date? { snoozedUntil[id] }

    /// Why a tab came back from its snooze on its own, until it is opened.
    func wokeReason(_ id: String) -> SnoozeWake? { woke[id] }

    /// Snoozes a tab (the tab menu, ⌥⌘., ⌘K, `tab.snooze`): put away until `until`, when it comes back by itself. A
    /// pair snoozes whole. A tab in the list is put away as Put away does it, with one step for ⌘Z; one put away
    /// already only gets the time. Announced at `announce` (nil: no toast). False when there's no such tab, the time
    /// has passed, or it needs you.
    @discardableResult
    func snooze(_ id: String, until: Date, announce: ToastPlace? = nil) -> Bool {
        guard let tab = tabs.first(where: { $0.id == id }), until > clock() else { return false }
        let ids = sides(of: id)
        let wasAway = putAwayTabs[id] != nil
        if !wasAway {
            guard putAway(id, announce: nil) else {
                if announce != nil, ids.contains(where: needsYou) { showToast(Toast(text: "\(tab.title) needs you. Answer it first.")) }
                return false
            }
        }
        withAnimation(Motion.standard) {
            for each in ids {
                snoozedUntil[each] = until
                awayReasons[each] = nil
                woke[each] = nil
            }
        }
        if let announce {
            let name = ids.count == 2 ? "2 tabs" : tab.title
            let text = SnoozeText.toast(name, until: until, now: clock())
            // Put away a moment ago, ⌘Z takes it back; one put away before has no step of its own to undo.
            showToast(wasAway ? Toast(text: text, place: announce)
                              : Toast(text: text, action: "Undo", key: "⌘Z", place: announce, undoesMove: true))
        }
        return true
    }

    /// Wakes a snoozed tab now (Wake now, `tab.wake`): back in the list, its pair with it. False when it isn't snoozed.
    @discardableResult
    func wake(_ id: String) -> Bool {
        guard snoozedUntil[id] != nil else { return false }
        // Woken by the person: no clock.
        for each in sides(of: id) { woke[each] = nil }
        return bringBack(id)
    }

    /// Wakes every snoozed tab of the list on screen (⌘K's Wake snoozed tabs). False when there were none.
    @discardableResult
    func wakeAll() -> Bool {
        let ids = snoozedShown().map(\.id)
        guard !ids.isEmpty else { return false }
        withAnimation(Motion.standard) { for id in ids { cameBack(id) } }
        return true
    }

    /// The snoozed tabs of the list on screen: All's, or the open project's.
    func snoozedShown() -> [TabItem] {
        (allShown ? putAwayEverywhere() : putAway(in: selectedProjectID)).filter { snoozedUntil[$0.id] != nil }
    }

    /// The snoozes as the last run left them. A time that passed while Coral was closed comes back now, marked woke.
    /// Only tabs restored as put away (`restorePutAway`): a tab that needs you came back already.
    func restoreSnoozed(_ saved: [String: Date]) {
        let now = clock()
        let kept = saved.filter { id, _ in putAwayTabs[id] != nil }
        snoozedUntil = kept.filter { $0.value > now }
        for (id, until) in kept where until <= now {
            putAwayTabs[id] = nil
            woke[id] = .time
            lastActive[id] = now
        }
    }

    /// The earliest time a snoozed tab comes back, if any waits on one.
    var nextSnoozeWake: Date? { snoozedUntil.values.filter { $0 != .distantFuture }.min() }

    /// Brings back every snooze whose time has come, marked woke (the alarm, launch, the Mac waking from sleep).
    /// Returns the tabs that came back.
    @discardableResult
    func wakeDueSnoozes() -> [String] {
        let now = clock()
        let due = snoozedUntil.filter { $0.value <= now }.map(\.key).sorted()
        guard !due.isEmpty else { return [] }
        withAnimation(Motion.standard) {
            for id in due {
                cameBack(id)
                woke[id] = .time
            }
        }
        return due
    }

    /// One alarm for the earliest snooze, set again on every change. It looks at most every 15 minutes, so a clock
    /// that jumps (sleep, a time zone) is caught within that; the window also calls `wakeDueSnoozes` on wake.
    private func armSnoozeAlarm() {
        snoozeAlarm?.cancel()
        snoozeAlarm = nil
        guard let next = nextSnoozeWake else { return }
        let wait = min(max(1, next.timeIntervalSince(clock())), 15 * 60)
        snoozeAlarm = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait), tolerance: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            if self.wakeDueSnoozes().isEmpty { self.armSnoozeAlarm() }
        }
    }

    /// A snoozed tab comes back before its time: its agent needs you, or another agent sent it a message. It is marked
    /// woke and says why, with Open. False when it wasn't snoozed.
    @discardableResult
    func wakeEarly(_ id: String, because reason: SnoozeWake) -> Bool {
        guard let tab = tabs.first(where: { $0.id == id }), snoozedUntil[id] != nil else { return false }
        bringBack(id)
        withAnimation(Motion.status) { woke[id] = reason }
        let why = reason == .message ? "a message came" : "it needs you"
        showToast(Toast(text: "\(tab.title) woke early: \(why)", action: "Open", tabID: id, opensTab: true))
        return true
    }

    // MARK: Auto put away (AP1, AP2)

    func isKeptInList(_ id: String) -> Bool { keptInList.contains(id) }

    /// Why a tab put itself away, while it is in the fold.
    func awayReason(_ id: String) -> AutoAwayReason? { awayReasons[id] }

    /// "Keep in the list" (the tab menu's tick): the automatic rules leave the tab alone. Nothing else changes.
    func toggleKeepInList(_ id: String) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        if keptInList.contains(id) { keptInList.remove(id) } else { keptInList.insert(id) }
    }

    /// The saved ticks and activity times, for tabs that exist.
    /// The saved ticks, activity times and reasons, for tabs that exist (reasons only for tabs still away).
    /// `WorkspaceStore.apply` calls this before `restoreSnoozed`, which stamps a snooze that woke at launch.
    func restoreKept(_ kept: Set<String>, active: [String: Date], reasons: [String: AutoAwayReason] = [:]) {
        let ids = Set(tabs.map(\.id))
        keptInList = kept.intersection(ids)
        // A time stamped during setup is newer than the saved one and stays.
        lastActive.merge(active.filter { ids.contains($0.key) }) { now, saved in max(now, saved) }
        awayReasons = reasons.filter { putAwayTabs[$0.key] != nil }
    }

    #if DEBUG
    /// `-SampleSnooze`: when something last happened on a tab, set by hand.
    func sampleSetActive(_ id: String, at date: Date) { lastActive[id] = date }
    #endif

    /// Takes in what the PR marks say now and returns the tabs whose PR changed from open to merged: the same PR (its
    /// label) seen open last time. Another label is a new PR, seen for the first time. A missing mark changes nothing.
    private func notePRs(_ pr: (String) -> PRMark?) -> Set<String> {
        var changed: Set<String> = []
        for tab in tabs {
            guard let mark = pr(tab.id) else { continue }
            if let before = lastPR[tab.id], before.label == mark.label, before.state == .open, mark.state == .merged {
                changed.insert(tab.id)
            }
            lastPR[tab.id] = mark
        }
        return changed
    }

    /// Whether the rules may put `id` away now: not working or waiting on you, not pinned, not open in any project
    /// (`open`), not kept in the list, not away already, not holding an open PR when that keeps it. Its pair must pass.
    private func mayPutAwayByItself(_ id: String, rules: AutoAwayRules, open: Set<String>, pr: (String) -> PRMark?) -> Bool {
        sides(of: id).allSatisfy { each in
            guard let tab = tabs.first(where: { $0.id == each }) else { return false }
            return tab.status != .working && !needsYou(each) && !tab.pinned && !open.contains(each)
                && !keptInList.contains(each) && putAwayTabs[each] == nil && !tab.handingOff
                && !(rules.keepOpenPR && pr(each)?.state == .open)
        }
    }

    /// Puts away what the rules say. A tab whose PR mark turns from open to merged while Coral runs goes once, if it
    /// may go right then (a mark merged at its first sighting, or a tab that can't go then, is left alone). With `idle`,
    /// tabs quiet for the set days (launch, every hour, the Mac waking). One step for ⌘Z and one toast for them all.
    /// Returns the tabs put away.
    @discardableResult
    func autoPutAway(rules: AutoAwayRules, pr: (String) -> PRMark? = { _ in nil }, idle: Bool = true) -> [String] {
        let now = clock()
        let open = Set(selectedTabByProject.values)
        var picked: [String: AutoAwayReason] = [:]
        // Each change to merged is acted on once, now or never: a tab that can't go right now stays.
        let merged = notePRs(pr)
        for tab in tabs {
            if rules.whenPRMerges, merged.contains(tab.id),
               mayPutAwayByItself(tab.id, rules: rules, open: open, pr: pr) {
                picked[tab.id] = .prMerged
                continue
            }
            guard idle, picked[tab.id] == nil, let days = rules.idleDays else { continue }
            guard let last = lastActive[tab.id] else {
                // Never seen yet this run (an old save, a new tab): its time counts from now.
                lastActive[tab.id] = now
                continue
            }
            let idleFor = now.timeIntervalSince(last)
            if idleFor >= Double(days) * 86_400, mayPutAwayByItself(tab.id, rules: rules, open: open, pr: pr) {
                picked[tab.id] = .idle(days: max(days, Int(idleFor / 86_400)))
            }
        }
        // A pair goes whole, with its side's reason.
        for id in Array(picked.keys) {
            if let other = split(of: id)?.other(than: id), picked[other] == nil { picked[other] = picked[id] }
        }
        guard !picked.isEmpty else { return [] }
        var before = arrangement()
        let ids = tabs.map(\.id).filter { picked[$0] != nil }
        before.putAway = ids
        withAnimation(Motion.standard) {
            for id in ids {
                putAwayTabs[id] = now
                awayReasons[id] = picked[id]
            }
        }
        pushUndo(before, project: selectedProjectID)
        let name = ids.count == 1 ? (tabs.first { $0.id == ids[0] }?.title ?? "1 tab") + " put itself away"
            : "\(ids.count) tabs put themselves away"
        showToast(Toast(text: name, action: "Undo", key: "⌘Z", undoesMove: true))
        return ids
    }

    // MARK: All

    /// All by project: Home's Terminals first, then every project with an open tab in the order of their ⌃ keys, each
    /// with its tabs in sidebar order.
    func allSections() -> [AllSection] {
        (projects.filter { $0.folder == homeFolder } + listedProjects).compactMap { project in
            let tabs = sidebarOrder(project.id)
            return tabs.isEmpty ? nil : AllSection(project: project, tabs: tabs)
        }
    }

    /// All by state: every tab under its state, needs you first; within a state, in All by project's order.
    func allStateSections() -> [(status: AgentStatus, tabs: [TabItem])] {
        let all = allSections().flatMap(\.tabs)
        return AgentStatus.allCases.sorted { $0.rank < $1.rank }.compactMap { status in
            let tabs = all.filter { $0.status == status }
            return tabs.isEmpty ? nil : (status, tabs)
        }
    }

    /// All as one list, in the order you gave it (`listOrder`): new tabs on top, the ones never placed after them
    /// in All by project's order.
    func allList() -> [TabItem] {
        let rank = Dictionary(listOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return allSections().flatMap(\.tabs).enumerated()
            .sorted { a, b in
                let ra = rank[a.element.id] ?? Int.max, rb = rank[b.element.id] ?? Int.max
                return ra != rb ? ra < rb : a.offset < b.offset
            }
            .map(\.element)
    }

    func isSectionCollapsed(_ project: String) -> Bool { collapsedSections.contains(project) }

    /// The tabs All shows right now, in its order, leaving out folded sections.
    private func allVisibleTabs() -> [TabItem] {
        let tabs: [TabItem] = switch allSort {
        case .byProject: allSections().flatMap { isSectionCollapsed($0.project.id) ? [] : $0.tabs }
        case .byState: allStateSections().flatMap(\.tabs)
        case .list: allList()
        }
        return shown(tabs)
    }

    /// The tabs of the list on screen, in its order, ignoring folds: All's, or the open project's. What the folded
    /// rail draws.
    func scopeTabs() -> [TabItem] {
        guard allShown else { return shown(sidebarOrder(selectedProjectID)) }
        let tabs: [TabItem] = switch allSort {
        case .byProject: allSections().flatMap(\.tabs)
        case .byState: allStateSections().flatMap(\.tabs)
        case .list: allList()
        }
        return shown(tabs)
    }

    /// Moves a tab to `index` of All's one list, counted without it; past the end puts it last. False when it is
    /// there already.
    @discardableResult
    func moveInList(_ id: String, to index: Int) -> Bool {
        let before = allList().map(\.id)
        var order = before.filter { $0 != id }
        guard order.count < before.count else { return false }
        order.insert(id, at: min(max(index, 0), order.count))
        guard order != before else { return false }
        withAnimation(Motion.standard) { listOrder = order }
        return true
    }

    /// The selected project first, then the others in `projects` order.
    private var projectsSelectedFirst: [Project] {
        projects.filter { $0.id == selectedProjectID } + projects.filter { $0.id != selectedProjectID }
    }

    /// Every tab that needs you, for the top bar's list: the selected project first, then the others, each in
    /// sidebar order.
    func needsYouItems() -> [NeedsYouItem] {
        projectsSelectedFirst.flatMap { project in
            sidebarOrder(project.id).filter { $0.status == .needsYou }.map { tab in
                NeedsYouItem(tab: tab, project: project, line: ask(for: tab.id)?.content.summary ?? tab.title)
            }
        }
    }

    /// Running servers by project, for the Servers view: the selected project first. Projects with none are left out.
    /// A tab's real servers (T6.4, `setServers`), else its sample rows.
    func serverGroups() -> [ServerGroup] {
        let allJobs = ModJobs.current()
        return projectsSelectedFirst.compactMap { project in
            let servers = sidebarOrder(project.id).flatMap { tab in
                self.servers[tab.id]?.map { var s = $0; s.owner = tab.otherName; return s }
                    ?? (inspector(for: tab.id)?.running ?? []).filter { $0.label.hasPrefix(":") }.map { row in
                        ServerItem(id: tab.id + row.label, port: row.label, label: row.value, tabID: tab.id,
                                   owner: tab.otherName)
                    }
            } + (outsideServers[project.id] ?? [])
            // A project's folder is already its real path, as a job's project is: no lookup per draw.
            let jobs = project.folder == nil || allJobs.isEmpty ? [] : allJobs.filter { $0.project == project.folder }.map { job in
                ServerItem(id: job.id, port: "job", label: job.summary, tabID: "", owner: job.modName, job: job.id)
            }
            return servers.isEmpty && jobs.isEmpty ? nil : ServerGroup(project: project, servers: servers + jobs)
        }
    }

    /// How many servers run across all projects (stopped ones aren't counted).
    var serverCount: Int { serverGroups().reduce(0) { $0 + $1.servers.count { !$0.stopped } } }

    /// Each real tab's servers as last read, with the ones stopped from here (T6.4). A tab with none has no entry.
    private(set) var servers: [String: [ServerItem]] = [:]

    /// Servers this user runs outside Coral's tabs, by the project whose folder they run in (T6.4).
    private(set) var outsideServers: [String: [ServerItem]] = [:]

    func setOutsideServers(_ list: [String: [ServerItem]]) {
        let next = list.filter { entry in !entry.value.isEmpty && projects.contains { $0.id == entry.key } }
        guard outsideServers != next else { return }
        withAnimation(Motion.standard) { outsideServers = next }
    }

    /// One tab's real servers, named for it, without walking every project.
    func serverItems(for tab: String) -> [ServerItem] {
        guard let list = servers[tab], let owner = tabs.first(where: { $0.id == tab })?.otherName else { return [] }
        return list.map { var s = $0; s.owner = owner; return s }
    }

    /// The servers `tab` listens on now, and the ones stopped from here that Start can run again. Ignored for a tab
    /// that is gone. Rows come and go with the standard motion.
    func setServers(_ list: [ServerItem], for tab: String) {
        guard list.isEmpty || tabs.contains(where: { $0.id == tab }) else { return }
        let next = list.isEmpty ? nil : list
        guard servers[tab] != next else { return }
        withAnimation(Motion.standard) { servers[tab] = next }
    }

    /// What the search box lists for a query. Empty: the open project's first tabs.
    func search(_ query: String, limit: Int) -> SearchResults {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return SearchResults(tabsHere: Array(sidebarOrder(selectedProjectID).prefix(limit))) }

        func matches(_ tab: TabItem) -> Bool {
            tab.title.localizedStandardContains(q) || tab.agentName.localizedStandardContains(q)
                || tab.branch.localizedStandardContains(q)
        }
        func score(_ tab: TabItem) -> Int {
            if tab.title.range(of: q, options: [.caseInsensitive, .anchored]) != nil { return 0 }
            let words = tab.title.split(whereSeparator: { $0.isWhitespace || "-_/.".contains($0) })
            if words.contains(where: { $0.range(of: q, options: [.caseInsensitive, .anchored]) != nil }) { return 1 }
            return 2
        }
        /// Stable sort by score: base order breaks ties. Each tab is scored once.
        func ranked(_ base: [TabItem]) -> [TabItem] {
            base.filter(matches).enumerated()
                .map { (tab: $0.element, score: score($0.element), offset: $0.offset) }
                .sorted { ($0.score, $0.offset) < ($1.score, $1.offset) }
                .map(\.tab)
        }

        let here = ranked(sidebarOrder(selectedProjectID))
        let elsewhere = ranked(projects.filter { $0.id != selectedProjectID }.flatMap { sidebarOrder($0.id) })
        let found = listedProjects.filter { $0.name.localizedStandardContains(q) }
        let projectHits = found.enumerated().sorted {
            let a = ($0.element.name.range(of: q, options: [.caseInsensitive, .anchored]) != nil ? 0 : 1, $0.offset)
            let b = ($1.element.name.range(of: q, options: [.caseInsensitive, .anchored]) != nil ? 0 : 1, $1.offset)
            return a < b
        }.map(\.element)
        let sessions = sessionHits.filter { $0.text.localizedStandardContains(q) }
        return SearchResults(tabsHere: Array(here.prefix(limit)), tabsElsewhere: Array(elsewhere.prefix(limit)),
                             projects: Array(projectHits.prefix(limit)), sessions: Array(sessions.prefix(limit)))
    }

    /// Up to three tabs of a project worth picking up again: the ones doing something, most urgent first,
    /// and within a state the most recent first.
    func pickUp(in project: String, limit: Int) -> [TabItem] {
        let order = sidebarOrder(project)
        let now = clock()
        func age(_ tab: TabItem) -> Int {
            tab.since.map { TabTime.minutes(since: $0, now: now) } ?? Self.minutes(tab.time)
        }
        return Array(order.filter { $0.status != .idle }
            .enumerated()
            .sorted {
                let a = ($0.element.status.rank, age($0.element), $0.offset)
                let b = ($1.element.status.rank, age($1.element), $1.offset)
                return a < b
            }
            .map(\.element)
            .prefix(limit))
    }

    /// "now" → 0, "12m" → 12, "2h" → 120, with or without "ago"; anything else sorts last.
    nonisolated static func minutes(_ time: String?) -> Int {
        if time == "now" { return 0 }
        let time = time.map { $0.hasSuffix(" ago") ? String($0.dropLast(4)) : $0 }
        guard let time, let n = Int(time.dropLast()), (0..<1_000_000).contains(n) else { return .max }
        switch time.last {
        case "m": return n
        case "h": return n * 60
        case "d": return n * 1440
        default: return .max
        }
    }

    /// "1 needs you · 1 working · 3 done today" for the project home; zero parts are left out.
    func statusCounts(_ project: String) -> [(status: AgentStatus, count: Int)] {
        let all = tabs(in: project)
        return [AgentStatus.needsYou, .working, .done].compactMap { status in
            let n = all.count { $0.status == status }
            return n > 0 ? (status, n) : nil
        }
    }

    func ask(for tab: String?) -> AskRequest? { tab.flatMap { asks[$0] } }

    func inspector(for tab: String?) -> TabInspector? { tab.flatMap { inspectors[$0] } }

    // MARK: Navigation

    /// Opens a project: the sidebar lists its tabs, and All goes. Home has no list of its own, so it opens All.
    func selectProject(_ id: String) {
        guard projects.contains(where: { $0.id == id }) else { return }
        withAnimation(Motion.standard) {
            leavingAll = allShown
            allShown = allAvailable && isHome(id)
            selectedProjectID = id
            leavingAll = false
        }
    }

    /// ⌃1 to ⌃9.
    func selectProject(at index: Int) {
        let listed = listedProjects
        guard listed.indices.contains(index) else { return }
        selectProject(listed[index].id)
    }

    /// All (⌃0): the sidebar lists every project's tabs. The open tab stays open.
    func showAll() {
        guard allAvailable, !allShown else { return }
        // A rename in the header ends with the switch, keeping what was typed, as a project switch does.
        if let id = renamingProjectID, !renamingProjectInList { renameProject(id, to: projectDraft ?? "") }
        withAnimation(Motion.standard) {
            allShown = true
            // All shows no group headers: a group's rename ends with its header.
            renamingGroupID = nil
        }
    }

    /// The window's layout gained or lost the sidebar's list. Without it All goes and the open project shows; with it
    /// back, Home (which has no list of its own) opens All again.
    func setAllAvailable(_ available: Bool) {
        guard available != allAvailable else { return }
        withAnimation(Motion.standard) {
            allAvailable = available
            allShown = available && isHome(selectedProjectID)
        }
    }

    /// All's menu: projects A→Z, or your own order (the one they had before A→Z, or the last drag's).
    func setProjectsAZ(_ on: Bool) {
        withAnimation(Motion.standard) { projectsAZ = on }
    }

    func setAllSort(_ sort: AllSort) {
        withAnimation(Motion.standard) { allSort = sort }
    }

    /// Folds or opens a project's section of All by project.
    func toggleSection(_ project: String) {
        guard projects.contains(where: { $0.id == project }) else { return }
        withAnimation(Motion.standard) {
            if collapsedSections.contains(project) { collapsedSections.remove(project) } else { collapsedSections.insert(project) }
        }
    }

    /// The scope and sort kept from last time (the window, on its saved workspace), and the project and tabs that
    /// were open: a relaunch (an update, a quit) opens where the person was. Gone projects and tabs are skipped.
    func restoreScope(all: Bool, sort: AllSort, list: [String] = [], projectsAZ: Bool = true,
                      project: String? = nil, openTabs: [String: String] = [:]) {
        allSort = sort
        self.projectsAZ = projectsAZ
        let open = Set(tabs.map(\.id))
        listOrder = list.filter(open.contains)
        // Not a move the person made: Back has nothing to go back to.
        steppingVisits = true
        for (projectID, tab) in openTabs where tabs.contains(where: { $0.id == tab && $0.projectID == projectID }) {
            selectedTabByProject[projectID] = tab
        }
        if let project, projects.contains(where: { $0.id == project }) { selectedProjectID = project }
        steppingVisits = false
        allShown = allAvailable && (all || isHome(selectedProjectID))
    }

    func selectTab(_ id: String) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        withAnimation(Motion.standard) {
            selectedProjectID = tab.projectID
            setOpenTab(id, in: tab.projectID)
        }
    }

    /// Called whenever a tab becomes or is picked again as the open one (needs you, the strip, a row, a command, a new
    /// tab, Back): the window brings the open tab's block on screen when its layout has none showing (P8.11).
    @ObservationIgnored var tabChosen: ((String) -> Void)?

    /// The open tab of `project`. Every change goes through here, so Back and Forward see it (an in-place change to
    /// an observed dictionary runs no `didSet`).
    private func setOpenTab(_ id: String?, in project: String) {
        // Showing a put-away tab brings it back (herdr), its pair with it.
        if let id, putAwayTabs[id] != nil {
            for each in sides(of: id) { cameBack(each) }
        }
        // Seen: a woke tab's clock goes, and opening it counts as something happening on it.
        let was = selectedTabByProject[project]
        if let id {
            if woke[id] != nil { woke[id] = nil }
            lastActive[id] = clock()
        }
        // The one left was in sight until now.
        if let was, was != id { lastActive[was] = clock() }
        selectedTabByProject[project] = id
        if was != id { openChanged?() }
        if project == selectedProjectID, was != id { selectionMoved(from: was) }
        // Picked again, opened, reopened, Back, a close that opens the next: the window shows it (P8.11).
        if let id, project == selectedProjectID { tabChosen?(id) }
    }

    // MARK: Back and forward

    var canGoBack: Bool { visitTarget(-1) != nil }
    var canGoForward: Bool { visitTarget(1) != nil }

    /// ⌃⌘←: the tab open before this one, past tabs closed since. False when there is none.
    @discardableResult
    func goBack() -> Bool { stepVisits(-1) }

    /// ⌃⌘→: the tab left with Back.
    @discardableResult
    func goForward() -> Bool { stepVisits(1) }

    private func stepVisits(_ step: Int) -> Bool {
        // The open tab first, so Forward comes back to it.
        settleVisit()
        guard let target = visitTarget(step) else { return false }
        visits = target.visits
        visitIndex = target.index
        steppingVisits = true
        selectTab(visits[target.index])
        steppingVisits = false
        return true
    }

    /// The open tab may have changed from `from`. The new one goes in `visits` once the change settles, so the steps
    /// of one switch (the project, then its tab) count as one visit; the one left goes in first if it isn't there yet
    /// (the tab open at launch).
    private func selectionMoved(from: String?) {
        guard !visitPending, !steppingVisits else { return }
        if let from { visit(from) }
        visitPending = true
        DispatchQueue.main.async { [weak self] in self?.settleVisit() }
    }

    /// Puts the open tab in `visits` now. Back and Forward call it first; tests too.
    func settleVisit() {
        visitPending = false
        if let id = selectedTabID { visit(id) } else { (visits, visitIndex) = openVisits() }
    }

    /// `id` after where the window stands in `visits`, dropping what was ahead, unless it stands there already.
    private func visit(_ id: String) {
        (visits, visitIndex) = openVisits()
        guard tabs.contains(where: { $0.id == id }), !(visits.indices.contains(visitIndex) && visits[visitIndex] == id) else { return }
        visits.removeSubrange((visitIndex + 1)...)
        visits.append(id)
        if visits.count > Self.visitLimit { visits.removeFirst(visits.count - Self.visitLimit) }
        visitIndex = visits.count - 1
    }

    /// `visits` without the tabs closed since, nor the same tab twice in a row, and where the window stands in it.
    private func openVisits() -> (visits: [String], index: Int) {
        let open = Set(tabs.map(\.id))
        var kept: [String] = [], index = -1
        for (i, id) in visits.enumerated() where open.contains(id) {
            if kept.last != id { kept.append(id) }
            if i <= visitIndex { index = kept.count - 1 }
        }
        return (kept, index)
    }

    /// Where Back (-1) or Forward (1) goes, with the list it goes in; nil when nowhere.
    private func visitTarget(_ step: Int) -> (visits: [String], index: Int)? {
        let (list, at) = openVisits()
        var i = at
        if !(list.indices.contains(at) && list[at] == selectedTabID) {
            // Away from the list's place: a tab opened since drops what was ahead, and Back lands on that place.
            if step > 0, selectedTabID != nil { return nil }
            if step < 0 { i += 1 }
        }
        i += step
        return list.indices.contains(i) ? (list, i) : nil
    }

    /// History › Recently Visited: the tabs in `visits`, latest place first, each once, without the open one.
    func recentlyVisited(limit: Int) -> [TabItem] {
        let byID = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seen: Set<String> = selectedTabID.map { [$0] } ?? []
        var out: [TabItem] = []
        for id in openVisits().visits.reversed() where out.count < limit && seen.insert(id).inserted {
            if let tab = byID[id] { out.append(tab) }
        }
        return out
    }

    /// Up and down through the visible rows of the sidebar.
    func selectAdjacentTab(_ offset: Int) {
        let order = visibleTabOrder()
        guard !order.isEmpty else { return }
        let current = selectedTabID.flatMap { order.firstIndex(of: $0) } ?? -offset
        let next = min(max(current + offset, 0), order.count - 1)
        selectTab(order[next])
    }

    /// Tab ids in the order the sidebar shows them right now.
    func visibleTabOrder() -> [String] {
        if allShown { return allVisibleTabs().map(\.id) }
        let project = selectedProjectID
        switch sidebarMode {
        case .groups:
            // The loose tabs sit right under Overview, above the groups.
            var ids = shown(looseTabs(in: project)).map(\.id)
            for group in groups(in: project) where !isCollapsed(group.id) {
                ids += shown(tabs(inGroup: group.id)).map(\.id)
            }
            return ids
        case .byState:
            return shown(tabs(in: project)).sorted { $0.status.rank < $1.status.rank }.map(\.id)
        }
    }

    func setSidebarMode(_ mode: SidebarMode) {
        withAnimation(Motion.standard) { sidebarMode = mode }
    }

    func toggleGroup(_ id: String) {
        guard group(id) != nil else { return }
        withAnimation(Motion.standard) {
            if collapsedGroups.contains(id) { collapsedGroups.remove(id) } else { collapsedGroups.insert(id) }
        }
    }

    // MARK: Tabs and groups (screen 5, U.5)

    /// Moves a tab into a group of its project (nil: loose, under no group), before the `index`th tab of that
    /// group counted without the moved one; nil or past the end puts it last. A group the move empties goes
    /// away, as in Chrome, and ⌘Z brings it back. Only a move to another group is announced ("Moved to …"
    /// with Undo, at `announce`). Returns false when nothing moved.
    @discardableResult
    func moveTab(_ id: String, toGroup group: String?, at index: Int? = nil, announce: ToastPlace? = nil) -> Bool {
        guard let tab = tabs.first(where: { $0.id == id }) else { return false }
        if let group, self.group(group)?.projectID != tab.projectID { return false }
        let before = arrangement()
        withAnimation(Motion.standard) {
            place(id, inGroup: group, at: index)
            keepSplitsWhole()
        }
        guard arrangement() != before else { return false }
        pushUndo(before, project: tab.projectID)
        if tab.groupID != group, let announce { announceMove(to: group, project: tab.projectID, in: announce) }
        return true
    }

    /// Whether `id` may move to `project` (All by project): a tab outside a worktree, between two projects with
    /// folders. A Terminal goes anywhere (its shell follows). An agent can't leave the folder it works in, so only a
    /// project whose folder holds that folder takes it (Figma AG2; Home holds them all); a worktree belongs to its repo.
    func canMoveTab(_ id: String, toProject project: String) -> Bool {
        guard let tab = tabs.first(where: { $0.id == id }), tab.projectID != project,
              launches[id]?.worktree == nil,
              projects.first(where: { $0.id == tab.projectID })?.folder != nil,
              let folder = projects.first(where: { $0.id == project })?.folder else { return false }
        guard tab.isAgent else { return true }
        return (launches[id].map { works($0, in: folder) } ?? false) || writes(id, in: folder)
    }

    /// The agent writes its files in `folder` (`agentRepos`), though its own folder is elsewhere (`~`).
    private func writes(_ id: String, in folder: String) -> Bool {
        agentRepos[id].map { Self.folder(folder, holds: $0) } ?? false
    }

    /// The launch's folder is `folder` or inside it. A project's folder has its links resolved; the agent's may not
    /// (a typed agent's is its shell's), so it is compared with its links resolved, read from disk once per folder.
    private func works(_ launch: TabLaunch, in folder: String) -> Bool {
        let working = launch.workingFolder
        if Self.folder(folder, holds: working) { return true }
        let resolved = resolvedFolders[working] ?? Worktrees.canonical(working)
        resolvedFolders[working] = resolved
        return resolved != working && Self.folder(folder, holds: resolved)
    }

    /// Agents' folders with their links resolved (`works(_:in:)`), by folder.
    @ObservationIgnored private var resolvedFolders: [String: String] = [:]

    /// A Home agent that works inside a project's folder: that project, the one with the longest folder holding it, as
    /// servers are filed (Figma AG1's "→ web-app" chip). Nil for anything else.
    func suggestedProject(for id: String) -> Project? {
        guard let tab = tabs.first(where: { $0.id == id }), tab.isAgent, isHome(tab.projectID),
              let launch = launches[id], launch.worktree == nil else { return nil }
        return projects.filter { project in
            !isHome(project.id) && project.folder.map { works(launch, in: $0) || writes(id, in: $0) } == true
        }.max { ($0.folder?.count ?? 0) < ($1.folder?.count ?? 0) }
    }

    /// `path` is `folder` or inside it. By the words alone, never the disk (a drag asks on every pointer move), so
    /// both sides read alike: `standardizingPath` drops a "/private" only where the shorter path exists.
    nonisolated static func folder(_ folder: String, holds path: String) -> Bool {
        let root = URL(fileURLWithPath: folder).standardized.path, inner = URL(fileURLWithPath: path).standardized.path
        return inner == root || inner.hasPrefix(root == "/" ? root : root + "/")
    }

    /// All by project: a Terminal, or an agent already working in its folder, dropped on another project's section
    /// joins it, in `group` (nil: loose) before its `index`th tab, and stays open if it was; an agent goes on as it was.
    /// A Terminal's shell follows outside the model (`tabChangedProject`), so this is
    /// no step for ⌘Z; the toast says where it went. False when it can't move (`canMoveTab`).
    @discardableResult
    func moveTab(_ id: String, toProject project: String, group: String?, at index: Int?,
                 announce: ToastPlace? = nil) -> Bool {
        guard canMoveTab(id, toProject: project), let i = tabs.firstIndex(where: { $0.id == id }) else { return false }
        if let group, self.group(group)?.projectID != project { return false }
        let from = tabs[i].projectID
        let wasOpen = selectedTabByProject[from] == id
        // An agent starts again (resume, Try again) under the rules of the project it's filed in now. Not Home's: no
        // agent starts with ~ as its project (it could read the whole home folder), so one moved there keeps its own.
        if tabs[i].isAgent, !isHome(project), var launch = launches[id],
           let folder = projects.first(where: { $0.id == project })?.folder {
            launch.projectFolder = folder
            setLaunch(launch, for: id)
        }
        withAnimation(Motion.standard) {
            tabs[i].projectID = project
            place(id, inGroup: group, at: index)
            keepSplitsWhole()
            collapsedSections.remove(project)
            if wasOpen {
                setOpenTab(nil, in: from)
                selectedProjectID = project
                setOpenTab(id, in: project)
            }
        }
        if let announce {
            let name = isHome(project) ? Project.homeName : projects.first { $0.id == project }?.name ?? "the project"
            showToast(Toast(text: "Moved to \(name)", place: announce, plain: true))
        }
        tabChangedProject?(id)
        return true
    }

    /// Moves a group to `index` among its project's groups, counted without it; its tabs go with it.
    @discardableResult
    func moveGroup(_ id: String, to index: Int) -> Bool {
        guard let i = groups.firstIndex(where: { $0.id == id }) else { return false }
        let before = arrangement()
        withAnimation(Motion.standard) {
            let group = groups.remove(at: i)
            let siblings = groups.indices.filter { groups[$0].projectID == group.projectID }
            let at = index >= 0 && index < siblings.count ? siblings[index] : siblings.last.map { $0 + 1 } ?? i
            groups.insert(group, at: at)
        }
        guard arrangement() != before, let project = self.group(id)?.projectID else { return false }
        pushUndo(before, project: project)
        return true
    }

    /// ⌥⌘↑ / ⌥⌘↓: the open tab one place up or down in the Groups view. Past the top of its group it goes
    /// last in the group above; past the bottom, first in the group below (which opens). Loose tabs count as
    /// one more group at the start, as they sit above the groups. False at either end of the list, and in
    /// the lists sorted by state, which have no order to change. All by project moves the tab within its own
    /// project; All as one list, one place in that list.
    @discardableResult
    func moveSelectedTab(by step: Int, announce: ToastPlace? = nil) -> Bool {
        guard let id = selectedTabID else { return false }
        return moveTab(id, by: step, announce: announce)
    }

    /// One place up or down the list the sidebar shows (⌥⌘↑ / ⌥⌘↓ for the open tab, the tab menu's Move up and Move
    /// down for any): within its group, and across into the next group at its end. By state is sorted: nothing moves.
    @discardableResult
    func moveTab(_ id: String, by step: Int, announce: ToastPlace? = nil) -> Bool {
        guard allShown ? allSort != .byState : sidebarMode == .groups, step == 1 || step == -1,
              let tab = tabs.first(where: { $0.id == id }) else { return false }
        // Put-away tabs are skipped (herdr): a step goes past them to the next row the list shows.
        if allShown, allSort == .list {
            let list = allList().map(\.id)
            let order = list.filter { $0 == tab.id || putAwayTabs[$0] == nil }
            guard let i = order.firstIndex(of: tab.id), order.indices.contains(i + step) else { return false }
            let rest = list.filter { $0 != tab.id }
            guard let n = rest.firstIndex(of: order[i + step]) else { return false }
            return moveInList(tab.id, to: step < 0 ? n : n + 1)
        }
        guard let (sections, s, shownMembers, i) = stepPlaces(of: tab) else { return false }
        let rest = tabs.filter { $0.projectID == tab.projectID && $0.groupID == tab.groupID && $0.id != tab.id }.map(\.id)
        if step < 0 {
            if i > 0, let n = rest.firstIndex(of: shownMembers[i - 1]) {
                return moveTab(tab.id, toGroup: tab.groupID, at: n, announce: announce)
            }
            guard s > 0 else { return false }
            return moveTab(tab.id, toGroup: sections[s - 1], announce: announce)
        }
        if i < shownMembers.count - 1, let n = rest.firstIndex(of: shownMembers[i + 1]) {
            return moveTab(tab.id, toGroup: tab.groupID, at: n + 1, announce: announce)
        }
        guard s < sections.count - 1 else { return false }
        return moveTab(tab.id, toGroup: sections[s + 1], at: 0, announce: announce)
    }

    /// Makes a new group holding just this tab, after the project's other groups, and starts renaming it.
    /// One step for ⌘Z.
    @discardableResult
    func newGroup(with tab: String, name: String = TabNames.newGroup, announce: ToastPlace? = nil) -> String? {
        guard let item = tabs.first(where: { $0.id == tab }) else { return nil }
        let group = makeGroup([tab], name: name, project: item.projectID) { renamingGroupID = $0.id }
        if let announce { announceMove(to: group.id, project: item.projectID, in: announce) }
        return group.id
    }

    /// A new group of `project` holding `ids` in their order, after its other groups, with the next free color: one
    /// step for ⌘Z. `also` runs in the same animation.
    private func makeGroup(_ ids: [String], name: String, project: String,
                           also: (TabGroup) -> Void = { _ in }) -> TabGroup {
        let before = arrangement()
        let group = TabGroup(id: UUID().uuidString, projectID: project, name: name, tint: nextTint())
        withAnimation(Motion.standard) {
            groups.append(group)
            for id in ids { place(id, inGroup: group.id, at: nil) }
            keepSplitsWhole()
            also(group)
        }
        pushUndo(before, project: project)
        return group
    }

    /// Where a tab an agent is about to start goes (docs/41 §4). With the lead loose and no "Keep loose", makes the
    /// group in the lead's project, named from its title, and moves the lead into it (one step for ⌘Z), so the caller
    /// opens the tab with `openLaunchedTab(group:after:)`. Opens nothing itself. `madeGroup` is true only for a group
    /// made now. `groupID` is nil for a loose start; `after` is the tab to open it after.
    func prepareStartedPlacement(leadID: String, keepLoose: Bool) -> (groupID: String?, after: String?, madeGroup: Bool) {
        guard let lead = tabs.first(where: { $0.id == leadID }) else { return (nil, nil, false) }
        switch AgentGroups.placement(lead: lead, tabs: sidebarOrder(lead.projectID), keepLoose: keepLoose) {
        case .intoGroup(let group, let after):
            return (group, after, false)
        case .afterLead(let after):
            return (nil, after, false)
        case .newGroup(let name, let leadID):
            // Where the lead sat among the loose tabs, so a start that fails puts it back there (`rollBackStartedPlacement`).
            let index = tabs.filter { $0.projectID == lead.projectID && $0.groupID == nil }.firstIndex { $0.id == leadID } ?? 0
            // No rename box: the name comes from the lead's title.
            let group = makeGroup([leadID], name: name, project: lead.projectID)
            startedGroups[group.id] = (leadID, index, undoStack.last?.at)
            return (group.id, leadID, true)
        }
    }

    /// Groups `prepareStartedPlacement` made, with their lead, where it sat among the loose tabs and the ⌘Z step it
    /// pushed: what `rollBackStartedPlacement` takes back.
    @ObservationIgnored private var startedGroups: [String: (lead: String, index: Int, step: ContinuousClock.Instant?)] = [:]

    /// A start that made `groupID` failed: the group goes and its lead goes back where it was, and the ⌘Z step it pushed
    /// goes too. Only that group, only while the lead is all it holds: anything the person moved since stays. False when
    /// there is nothing to take back.
    @discardableResult
    func rollBackStartedPlacement(_ groupID: String) -> Bool {
        guard let made = startedGroups.removeValue(forKey: groupID), group(groupID) != nil,
              tabs(inGroup: groupID).map(\.id) == [made.lead] else { return false }
        withAnimation(Motion.standard) {
            place(made.lead, inGroup: nil, at: made.index)
            groups.removeAll { $0.id == groupID }
            collapsedGroups.remove(groupID)
            if renamingGroupID == groupID { renamingGroupID = nil }
            keepSplitsWhole()
        }
        if let step = made.step, let i = undoStack.lastIndex(where: { $0.at == step }) {
            undoStack.remove(at: i)
            // The person's later moves were saved with the group in them: their ⌘Z must not bring it back.
            for j in i..<undoStack.count {
                undoStack[j].arrangement.groups.removeAll { $0.id == groupID }
                undoStack[j].arrangement.order = undoStack[j].arrangement.order.map { spot in
                    spot.group == groupID ? .init(id: spot.id, project: spot.project, group: nil) : spot
                }
            }
        }
        return true
    }

    /// A new group's color: the first one no group uses yet, else blue.
    private func nextTint() -> GroupTint {
        let used = Set(groups.map(\.tint))
        return GroupTint.allCases.first { $0 != .none && !used.contains($0) } ?? .blue
    }

    /// Spring-loading while a tab is dragged over a closed group (U.5), and closing it again after.
    func setCollapsed(_ id: String, _ collapsed: Bool) {
        guard collapsed != collapsedGroups.contains(id) else { return }
        toggleGroup(id)
    }

    var canUndoMove: Bool { !undoStack.isEmpty }

    /// ⌘Z undoes a move only in the project on screen, so it never moves tabs out of sight.
    func canUndoMove(in project: String) -> Bool { undoStack.last?.project == project }

    /// When the move ⌘Z would undo was made: ⌘Z takes back the newest thing, a move or a change to the window
    /// (`WorkspaceUI.undoLastChange`).
    var lastMoveAt: ContinuousClock.Instant? { undoStack.last?.at }

    /// ⌘Z and the toast's Undo: tabs and groups go back to where they were before the last move. Everything
    /// else stays as it is now: states, titles, group names and colors. A tab opened since stays where it is,
    /// a tab closed since stays closed.
    @discardableResult
    func undoMove() -> Bool {
        guard let saved = undoStack.popLast()?.arrangement else { return false }
        let now = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
        // A Terminal moved to another project since stays where it is now, as one opened since does.
        let spots = saved.order.filter { now[$0.id]?.projectID == $0.project }
        var restored: [TabItem] = spots.compactMap { spot in
            now[spot.id].map { tab in
                var tab = tab
                tab.groupID = spot.group
                return tab
            }
        }
        let known = Set(spots.map(\.id))
        restored += tabs.filter { !known.contains($0.id) }
        let named = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        let used = Set(restored.compactMap(\.groupID))
        // A group comes back only while a tab sits in it, or when it is still there.
        var restoredGroups = saved.groups.filter { used.contains($0.id) || named[$0.id] != nil }.map { group in
            guard let current = named[group.id] else { return group }
            var group = group
            group.name = current.name
            group.tint = current.tint
            return group
        }
        // A group made since stays only while a tab still sits in it.
        restoredGroups += groups.filter { group in used.contains(group.id) && !saved.groups.contains { $0.id == group.id } }
        withAnimation(Motion.standard) {
            tabs = restored
            groups = restoredGroups
            for id in saved.putAway { cameBack(id) }
            keepSplitsWhole()
            let ids = Set(restoredGroups.map(\.id))
            collapsedGroups.formIntersection(ids)
            if let renaming = renamingGroupID, !ids.contains(renaming) { renamingGroupID = nil }
            if toast?.undoesMove == true { toast = nil }
        }
        return true
    }

    func beginGroupRename(_ id: String) {
        guard group(id) != nil else { return }
        withAnimation(Motion.standard) { renamingGroupID = id }
    }

    func cancelGroupRename() {
        withAnimation(Motion.standard) { renamingGroupID = nil }
    }

    /// An empty name keeps the old one.
    func renameGroup(_ id: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        withAnimation(Motion.standard) {
            if !name.isEmpty, let i = groups.firstIndex(where: { $0.id == id }) { groups[i].name = name }
            renamingGroupID = nil
        }
    }

    /// The move itself, for callers already inside `withAnimation` that record their own undo step.
    private func place(_ id: String, inGroup group: String?, at index: Int?) {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        var tab = tabs.remove(at: i)
        let from = tab.groupID
        tab.groupID = group
        // Only the order within a group shows, so the slot is found among that group's tabs alone.
        let members = tabs.indices.filter { tabs[$0].projectID == tab.projectID && tabs[$0].groupID == group }
        let at = if let index, index >= 0, index < members.count { members[index] } else {
            members.last.map { $0 + 1 } ?? tabs.endIndex
        }
        tabs.insert(tab, at: at)
        if let group { collapsedGroups.remove(group) }
        if let from, from != group, !tabs.contains(where: { $0.groupID == from }) {
            groups.removeAll { $0.id == from }
            collapsedGroups.remove(from)
        }
    }

    /// Where every tab sits and the groups in order: what one ⌘Z puts back.
    private struct Arrangement: Equatable {
        struct Spot: Equatable {
            let id: String
            let project: String
            let group: String?
        }

        var groups: [TabGroup]
        var order: [Spot]
        /// The tabs this step put away: ⌘Z brings them back. Never the other way: an undo hides nothing.
        var putAway: [String] = []
    }

    private func arrangement() -> Arrangement {
        Arrangement(groups: groups, order: tabs.map { Arrangement.Spot(id: $0.id, project: $0.projectID, group: $0.groupID) })
    }

    /// A newer move makes an open "Moved to … · Undo" toast stale (its Undo would undo the newer move), so it goes.
    private func pushUndo(_ arrangement: Arrangement, project: String) {
        undoStack.append((project, arrangement, .now))
        if undoStack.count > 50 { undoStack.removeFirst() }
        if toast?.undoesMove == true { withAnimation(Motion.standard) { toast = nil } }
    }

    private func announceMove(to group: String?, project: String, in place: ToastPlace) {
        let name = self.group(group)?.name ?? projects.first { $0.id == project }?.name ?? "the project"
        showToast(Toast(text: "Moved to \(name)", action: "Undo", key: "⌘Z", place: place, undoesMove: true, plain: true))
    }

    /// Ungroup: the group's tabs go loose, in their order, after the loose tabs already there, and the group goes
    /// away (as when its last tab leaves). One step for ⌘Z, announced with Undo. False when there's no such group.
    @discardableResult
    func ungroup(_ id: String, announce: ToastPlace) -> Bool {
        guard let group = group(id) else { return false }
        let before = arrangement()
        withAnimation(Motion.standard) {
            for tab in tabs(inGroup: id).map(\.id) { place(tab, inGroup: nil, at: nil) }
            // A group with no tabs (none is kept, but a sample could have one) goes too.
            groups.removeAll { $0.id == id }
            collapsedGroups.remove(id)
            if renamingGroupID == id { renamingGroupID = nil }
            keepSplitsWhole()
        }
        pushUndo(before, project: group.projectID)
        showToast(Toast(text: "Ungrouped \(group.name)", action: "Undo", key: "⌘Z", place: announce, undoesMove: true, plain: true))
        return true
    }

    // MARK: Group suggestions (T2.6)

    /// The offer the sidebar shows for `project`: the branch with the most loose tabs (2 or more; the first in the list
    /// on a tie), unless Not now put it off and no tab joined since.
    func groupSuggestion(in project: String) -> GroupSuggestion? {
        var order: [String] = []
        var byBranch: [String: [String]] = [:]
        for tab in looseTabs(in: project) where offers(tab) {
            if byBranch[tab.branch] == nil { order.append(tab.branch) }
            byBranch[tab.branch, default: []].append(tab.id)
        }
        let ranked = order.filter { branch in
            let ids = byBranch[branch] ?? []
            return ids.count >= 2 && !(dismissedSuggestions[Self.suggestionKey(project, branch)]?.isSuperset(of: ids) ?? false)
        }
        // max(by:) keeps the first of equals: the branch higher in the list wins a tie.
        guard let branch = ranked.max(by: { byBranch[$0, default: []].count < byBranch[$1, default: []].count })
        else { return nil }
        return GroupSuggestion(projectID: project, branch: branch, tabIDs: byBranch[branch] ?? [])
    }

    /// Whether a loose tab counts toward an offer: it is on a branch of its own, not the project folder's. A tab
    /// working in the project folder is on whatever the checkout is (main, develop, a feature branch), which every
    /// plain tab shares; one in a worktree or another folder isn't. A tab with no launch (a sample) goes by the
    /// branch's name. A tab shown beside one on another branch never counts: grouping it would part the pair.
    private func offers(_ tab: TabItem) -> Bool {
        guard GroupSuggestion.offered(tab.branch) else { return false }
        if let pair = split(of: tab.id), let other = tabs.first(where: { $0.id == pair.other(than: tab.id) }),
           other.branch != tab.branch || other.groupID != nil { return false }
        guard let launch = launches[tab.id],
              let folder = projects.first(where: { $0.id == tab.projectID })?.folder else { return true }
        func standard(_ path: String) -> String { (path as NSString).standardizingPath }
        return launch.worktree != nil || standard(launch.workingFolder) != standard(folder)
    }

    func dismissSuggestion(_ suggestion: GroupSuggestion) {
        withAnimation(Motion.standard) {
            dismissedSuggestions[Self.suggestionKey(suggestion.projectID, suggestion.branch)] = Set(suggestion.tabIDs)
        }
    }

    private static func suggestionKey(_ project: String, _ branch: String) -> String { project + "\n" + branch }

    /// The loose tabs of `tab`'s project on its branch, `tab` among them, in sidebar order: what Group tabs on this
    /// branch groups. Empty when `tab` isn't loose, its branch is a main one, or no other tab shares it.
    func looseTabs(sharingBranchWith tab: String) -> [String] {
        guard let item = tabs.first(where: { $0.id == tab }), item.groupID == nil, offers(item) else { return [] }
        let ids = looseTabs(in: item.projectID).filter { $0.branch == item.branch && offers($0) }.map(\.id)
        return ids.count >= 2 ? ids : []
    }

    /// A new group holding `ids` (loose tabs of one project), in their order, after the project's other groups, with
    /// the next free color. One step for ⌘Z, announced with Undo. nil when they aren't loose tabs of one project.
    @discardableResult
    func groupTabs(_ ids: [String], name: String, announce: ToastPlace) -> String? {
        let items = ids.compactMap { id in tabs.first { $0.id == id } }
        guard !items.isEmpty, items.count == ids.count, let project = items.first?.projectID,
              items.allSatisfy({ $0.projectID == project && $0.groupID == nil }) else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let group = makeGroup(ids, name: trimmed.isEmpty ? TabNames.newGroup : trimmed, project: project)
        let count = ids.count == 1 ? "1 tab" : "\(ids.count) tabs"
        showToast(Toast(text: "Grouped \(count) in \(group.name)", action: "Undo", key: "⌘Z", place: announce,
                        undoesMove: true, plain: true))
        return group.id
    }

    /// A group whose tabs all closed (Close tabs…) goes, as one emptied by a move does.
    func removeGroupIfEmpty(_ id: String) {
        guard group(id) != nil, !tabs.contains(where: { $0.groupID == id }) else { return }
        withAnimation(Motion.standard) {
            groups.removeAll { $0.id == id }
            collapsedGroups.remove(id)
            if renamingGroupID == id { renamingGroupID = nil }
        }
    }

    func setTint(_ tint: GroupTint, ofGroup id: String) {
        guard let i = groups.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(Motion.standard) { groups[i].tint = tint }
    }

    // MARK: Projects (R.8)

    func beginProjectRename(_ id: String, inList: Bool = false) {
        guard projects.contains(where: { $0.id == id }) else { return }
        projectDraft = nil
        withAnimation(Motion.standard) {
            renamingProjectID = id
            renamingProjectInList = inList
        }
    }

    func cancelProjectRename() {
        projectDraft = nil
        withAnimation(Motion.standard) { renamingProjectID = nil }
    }

    /// The rename field's text, as it is typed.
    func setProjectDraft(_ text: String) {
        if renamingProjectID != nil { projectDraft = text }
    }

    /// An empty name keeps the old one. Only the name Coral Terminal shows: the folder keeps its own.
    func renameProject(_ id: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if renamingProjectID == id { projectDraft = nil }
        withAnimation(Motion.standard) {
            if !name.isEmpty, let i = projects.firstIndex(where: { $0.id == id }) { projects[i].name = name }
            if renamingProjectID == id { renamingProjectID = nil }
        }
    }

    func setColor(_ color: ProjectColor, ofProject id: String) {
        guard let i = projects.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(Motion.status) { projects[i].color = color.rgb }
    }

    /// Opens the tab and turns its title into a text field (⌘R, the menu, the hover card).
    func beginRename(_ id: String) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        selectTab(id)
        withAnimation(Motion.standard) { renamingTabID = id }
    }

    func cancelRename() {
        withAnimation(Motion.standard) { renamingTabID = nil }
    }

    func renameTab(_ id: String, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        withAnimation(Motion.standard) {
            if !title.isEmpty, let i = tabs.firstIndex(where: { $0.id == id }) { tabs[i].title = title }
            renamingTabID = nil
        }
    }

    /// Coral's own retitle (MS3.3: a mission step the person renamed): the title only, never a rename the person has
    /// open on another tab.
    func retitleTab(_ id: String, to title: String) {
        guard let i = tabs.firstIndex(where: { $0.id == id }), tabs[i].title != title, !title.isEmpty else { return }
        withAnimation(Motion.standard) { tabs[i].title = title }
    }

    /// Pinned tabs lead their list, as in a browser: a pinned tab goes under the other pinned ones, an unpinned one
    /// right after them.
    func togglePin(_ id: String) {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs[i]
        let pinnedAhead = tabs.filter { $0.projectID == tab.projectID && $0.groupID == tab.groupID && $0.id != id }
            .prefix(while: \.pinned).count
        withAnimation(Motion.standard) {
            tabs[i].pinned.toggle()
            place(id, inGroup: tab.groupID, at: pinnedAhead)
            keepSplitsWhole()
        }
    }

    func closeTab(_ id: String) {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        let project = tabs[i].projectID
        withAnimation(Motion.standard) {
            // Closing one side of a pair leaves the other open, as a plain tab, as Chrome does.
            let partner = split(of: id)?.other(than: id)
            splits.removeAll { $0.contains(id) }
            if selectedTabByProject[project] == id, let partner {
                setOpenTab(partner, in: project)
            } else if selectedTabByProject[project] == id {
                let order = visibleTabOrder()
                let at = order.firstIndex(of: id) ?? 0
                let rest = order.filter { $0 != id }
                var next = rest.isEmpty ? nil : rest[min(at, rest.count - 1)]
                // The tab sat in a folded section of All: its project's next tab opens, not All's first row.
                if allShown, !order.contains(id), let own = shown(sidebarOrder(project)).first(where: { $0.id != id }) {
                    next = own.id
                }
                if allShown {
                    // All's next row may be another project's: the window goes there, and this project keeps a tab
                    // of its own for when it is opened.
                    let other = next.flatMap { n in tabs.first { $0.id == n } }
                    setOpenTab(other?.projectID == project
                        ? next : shown(sidebarOrder(project)).first { $0.id != id }?.id, in: project)
                    if project == selectedProjectID, let other, other.projectID != project {
                        selectedProjectID = other.projectID
                        setOpenTab(other.id, in: other.projectID)
                    }
                } else {
                    setOpenTab(next, in: project)
                }
            }
            let group = tabs.remove(at: i).groupID
            asks[id] = nil
            servers[id] = nil
            launches[id] = nil
            listOrder.removeAll { $0 == id }
            cameBack(id)
            woke[id] = nil
            keptInList.remove(id)
            // Its last tab closed, the group goes too, as one emptied by a move does. Reopened, the tab comes back loose.
            if let group, !tabs.contains(where: { $0.groupID == group }) {
                groups.removeAll { $0.id == group }
                collapsedGroups.remove(group)
                if renamingGroupID == group { renamingGroupID = nil }
            }
        }
        // Back to the agent, whose session ends with the tab: their ends find nothing to take down.
        if let card = held.removeValue(forKey: id) { releaseHeldAsk?(card.askID) }
        for card in heldQueue.removeValue(forKey: id) ?? [] { releaseHeldAsk?(card.askID) }
        hostStates[id] = nil
        turnStarts[id] = nil
        lastActive[id] = nil
        lastPR[id] = nil
        tabClosed?(id)
    }

    // MARK: Split tabs (T1.2)

    /// The pair `tab` is in, if any.
    func split(of tab: String?) -> TabSplit? {
        guard let tab else { return nil }
        return splits.first { $0.contains(tab) }
    }

    /// Shows `right` beside `left` (⌘D, Put a tab beside): `right` moves to sit right under `left`, in its group. A
    /// pair either was in ends first. False for one tab, tabs of two projects, or a tab that isn't there.
    @discardableResult
    func pair(_ left: String, with right: String) -> Bool {
        guard left != right, let l = tabs.first(where: { $0.id == left }),
              let r = tabs.first(where: { $0.id == right }), l.projectID == r.projectID else { return false }
        let before = arrangement()
        withAnimation(Motion.standard) {
            splits.removeAll { $0.contains(left) || $0.contains(right) }
            place(right, after: left)
            splits.append(TabSplit(left: left, right: right))
        }
        // The move is ⌘Z's like any other (it can empty a group); undoing it parts the pair again.
        if arrangement() != before { pushUndo(before, project: l.projectID) }
        return true
    }

    /// Separate the tabs: both stay open, one under the other in the sidebar, each a plain tab again.
    @discardableResult
    func separate(_ tab: String) -> Bool {
        guard split(of: tab) != nil else { return false }
        withAnimation(Motion.standard) { splits.removeAll { $0.contains(tab) } }
        return true
    }

    /// Swap sides: the right tab goes left, in the canvas and in the sidebar; each keeps its width.
    @discardableResult
    func swapSides(_ tab: String) -> Bool {
        guard let i = splits.firstIndex(where: { $0.contains(tab) }) else { return false }
        let old = splits[i]
        withAnimation(Motion.standard) {
            splits[i] = TabSplit(left: old.right, right: old.left, share: 1 - old.share, zoomed: old.zoomed)
            place(old.left, after: old.right)
        }
        return true
    }

    /// Show one side (⇧⌘↩): the open side fills the canvas; again, both show.
    @discardableResult
    func toggleZoom(_ tab: String) -> Bool {
        guard let i = splits.firstIndex(where: { $0.contains(tab) }) else { return false }
        withAnimation(Motion.standard) { splits[i].zoomed.toggle() }
        return true
    }

    /// The left side's part of the width, from the dragged gap. Not animated: it follows the pointer.
    func setShare(_ share: Double, of tab: String) {
        guard let i = splits.firstIndex(where: { $0.contains(tab) }) else { return }
        splits[i].share = min(max(share, 0.05), 0.95)
    }

    /// ⌘[ and ⌘]: the open pair's left or right side. False outside a pair, or when that side is already open. A zoomed
    /// pair shows both again, so the side you go to is on screen.
    @discardableResult
    func focusSide(left: Bool) -> Bool {
        guard let id = selectedTabID, let i = splits.firstIndex(where: { $0.contains(id) }) else { return false }
        let target = left ? splits[i].left : splits[i].right
        guard target != id else { return false }
        withAnimation(Motion.standard) { splits[i].zoomed = false }
        selectTab(target)
        return true
    }

    /// Moves `id` to sit right under `anchor`, in the anchor's group. Inside the caller's animation.
    private func place(_ id: String, after anchor: String) {
        guard let a = tabs.first(where: { $0.id == anchor }) else { return }
        let members = tabs.filter { $0.projectID == a.projectID && $0.groupID == a.groupID && $0.id != id }
        let at = (members.firstIndex { $0.id == anchor } ?? members.count - 1) + 1
        place(id, inGroup: a.groupID, at: at)
    }

    /// Ends every pair whose tabs are gone or no longer sit one right under the other in the sidebar (a drag, a move
    /// to a group, ⌘Z). Called inside the change's own animation.
    private func keepSplitsWhole() {
        splits.removeAll { pair in
            guard let left = tabs.first(where: { $0.id == pair.left }),
                  let right = tabs.first(where: { $0.id == pair.right }),
                  left.projectID == right.projectID, left.groupID == right.groupID else { return true }
            let members = tabs.filter { $0.projectID == left.projectID && $0.groupID == left.groupID }.map(\.id)
            guard let i = members.firstIndex(of: pair.left) else { return true }
            return i + 1 >= members.count || members[i + 1] != pair.right
        }
    }

    // MARK: States

    /// `since`: when that state began, when the caller knows (the host does, R.5).
    func setStatus(_ status: AgentStatus, of id: String, since: Date? = nil) {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        var tab = tabs[i]
        tab.status = status
        stamp(&tab, after: tabs[i], since: since)
        guard tab != tabs[i] else { return }
        let comesBack = status == .needsYou && tabs[i].status != .needsYou && putAwayTabs[id] != nil
        if tab.status != tabs[i].status { lastActive[id] = clock() }
        withAnimation(Motion.status) { tabs[i] = tab }
        markFinish(of: tab.projectID)
        // PA4: an agent that needs you never waits in the fold. Only Needs you: a finish stays put away, on the fold's mark.
        // A snoozed one wakes early (AS9) and says so.
        if comesBack, !wakeEarly(id, because: .needsYou) {
            bringBack(id)
            showToast(Toast(text: "\(tab.title) needs you, back in the list"))
        }
        refreshTimes()
    }

    /// After a status change in `project`: a project that just finished everything while out of sight gets its
    /// green dot; one working again, or on screen, loses it.
    private func markFinish(of project: String) {
        let onScreen = !allShown && project == selectedProjectID
        let finished = activity(project) == .done
        withAnimation(Motion.status) {
            if finished && !onScreen { unseenDone.insert(project) } else { unseenDone.remove(project) }
        }
    }

    // MARK: Times (R.5)

    /// Sets when `tab`'s time counts from, after a change from `old`. `since` is the caller's word (the host knows
    /// when a state began, also while the app was closed). Without it: the same state keeps its moment, working after
    /// an ask goes back to the turn's start, a state the host named earlier (while a card held the tab, or before the
    /// tab was an agent's) counts from then, and anything else starts now.
    private func stamp(_ tab: inout TabItem, after old: TabItem, since: Date?) {
        guard tab.isAgent, tab.status != .idle else {
            tab.since = nil
            tab.asOf = nil
            turnStarts[tab.id] = nil
            return
        }
        let now = clock()
        let same = old.isAgent && old.status == tab.status
        if let since {
            tab.since = min(since, now)
        } else if same {
            // As it was; a sample row keeps its own words.
        } else if tab.status == .working, old.isAgent, old.status == .needsYou, let start = turnStarts[tab.id] {
            tab.since = start
        } else if let host = hostStates[tab.id], host.status == tab.status {
            tab.since = min(host.since, now)
        } else {
            tab.since = now
        }
        if tab.since != old.since || tab.status != old.status { tab.asOf = tab.since == nil ? nil : now }
        // The turn's start waits while the agent does, and comes back when it goes on.
        if tab.status == .needsYou {
            if old.isAgent, old.status == .working { turnStarts[tab.id] = old.since }
        } else {
            turnStarts[tab.id] = nil
        }
    }

    /// How far apart the wakes for row times are, at the least.
    static let timesGrid: TimeInterval = 10

    /// Moves each row's time on to now where its words changed, and wakes again when the next one will: a few changes
    /// a minute while an agent shows a time, none when none does.
    func refreshTimes() {
        timesWake?.cancel()
        timesWake = nil
        let now = clock()
        var moved = tabs
        var next: Date?
        for i in moved.indices {
            guard let since = moved[i].since, let shown = moved[i].time else { continue }
            if TabTime.text(moved[i].status, since: since, now: now) != shown { moved[i].asOf = now }
            let change = TabTime.nextChange(since: since, now: now)
            next = next.map { min($0, change) } ?? change
        }
        if moved != tabs { withAnimation(Motion.status) { tabs = moved } }
        guard let next else { return }
        // On a ten second grid, so many agents' minutes turn in a few changes to `tabs`, not one each. Never a tight
        // loop, whatever the clock says: a change that should have come already waits a minute.
        let onGrid = (next.timeIntervalSinceReferenceDate / Self.timesGrid).rounded(.up) * Self.timesGrid
        let wait = next > now ? max(1, onGrid - now.timeIntervalSinceReferenceDate) : 60
        timesWake = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait), tolerance: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.refreshTimes()
        }
    }

    // MARK: Asks (U.4)

    /// Puts an ask on an agent tab, as that tab's agent asking it: the card rises in and the tab needs you.
    /// Each put gets its own id, so the same fixture twice is a fresh card.
    func putAsk(_ request: AskRequest, on tab: String) {
        guard let item = tabs.first(where: { $0.id == tab }), item.isAgent else { return }
        let asked = request.asked(by: AskAgent(kind: item.kind, name: item.shortName), id: "\(tab)·\(UUID().uuidString)")
        // A real ask showing here waits behind the sample one and comes back once it is answered.
        if showsHeldAsk(on: tab), let card = held.removeValue(forKey: tab) {
            heldQueue[tab, default: []].insert(card, at: 0)
        }
        withAnimation(Motion.standard) { asks[tab] = asked }
        setStatus(.needsYou, of: tab)
    }

    /// Takes the ask away unanswered (the Sample menu's Clear ask): the card sinks and the agent works again.
    /// A real ask's card goes too; the agent's own screen still asks it.
    func clearAsk(for tab: String) {
        guard asks[tab] != nil else { return }
        // As on Terminal (`releaseHeldAsks`): an ask only Coral shows goes back to the agent, whose own prompt asks
        // then; Claude Code's own dialog asks already.
        if let card = held.removeValue(forKey: tab), !card.agentAsksToo {
            answeredHere.insert(card.askID)
            releaseHeldAsk?(card.askID)
        }
        withAnimation(Motion.standard) { asks[tab] = nil }
        setStatus(.working, of: tab)
        showNextHeld(on: tab)
    }

    /// Answers the sample ask. Nothing is sent anywhere (U is views only); the card leaves and the agent
    /// goes back to work.
    func answerAsk(for tab: String) {
        withAnimation(Motion.standard) { asks[tab] = nil }
        setStatus(.working, of: tab)
        showNextHeld(on: tab)
    }

    /// Answers it and says in plain words what was chosen ("Allowed once · sample, nothing sent"). A real ask's
    /// answer goes to the agent through the host instead; its toast waits for the host's result.
    func answerAsk(for tab: String, with answer: AskAnswer) {
        guard let request = asks[tab] else { return }
        if let card = held[tab], card.request.id == request.id {
            answerHeld(card, on: tab, with: answer)
            return
        }
        answerAsk(for: tab)
        showToast(Toast(text: answer.toastLine(for: request)))
    }

    // MARK: Real asks (T3.1, T3.4)

    /// Whether the tab shows a real ask's card.
    func showsHeldAsk(on tab: String) -> Bool {
        guard let card = held[tab] else { return false }
        return asks[tab]?.id == card.request.id
    }

    /// The host holds an ask from the agent in `tab`: its card rises in and the tab needs you. One that comes
    /// while the tab shows another real ask waits its turn. One already here is ignored. One Coral Terminal shows
    /// no card for (a question, a plan, unreadable bytes, not an agent tab, too many waiting) goes back to the agent.
    func putHeldAsk(id: UUID, payload: [UInt8], on tab: String) {
        // A sync after a reconnect sends every open ask again; one answered or handed back here is on its way out.
        guard held.values.allSatisfy({ $0.askID != id }),
              heldQueue.values.allSatisfy({ !$0.contains { $0.askID == id } }),
              !answeredHere.contains(id) else { return }
        guard let item = tabs.first(where: { $0.id == tab }), item.isAgent,
              let content = HeldAskCard.request(payload: payload, autoMode: ClaudeAutoMode.isAvailable),
              heldQueue[tab, default: []].count < Self.maxWaitingAsks else {
            releaseHeldAsk?(id)
            return
        }
        let card = HeldCard(askID: id, payload: payload,
                            request: AskRequest(id: "held·\(id.uuidString)",
                                                agent: AskAgent(kind: item.kind, name: item.shortName), content: content),
                            agentAsksToo: HeldAskCard.agentAsksToo(payload: payload))
        if showsHeldAsk(on: tab) {
            heldQueue[tab, default: []].append(card)
        } else {
            show(card, on: tab)
        }
        if case .fileChange = content { place(id: id, payload: payload) }
    }

    /// A file change, shown at once as the agent sent it, is worked out against the file on disk off the main
    /// thread (line numbers, folded gaps, what a rewrite really changes) and takes the card's place wherever it
    /// waits. An ask that ended meanwhile is left alone.
    private func place(id: UUID, payload: [UInt8]) {
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let content = await HeldAskCard.placedChange(payload: payload) else { return }
            await self?.replaceHeld(id: id, content: content)
        }
    }

    private func replaceHeld(id: UUID, content: AskContent) {
        /// Only the change itself is worked out further: the buttons a card shows never change under the pointer.
        func keepingButtons(_ shown: AskContent) -> AskContent {
            guard case .fileChange(var placed) = content, case .fileChange(let first) = shown else { return content }
            placed.alwaysTitle = first.alwaysTitle
            return .fileChange(placed)
        }
        if let tab = held.first(where: { $0.value.askID == id })?.key, var card = held[tab] {
            card.request.content = keepingButtons(card.request.content)
            held[tab] = card
            if asks[tab]?.id == card.request.id {
                withAnimation(Motion.standard) { asks[tab] = card.request }
            }
            return
        }
        for (tab, queue) in heldQueue {
            guard let i = queue.firstIndex(where: { $0.askID == id }) else { continue }
            heldQueue[tab]?[i].request.content = keepingButtons(queue[i].request.content)
            return
        }
    }

    /// The host says an ask ended. One answered here was already handled (its result brings the toast). A card
    /// answered elsewhere (the agent's own screen, or Coral.app's island) sinks with "Answered elsewhere"; one another
    /// app answered sinks quietly, and so does one on a tab showing Terminal, where the agent's own prompt was right
    /// there (`onScreen`). The tab then takes the host's last word on its agent, or the next waiting ask.
    func resolveHeldAsk(id: UUID, state: HeldAskState, onScreen: (String) -> Bool = { _ in false }) {
        if answeredHere.remove(id) != nil { return }
        for (tab, queue) in heldQueue where queue.contains(where: { $0.askID == id }) {
            heldQueue[tab] = queue.filter { $0.askID != id }
            if heldQueue[tab]?.isEmpty == true { heldQueue[tab] = nil }
        }
        guard let tab = held.first(where: { $0.value.askID == id })?.key else { return }
        let shown = showsHeldAsk(on: tab)
        held[tab] = nil
        guard shown else { return }
        withAnimation(Motion.standard) { asks[tab] = nil }
        if state == .withdrawn, !onScreen(tab) { showToast(Toast(text: HeldAskLines.answeredInAgent)) }
        if !showNextHeld(on: tab), let host = hostStates[tab] {
            setStatus(host.status, of: tab, since: host.said ? host.since : nil)
        }
    }

    /// What became of an answer sent from a card: what was chosen once it reached the agent, else what happened.
    func heldAnswerResult(answerID: UUID, outcome: AnswerOutcome) {
        guard let sent = sentAnswers.removeValue(forKey: answerID) else { return }
        answeredHere.remove(sent.askID)
        switch outcome {
        case .won: showToast(Toast(text: sent.line))
        case .already(.withdrawn, _): showToast(Toast(text: HeldAskLines.alreadyAnswered))
        case .already(.answered, _), .already(.open, _): break
        case .already(.lost, _), .lost, .unknown: showToast(Toast(text: HeldAskLines.didntReach))
        }
    }

    /// Whether the host said anything about the agent in `tab` yet: one of its hooks ran, so it is past startup.
    func hasHostState(of tab: String) -> Bool {
        hostStates[tab] != nil
    }

    /// What the tab's agent left running after its turn ended (Figma BG-A); nil once nothing does.
    func setBackground(_ work: BackgroundWork?, of tab: String) {
        guard tabs.contains(where: { $0.id == tab && $0.background != work }) else { return }
        withAnimation(Motion.status) { updateTab(tab) { $0.background = work } }
    }

    /// The host's word on the agent in `tab`, and when it says that state began (nil from a host that doesn't say).
    /// A tab showing a real card stays at Needs you until the card goes; an agent that ended leaves the tab idle.
    func setHostState(_ state: AgentHookState, of tab: String, since: Date? = nil) {
        let status = AgentStatus(state)
        // A host that doesn't say when: when this state was first heard.
        let heard = hostStates[tab].flatMap { $0.status == status ? $0.since : nil }
        hostStates[tab] = (status, since ?? heard ?? clock(), since != nil)
        if tabs.contains(where: { $0.id == tab && $0.noHooks }) { updateTab(tab) { $0.noHooks = false } }
        guard !showsHeldAsk(on: tab) else {
            // After a relaunch an ask comes back before its state: the card's Needs you takes the host's moment.
            if status == .needsYou, since != nil { setStatus(.needsYou, of: tab, since: since) }
            return
        }
        setStatus(status, of: tab, since: since)
    }

    /// The tab now shows Terminal, where the agent's own prompt answers: the real cards only Coral shows (Codex's)
    /// leave quietly, and their ids go back to the host to hand to the agent (`AgentLink.release`). Cards whose agent
    /// asks on its own screen too (Claude Code) stay for Chat. The next kept one takes the shown one's place.
    func releaseHeldAsks(on tab: String) -> [UUID] {
        var kept: [HeldCard] = []
        var ids: [UUID] = []
        for card in heldQueue.removeValue(forKey: tab) ?? [] {
            if card.agentAsksToo { kept.append(card) } else { ids.append(card.askID) }
        }
        if !kept.isEmpty { heldQueue[tab] = kept }
        if let card = held[tab], !card.agentAsksToo {
            held[tab] = nil
            ids.insert(card.askID, at: 0)
            if asks[tab]?.id == card.request.id { withAnimation(Motion.standard) { asks[tab] = nil } }
            showNextHeld(on: tab)
        }
        // Their end (withdrawn) needs no toast.
        answeredHere.formUnion(ids)
        return ids
    }

    private func answerHeld(_ card: HeldCard, on tab: String, with answer: AskAnswer) {
        held[tab] = nil
        withAnimation(Motion.standard) { asks[tab] = nil }
        setStatus(.working, of: tab)
        if let reply = HeldAskCard.reply(answer, payload: card.payload, shown: card.request.content),
           let answerID = sendHeldAnswer?(card.askID, reply) {
            sentAnswers[answerID] = (card.askID, answer.choiceLine(for: card.request))
            answeredHere.insert(card.askID)
        } else {
            // Nothing went out: the agent's own prompt asks again.
            releaseHeldAsk?(card.askID)
            showToast(Toast(text: HeldAskLines.didntReach))
        }
        showNextHeld(on: tab)
    }

    private func show(_ card: HeldCard, on tab: String) {
        held[tab] = card
        withAnimation(Motion.standard) { asks[tab] = card.request }
        setStatus(.needsYou, of: tab)
    }

    /// Shows the oldest real ask waiting on `tab`, when its card place is free. True when one rose in.
    @discardableResult
    private func showNextHeld(on tab: String) -> Bool {
        guard asks[tab] == nil, var queue = heldQueue[tab], !queue.isEmpty else { return false }
        let next = queue.removeFirst()
        heldQueue[tab] = queue.isEmpty ? nil : queue
        show(next, on: tab)
        return true
    }

    func showToast(_ toast: Toast) {
        withAnimation(Motion.standard) { self.toast = toast }
        toastHeld = false
        expireToast(toast.id, after: .seconds(toast.seconds))
    }

    /// The pointer came over the toast, or left it (Figma G4): it stays while the pointer is on it, and has the time
    /// it had left, a second at least, once the pointer leaves.
    func holdToast(_ id: UUID, _ held: Bool) {
        guard toast?.id == id, toastHeld != held else { return }
        toastHeld = held
        if held {
            toastLeft = max(toastEnds - .now, .seconds(1))
        } else {
            expireToast(id, after: toastLeft)
        }
    }

    private func expireToast(_ id: UUID, after time: Duration) {
        toastEnds = .now + time
        let ends = toastEnds
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: time)
            // Held, shown again or replaced since: this wait is no longer the one that ends it.
            guard let self, self.toast?.id == id, !self.toastHeld, self.toastEnds == ends else { return }
            withAnimation(Motion.standard) { self.toast = nil }
        }
    }

    /// True while the pointer is over the toast.
    private var toastHeld = false
    /// When the toast on screen goes, and what it had left when the pointer came over it.
    private var toastEnds: ContinuousClock.Instant = .now
    private var toastLeft: Duration = .zero

    func dismissToast() {
        withAnimation(Motion.standard) { toast = nil }
    }

    // MARK: Starting an agent (project home)

    /// Starts an agent from the project home's card: a working tab named after the task, loose (not filed)
    /// at the top of the project's loose tabs, selected. Nothing runs in U: the tab is sample data. Returns the
    /// new tab's id, or nil for an empty task.
    @discardableResult
    func startAgent(task: String, kind: AgentKind, model: String?, newWorktree: Bool) -> String? {
        startAgent(task: task, kind: kind, model: model, newWorktree: newWorktree, group: nil)
    }

    /// The same start filed into `group` (nil: loose in the project; a group that isn't the project's files it
    /// loose too). `newGroup` (the composer's "New group…"): a new group made for the tab, ignoring `group`; its
    /// name is edited in place right away.
    @discardableResult
    func startAgent(task: String, kind: AgentKind, model: String?, newWorktree: Bool, group groupID: String?,
                    newGroup: Bool = false) -> String? {
        let title = TabNames.title(fromTask: task)
        guard !title.isEmpty, let project = selectedProject else { return nil }
        // Filed, placed, selected and announced like a real start; only its sample line differs.
        guard let tab = openLaunchedTab(title: title, kind: kind, modelName: model,
                                        branch: newWorktree ? "wt/\(Self.slug(title))" : "main", in: project.id,
                                        group: groupID, after: nil, newGroup: newGroup) else { return nil }
        if kind != .shell { updateTab(tab) { $0.last = "Just started on: \(title)." } }
        return tab
    }

    /// A tab the start card opened in a real project (T2.4): titled from the task, loose like `startAgent`,
    /// selected, with the same "Started … · not filed" toast. An agent tab is working ("Starting…"); a
    /// Terminal tab (`.shell`) is idle. `modelName` is what the header shows ("Opus"), nil for Default with no
    /// known name. Returns nil for an empty task or a project that isn't there.
    func openLaunchedTab(task: String, kind: AgentKind, modelName: String?, branch: String,
                         in projectID: String) -> String? {
        openLaunchedTab(title: TabNames.title(fromTask: task), kind: kind, modelName: modelName, branch: branch,
                        in: projectID, group: nil, after: nil)
    }

    /// A new tab in `group` of the project (nil: loose), right after the tab `after` when that tab sits there,
    /// else last in the group, or for a loose tab first among the loose ones (newest first, right under
    /// Overview); a folded group opens. Selected, with the "Started Claude 5 · filed under …" (an agent) or
    /// "Opened Terminal · filed under …" toast and its Move ("· not filed" for a loose tab). A group that isn't the project's files it
    /// loose. `newGroup`: a new group made for the tab instead (the composer's "New group…"), its name edited in
    /// place right away. Returns nil for an empty title or a project that isn't there.
    func openLaunchedTab(title: String, kind: AgentKind, modelName: String?, branch: String,
                         in projectID: String, group groupID: String?, after: String?,
                         newGroup: Bool = false) -> String? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let project = projects.first(where: { $0.id == projectID }) else { return nil }
        let made = newGroup ? TabGroup(id: UUID().uuidString, projectID: project.id, name: TabNames.newGroup,
                                       tint: nextTint()) : nil
        let group = made ?? self.group(groupID).flatMap { $0.projectID == project.id ? $0 : nil }
        let agent = kind != .shell
        let name = agent ? nextAgentName(kind) : AgentKind.shell.displayName
        // After a pair's left tab means after the pair: a tab never lands between its two sides.
        let after = after.map { a in splits.first { $0.left == a }?.right ?? a }
        // A UUID: hex and dashes, so it is also a valid agent id for the permission guard.
        let tab = TabItem(
            id: UUID().uuidString, projectID: project.id, groupID: group?.id, title: title, kind: kind,
            agentName: name, model: agent ? modelName : nil, branch: branch, status: agent ? .working : .idle,
            detail: agent ? "" : branch, last: agent ? "Starting…" : "Opened.", next: nil, lastSeen: "now",
            since: agent ? clock() : nil)
        withAnimation(Motion.standard) {
            if let made {
                groups.append(made)
                renamingGroupID = made.id
            }
            let sibling = { (t: TabItem) in t.projectID == project.id && t.groupID == group?.id }
            let at = if let after, let i = tabs.firstIndex(where: { $0.id == after && sibling($0) }) {
                i + 1
            } else if group == nil {
                // Only the order among the loose tabs shows: before the first one is the top.
                tabs.firstIndex(where: sibling) ?? tabs.endIndex
            } else {
                tabs.lastIndex(where: sibling).map { $0 + 1 } ?? tabs.endIndex
            }
            tabs.insert(tab, at: at)
            if let group { collapsedGroups.remove(group.id) }
            collapsedSections.remove(project.id)
            selectedProjectID = project.id
            setOpenTab(tab.id, in: project.id)
            listOrder.insert(tab.id, at: 0)
        }
        refreshTimes()
        // Home has no groups to file under: its note is plain.
        if isHome(project.id), group == nil {
            showToast(Toast(text: "Opened \(name)", plain: true))
            return tab.id
        }
        let filed = group.map { "filed under \($0.name)" } ?? "not filed"
        showToast(Toast(text: "\(agent ? "Started" : "Opened") \(name) · \(filed)", action: "Move", key: "⌘M",
                        tabID: tab.id, plain: true))
        return tab.id
    }

    /// Reopen (T4.3): a closed tab back with its own id, in its group while that group is still there (else loose),
    /// at its old place among the project's tabs (`position`), selected, with "Reopened …". An agent keeps its name
    /// unless another open tab took it. `why`: what the tab says when it came back as a Terminal instead. False when
    /// the project is gone or the id is open already.
    @discardableResult
    func reopenTab(id: String, projectID: String, groupID: String?, position: Int, title: String, kind: AgentKind,
                   agentName: String?, modelName: String?, branch: String, why: String? = nil,
                   startedBy: String? = nil, startedTask: String? = nil) -> Bool {
        guard projects.contains(where: { $0.id == projectID }), !tabs.contains(where: { $0.id == id }) else { return false }
        let group = self.group(groupID).flatMap { $0.projectID == projectID ? $0 : nil }
        let agent = kind != .shell
        let name = if !agent {
            AgentKind.shell.displayName
        } else if let agentName, !tabs.contains(where: { $0.kind == kind && $0.agentName == agentName }) {
            agentName
        } else {
            nextAgentName(kind)
        }
        var tab = TabItem(
            id: id, projectID: projectID, groupID: group?.id, title: title, kind: kind, agentName: name,
            model: agent ? modelName : nil, branch: branch, status: agent ? .working : .idle, detail: agent ? "" : branch,
            last: why ?? (agent ? "Resuming…" : "Reopened."), next: nil, lastSeen: "now", since: agent ? clock() : nil)
        // Who started it comes back with it, even as a Terminal: where it sits is not who it worked for.
        tab.startedBy = startedBy
        tab.startedTask = startedTask
        withAnimation(Motion.standard) {
            // The project's tabs keep their order while closed, so the tab goes back before the one now at its place.
            let members = tabs.indices.filter { tabs[$0].projectID == projectID }
            var at = position >= 0 && position < members.count ? members[position] : members.last.map { $0 + 1 } ?? tabs.endIndex
            // Never between a pair's two sides (a pair made while it was closed): after the pair.
            if at > 0, at < tabs.count, splits.contains(where: { $0.left == tabs[at - 1].id && $0.right == tabs[at].id }) {
                at += 1
            }
            tabs.insert(tab, at: at)
            if let group { collapsedGroups.remove(group.id) }
            collapsedSections.remove(projectID)
            selectedProjectID = projectID
            setOpenTab(id, in: projectID)
            listOrder.insert(id, at: 0)
            keepSplitsWhole()
        }
        refreshTimes()
        showToast(Toast(text: why == nil ? "Reopened \(title)" : "Reopened \(title) as a Terminal", plain: true))
        return true
    }

    /// A quick add in a sample project (no folder): a Terminal titled "Terminal", or an agent on its own
    /// prompt ("New session"), placed like `openLaunchedTab`. Sample data: nothing runs, and it has no launch.
    @discardableResult
    func openSampleTab(kind: AgentKind, modelName: String?, in projectID: String, group: String?,
                       after: String?) -> String? {
        let agent = kind != .shell
        guard let tab = openLaunchedTab(title: agent ? TabNames.newSession : AgentKind.shell.displayName,
                                        kind: kind, modelName: modelName, branch: "main", in: projectID,
                                        group: group, after: after) else { return nil }
        if agent { updateTab(tab) { $0.last = "Just started." } }
        return tab
    }

    /// Records (or clears) a tab's launch. Ignored for a tab that is gone, so a late answer can't bring one back.
    func setLaunch(_ launch: TabLaunch?, for tab: String) {
        guard launch == nil || tabs.contains(where: { $0.id == tab }) else { return }
        guard launches[tab] != launch else { return }
        // A new start (Try again): what the host said about the last agent no longer holds, and Chat must not take a
        // hook from it as a sign that the new one has drawn its prompt box (`ChatLive.claudeReady`).
        // An agent typed in the tab (T0.15) is the one whose hooks were heard: they still hold.
        if let old = launches[tab], launch?.typed != true,
           old.scriptID != launch?.scriptID || old.sessionID != launch?.sessionID {
            hostStates[tab] = nil
        }
        // Another run took the started one's place (the person typed an agent here, a start again): the lead loses it.
        if let i = tabs.firstIndex(where: { $0.id == tab }),
           !AgentTrees.keepsLineage(startedRun: tabs[i].startedRun, old: launches[tab], new: launch) {
            endLineage(at: i)
        }
        let apply = { withAnimation(Motion.standard) { self.launches[tab] = launch } }
        if let launchChange { launchChange(tab, apply) } else { apply() }
    }

    /// The tab no longer works for the agent that started it: who started it and its run go, saved with the tab.
    private func endLineage(at i: Int) {
        withAnimation(Motion.standard) {
            tabs[i].startedBy = nil
            tabs[i].startedRun = nil
        }
    }

    /// Changes one tab's row in place (a start's kind, name and state), animated like a state change.
    func updateTab(_ id: String, _ change: (inout TabItem) -> Void) {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        var tab = tabs[i]
        change(&tab)
        // A change of state or of what runs here sets the row's time, unless the change set it itself.
        let restated = tab.status != tabs[i].status || tab.kind != tabs[i].kind
        if restated, tab.since == tabs[i].since { stamp(&tab, after: tabs[i], since: nil) }
        // What runs here changed (the started agent quit, the tab is a Terminal now): the lead loses it.
        if tab.kind != tabs[i].kind, tabs[i].startedRun != nil, tab.startedRun == tabs[i].startedRun {
            tab.startedBy = nil
            tab.startedRun = nil
        }
        guard tab != tabs[i] else { return }
        withAnimation(Motion.status) { tabs[i] = tab }
        if restated { refreshTimes() }
    }

    // MARK: Projects

    /// Group colors for added projects, the sample's own, in turn.
    static let projectPalette = Palette.projects

    /// Add project… (⇧⌘O): a folder on this Mac becomes a project and opens. A folder already added (through a
    /// link too) opens instead. Returns the project's id; `added` says whether it is new. `toast`: false when the
    /// caller says it once for several (the first launch's Add). Kept in memory only
    /// for now: T2.1 saves projects.
    @discardableResult
    func addProject(folder: String, toast: Bool = true) -> (id: String, added: Bool) {
        let path = Worktrees.canonical(folder)
        // The home folder is Home: no row of its own, All opens.
        if path == homeFolder {
            let added = homeProjectID == nil
            let id = homeProject()
            selectProject(id)
            if toast, allAvailable { showToast(Toast(text: "Your home folder is Home, in All")) }
            return (id, added)
        }
        if let existing = projects.first(where: { $0.folder.map(Worktrees.canonical) == path }) {
            selectProject(existing.id)
            return (existing.id, false)
        }
        let last = (path as NSString).lastPathComponent
        let name = last.isEmpty ? path : last
        let added = listedProjects.count { $0.folder != nil }
        let project = Project(id: "folder:" + path, name: name, path: Project.shownPath(path),
                              color: Self.projectPalette[added % Self.projectPalette.count], folder: path)
        withAnimation(Motion.standard) {
            // Removed a moment ago and added again: the same project, no longer waiting on Undo (K3+).
            removedForUndo.removeAll { $0.project.id == project.id }
            projects.append(project)
            selectedProjectID = project.id
            // Added some other way while its card showed: the card has nothing left to offer.
            if repoOffer?.folder == path { repoOffer = nil }
        }
        if toast { showToast(Toast(text: "Added \(name)", plain: true)) }
        return (project.id, true)
    }

    /// The repo a Home agent writes in, or nil when it writes in none (`AgentRepoWatch`).
    func setAgentRepo(_ repo: String?, for tab: String) {
        guard agentRepos[tab] != repo else { return }
        withAnimation(Motion.standard) { agentRepos[tab] = repo }
    }

    /// Raises or takes away the repo card (T2.11). It slides in under its tab's row.
    func setRepoOffer(_ offer: RepoOffer?) {
        guard offer != repoOffer else { return }
        withAnimation(Motion.standard) { repoOffer = offer }
    }

    /// Whether `folder` is a project's or inside one. Home's doesn't count: every folder is in the home folder.
    func isProjectFolder(orInside folder: String) -> Bool {
        projects.contains { project in
            guard let own = project.folder, own != homeFolder else { return false }
            return folder == own || folder.hasPrefix(own.hasSuffix("/") ? own : own + "/")
        }
    }

    /// Home's id, making it the first time: the built-in project for the home folder, where a Terminal opened with no
    /// project lives. It has no row in Projects, so it comes in without a word.
    @discardableResult
    func homeProject() -> String {
        if let id = homeProjectID { return id }
        let project = Project(id: "folder:" + homeFolder, name: Project.homeName, path: "~", color: Palette.home,
                              folder: homeFolder)
        projects.append(project)
        return project.id
    }

    // MARK: Moving and removing projects (K3+)

    /// A project as it was before Remove, for Undo: its place in `projects` and its groups. Its tabs are not here:
    /// they closed before it went (the window closes them first) and wait in Recently closed while it can come back.
    struct RemovedProject: Equatable {
        var project: Project
        var index: Int
        var groups: [TabGroup]
        var collapsed: Set<String>
    }

    /// Projects removed whose Undo can still bring them back: out of the window, still in the database (the saver
    /// keeps them, so their closed tabs, notes and pasted images stay) until `forgetRemoved` (the step left the list,
    /// the window closed, Coral quit).
    private(set) var removedForUndo: [RemovedProject] = []

    /// The project's ⌃ place (herdr's `space.move`): `place` counts from 0 (⌃1) among `listedProjects`, the projects
    /// Projects lists (never Home while All has a place), counted without it. Pinned projects stay ahead of the
    /// others, so the place is held to its band. False when it is already there, or isn't listed.
    @discardableResult
    func moveProject(_ id: String, toPlace place: Int) -> Bool {
        let listed = listedProjects
        guard let from = listed.firstIndex(where: { $0.id == id }) else { return false }
        var rest = listed
        let moving = rest.remove(at: from)
        let pinned = rest.count { $0.pinned }
        let at = moving.pinned ? min(max(place, 0), pinned) : min(max(place, pinned), rest.count)
        guard at != from else { return false }
        rest.insert(moving, at: at)
        // The listed ones take their new order in the slots they had; Home keeps its own.
        let ids = Set(listed.map(\.id))
        var next = rest.makeIterator()
        let reordered = projects.map { ids.contains($0.id) ? next.next() ?? $0 : $0 }
        withAnimation(Motion.standard) {
            projects = reordered
            projectsAZ = false
        }
        return true
    }

    /// Takes a project out of the window (herdr's `space.close`): only once its tabs are closed, never Home. Its folder
    /// and files are not touched, and the database keeps it while Undo can bring it back (`removedForUndo`). The open
    /// project goes to the next one by last use. Returns what Undo puts back.
    func removeProject(_ id: String) -> RemovedProject? {
        guard let index = projects.firstIndex(where: { $0.id == id }), !isHome(id), !tabs.contains(where: { $0.projectID == id }) else { return nil }
        let removed = RemovedProject(project: projects[index], index: index, groups: groups.filter { $0.projectID == id },
                                     collapsed: collapsedGroups.intersection(groups.filter { $0.projectID == id }.map(\.id)))
        if renamingProjectID == id {
            renamingProjectID = nil
            projectDraft = nil
        }
        withAnimation(Motion.standard) {
            if selectedProjectID == id {
                let next = projectsByRecent.map(\.project.id).first { $0 != id } ?? homeProjectID.flatMap { $0 == id ? nil : $0 }
                leavingAll = allShown
                selectedProjectID = next ?? ""
                allShown = allAvailable && next.map(isHome) == true
                leavingAll = false
            }
            removedForUndo.append(removed)
            projects.remove(at: index)
            groups.removeAll { $0.projectID == id }
            collapsedGroups.subtract(removed.groups.map(\.id))
            collapsedSections.remove(id)
        }
        recentProjectIDs.removeAll { $0 == id }
        setOpenTab(nil, in: id)
        undoStack.removeAll { $0.project == id }
        dismissedSuggestions = dismissedSuggestions.filter { !$0.key.hasPrefix(id + "\n") }
        return removed
    }

    /// Undo of Remove: the project comes back at its place with its groups, and opens; its closed tabs are in
    /// Recently closed again. False when it can't come back (forgotten already, or a project of that id is back).
    @discardableResult
    func restoreProject(_ removed: RemovedProject) -> Bool {
        guard removedForUndo.contains(where: { $0.project.id == removed.project.id }),
              !projects.contains(where: { $0.id == removed.project.id }) else { return false }
        withAnimation(Motion.standard) {
            removedForUndo.removeAll { $0.project.id == removed.project.id }
            projects.insert(removed.project, at: min(removed.index, projects.count))
            groups.append(contentsOf: removed.groups.filter { g in !groups.contains { $0.id == g.id } })
            collapsedGroups.formUnion(removed.collapsed)
        }
        selectProject(removed.project.id)
        return true
    }

    /// A removed project's Undo is gone: the database lets it go with its closed tabs (the saver's next turn).
    func forgetRemoved(_ id: String) {
        removedForUndo.removeAll { $0.project.id == id }
    }

    /// Every removed project let go (the window closes, Coral quits).
    func forgetAllRemoved() {
        if !removedForUndo.isEmpty { removedForUndo = [] }
    }

    /// "Claude 5": the agent's name with the lowest number no tab of that kind uses yet.
    func nextAgentName(_ kind: AgentKind) -> String {
        let base = kind == .claudeCode ? "Claude" : kind.displayName
        let used = Set(tabs.filter { $0.kind == kind }.compactMap { tab -> Int? in
            guard tab.agentName.hasPrefix(base + " ") else { return nil }
            return Int(tab.agentName.dropFirst(base.count + 1))
        })
        let n = (1...).first { !used.contains($0) } ?? 1
        return "\(base) \(n)"
    }

    /// "Search p95 under 200 ms" → "search-p95-under-200-ms", for a worktree branch.
    static func slug(_ title: String) -> String { Worktrees.slug(title) }

    // MARK: Sample controls (debug menu)

    /// Moves every tab one state on (U.2: cycle every state on every mark).
    func cycleAllStates() {
        withAnimation(Motion.status) {
            for i in tabs.indices {
                var tab = tabs[i]
                tab.status = tab.status.next
                // A row that counts from a real moment counts from this change; a sample row keeps its own words.
                if tabs[i].since != nil || tab.detail.isEmpty { stamp(&tab, after: tabs[i], since: nil) }
                tabs[i] = tab
            }
        }
        refreshTimes()
    }

    /// Screen 2: a new agent starts in another folder and files itself.
    func simulateNewAgent() {
        guard let project = projects.first(where: { $0.id != selectedProjectID }) else { return }
        let group = groups(in: project.id).first
        let tab = TabItem(
            id: UUID().uuidString, projectID: project.id, groupID: group?.id, title: "New session",
            kind: .claudeCode, agentName: nextAgentName(.claudeCode), model: "Opus", branch: "main", status: .working,
            detail: "", last: "Just started.", next: nil, lastSeen: "now", since: clock())
        withAnimation(Motion.standard) { tabs.append(tab) }
        refreshTimes()
        let filed = [project.name, group?.name ?? "main"].joined(separator: " › ")
        showToast(Toast(text: "New Claude Code in \(project.path) · filed under \(filed)", action: "Move", key: "⌘M",
                        tabID: tab.id))
    }
}

/// The few motion curves the window uses, so every change feels like the same app.
enum Motion {
    /// Selection, rows in and out, groups opening, cards.
    static let standard = Animation.spring(response: 0.32, dampingFraction: 0.86)
    /// Ring and badge changes: a touch slower so the eye catches them.
    static let status = Animation.spring(response: 0.45, dampingFraction: 0.8)
    /// Hover in and out.
    static let hover = Animation.easeOut(duration: 0.14)

    /// The person's Reduce Motion setting. Under the tests it is always off, so what a test sees doesn't depend on the
    /// machine's setting (CI's Mac has it on); the Reduce Motion paths are tested with the flag passed in.
    static var reduce: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
            && NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
}
