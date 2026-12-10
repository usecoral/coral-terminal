import XCTest
@testable import CoralTerminal

/// T2.8 tabs on top: the strip's order, when its tabs shrink, what counts as out of sight, and "N more"'s rows.
@MainActor
final class TabStripTests: XCTestCase {
    private func makeUI(layout: CoralLayout = .tabsOnTop) throws -> WorkspaceUI {
        let suite = "TabStripTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), layout: layout)
    }

    // MARK: Order

    /// The strip lists what the sidebar does, in its order: loose tabs, then each group's label and its tabs. A
    /// folded group keeps only its label.
    func testItemsFollowTheSidebarAndFoldedGroupsKeepTheirLabel() {
        let model = WorkspaceModel(source: SampleWorkspace())
        let items = TabStrip.items(project: "core-api", model: model)
        XCTAssertEqual(items.compactMap(\.tabID), model.sidebarOrder("core-api").map(\.id))
        XCTAssertEqual(items.first?.id, "group-search-speed")
        model.setCollapsed("release-2", true)
        let folded = TabStrip.items(project: "core-api", model: model)
        XCTAssertTrue(folded.contains { $0.id == "group-release-2" })
        XCTAssertFalse(folded.contains { $0.tabID == "claude-2" }, "a folded group's tabs leave the strip")
        guard case .group(_, let tabs, let collapsed)? = folded.first(where: { $0.id == "group-release-2" }) else {
            return XCTFail("no label")
        }
        XCTAssertTrue(collapsed)
        XCTAssertEqual(tabs.count, 2, "the folded label still counts them")
        XCTAssertEqual(folded.compactMap(\.tabID), model.visibleTabOrder(), "← → walk what the strip shows")
    }

    /// Switching side and top keeps every tab, group, order and selection: they are the model's, and the strip
    /// reads the same model.
    func testSwitchingSidesKeepsTabsGroupsOrderAndSelection() throws {
        let model = WorkspaceModel(source: SampleWorkspace())
        let ui = try makeUI(layout: .coral)
        model.selectTab("codex-1")
        model.setCollapsed("api-main", true)
        let before = (model.tabs, model.groups, model.selectedTabID, model.isCollapsed("api-main"))
        ui.setLayout(.tabsOnTop)
        XCTAssertEqual(ui.layout, .tabsOnTop)
        ui.setLayout(.coral)
        XCTAssertEqual(model.tabs, before.0)
        XCTAssertEqual(model.groups, before.1)
        XCTAssertEqual(model.selectedTabID, before.2)
        XCTAssertEqual(model.isCollapsed("api-main"), before.3)
    }

    // MARK: Fit

    func testTabsShrinkOnlyWhenTheyDontFit() {
        let model = WorkspaceModel(source: SampleWorkspace())
        let items = TabStrip.items(project: "core-api", model: model)
        let labels: [String: CGFloat] = ["search-speed": 110, "release-2": 132, "api-main": 86]
        let tabs = CGFloat(items.compactMap(\.tabID).count)
        let full = tabs * TabStrip.tabWidth + 328 + CGFloat(items.count - 1) * TabStrip.spacing
        XCTAssertFalse(TabStrip.compact(items: items, labelWidths: labels, viewport: full))
        XCTAssertTrue(TabStrip.compact(items: items, labelWidths: labels, viewport: full - 1))
        XCTAssertFalse(TabStrip.compact(items: items, labelWidths: labels, viewport: 0), "before it is measured")
    }

    // MARK: Out of sight

    func testOverflowCountsHalfHiddenTabsAndTheFadedEdge() {
        let frames: [String: CGRect] = [
            "a": CGRect(x: -100, y: 0, width: 112, height: 32),   // 12 shown: out of sight
            "b": CGRect(x: 16, y: 0, width: 112, height: 32),     // under the leading fade, mostly shown
            "c": CGRect(x: 400, y: 0, width: 112, height: 32),
            "d": CGRect(x: 950, y: 0, width: 112, height: 32),    // under the trailing fade: 20 of 112 shown
            "e": CGRect(x: 1070, y: 0, width: 112, height: 32),
        ]
        let out = TabStrip.overflow(frames: frames, order: ["a", "b", "c", "d", "e"], viewport: 1000)
        XCTAssertTrue(out.leading)
        XCTAssertTrue(out.trailing)
        XCTAssertEqual(out.hidden, ["a", "d", "e"])
        let fits = TabStrip.overflow(frames: ["c": frames["c"]!], order: ["c"], viewport: 1000)
        XCTAssertEqual(fits, TabStrip.Overflow(), "nothing beyond: no fade, nothing in N more")
    }

    /// Done when (T2.8): with 30 tabs in 4 groups, a hidden tab that needs you puts its amber on "N more", and
    /// its row comes first.
    func testThirtyTabsWithAHiddenNeedsYouTabLeadNMore() {
        let model = WorkspaceModel(source: SampleWorkspace(many: true))
        let items = TabStrip.items(project: "core-api", model: model)
        let ids = items.compactMap(\.tabID)
        XCTAssertEqual(ids.count, 30)
        XCTAssertEqual(model.groups(in: "core-api").count, 4)
        // Laid out at 112 pt with each label 120 wide, in a 1000 pt strip.
        var frames: [String: CGRect] = [:]
        var x: CGFloat = 0
        for item in items {
            let width: CGFloat = item.tabID == nil ? 120 : TabStrip.compactWidth
            if let id = item.tabID { frames[id] = CGRect(x: x, y: 0, width: width, height: 32) }
            x += width + TabStrip.spacing
        }
        XCTAssertTrue(TabStrip.compact(items: items, labelWidths: [:], viewport: 1000))
        let out = TabStrip.overflow(frames: frames, order: ids, viewport: 1000)
        XCTAssertTrue(out.hidden.contains("many-30"), "the last tab is out of sight")
        XCTAssertFalse(out.hidden.contains("many-1"))
        let rows = TabStrip.moreRows(hidden: out.hidden, model: model)
        XCTAssertEqual(rows.first?.id, "many-30")
        XCTAssertEqual(rows.first?.status, .needsYou)
        XCTAssertEqual(rows.first?.subtitle.hasSuffix("needs you"), true, "said in words, not only amber")
        XCTAssertEqual(rows.count, out.hidden.count)
    }

    // MARK: Keys and menus

    /// On top, ↑ ↓ walk the strip in its own order (groups), even with the sidebar set to By state; ← → stay the
    /// tab's, so the shell keeps its cursor keys.
    func testListKeysWalkTheStripInItsOrder() throws {
        let model = WorkspaceModel(source: SampleWorkspace())
        let ui = try makeUI()
        model.actions.perform(.sidebarMode(.byState))
        let strip = TabStrip.items(project: "core-api", model: model).compactMap(\.tabID)
        XCTAssertNotEqual(strip, model.visibleTabOrder(), "the sample orders differently by state")
        model.selectTab(strip[0])
        ui.takeListKeys(.tabs)
        ui.moveInList(1, actions: model.actions)
        XCTAssertEqual(model.selectedTabID, strip[1])
        XCTAssertEqual(WorkspaceUI.listAction(keyCode: 124, mods: []), .release)
        XCTAssertEqual(WorkspaceUI.listAction(keyCode: 123, mods: []), .release)
    }

    /// A right-click finds the strip's tab, and the sidebar's row leaving after it can't take its frame away.
    func testTheListLeavingKeepsTheStripsRowFrames() throws {
        let ui = try makeUI()
        let frame = CGRect(x: 300, y: 50, width: 178, height: 32)
        ui.stripRowsViewport = CGRect(x: 200, y: 44, width: 900, height: 38)
        ui.setRowFrame("claude-1", frame, from: .strip)
        ui.setRowFrame("claude-1", nil, from: .sidebar)
        XCTAssertEqual(ui.rowFrames["claude-1"], frame)
        XCTAssertEqual(ui.row(at: CGPoint(x: 310, y: 60)), "claude-1")
        ui.setRowFrame("claude-1", nil, from: .strip)
        XCTAssertNil(ui.rowFrames["claude-1"])
    }

    /// ⌘0 on top has no sidebar to show: it lists the projects, and a row switches to its project.
    func testSidebarKeyListsProjectsOnTop() throws {
        let model = WorkspaceModel(source: SampleWorkspace())
        let ui = try makeUI()
        ui.toggleSidebar()
        XCTAssertEqual(ui.topMenu, .projects)
        XCTAssertFalse(ui.sidebarHidden, "the sidebar choice is left alone")
        XCTAssertEqual(TopBar.rows(for: .projects, model: model, ui: ui), model.listedProjects.map(\.id), "in the ⌃ order")
        TopBar.open("web-app", in: .projects, actions: model.actions, ui: ui)
        XCTAssertEqual(model.selectedProjectID, "web-app")
        XCTAssertNil(ui.topMenu)
    }

    func testAMoreRowOpensItsTab() throws {
        let model = WorkspaceModel(source: SampleWorkspace(many: true))
        let ui = try makeUI()
        ui.stripHidden = ["many-29", "many-30"]
        ui.toggleTopMenu(.moreTabs)
        XCTAssertEqual(TopBar.rows(for: .moreTabs, model: model, ui: ui), ["many-30", "many-29"])
        TopBar.open("many-30", in: .moreTabs, actions: model.actions, ui: ui)
        XCTAssertEqual(model.selectedTabID, "many-30")
        XCTAssertNil(ui.topMenu)
    }

    /// Under Reduce Motion a second switch inside the fade wins: the window lands on the last one asked for.
    func testTheLastSwitchWins() throws {
        let ui = try makeUI(layout: .coral)
        ui.setLayout(.tabsOnTop)
        ui.setLayout(.coral)
        XCTAssertEqual(ui.layout, .coral)
    }

    func testStripMenusOpenFromTheLeft() {
        let chip = CGRect(x: 90, y: 50, width: 120, height: 30)
        XCTAssertEqual(TopBar.menuX(anchor: chip, width: 280, windowWidth: 1320), 90)
        let bell = CGRect(x: 1200, y: 8, width: 40, height: 28)
        XCTAssertEqual(TopBar.menuX(anchor: bell, width: 320, windowWidth: 1320), 1240 - 320, "the bar's stay right")
    }
}
