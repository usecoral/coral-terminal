import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// Put away (Figma PA1 to PA5, herdr's `tab.settle` and `tab.unsettle`): a tab leaves the list on this window and keeps
/// running; the lists fold it at their foot, the steps skip it, and opening it or its agent needing you brings it back.
/// The sample workspace's core-api: Search speed (claude-1 needs you, codex-1 working, bench), Release 2.0 (claude-2,
/// codex-4), api · main (codex-2).
@MainActor
final class PutAwayTests: XCTestCase {
    private func sample() -> WorkspaceModel {
        let m = WorkspaceModel(source: SampleWorkspace())
        m.selectProject("core-api")
        m.selectTab("claude-1")
        return m
    }

    // MARK: The model

    func testAPutAwayTabLeavesTheListAndKeepsRunning() {
        let m = sample()
        XCTAssertTrue(m.putAway("codex-1"))
        XCTAssertFalse(m.putAway("codex-1"), "once")
        XCTAssertTrue(m.isPutAway("codex-1"))
        XCTAssertNotNil(m.putAwayAt("codex-1"))
        XCTAssertTrue(m.tabs.contains { $0.id == "codex-1" }, "still a tab: nothing stops")
        XCTAssertEqual(m.tabs.first { $0.id == "codex-1" }?.status, .working)
        XCTAssertFalse(m.visibleTabOrder().contains("codex-1"))
        XCTAssertFalse(m.scopeTabs().contains { $0.id == "codex-1" })
        XCTAssertEqual(m.putAway(in: "core-api").map(\.id), ["codex-1"])
        XCTAssertTrue(m.sidebarOrder("core-api").contains { $0.id == "codex-1" }, "its place in the list is kept")
        XCTAssertTrue(m.bringBack("codex-1"))
        XCTAssertFalse(m.bringBack("codex-1"))
        XCTAssertTrue(m.visibleTabOrder().contains("codex-1"))
    }

    /// The open tab hands the canvas to its neighbor in the list, as a close does.
    func testPuttingAwayTheOpenTabOpensItsNeighbor() {
        let m = sample()
        m.selectTab("codex-1")
        XCTAssertTrue(m.putAway("codex-1"))
        XCTAssertEqual(m.selectedTabID, "bench")
    }

    /// herdr: showing a put-away tab brings it back.
    func testOpeningItBringsItBack() {
        let m = sample()
        m.putAway("codex-1")
        m.selectTab("codex-1")
        XCTAssertFalse(m.isPutAway("codex-1"))
        XCTAssertEqual(m.selectedTabID, "codex-1")
    }

    /// PA4: Needs you brings it back with a toast; a finish leaves it put away.
    func testNeedsYouBringsItBackAndDoneDoesNot() {
        let m = sample()
        m.putAway("codex-1")
        m.setStatus(.done, of: "codex-1")
        XCTAssertTrue(m.isPutAway("codex-1"))
        m.setStatus(.needsYou, of: "codex-1")
        XCTAssertFalse(m.isPutAway("codex-1"))
        XCTAssertEqual(m.toast?.text, "Latency badge in README needs you, back in the list")
        XCTAssertEqual(m.selectedTabID, "claude-1", "back in the list, not opened")
    }

    /// ⌃Tab's order and the moves skip put-away tabs (herdr's next, prev and `tab.move {by}`).
    func testStepsAndMovesSkipPutAwayTabs() throws {
        let m = sample()
        m.putAway("codex-1")
        m.selectAdjacentTab(1)
        XCTAssertEqual(m.selectedTabID, "bench")
        XCTAssertTrue(m.moveTab("bench", by: -1))
        XCTAssertEqual(m.shown(m.tabs(inGroup: "search-speed")).map(\.id), ["bench", "claude-1"])
        XCTAssertEqual(m.tabs(inGroup: "search-speed").map(\.id), ["bench", "claude-1", "codex-1"])
        let bench = try XCTUnwrap(m.tabs.first { $0.id == "bench" })
        XCTAssertFalse(CommandList.canMove(bench, by: -1, in: m), "first of the list that shows")
    }

    /// One ⌘Z brings it back, with the toast's Undo.
    func testUndoBringsItBack() {
        let m = sample()
        XCTAssertTrue(m.putAway("codex-1", announce: .canvas))
        XCTAssertEqual(m.toast?.text, "Latency badge in README put away")
        XCTAssertEqual(m.toast?.action, "Undo")
        XCTAssertTrue(m.toast?.undoesMove == true)
        XCTAssertFalse(m.toast?.plain == true, "it names a tab: Coral's own notice, never a layout mod's")
        XCTAssertTrue(m.canUndoMove(in: "core-api"))
        XCTAssertTrue(m.undoMove())
        XCTAssertFalse(m.isPutAway("codex-1"))
    }

    /// A pair shows as one, so it goes away and comes back as one.
    func testAPairGoesAwayWhole() {
        let m = sample()
        XCTAssertTrue(m.pair("codex-1", with: "bench"))
        m.selectTab("claude-1")
        XCTAssertTrue(m.putAway("bench", announce: .canvas))
        XCTAssertTrue(m.isPutAway("codex-1"))
        XCTAssertEqual(m.toast?.text, "2 tabs put away")
        XCTAssertTrue(m.bringBack("codex-1"))
        XCTAssertFalse(m.isPutAway("bench"))
    }

    /// A group whose every tab is put away leaves the strip; closing a tab or loading another workspace forgets it.
    func testTheStripAndForgetting() {
        let m = sample()
        m.putAway("codex-2")
        XCTAssertFalse(TabStrip.items(project: "core-api", model: m).contains { $0.id == "group-api-main" })
        XCTAssertFalse(TabStrip.items(project: "core-api", model: m).contains { $0.tabID == "codex-2" })
        m.closeTab("codex-2")
        XCTAssertFalse(m.isPutAway("codex-2"))
        m.putAway("codex-1")
        m.togglePutAwayFold("core-api")
        m.reload(from: SampleWorkspace())
        XCTAssertFalse(m.isPutAway("codex-1"), "per window, never saved")
        XCTAssertFalse(m.isPutAwayFoldOpen("core-api"))
    }

    /// All by state and as one list keep one fold for every project's put-away tabs.
    func testAllListsFoldEveryProject() {
        let m = sample()
        m.putAway("codex-1")
        m.putAway("codex-3")
        XCTAssertEqual(Set(m.putAwayEverywhere().map(\.id)), ["codex-1", "codex-3"])
        m.showAll()
        m.setAllSort(.list)
        XCTAssertFalse(m.visibleTabOrder().contains("codex-3"))
        XCTAssertTrue(m.bringAllBack())
        XCTAssertTrue(m.putAwayEverywhere().isEmpty)
    }

    // MARK: The review round

    /// A tab whose agent needs you is never put away, by anyone (security review): it would wait unseen.
    func testATabThatNeedsYouIsNeverPutAway() {
        let m = sample()
        m.selectTab("codex-1")
        XCTAssertFalse(m.putAway("claude-1", announce: .canvas))
        XCTAssertFalse(m.isPutAway("claude-1"))
        XCTAssertEqual(m.toast?.text, "Search p95 under 200 ms needs you. Answer it first.")
        XCTAssertFalse(CoralActions(model: m).perform(.tabSettle("claude-1")))
    }

    /// ⌘Z brings back only what its own step put away, and never hides a tab that came back (code review).
    func testUndoNeverHidesATabThatCameBack() {
        let m = sample()
        m.putAway("codex-1")
        m.putAway("bench")
        m.setStatus(.needsYou, of: "codex-1")
        XCTAssertFalse(m.isPutAway("codex-1"))
        XCTAssertTrue(m.undoMove(), "the step that put bench away")
        XCTAssertFalse(m.isPutAway("bench"))
        XCTAssertFalse(m.isPutAway("codex-1"), "still back: it needs you")
        XCTAssertTrue(m.undoMove())
        XCTAssertFalse(m.isPutAway("codex-1"))
    }

    /// Closing a tab in All never opens, and so never brings back, a put-away tab of its project (code review).
    func testAClosedTabsNeighborIsNeverAPutAwayTab() {
        let m = sample()
        m.putAway("codex-2")
        m.showAll()
        m.toggleSection("core-api")
        m.selectTab("claude-2")
        m.closeTab("claude-2")
        XCTAssertTrue(m.isPutAway("codex-2"), "opening it would have brought it back")
        XCTAssertNotEqual(m.selectedTabID, "codex-2")
    }

    /// A view puts away only a tab of its own project, as it peeks (security review).
    func testAViewPutsAwayOnlyItsOwnProjectsTab() throws {
        let window = try TestModWindow("w1")
        let windows: [any ModActionWindow] = [window]
        ModWindowActions.windows = { windows }
        ModWindowActions.resetRates()
        ModWindowActions.stillMay = { _ in nil }
        var logged: [String] = []
        ModWindowActions.log = { _, line in logged.append(line) }
        defer {
            ModWindowActions.stillMay = ModWindowActions.liveStillMay
            ModWindowActions.windows = { WorkspaceWindowController.all }
            ModWindowActions.log = { _, _ in }
        }
        let manifest = try PartManifest.read(Data(#"{ "id": "board", "name": "B", "kind": "mod", "version": "1.0.0", "api": 1 }"#.utf8))
        func run(_ tab: String) {
            ModWindowActions.run(PartAction("tab.settle", args: ["tab": .string(tab)]),
                                 context: ModEffectContext(mod: "board", copy: "board", event: "go", activation: ModActivationGrant(.press),
                                                           project: "core-api", window: AnyHashable("w1"), manifest: manifest, stale: false,
                                                           answer: { _, _ in false }))
        }
        run("codex-3")
        XCTAssertFalse(window.model.isPutAway("codex-3"), "web-app's")
        XCTAssertTrue(logged.contains { $0.contains("only a tab of the view's own project") }, "\(logged)")
        run("codex-1")
        XCTAssertTrue(window.model.isPutAway("codex-1"))
    }

    // MARK: Actions, keys and mods

    func testTheNamesTiersAndKeys() throws {
        XCTAssertEqual(try CoralAction(name: "tab.settle"), .tabSettle(nil))
        XCTAssertEqual(try CoralAction(name: "tab.settle", arguments: ["codex-1"]), .tabSettle("codex-1"))
        XCTAssertEqual(try CoralAction(name: "tab.unsettle", arguments: ["codex-1"]), .tabUnsettle("codex-1"))
        XCTAssertThrowsError(try CoralAction(name: "tab.unsettle"), "a view names the tab it brings back")
        for name in [CoralAction.Name.tabSettle, .tabUnsettle] {
            XCTAssertEqual(name.fromViews, .free, name.rawValue)
            XCTAssertTrue(PartCheck.knownActions.contains(name.rawValue), name.rawValue)
            XCTAssertTrue(PartGuide.freeActions.map { String($0.split(separator: " ")[0]) }.contains(name.rawValue), name.rawValue)
            XCTAssertNotNil(CommandList.entry(for: name), name.rawValue)
        }
        XCTAssertTrue(CoralAction.Name.tabSettle.opensOrMoves, "the open tab's neighbor opens")
        XCTAssertFalse(CoralAction.Name.tabUnsettle.opensOrMoves)
        XCTAssertEqual(ShortcutCommand.putAwayTab.defaultCombo, .cmd("."))
        XCTAssertEqual(ShortcutCommand.putAwayTab.action, .tabSettle)
        XCTAssertNil(ShortcutMap.reserved[.cmd(".")])
        XCTAssertEqual(ShortcutMap.clash(.cmd("."), except: .closeTab, overrides: [:]), .command(.putAwayTab))
    }

    func testTheActionsRunOnTheModel() {
        let m = sample()
        m.selectTab("codex-1")
        let actions = CoralActions(model: m)
        XCTAssertTrue(actions.perform(.tabSettle(nil)), "the open tab")
        XCTAssertTrue(m.isPutAway("codex-1"))
        XCTAssertTrue(actions.perform(.tabSettle("bench")))
        XCTAssertTrue(actions.perform(.tabUnsettle("bench")))
        XCTAssertFalse(m.isPutAway("bench"))
        XCTAssertTrue(actions.perform(.tabUnsettle(nil)), "⌘K: every one of the list on screen")
        XCTAssertFalse(m.isPutAway("codex-1"))
        XCTAssertFalse(actions.perform(.tabUnsettle(nil)), "none left")
        XCTAssertFalse(actions.perform(.tabSettle("nope")))
    }

    /// A view reads `settled` and `settledAt` on each tab.
    func testAViewReadsSettled() throws {
        let m = sample()
        m.putAway("codex-1")
        let data = ModWorkspaceData()
        data.windows = { [.init(id: "w", model: m)] }
        data.sleep = { _ in }
        var manifest = try PartManifest.read(Data(#"{ "id": "board", "name": "B", "kind": "mod", "version": "1.0.0", "api": 1 }"#.utf8))
        manifest.powers.reads = ["workspace"]
        let copy = ModCopy(name: "board", mod: "board", block: nil, project: "core-api", window: nil,
                           read: ModData.Read(subscribes: ["ws": "workspace"]), manifest: manifest)
        guard case .array(let projects)? = data.values(copy)["ws"]?["projects"],
              let core = projects.first(where: { $0["id"] == .string("core-api") }),
              case .array(let tabs)? = core["tabs"] else { return XCTFail("tabs") }
        let codex = tabs.first { $0["id"] == .string("codex-1") }
        XCTAssertEqual(codex?["settled"], .bool(true))
        XCTAssertNotNil(codex?["settledAt"]?.string)
        let bench = tabs.first { $0["id"] == .string("bench") }
        XCTAssertEqual(bench?["settled"], .bool(false))
        XCTAssertEqual(bench?["settledAt"], .null)
    }
}
