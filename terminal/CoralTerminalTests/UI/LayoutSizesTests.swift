import CoralKit
import CoralParts
import Darwin
import XCTest
@testable import CoralTerminal

/// P4.2 step L4 (docs/36 §10.10): sizes by hand. A row or a column draws a line between its children
/// (`divider`) and the room between two of them drags unless it says `"resizable": false`; what is dragged lies over
/// the file as a command's change does, an edit to the file wins, and all of it is kept beside the layouts
/// (`layouts/.state/`). Every test uses its own temp folder, never the person's.
@MainActor
final class LayoutSizesTests: XCTestCase {
    private let gap = WorkspaceView.gap
    private let size = CGSize(width: 1320, height: 812)
    private var root: URL!
    private var folder: ConfigFolder!
    private var toasts: [Toast] = []

    override func setUpWithError() throws {
        var template = Array((NSTemporaryDirectory() + "sizes.XXXXXX").utf8CString)
        root = URL(fileURLWithPath: try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) }))
            .appendingPathComponent("Coral Terminal", isDirectory: true)
        folder = ConfigFolder(url: root.appendingPathComponent("Parts", isDirectory: true))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    private func measures(sidebarWide: Bool = true, inspectorOpen: Bool = true, statusBar: CGFloat = 0) -> LayoutFrames.Measures {
        .init(gap: gap, bar: TopBar.height, tabBar: 0, statusBar: statusBar, sidebar: sidebarWide ? Sidebar.width : AgentRail.width,
              inspector: inspectorOpen ? WorkspaceView.inspectorWidth : 0, sidebarWide: sidebarWide)
    }

    private static let lists = #""sidebar": ["coral/tabs", "coral/projects"], "topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] }"#

    private func layout(_ root: String, name: String = "sized") throws -> CoralLayout {
        try CoralLayout.load(Data(#"{ "name": "\#(name)", "api": 2, "root": \#(root), \#(Self.lists) }"#.utf8))
    }

    private func why(_ root: String) -> String {
        do {
            _ = try layout(root)
            return ""
        } catch {
            return (error as? CoralLayout.LoadError)?.words ?? "\(error)"
        }
    }

    /// The sidebar the window's full height, the bar over a row of the canvas and the inspector: Figma T1, with what
    /// each test says on the root, on the work column and on the row under the bar.
    private func tree(root: String = "", work: String = "", body: String = "", side: String = "") -> String {
        """
        { "id": "root", "type": "row"\(root), "children": [
            { "id": "side", "type": "block"\(side), "content": "coral/sidebar" },
            { "id": "work", "type": "column"\(work), "children": [
              { "id": "bar", "type": "block", "content": "coral/topbar" },
              { "id": "body", "type": "row"\(body), "children": [
                { "id": "main", "type": "block", "content": "coral/canvas" },
                { "id": "inspector", "type": "block", "content": "coral/inspector" } ] } ] } ] }
        """
    }

    private func store() -> YoursLayout {
        let store = YoursLayout(folder: folder)
        store.available = { true }
        return store
    }

    private func make(_ store: YoursLayout, layout: CoralLayout? = nil, keeps: Bool = true) throws -> WorkspaceUI {
        let suite = "LayoutSizesTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let ui = WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), layout: layout ?? store.shown)
        let model = WorkspaceModel(source: SampleWorkspace())
        ui.actions = model.actions
        ui.partsAvailable = { true }
        ui.yoursLayout = store
        ui.toastSink = { [weak self] in self?.toasts.append($0) }
        ui.keepsLayoutClicks = keeps
        ui.restoreLayoutClicks()
        return ui
    }

    private func frames(_ ui: WorkspaceUI, sidebarWide: Bool = true, inspectorOpen: Bool = true) -> LayoutFrames {
        LayoutFrames(ui.layout.root, size: size, measures: measures(sidebarWide: sidebarWide, inspectorOpen: inspectorOpen))
    }

    private var state: URL { folder.url.appendingPathComponent("layouts/.state", isDirectory: true) }

    private func kept(_ name: String) -> String? {
        try? String(contentsOf: state.appendingPathComponent("\(name).json"), encoding: .utf8)
    }

    // MARK: What a file says

    func testADividerAndResizableAreReadAndWrittenBackAsSaid() throws {
        let read = try layout(tree(root: #", "divider": { "width": 2, "color": "accent" }"#, work: #", "resizable": false"#,
                                   body: ##", "divider": { "color": "#414868" }, "resizable": true"##))
        XCTAssertEqual(read.root.divider, .init(width: 2, color: .named("accent")))
        XCTAssertNil(read.root.resizable)
        let work = try XCTUnwrap(read.root.node(id: "work")), body = try XCTUnwrap(read.root.node(id: "body"))
        XCTAssertEqual(work.resizable, false)
        XCTAssertEqual(body.resizable, true)
        // Left out, a divider's line is one point of Coral's hairline, as a border's.
        XCTAssertEqual(try XCTUnwrap(body.divider).width, 1)
        XCTAssertEqual(try layout(tree(root: #", "divider": {}"#)).root.divider, .init(width: 1, color: .named("hairline")))
        // Through its own file text, and through the encoder.
        XCTAssertEqual(try CoralLayout.load(Data(read.fileText.utf8)).root, read.root)
        XCTAssertTrue(read.fileText.contains(#""divider": {"color":"accent","width":2}"#), read.fileText)
        XCTAssertTrue(read.fileText.contains(#""resizable": false"#), read.fileText)
        XCTAssertEqual(try JSONDecoder().decode(LayoutNode.self, from: JSONEncoder().encode(read.root)), read.root)
        for key in ["divider", "resizable"] { XCTAssertFalse(LayoutNode.notYet.contains(key), key) }
    }

    func testAWrongDividerOrResizableIsRefusedInWords() {
        let unread = "not a layout this Coral reads: "
        XCTAssertEqual(why(tree(root: #", "divider": 1"#)), unread + #"divider is { "width": 1, "color": "hairline" }"#)
        XCTAssertEqual(why(tree(root: #", "divider": { "width": 1, "colour": "accent" }"#)).hasPrefix(unread), true)
        XCTAssertEqual(why(tree(root: #", "divider": { "width": 65 }"#)), unread + "a divider's width is a number of points, 0 to 64")
        // herdr's own name for the line's color is answered with Coral's, as a border's is.
        XCTAssertTrue(why(tree(root: #", "divider": { "width": 1, "color": "border" }"#)).contains("hairline"))
        XCTAssertEqual(why(tree(root: #", "resizable": "no""#)), unread + "resizable is true or false")
        // Both are a row's or a column's: on anything else they would load and mean nothing.
        XCTAssertEqual(why(tree(side: #", "resizable": false"#)),
                       "the block \"side\": only a row or a column has resizable: it says whether the lines between its children drag")
        XCTAssertEqual(why(tree(side: #", "divider": { "width": 1 }"#)),
                       "the block \"side\": only a row or a column has divider: it is a line between children")
    }

    // MARK: Where the lines are

    func testADividerTakesItsWidthOfTheRoomBetweenChildren() throws {
        let plain = LayoutFrames(try layout(tree()).root, size: size, measures: measures())
        let lined = LayoutFrames(try layout(tree(root: #", "divider": { "width": 4, "color": "accent" }"#)).root, size: size, measures: measures())
        let side = try XCTUnwrap(plain[.sidebar]), canvas = try XCTUnwrap(plain[.canvas])
        XCTAssertEqual(lined[.sidebar], side)
        // The work column starts the line's width later, and everything in it is that much narrower.
        XCTAssertEqual(try XCTUnwrap(lined[.canvas]).minX, canvas.minX + 4)
        XCTAssertEqual(try XCTUnwrap(lined[.canvas]).width, canvas.width - 4)
        XCTAssertEqual(try XCTUnwrap(lined[.topBar]).minX, try XCTUnwrap(plain[.topBar]).minX + 4)
        // One line, in the middle of the room between the two (Coral's own 8 and its 4), the window's full height.
        XCTAssertEqual(lined.dividers, [.init(rect: CGRect(x: side.maxX + gap / 2, y: 0, width: 4, height: size.height),
                                              line: .init(width: 4, color: .named("accent")))])
        XCTAssertTrue(plain.dividers.isEmpty)
        // With no gap the line is all the room there is.
        let tiled = LayoutFrames(try layout(tree(body: #", "gap": 0, "divider": { "width": 1 }"#)).root, size: size, measures: measures())
        let main = try XCTUnwrap(tiled[.canvas]), inspector = try XCTUnwrap(tiled[.inspector])
        XCTAssertEqual(inspector.minX - main.maxX, 1)
        XCTAssertEqual(tiled.dividers.map(\.rect.minX), [main.maxX])
        // A line of no width is no line.
        XCTAssertTrue(LayoutFrames(try layout(tree(root: #", "divider": { "width": 0 }"#)).root, size: size, measures: measures()).dividers.isEmpty)
    }

    func testTheRoomBetweenTwoChildrenDragsUnlessTheFileOrThePieceSaysNot() throws {
        let frames = LayoutFrames(try layout(tree()).root, size: size, measures: measures())
        // The sidebar and the work column; the canvas and the inspector. Not the bar and the row under it: the
        // bar's height is Coral's.
        XCTAssertEqual(frames.handles.map(\.id), ["_.0", "_1_1.0"])
        let side = try XCTUnwrap(frames[.sidebar]), canvas = try XCTUnwrap(frames[.canvas]), inspector = try XCTUnwrap(frames[.inspector])
        let first = frames.handles[0], second = frames.handles[1]
        XCTAssertEqual(first, .init(path: [], before: 0, after: 1, across: true,
                                    rect: CGRect(x: side.maxX, y: 0, width: gap, height: size.height),
                                    lengthBefore: Sidebar.width, lengthAfter: size.width - Sidebar.width - 3 * gap))
        XCTAssertEqual(second.rect, CGRect(x: canvas.maxX, y: TopBar.height, width: gap, height: size.height - TopBar.height))
        XCTAssertEqual(second.lengthBefore, canvas.width)
        XCTAssertEqual(second.lengthAfter, inspector.width)
        // A row or a column that says so has none; its children's own lines still drag.
        let fixed = LayoutFrames(try layout(tree(root: #", "resizable": false"#)).root, size: size, measures: measures())
        XCTAssertEqual(fixed.handles.map(\.id), ["_1_1.0"])
        // Folded, the sidebar is its rail: the line beside it has nothing to give it.
        XCTAssertEqual(LayoutFrames(try layout(tree()).root, size: size, measures: measures(sidebarWide: false)).handles.map(\.id), ["_1_1.0"])
        // A closed inspector takes no room: there is no line beside it.
        XCTAssertEqual(LayoutFrames(try layout(tree()).root, size: size, measures: measures(inspectorOpen: false)).handles.map(\.id), ["_.0"])
        // With no room between two (a tiled look) the line is still wide enough to take hold of, over both edges.
        let tiled = LayoutFrames(try layout(tree(body: #", "gap": 0"#)).root, size: size, measures: measures())
        let seam = try XCTUnwrap(tiled[.canvas]).maxX
        XCTAssertEqual(try XCTUnwrap(tiled.handles.last).rect, CGRect(x: seam - 4, y: TopBar.height, width: 8, height: size.height - TopBar.height))
        // A column's own line moves down the window. Two views one over the other, beside the canvas.
        let stacked = try layout("""
            { "id": "root", "type": "column", "children": [
                { "id": "bar", "type": "block", "content": "coral/topbar" },
                { "id": "body", "type": "row", "children": [
                  { "id": "side", "type": "block", "content": "coral/sidebar" },
                  { "id": "main", "type": "block", "content": "coral/canvas" },
                  { "id": "notes", "type": "column", "size": { "px": 280 }, "children": [
                    { "id": "top", "type": "block", "content": { "mod": "notes" } },
                    { "id": "low", "type": "block", "content": { "mod": "todo" } } ] } ] },
                { "id": "strip", "type": "block", "content": "coral/statusbar" } ] }
            """)
        let down = LayoutFrames(stacked.root, size: size, measures: measures(statusBar: 28)).handles
        XCTAssertEqual(down.map(\.id), ["_1.0", "_1.1", "_1_2.0"], "none beside the bar, none beside the strip")
        XCTAssertEqual(down.map(\.across), [true, true, false])
    }

    /// The window an `api: 1` file means has its two lines, and stays that window with a width on its sidebar or its
    /// inspector: nothing is swapped for a tree as a line is dragged.
    func testCoralsOwnWindowHasItsLinesAndKeepsItsKindWithAWidth() throws {
        let own = CoralLayout.coral
        let frames = LayoutFrames(own.root, size: size, measures: measures())
        XCTAssertEqual(frames.handles.map(\.id), ["_2.0", "_2.1"])
        XCTAssertEqual(frames.handles.map(\.across), [true, true])
        var wide = own
        wide.root = own.root.mapped { node, _ in
            if node.kind == .block(.sidebar) { node.size = .px(320) }
            if node.kind == .block(.inspector) { node.size = .px(900) }
        }
        XCTAssertTrue(wide.isLists)
        XCTAssertEqual(wide.columns, own.columns)
        XCTAssertEqual(wide.root.sideWidth(of: .sidebar), 320)
        XCTAssertEqual(wide.root.sideWidth(of: .inspector), 480, "held to what it is read at")
        XCTAssertNil(own.root.sideWidth(of: .sidebar))
        let solved = LayoutFrames(wide.root, size: size, measures: measures())
        XCTAssertEqual(try XCTUnwrap(solved[.sidebar]).width, 320)
        XCTAssertEqual(try XCTUnwrap(solved[.inspector]).width, 480)
        XCTAssertEqual(try XCTUnwrap(solved[.canvas]).width, size.width - 320 - 480 - 4 * gap)
        // Folded, the sidebar is its rail whatever it was dragged to; closed, the inspector takes nothing.
        XCTAssertEqual(try XCTUnwrap(LayoutFrames(wide.root, size: size, measures: measures(sidebarWide: false))[.sidebar]).width, AgentRail.width)
        XCTAssertEqual(try XCTUnwrap(LayoutFrames(wide.root, size: size, measures: measures(inspectorOpen: false))[.inspector]).width, 0)
        // Anything else on a column, or a size on the canvas, is no longer that window.
        var other = own
        other.root = own.root.mapped { node, _ in
            if node.kind == .block(.canvas) { node.size = .px(600) }
        }
        XCTAssertFalse(other.isLists)
        var shared = own
        shared.root = own.root.mapped { node, _ in
            if node.kind == .block(.sidebar) { node.size = .weight(2) }
        }
        XCTAssertFalse(shared.isLists)
    }

    // MARK: What a drag gives

    func testADragGivesPointsToTheOneThatHasThemElseSharesToBoth() throws {
        // The sidebar's width is points, Coral's own or the file's: it takes the drag.
        let file = try layout(tree())
        let frames = LayoutFrames(file.root, size: size, measures: measures())
        XCTAssertEqual(LayoutResize.sizes(file.root, handle: frames.handles[0], by: 48, measures: measures()),
                       [.init(path: [0], size: .px(300))])
        // Before the inspector, the canvas has a share and the inspector points: the one after the line takes them.
        XCTAssertEqual(LayoutResize.sizes(file.root, handle: frames.handles[1], by: -52, measures: measures()),
                       [.init(path: [1, 1, 1], size: .px(300))])
        // Two that share: both take shares in the measure the line cuts them, and together what they had.
        let views = try layout("""
            { "id": "root", "type": "column", "children": [
                { "id": "bar", "type": "block", "content": "coral/topbar" },
                { "id": "body", "type": "row", "gap": 0, "children": [
                  { "id": "side", "type": "block", "content": "coral/sidebar" },
                  { "id": "main", "type": "block", "size": { "weight": 3 }, "content": "coral/canvas" },
                  { "id": "notes", "type": "block", "content": { "mod": "notes" } } ] } ] }
            """)
        let shared = LayoutFrames(views.root, size: size, measures: measures())
        let line = try XCTUnwrap(shared.handles.last)
        XCTAssertEqual(line.lengthBefore + line.lengthAfter, size.width - Sidebar.width - 2 * gap)
        let changes = try XCTUnwrap(LayoutResize.sizes(views.root, handle: line, by: -100, measures: measures()))
        XCTAssertEqual(changes.map(\.path), [[1, 1], [1, 2]])
        guard case .weight(let first) = changes[0].size, case .weight(let second) = changes[1].size else { return XCTFail("\(changes)") }
        XCTAssertEqual(first + second, 4, accuracy: 1e-9)
        XCTAssertEqual(first / second, Double((line.lengthBefore - 100) / (line.lengthAfter + 100)), accuracy: 1e-9)
        // Solved again, the line is where it was dragged to.
        var moved = views
        moved.root = views.root.mapped { node, path in
            if let change = changes.first(where: { $0.path == path }) { node.size = change.size }
        }
        XCTAssertEqual(try XCTUnwrap(LayoutFrames(moved.root, size: size, measures: measures()).handles.last).lengthBefore,
                       line.lengthBefore - 100, accuracy: 0.001)
    }

    func testADragIsHeldToEachOnesOwnBoundsAndTheSidesWidths() throws {
        let file = try layout(tree())
        let frames = LayoutFrames(file.root, size: size, measures: measures())
        func points(_ handle: Int, _ delta: CGFloat, in layout: CoralLayout = file, with frames: LayoutFrames = frames) -> Double? {
            guard case .px(let points)? = LayoutResize.sizes(layout.root, handle: frames.handles[handle], by: delta, measures: measures())?.first?.size
            else { return nil }
            return points
        }
        // The sidebar and the inspector between 200 and 480, however far the pointer goes.
        XCTAssertEqual(points(0, 5_000), 480)
        XCTAssertEqual(points(0, -5_000), 200)
        XCTAssertEqual(points(1, -5_000), 480)
        XCTAssertEqual(points(1, 5_000), 200)
        // A node's own `min` and `max`, the one after the line too (herdr holds the first one's only).
        let bounded = try layout("""
            { "id": "root", "type": "column", "children": [
                { "id": "bar", "type": "block", "content": "coral/topbar" },
                { "id": "body", "type": "row", "children": [
                  { "id": "side", "type": "block", "content": "coral/sidebar" },
                  { "id": "main", "type": "block", "content": "coral/canvas" },
                  { "id": "wall", "type": "block", "size": { "px": 300 }, "min": 260, "max": 340, "content": { "mod": "wall" } },
                  { "id": "notes", "type": "block", "size": { "px": 200 }, "min": 120, "content": { "mod": "notes" } } ] } ] }
            """)
        let held = LayoutFrames(bounded.root, size: size, measures: measures())
        XCTAssertEqual(held.handles.map(\.id), ["_1.0", "_1.1", "_1.2"])
        // The canvas shares, the wall has points: the wall takes them, inside its own bounds.
        XCTAssertEqual(points(1, -5_000, in: bounded, with: held), 340)
        XCTAssertEqual(points(1, 5_000, in: bounded, with: held), 260)
        // Between the wall and the notes the wall is first: it grows to its `max`, and gives up no more than leaves
        // the notes their own.
        XCTAssertEqual(points(2, 5_000, in: bounded, with: held), 340)
        XCTAssertEqual(points(2, -5_000, in: bounded, with: held), 260)
        // Never under 24 points on either side, with no bounds of its own to hold it.
        let free = try layout("""
            { "id": "root", "type": "column", "children": [
                { "id": "bar", "type": "block", "content": "coral/topbar" },
                { "id": "body", "type": "row", "children": [
                  { "id": "side", "type": "block", "content": "coral/sidebar" },
                  { "id": "main", "type": "block", "content": "coral/canvas" },
                  { "id": "wall", "type": "block", "size": { "px": 300 }, "content": { "mod": "wall" } },
                  { "id": "notes", "type": "block", "size": { "px": 200 }, "content": { "mod": "notes" } } ] } ] }
            """)
        let loose = LayoutFrames(free.root, size: size, measures: measures())
        XCTAssertEqual(points(2, 5_000, in: free, with: loose), 500 - 24)
        XCTAssertEqual(points(2, -5_000, in: free, with: loose), 24)
    }

    /// Two that both have points both take them: the line is where the pointer is, and nothing else in the row moves
    /// (with herdr's rule alone the first takes its points, a share elsewhere takes up the rest, and the line stays).
    func testTwoWithPointsBothTakeThem() throws {
        let right = try CoralLayout.debug("sidebar-right")
        let frames = LayoutFrames(right.root, size: size, measures: measures())
        // The canvas, the inspector, the sidebar: the second line is between two of Coral's own widths.
        let line = try XCTUnwrap(frames.handles.last)
        XCTAssertEqual([line.lengthBefore, line.lengthAfter], [WorkspaceView.inspectorWidth, Sidebar.width])
        let changes = try XCTUnwrap(LayoutResize.sizes(right.root, handle: line, by: 40, measures: measures()))
        XCTAssertEqual(changes, [.init(path: [2, 1], size: .px(288)), .init(path: [2, 2], size: .px(212))])
        var moved = right
        moved.root = right.root.mapped { node, path in
            if let change = changes.first(where: { $0.path == path }) { node.size = change.size }
        }
        let after = LayoutFrames(moved.root, size: size, measures: measures())
        XCTAssertEqual(after[.canvas], frames[.canvas], "the canvas is where it was")
        XCTAssertEqual(try XCTUnwrap(after.handles.last).rect.minX, line.rect.minX + 40, "and the line 40 points on")
        // Each inside its own widths: the sidebar gives up no more than leaves it 200.
        let far = try XCTUnwrap(LayoutResize.sizes(right.root, handle: line, by: 5_000, measures: measures()))
        XCTAssertEqual(far.map(\.size), [.px(300), .px(200)])
    }

    func testALineThatCantMoveGivesNothing() throws {
        let file = try layout(tree(work: #", "resizable": false"#))
        let frames = LayoutFrames(file.root, size: size, measures: measures())
        let side = frames.handles[0]
        XCTAssertNotNil(LayoutResize.sizes(file.root, handle: side, by: 10, measures: measures()))
        // A handle made up for a column that says no, for the bar, for a child that isn't there, the wrong way round.
        var made = side
        made.path = [1]
        made.across = false
        XCTAssertNil(LayoutResize.sizes(file.root, handle: made, by: 10, measures: measures()), "resizable: false")
        let open = try layout(tree())
        XCTAssertNil(LayoutResize.sizes(open.root, handle: made, by: 10, measures: measures()), "the bar's height is Coral's")
        made = side
        made.after = 7
        XCTAssertNil(LayoutResize.sizes(open.root, handle: made, by: 10, measures: measures()))
        made = side
        made.across = false
        XCTAssertNil(LayoutResize.sizes(open.root, handle: made, by: 10, measures: measures()), "a row's line moves sideways")
        made = side
        made.path = [0, 3]
        XCTAssertNil(LayoutResize.sizes(open.root, handle: made, by: 10, measures: measures()))
        // Folded, the sidebar's line gives nothing; too little room for two gives nothing; a number that is none.
        XCTAssertNil(LayoutResize.sizes(open.root, handle: side, by: 10, measures: measures(sidebarWide: false)))
        made = side
        made.lengthBefore = 20
        made.lengthAfter = 28
        XCTAssertNil(LayoutResize.sizes(open.root, handle: made, by: 10, measures: measures()))
        XCTAssertNil(LayoutResize.sizes(open.root, handle: side, by: .nan, measures: measures()))
        XCTAssertNil(LayoutResize.sizes(open.root, handle: side, by: .infinity, measures: measures()))
    }

    /// Whatever tree, whatever line and however far: what a drag gives is a size a file may say, for a node that is
    /// there, and herdr's own guard holds (its `squeezed_layout_drag`: zero-size and squeezed siblings never trap).
    func testNoDragGivesASizeAFileCouldntSay() throws {
        var generator = SystemRandomNumberGenerator()
        func block(_ id: String) -> String {
            let sizes = ["", #", "size": { "px": 0.5 }"#, #", "size": { "px": 46 }"#, #", "size": { "px": 400 }"#, #", "size": { "weight": 0.2 }"#,
                         #", "size": { "weight": 5 }"#, #", "min": 300"#, #", "max": 30"#, #", "min": 40, "max": 900"#]
            return #"{ "id": "\#(id)", "type": "block"\#(sizes.randomElement(using: &generator)!), "content": { "mod": "\#(id)" } }"#
        }
        var tried = 0
        for round in 0..<300 {
            let rows = (0..<Int.random(in: 1...4, using: &generator)).map { block("v\($0)") }.joined(separator: ", ")
            let text = """
                { "id": "root", "type": "column", "children": [
                    { "id": "bar", "type": "block", "content": "coral/topbar" },
                    { "id": "body", "type": "row", "children": [
                      { "id": "side", "type": "column", "children": [ { "type": "block", "content": "coral/sidebar" }, \(block("under")) ] },
                      { "id": "main", "type": "block", "content": "coral/canvas" },
                      { "id": "inspector", "type": "block", "content": "coral/inspector" },
                      { "id": "pile", "type": "column", "size": { "px": 220 }, "children": [ \(rows), \(block("last")) ] } ] } ] }
                """
            // A size of half a point is refused as a file: such a tree is built by hand, as herdr's own test builds its.
            guard let node = try? JSONDecoder().decode(LayoutNode.self, from: Data(text.utf8)) else { return XCTFail("round \(round)") }
            for window in [size, CGSize(width: 1000, height: 600), CGSize(width: 900, height: 300)] {
                for wide in [true, false] {
                    let frames = LayoutFrames(node, size: window, measures: measures(sidebarWide: wide))
                    for handle in frames.handles {
                        for delta: CGFloat in [-2_000, -31.4, 0, 0.6, 77, 2_000] {
                            tried += 1
                            guard let changes = LayoutResize.sizes(node, handle: handle, by: delta, measures: measures(sidebarWide: wide)) else { continue }
                            XCTAssertFalse(changes.isEmpty)
                            for change in changes {
                                XCTAssertNotNil(node.node(at: change.path), "\(change)")
                                XCTAssertNil(LayoutClicks.problem(change.size), "\(change) in \(text)")
                            }
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(tried, 5_000)
    }

    // MARK: Over the file

    func testASizeLiesOverTheFileAndAnEditToTheFileWins() throws {
        let file = try layout(tree(side: #", "size": { "px": 260 }"#))
        var clicks = LayoutClicks()
        try clicks.record(.resize("side", .px(320)), over: file)
        try clicks.record(.resize("main", .weight(2)), over: file)
        XCTAssertEqual(clicks.applied(to: file).root.node(id: "side")?.size, .px(320))
        XCTAssertEqual(clicks.applied(to: file).root.node(id: "main")?.size, .weight(2))
        XCTAssertEqual(file.root.node(id: "side")?.size, .px(260), "the file is not written")
        // Set back to what the file says, it is forgotten.
        try clicks.record(.resize("main", .weight(2)), over: file)
        var back = clicks
        try back.record(.resize("side", .px(260)), over: file)
        XCTAssertNil(back.sizes["side"])
        // The file says another size there now: that one stands, and the click is gone for good.
        let edited = try layout(tree(side: #", "size": { "px": 280 }"#))
        XCTAssertEqual(clicks.applied(to: edited).root.node(id: "side")?.size, .px(280))
        XCTAssertEqual(clicks.applied(to: edited).root.node(id: "main")?.size, .weight(2), "what the edit left alone stays")
        clicks.prune(for: edited)
        XCTAssertNil(clicks.sizes["side"])
        XCTAssertNotNil(clicks.sizes["main"])
        XCTAssertEqual(clicks.applied(to: file).root.node(id: "side")?.size, .px(260), "not back when the file is")
        // A node that left the file takes its click with it.
        clicks.prune(for: try layout(tree().replacingOccurrences(of: #""id": "main""#, with: #""id": "canvas""#)))
        XCTAssertTrue(clicks.isEmpty)
        // What no file may say is refused in words, and a name that isn't there.
        XCTAssertThrowsError(try clicks.record(.resize("side", .px(0)), over: file)) {
            XCTAssertEqual(($0 as? LayoutClicks.Failure)?.words, "px is a number of points, 1 or more")
        }
        XCTAssertThrowsError(try clicks.record(.resize("side", .weight(.nan)), over: file))
        XCTAssertThrowsError(try clicks.record(.resize("nope", .px(300)), over: file)) {
            XCTAssertEqual(($0 as? LayoutClicks.Failure)?.words, "no node of this layout is called \"nope\"")
        }
        XCTAssertThrowsError(try clicks.record(.resize("canvas", .px(300)), over: .coral), "Coral's own answers to no name")
    }

    /// A node with no id is known by where it is: its size stands over the very tree it was dragged in, and over no
    /// other, where the same place may hold something else.
    func testASizeForANodeWithNoIdStandsOverItsOwnTreeOnly() throws {
        let own = CoralLayout.coral
        var clicks = LayoutClicks()
        clicks.resize([.init(path: [2, 0], size: .px(320))], over: own)
        XCTAssertEqual(clicks.sizes.keys.sorted(), ["_2_0"])
        XCTAssertEqual(clicks.applied(to: own).root.sideWidth(of: .sidebar), 320)
        // The same columns in another order: `_2_0` is the canvas there.
        let other = try CoralLayout.debug("sidebar-right")
        XCTAssertEqual(clicks.applied(to: other).root, other.root)
        var pruned = clicks
        pruned.prune(for: other)
        XCTAssertTrue(pruned.isEmpty)
        XCTAssertNil(pruned.placed)
        // A node that has an id is never reached by its place.
        let named = try layout(tree())
        XCTAssertNil(named.root.node(key: "_0"))
        XCTAssertNotNil(own.root.node(key: "_2_0"))
        XCTAssertNil(own.root.node(key: "_2_x"))
        XCTAssertNil(own.root.node(key: "_9"))
        XCTAssertNil(own.root.node(key: "_" + Array(repeating: "0", count: 40).joined(separator: "_")))
        // Back to the file's own, nothing is left and nothing is remembered of the tree.
        clicks.forgetSizes(at: [[2, 0], [2, 1]], over: own)
        XCTAssertTrue(clicks.isEmpty)
        XCTAssertNil(clicks.placed)
    }

    func testASizeTheWindowCantShowIsNotKeptOverAFile() throws {
        let file = try layout(tree())
        var clicks = LayoutClicks()
        try clicks.record(.resize("inspector", .px(300)), over: file)
        try clicks.record(.resize("work", .px(300)), over: file)
        // The work column 300 wide leaves the canvas no room for a prompt: that one goes, the other stays.
        XCTAssertNotNil(LayoutClicks.problem(clicks.applied(to: file)))
        clicks.settle(over: file)
        XCTAssertEqual(clicks.sizes.keys.sorted(), ["inspector"])
        XCTAssertNil(LayoutClicks.problem(clicks.applied(to: file)))
    }

    // MARK: Kept beside the layouts

    func testClicksGoThroughTheirKeptForm() throws {
        let file = try layout("""
            { "id": "root", "type": "column", "children": [
                { "id": "bar", "type": "block", "content": "coral/topbar" },
                { "id": "body", "type": "row", "children": [
                  { "id": "side", "type": "block", "content": "coral/sidebar" },
                  { "id": "main", "type": "block", "content": "coral/canvas" },
                  { "id": "board", "type": "stack", "size": { "px": 300 }, "active": "now", "children": [
                    { "id": "now", "type": "block", "content": { "mod": "now" } },
                    { "id": "shift", "type": "block", "content": { "mod": "shift" } } ] },
                  { "id": "logs", "type": "block", "size": { "px": 200 }, "hidden": true, "content": { "mod": "logs" } },
                  { "type": "block", "size": { "px": 120 }, "content": { "mod": "last" } } ] } ] }
            """)
        var clicks = LayoutClicks()
        try clicks.record(.show("logs"), over: file)
        try clicks.record(.select(stack: "board", child: "shift"), over: file)
        try clicks.record(.resize("board", .px(340)), over: file)
        try clicks.record(.resize("side", .px(300)), over: file)
        clicks.resize([.init(path: [1, 4], size: .px(160))], over: file)
        let data = try XCTUnwrap(clicks.kept)
        XCTAssertEqual(LayoutClicks(kept: data, over: file), clicks)
        XCTAssertEqual(LayoutClicks(kept: data, over: file).applied(to: file), clicks.applied(to: file))
        // As a person would read it: sorted, a node a key.
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains(#""api" : 1"#), text)
        XCTAssertTrue(text.hasSuffix("}\n"))
        for key in ["logs", "board", "side", "_1_4"] { XCTAssertTrue(text.contains("\"\(key)\" : {"), key) }
        XCTAssertNil(LayoutClicks().kept, "nothing to keep is no file")
        // An edit made while the app was closed wins for what it changed, and only that.
        let edited = try CoralLayout.load(Data(file.fileText.replacingOccurrences(of: #""size": { "px": 300 }, "active""#, with: #""size": { "px": 310 }, "active""#).utf8))
        XCTAssertNotEqual(edited.root, file.root)
        let after = LayoutClicks(kept: data, over: edited)
        XCTAssertNil(after.sizes["board"], "the file says another size there")
        XCTAssertEqual(after.faces["board"]?.child, "shift")
        XCTAssertEqual(after.shown["logs"]?.hidden, false)
        XCTAssertEqual(after.sizes["side"]?.size, .px(300))
        XCTAssertNil(after.sizes["_1_4"], "known by its place, over another tree")
        XCTAssertNil(after.placed)
    }

    /// The bytes are whatever is in the folder: nothing in them is taken as it is.
    func testWhatWasKeptIsHeldAsItIsRead() throws {
        let file = try layout(tree())
        func read(_ nodes: String, api: Int = 1) -> LayoutClicks {
            LayoutClicks(kept: Data(#"{ "api": \#(api), "nodes": { \#(nodes) } }"#.utf8), over: file)
        }
        XCTAssertEqual(read(#""side": { "size": { "px": 300 }, "was": {} }"#).sizes["side"], .init(size: .px(300), file: nil))
        // Not this, not this version, not a size, not a name, both kinds of size at once, a node that isn't there.
        XCTAssertTrue(LayoutClicks(kept: Data("not json".utf8), over: file).isEmpty)
        XCTAssertTrue(LayoutClicks(kept: Data("[]".utf8), over: file).isEmpty)
        XCTAssertTrue(LayoutClicks(kept: Data(), over: file).isEmpty)
        XCTAssertTrue(read(#""side": { "size": { "px": 300 }, "was": {} }"#, api: 2).isEmpty)
        XCTAssertTrue(read(#""side": { "size": { "px": 300 } }"#).isEmpty, "no word of what the file said then")
        XCTAssertTrue(read(#""side": { "size": { "px": -4 }, "was": {} }"#).isEmpty)
        XCTAssertTrue(read(#""side": { "size": { "px": 1e999 }, "was": {} }"#).isEmpty)
        XCTAssertTrue(read(#""side": { "size": { "weight": 0 }, "was": {} }"#).isEmpty)
        XCTAssertTrue(read(#""side": { "size": { "px": 300, "weight": 2 }, "was": {} }"#).isEmpty)
        XCTAssertTrue(read(#""Side!": { "size": { "px": 300 }, "was": {} }"#).isEmpty)
        XCTAssertTrue(read(#""gone": { "size": { "px": 300 }, "was": {} }"#).isEmpty)
        XCTAssertTrue(read(#""side": { "size": { "px": 300 }, "was": { "size": { "px": 280 } } }"#).isEmpty, "the file says none")
        // A place with no word of its tree, a place that holds a named node, and a place far outside.
        XCTAssertTrue(read(#""_0": { "size": { "px": 300 }, "was": {} }"#).isEmpty)
        XCTAssertTrue(read(#""_0_0_0_0_0_0_0_0_0_0_0_0_0_0_0_0_0_0_0_0": { "size": { "px": 300 }, "was": {} }"#).isEmpty)
        // A click on what isn't a stack, to a child that isn't one, a hidden with no word of the file's own.
        XCTAssertTrue(read(#""side": { "active": "main", "was": {} }"#).isEmpty)
        XCTAssertTrue(read(#""side": { "hidden": true, "was": {} }"#).isEmpty)
        XCTAssertEqual(read(#""inspector": { "hidden": true, "was": { "hidden": false } }"#).shown["inspector"]?.hidden, true,
                       "read as said: whether the window can show it is settled as it is used")
        // More nodes than a layout holds, and more bytes than the file may be.
        let many = (0..<(LayoutClicks.keptNodes + 1)).map { #""n\#($0)": { "size": { "px": 300 }, "was": {} }"# }.joined(separator: ", ")
        XCTAssertTrue(read(many + #", "side": { "size": { "px": 300 }, "was": {} }"#).isEmpty)
        let large = #"{ "api": 1, "nodes": { "side": { "size": { "px": 300 }, "was": {} } }, "pad": "\#(String(repeating: "x", count: LayoutClicks.keptBytes))" }"#
        XCTAssertTrue(LayoutClicks(kept: Data(large.utf8), over: file).isEmpty)
        // Random bytes and random edits of a real file trap nothing.
        var generator = SystemRandomNumberGenerator()
        var clicks = LayoutClicks()
        try clicks.record(.resize("side", .px(300)), over: file)
        let real = Array(try XCTUnwrap(clicks.kept))
        for _ in 0..<2_000 {
            var bytes = real
            for _ in 0..<Int.random(in: 1...6, using: &generator) {
                bytes[Int.random(in: 0..<bytes.count, using: &generator)] = UInt8.random(in: 0...255, using: &generator)
            }
            let read = LayoutClicks(kept: Data(bytes), over: file)
            for click in read.sizes.values { XCTAssertNil(LayoutClicks.problem(click.size)) }
            _ = read.applied(to: file)
        }
    }

    /// From the security review: what a kept file may not do that a command may not.
    func testWhatWasKeptReachesNoFurtherThanACommand() throws {
        // Coral's own window answers to no name, and only a width on its sidebar or its inspector lies over it.
        let own = CoralLayout.coral
        func read(_ nodes: String, tree: Bool = false, over file: CoralLayout = own) -> LayoutClicks {
            var probe = LayoutClicks()
            probe.resize([.init(path: [2, 0], size: .px(300))], over: file)
            let hash = tree ? String(decoding: try! XCTUnwrap(probe.kept), as: UTF8.self).split(separator: "\"").dropLast().last.map(String.init) ?? "" : ""
            var clicks = LayoutClicks(kept: Data(#"{ "api": 1, "tree": "\#(hash)", "nodes": { \#(nodes) } }"#.utf8), over: file)
            clicks.settle(over: file)
            return clicks
        }
        XCTAssertTrue(read(#""columns": { "size": { "px": 300 }, "was": {} }"#).isEmpty)
        XCTAssertTrue(read(#""topbar": { "size": { "px": 300 }, "was": {} }"#).isEmpty)
        XCTAssertTrue(read(#""statusbar": { "hidden": true, "was": { "hidden": false } }"#).isEmpty)
        // By its place, over its own tree: the sidebar's width is taken, a size on the canvas is not.
        XCTAssertEqual(read(#""_2_0": { "size": { "px": 320 }, "was": {} }"#, tree: true).applied(to: own).root.sideWidth(of: .sidebar), 320)
        XCTAssertTrue(read(#""_2_1": { "size": { "px": 320 }, "was": {} }"#, tree: true).isEmpty, "the canvas")
        XCTAssertTrue(read(#""_2_0": { "size": { "weight": 3 }, "was": {} }"#, tree: true).isEmpty, "a share is no width")
        XCTAssertTrue(read(#""_2": { "size": { "px": 300 }, "was": {} }"#, tree: true).isEmpty, "the row itself has a name")
        // A place has one name.
        XCTAssertTrue(read(#""_02_0": { "size": { "px": 320 }, "was": {} }"#, tree: true).isEmpty)
        XCTAssertTrue(read(#""_+2_0": { "size": { "px": 320 }, "was": {} }"#, tree: true).isEmpty)
        // A click that says what the file said is no click.
        let file = try layout(tree(side: #", "size": { "px": 260 }"#))
        XCTAssertTrue(LayoutClicks(kept: Data(#"{ "api": 1, "nodes": { "side": { "size": { "px": 260 }, "was": { "size": { "px": 260 } } }, "inspector": { "hidden": false, "was": { "hidden": false } } } }"#.utf8), over: file).isEmpty)
        // More clicks than are tried one by one, and the set can't stand: all of it goes, and at once.
        let ids = (0..<30).map { "v\($0)" }
        let wide = try layout("""
            { "id": "root", "type": "column", "children": [
                { "id": "bar", "type": "block", "content": "coral/topbar" },
                { "id": "body", "type": "row", "children": [
                  { "id": "side", "type": "block", "content": "coral/sidebar" },
                  { "id": "main", "type": "block", "content": "coral/canvas" },
                  { "id": "pile", "type": "column", "size": { "px": 200 }, "children": [
                    \(ids.prefix(20).map { #"{ "id": "\#($0)", "type": "block", "content": { "mod": "\#($0)" } }"# }.joined(separator: ", ")) ] } ] } ] }
            """)
        var many = LayoutClicks()
        for id in ids.prefix(20) { try many.record(.resize(id, .weight(2)), over: wide) }
        for id in ["side", "pile", "body", "bar", "main"] { try many.record(.resize(id, .px(id == "pile" ? 900 : 300)), over: wide) }
        XCTAssertGreaterThan(many.sizes.count, LayoutClicks.settledAlone)
        XCTAssertNotNil(LayoutClicks.problem(many.applied(to: wide)))
        many.settle(over: wide)
        XCTAssertTrue(many.isEmpty)
        // Two shares so large that the line's new cut would put one past what a file may say: neither is taken.
        let heavy = try layout("""
            { "id": "root", "type": "column", "children": [
                { "id": "bar", "type": "block", "content": "coral/topbar" },
                { "id": "body", "type": "row", "gap": 0, "children": [
                  { "id": "side", "type": "block", "content": "coral/sidebar" },
                  { "id": "main", "type": "block", "size": { "weight": 600 }, "content": "coral/canvas" },
                  { "id": "notes", "type": "block", "size": { "weight": 600 }, "content": { "mod": "notes" } } ] } ] }
            """)
        let line = try XCTUnwrap(LayoutFrames(heavy.root, size: size, measures: measures()).handles.last)
        XCTAssertNil(LayoutResize.sizes(heavy.root, handle: line, by: line.lengthAfter * 0.8, measures: measures()))
        XCTAssertNotNil(LayoutResize.sizes(heavy.root, handle: line, by: 40, measures: measures()))
        // A sidebar flush against the canvas (no gap) is beside it, to the last bit of where the two meet.
        let flush = try layout(tree(root: #", "gap": 0"#))
        for window in [size, CGSize(width: 1280, height: 700), CGSize(width: 1000.3, height: 611.7)] {
            XCTAssertNil(LayoutRoom.problem(flush, in: window), "\(window)")
        }
        // The views' own watcher takes a kept file for Coral's own write as well.
        XCTAssertTrue(PartFiles.isCoralsOwn(state.appendingPathComponent("coral.json").path))
        XCTAssertFalse(PartFiles.isCoralsOwn(folder.url.appendingPathComponent("mods/.state/view.js").path))
    }

    func testTheKeptFileIsAPlainFileOfThePersonsOwn() throws {
        XCTAssertNil(PartFiles.layoutState("coral", in: folder))
        XCTAssertFalse(FileManager.default.fileExists(atPath: state.path), "reading makes nothing")
        PartFiles.setLayoutState(nil, name: "coral", in: folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: state.path), "nor does keeping nothing")
        PartFiles.setLayoutState(Data("{}\n".utf8), name: "coral", in: folder)
        XCTAssertEqual(PartFiles.layoutState("coral", in: folder), Data("{}\n".utf8))
        let folderMode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: state.path)[.posixPermissions] as? Int)
        let fileMode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: state.appendingPathComponent("coral.json").path)[.posixPermissions] as? Int)
        XCTAssertEqual(folderMode, 0o700)
        XCTAssertEqual(fileMode, 0o600)
        // Not a name with a way out in it, and nothing through a link.
        PartFiles.setLayoutState(Data("x".utf8), name: "../escape", in: folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("layouts/escape.json").path))
        let outside = root.appendingPathComponent("outside.json")
        try Data("{ \"api\": 1 }".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: state.appendingPathComponent("linked.json"), withDestinationURL: outside)
        XCTAssertNil(PartFiles.layoutState("linked", in: folder))
        PartFiles.setLayoutState(Data("mine\n".utf8), name: "linked", in: folder)
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "{ \"api\": 1 }", "the link is replaced, not written through")
        // Taken away again, and the folder itself a link: nothing is read or written there.
        PartFiles.setLayoutState(nil, name: "coral", in: folder)
        XCTAssertNil(PartFiles.layoutState("coral", in: folder))
        try FileManager.default.removeItem(at: state)
        let elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: state, withDestinationURL: elsewhere)
        PartFiles.setLayoutState(Data("{}\n".utf8), name: "coral", in: folder)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path), [])
        // The folder's watcher takes these writes for Coral's own: they read no layout again.
        XCTAssertTrue(PartFiles.isCoralsOwnLayoutFile(state.appendingPathComponent("coral.json").path))
        XCTAssertTrue(PartFiles.isCoralsOwnLayoutFile(state.path))
        XCTAssertTrue(PartFiles.isCoralsOwnLayoutFile(state.appendingPathComponent(".coral.json.1234.tmp").path))
        XCTAssertFalse(PartFiles.isCoralsOwnLayoutFile(folder.url.appendingPathComponent("layouts/state.json").path))
        // And the list of layouts doesn't take the folder, or what is in it, for a layout.
        XCTAssertTrue(PartFiles.layoutListing(in: folder).files.keys.allSatisfy { YoursLayout.isOwn($0) })
    }

    // MARK: The window

    func testCoralsOwnSidebarAndInspectorDragAndAreKept() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        let ui = try make(store)
        // A second window, open on the same layout since before anything was dragged.
        let bystander = try make(store)
        XCTAssertTrue(ui.layoutLinesDrag)
        XCTAssertEqual(ui.sidebarWidth, Sidebar.width)
        XCTAssertEqual(ui.inspectorWidth, WorkspaceView.inspectorWidth)
        let lines = frames(ui).handles
        XCTAssertEqual(lines.count, 2)
        // The drag is told the line as it began and how far the pointer has gone since: each move is from the start.
        ui.dragLayoutLine(lines[0], by: 20, measures: measures())
        ui.dragLayoutLine(lines[0], by: 68, measures: measures())
        XCTAssertEqual(ui.sidebarWidth, 320)
        XCTAssertTrue(ui.layout.isLists, "the same window, wider")
        XCTAssertEqual(ui.layoutAsFiled, .coral, "the file's own words are untouched")
        XCTAssertNil(kept("coral"), "kept as the drag ends, not at every move")
        ui.endLayoutDrag()
        XCTAssertTrue(try XCTUnwrap(kept("coral")).contains(#""px" : 320"#))
        // The other window on the layout takes what this one kept: one set of sizes a layout, whichever window
        // dragged. So its own drag, later, is kept with this one's and not over it.
        XCTAssertEqual(bystander.sidebarWidth, 320)
        bystander.setLayout(.coral)
        XCTAssertEqual(bystander.sidebarWidth, 320, "following the file again changes nothing")
        bystander.dragLayoutLine(frames(bystander).handles[1], by: -12, measures: measures())
        bystander.endLayoutDrag()
        XCTAssertEqual(ui.inspectorWidth, 260)
        XCTAssertEqual(ui.sidebarWidth, 320)
        XCTAssertTrue(try XCTUnwrap(kept("coral")).contains(#""px" : 320"#))
        XCTAssertTrue(try XCTUnwrap(kept("coral")).contains(#""px" : 260"#))
        // The same window under another name (the copy a move of a view makes of Coral's own) keeps its sizes.
        var copy = CoralLayout.coral
        copy.name = "my-layout"
        bystander.setLayout(copy, keepingSteps: true, fade: false)
        XCTAssertEqual(bystander.sidebarWidth, 320)
        XCTAssertEqual(bystander.inspectorWidth, 260)
        bystander.setLayout(.coral, keepingSteps: true, fade: false)
        XCTAssertEqual(bystander.sidebarWidth, 320)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("layouts/my-layout.json").path),
                       "a drag makes no copy of Coral's own")
        // Held to what it is read at: all of 480 in a window with room for it. In the smallest window it gives way
        // (`testASideGivesWayInANarrowWindow`), so the room rules pass.
        ui.dragLayoutLine(lines[0], by: 5_000, measures: measures(), window: size)
        XCTAssertEqual(ui.sidebarWidth, 480)
        XCTAssertNil(LayoutRoom.problem(ui.layout))
        ui.dragLayoutLine(lines[0], by: 6_000, measures: measures(), window: size)
        XCTAssertEqual(ui.sidebarWidth, 480)
        XCTAssertNil(LayoutRoom.problem(ui.layout))
        ui.dragLayoutLine(lines[0], by: -5_000, measures: measures())
        XCTAssertEqual(ui.sidebarWidth, 200)
        // The inspector's line is the one after the canvas: toward the canvas makes it wider.
        ui.dragLayoutLine(frames(ui).handles[1], by: -40, measures: measures())
        XCTAssertEqual(ui.inspectorWidth, 300)
        ui.endLayoutDrag()
        // VoiceOver's step, kept at once.
        ui.nudgeLayoutLine(frames(ui).handles[0], by: 16, measures: measures())
        XCTAssertEqual(ui.sidebarWidth, 216)
        XCTAssertTrue(try XCTUnwrap(kept("coral")).contains(#""px" : 216"#))
        // Another window, another start: it opens as this one was left.
        let next = try make(store)
        XCTAssertEqual(next.sidebarWidth, 216)
        XCTAssertEqual(next.inspectorWidth, 300)
        XCTAssertEqual(next.layoutAsFiled, .coral)
        // One that keeps nothing reads nothing.
        XCTAssertEqual(try make(store, keeps: false).sidebarWidth, Sidebar.width)
        // A double-click on the sidebar's line: the two beside it are Coral's own again, the inspector's stays.
        next.resetLayoutLine(frames(next).handles[0])
        XCTAssertEqual(next.sidebarWidth, Sidebar.width)
        XCTAssertEqual(next.inspectorWidth, 300)
        XCTAssertFalse(try XCTUnwrap(kept("coral")).contains("216"))
        next.resetLayoutLine(frames(next).handles[1])
        XCTAssertEqual(next.layout, .coral)
        XCTAssertNil(kept("coral"), "nothing left to keep: the file goes")
    }

    /// The user, 2026-11-13: a side gives way as the window narrows. A width on the sidebar or the inspector is a
    /// wish; a window too narrow for it and for the tab's prompt shows less of it, and a wider one all of it again.
    func testASideGivesWayInANarrowWindow() throws {
        func sized(sidebar: Double?, inspector: Double?) -> CoralLayout {
            var layout = CoralLayout.coral
            layout.root = layout.root.mapped { node, _ in
                if node.kind == .block(.sidebar), let sidebar { node.size = .px(sidebar) }
                if node.kind == .block(.inspector), let inspector { node.size = .px(inspector) }
            }
            return layout
        }
        let wide = sized(sidebar: 480, inspector: 300)
        let small = CGSize(width: 1000, height: 600)
        // Room for both: each as wide as it was given.
        let whole = LayoutFrames(wide.root, size: size, measures: measures())
        XCTAssertEqual([whole[.sidebar]?.width, whole[.inspector]?.width, whole[.canvas]?.width], [480, 300, size.width - 780 - 4 * gap])
        XCTAssertTrue(LayoutFrames.showsWhole(wide.root, in: size, measures: measures()))
        // The smallest window: the tab keeps its 320 and the two sides share what is left, each between its least
        // and its wish, by one measure.
        XCTAssertFalse(LayoutFrames.showsWhole(wide.root, in: small, measures: measures()))
        let given = LayoutFrames(wide.root, size: small, measures: measures())
        let sidebar = try XCTUnwrap(given[.sidebar]).width, inspector = try XCTUnwrap(given[.inspector]).width
        let canvas = try XCTUnwrap(given[.canvas]).width
        XCTAssertGreaterThanOrEqual(canvas, 320)
        XCTAssertLessThan(canvas, 324, "no more is taken from the sides than the tab needs")
        XCTAssertEqual(sidebar + inspector + canvas + 4 * gap, small.width)
        XCTAssertTrue((200...480).contains(sidebar) && (200...300).contains(inspector), "\(sidebar) \(inspector)")
        XCTAssertEqual((sidebar - 200) / 280, (inspector - 200) / 100, accuracy: 0.02)
        XCTAssertEqual(sidebar, sidebar.rounded())
        // So the room rules take it, where 480 beside 300 could never fit the smallest window.
        XCTAssertNil(LayoutRoom.problem(wide))
        // What isn't there asks for nothing: folded, the sidebar is its rail and the inspector is whole again.
        let folded = LayoutFrames(wide.root, size: small, measures: measures(sidebarWide: false))
        XCTAssertEqual([folded[.sidebar]?.width, folded[.inspector]?.width], [AgentRail.width, 300])
        XCTAssertEqual(LayoutFrames(wide.root, size: small, measures: measures(inspectorOpen: false))[.sidebar]?.width, 480)
        // The lines are where the sides are, and say the lengths that show.
        XCTAssertEqual(given.handles.map(\.lengthBefore), [sidebar, canvas])
        // In a tree too: the sidebar's own block, and a column of the sidebar and a view that was given points.
        let tree = try layout(tree(side: #", "size": { "px": 480 }"#))
        let narrow = LayoutFrames(tree.root, size: small, measures: measures())
        XCTAssertEqual(try XCTUnwrap(narrow[.canvas]).width, 320, accuracy: 3)
        XCTAssertLessThan(try XCTUnwrap(narrow[.sidebar]).width, 480)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(narrow[.topBar]).width, 480)
        XCTAssertNil(LayoutRoom.problem(tree))
        let column = try layout("""
            { "id": "root", "type": "row", "children": [
                { "id": "side", "type": "column", "size": { "px": 460 }, "children": [
                  { "id": "list", "type": "block", "content": "coral/sidebar" },
                  { "id": "under", "type": "block", "size": { "px": 120 }, "content": { "mod": "notes" } } ] },
                { "id": "work", "type": "column", "children": [
                  { "id": "bar", "type": "block", "content": "coral/topbar" },
                  { "id": "body", "type": "row", "children": [
                    { "id": "main", "type": "block", "content": "coral/canvas" },
                    { "id": "inspector", "type": "block", "content": "coral/inspector" } ] } ] } ] }
            """)
        XCTAssertEqual(try XCTUnwrap(LayoutFrames(column.root, size: size, measures: measures())[.sidebar]).width, 460)
        let squeezed = LayoutFrames(column.root, size: small, measures: measures())
        XCTAssertEqual(try XCTUnwrap(squeezed[.canvas]).width, 320, accuracy: 3)
        XCTAssertTrue((200..<460).contains(try XCTUnwrap(squeezed[.sidebar]).width))
        XCTAssertNil(LayoutRoom.problem(column))
        // Only a width that was given gives way. A view that takes fixed room beside Coral's own widths is refused
        // as it was: nothing of Coral's own is made narrower to let a file in.
        let crowded = try layout("""
            { "id": "root", "type": "column", "children": [
                { "id": "bar", "type": "block", "content": "coral/topbar" },
                { "id": "body", "type": "row", "children": [
                  { "id": "side", "type": "block", "content": "coral/sidebar" },
                  { "id": "main", "type": "block", "content": "coral/canvas" },
                  { "id": "wall", "type": "block", "size": { "px": 500 }, "content": { "mod": "wall" } } ] } ] }
            """)
        XCTAssertNotNil(LayoutRoom.problem(crowded))
        XCTAssertEqual(try XCTUnwrap(LayoutFrames(crowded.root, size: small, measures: measures())[.sidebar]).width, Sidebar.width)
        // And one whose sides at their least still leave the tab no room is refused, sides and all.
        let hopeless = try layout("""
            { "id": "root", "type": "column", "children": [
                { "id": "bar", "type": "block", "content": "coral/topbar" },
                { "id": "body", "type": "row", "children": [
                  { "id": "side", "type": "block", "size": { "px": 400 }, "content": "coral/sidebar" },
                  { "id": "main", "type": "block", "content": "coral/canvas" },
                  { "id": "wall", "type": "block", "size": { "px": 500 }, "content": { "mod": "wall" } } ] } ] }
            """)
        XCTAssertNotNil(LayoutRoom.problem(hopeless))
    }

    /// From the second security review: a side takes a wider window's room before anything else does, so between
    /// the sizes the room rules solve it could lie over the tab. Whatever these files are taken or refused as, no
    /// width from the smallest window up breaks a rule in any state.
    func testNoWidthBetweenTheOnesSolvedBreaksARule() throws {
        let cases = [
            // A row around the sidebar, no weights said: the sidebar lay over the canvas from 1001 to 1454 wide.
            """
            { "type": "column", "children": [ { "type": "block", "content": "coral/topbar" }, { "type": "row", "children": [
                { "type": "row", "children": [ { "type": "block", "size": { "px": 480 }, "content": "coral/sidebar" } ] },
                { "type": "block", "content": "coral/canvas" },
                { "type": "block", "size": { "px": 480 }, "content": "coral/inspector" } ] } ] }
            """,
            // The inspector alone in a row with a share, first: it lay over the canvas from 1073 to 1408.
            """
            { "type": "column", "children": [ { "type": "block", "content": "coral/topbar" }, { "type": "row", "children": [
                { "type": "row", "size": { "weight": 1.11 }, "children": [ { "type": "block", "size": { "px": 480 }, "content": "coral/inspector" } ] },
                { "type": "block", "content": "coral/canvas" },
                { "type": "block", "size": { "px": 480 }, "content": "coral/sidebar" } ] } ] }
            """,
            // The sidebar's own column wishing for far more than any window, and an inspector that shares by weight
            // in a column of its own: it sat at 194 points at 802 widths.
            """
            { "type": "column", "children": [ { "type": "block", "content": "coral/topbar" }, { "type": "row", "children": [
                { "type": "column", "size": { "px": 10000 }, "children": [ { "type": "block", "content": "coral/sidebar" },
                  { "type": "block", "size": { "px": 60 }, "content": { "mod": "v1" } } ] },
                { "type": "block", "content": "coral/canvas" },
                { "type": "column", "size": { "weight": 0.608 }, "children": [ { "type": "block", "content": "coral/inspector" },
                  { "type": "block", "size": { "px": 60 }, "content": { "mod": "v2" } } ] } ] } ] }
            """,
        ]
        var taken = 0
        for (index, root) in cases.enumerated() {
            let file = try layout(root)
            guard LayoutRoom.problem(file) == nil else { continue }
            taken += 1
            for width in stride(from: 1000.0, through: 3200.0, by: 7) {
                for state in LayoutRoom.State.allCases {
                    XCTAssertNil(LayoutRoom.problem(file, in: CGSize(width: width, height: 800), state), "case \(index) at \(width)\(state.words)")
                }
            }
        }
        XCTAssertGreaterThan(taken, 0)
        // Coral's own with both sides wishing for all they may: every width, every state.
        var own = CoralLayout.coral
        own.root = own.root.mapped { node, _ in
            if node.kind == .block(.sidebar) || node.kind == .block(.inspector) { node.size = .px(480) }
        }
        XCTAssertNil(LayoutRoom.problem(own))
        for width in stride(from: 1000.0, through: 2000.0, by: 3) {
            for state in LayoutRoom.State.allCases {
                XCTAssertNil(LayoutRoom.problem(own, in: CGSize(width: width, height: 700), state), "\(width)\(state.words)")
            }
        }
    }

    /// A drag in a narrow window makes a side no wider than that window shows whole: the line stops there, and what
    /// is kept is where the line is. A wider window lets it go on.
    func testADragStopsWhereTheWindowShowsTheSideWhole() throws {
        let store = store()
        let ui = try make(store, keeps: false)
        let small = CGSize(width: 1000, height: 600)
        func lines(_ window: CGSize) -> [LayoutFrames.Handle] { LayoutFrames(ui.layout.root, size: window, measures: measures()).handles }
        ui.dragLayoutLine(lines(small)[0], by: 5_000, measures: measures(), window: small)
        // 1000 less the inspector's 248, the tab's 320 and four gaps.
        XCTAssertEqual(ui.sidebarWidth, 400)
        XCTAssertTrue(LayoutFrames.showsWhole(ui.layout.root, in: small, measures: measures()))
        XCTAssertEqual(lines(small)[0].lengthBefore, 400)
        ui.endLayoutDrag()
        // Narrower is always taken, and in a window with room it reaches what it is read at.
        ui.dragLayoutLine(lines(small)[0], by: -60, measures: measures(), window: small)
        XCTAssertEqual(ui.sidebarWidth, 340)
        ui.endLayoutDrag()
        ui.dragLayoutLine(lines(size)[0], by: 5_000, measures: measures(), window: size)
        XCTAssertEqual(ui.sidebarWidth, 480)
        ui.endLayoutDrag()
        // Back in the small window the side shows 400 of its 480. A press that moves nothing keeps the wish for a
        // wider window.
        let line = lines(small)[0]
        XCTAssertEqual(line.lengthBefore, 400)
        ui.dragLayoutLine(line, by: 0.4, measures: measures(), window: small)
        ui.endLayoutDrag()
        XCTAssertEqual(ui.sidebarWidth, 480)
        // A drag is made from what the window shows: wider than it shows whole is not taken, and the kept width is
        // where the line is.
        ui.dragLayoutLine(line, by: 40, measures: measures(), window: small)
        XCTAssertEqual(ui.sidebarWidth, 400)
        XCTAssertEqual(lines(small)[0].lengthBefore, 400)
        // Narrower and then back past where it began, in one drag: the line follows, and stops where it began.
        ui.dragLayoutLine(line, by: -40, measures: measures(), window: small)
        XCTAssertEqual(ui.sidebarWidth, 360)
        ui.dragLayoutLine(line, by: 25, measures: measures(), window: small)
        XCTAssertEqual(ui.sidebarWidth, 400)
        ui.endLayoutDrag()
        // Two sides that both give way, and the inspector's line dragged narrower: both kept widths become what
        // showed, and only the dragged one moves.
        ui.dragLayoutLine(lines(size)[0], by: 80, measures: measures(), window: size)
        ui.dragLayoutLine(lines(size)[1], by: -52, measures: measures(), window: size)
        ui.endLayoutDrag()
        XCTAssertEqual([ui.sidebarWidth, ui.inspectorWidth], [480, 300])
        let before = LayoutFrames(ui.layout.root, size: small, measures: measures())
        let showed = try XCTUnwrap(before[.sidebar]).width
        XCTAssertLessThan(showed, 480)
        ui.dragLayoutLine(before.handles[1], by: 20, measures: measures(), window: small)
        ui.endLayoutDrag()
        let after = LayoutFrames(ui.layout.root, size: small, measures: measures())
        XCTAssertEqual(try XCTUnwrap(after[.sidebar]).width, showed, "the sidebar stays where it showed")
        XCTAssertEqual(try XCTUnwrap(after[.inspector]).width, try XCTUnwrap(before[.inspector]).width - 20)
        XCTAssertEqual(ui.sidebarWidth, showed)
        XCTAssertTrue(LayoutFrames.showsWhole(ui.layout.root, in: small, measures: measures()))
        // A sidebar's block in a column says its height with its points: that is no wish, and nothing pins it.
        let stacked = try layout("""
            { "id": "root", "type": "column", "children": [
                { "id": "bar", "type": "block", "content": "coral/topbar" },
                { "id": "body", "type": "row", "children": [
                  { "id": "left", "type": "column", "size": { "weight": 1 }, "children": [
                    { "id": "list", "type": "block", "size": { "px": 400 }, "content": "coral/sidebar" },
                    { "id": "under", "type": "block", "content": "coral/statusbar" } ] },
                  { "id": "main", "type": "block", "size": { "weight": 2 }, "content": "coral/canvas" } ] } ] }
            """)
        XCTAssertTrue(LayoutFrames(stacked.root, size: small, measures: measures()).wishes.isEmpty)
        XCTAssertTrue(LayoutFrames.showsWhole(stacked.root, in: small, measures: measures()))
    }

    func testAWindowThatCantShowADragStaysWhereItWas() throws {
        let store = store()
        let file = try layout("""
            { "id": "root", "type": "column", "children": [
                { "id": "bar", "type": "block", "content": "coral/topbar" },
                { "id": "body", "type": "row", "children": [
                  { "id": "side", "type": "block", "content": "coral/sidebar" },
                  { "id": "main", "type": "block", "content": "coral/canvas" },
                  { "id": "wall", "type": "block", "size": { "px": 300 }, "content": { "mod": "wall" } } ] } ] }
            """)
        let ui = try make(store, layout: file, keeps: false)
        let line = try XCTUnwrap(frames(ui).handles.last)
        ui.dragLayoutLine(line, by: -50, measures: measures())
        XCTAssertEqual(ui.layout.root.node(id: "wall")?.size, .px(350))
        // In the smallest window the canvas needs 320 points: the wall stops where that is all it leaves (1000 less
        // the sidebar's 252, the canvas's 320 and four gaps), however far the pointer goes.
        ui.dragLayoutLine(line, by: -900, measures: measures())
        XCTAssertEqual(ui.layout.root.node(id: "wall")?.size, .px(396))
        XCTAssertNil(LayoutRoom.problem(ui.layout))
        ui.dragLayoutLine(line, by: -901, measures: measures())
        XCTAssertEqual(ui.layout.root.node(id: "wall")?.size, .px(396), "and stays there")
        // The same by name, said in a toast.
        XCTAssertFalse(ui.changeLayout(.resize("wall", .px(900))))
        XCTAssertTrue(try XCTUnwrap(toasts.last).text.hasPrefix("Not changed: "), toasts.last?.text ?? "")
        XCTAssertTrue(ui.changeLayout(.resize("wall", .px(260))))
        XCTAssertEqual(ui.layout.root.node(id: "wall")?.size, .px(260))
        // A layout that only shows behind the list takes no drag; nor does a build that places no views.
        store.available = { false }
        XCTAssertFalse(ui.layoutLinesDrag)
        ui.dragLayoutLine(line, by: -40, measures: measures())
        XCTAssertEqual(ui.layout.root.node(id: "wall")?.size, .px(260))
    }

    func testALayoutOfTheListKeepsItsOwnAndTheWayHomeForgets() async throws {
        let store = store()
        _ = try XCTUnwrap(PartFiles.layoutsURL(in: folder))
        let file = try layout(tree(), name: "desk")
        try file.fileText.write(to: folder.url.appendingPathComponent("layouts/desk.json"), atomically: true, encoding: .utf8)
        store.start()
        defer { store.stop() }
        let ui = try make(store)
        // A switch between the window's two kinds fades: what it lands on is there a moment later.
        func landed(_ what: String, _ done: () -> Bool) async throws {
            let there = try await eventually { done() && ui.layoutOpacity == 1 }
            XCTAssertTrue(there, what)
        }
        // Coral's own first, dragged; then the layout of the list, with its own. A file that came with something
        // under its name in `.state` (a stranger's, or another layout's that had the name) starts as the file says.
        ui.dragLayoutLine(frames(ui).handles[0], by: 48, measures: measures())
        ui.endLayoutDrag()
        PartFiles.setLayoutState(Data(#"{ "api": 1, "nodes": { "side": { "size": { "px": 400 }, "was": {} } } }"#.utf8), name: "desk", in: folder)
        PartFiles.setLayoutState(Data(#"{ "api": 1, "nodes": {} }"#.utf8), name: "tabs-on-top", in: folder)
        XCTAssertTrue(ui.useLayout("desk"))
        try await landed("another layout starts as its file says") { ui.layout.root == file.root }
        XCTAssertNil(kept("desk"))
        XCTAssertTrue(ui.changeLayout(.resize("side", .px(340))))
        XCTAssertTrue(try XCTUnwrap(kept("desk")).contains(#""px" : 340"#))
        XCTAssertTrue(try XCTUnwrap(kept("coral")).contains(#""px" : 300"#), "each layout's own")
        // Back to Coral's own by the list: as it was left.
        XCTAssertTrue(ui.useLayout(nil))
        try await landed("Coral's own, as wide as it was dragged") { ui.layout.isLists && ui.sidebarWidth == 300 }
        XCTAssertTrue(ui.useLayout("desk"))
        try await landed("the layout's own again") { ui.layout.root.node(id: "side")?.size == .px(340) }
        // An edit to the file wins for the node it changed, and what was kept for it goes.
        let edited = try layout(tree(side: #", "size": { "px": 260 }"#), name: "desk")
        ui.setLayout(edited)
        XCTAssertEqual(ui.layout.root.node(id: "side")?.size, .px(260))
        XCTAssertNil(kept("desk"))
        XCTAssertTrue(ui.changeLayout(.resize("inspector", .px(300))))
        // A layout taken out of the folder takes what was kept for it along: another one under its name starts as
        // its own file says.
        PartFiles.setLayoutState(Data("{}\n".utf8), name: "gone", in: folder)
        XCTAssertNotNil(PartFiles.layoutState("gone", in: folder))
        XCTAssertTrue(PartFiles.removeLayout("gone", in: folder))
        XCTAssertNil(PartFiles.layoutState("gone", in: folder))
        PartFiles.setLayoutState(Data("{}\n".utf8), name: "aside", in: folder)
        PartFiles.setLayoutAside("aside", in: folder)
        XCTAssertNil(PartFiles.layoutState("aside", in: folder))
        // The way home: Coral's own as it ships, what was dragged over it another day forgotten too.
        XCTAssertTrue(ui.resetLayout())
        try await landed("Coral's own as it ships") { ui.layout == .coral }
        XCTAssertNil(kept("coral"))
        XCTAssertNil(kept("tabs-on-top"), "both of Coral's own two")
        XCTAssertNotNil(kept("desk"), "the layout that was on keeps its own, for when it is used again")
        // Its Undo puts both back.
        XCTAssertTrue(ui.undoLastChange())
        try await landed("the layout that was on, as it was") { ui.layout.root.node(id: "inspector")?.size == .px(300) }
        XCTAssertTrue(try XCTUnwrap(kept("coral")).contains(#""px" : 300"#))
        XCTAssertNotNil(kept("tabs-on-top"))
    }

    // MARK: By name, and what agents are told

    func testLayoutResizeIsANamedActionAndAViewsButtons() throws {
        XCTAssertEqual(try CoralAction(name: "layout.resize", arguments: ["side", "px", "320"]), .layoutResize("side", .px(320)))
        XCTAssertEqual(try CoralAction(name: "layout.resize", arguments: ["side", "weight", "2.5"]), .layoutResize("side", .weight(2.5)))
        for wrong in [["side"], ["side", "px"], ["side", "points", "3"], ["side", "px", "wide"], ["side", "px", "nan"], ["Side!", "px", "3"]] {
            XCTAssertThrowsError(try CoralAction(name: "layout.resize", arguments: wrong), "\(wrong)")
        }
        XCTAssertEqual(LayoutClicks.Change(PartAction("layout.resize", args: ["id": .string("side"), "px": .number(320)])), .resize("side", .px(320)))
        XCTAssertEqual(LayoutClicks.Change(PartAction("layout.resize", args: ["id": .string("side"), "weight": .number(2)])), .resize("side", .weight(2)))
        XCTAssertNil(LayoutClicks.Change(PartAction("layout.resize", args: ["id": .string("side")])))
        XCTAssertNil(LayoutClicks.Change(PartAction("layout.resize", args: ["id": .string("side"), "px": .number(3), "weight": .number(2)])))
        XCTAssertNil(LayoutClicks.Change(PartAction("layout.resize", args: ["id": .string("side"), "px": .string("320")])))
        XCTAssertTrue(LayoutClicks.Change.actions.contains("layout.resize"))
        // The check knows the name, so a view that uses it is not warned about.
        let guide = PartGuide.agentsMarkdown(PartFiles.guideHost(for: folder))
        for word in ["\"divider\"", "\"resizable\": false", "layout.resize", "layouts/.state/", "between 200 and 480", "24 points"] {
            XCTAssertTrue(guide.contains(word), word)
        }
        XCTAssertEqual(PartFiles.places.treeSideWidths, 200...480)
        XCTAssertEqual(PartFiles.places.treeDragLeast, 24)
        // The sample loads and the window can show it, with its lines and the sidebar as wide as its file says.
        let sample = try CoralLayout.debug("sized")
        XCTAssertNil(LayoutClicks.problem(sample))
        let frames = LayoutFrames(sample.root, size: size, measures: measures())
        XCTAssertEqual(try XCTUnwrap(frames[.sidebar]).width, 300)
        XCTAssertEqual(frames.dividers.count, 2)
        XCTAssertEqual(frames.handles.map(\.id), ["_.0", "_1_1.0"])
    }
}
