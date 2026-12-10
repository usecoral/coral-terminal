import AppKit
import XCTest
@testable import CoralTerminal

/// T2.12 (Figma HV1 to HV7): the branch under a row's title, and the tab menu's Move, Copy title and Close items.
@MainActor
final class TabHoverTests: XCTestCase {
    private func sample() -> WorkspaceModel { WorkspaceModel(source: SampleWorkspace()) }

    private func tab(_ kind: AgentKind = .claudeCode, branch: String = "search-p95",
                     status: AgentStatus = .working) -> TabItem {
        TabItem(id: "t", projectID: "p", groupID: nil, title: "Search p95", kind: kind,
                agentName: kind == .shell ? "zsh" : "Claude 1", model: nil, branch: branch, status: status, detail: "",
                last: "", next: nil, lastSeen: "")
    }

    private func menus(_ model: WorkspaceModel) throws -> TabMenus {
        let suite = "TabHoverTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return TabMenus(actions: CoralActions(model: model),
                        ui: WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite))))
    }

    // MARK: The row's second line

    func testTheBranchReplacesTheAgentAndItsState() {
        XCTAssertEqual(tab().rowLine(folder: "core-api"), .branch("search-p95"))
        XCTAssertEqual(tab(status: .done).rowLine(folder: "core-api"), .branch("search-p95"))
        XCTAssertEqual(tab(.shell, branch: "main", status: .idle).rowLine(folder: nil), .branch("main"))
    }

    func testNeedsYouKeepsItsWords() {
        XCTAssertEqual(tab(status: .needsYou).rowLine(folder: "core-api"), .words("Claude 1 · needs you"))
    }

    func testHandOffAndNoHooksKeepTheirWords() {
        var handedOff = tab()
        handedOff.handedOffTo = "other"
        XCTAssertEqual(handedOff.rowLine(folder: nil), .words("Claude 1 · handed off"))
        var quiet = tab(status: .idle)
        quiet.noHooks = true
        XCTAssertEqual(quiet.rowLine(folder: nil), .words("Claude 1 · no hooks"))
    }

    func testOutsideARepoTheFolderShows() {
        XCTAssertEqual(tab(.shell, branch: "", status: .idle).rowLine(folder: "~"), .folder("~"))
        XCTAssertEqual(tab(branch: "").rowLine(folder: "notes"), .folder("notes"))
        // Neither: the words, never an empty line.
        XCTAssertEqual(tab(branch: "").rowLine(folder: nil), .words("Claude 1 · working"))
    }

    func testTheRowNamesTheFolderItStartedIn() throws {
        let model = sample()
        let item = try XCTUnwrap(model.tabs.first)
        let project = try XCTUnwrap(model.projects.first { $0.id == item.projectID })
        let expected = (Project.shownPath(project.folder ?? project.path) as NSString).lastPathComponent
        XCTAssertEqual(RowLineText.folderName(of: item, in: model), expected)
    }

    // MARK: The tab menu

    func testTheMenuHasWarpsItems() throws {
        let model = sample()
        let item = try XCTUnwrap(model.tabs.first { $0.groupID != nil })
        let menu = try XCTUnwrap(try menus(model).contextMenu(for: item.id))
        let titles = menu.items.map(\.title)
        for title in ["Pin tab", "New group with tab", "Rename tab", "Move up", "Move down", "Copy title",
                      "Close tab", "Close other tabs…", "Close tabs below…"] {
            XCTAssertTrue(titles.contains(title) || titles.contains(title.replacingOccurrences(of: "Pin", with: "Unpin")),
                          "\(title) in \(titles)")
        }
        let actions = menu.items.compactMap { $0 as? CoralActionMenuItem }.map(\.coralAction)
        XCTAssertTrue(actions.contains(.tabMoveUp(item.id)))
        XCTAssertTrue(actions.contains(.tabCloseOthers(item.id)))
        XCTAssertTrue(actions.contains(.tabCloseAfter(item.id)))
        XCTAssertTrue(actions.contains(.clipboardWrite(item.title)))
    }

    func testCloseOthersKeepsPinnedTabsAndTheTab() throws {
        let model = sample()
        let item = try XCTUnwrap(model.tabs.first)
        let siblings = model.tabs.filter { $0.projectID == item.projectID && $0.id != item.id }
        let pinned = try XCTUnwrap(siblings.first)
        if !pinned.pinned { model.togglePin(pinned.id) }
        let others = TabMenus.otherTabs(than: item.id, in: model, strip: false)
        XCTAssertFalse(others.contains(item.id))
        XCTAssertFalse(others.contains(pinned.id))
        XCTAssertEqual(Set(others), Set(siblings.filter { $0.id != pinned.id && !$0.pinned }.map(\.id)))
    }

    func testCloseBelowTakesTheTabsAfterItInTheListsOrder() throws {
        let model = sample()
        let order = model.visibleTabOrder()
        XCTAssertGreaterThan(order.count, 2)
        let first = order[0]
        let pinned = Set(model.tabs.filter(\.pinned).map(\.id))
        XCTAssertEqual(TabMenus.tabsAfter(first, in: model, strip: false), order.dropFirst().filter { !pinned.contains($0) })
        XCTAssertEqual(TabMenus.tabsAfter(try XCTUnwrap(order.last), in: model, strip: false), [])
    }

    /// On top the strip draws group order whatever the sidebar's switch says: "to the right" means the strip's right.
    func testCloseToTheRightFollowsTheStrip() throws {
        let model = sample()
        model.setSidebarMode(.byState)
        let strip = TabStrip.items(project: model.selectedProjectID, model: model).compactMap(\.tabID)
        let first = try XCTUnwrap(strip.first)
        let pinned = Set(model.tabs.filter(\.pinned).map(\.id))
        XCTAssertEqual(TabMenus.tabsAfter(first, in: model, strip: true), strip.dropFirst().filter { !pinned.contains($0) })
    }

    func testCloseTitles() {
        XCTAssertEqual(TabMenus.closeTitle(3, which: "other"), "Close 3 other tabs?")
        XCTAssertEqual(TabMenus.closeTitle(1, which: "other"), "Close the other tab?")
        XCTAssertEqual(TabMenus.closeTitle(2, which: "below"), "Close 2 tabs below?")
        XCTAssertEqual(TabMenus.closeTitle(1, which: "to the right"), "Close the tab to the right?")
    }

    // MARK: Actions

    func testMoveTakesAnyTab() throws {
        let model = sample()
        let group = try XCTUnwrap(model.groups(in: model.selectedProjectID).first { model.tabs(inGroup: $0.id).count > 1 })
        let members = model.tabs(inGroup: group.id).map(\.id)
        let second = members[1]
        if model.selectedTabID == second { model.selectTab(members[0]) }
        XCTAssertTrue(model.moveTab(second, by: -1))
        XCTAssertEqual(model.tabs(inGroup: group.id).first?.id, second)
        XCTAssertNotEqual(model.selectedTabID, second, "moving never opens it")
    }

    func testMovesByNameTakeAnOptionalTab() throws {
        XCTAssertEqual(try CoralAction(name: "tab.move.up"), .tabMoveUp(nil))
        XCTAssertEqual(try CoralAction(name: "tab.move.down", arguments: ["codex-1"]), .tabMoveDown("codex-1"))
    }

    func testClosingManyTabsIsThePersonsOwnClick() {
        for name in ["tab.close.others", "tab.close.after"] {
            XCTAssertThrowsError(try CoralAction(name: name, arguments: ["t"])) { error in
                XCTAssertEqual(error as? CoralAction.ParseError, .notByName(name))
            }
            XCTAssertEqual(CoralAction.Name(rawValue: name)?.fromViews, .never)
        }
    }
}
