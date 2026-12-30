import Foundation

/// What can be read about the window's workspace, without changing it (plan F.1, F.2, `docs/36` §5). `WorkspaceModel`
/// is the one implementation. Readers that only look (the data interface, the window's views) depend on this, not on
/// the model; every change goes through `CoralActions`.
@MainActor
protocol WorkspaceReading: AnyObject {
    var projects: [Project] { get }
    var groups: [TabGroup] { get }
    var tabs: [TabItem] { get }
    /// The ask each tab waits on, by tab id.
    var asks: [String: AskRequest] { get }
    var selectedProjectID: String { get }
    var selectedTabID: String? { get }
    /// Back and Forward through the tabs opened (⌃⌘← and ⌃⌘→) have somewhere to go.
    var canGoBack: Bool { get }
    var canGoForward: Bool { get }
    /// History › Recently Visited, newest first, without the open tab.
    func recentlyVisited(limit: Int) -> [TabItem]
    func sidebarOrder(_ project: String) -> [TabItem]
    /// Put away (PA1 to PA5): off the list on this window, still running.
    func isPutAway(_ id: String) -> Bool
    func putAwayAt(_ id: String) -> Date?
    /// `list` without the put-away tabs.
    func shown(_ list: [TabItem]) -> [TabItem]
    /// A project's put-away tabs, in sidebar order.
    func putAway(in project: String) -> [TabItem]
    /// Every put-away tab, in All by project's order.
    func putAwayEverywhere() -> [TabItem]
    func isPutAwayFoldOpen(_ fold: String) -> Bool
    /// Snooze (AS9): put away until a time, `.distantFuture` until woken.
    func isSnoozed(_ id: String) -> Bool
    func snoozeTime(_ id: String) -> Date?
    /// Why a tab came back from its snooze on its own, until it is opened.
    func wokeReason(_ id: String) -> SnoozeWake?
    /// The snoozed tabs of the list on screen.
    func snoozedShown() -> [TabItem]
    /// Auto put away (AP1, AP2): the tab menu's Keep in the list, and why a tab put itself away.
    func isKeptInList(_ id: String) -> Bool
    func awayReason(_ id: String) -> AutoAwayReason?
    /// The time rows and countdowns count to.
    var clock: () -> Date { get }
    func serverGroups() -> [ServerGroup]
    /// One tab's real servers (T6.4).
    func serverItems(for tab: String) -> [ServerItem]
    /// Servers started outside Coral's tabs, by project (T6.4).
    var outsideServers: [String: [ServerItem]] { get }

    // What the window's views read (F.2).
    var selectedProject: Project? { get }
    var selectedTab: TabItem? { get }
    var projectsByRecent: [(index: Int, project: Project)] { get }
    /// Lines said in sessions, for the search box.
    var sessionHits: [SessionHit] { get }
    /// What the start card started in each tab of a real project, by tab id.
    var launches: [String: TabLaunch] { get }
    /// Tabs shown side by side (T1.2).
    var splits: [TabSplit] { get }
    func split(of tab: String?) -> TabSplit?
    var sidebarMode: SidebarMode { get }
    /// All: the sidebar lists every project's tabs.
    var allShown: Bool { get }
    var allSort: AllSort { get }
    /// Projects listed A→Z, pinned first (`WorkspaceModel.projectsAZ`).
    var projectsAZ: Bool { get }
    /// Whether the window's layout has a place for All.
    var allAvailable: Bool { get }
    /// Names the sidebar's list; a new one slides in when it changes.
    var listEpoch: Int { get }
    var homeFolder: String { get }
    var homeProjectID: String? { get }
    func isHome(_ project: String) -> Bool
    /// Every project but Home, in the order of their ⌃ keys.
    var listedProjects: [Project] { get }
    func allSections() -> [AllSection]
    func allStateSections() -> [(status: AgentStatus, tabs: [TabItem])]
    func allList() -> [TabItem]
    func isSectionCollapsed(_ project: String) -> Bool
    func scopeTabs() -> [TabItem]
    var renamingTabID: String? { get }
    var renamingGroupID: String? { get }
    var renamingProjectID: String? { get }
    var renamingProjectInList: Bool { get }
    func groupSuggestion(in project: String) -> GroupSuggestion?
    /// T2.11: the repo a plain Terminal is offered as a project.
    var repoOffer: RepoOffer? { get }
    /// Whether a folder is a project's or inside one (Home's aside).
    func isProjectFolder(orInside folder: String) -> Bool
    func looseTabs(sharingBranchWith tab: String) -> [String]
    var toast: Toast? { get }
    var totalNeedsCount: Int { get }
    var serverCount: Int { get }
    var canUndoMove: Bool { get }
    func canUndoMove(in project: String) -> Bool
    var lastMoveAt: ContinuousClock.Instant? { get }
    func tabs(in project: String) -> [TabItem]
    func groups(in project: String) -> [TabGroup]
    func tabs(inGroup group: String) -> [TabItem]
    func looseTabs(in project: String) -> [TabItem]
    func group(_ id: String?) -> TabGroup?
    func isCollapsed(_ group: String) -> Bool
    func needsCount(_ project: String) -> Int
    func activity(_ project: String) -> AgentStatus?
    func onlyInBackground(_ project: String) -> Bool
    func finishedUnseen(_ project: String) -> Bool
    func needsYouItems() -> [NeedsYouItem]
    func search(_ query: String, limit: Int) -> SearchResults
    func pickUp(in project: String, limit: Int) -> [TabItem]
    func statusCounts(_ project: String) -> [(status: AgentStatus, count: Int)]
    func visibleTabOrder() -> [String]
    func ask(for tab: String?) -> AskRequest?
    func inspector(for tab: String?) -> TabInspector?
    func showsHeldAsk(on tab: String) -> Bool
    func hasHostState(of tab: String) -> Bool
    func nextAgentName(_ kind: AgentKind) -> String
}

extension WorkspaceReading {
    /// The search box's results: five of each kind.
    func search(_ query: String) -> SearchResults { search(query, limit: 5) }

    /// Three tabs to pick up in a project.
    func pickUp(in project: String) -> [TabItem] { pickUp(in: project, limit: 3) }
}

extension WorkspaceModel: WorkspaceReading {}

extension WorkspaceReading {
    /// Where a step up or down starts in the Groups view, skipping put-away tabs: the sections that show a row (the
    /// loose tabs, then each group; the tab's own always), the tab's section among them, its section's shown tabs and
    /// its place among those. The model's move and ⌘K's "can it move" both read it.
    func stepPlaces(of tab: TabItem) -> (sections: [String?], section: Int, members: [String], index: Int)? {
        let model = self
        func shows(_ id: String) -> Bool { id == tab.id || !model.isPutAway(id) }
        var sections: [String?] = model.groups(in: tab.projectID).map(\.id)
            .filter { group in
                let tabs = model.tabs(inGroup: group)
                return group == tab.groupID || tabs.isEmpty || tabs.contains { shows($0.id) }
            }
        if tab.groupID == nil || model.looseTabs(in: tab.projectID).contains(where: { shows($0.id) }) {
            sections.insert(nil, at: 0)
        }
        let members = model.tabs.filter { $0.projectID == tab.projectID && $0.groupID == tab.groupID && shows($0.id) }.map(\.id)
        guard let s = sections.firstIndex(of: tab.groupID), let i = members.firstIndex(of: tab.id) else { return nil }
        return (sections, s, members, i)
    }
}

/// Put away's folds (PA2): a project's id names its own; this one is All by state's and All as one list's.
enum PutAwayFold {
    static let all = "\u{0}all"
    /// All by state's Snoozed section and All as one list's Snoozed fold (AS9, Figma SZ6).
    static let snoozed = "\u{0}snoozed"
}
