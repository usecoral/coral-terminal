import XCTest
@testable import CoralTerminal

/// The sidebar lists' keys after a click (Mail, Finder): ↑ ↓ through the tab list open each stop, through
/// Projects they only move the highlight; ↵ goes in.
@MainActor
final class SidebarKeysTests: XCTestCase {
    private func makeUI() throws -> WorkspaceUI {
        let suite = "SidebarKeysTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    }

    private func sample() -> WorkspaceModel { WorkspaceModel(source: SampleWorkspace()) }

    // MARK: Tab list

    func testDownOpensTheNextTabsInOrder() throws {
        let model = sample()
        let ui = try makeUI()
        let order = model.visibleTabOrder()
        XCTAssertGreaterThanOrEqual(order.count, 4)
        model.selectTab(order[0])
        ui.takeListKeys(.tabs)
        for step in 1...3 {
            ui.moveInList(1, actions: model.actions)
            XCTAssertEqual(model.selectedTabID, order[step])
            XCTAssertFalse(ui.homeShown)
        }
        XCTAssertEqual(ui.listKeys, .tabs)
    }

    func testUpFromTheFirstTabShowsOverviewAndDownComesBack() throws {
        let model = sample()
        let ui = try makeUI()
        let order = model.visibleTabOrder()
        model.selectTab(order[0])
        ui.takeListKeys(.tabs)
        ui.moveInList(-1, actions: model.actions)
        XCTAssertTrue(ui.homeShown)
        ui.moveInList(-1, actions: model.actions)
        XCTAssertTrue(ui.homeShown)
        ui.moveInList(1, actions: model.actions)
        XCTAssertFalse(ui.homeShown)
        XCTAssertEqual(model.selectedTabID, order[0])
    }

    func testDownAtTheLastTabDoesNothing() throws {
        let model = sample()
        let ui = try makeUI()
        let order = model.visibleTabOrder()
        let last = try XCTUnwrap(order.last)
        model.selectTab(last)
        ui.takeListKeys(.tabs)
        ui.moveInList(1, actions: model.actions)
        XCTAssertEqual(model.selectedTabID, last)
        XCTAssertFalse(ui.homeShown)
        XCTAssertEqual(ui.listKeys, .tabs)
    }

    func testTheOpenTabInACollapsedGroupGoesToTheFirstVisibleTab() throws {
        let model = sample()
        let ui = try makeUI()
        model.selectTab("claude-2")
        model.toggleGroup("release-2")
        XCTAssertFalse(model.visibleTabOrder().contains("claude-2"))
        ui.takeListKeys(.tabs)
        ui.moveInList(1, actions: model.actions)
        XCTAssertEqual(model.selectedTabID, model.visibleTabOrder().first)

        model.selectTab("claude-2")
        ui.moveInList(-1, actions: model.actions)
        XCTAssertTrue(ui.homeShown)
    }

    func testLooseTabsComeFirstInTheKeysOrder() throws {
        let model = sample()
        let ui = try makeUI()
        model.selectProject("data-pipeline")
        XCTAssertEqual(model.visibleTabOrder(), ["pipeline-shell", "claude-4"], "loose tabs sit above the groups")
        model.toggleGroup("nightly")
        XCTAssertEqual(model.visibleTabOrder(), ["pipeline-shell"])
        model.toggleGroup("nightly")

        model.selectTab("pipeline-shell")
        ui.takeListKeys(.tabs)
        ui.moveInList(1, actions: model.actions)
        XCTAssertEqual(model.selectedTabID, "claude-4")
        ui.moveInList(-1, actions: model.actions)
        XCTAssertEqual(model.selectedTabID, "pipeline-shell")
        ui.moveInList(-1, actions: model.actions)
        XCTAssertTrue(ui.homeShown, "up from the top loose tab is Overview")

        // ⌘W on the top loose tab opens the next row down, the group's first.
        model.selectTab("pipeline-shell")
        model.closeTab("pipeline-shell")
        XCTAssertEqual(model.selectedTabID, "claude-4")
    }

    func testByStateFollowsTheVisibleOrder() throws {
        let model = sample()
        let ui = try makeUI()
        model.setSidebarMode(.byState)
        let order = model.visibleTabOrder()
        model.selectTab(order[0])
        ui.takeListKeys(.tabs)
        ui.moveInList(1, actions: model.actions)
        XCTAssertEqual(model.selectedTabID, order[1])
    }

    func testEnterInTheTabListReleases() throws {
        let model = sample()
        let ui = try makeUI()
        ui.takeListKeys(.tabs)
        ui.enterList(actions: model.actions)
        XCTAssertNil(ui.listKeys)
    }

    // MARK: Projects

    func testProjectsMoveTheHighlightOnlyAndEnterSwitches() throws {
        let model = sample()
        let ui = try makeUI()
        model.selectProject("web-app")
        // ↓ walks the rows as drawn: the current project first, then by last use.
        let ids = model.projectsByRecent.map(\.project.id)
        let start = try XCTUnwrap(ids.firstIndex(of: "web-app"))
        XCTAssertGreaterThan(ids.count, start + 2)
        ui.takeListKeys(.projects, highlight: "web-app")
        ui.moveInList(1, actions: model.actions)
        ui.moveInList(1, actions: model.actions)
        XCTAssertEqual(ui.projectsHighlight, ids[start + 2])
        XCTAssertEqual(model.selectedProjectID, "web-app")

        ui.enterList(actions: model.actions)
        XCTAssertEqual(model.selectedProjectID, ids[start + 2])
        XCTAssertEqual(ui.listKeys, .projects)
        XCTAssertEqual(ui.projectsHighlight, ids[start + 2])
    }

    /// All is the first row: ↑ from the top project goes to it and stops there; ↵ opens it.
    func testUpFromTheTopProjectGoesToAllAndStops() throws {
        let model = sample()
        let ui = try makeUI()
        let first = try XCTUnwrap(model.projects.first?.id)
        model.selectProject(first)
        ui.takeListKeys(.projects, highlight: first)
        ui.moveInList(-1, actions: model.actions)
        XCTAssertEqual(ui.projectsHighlight, WorkspaceUI.allRowID)
        ui.moveInList(-1, actions: model.actions)
        XCTAssertEqual(ui.projectsHighlight, WorkspaceUI.allRowID)
        XCTAssertEqual(model.selectedProjectID, first)
        XCTAssertFalse(model.allShown, "only the highlight moved")
        ui.enterList(actions: model.actions)
        XCTAssertTrue(model.allShown)
        ui.moveInList(1, actions: model.actions)
        ui.enterList(actions: model.actions)
        XCTAssertFalse(model.allShown, "↵ on the open project's row leaves All")
    }

    // MARK: Release

    func testReleaseClearsBoth() throws {
        let ui = try makeUI()
        ui.takeListKeys(.projects, highlight: "web-app")
        ui.releaseListKeys()
        XCTAssertNil(ui.listKeys)
        XCTAssertNil(ui.projectsHighlight)
    }

    func testTheTabListHasNoProjectsHighlight() throws {
        let ui = try makeUI()
        ui.takeListKeys(.tabs, highlight: "web-app")
        XCTAssertEqual(ui.listKeys, .tabs)
        XCTAssertNil(ui.projectsHighlight)
    }

    func testOpenSearchReleases() throws {
        let ui = try makeUI()
        ui.takeListKeys(.tabs)
        ui.openSearch()
        XCTAssertNil(ui.listKeys)
    }

    func testHidingTheSidebarReleases() throws {
        let ui = try makeUI()
        XCTAssertFalse(ui.sidebarHidden)
        ui.takeListKeys(.projects, highlight: "core-api")
        ui.toggleSidebar()
        XCTAssertNil(ui.listKeys)
        XCTAssertNil(ui.projectsHighlight)
    }
}
