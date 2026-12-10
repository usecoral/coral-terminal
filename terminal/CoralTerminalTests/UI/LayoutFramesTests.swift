import XCTest
@testable import CoralTerminal

/// P4.2 step L2, the pure part: a layout's tree solved into a frame for every block. For the window an `api: 1`
/// file means, the frames are the ones the window drew before the tree, to the point; the arrangements a list can't
/// say (Figma T1, T2 and P5) follow the same rules.
@MainActor
final class LayoutFramesTests: XCTestCase {
    private let gap = WorkspaceView.gap
    private let size = CGSize(width: 1320, height: 812)

    private func measures(sidebar: CGFloat = Sidebar.width, inspector: CGFloat = WorkspaceView.inspectorWidth,
                          tabBar: CGFloat = 0, statusBar: CGFloat = 0, windowButtons: Bool = true) -> LayoutFrames.Measures {
        .init(gap: gap, bar: TopBar.height, tabBar: tabBar, statusBar: statusBar, sidebar: sidebar, inspector: inspector,
              windowButtons: windowButtons, sidebarWide: sidebar != AgentRail.width)
    }

    // MARK: The window as it was

    /// Every order of the columns, each open or closed, with and without each strip: the same frames
    /// `LayoutColumns` gives, and the bar and the strips where the window put them.
    func testAListsWindowIsWhereItWasToThePoint() throws {
        let orders: [[LayoutElement]] = [
            [.sidebar, .canvas, .inspector], [.canvas, .inspector, .sidebar], [.inspector, .canvas, .sidebar],
            [.sidebar, .inspector, .canvas], [.canvas, .inspector], [.canvas, .sidebar], [.canvas],
        ]
        var compared = 0
        for order in orders {
            for inspector: CGFloat in [WorkspaceView.inspectorWidth, 0] {
                for sidebar: CGFloat in [Sidebar.width, AgentRail.width] {
                    for tabBar: CGFloat in [TabStrip.height, 0] {
                        for statusBar: CGFloat in [28, 40, 0] {
                            let top = TopBar.height + (tabBar > 0 ? tabBar + gap : 0)
                            let bottom = statusBar > 0 ? statusBar + gap : 0
                            let before = LayoutColumns(order, widths: [.sidebar: sidebar, .inspector: inspector], size: size,
                                                       gap: gap, top: top, bottom: bottom)
                            let frames = LayoutFrames(.lists(order), size: size,
                                                      measures: measures(sidebar: sidebar, inspector: inspector, tabBar: tabBar, statusBar: statusBar))
                            let what = "\(order.compactMap(\.name)) inspector \(inspector) sidebar \(sidebar) tabs \(tabBar) status \(statusBar)"
                            for column in order {
                                XCTAssertEqual(frames[column], before[column], "\(column.name ?? "") in \(what)")
                            }
                            XCTAssertEqual(frames.canvasAndInspector, before.canvasAndInspector, what)
                            XCTAssertEqual(frames[.topBar], CGRect(x: 0, y: 0, width: size.width, height: TopBar.height), what)
                            XCTAssertEqual(frames[.tabBar], CGRect(x: gap, y: TopBar.height, width: size.width - 2 * gap, height: tabBar), what)
                            XCTAssertEqual(frames[.statusBar],
                                           CGRect(x: gap, y: size.height - gap - statusBar, width: size.width - 2 * gap, height: statusBar),
                                           what)
                            compared += 1
                        }
                    }
                }
            }
        }
        XCTAssertEqual(compared, 7 * 2 * 2 * 2 * 3)
        XCTAssertTrue(LayoutFrames(.lists([.canvas]), size: size, measures: measures()).blocks.isEmpty)
    }

    /// The built-in layouts through the solver, with the measures the window uses for each.
    func testCoralsOwnTwoLayouts() throws {
        let coral = LayoutFrames(CoralLayout.coral.root, size: size, measures: measures())
        XCTAssertEqual(coral[.sidebar], CGRect(x: gap, y: TopBar.height, width: Sidebar.width, height: size.height - TopBar.height - gap))
        XCTAssertEqual(try XCTUnwrap(coral[.canvas]).minX, gap + Sidebar.width + gap)
        XCTAssertEqual(try XCTUnwrap(coral[.inspector]).maxX, size.width - gap)
        let top = LayoutFrames(CoralLayout.tabsOnTop.root, size: size, measures: measures(tabBar: TabStrip.height))
        XCTAssertNil(top[.sidebar])
        XCTAssertEqual(try XCTUnwrap(top[.canvas]).minY, TopBar.height + LayoutTabBar.room(CoralLayout.tabsOnTop.tabbar))
        XCTAssertEqual(try XCTUnwrap(top[.canvas]).minX, gap)
    }

    // MARK: Arrangements a list can't say

    private func tree(_ root: String) throws -> LayoutNode { try layout(root).root }

    private func layout(_ root: String, more: String = "") throws -> CoralLayout {
        try CoralLayout.load(Data("""
            { "name": "x", "api": 2, "root": \(root),
              "sidebar": ["coral/tabs", "coral/projects"],
              "topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] }\(more) }
            """.utf8))
    }

    /// Figma T1: the sidebar's column runs the window's full height and leaves the window buttons their room; the
    /// bar is over the work area only.
    func testASidebarTheWindowsFullHeight() throws {
        let root = try tree("""
            { "type": "row", "children": [
                { "type": "block", "content": "coral/sidebar" },
                { "type": "column", "children": [
                  { "type": "block", "content": "coral/topbar" },
                  { "type": "row", "children": [
                    { "type": "block", "content": "coral/canvas" }, { "type": "block", "content": "coral/inspector" } ] } ] } ] }
            """)
        let frames = LayoutFrames(root, size: size, measures: measures())
        let work = gap + Sidebar.width + gap
        XCTAssertEqual(frames[.sidebar], CGRect(x: gap, y: TopBar.height, width: Sidebar.width, height: size.height - TopBar.height - gap),
                       "under the window buttons, to the window's foot")
        XCTAssertEqual(frames[.topBar], CGRect(x: work, y: 0, width: size.width - work, height: TopBar.height), "over the work area only")
        XCTAssertEqual(frames[.canvas], CGRect(x: work, y: TopBar.height, width: size.width - work - gap - WorkspaceView.inspectorWidth - gap,
                                               height: size.height - TopBar.height - gap))
        XCTAssertEqual(frames[.inspector], CGRect(x: size.width - gap - WorkspaceView.inspectorWidth, y: TopBar.height,
                                                  width: WorkspaceView.inspectorWidth, height: size.height - TopBar.height - gap))
        // In full screen there are no window buttons: the sidebar starts a gap under the window's top.
        let full = LayoutFrames(root, size: size, measures: measures(windowButtons: false))
        XCTAssertEqual(full[.sidebar], CGRect(x: gap, y: gap, width: Sidebar.width, height: size.height - 2 * gap))
        // The same frames as Coral's own but for the bar: one line of the file changed, nothing else moved.
        let own = LayoutFrames(CoralLayout.coral.root, size: size, measures: measures())
        for piece in [LayoutElement.sidebar, .canvas, .inspector] { XCTAssertEqual(frames[piece], own[piece]) }
    }

    /// Figma T2: the root's two children swapped. The sidebar starts at the window's top edge; the bar keeps the
    /// corner with the window buttons.
    func testTheSameWithTheSidebarOnTheRight() throws {
        let root = try tree("""
            { "type": "row", "children": [
                { "type": "column", "children": [
                  { "type": "block", "content": "coral/topbar" },
                  { "type": "row", "children": [
                    { "type": "block", "content": "coral/canvas" }, { "type": "block", "content": "coral/inspector" } ] } ] },
                { "type": "block", "content": "coral/sidebar" } ] }
            """)
        let frames = LayoutFrames(root, size: size, measures: measures(inspector: 0))
        let side = size.width - gap - Sidebar.width
        XCTAssertEqual(frames[.sidebar], CGRect(x: side, y: gap, width: Sidebar.width, height: size.height - 2 * gap))
        XCTAssertEqual(frames[.topBar], CGRect(x: 0, y: 0, width: side - gap, height: TopBar.height))
        XCTAssertEqual(frames[.canvas], CGRect(x: gap, y: TopBar.height, width: side - 2 * gap, height: size.height - TopBar.height - gap))
        XCTAssertEqual(frames[.inspector], CGRect(x: side - gap, y: TopBar.height, width: 0, height: size.height - TopBar.height - gap),
                       "closed: empty, where it would open")
    }

    /// Figma P5, Cockpit: the strip under the canvas only, the sidebar on the right. The sidebar's width stays the
    /// window's own whatever the file gives it, until sizes can be set by hand (L4).
    func testCockpitsStripIsUnderTheCanvasOnly() throws {
        let root = try CoralLayout.load(Data("""
            { "name": "cockpit", "api": 2, "root": { "type": "column", "children": [
                { "type": "block", "content": "coral/topbar" },
                { "type": "row", "children": [
                  { "type": "column", "children": [
                    { "type": "block", "content": "coral/canvas" },
                    { "type": "block", "content": "coral/statusbar" } ] },
                  { "type": "block", "size": { "px": 300 }, "content": "coral/sidebar" } ] } ] },
              "sidebar": ["coral/tabs", "coral/projects"],
              "topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] },
              "statusbar": [{ "mod": "cockpit-status" }] }
            """.utf8)).root
        let strip: CGFloat = 28
        let frames = LayoutFrames(root, size: size, measures: measures(statusBar: strip))
        // The file's own 300 points (L4: until then the sidebar kept the window's own width whatever a file said).
        let side = size.width - gap - 300
        XCTAssertEqual(frames[.sidebar], CGRect(x: side, y: TopBar.height, width: 300, height: size.height - TopBar.height - gap),
                       "the file's 300, not the window's own width")
        XCTAssertEqual(LayoutFrames(root, size: size, measures: measures(sidebar: AgentRail.width, statusBar: strip))[.sidebar]?.width,
                       AgentRail.width, "folded, it is the rail")
        XCTAssertEqual(frames[.canvas], CGRect(x: gap, y: TopBar.height, width: side - 2 * gap,
                                               height: size.height - TopBar.height - gap - strip - gap))
        XCTAssertEqual(frames[.statusBar], CGRect(x: gap, y: size.height - gap - strip, width: side - 2 * gap, height: strip),
                       "as wide as the canvas, not the window")
        // With nothing in the strip it takes no room and the canvas has it.
        let empty = LayoutFrames(root, size: size, measures: measures())
        XCTAssertEqual(try XCTUnwrap(empty[.canvas]).maxY, size.height - gap)
        XCTAssertEqual(try XCTUnwrap(empty[.statusBar]).height, 0)
    }

    // MARK: Sizes, hidden, stacks

    func testWeightsMinAndMaxShareWhatIsLeft() {
        func lengths(_ asks: [(LayoutSize, Double?, Double?)], _ free: CGFloat) -> [CGFloat] {
            LayoutFrames.lengths(asks, in: free)
        }
        XCTAssertEqual(lengths([(.weight(3), nil, nil), (.weight(2), nil, nil)], 1000), [600, 400], "the Crew Board's wall and van")
        XCTAssertEqual(lengths([(.px(262), nil, nil), (.weight(1), nil, nil)], 1000), [262, 738])
        XCTAssertEqual(lengths([(.weight(3), nil, nil), (.weight(2), 420, nil)], 900), [480, 420], "a min is kept and the rest shares again")
        XCTAssertEqual(lengths([(.weight(1), nil, 200), (.weight(1), nil, nil), (.weight(1), nil, nil)], 900), [200, 350, 350])
        XCTAssertEqual(lengths([(.px(500), nil, 300), (.weight(1), nil, nil)], 900), [300, 600], "points are held to max too")
        XCTAssertEqual(lengths([(.px(700), nil, nil), (.px(700), nil, nil), (.weight(1), nil, nil)], 900), [700, 700, 0],
                       "nothing left is nothing, never less")
        XCTAssertEqual(lengths([], 900), [])
        // What a max leaves over goes to the others, and a min is not set before a max that outweighs it.
        XCTAssertEqual(lengths([(.weight(1), 300, nil), (.weight(1), nil, 100)], 500), [400, 100])
        XCTAssertEqual(lengths([(.weight(1), 480, nil), (.weight(0.01), nil, nil), (.weight(1.19), nil, 1)], 968).map { $0.rounded() }, [957, 10, 1])
    }

    /// No child gets less in a larger window, whatever the weights, minimums and maximums: so what has its room in
    /// the smallest window has it in every one (`LayoutRoom`).
    func testNoChildGetsLessInALargerWindow() {
        var seed: UInt64 = 0x5EED
        func next(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(bound))
        }
        for _ in 0..<400 {
            let asks = (0..<(1 + next(5))).map { _ -> (LayoutSize, Double?, Double?) in
                let room: LayoutSize = next(4) == 0 ? .px(Double(20 + next(600))) : .weight([0.01, 0.5, 1, 2, 3][next(5)])
                let min = next(3) == 0 ? Double(next(500)) : nil
                let max = next(3) == 0 ? (min ?? 0) + Double(1 + next(600)) : nil
                return (room, min, max)
            }
            var before = LayoutFrames.lengths(asks, in: 200)
            for free in stride(from: 250.0, through: 4000, by: 50) {
                let now = LayoutFrames.lengths(asks, in: free)
                for index in asks.indices { XCTAssertGreaterThanOrEqual(now[index] + 0.001, before[index], "\(asks) at \(free)") }
                before = now
            }
        }
    }

    // MARK: What the window can show (LayoutRoom)

    private let bar = #"{ "type": "block", "content": "coral/topbar" }"#
    private let side = #"{ "type": "block", "content": "coral/sidebar" }"#
    private let canvas = #"{ "type": "block", "content": "coral/canvas" }"#

    func testATreeThatPushesWhatMustShowOffTheWindowOrUnderAnotherPieceIsRefused() throws {
        func problem(_ root: String, more: String = "") throws -> String? { LayoutRoom.problem(try layout(root, more: more)) }
        // Sound trees: Figma T1 and Cockpit.
        XCTAssertNil(try problem(#"{ "type": "row", "children": [ \#(side), { "type": "column", "children": [ \#(bar), \#(canvas) ] } ] }"#))
        XCTAssertNil(try problem(#"{ "type": "column", "children": [ \#(bar), { "type": "row", "children": [ \#(canvas), \#(side) ] } ] }"#))
        // A neighbor that asks for more than the window pushes the bar and the sidebar off its edge.
        XCTAssertEqual(try problem(#"{ "type": "row", "children": [ { "type": "block", "size": { "px": 5000 }, "content": "coral/canvas" }, { "type": "column", "size": { "px": 480 }, "children": [ \#(bar), \#(side) ] } ] }"#),
                       "in the smallest window (1000 × 600) coral/canvas is pushed off the window: something beside it asks for more room than there is")
        XCTAssertNotNil(try problem(#"{ "type": "row", "children": [ \#(side), { "type": "column", "children": [ \#(bar), { "type": "block", "min": 5000, "content": "coral/canvas" } ] } ] }"#))
        // A canvas wider than its own cell lies over the sidebar.
        XCTAssertEqual(try problem(#"{ "type": "row", "children": [ { "type": "row", "size": { "px": 300 }, "children": [ { "type": "block", "size": { "px": 900 }, "content": "coral/canvas" } ] }, { "type": "column", "children": [ \#(bar), \#(side) ] } ] }"#),
                       "in the smallest window (1000 × 600) coral/canvas and coral/sidebar are drawn over each other: something asks for more room than there is")
        // The bar anywhere but along the window's top: its lists would open under the window's foot.
        XCTAssertEqual(try problem(#"{ "type": "column", "children": [ { "type": "row", "children": [ \#(side), \#(canvas) ] }, \#(bar) ] }"#),
                       "coral/topbar is not at the window's top: this Coral draws it only there yet")
        // A sidebar in a column narrower than it draws would be cut off by its neighbor.
        XCTAssertEqual(try problem(#"{ "type": "row", "children": [ { "type": "column", "size": { "px": 80 }, "children": [ \#(side) ] }, { "type": "column", "children": [ \#(bar), \#(canvas) ] } ] }"#),
                       "in the smallest window (1000 × 600) coral/sidebar gets 80 × 548 points and needs 200 × 240")
        // The sidebar under the canvas: its hover card and the composer open sideways.
        XCTAssertEqual(try problem(#"{ "type": "column", "children": [ \#(bar), \#(canvas), \#(side) ] }"#),
                       "coral/sidebar is above or under coral/canvas: this Coral draws it only beside it yet")
        // A hidden canvas (P8.11, decided 2026-11-24): needs you stays on screen and picking a tab shows it again, by
        // its id; with none, nothing could, and it is refused.
        XCTAssertNil(try problem(#"{ "type": "column", "children": [ \#(bar), { "type": "row", "children": [ \#(side), { "id": "main", "type": "block", "hidden": true, "content": "coral/canvas" } ] } ] }"#))
        XCTAssertEqual(try problem(#"{ "type": "column", "children": [ \#(bar), { "type": "row", "children": [ \#(side), { "type": "block", "hidden": true, "content": "coral/canvas" } ] } ] }"#),
                       "coral/canvas can't be brought back on screen: give each hidden node and stack face on the way to it an id")
        // Weights that leave the bar a sliver, in the smallest window as in any other.
        XCTAssertEqual(try problem(#"{ "type": "row", "children": [ { "type": "block", "min": 480, "content": "coral/canvas" }, { "type": "column", "size": { "weight": 0.01 }, "children": [ \#(bar), \#(side) ] }, { "type": "block", "size": { "weight": 1.19 }, "max": 1, "content": "coral/inspector" } ] }"#),
                       "in the smallest window (1000 × 600) coral/topbar gets 9 × 44 points and needs 480 × 44")
        // A strip squeezed over the bar.
        XCTAssertNotNil(try problem(#"{ "type": "column", "children": [ { "type": "column", "size": { "px": 1 }, "children": [ { "type": "block", "content": "coral/tabbar" } ] }, \#(bar), { "type": "row", "children": [ \#(side), \#(canvas) ] } ] }"#,
                                    more: #", "tabbar": ["coral/tab-strip"]"#))
    }

    func testClosedAndEmptyPiecesTakeNoRoomAlongEitherWay() throws {
        // A closed inspector under the canvas, an empty strip beside it: the canvas has all of it.
        let root = try tree(#"{ "type": "column", "children": [ \#(bar), { "type": "row", "children": [ \#(side), { "type": "column", "children": [ \#(canvas), { "type": "block", "content": "coral/inspector" } ] }, { "type": "block", "content": "coral/statusbar" } ] } ] }"#)
        let frames = LayoutFrames(root, size: size, measures: measures(inspector: 0))
        XCTAssertEqual(frames[.canvas], CGRect(x: gap + Sidebar.width + gap, y: TopBar.height, width: size.width - Sidebar.width - 3 * gap,
                                               height: size.height - TopBar.height - gap))
        XCTAssertEqual(frames[.inspector]?.height, 0)
        XCTAssertEqual(frames[.statusBar]?.width, 0)
    }

    func testTheWindowButtonsRoomIsKeptOnlyUnderACard() throws {
        // A column whose first child's corner piece is the bar: the bar knows the buttons, no room is added over it.
        let root = try tree(#"{ "type": "column", "children": [ { "type": "row", "size": { "px": 300 }, "children": [ { "type": "column", "children": [ \#(bar), \#(canvas) ] }, \#(side) ] }, { "type": "block", "content": "coral/inspector" } ] }"#)
        let frames = LayoutFrames(root, size: size, measures: measures())
        XCTAssertEqual(frames[.topBar]?.minY, 0)
        XCTAssertEqual(frames[.sidebar], CGRect(x: size.width - gap - Sidebar.width, y: gap, width: Sidebar.width, height: 300),
                       "the card is as tall as the file asks, a gap under the window's top")
        XCTAssertEqual(frames[.canvas]?.maxY, 300 + gap, "the gap the sidebar keeps, not the 44 of the buttons' room")
        // The bar's own room for them: all of it in the corner, what reaches into it beside the corner, none elsewhere.
        XCTAssertEqual(TopBar.leadingRoom(for: CGRect(x: 0, y: 0, width: 900, height: 44)), TopBar.lightsWidth)
        XCTAssertEqual(TopBar.leadingRoom(for: CGRect(x: 17, y: 0, width: 900, height: 44)), TopBar.lightsWidth - 17)
        XCTAssertEqual(TopBar.leadingRoom(for: CGRect(x: 268, y: 0, width: 900, height: 44)), TopBar.fullScreenLeading)
        XCTAssertEqual(TopBar.leadingRoom(for: CGRect(x: 0, y: 300, width: 900, height: 44)), TopBar.fullScreenLeading)
    }

    func testHiddenNodesAndAStacksOtherFacesTakeNoRoom() throws {
        let root = try tree("""
            { "type": "column", "children": [
                { "type": "block", "content": "coral/topbar" },
                { "type": "row", "children": [
                  { "type": "block", "content": "coral/sidebar" },
                  { "id": "screen", "type": "stack", "active": "tab", "children": [
                    { "id": "board", "type": "block", "content": { "mod": "board", "props": { "view": "overview" } } },
                    { "id": "tab", "type": "block", "content": "coral/canvas" } ] },
                  { "type": "block", "size": { "weight": 1 }, "hidden": true, "content": { "mod": "notes" } },
                  { "type": "block", "hidden": true, "content": "coral/inspector" } ] } ] }
            """)
        let frames = LayoutFrames(root, size: size, measures: measures())
        XCTAssertEqual(try XCTUnwrap(frames[.canvas]).maxX, size.width - gap, "the hidden ones leave no room and no gap")
        XCTAssertNil(frames[.inspector], "hidden has no frame at all")
        XCTAssertTrue(frames.blocks.isEmpty, "the stack's other face and the hidden view are not placed")
        // The other face showing: the view has the canvas's place, by its path in the tree.
        var other = root
        guard case .column(var rows) = other.kind, case .row(var columns) = rows[1].kind else { return XCTFail("shape") }
        columns[1].active = "board"
        rows[1].kind = .row(columns)
        other.kind = .column(rows)
        let shown = LayoutFrames(other, size: size, measures: measures())
        XCTAssertNil(shown[.canvas])
        XCTAssertEqual(shown.blocks.map(\.path), [[1, 1, 0]])
        XCTAssertEqual(shown.blocks.first?.frame, frames[.canvas])
        XCTAssertEqual(shown.blocks.first?.view.part, "board")
    }

    /// The Crew Board's body: a view three fifths wide beside a column with a title over the terminal.
    func testAViewAsAColumnAndAboveTheTerminal() throws {
        let root = try CoralLayout.load(Data("""
            { "name": "crew", "api": 2, "root": { "type": "column", "children": [
                { "type": "block", "content": "coral/topbar" }, { "type": "block", "content": "coral/tabbar" },
                { "type": "row", "children": [
                  { "type": "block", "size": { "weight": 3 }, "min": 280, "content": { "mod": "crew-board", "props": { "role": "wall" } } },
                  { "type": "column", "size": { "weight": 2 }, "min": 420, "children": [
                    { "type": "block", "size": { "px": 48 }, "content": { "mod": "crew-board", "props": { "role": "header" } } },
                    { "type": "block", "content": "coral/canvas" } ] } ] } ] },
              "topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] }, "tabbar": ["coral/tab-strip"] }
            """.utf8)).root
        // A width whose fifths are whole points, so the frames compare to the point.
        let size = CGSize(width: 1224, height: 700)
        let frames = LayoutFrames(root, size: size, measures: measures(tabBar: TabStrip.height))
        let top = TopBar.height + TabStrip.height + gap
        let free = size.width - 3 * gap
        XCTAssertEqual(frames.blocks.map { $0.view.props?["role"]?.string }, ["wall", "header"])
        XCTAssertEqual(frames.blocks[0].frame, CGRect(x: gap, y: top, width: free * 3 / 5, height: size.height - top - gap))
        XCTAssertEqual(frames.blocks[1].frame, CGRect(x: gap + free * 3 / 5 + gap, y: top, width: free * 2 / 5, height: 48))
        XCTAssertEqual(frames[.canvas], CGRect(x: gap + free * 3 / 5 + gap, y: top + 48 + gap, width: free * 2 / 5,
                                               height: size.height - top - 48 - gap - gap))
        // A narrow window: the van keeps its 420 and the wall gives way, down to its own 280.
        let narrow = LayoutFrames(root, size: CGSize(width: 900, height: 600), measures: measures(tabBar: TabStrip.height))
        XCTAssertEqual(try XCTUnwrap(narrow[.canvas]).width, 420)
        XCTAssertEqual(narrow.blocks[0].frame.width, 900 - 3 * gap - 420)
    }
}
