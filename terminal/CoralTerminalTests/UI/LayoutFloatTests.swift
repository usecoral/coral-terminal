import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// P4.2 step L10 (`docs/36` §10.12, Figma L10.1 to L10.3): a mod floating over a node, in herdr's own words. A file
/// says `floating` on any node and is written back as it was said; an entry sits on its edge and its third, 12 points
/// in, held to its node's room; a drop springs to the nearest edge and third by herdr's own rule; a drawer shows its
/// peek closed and all of itself open; the spot a drag gives is kept over the file as a click is, and an edit to the
/// file wins; and show, hide and toggle take a floating mod by its id.
@MainActor
final class LayoutFloatTests: XCTestCase {
    private let size = CGSize(width: 1320, height: 812)

    private let bar = #"{ "type": "block", "content": "coral/topbar" }"#
    private let side = #"{ "type": "block", "content": "coral/sidebar" }"#

    /// The window with the canvas's block floating `floating`, and a row of the sidebar and the canvas called `body`.
    private func window(_ floating: String, on node: String = "main") -> String {
        let main = node == "main" ? #", "floating": \#(floating)"# : ""
        let body = node == "body" ? #", "floating": \#(floating)"# : ""
        return #"{ "type": "column", "children": [ \#(bar), { "id": "body", "type": "row"\#(body), "children": [ \#(side), { "id": "main", "type": "block", "content": "coral/canvas"\#(main) } ] } ] }"#
    }

    private func layout(_ root: String) throws -> CoralLayout {
        try CoralLayout.load(Data("""
            { "name": "x", "api": 2, "root": \(root),
              "sidebar": ["coral/tabs", "coral/projects"],
              "topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] } }
            """.utf8))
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

    private let cockpit = #"[ { "id": "queue", "content": { "mod": "cockpit", "props": { "app": "queue" } }, "edge": "right", "align": "center", "peek": 44 } ]"#

    // MARK: Reading and writing

    /// quaresc/cockpit's entry, as the gallery has it: read, and written back as it was said.
    func testHerdrsEntryLoadsAndIsWrittenBackAsSaid() throws {
        let loaded = try layout(window(cockpit))
        let float = try XCTUnwrap(loaded.root.float(id: "queue"))
        XCTAssertEqual(float, LayoutFloat(id: "queue", view: LayoutView("cockpit", props: .object(["app": .string("queue")])),
                                          edge: .right, align: .center, peek: 44))
        XCTAssertTrue(float.isDrawer)
        XCTAssertEqual(try CoralLayout.load(JSONEncoder().encode(loaded)), loaded)
        XCTAssertTrue(loaded.root.fileText(indent: "").contains(#""floating": [{"align":"center","content":{"mod":"cockpit","props":{"app":"queue"}},"edge":"right","id":"queue","peek":44}]"#))
        // The mod is one of the window's views, held as a block's copy is, by the entry's id.
        XCTAssertEqual(loaded.slot(of: "cockpit"), .window)
        XCTAssertEqual(loaded.blockPlaces[PartPlace(id: "cockpit", block: "queue")], .some(.object(["app": .string("queue")])))
    }

    /// herdr's defaults: the right edge, the middle; and `part` from before M1 is still read.
    func testLeftOutKeysAreHerdrsDefaults() throws {
        let float = try XCTUnwrap(try layout(window(#"[ { "id": "team", "content": { "part": "team" } } ]"#)).root.float(id: "team"))
        XCTAssertEqual(float.edge, .right)
        XCTAssertEqual(float.align, .center)
        XCTAssertNil(float.peek)
        XCTAssertFalse(float.isDrawer)
        // `peek` on the top or the bottom is no drawer, as herdr's.
        let top = try XCTUnwrap(try layout(window(#"[ { "id": "t", "content": { "mod": "t" }, "edge": "top", "peek": 44 } ]"#)).root.float(id: "t"))
        XCTAssertFalse(top.isDrawer)
    }

    func testAFloatingEntryIsReadStrictly() {
        let node = "not a layout this Coral reads: "
        XCTAssertEqual(why(window(#"{ "id": "q" }"#)), node + "floating is a list: [ { \"id\": …, \"content\": { \"mod\": … } } ]")
        XCTAssertEqual(why(window(#"[ { "content": { "mod": "q" } } ]"#)), node + "a floating entry needs \"id\": a name in quotes")
        XCTAssertEqual(why(window(#"[ { "id": "Q", "content": { "mod": "q" } } ]"#)),
                       node + "a floating entry's id is lowercase letters, digits and dashes, 40 at most")
        XCTAssertEqual(why(window(#"[ { "id": "q", "content": "coral/search" } ]"#)),
                       node + "the floating \"q\" needs \"content\": { \"mod\": \"<folder>\" }; only a mod floats")
        XCTAssertEqual(why(window(#"[ { "id": "q", "content": { "agent": "focused" } } ]"#)),
                       node + "\"agent\" is not something a floating entry's content says: mod, props")
        XCTAssertEqual(why(window(#"[ { "id": "q", "content": { "mod": "q" }, "edge": "middle" } ]"#)), node + "edge is top, right, bottom or left")
        XCTAssertEqual(why(window(#"[ { "id": "q", "content": { "mod": "q" }, "align": "left" } ]"#)), node + "align is start, center or end")
        XCTAssertEqual(why(window(#"[ { "id": "q", "content": { "mod": "q" }, "peek": 2 } ]"#)), node + "peek is a number of points, 8 to 240")
        XCTAssertEqual(why(window(#"[ { "id": "q", "content": { "mod": "q" }, "x": 2 } ]"#)),
                       node + "\"x\" is not something a floating entry says: id, content, edge, align, peek, hidden")
        let five = (1...5).map { #"{ "id": "q\#($0)", "content": { "mod": "q" } }"# }.joined(separator: ", ")
        XCTAssertEqual(why(window("[ \(five) ]")), node + "4 mods float over one node at most")
        // One name space with the nodes: a command finds either by its id.
        XCTAssertEqual(why(window(#"[ { "id": "body", "content": { "mod": "q" } } ]"#)),
                       "the block \"main\": another node or floating entry has the id \"body\"")
        XCTAssertFalse(LayoutNode.notYet.contains("floating"))
    }

    // MARK: Where it sits

    func testItSitsOnItsEdgeAndThirdTwelvePointsIn() {
        let node = CGRect(x: 100, y: 50, width: 1000, height: 600), size = CGSize(width: 200, height: 100)
        func at(_ edge: LayoutFloat.Edge, _ align: LayoutFloat.Align) -> CGRect {
            LayoutFloat.frame(size: size, edge: edge, align: align, in: node)
        }
        XCTAssertEqual(at(.right, .center), CGRect(x: 888, y: 300, width: 200, height: 100))
        XCTAssertEqual(at(.right, .start), CGRect(x: 888, y: 62, width: 200, height: 100))
        XCTAssertEqual(at(.left, .end), CGRect(x: 112, y: 538, width: 200, height: 100))
        XCTAssertEqual(at(.top, .center), CGRect(x: 500, y: 62, width: 200, height: 100))
        XCTAssertEqual(at(.bottom, .end), CGRect(x: 888, y: 538, width: 200, height: 100))
        // Larger than its node's room: held to it.
        XCTAssertEqual(LayoutFloat.frame(size: CGSize(width: 2000, height: 50), edge: .top, align: .start, in: node),
                       CGRect(x: 112, y: 62, width: 976, height: 50))
    }

    /// herdr's own tests for `snap`, to the point.
    func testADropSpringsToTheNearestEdgeAndThirdAsHerdrs() {
        let node = CGRect(x: 0, y: 0, width: 1200, height: 800)
        func snap(_ x: CGFloat, _ y: CGFloat) -> [String] {
            let (edge, align) = LayoutFloat.snap(CGPoint(x: x, y: y), in: node)
            return [edge.rawValue, align.rawValue]
        }
        XCTAssertEqual(snap(10, 400), ["left", "center"])
        XCTAssertEqual(snap(1190, 20), ["right", "start"])
        XCTAssertEqual(snap(600, 5), ["top", "center"])
        XCTAssertEqual(snap(1000, 790), ["bottom", "end"])
        XCTAssertEqual(snap(-50, 900)[1], "end")
        // Measured from the node's own corner, wherever it is in the window.
        XCTAssertEqual(LayoutFloat.snap(CGPoint(x: 310, y: 420), in: CGRect(x: 300, y: 20, width: 1200, height: 800)).0, .left)
    }

    func testADrawerShowsItsPeekClosedAndAllOfItOpen() {
        XCTAssertEqual(LayoutFloat.cut(width: 264, peek: 44, open: 0), 44)
        XCTAssertEqual(LayoutFloat.cut(width: 264, peek: 44, open: 0.5), 154)
        XCTAssertEqual(LayoutFloat.cut(width: 264, peek: 44, open: 1), 264)
        // A mod narrower than its peek shows whole.
        XCTAssertEqual(LayoutFloat.cut(width: 30, peek: 44, open: 0), 30)
    }

    /// The solver notes each node's room with what floats over it; a hidden entry and a hidden node float nothing.
    func testTheSolverGivesEachFloatItsNodesRoom() throws {
        let measures = LayoutFrames.Measures(gap: WorkspaceView.gap, bar: TopBar.height, tabBar: 0, statusBar: 0,
                                             sidebar: Sidebar.width, inspector: 0)
        let onMain = try layout(window(cockpit))
        let frames = LayoutFrames(onMain.root, size: size, measures: measures)
        XCTAssertEqual(frames.floats.map(\.floating), [onMain.root.floats.map(\.float)])
        XCTAssertEqual(frames.floats.first?.room, frames[.canvas])
        let onRow = try layout(window(cockpit, on: "body"))
        XCTAssertEqual(LayoutFrames(onRow.root, size: size, measures: measures).floats.first?.path, [1])
        let hidden = try layout(window(#"[ { "id": "q", "content": { "mod": "q" }, "hidden": true } ]"#))
        XCTAssertTrue(LayoutFrames(hidden.root, size: size, measures: measures).floats.isEmpty)
    }

    /// Found by the security review: a float on the root (as the gallery's are) floated over the whole window, Coral's
    /// bar and sidebar too. Its room is what the window leaves beside them.
    func testAFloatNeverReachesCoralsBarOrSidebar() throws {
        let measures = LayoutFrames.Measures(gap: WorkspaceView.gap, bar: TopBar.height, tabBar: 0, statusBar: 0,
                                             sidebar: Sidebar.width, inspector: 0)
        let root = #"{ "id": "root", "type": "row", "floating": \#(cockpit), "children": [ \#(side), { "type": "column", "children": [ \#(bar), { "id": "main", "type": "block", "content": "coral/canvas" } ] } ] }"#
        let frames = LayoutFrames(try layout(root).root, size: size, measures: measures)
        let room = try XCTUnwrap(frames.floats.first?.room)
        for piece in [LayoutElement.topBar, .sidebar] {
            XCTAssertFalse(room.intersects(try XCTUnwrap(frames[piece])), "\(piece)")
        }
        XCTAssertTrue(room.contains(try XCTUnwrap(frames[.canvas])))
        // A panel as large as it can be stays in that room.
        XCTAssertTrue(room.contains(LayoutFloat.frame(size: CGSize(width: 4000, height: 4000), edge: .top, align: .start, in: room)))
    }

    func testTheSpotsMarksAreTwelveWithTheTargetLonger() {
        let room = CGRect(x: 0, y: 0, width: 900, height: 600)
        let target = LayoutClicks.Spot.Place(edge: .right, align: .center)
        let marks = YoursFloatSpots.marks(in: room, target: target)
        XCTAssertEqual(Set(marks.map(\.spot)).count, 12)
        XCTAssertEqual(marks.first { $0.spot == target }?.rect, CGRect(x: 890, y: 278, width: 4, height: 44))
        for mark in marks { XCTAssertTrue(room.contains(mark.rect), "\(mark.spot)") }
        XCTAssertEqual(YoursFloat.words(target), "right edge, middle")
        XCTAssertEqual(YoursFloat.words(.init(edge: .bottom, align: .start)), "bottom edge, left end")
    }

    // MARK: Kept over the file

    func testADraggedSpotIsKeptOverTheFileAndTheFileWins() throws {
        let file = try layout(window(cockpit))
        var clicks = LayoutClicks()
        try clicks.record(.place("queue", .left, .end), over: file)
        let shown = clicks.applied(to: file)
        XCTAssertEqual(shown.root.float(id: "queue").map { [$0.edge.rawValue, $0.align.rawValue] }, ["left", "end"])
        // Kept beside the layouts and read back.
        let data = try XCTUnwrap(clicks.kept)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains(#""edge" : "left""#))
        XCTAssertEqual(LayoutClicks(kept: data, over: file), clicks)
        // Back where the file puts it: no click.
        try clicks.record(.place("queue", .right, .center), over: file)
        XCTAssertTrue(clicks.isEmpty)
        // An edit to the file's spot wins over the kept one.
        let edited = try layout(window(cockpit.replacingOccurrences(of: #""align": "center""#, with: #""align": "start""#)))
        XCTAssertEqual(LayoutClicks(kept: data, over: edited).applied(to: edited).root.float(id: "queue")?.align, .start)
        // Only a floating mod has a spot.
        XCTAssertThrowsError(try clicks.record(.place("main", .left, .end), over: file))
    }

    func testShowHideAndToggleTakeAFloatingModByItsID() throws {
        let file = try layout(window(cockpit))
        var clicks = LayoutClicks()
        try clicks.record(.hide("queue"), over: file)
        XCTAssertEqual(clicks.applied(to: file).root.float(id: "queue")?.hidden, true)
        try clicks.record(.toggle("queue"), over: file)
        XCTAssertTrue(clicks.isEmpty)
        // From a mod's button, in herdr's own words.
        let action = PartAction("layout.toggle", args: ["id": .string("queue")])
        XCTAssertEqual(LayoutClicks.Change(action), .toggle("queue"))
    }

    /// Taken out of the window by its menu: the layout without it, and the rest as it was.
    func testRemovingAFloatingModLeavesTheRest() throws {
        let file = try layout(window(cockpit))
        let without = try XCTUnwrap(file.removingFloat("queue"))
        XCTAssertTrue(without.root.floats.isEmpty)
        XCTAssertNil(without.slot(of: "cockpit"))
        XCTAssertNil(file.removingFloat("nothing"))
        // ⌘K's "Move to" and "out of the window" find it by its mod, as any view's.
        XCTAssertTrue(file.removing("cockpit").root.floats.isEmpty)
        let moved = try file.moving("cockpit", to: .sidebar)
        XCTAssertTrue(moved.root.floats.isEmpty)
        XCTAssertEqual(moved.slot(of: "cockpit"), .sidebar)
    }

    /// A tree shaped as the window a list means, with a floating mod, is a tree: the float is drawn.
    func testAFloatMakesAListsShapedTreeATree() {
        let lists = LayoutNode.lists([.sidebar, .canvas, .inspector])
        XCTAssertNotNil(lists.listColumns)
        let floating = lists.mapped { node, _ in
            if node.kind == .block(.canvas) { node.floating = [LayoutFloat(id: "q", view: LayoutView("q"))] }
        }
        XCTAssertNil(floating.listColumns)
    }

    // MARK: What the mod reads

    func testThePlacementAMODReadsIsTheGuidesFields() throws {
        let model = WorkspaceModel(source: SampleWorkspace())
        let data = PartData.floating(model, project: nil, dark: true, props: nil, edge: .left, align: .end, hovered: true, dragging: false)
        guard case .object(let fields) = data, case .object(let placement)? = fields["placement"] else { return XCTFail("no placement") }
        XCTAssertEqual(fields["slot"], .string("floating"))
        XCTAssertEqual(Set(placement.keys), Set(PartGuide.placementFields.map(\.name)))
        XCTAssertEqual(placement["vertical"], .bool(true))
        var template = Array((NSTemporaryDirectory() + "float.XXXXXX").utf8CString)
        let root = URL(fileURLWithPath: try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) }))
        defer { try? FileManager.default.removeItem(at: root) }
        let guide = PartGuide.agentsMarkdown(PartFiles.guideHost(for: ConfigFolder(url: root.appendingPathComponent("Config"))))
        XCTAssertTrue(guide.contains("`\"peek\"` on the left or the right edge, 8 to 240"), guide)
    }
}
