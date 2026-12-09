import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// P4.2, the first step: the whole window as a tree (`api: 2`, `docs/36` §10.1). An `api: 1` file and an `api: 2`
/// file load into the same thing; the arrangements herdr's gallery uses load; what every layout must show is held
/// to being on screen always; a file can't nest or grow without end. The window still draws only the arrangement an
/// `api: 1` file means, and says so for any other.
@MainActor
final class LayoutTreeTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!

    override func setUpWithError() throws {
        var template = Array((NSTemporaryDirectory() + "tree.XXXXXX").utf8CString)
        root = URL(fileURLWithPath: try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) }))
            .appendingPathComponent("Coral Terminal", isDirectory: true)
        folder = ConfigFolder(url: root.appendingPathComponent("Parts", isDirectory: true))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    private func load(_ json: String) throws -> CoralLayout { try CoralLayout.load(Data(json.utf8)) }

    private func refusal(_ json: String, file: StaticString = #filePath, line: UInt = #line) -> CoralLayout.LoadError? {
        do {
            _ = try load(json)
            XCTFail("it loaded", file: file, line: line)
            return nil
        } catch {
            return error as? CoralLayout.LoadError
        }
    }

    private func why(_ json: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        refusal(json, file: file, line: line)?.words ?? ""
    }

    private static let lists = """
          "sidebar": ["coral/project-header", "coral/new-agent", "coral/overview", "coral/tabs", "coral/projects"],
          "topbar": { "leading": ["coral/sidebar-toggle"], "center": ["coral/search"],
                      "trailing": ["coral/pick", "coral/updates", "coral/usage", "coral/needs-you", "coral/servers", "coral/connections", "coral/inspector-toggle"] }
        """

    /// A tree with Coral's own sidebar and bar lists beside it.
    private func tree(_ root: String, lists: String = LayoutTreeTests.lists, more: String = "") -> String {
        "{ \"name\": \"mine\", \"api\": 2,\n  \"root\": \(root)" + (lists.isEmpty ? "" : ",\n" + lists) + more + " }"
    }

    /// Coral's own window, said as a tree.
    private static let coralRoot = """
        { "id": "root", "type": "column", "children": [
            { "id": "topbar", "type": "block", "content": "coral/topbar" },
            { "id": "tabbar", "type": "block", "content": "coral/tabbar" },
            { "id": "columns", "type": "row", "children": [
              { "type": "block", "content": "coral/sidebar" },
              { "type": "block", "content": "coral/canvas" },
              { "type": "block", "content": "coral/inspector" } ] },
            { "id": "statusbar", "type": "block", "content": "coral/statusbar" } ] }
        """

    /// Figma P5, Cockpit: the sidebar on the right, the strip under the canvas only.
    private static let cockpitRoot = """
        { "id": "root", "type": "column", "children": [
            { "id": "bar", "type": "block", "content": "coral/topbar" },
            { "id": "body", "type": "row", "children": [
              { "id": "work", "type": "column", "children": [
                { "id": "main", "type": "block", "content": "coral/canvas" },
                { "id": "status", "type": "block", "size": { "px": 28 }, "content": "coral/statusbar" } ] },
              { "id": "side", "type": "block", "size": { "px": 252 }, "min": 200, "max": 420, "content": "coral/sidebar" } ] } ] }
        """

    // MARK: One window, two ways to say it

    func testAnOldFileAndATreeLoadIntoTheSameWindow() throws {
        let tree = try load(tree(Self.coralRoot))
        XCTAssertEqual(tree.root, CoralLayout.coral.root, "api 2 says what api 1's columns mean")
        XCTAssertTrue(tree.isLists)
        XCTAssertEqual(tree.columns, [.sidebar, .canvas, .inspector])
        XCTAssertEqual(tree.sidebar, CoralLayout.coral.sidebar)
        XCTAssertEqual(tree.topbar, CoralLayout.coral.topbar)
        XCTAssertEqual(tree.api, 2)
        // Each is written back the way it was said.
        XCTAssertTrue(CoralLayout.coral.fileText.contains("\"api\": 1"))
        XCTAssertTrue(CoralLayout.coral.fileText.contains("\"columns\": ["))
        XCTAssertTrue(tree.fileText.contains("\"api\": 2"))
        XCTAssertFalse(tree.fileText.contains("\"columns\": ["))
        XCTAssertEqual(try load(tree.fileText), tree)
        XCTAssertEqual(try CoralLayout.load(JSONEncoder().encode(tree)), tree)
        for layout in CoralLayout.builtIn {
            XCTAssertEqual(try load(layout.fileText), layout, "Coral's own files still load as they were written")
            XCTAssertTrue(layout.isLists)
        }
    }

    func testAFileSaysColumnsOrRootNeverBoth() {
        let both = #"{ "name": "x", "api": 1, "columns": ["coral/canvas"], "root": { "type": "block", "content": "coral/canvas" }, "topbar": {} }"#
        XCTAssertEqual(why(both), "not a layout this Coral reads: \"root\" is not something a layout with api 1 says: "
            + "name, api, title, author, cloned_from, columns, sidebar, topbar, tabbar, statusbar, floating, pane, tab")
        XCTAssertTrue(why(tree(Self.coralRoot, more: #", "columns": ["coral/canvas"]"#)).contains("\"columns\" is not something a layout with api 2 says"))
        XCTAssertEqual(why(#"{ "name": "x", "api": 2, "topbar": {} }"#), "not a layout this Coral reads: no root")
        XCTAssertEqual(refusal(#"{ "name": "x", "api": 3, "root": {} }"#), .api(3))
        XCTAssertEqual(CoralLayout.LoadError.api(3).words, "api 3 is not one this Coral reads (1, 2)")
    }

    // MARK: Arrangements a list can't say

    func testCockpitPutsTheStripUnderTheCanvasOnly() throws {
        let layout = try load(tree(Self.cockpitRoot, more: #", "statusbar": [{ "mod": "cockpit-status" }]"#))
        XCTAssertFalse(layout.isLists)
        XCTAssertEqual(layout.columns, [.canvas, .sidebar], "the columns in the order they read")
        XCTAssertFalse(layout.sidebarLeads)
        XCTAssertEqual(layout.slot(of: "cockpit-status"), .statusbar)
        guard case .column(let rows) = layout.root.kind, case .row(let body) = rows[1].kind else { return XCTFail("shape") }
        XCTAssertEqual(body[1].size, .px(252))
        XCTAssertEqual(body[1].min, 200)
        XCTAssertEqual(body[1].max, 420)
        XCTAssertEqual(body[1].kind, .block(.sidebar))
        // It survives its own file, as Coral writes it and as an encoder does.
        XCTAssertEqual(try load(layout.fileText), layout)
        XCTAssertEqual(try CoralLayout.load(JSONEncoder().encode(layout)), layout)
        XCTAssertTrue(layout.fileText.contains(#"{ "id": "side", "type": "block", "size": { "px": 252 }, "min": 200, "max": 420, "content": "coral/sidebar" }"#),
                      layout.fileText)
    }

    /// herdr's own default, which 84 of the 130 shared layouts start from: a side column the window's full height,
    /// the bar over the work area only.
    func testASideColumnRunsTheWindowsFullHeight() throws {
        let layout = try load(tree("""
            { "id": "root", "type": "row", "children": [
                { "id": "sidebar", "type": "block", "size": { "px": 268 }, "min": 44, "max": 480, "content": "coral/sidebar" },
                { "id": "work", "type": "column", "children": [
                  { "id": "bar", "type": "block", "size": { "px": 42 }, "content": "coral/topbar" },
                  { "id": "work-body", "type": "row", "children": [
                    { "id": "main", "type": "block", "content": "coral/canvas" },
                    { "id": "panel", "type": "block", "size": { "px": 368 }, "hidden": true, "content": "coral/inspector" } ] },
                  { "id": "status", "type": "block", "size": { "px": 28 }, "content": "coral/statusbar" } ] } ] }
            """))
        XCTAssertEqual(layout.columns, [.sidebar, .canvas], "the hidden inspector is not a column the window has")
        XCTAssertTrue(layout.sidebarLeads)
        XCTAssertEqual(layout.root.depth(), 4)
        XCTAssertEqual(layout.root.count, 8)
        XCTAssertFalse(layout.root.alwaysShown.contains(.inspector), "a hidden block is not always on screen")
        XCTAssertEqual(try load(layout.fileText), layout)
    }

    /// The Crew Board (vib-z/herdr-layouts): the look's own bar, a wall three fifths wide, a title over the terminal,
    /// all one view told apart by `props`. Coral's three pieces sit in the look's bar as small blocks.
    func testALookDrawsItsOwnBarAndOneViewFillsSeveralBlocks() throws {
        let layout = try load(tree("""
            { "id": "crew-root", "type": "column", "children": [
                { "id": "crew-topbar", "type": "row", "size": { "px": 58 }, "children": [
                  { "id": "crew-title", "type": "block", "content": { "mod": "crew-board", "props": { "role": "topbar" } } },
                  { "id": "tabs", "type": "block", "size": { "px": 320 }, "content": "coral/tab-strip" },
                  { "id": "search", "type": "block", "size": { "px": 36 }, "content": "coral/search" },
                  { "id": "needs", "type": "block", "size": { "px": 64 }, "content": "coral/needs-you" } ] },
                { "id": "crew-body", "type": "row", "children": [
                  { "id": "crew-wall", "type": "block", "size": { "weight": 3 }, "min": 280,
                    "content": { "mod": "crew-board", "props": { "role": "wall", "still": false, "rows": [1, 2.5, null] } } },
                  { "id": "crew-van", "type": "column", "size": { "weight": 2 }, "min": 420, "children": [
                    { "id": "crew-van-title", "type": "block", "size": { "px": 48 }, "content": { "mod": "crew-board", "props": { "role": "header" } } },
                    { "id": "crew-live", "type": "block", "content": "coral/canvas" } ] } ] } ] }
            """, lists: ""))
        XCTAssertEqual(layout.views(in: .window).map(\.part), ["crew-board", "crew-board", "crew-board"])
        XCTAssertEqual(layout.views(in: .window).map { $0.props?["role"]?.string }, ["topbar", "wall", "header"])
        XCTAssertEqual(layout.views(in: .window)[1].props?["rows"], .array([.number(1), .number(2.5), .null]))
        XCTAssertEqual(layout.slot(of: "crew-board"), .window)
        XCTAssertEqual(layout.topbar, CoralLayout.TopBarItems(), "Coral's bar isn't there: no list for it")
        XCTAssertEqual(layout.columns, [.canvas])
        XCTAssertEqual(layout.slotsForViews, [.pane, .floating], "\"Move to\" offers only places this window has")
        XCTAssertEqual(try load(layout.fileText), layout)
        XCTAssertEqual(try CoralLayout.load(JSONEncoder().encode(layout)), layout)
        XCTAssertFalse(layout.fileText.contains("topbar\":"), layout.fileText)
    }

    /// flockbook (minchenlee/flockbook): the terminal is one face of a stack beside whole-window views.
    func testTheCanvasMayBeOneFaceOfAStack() throws {
        XCTAssertNoThrow(try load(tree("""
            { "id": "root", "type": "column", "children": [
                { "id": "bar", "type": "block", "content": "coral/topbar" },
                { "id": "tabs", "type": "block", "content": "coral/tabbar" },
                { "id": "screen", "type": "stack", "active": "tab", "children": [
                  { "id": "overview", "type": "block", "content": { "mod": "flockbook", "props": { "view": "overview" } } },
                  { "id": "tab", "type": "block", "content": "coral/canvas" } ] } ] }
            """, lists: """
              "topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] },
              "tabbar": ["coral/tab-strip"]
            """)))
    }

    // MARK: What always shows (docs/36 §10.3)

    func testNeedsYouSearchAndSwitchingCantBeHiddenOrStacked() {
        func bar(_ extra: String) -> String {
            tree("""
                { "type": "column", "children": [
                    { "id": "bar", "type": "block", \(extra) "content": "coral/topbar" },
                    { "type": "row", "children": [
                      { "type": "block", "content": "coral/sidebar" }, { "type": "block", "content": "coral/canvas" } ] } ] }
                """)
        }
        XCTAssertNoThrow(try load(bar("")))
        XCTAssertEqual(refusal(bar(#""hidden": true,"#)), .away(.needsYou), "the bar holds needs you and search")
        XCTAssertEqual(CoralLayout.LoadError.away(.needsYou).words,
                       "every layout always shows needs you: it can't be hidden or in a stack")
        // Under something hidden, and in a stack, even as the face that shows: a click would take it away.
        XCTAssertEqual(refusal(tree("""
            { "type": "column", "children": [
                { "type": "column", "hidden": true, "children": [ { "type": "block", "content": "coral/topbar" } ] },
                { "type": "row", "children": [
                  { "type": "block", "content": "coral/sidebar" }, { "type": "block", "content": "coral/canvas" } ] } ] }
            """)), .away(.needsYou))
        XCTAssertEqual(refusal(tree("""
            { "type": "column", "children": [
                { "type": "stack", "active": "bar", "children": [
                  { "id": "bar", "type": "block", "content": "coral/topbar" },
                  { "id": "other", "type": "block", "content": { "mod": "deploys" } } ] },
                { "type": "row", "children": [
                  { "type": "block", "content": "coral/sidebar" }, { "type": "block", "content": "coral/canvas" } ] } ] }
            """)), .away(.needsYou))
        // The sidebar is how this one switches agents and projects: hidden, nothing does.
        XCTAssertEqual(refusal(tree("""
            { "type": "column", "children": [
                { "type": "block", "content": "coral/topbar" },
                { "type": "row", "children": [
                  { "type": "block", "hidden": true, "content": "coral/sidebar" }, { "type": "block", "content": "coral/canvas" } ] } ] }
            """)), .away(.switching))
        // Each of the three, as a small block of its own or through its strip, hidden or in a stack.
        func own(needs: String = "", search: String = "", strip: String = "", wrap: String = "row") -> String {
            tree("""
                { "type": "column", "children": [
                    { "type": "\(wrap)", "children": [
                      { "id": "needs", "type": "block", \(needs) "content": "coral/needs-you" },
                      { "id": "search", "type": "block", \(search) "content": "coral/search" },
                      { "id": "strip", "type": "block", \(strip) "content": "coral/tab-strip" } ] },
                    { "type": "block", "content": "coral/canvas" } ] }
                """, lists: "")
        }
        XCTAssertNoThrow(try load(own()))
        XCTAssertEqual(refusal(own(needs: #""hidden": true,"#)), .away(.needsYou))
        XCTAssertEqual(refusal(own(search: #""hidden": true,"#)), .away(.search))
        XCTAssertEqual(refusal(own(strip: #""hidden": true,"#)), .away(.switching))
        XCTAssertEqual(refusal(own(wrap: "stack")), .away(.needsYou))
        XCTAssertEqual(refusal(tree("""
            { "type": "column", "children": [
                { "type": "block", "content": "coral/topbar" },
                { "type": "block", "hidden": true, "content": "coral/tabbar" },
                { "type": "block", "content": "coral/canvas" } ] }
            """, lists: #""topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] }, "tabbar": ["coral/tab-strip"]"#)),
                       .away(.switching), "the strip that holds the tabs is hidden")
        // Nothing is sized away to nothing: that would be hidden by another name.
        XCTAssertEqual(why(own(needs: #""max": 0,"#)), "the block \"needs\": max is a number of points, 1 or more")
        XCTAssertEqual(why(own(search: #""size": { "px": 1e-300 },"#)), "the block \"search\": size.px is a number of points, 1 or more")
        // A whole tab's row is in the sidebar's tab list: with the sidebar hidden it has nowhere to show.
        XCTAssertEqual(refusal(tree("""
            { "type": "column", "children": [
                { "type": "block", "content": "coral/topbar" }, { "type": "block", "content": "coral/tabbar" },
                { "type": "row", "children": [
                  { "type": "block", "hidden": true, "content": "coral/sidebar" }, { "type": "block", "content": "coral/canvas" } ] } ] }
            """, more: #", "tabbar": ["coral/tab-strip"], "tab": [{ "mod": "pr-board" }]"#)),
                       .misplaced(.yours(LayoutView("pr-board")), .tab))
        // Not in the layout at all is said as before.
        XCTAssertEqual(refusal(tree(#"{ "type": "block", "content": "coral/canvas" }"#, lists: #""tabbar": []"#)), .missing(.needsYou))
        // Each as a small block of its own, with no bar of Coral's, is enough.
        XCTAssertNoThrow(try load(tree("""
            { "type": "column", "children": [
                { "type": "row", "size": { "px": 40 }, "children": [
                  { "type": "block", "content": "coral/needs-you" }, { "type": "block", "content": "coral/search" },
                  { "type": "block", "content": "coral/tab-strip" } ] },
                { "type": "block", "content": "coral/canvas" } ] }
            """, lists: #""tabbar": []"#)))
    }

    // MARK: What a tree refuses

    func testPiecesGoWhereTheyCanAndOnce() {
        func row(_ blocks: String, lists: String = LayoutTreeTests.lists) -> String {
            tree("""
                { "type": "column", "children": [
                    { "type": "block", "content": "coral/topbar" },
                    { "type": "row", "children": [ { "type": "block", "content": "coral/sidebar" }, \(blocks) ] } ] }
                """, lists: lists)
        }
        let canvas = #"{ "type": "block", "content": "coral/canvas" }"#
        XCTAssertNoThrow(try load(row(canvas)))
        XCTAssertEqual(refusal(row(#"{ "type": "block", "content": { "mod": "deploys" } }"#)), .noCanvas)
        // The open tab's block may be there twice (P8.11): the tab shows in the first on screen.
        XCTAssertNoThrow(try load(row(canvas + "," + canvas)))
        // A sidebar section is the sidebar's: it shares the list's scroll.
        XCTAssertEqual(refusal(row(canvas + #", { "type": "block", "content": "coral/tabs" }"#)), .misplaced(.tabs, .window))
        XCTAssertEqual(CoralLayout.LoadError.misplaced(.tabs, .window).words, "coral/tabs can't be a block of root")
        // Search is in the bar's list already: a second one as a block is twice.
        XCTAssertEqual(refusal(row(canvas + #", { "type": "block", "content": "coral/search" }"#)), .repeated(.search))
        // A strip is placed by the tree, never listed.
        XCTAssertEqual(refusal(row(canvas, lists: Self.lists + #", "statusbar": ["coral/topbar"]"#)), .misplaced(.topBar, .statusbar))
        // Items with no strip in the tree would show nowhere.
        XCTAssertEqual(refusal(row(canvas, lists: Self.lists + #", "statusbar": [{ "mod": "counts" }]"#)), .unplaced(.statusbar, .statusBar))
        XCTAssertEqual(CoralLayout.LoadError.unplaced(.statusbar, .statusBar).words,
                       "statusbar has items but root has no coral/statusbar to show them")
        XCTAssertEqual(refusal(tree(#"{ "type": "row", "children": [ { "type": "block", "content": "coral/sidebar" }, \#(canvas) ] }"#)),
                       .unplaced(.topbar, .topBar))
        // A view in an api 1 file's columns is still refused: a block of the tree is api 2's.
        XCTAssertEqual(refusal(#"{ "name": "x", "api": 1, "columns": ["coral/canvas", { "mod": "deploys" }], "topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] }, "tabbar": ["coral/tab-strip"] }"#),
                       .misplaced(.yours(LayoutView("deploys")), .columns))
    }

    func testANodeIsReadStrictly() {
        func node(_ text: String) -> String {
            why(tree(#"{ "type": "column", "children": [ { "type": "block", "content": "coral/topbar" }, { "type": "block", "content": "coral/canvas" }, \#(text) ] }"#,
                     lists: #""topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] }, "tabbar": ["coral/tab-strip"]"#))
        }
        let unread = "not a layout this Coral reads: "
        XCTAssertEqual(node(#"{ "type": "block", "content": "coral/tabbar", "sise": { "px": 3 } }"#),
                       unread + "\"sise\" is not something a node says: id, type, children, content, size, min, max, hidden, active, padding, gap, background, border, radius, shadow, pane, divider, resizable, floating, theme, colors, font, font_size, ui_font, terminal_padding, terminal_opacity, terminal_menu, toast, header, title, mo…")
        // What herdr's layouts say and Coral doesn't draw yet has its own words.
        XCTAssertEqual(node(#"{ "type": "block", "content": "coral/tabbar", "terminal_scroll_speed": 2 }"#),
                       unread + "\"terminal_scroll_speed\" is not drawn by this Coral yet")
        // M1: "part" is what a block said before "mod"; one of them, not both.
        XCTAssertEqual(node(#"{ "type": "block", "content": { "mod": "crew-board", "part": "crew-board" } }"#),
                       unread + "a block's content says \"mod\" once, not \"part\" too")
        // herdr's words for the open tab are read (L12), with herdr's one value.
        XCTAssertEqual(node(#"{ "type": "block", "content": { "tab": "all" } }"#),
                       unread + "tab is \"active\": the open tab, as \"coral/canvas\" is")
        XCTAssertEqual(node(#"{ "type": "block", "content": { "mod": "Crew Board" } }"#),
                       unread + "\"Crew Board\" is not a mod's name: lowercase letters, digits and dashes")
        XCTAssertEqual(node(#"{ "type": "block", "content": { "mod": "deploys", "props": [1] } }"#),
                       unread + "props is { … }: what this place of the mod is for")
        XCTAssertEqual(node(#"{ "type": "block", "content": { "mod": "deploys", "width": 3 } }"#),
                       unread + "\"width\" is not something a block's content says: mod, props, agent, terminal, tab")
        XCTAssertEqual(node(#"{ "type": "block", "content": "coral/tab-groups" }"#), unread + "unknown element coral/tab-groups")
        XCTAssertEqual(node(#"{ "type": "grid", "children": [] }"#), unread + "\"grid\" is not a type: row, column, stack or block")
        XCTAssertEqual(node(#"{ "content": "coral/tabbar" }"#), unread + "a node needs \"type\": row, column, stack or block")
        XCTAssertEqual(node(#"{ "type": "block" }"#), unread + "a block needs content")
        XCTAssertEqual(node(#"{ "type": "block", "content": "coral/tabbar", "children": [] }"#), unread + "a block has content, not children")
        XCTAssertEqual(node(#"{ "type": "row", "content": "coral/tabbar" }"#), unread + "a row has children, not content")
        XCTAssertEqual(node(#"{ "type": "row" }"#), unread + "a row needs children")
        XCTAssertEqual(node(#"{ "type": "block", "content": "coral/tabbar", "size": { "px": 3, "weight": 1 } }"#),
                       unread + "size is { \"px\": 240 } or { \"weight\": 2 }")
        XCTAssertEqual(node(#"{ "type": "block", "content": "coral/tabbar", "size": 240 }"#), unread + "size is { \"px\": 240 } or { \"weight\": 2 }")
        // G2's Pull Requests put `min` in the size: the refusal says where it goes.
        XCTAssertEqual(node(#"{ "type": "block", "content": "coral/tabbar", "size": { "weight": 1.22, "min": 140 } }"#),
                       unread + "size is { \"px\": 240 } or { \"weight\": 2 }; min goes beside size, not in it: \"size\": { \"weight\": 2 }, \"min\": 140")
        XCTAssertEqual(node(#"{ "type": "block", "content": "coral/tabbar", "size": { "max": 300, "weight": 1, "min": 140 } }"#),
                       unread + "size is { \"px\": 240 } or { \"weight\": 2 }; min and max go beside size, not in it: \"size\": { \"weight\": 2 }, \"min\": 140")
        XCTAssertEqual(node(#"{ "type": "block", "content": "coral/tabbar", "hidden": "yes" }"#), unread + "hidden is true or false")
        XCTAssertEqual(node(#""coral/tabbar""#), unread + "a node is { \"type\": \"row\" | \"column\" | \"stack\" | \"block\", … }")
        // The shape's own rules, each naming the node.
        XCTAssertEqual(node(#"{ "id": "strip", "type": "block", "content": "coral/tabbar", "size": { "px": 0 } }"#),
                       "the block \"strip\": size.px is a number of points, 1 or more")
        XCTAssertEqual(node(#"{ "id": "strip", "type": "block", "content": "coral/tabbar", "size": { "weight": -1 } }"#),
                       "the block \"strip\": size.weight is a share, 0.01 or more")
        XCTAssertEqual(node(#"{ "id": "strip", "type": "block", "content": "coral/tabbar", "min": 300, "max": 200 }"#),
                       "the block \"strip\": min is above max")
        XCTAssertEqual(node(#"{ "id": "strip", "type": "block", "content": "coral/tabbar", "active": "x" }"#),
                       "the block \"strip\": only a stack has active")
        XCTAssertEqual(node(#"{ "type": "row", "children": [] }"#), "a row: it has no children")
        XCTAssertEqual(node(#"{ "id": "faces", "type": "stack", "active": "gone", "children": [ { "id": "a", "type": "block", "content": "coral/tabbar" } ] }"#),
                       "the stack \"faces\": active names none of its children")
        XCTAssertEqual(node(#"{ "id": "a", "type": "row", "children": [ { "id": "a", "type": "block", "content": "coral/tabbar" } ] }"#),
                       "the block \"a\": another node has that id")
        XCTAssertEqual(node(#"{ "id": "Not An Id", "type": "block", "content": "coral/tabbar" }"#),
                       "the block \"Not An Id\": an id is lowercase letters, digits and dashes, 40 at most")
        // A name from the file is one plain line of it, cut: it can't write a second finding into the reason.
        let long = node(#"{ "type": "block", "content": "coral/tabbar", "\#(String(repeating: "x", count: 200))\nerror: layout: fine": 1 }"#)
        XCTAssertFalse(long.contains("\n"))
        // The name is cut to 60; the rest is the list of what a node says, the look's seven words since L7.
        XCTAssertLessThan(long.count, 340)
        let second = #"\#(String(repeating: "x", count: 200))\nerror: layout: fine"#
        for quoted in [#"{ "id": "\#(second)", "type": "block", "content": "coral/tabbar" }"#,
                       #"{ "type": "\#(second)", "children": [] }"#,
                       #"{ "type": "block", "content": "\#(second)" }"#,
                       #"{ "type": "block", "content": { "mod": "\#(second)" } }"#,
                       #"{ "type": "block", "content": { "\#(second)": 1 } }"#,
                       #"{ "id": "faces", "type": "stack", "active": "\#(second)", "children": [ { "type": "block", "content": "coral/tabbar" } ] }"#] {
            let words = node(quoted)
            XCTAssertFalse(words.isEmpty, quoted)
            XCTAssertFalse(words.contains("\n"), words)
            XCTAssertLessThan(words.count, 220, words)
        }
        // The decoder's own words are held to a line too: a number that fits nothing may be quoted back whole.
        let huge = why(#"{ "name": "x", "api": \#(String(repeating: "9", count: 60_000)) }"#)
        XCTAssertLessThan(huge.count, 400, String(huge.prefix(120)))
        XCTAssertEqual(node(#"{ "type": "block", "content": { "mod": "deploys", "props": { "a": { "b": { "c": { "d": { "e": { "f": { "g": { "h": 1 } } } } } } } } } }"#),
                       "a block: props nests more than 8 deep")
    }

    func testATreeCantNestOrGrowWithoutEnd() throws {
        func nest(_ levels: Int) -> LayoutNode {
            (0..<levels - 1).reduce(LayoutNode.block(.canvas)) { inner, _ in LayoutNode(.column([inner])) }
        }
        let lists = CoralLayout.TopBarItems(center: [.search], trailing: [.needsYou])
        func layout(_ root: LayoutNode) -> CoralLayout {
            CoralLayout(name: "x", root: .init(.column([.block(.topBar), .block(.tabBar), root])), topbar: lists, tabbar: [.tabStrip])
        }
        // The root column is one level.
        XCTAssertNoThrow(try layout(nest(LayoutNode.depthLimit - 1)).check())
        XCTAssertThrowsError(try layout(nest(LayoutNode.depthLimit)).check()) { XCTAssertEqual($0 as? CoralLayout.LoadError, .deep(12)) }
        XCTAssertEqual(CoralLayout.LoadError.deep(12).words, "root nests more than 12 deep")
        // From a file it is refused as it is read, before anything is built from it.
        let deep = String(repeating: #"{ "type": "column", "children": [ "#, count: 13) + #"{ "type": "block", "content": "coral/canvas" }"#
            + String(repeating: " ] }", count: 13)
        XCTAssertEqual(why(tree(deep)), "not a layout this Coral reads: root nests more than 12 deep")
        // Exactly at the limit loads; one more is refused by the node's own guard as it is read.
        func nested(_ levels: Int) -> String {
            let inner = #"{ "type": "column", "children": [ { "type": "block", "content": "coral/topbar" }, { "type": "block", "content": "coral/tabbar" }, { "type": "block", "content": "coral/canvas" } ] }"#
            return String(repeating: #"{ "type": "column", "children": [ "#, count: levels - 2) + inner + String(repeating: " ] }", count: levels - 2)
        }
        let bars = #""topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] }, "tabbar": ["coral/tab-strip"]"#
        XCTAssertEqual(try load(tree(nested(12), lists: bars)).root.depth(), 12)
        XCTAssertEqual(why(tree(nested(13), lists: bars)), "not a layout this Coral reads: root nests more than 12 deep")
        XCTAssertThrowsError(try JSONDecoder().decode(LayoutNode.self, from: Data(nested(14).utf8)), "the guard is the node's, not the JSON parser's")
        // More nodes and more view blocks than a layout holds, from a file.
        let blocks = { (count: Int) in Array(repeating: #"{ "type": "block", "content": { "mod": "deploys" } }"#, count: count).joined(separator: ", ") }
        func wide(_ count: Int) -> String {
            tree(#"{ "type": "column", "children": [ { "type": "block", "content": "coral/topbar" }, { "type": "block", "content": "coral/tabbar" }, { "type": "block", "content": "coral/canvas" }, { "type": "row", "children": [ \#(blocks(count)) ] } ] }"#, lists: bars)
        }
        XCTAssertNoThrow(try load(wide(24)))
        XCTAssertEqual(refusal(wide(25)), .crowded(.window, limit: 24))
        XCTAssertEqual(refusal(wide(60)), .large(64))
        // As deep as the whole file allows: refused, and the test is still here.
        let open = #"{"type":"row","children":["#
        let hostile = #"{"name":"x","api":2,"root":"# + String(repeating: open, count: 2200) + String(repeating: "]}", count: 2200) + "}"
        XCTAssertLessThan(hostile.utf8.count, 64 * 1024)
        XCTAssertNotNil(refusal(hostile))

        let many = (0..<LayoutNode.nodeLimit).map { _ in LayoutNode.block(.yours(LayoutView("deploys"))) }
        XCTAssertThrowsError(try layout(.init(.row(many + [.block(.canvas)]))).check()) {
            XCTAssertEqual($0 as? CoralLayout.LoadError, .large(64))
        }
        let views = (0...LayoutNode.viewLimit).map { _ in LayoutNode.block(.yours(LayoutView("deploys"))) }
        XCTAssertThrowsError(try layout(.init(.row(views + [.block(.canvas)]))).check()) {
            XCTAssertEqual($0 as? CoralLayout.LoadError, .crowded(.window, limit: 24))
        }
        XCTAssertNoThrow(try layout(.init(.row(Array(views.dropLast()) + [.block(.canvas)]))).check(),
                         "herdr's shared layouts reach 22 view blocks")
    }

    #if DEBUG
    /// The Debug sample trees (Figma T1, T2, P5) load, are ones the window draws, and leave everything its room.
    func testTheSampleTreesAreOnesTheWindowDraws() throws {
        for name in ["sidebar-full-height", "sidebar-full-height-right", "cockpit"] {
            let layout = try CoralLayout.debug(name)
            XCTAssertFalse(layout.isLists, name)
            XCTAssertNil(LayoutRoom.problem(layout), name)
            XCTAssertEqual(try load(layout.fileText), layout, name)
        }
        XCTAssertTrue(try CoralLayout.debug("sidebar-full-height").sidebarLeads)
        XCTAssertFalse(try CoralLayout.debug("sidebar-full-height-right").sidebarLeads)
        XCTAssertEqual(try CoralLayout.debug("cockpit").slotsForViews, [.pane, .tab, .sidebar, .topbar, .statusbar, .floating])
    }
    #endif

    /// The guide an agent reads says the tree with the window's own names and limits, and what it says loads and
    /// is shown.
    func testTheGuideTellsAnAgentHowToRearrangeTheWindow() throws {
        let places = PartFiles.places
        XCTAssertEqual(places.treePieces, ["coral/sidebar", "coral/canvas", "coral/inspector", "coral/topbar", "coral/tabbar", "coral/statusbar"])
        XCTAssertEqual(Set(places.treePieces), Set(CoralLayout.bigPieces.compactMap(\.name)))
        let guide = PartGuide.agentsMarkdown(PartFiles.guideHost(for: folder))
        for line in ["### Moving Coral's own pieces", "set `\"api\": 2` and put `\"root\"` in place of `\"columns\"`",
                     "`\"coral/sidebar\"`, `\"coral/canvas\"`, `\"coral/inspector\"`, `\"coral/topbar\"`, `\"coral/tabbar\"`, `\"coral/statusbar\"`",
                     "At most 12 levels and 64 nodes", "A mod as a block:", "gets `slot: \"window\"` and its block's `props`",
                     "24 mod blocks at most", "A look that draws its own bar leaves `coral/topbar` out"] {
            XCTAssertTrue(guide.contains(line), line)
        }
        XCTAssertFalse(guide.contains("—"))
        // The tree the guide gives for a list is the one a list means.
        let asGuideSays = tree("""
            { "type": "column", "children": [ { "type": "block", "content": "coral/topbar" }, { "type": "block", "content": "coral/tabbar" },
              { "type": "row", "children": [ { "type": "block", "content": "coral/sidebar" }, { "type": "block", "content": "coral/canvas" },
                { "type": "block", "content": "coral/inspector" } ] }, { "type": "block", "content": "coral/statusbar" } ] }
            """)
        XCTAssertTrue(try load(asGuideSays).isLists)
        // And its two sentences on the sidebar, written out.
        let fullHeight = tree("""
            { "type": "row", "children": [ { "type": "block", "content": "coral/sidebar" },
              { "type": "column", "children": [ { "type": "block", "content": "coral/topbar" },
                { "type": "row", "children": [ { "type": "block", "content": "coral/canvas" }, { "type": "block", "content": "coral/inspector" } ] } ] } ] }
            """)
        let layout = try load(fullHeight)
        XCTAssertNil(LayoutRoom.problem(layout))
    }

    /// A hidden column is not one the window has: ⌘0 and the bar's sidebar button go by `columns`.
    func testAHiddenColumnIsNotAColumn() throws {
        let layout = try load(tree("""
            { "type": "column", "children": [ { "type": "block", "content": "coral/topbar" }, { "type": "block", "content": "coral/tabbar" },
              { "type": "row", "children": [ { "type": "block", "hidden": true, "content": "coral/sidebar" }, { "type": "block", "content": "coral/canvas" } ] } ] }
            """, more: #", "tabbar": ["coral/tab-strip"]"#))
        XCTAssertEqual(layout.columns, [.canvas])
        XCTAssertTrue(layout.root.blocks.contains(.sidebar))
    }

    /// Two switches inside one fade: the last one asked for is the one that lands.
    func testASecondSwitchInsideTheFadeLands() async throws {
        let suite = "LayoutTreeTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let ui = WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), layout: .coral)
        let first = try load(tree(Self.cockpitRoot))
        var second = first
        second.name = "second"
        ui.setLayout(first)
        ui.setLayout(second)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(ui.layout, second)
        // And back to the window as lists, twice.
        ui.setLayout(.coral)
        ui.setLayout(.tabsOnTop)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(ui.layout, .tabsOnTop)
    }

    // MARK: The window and the tree

    func testTheWindowShowsATreeOnlyWhenItIsTheWindowItDraws() throws {
        let store = YoursLayout(folder: folder)
        store.available = { true }
        let layouts = folder.url.appendingPathComponent("layouts")

        // The arrangement the window draws, said as a tree, with a view in the sidebar: shown.
        let same = tree(Self.coralRoot, lists: Self.lists.replacingOccurrences(of: #""coral/tabs","#, with: #""coral/tabs", { "mod": "deploys" },"#))
        XCTAssertTrue(PartFiles.setLayout(same, name: "mine", in: folder))
        store.readAll()
        XCTAssertTrue(store.choose("mine", keeping: true))
        XCTAssertNil(store.problems["mine"])
        XCTAssertEqual(store.shown.slot(of: "deploys"), .sidebar)

        // A tree shaped like the lists, with something else in the columns' row, is not the window a list means: needs
        // you, search and the tab strip as blocks there are drawn where the tree puts them (L5), by the tree's rules.
        for extra in [#"{ "type": "block", "content": "coral/pick" }"#, #"{ "type": "block", "content": { "mod": "notes" } }"#] {
            let odd = tree(Self.coralRoot.replacingOccurrences(of: #"{ "type": "block", "content": "coral/inspector" }"#, with: extra),
                           lists: Self.lists.replacingOccurrences(of: #""coral/pick", "#, with: ""))
            let layout = try load(odd)
            XCTAssertNotNil(layout.root.listColumns)
            XCTAssertFalse(layout.isLists, extra)
        }
        let bare = try load(#"""
            { "name": "x", "api": 2, "root": { "type": "column", "children": [
                { "type": "block", "content": "coral/topbar" }, { "type": "block", "content": "coral/tabbar" },
                { "type": "row", "children": [
                  { "type": "block", "content": "coral/canvas" }, { "type": "block", "content": "coral/needs-you" },
                  { "type": "block", "content": "coral/search" }, { "type": "block", "content": "coral/tab-strip" } ] },
                { "type": "block", "content": "coral/statusbar" } ] } }
            """#)
        XCTAssertFalse(bare.isLists)
        XCTAssertTrue(PartFiles.setLayout(bare.fileText, name: "mine", in: folder))
        store.readAll()
        // Three shares and a button beside the tab leave it too little to read a prompt in the smallest window: the
        // layout sets its own floor (P8.11) and loads.
        XCTAssertNotNil(LayoutRoom.problem(bare))
        XCTAssertNil(store.problems["mine"])
        XCTAssertGreaterThan(try XCTUnwrap(LayoutRoom.floor(bare, screen: LayoutRoom.large)).width, LayoutRoom.smallest.width)
        // The list an api 1 layout is given is held to the list's own rule, in code as in a file.
        var edited = try load(same)
        edited.columns.append(.needsYou)
        XCTAssertEqual(edited.api, 1)
        XCTAssertThrowsError(try edited.check())
        var grown = CoralLayout.coral
        grown.root = try load(tree(Self.cockpitRoot)).root
        XCTAssertEqual(grown.api, 2, "a tree no list means is api 2's")
        XCTAssertEqual(try load(grown.fileText), grown)
        XCTAssertTrue(PartFiles.setLayout(same, name: "mine", in: folder))
        store.readAll()
        XCTAssertNil(store.problems["mine"])

        // "Move to" keeps the file a tree.
        try store.move("deploys", to: .statusbar, in: store.shown)
        let moved = try String(contentsOf: layouts.appendingPathComponent("mine.json"), encoding: .utf8)
        XCTAssertTrue(moved.contains("\"api\": 2"), moved)
        XCTAssertTrue(moved.contains("\"root\": { \"id\": \"root\", \"type\": \"column\", \"children\": ["), moved)
        XCTAssertEqual(store.shown.slot(of: "deploys"), .statusbar)

        // A tree with one of the bar's items as a block of its own is shown (L5).
        let withItem = Self.cockpitRoot.replacingOccurrences(of: #"{ "id": "main", "type": "block", "content": "coral/canvas" },"#,
            with: #"{ "id": "main", "type": "block", "content": "coral/canvas" }, { "type": "block", "content": "coral/servers" },"#)
        XCTAssertNotEqual(withItem, Self.cockpitRoot)
        XCTAssertTrue(PartFiles.setLayout(tree(withItem, lists: Self.lists.replacingOccurrences(of: #""coral/servers", "#, with: "")),
                                          name: "mine", in: folder))
        store.readAll()
        XCTAssertNil(store.problems["mine"])
        XCTAssertTrue(store.shown.root.blocks.contains(.servers))
        XCTAssertFalse(FileManager.default.fileExists(atPath: layouts.appendingPathComponent("mine.error").path))

        // M1: a block and a header that say "part", as a file from before mods were called mods does, load the same.
        let frame = #"{ "id": "main", "type": "block", "content": "coral/canvas", "pane": { "lone": true, "header": { "content": { "KEY": "title" } } } },"#
        let blockAndHeader = { (key: String) in
            Self.cockpitRoot.replacingOccurrences(of: #"{ "id": "main", "type": "block", "content": "coral/canvas" },"#,
                with: frame.replacingOccurrences(of: "KEY", with: key) + #" { "type": "block", "size": { "px": 60 }, "content": { "\#(key)": "notes" } },"#)
        }
        XCTAssertEqual(try load(tree(blockAndHeader("part"))), try load(tree(blockAndHeader("mod"))))

        // A view as a block is shown (L3).
        let withView = Self.cockpitRoot.replacingOccurrences(of: #"{ "id": "main", "type": "block", "content": "coral/canvas" },"#,
            with: #"{ "id": "main", "type": "block", "content": "coral/canvas" }, { "type": "block", "size": { "px": 60 }, "content": { "mod": "notes" } },"#)
        XCTAssertTrue(PartFiles.setLayout(tree(withView), name: "mine", in: folder))
        store.readAll()
        XCTAssertNil(store.problems["mine"])
        XCTAssertEqual(store.shown.slot(of: "notes"), .window)

        // Any arrangement of Coral's own six pieces is shown (L2): Cockpit, with its strip under the canvas only.
        XCTAssertTrue(PartFiles.setLayout(tree(Self.cockpitRoot), name: "mine", in: folder))
        store.readAll()
        XCTAssertNil(store.problems["mine"])
        XCTAssertFalse(store.shown.isLists)
        XCTAssertEqual(store.shown.columns, [.canvas, .sidebar])
        XCTAssertFalse(FileManager.default.fileExists(atPath: layouts.appendingPathComponent("mine.error").path))

        // What always shows needs room to be read: a bar squeezed into a narrow column is hidden by another name.
        let squeezed = tree("""
            { "type": "row", "children": [
                { "type": "block", "content": "coral/sidebar" }, { "type": "block", "content": "coral/canvas" },
                { "type": "column", "size": { "px": 120 }, "children": [ { "type": "block", "content": "coral/topbar" } ] } ] }
            """)
        XCTAssertNoThrow(try load(squeezed), "the check knows it is not hidden")
        XCTAssertTrue(PartFiles.setLayout(squeezed, name: "mine", in: folder))
        store.readAll()
        // No window is wide enough for it: refused at the screen's own size.
        let squeezedWords = try XCTUnwrap(store.problems["mine"])
        XCTAssertTrue(squeezedWords.hasPrefix("in a window as large as the screen ("), squeezedWords)
        XCTAssertTrue(squeezedWords.hasSuffix(") coral/topbar gets 120 × 44 points and needs 480 × 44"), squeezedWords)
        XCTAssertEqual(store.shown.columns, [.canvas, .sidebar], "the window keeps Cockpit")
        for layout in CoralLayout.builtIn { XCTAssertNil(LayoutRoom.problem(layout), layout.name) }
    }
}
