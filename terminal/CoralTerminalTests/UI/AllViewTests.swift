import AppKit
import XCTest
@testable import CoralTerminal

/// All (Figma "All · 1" to "All · 4"): the sidebar lists every project's tabs, by project, by state or as one list,
/// picked in its header's menu; Home holds the Terminals with no project and has no row in Projects.
@MainActor
final class AllViewTests: XCTestCase {
    private struct Source: WorkspaceSource {
        var projects: [Project]
        var groups: [TabGroup] = []
        var tabs: [TabItem] = []

        func snapshot() -> WorkspaceSnapshot {
            WorkspaceSnapshot(projects: projects, groups: groups, tabs: tabs, asks: [:], inspectors: [:])
        }
    }

    /// A home folder no test ever opens: only its path is compared.
    private let home = "/tmp/AllViewTests-home"

    private func project(_ id: String, folder: String? = nil) -> Project {
        Project(id: id, name: id, path: "~/code/\(id)", color: RGB(hex: 0x8E8E93), folder: folder)
    }

    private func tab(_ id: String, in project: String, status: AgentStatus = .idle, group: String? = nil) -> TabItem {
        TabItem(id: id, projectID: project, groupID: group, title: id, kind: .claudeCode, agentName: "Claude 1",
                model: nil, branch: "main", status: status, detail: "", last: "", next: nil, lastSeen: "")
    }

    /// Projects a, b and c (c has no tab) and Home, with tabs a1 (working), a2, b1 (needs you) and h1.
    private func model() -> WorkspaceModel {
        WorkspaceModel(source: Source(
            projects: [project("a"), project("home", folder: home), project("b"), project("c")],
            tabs: [tab("a1", in: "a", status: .working), tab("a2", in: "a"), tab("b1", in: "b", status: .needsYou),
                   tab("h1", in: "home")]), homeFolder: home)
    }

    // MARK: Scope

    func testAllListsEveryProjectsTabsAndKeepsTheOpenTab() {
        let model = model()
        XCTAssertFalse(model.allShown)
        XCTAssertEqual(model.visibleTabOrder(), ["a1", "a2"])
        model.showAll()
        XCTAssertTrue(model.allShown)
        XCTAssertEqual(model.selectedTabID, "a1", "the open tab stays open")
        XCTAssertEqual(model.allSections().map(\.project.id), ["home", "a", "b"], "Home first; c has no tab")
        XCTAssertEqual(model.visibleTabOrder(), ["h1", "a1", "a2", "b1"])

        model.selectTab("b1")
        XCTAssertTrue(model.allShown, "opening another project's tab keeps All")
        XCTAssertEqual(model.selectedProjectID, "b")

        model.selectProject("a")
        XCTAssertFalse(model.allShown, "a project's row leaves All")
        XCTAssertEqual(model.visibleTabOrder(), ["a1", "a2"])
    }

    func testByStatePutsWhatNeedsYouFirst() {
        let model = model()
        model.showAll()
        model.setAllSort(.byState)
        XCTAssertEqual(model.allStateSections().map(\.status), [.needsYou, .working, .idle])
        XCTAssertEqual(model.visibleTabOrder(), ["b1", "a1", "h1", "a2"])
    }

    func testOneListKeepsTheOrderYouGiveIt() {
        let model = model()
        model.showAll()
        model.setAllSort(.list)
        XCTAssertEqual(model.visibleTabOrder(), ["h1", "a1", "a2", "b1"], "none placed yet: All by project's order")
        model.selectTab("b1")
        XCTAssertEqual(model.visibleTabOrder(), ["h1", "a1", "a2", "b1"], "opening a tab doesn't move it")

        // A drag: b1 (another project's) to the top, then a1 to the end.
        XCTAssertTrue(model.moveInList("b1", to: 0))
        XCTAssertTrue(model.moveInList("a1", to: 9))
        XCTAssertEqual(model.visibleTabOrder(), ["b1", "h1", "a2", "a1"])
        XCTAssertFalse(model.moveInList("b1", to: 0), "there already")
        XCTAssertFalse(model.moveInList("nope", to: 0))

        // ⌥⌘↓ / ⌥⌘↑ on the open tab, b1.
        XCTAssertFalse(CommandList.canMove(-1, in: model))
        XCTAssertTrue(CommandList.canMove(1, in: model))
        XCTAssertTrue(model.moveSelectedTab(by: 1))
        XCTAssertEqual(model.visibleTabOrder(), ["h1", "b1", "a2", "a1"])

        model.closeTab("a2")
        XCTAssertEqual(model.listOrder, ["h1", "b1", "a1"], "a closed tab leaves the order")
    }

    func testTheOneListsOrderIsToldAndComesBack() {
        let model = model()
        var told = 0
        model.scopeChanged = { told += 1 }
        model.moveInList("b1", to: 0)
        XCTAssertEqual(told, 1)

        let next = self.model()
        next.restoreScope(all: true, sort: .list, list: ["b1", "gone", "a2"])
        XCTAssertEqual(next.visibleTabOrder(), ["b1", "a2", "h1", "a1"], "tabs that are gone drop out; the rest follow")
    }

    func testAFoldedSectionLeavesTheVisibleOrder() {
        let model = model()
        model.showAll()
        model.toggleSection("a")
        XCTAssertTrue(model.isSectionCollapsed("a"))
        XCTAssertEqual(model.visibleTabOrder(), ["h1", "b1"])
        XCTAssertEqual(model.scopeTabs().map(\.id), ["h1", "a1", "a2", "b1"], "the rail ignores folds")
        model.toggleSection("a")
        XCTAssertEqual(model.visibleTabOrder(), ["h1", "a1", "a2", "b1"])
    }

    func testClosingTheOpenTabInAllGoesToAllsNextRow() {
        let model = model()
        model.showAll()
        model.selectTab("a2")
        model.closeTab("a2")
        XCTAssertEqual(model.selectedTabID, "b1", "the next row is another project's")
        XCTAssertEqual(model.selectedProjectID, "b")
        model.selectProject("a")
        XCTAssertEqual(model.selectedTabID, "a1", "a keeps a tab of its own")
    }

    func testTheListSlidesOnlyBetweenProjects() {
        let model = model()
        let start = model.listEpoch
        model.showAll()
        model.selectTab("b1")
        XCTAssertEqual(model.listEpoch, start, "into and inside All the rows glide")
        model.selectProject("b")
        XCTAssertEqual(model.listEpoch, start, "out of All too")
        model.selectProject("a")
        XCTAssertEqual(model.listEpoch, start + 1, "another project's list slides in")
    }

    // MARK: Moving a tab

    /// Projects go A→Z by default, pinned first, in All, the Projects list and the ⌃ keys alike. Moving one keeps the
    /// A→Z order with the move and makes it yours; A→Z can come back from the menu.
    func testProjectsGoAToZUntilOneIsMoved() {
        let model = WorkspaceModel(source: Source(
            projects: [project("ops"), project("home", folder: home), project("coral"), project("Aloah"), project("bee")],
            tabs: [tab("o1", in: "ops"), tab("c1", in: "coral"), tab("a1", in: "Aloah"), tab("h1", in: "home")]),
            homeFolder: home)
        XCTAssertTrue(model.projectsAZ)
        XCTAssertEqual(model.listedProjects.map(\.id), ["Aloah", "bee", "coral", "ops"])
        XCTAssertEqual(model.allSections().map(\.project.id), ["home", "Aloah", "coral", "ops"], "Home stays first")
        model.selectProject(at: 0)
        XCTAssertEqual(model.selectedProjectID, "Aloah")

        XCTAssertTrue(model.moveProject("ops", toPlace: 0))
        XCTAssertFalse(model.projectsAZ)
        XCTAssertEqual(model.listedProjects.map(\.id), ["ops", "Aloah", "bee", "coral"])
        XCTAssertEqual(model.allSections().map(\.project.id), ["home", "ops", "Aloah", "coral"])

        model.setProjectsAZ(true)
        XCTAssertEqual(model.listedProjects.map(\.id), ["Aloah", "bee", "coral", "ops"])
        model.setProjectsAZ(false)
        XCTAssertEqual(model.listedProjects.map(\.id), ["ops", "Aloah", "bee", "coral"], "your order is kept")
    }

    func testAllByProjectMovesATabWithinItsProject() {
        let model = model()
        model.showAll()
        model.selectTab("a1")
        XCTAssertTrue(CommandList.canMove(1, in: model))
        XCTAssertFalse(CommandList.canMove(-1, in: model), "never into the project above")
        XCTAssertTrue(model.moveSelectedTab(by: 1))
        XCTAssertEqual(model.visibleTabOrder(), ["h1", "a2", "a1", "b1"])
        XCTAssertFalse(model.moveSelectedTab(by: 1), "nor into the one below")

        model.setAllSort(.byState)
        XCTAssertFalse(CommandList.canMove(-1, in: model), "a sorted list has no order to change")
        XCTAssertFalse(model.moveSelectedTab(by: -1))
    }

    /// A drag in All by project: spots among the tab's own project's rows, and none far from them.
    func testASectionDropStaysInTheSection() {
        func row(_ id: String, _ group: String?, _ y: CGFloat) -> SidebarDropLayout.Entry {
            .init(item: .row(tab: id, group: group), frame: CGRect(x: 0, y: y, width: 244, height: 45))
        }
        // A section's header ends at 100; two loose rows, then one of group g.
        let rows = [row("a1", nil, 100), row("a2", nil, 147), row("a3", "g", 194)]
        func drop(_ y: CGFloat) -> TabDrop? { SidebarDrop.sectionDrop(at: y, dragging: "a1", rows: rows)?.drop }
        XCTAssertEqual(drop(120), .slot(group: nil, index: 0))
        XCTAssertEqual(drop(190), .slot(group: nil, index: 1), "last of the loose tabs")
        XCTAssertEqual(drop(196), .slot(group: "g", index: 0))
        XCTAssertEqual(drop(250), .slot(group: "g", index: 1))
        XCTAssertNil(drop(60), "over the project above")
        XCTAssertNil(drop(300), "over the project below")
        XCTAssertNil(SidebarDrop.sectionDrop(at: 120, dragging: "a1", rows: [row("a1", nil, 100)]), "alone: nowhere to go")
    }

    // MARK: Home

    func testHomeHasNoRowAndKeepsTheKeysOfTheOthers() {
        let model = model()
        XCTAssertEqual(model.listedProjects.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(model.projectsByRecent.map(\.index).sorted(), [0, 1, 2])
        XCTAssertEqual(model.projects.first { $0.id == "home" }?.name, Project.homeName)
        model.selectProject(at: 1)
        XCTAssertEqual(model.selectedProjectID, "b", "⌃2 skips Home")
        XCTAssertTrue(model.search("home").projects.isEmpty, "search lists no Home project")
    }

    func testOpeningAHomeTabShowsAll() {
        let model = model()
        model.selectTab("h1")
        XCTAssertTrue(model.allShown, "Home has no list of its own")
        XCTAssertEqual(model.selectedProjectID, "home")
    }

    func testHomeIsMadeOnceAndAddingTheHomeFolderOpensAll() {
        let model = WorkspaceModel(source: Source(projects: [project("a")], tabs: [tab("a1", in: "a")]),
                                   homeFolder: home)
        XCTAssertNil(model.homeProjectID)
        let id = model.homeProject()
        XCTAssertEqual(model.homeProject(), id)
        XCTAssertEqual(model.projects.count, 2)
        XCTAssertEqual(model.listedProjects.map(\.id), ["a"])
        XCTAssertFalse(model.allShown, "making it doesn't open it")

        let added = model.addProject(folder: home)
        XCTAssertEqual(added.id, id)
        XCTAssertFalse(added.added)
        XCTAssertTrue(model.allShown)
        XCTAssertNil(model.toast, "no \"Added\" for Home")
    }

    func testAWindowWithOnlyHomeOpensOnAll() {
        let model = WorkspaceModel(source: Source(projects: [project("home", folder: home)],
                                                  tabs: [tab("h1", in: "home")]), homeFolder: home)
        XCTAssertTrue(model.allShown)
        XCTAssertTrue(model.listedProjects.isEmpty)
    }

    // MARK: Actions, ⌘K and the menu

    func testActionsByName() throws {
        let model = model()
        let actions = CoralActions(model: model)
        try actions.run("project.all")
        XCTAssertTrue(model.allShown)
        try actions.run("sidebar.all", ["list"])
        XCTAssertEqual(model.allSort, .list)
        XCTAssertThrowsError(try actions.run("sidebar.all", ["sideways"]))
        try actions.run("project.jump", ["3"])
        XCTAssertEqual(model.selectedProjectID, "c", "places count the listed projects")
        XCTAssertFalse(model.allShown)
    }

    /// Tabs on top has no sidebar list: All never shows there, and Home is a project like the others.
    func testWithNoSidebarListAllGoesAndHomeIsAProject() {
        let model = model()
        let actions = CoralActions(model: model)
        actions.perform(.projectAll)
        actions.setAllAvailable(false)
        XCTAssertFalse(model.allShown)
        XCTAssertFalse(actions.perform(.projectAll))
        XCTAssertNotNil(model.toast, "it says why")
        XCTAssertEqual(model.listedProjects.map(\.id), ["home", "a", "b", "c"], "Home first, as in All, then A to Z")
        model.selectTab("h1")
        XCTAssertFalse(model.allShown)
        XCTAssertEqual(model.visibleTabOrder(), ["h1"], "the strip's project, not every project")
        actions.setAllAvailable(true)
        XCTAssertTrue(model.allShown, "back on the side, Home opens All again")
    }

    func testClosingATabInAFoldedSectionStaysInItsProject() {
        let model = model()
        model.showAll()
        model.selectTab("a2")
        model.toggleSection("a")
        model.closeTab("a2")
        XCTAssertEqual(model.selectedTabID, "a1")
        XCTAssertEqual(model.selectedProjectID, "a")
    }

    func testShowingAllEndsAGroupRenameAndASampleReloadKeepsNothing() {
        let model = WorkspaceModel(source: SampleWorkspace(), homeFolder: home)
        let tab = model.selectedTabID ?? ""
        XCTAssertNotNil(model.newGroup(with: tab))
        XCTAssertNotNil(model.renamingGroupID)
        model.showAll()
        XCTAssertNil(model.renamingGroupID, "All shows no group header to rename in")

        var told = 0
        model.scopeChanged = { told += 1 }
        model.reload(from: SampleWorkspace())
        model.showAll()
        XCTAssertEqual(told, 0, "a sample's scope is never kept")
    }

    func testScopeChangesAreToldAndComeBack() {
        let model = model()
        var told = 0
        model.scopeChanged = { told += 1 }
        model.showAll()
        model.setAllSort(.byState)
        model.setAllSort(.byState)
        XCTAssertEqual(told, 2)

        let next = self.model()
        next.restoreScope(all: true, sort: .byState)
        XCTAssertTrue(next.allShown)
        XCTAssertEqual(next.allSort, .byState)
    }

    func testARelaunchOpensTheProjectAndTabLeftOpen() {
        let model = model()
        var told = 0
        model.openChanged = { told += 1 }
        model.selectTab("a2")
        model.selectTab("b1")
        XCTAssertGreaterThan(told, 0)

        let next = self.model()
        next.restoreScope(all: false, sort: .byProject, project: model.selectedProjectID,
                          openTabs: model.openTabsByProject)
        XCTAssertEqual(next.selectedProjectID, "b")
        XCTAssertEqual(next.selectedTabID, "b1")
        next.settleVisit()
        XCTAssertFalse(next.canGoBack, "a restore is not a move to go back from")
        next.selectProject("a")
        XCTAssertEqual(next.selectedTabID, "a2", "each project keeps its own open tab")

        let gone = self.model()
        gone.restoreScope(all: false, sort: .byProject, project: "gone", openTabs: ["a": "gone", "b": "a1"])
        XCTAssertEqual(gone.selectedProjectID, "a", "a gone project or tab keeps the first")
        XCTAssertEqual(gone.selectedTabID, "a1")
    }

    func testCommandListSortsTheListOnScreen() throws {
        let model = model()
        func titles() -> [String] {
            CommandList.all.filter { CommandList.available($0, in: model) }.map { "\($0.name.rawValue)" }
        }
        XCTAssertTrue(titles().contains("project.all"))
        XCTAssertTrue(titles().contains("sidebar.mode"))
        XCTAssertFalse(titles().contains("sidebar.all"))
        model.showAll()
        XCTAssertFalse(titles().contains("project.all"))
        XCTAssertFalse(titles().contains("sidebar.mode"), "one sort line at a time")
        XCTAssertTrue(titles().contains("sidebar.all"))
        XCTAssertTrue(CommandList.canMove(1, in: model), "by project, a tab moves within its project")

        let sort = try XCTUnwrap(CommandList.entry(for: .sidebarAll))
        XCTAssertEqual(CommandList.choices(.allSort, in: model).map(\.title), ["By project", "By state", "One list"])
        XCTAssertEqual(CommandList.action(sort, choice: "list", in: model), .sidebarAll(.list))
    }

    func testAllMenuTicksTheCurrentSort() throws {
        let model = model()
        let actions = CoralActions(model: model)
        let suite = "AllViewTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let menus = TabMenus(actions: actions, ui: WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite))))
        actions.perform(.projectAll)
        actions.perform(.sidebarAll(.byState))
        let items = menus.allMenu().items
        // T2.11: then where Home's Terminals start (no projects share a folder here, so the home folder, ticked).
        let home = Project.shownPath(model.homeFolder)
        XCTAssertEqual(items.map(\.title), ["Show by project", "Show by state", "Show as one list", "",
                                             "Projects A to Z", "Projects in Your Order", "",
                                             "New Terminals start in", home, "Choose a Folder…", "", "Add project…"])
        XCTAssertEqual(items.map(\.state), [.off, .on, .off, .off, .on, .off, .off, .off, .on, .off, .off, .off])
    }
}
