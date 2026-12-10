import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// P4.2 step L12 (`docs/36` §10.14, Figma L12.1 to L12.4): a block that holds one agent's or one Terminal's tab apart
/// from the open one, in herdr's words. The file is read and written as herdr says it; a block is held to its least
/// room; one tab shows in one place (the canvas keeps it until Show here moves it); the commands that pick the agent
/// are named and reach only agents of the list on screen.
@MainActor
final class LayoutHeldTests: XCTestCase {
    private func layout(_ root: String) throws -> CoralLayout {
        try CoralLayout.load(Data("""
            { "name": "x", "api": 2, "root": \(root),
              "sidebar": ["coral/tabs", "coral/projects"],
              "topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] } }
            """.utf8))
    }

    /// Coral's window with `blocks` beside the canvas.
    private func window(canvas: String = #""coral/canvas""#, _ blocks: String) -> String {
        #"{ "type": "column", "children": [ { "type": "block", "content": "coral/topbar" }, { "type": "row", "children": [ { "type": "block", "content": "coral/sidebar" }, { "id": "main", "type": "block", "content": \#(canvas) }, \#(blocks) ] } ] }"#
    }

    private func why(_ root: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        do {
            _ = try layout(root)
            XCTFail("it loaded", file: file, line: line)
            return ""
        } catch {
            return (error as? CoralLayout.LoadError)?.words ?? "\(error)"
        }
    }

    private let agent = #"{ "id": "agent", "type": "block", "size": { "px": 360 }, "content": { "agent": "focused" } }"#
    private let size = CGSize(width: 1440, height: 900)
    private let measures = LayoutFrames.Measures(gap: WorkspaceView.gap, bar: TopBar.height, tabBar: 0, statusBar: 0,
                                                 sidebar: Sidebar.width, inspector: 0)

    // MARK: The file

    /// herdr's three words, as the gallery says them: read, and written back the same way.
    func testHerdrsWordsAreRead() throws {
        let loaded = try layout(window(canvas: #"{ "tab": "active", "pane": { "gap": 6, "lone": true } }"#,
                                       agent + #", { "id": "watch", "type": "block", "size": { "px": 300 }, "content": { "terminal": "bench --watch" } }"#))
        XCTAssertEqual(loaded.root.blocks.filter(\.holdsTab), [.agent, .terminal("bench --watch")])
        // `{ "tab": "active" }` is the canvas, and its `pane` the block's own.
        XCTAssertTrue(loaded.root.blocks.contains(.canvas))
        XCTAssertEqual(loaded.paneFrame?.gap, 6)
        XCTAssertEqual(try CoralLayout.load(JSONEncoder().encode(loaded)), loaded)
        let text = loaded.root.fileText(indent: "")
        XCTAssertTrue(text.contains(#""content": { "agent": "focused" }"#), text)
        XCTAssertTrue(text.contains(#""content": { "terminal": "bench --watch" }"#), text)
        // `"none"` holds nothing, as herdr's lazygit layout says it.
        XCTAssertEqual(try layout(window(#"{ "type": "block", "content": { "terminal": "none" } }"#)).root.blocks.last, .terminal("none"))
    }

    func testABlockSaysWhatItHoldsOnce() {
        let unread = "not a layout this Coral reads: "
        func node(_ content: String) -> String { why(window(#"{ "type": "block", "content": \#(content) }"#)) }
        XCTAssertEqual(node(#"{ "agent": "first" }"#), unread + "agent is \"focused\": the agent picked in a list, else the open tab's, else the first")
        XCTAssertEqual(node(#"{ "terminal": "" }"#), unread + "terminal is a tab's title, 1 to 120 characters, or \"none\"")
        XCTAssertEqual(node(#"{ "terminal": 7 }"#), unread + "terminal is a tab's title in quotes, or \"none\"")
        XCTAssertEqual(node(#"{ "terminal": "bench‮" }"#), unread + "terminal is a tab's title as it shows: no control or format characters")
        XCTAssertEqual(node(#"{ "agent": "focused", "mod": "x" }"#), unread + "a block holds one thing: \"mod\" or \"agent\"")
        XCTAssertEqual(node(#"{ "agent": "focused", "props": {} }"#), unread + "props is a mod's: what this place of it is for")
        XCTAssertEqual(node(#"{ "agent": "focused", "pane": {} }"#),
                       unread + "pane frames the open tab's sides: only { \"tab\": \"active\" } says it in its content")
        XCTAssertEqual(node(#"{ "props": {} }"#), unread + "content says what the block holds: mod, agent, terminal or tab")
        // The open tab's block may be said twice, whichever words say it (P8.11): the tab shows in the first on screen.
        XCTAssertNoThrow(try layout(window(#"{ "type": "block", "content": { "tab": "active" } }"#)))
        // Tree only: a list of columns has no place for one.
        XCTAssertFalse(LayoutElement.agent.slots.contains(.columns))
    }

    /// herdr's cockpit has an agent block in two faces of a stack: the same words may be in several places.
    func testABlockMayBeInSeveralPlaces() throws {
        let stack = #"{ "id": "view", "type": "stack", "active": "a", "children": [ { "id": "a", "type": "block", "content": { "agent": "focused" } }, { "id": "b", "type": "block", "content": { "agent": "focused" } } ] }"#
        let loaded = try layout(window(stack))
        // Only the stack's face shows, so only it has a frame; a hidden block has none.
        XCTAssertEqual(LayoutFrames(loaded.root, size: size, measures: measures).holders.map(\.key), ["a"])
        let hidden = try layout(window(#"{ "type": "block", "hidden": true, "content": { "agent": "focused" } }"#))
        XCTAssertTrue(LayoutFrames(hidden.root, size: size, measures: measures).holders.isEmpty)
    }

    // MARK: Room

    func testABlockHasItsOwnFrameAndItsLeast() throws {
        let frames = LayoutFrames(try layout(window(agent)).root, size: size, measures: measures)
        let holder = try XCTUnwrap(frames.holders.first)
        XCTAssertEqual(holder.element, .agent)
        XCTAssertEqual(holder.frame.width, 360, accuracy: 0.5)
        XCTAssertFalse(holder.frame.intersects(try XCTUnwrap(frames[.canvas])))
        // Narrower than its name row and a few lines: the window can't show it.
        let narrow = try layout(window(#"{ "type": "block", "size": { "px": 120 }, "content": { "agent": "focused" } }"#))
        XCTAssertTrue(LayoutRoom.problem(narrow)?.contains("the agent block gets") == true, LayoutRoom.problem(narrow) ?? "")
        XCTAssertNil(LayoutRoom.problem(try layout(window(agent))))
    }

    #if DEBUG
    /// The samples the captures use are layouts the window draws, in its smallest size too.
    func testTheSamplesAreOnesTheWindowDraws() throws {
        for name in ["agents", "terminal-block"] {
            let layout = try CoralLayout.debug(name)
            XCTAssertNil(LayoutRoom.problem(layout), name)
            XCTAssertEqual(try CoralLayout.load(Data(layout.fileText.utf8)), layout, name)
        }
    }
    #endif

    // MARK: Who holds what

    private let tabs: [BlockHolding.Candidate] = [
        .init(id: "claude", isAgent: true, title: "Search p95"),
        .init(id: "codex", isAgent: true, title: "Latency badge"),
        .init(id: "bench", isAgent: false, title: "bench --watch"),
        .init(id: "bench2", isAgent: false, title: "bench --watch"),
    ]

    private func solve(_ holders: [(String, LayoutElement)], canvas: [String] = ["claude"], pick: String? = nil,
                       moved: String? = nil) -> BlockHolding {
        BlockHolding.solve(holders: holders.map { (key: $0.0, element: $0.1) }, tabs: tabs, canvas: canvas,
                           open: canvas.first, pick: pick, moved: moved)
    }

    /// herdr's order: the agent picked, else the open tab's, else the first.
    func testTheAgentIsThePickedOneElseTheOpenOneElseTheFirst() {
        XCTAssertEqual(solve([("a", .agent)], pick: "codex").shows["a"], .tab("codex"))
        XCTAssertEqual(solve([("a", .agent)], canvas: ["bench"]).shows["a"], .tab("claude"))
        XCTAssertEqual(solve([("a", .agent)], canvas: ["codex"], pick: "gone").shows["a"], .onCanvas("codex", movable: true))
        // A Terminal is never an agent block's.
        XCTAssertEqual(solve([("a", .agent)], canvas: [], pick: "bench").shows["a"], .tab("claude"))
        let none = BlockHolding.solve(holders: [("a", .agent)], tabs: [tabs[2]], canvas: [], open: nil, pick: nil, moved: nil)
        XCTAssertEqual(none.shows["a"], BlockHolding.Shows.nothing)
    }

    /// One tab, one place (decided 2026-11-14): the canvas keeps it until Show here moves it.
    func testTheCanvasKeepsItsTabUntilShowHere() {
        let kept = solve([("a", .agent)])
        XCTAssertEqual(kept.shows["a"], .onCanvas("claude", movable: true))
        XCTAssertNil(kept.lent)
        XCTAssertTrue(kept.heldTabs.isEmpty)
        let moved = solve([("a", .agent)], moved: "claude")
        XCTAssertEqual(moved.shows["a"], .tab("claude"))
        XCTAssertEqual(moved.lent, "claude")
        XCTAssertEqual(moved.block(holding: "claude"), "a")
        // A side of a pair stays with its pair.
        let paired = solve([("a", .agent)], canvas: ["claude", "bench"], moved: "claude")
        XCTAssertEqual(paired.shows["a"], .onCanvas("claude", movable: false))
        XCTAssertNil(paired.lent)
    }

    /// A second agent block would be a second copy: it holds nothing. Terminals by title, the first of two, each
    /// once; `"none"` and a title nobody has hold nothing.
    func testEachTabIsHeldOnce() {
        let two = solve([("a", .agent), ("b", .agent)], canvas: [], pick: "codex")
        XCTAssertEqual(two.shows["a"], .tab("codex"))
        XCTAssertEqual(two.shows["b"], BlockHolding.Shows.nothing)
        let terms = solve([("t1", .terminal("bench --watch")), ("t2", .terminal("bench --watch")), ("t3", .terminal("bench --watch")),
                           ("n", .terminal("none")), ("x", .terminal("logs"))])
        XCTAssertEqual(terms.shows["t1"], .tab("bench"))
        XCTAssertEqual(terms.shows["t2"], .tab("bench2"))
        XCTAssertEqual(terms.shows["t3"], BlockHolding.Shows.nothing)
        XCTAssertEqual(terms.shows["n"], BlockHolding.Shows.nothing)
        XCTAssertEqual(terms.shows["x"], BlockHolding.Shows.nothing)
        XCTAssertEqual(terms.heldTabs, ["bench", "bench2"])
    }

    /// Found by the security review: a block that can't draw the whole card says so instead, in width or height,
    /// and a block's name row stays clear of the window buttons as Coral's pieces do.
    func testABlockTooSmallForACardAndTheWindowButtons() throws {
        XCTAssertTrue(HeldTab.drawsCard(CGSize(width: 320, height: 360)))
        XCTAssertFalse(HeldTab.drawsCard(CGSize(width: 360, height: 160)))
        XCTAssertFalse(HeldTab.drawsCard(CGSize(width: 300, height: 700)))
        let corner = try layout(#"{ "type": "row", "padding": 0, "children": [ { "type": "column", "size": { "px": 360 }, "children": [ { "type": "block", "padding": 0, "content": { "agent": "focused" } } ] }, { "type": "column", "children": [ { "type": "block", "content": "coral/topbar" }, { "type": "row", "children": [ { "type": "block", "content": "coral/sidebar" }, { "type": "block", "content": "coral/canvas" } ] } ] } ] }"#)
        XCTAssertTrue(LayoutRoom.problem(corner)?.contains("the agent block is under the window buttons") == true, LayoutRoom.problem(corner) ?? "")
    }

    /// A Show here belongs to the pick it was made for: another pick ends it, so the open tab never moves later
    /// without a click.
    func testAnotherPickEndsShowHere() {
        let ui = WorkspaceUI(defaults: UserDefaults(suiteName: "LayoutHeldTests-\(UUID().uuidString)")!)
        ui.moveIntoBlock("a", agent: true)
        XCTAssertEqual(ui.movedToBlock, "a")
        ui.pickAgent("a")
        XCTAssertEqual(ui.movedToBlock, "a")
        ui.pickAgent("b")
        XCTAssertNil(ui.movedToBlock)
    }

    // MARK: Commands

    func testTheCommandsThatPickTheAgent() throws {
        XCTAssertEqual(try CoralAction(name: "agent.focus", arguments: ["t1"]), .agentFocus("t1"))
        XCTAssertEqual(try CoralAction(name: "agent.next"), .agentNext)
        XCTAssertEqual(try CoralAction(name: "agent.previous"), .agentPrevious)
        XCTAssertThrowsError(try CoralAction(name: "agent.focus"))
        // A layout's list runs them; ⌘K doesn't list them.
        for name in [CoralAction.Name.agentFocus, .agentNext, .agentPrevious] {
            XCTAssertTrue(name.byName)
            XCTAssertNil(CommandList.entry(for: name))
        }
    }

    /// `agent.next` and `agent.previous` go round the list's agents from the one the block shows.
    func testNextAndPreviousGoRoundTheAgents() {
        let ui = WorkspaceUI(defaults: UserDefaults(suiteName: "LayoutHeldTests-\(UUID().uuidString)")!)
        func tab(_ id: String, agent: Bool) -> TabItem {
            TabItem(id: id, projectID: "p", groupID: nil, title: id, kind: agent ? .claudeCode : .shell, agentName: id,
                    model: nil, branch: "", status: .idle, detail: "", last: "", next: nil, lastSeen: "now")
        }
        let list = [tab("a", agent: true), tab("t", agent: false), tab("b", agent: true), tab("c", agent: true)]
        XCTAssertTrue(ui.pickAgent(step: 1, in: list))
        XCTAssertEqual(ui.agentPick, "a")
        // Two quick steps are two, from the last pick, before any redraw.
        XCTAssertTrue(ui.pickAgent(step: 1, in: list))
        XCTAssertTrue(ui.pickAgent(step: 1, in: list))
        XCTAssertEqual(ui.agentPick, "c")
        // With no pick, from what the block showed when last drawn.
        ui.agentPick = nil
        ui.blockHolding = BlockHolding.solve(holders: [(key: "k", element: .agent)], tabs: list.map(BlockHolding.Candidate.init),
                                             canvas: [], open: nil, pick: "c", moved: nil)
        XCTAssertTrue(ui.pickAgent(step: 1, in: list))
        XCTAssertEqual(ui.agentPick, "a")
        XCTAssertTrue(ui.pickAgent(step: -1, in: list))
        XCTAssertEqual(ui.agentPick, "c")
        XCTAssertFalse(ui.pickAgent(step: 1, in: [tab("t", agent: false)]))
    }
}
