import CoralKit
import XCTest
@testable import CoralTerminal

/// P8.11, decided 2026-11-24: herdr has no smallest window and takes the open tab's block anywhere. A layout that
/// doesn't fit Coral's smallest window sets its own floor (refused only past the screen's size), and the open tab's
/// block may be there several times, in a stack's other face or hidden: needs you stays on screen and picking a tab
/// brings the block back.
@MainActor
final class LayoutFloorTests: XCTestCase {
    private let measures = LayoutFrames.Measures(gap: WorkspaceView.gap, bar: TopBar.height, tabBar: 0, statusBar: 0,
                                                 sidebar: Sidebar.width, inspector: 0)

    /// Coral's strip of needs you, search and the tab strip over `body`, as a herdr layout is given it.
    private func layout(_ body: String) throws -> CoralLayout {
        try CoralLayout.load(Data(#"""
        { "name": "f", "api": 2, "root": { "id": "root", "type": "column", "titlebar": "system", "children": [
          { "id": "strip", "type": "row", "size": { "px": 28 }, "children": [
            { "type": "block", "content": "coral/tab-strip" },
            { "type": "block", "size": { "px": 200 }, "content": "coral/search" },
            { "type": "block", "size": { "px": 64 }, "content": "coral/needs-you" } ] },
          \#(body) ] } }
        """#.utf8))
    }

    // MARK: The floor

    func testALayoutTooWideForTheSmallestWindowSetsItsOwnFloor() throws {
        // A side of 760 points leaves the open tab less than it needs at 1000 wide.
        let wide = try layout(#"""
        { "id": "body", "type": "row", "children": [
          { "id": "side", "type": "block", "size": { "px": 760 }, "content": { "mod": "files" } },
          { "id": "main", "type": "block", "content": "coral/canvas" } ] }
        """#)
        XCTAssertNotNil(LayoutRoom.problem(wide), "Coral's own rule at 1000 × 600 is unchanged")
        let floor = try XCTUnwrap(LayoutRoom.floor(wide, screen: CGSize(width: 1512, height: 944)))
        XCTAssertGreaterThan(floor.width, LayoutRoom.smallest.width)
        XCTAssertEqual(floor.height, LayoutRoom.smallest.height)
        XCTAssertNil(LayoutRoom.problem(wide, least: floor), "it is shown whole at its floor")
        XCTAssertNotNil(LayoutRoom.problem(wide, least: CGSize(width: floor.width - 1, height: floor.height)), "and not a point less")
        XCTAssertNil(LayoutRoom.refusal(wide, screen: CGSize(width: 1512, height: 944)))

        // A screen too small for it: refused, with the reason at the screen's size.
        let words = try XCTUnwrap(LayoutRoom.refusal(wide, screen: CGSize(width: 1040, height: 700)))
        XCTAssertTrue(words.hasPrefix("in a window as large as the screen (1040 × 700) "), words)
        XCTAssertEqual(LayoutRoom.floor(try layout(#"{ "id": "main", "type": "block", "content": "coral/canvas" }"#), screen: .zero),
                       LayoutRoom.smallest, "one that fits Coral's smallest window keeps it")
    }

    func testWhatNoWindowCanShowIsStillRefused() throws {
        // Two blocks over each other is so at every size.
        let crossed = try layout(#"""
        { "id": "body", "type": "row", "children": [
          { "id": "side", "type": "block", "size": { "px": 6000 }, "content": { "mod": "files" } },
          { "id": "main", "type": "block", "content": "coral/canvas" } ] }
        """#)
        XCTAssertNil(LayoutRoom.floor(crossed, screen: LayoutRoom.large))
        XCTAssertNotNil(LayoutRoom.refusal(crossed, screen: LayoutRoom.large))
    }

    /// The floor as the window keeps it: on its own screen, then on a smaller one, then back.
    func testAFloorFollowsTheWindowsScreen() {
        let floor = CGSize(width: 1400, height: 700)
        XCTAssertEqual(LayoutRoom.held(floor, to: CGSize(width: 2560, height: 1415)), floor)
        XCTAssertEqual(LayoutRoom.held(floor, to: CGSize(width: 1280, height: 680)), CGSize(width: 1280, height: 680), "no more than its screen")
        XCTAssertEqual(LayoutRoom.held(floor, to: CGSize(width: 800, height: 500)), LayoutRoom.smallest, "never under Coral's own")
        XCTAssertEqual(LayoutRoom.held(floor, to: nil), floor)

        let content = CGRect(x: 100, y: 300, width: 1000, height: 600)
        XCTAssertEqual(LayoutRoom.grown(content, to: floor), CGRect(x: 100, y: 200, width: 1400, height: 700), "from its top-left corner")
        XCTAssertEqual(LayoutRoom.grown(content, to: CGSize(width: 900, height: 500)), content, "a larger window keeps its size")
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        XCTAssertEqual(LayoutRoom.kept(CGRect(x: 300, y: -50, width: 1400, height: 700), on: screen), CGRect(x: 40, y: 0, width: 1400, height: 700))
        XCTAssertEqual(LayoutRoom.kept(CGRect(x: 10, y: 10, width: 1400, height: 700), on: screen), CGRect(x: 10, y: 10, width: 1400, height: 700))
        XCTAssertEqual(LayoutRoom.kept(CGRect(x: 10, y: 10, width: 1600, height: 1000), on: screen).origin, .zero, "larger than its screen")
        let second = CGRect(x: -1920, y: 200, width: 1920, height: 1055)
        XCTAssertEqual(LayoutRoom.kept(CGRect(x: -200, y: 300, width: 1400, height: 700), on: second).maxX, 0, "a screen to the left")
    }

    // MARK: The open tab's block

    func testTheOpenTabShowsInTheFirstBlockOnScreen() throws {
        let twice = try layout(#"""
        { "id": "body", "type": "row", "children": [
          { "id": "one", "type": "block", "content": "coral/canvas", "pane": { "gap": 6 } },
          { "id": "two", "type": "block", "content": { "tab": "active", "pane": { "gap": 12 } } } ] }
        """#)
        let frames = LayoutFrames(twice.root, size: CGSize(width: 1320, height: 812), measures: measures)
        let canvas = try XCTUnwrap(frames[.canvas])
        XCTAssertEqual(frames.spareCanvases.count, 1)
        XCTAssertLessThan(canvas.minX, frames.spareCanvases[0].minX, "the first in reading order holds the tab")
        XCTAssertEqual(frames.canvasPane?.gap, 6, "framed as the block that shows says")
        XCTAssertNil(LayoutRoom.problem(twice))
    }

    func testTheOpenTabsBlockMayBeInAnotherFaceOrHiddenAndComesBack() throws {
        // herdr-t3's arrangement: a stack whose face that shows is a mod, the open tab in the other face.
        let faced = try layout(#"""
        { "id": "view", "type": "stack", "active": "chat", "children": [
          { "id": "chat", "type": "block", "content": { "mod": "chat" } },
          { "id": "work", "type": "column", "children": [
            { "id": "main", "type": "block", "hidden": true, "content": "coral/canvas" } ] } ] }
        """#)
        let frames = LayoutFrames(faced.root, size: CGSize(width: 1320, height: 812), measures: measures)
        XCTAssertNil(frames[.canvas], "no block of the open tab on screen")
        XCTAssertNil(LayoutRoom.problem(faced), "needs you, search and the tab strip are on screen")
        XCTAssertEqual(faced.root.canvasReveal, [.select(stack: "view", child: "work"), .show("main")])

        var clicks = LayoutClicks()
        for change in try XCTUnwrap(faced.root.canvasReveal) { try clicks.record(change, over: faced) }
        let back = clicks.applied(to: faced)
        XCTAssertNotNil(LayoutFrames(back.root, size: CGSize(width: 1320, height: 812), measures: measures)[.canvas])
        XCTAssertEqual(back.root.canvasReveal, [], "on screen: nothing to change")

        // A face with no id can't be turned to by a command: such a layout can't bring the tab back, and is refused.
        let nameless = try layout(#"""
        { "id": "view", "type": "stack", "children": [
          { "type": "block", "content": { "mod": "chat" } },
          { "type": "block", "content": "coral/canvas" } ] }
        """#)
        XCTAssertNil(nameless.root.canvasReveal)
        XCTAssertEqual(LayoutRoom.problem(nameless), "coral/canvas can't be brought back on screen: give each hidden node and stack face on the way to it an id")
        XCTAssertNotNil(LayoutRoom.refusal(nameless, screen: LayoutRoom.large))
    }

    func testWhatBringingTheTabBackShowsIsHeldToTheRules() throws {
        // Hidden in a column 100 points wide: shown, it would be too narrow to read a prompt in.
        let narrow = try layout(#"""
        { "id": "body", "type": "row", "children": [
          { "id": "side", "type": "block", "content": { "mod": "files" } },
          { "id": "slot", "type": "column", "size": { "px": 100 }, "hidden": true, "children": [
            { "id": "main", "type": "block", "content": "coral/canvas" } ] } ] }
        """#)
        let words = try XCTUnwrap(LayoutRoom.problem(narrow))
        XCTAssertTrue(words.contains("coral/canvas gets 100 × "), words)
        XCTAssertNil(LayoutRoom.floor(narrow, screen: LayoutRoom.large), "no window is wide enough for it")
    }

    func testOnlyThePersonTurnsTheOpenTabAway() throws {
        // A mod's command may not take the open tab off screen (it could show a face drawn as a terminal).
        let faced = try layout(#"""
        { "id": "view", "type": "stack", "active": "work", "children": [
          { "id": "chat", "type": "block", "content": { "mod": "chat" } },
          { "id": "work", "type": "block", "content": "coral/canvas" } ] }
        """#)
        let suite = "LayoutFloorTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let ui = WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), layout: faced)
        ui.partsAvailable = { true }
        XCTAssertEqual(ui.layoutProblem([.select(stack: "view", child: "chat")]), "the open tab stays on screen: only you turn it away")
        XCTAssertTrue(ui.changeLayout(.select(stack: "view", child: "chat")), "the person's own click or Coral's command may")
        XCTAssertFalse(ui.layout.root.showsCanvas)
        XCTAssertNil(ui.layoutProblem([.select(stack: "view", child: "work")]), "and a mod may bring it back")
    }

    /// A tab picked, picked again, made, or come back to says so, for the window to bring its block on screen.
    func testPickingATabSaysSo() throws {
        let model = WorkspaceModel(source: SampleWorkspace())
        var said: [String] = []
        model.tabChosen = { said.append($0) }
        let project = model.selectedProjectID
        let tabs = model.tabs.filter { $0.projectID == project }.map(\.id)
        let open = try XCTUnwrap(model.selectedTab?.id)
        let other = try XCTUnwrap(tabs.first { $0 != open })
        model.selectTab(other)
        XCTAssertEqual(said, [other])
        model.selectTab(other)
        XCTAssertEqual(said, [other, other], "picked again")
        XCTAssertTrue(model.goBack())
        XCTAssertEqual(said.last, open, "Back")
        XCTAssertTrue(model.goForward())
        XCTAssertEqual(said.last, other, "Forward")
        let count = said.count
        let made = model.openLaunchedTab(title: "New", kind: .shell, modelName: nil, branch: "main", in: project, group: nil, after: nil)
        XCTAssertEqual(said.count, count + 1, "a new tab")
        XCTAssertEqual(said.last, made)
    }

    /// The window's answer: the block's face turned to and the block shown, as one change; nothing while the layout
    /// already shows it, or while the list of layouts is previewed.
    func testTheWindowBringsTheOpenTabBack() throws {
        let faced = try layout(#"""
        { "id": "view", "type": "stack", "active": "chat", "children": [
          { "id": "chat", "type": "block", "content": { "mod": "chat" } },
          { "id": "work", "type": "block", "content": "coral/canvas" } ] }
        """#)
        let suite = "LayoutFloorTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let ui = WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), layout: faced)
        ui.partsAvailable = { true }
        ui.revealCanvas()
        XCTAssertFalse(ui.layout.root.showsCanvas, "no frames yet: nothing shows")
        func frames() -> LayoutFrames { LayoutFrames(ui.layout.root, size: CGSize(width: 1320, height: 812), measures: measures) }
        ui.shownFrames = frames()
        ui.revealCanvas()
        XCTAssertTrue(ui.layout.root.showsCanvas)
        ui.shownFrames = frames()
        let shown = ui.layout
        ui.revealCanvas()
        XCTAssertEqual(ui.layout, shown, "already on screen")
    }

    func testASystemStripAndCoralsOwnBarGoTogether() throws {
        let barred = try CoralLayout.load(Data(#"""
        { "name": "s", "api": 2, "topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] }, "tabbar": ["coral/tab-strip"],
          "root": { "id": "root", "type": "column", "titlebar": "system", "children": [
          { "type": "block", "content": "coral/topbar" }, { "type": "block", "content": "coral/tabbar" },
          { "type": "block", "content": "coral/canvas" } ] } }
        """#.utf8))
        XCTAssertNil(LayoutRoom.problem(barred))
    }
}
