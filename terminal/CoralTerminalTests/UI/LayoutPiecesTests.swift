import CoralKit
import CoralParts
import Darwin
import SwiftUI
import XCTest
@testable import CoralTerminal

/// P4.2 step L5 (docs/36 §10.11): the bar's own items as blocks of the tree, for a
/// look that draws its own bar. A file says a block's size and the item draws the form the block has room for; what
/// every layout shows is held with no `coral/topbar` in the tree; a block under the least refuses its layout; and what
/// an item opens, opens where the room is.
@MainActor
final class LayoutPiecesTests: XCTestCase {
    private let gap = WorkspaceView.gap
    private let size = CGSize(width: 1320, height: 812)
    private var root: URL!
    private var folder: ConfigFolder!

    override func setUpWithError() throws {
        var template = Array((NSTemporaryDirectory() + "pieces.XXXXXX").utf8CString)
        root = URL(fileURLWithPath: try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) }))
            .appendingPathComponent("Coral Terminal", isDirectory: true)
        folder = ConfigFolder(url: root.appendingPathComponent("Parts", isDirectory: true))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    private func measures(windowButtons: Bool = true) -> LayoutFrames.Measures {
        .init(gap: gap, bar: TopBar.height, tabBar: 0, statusBar: 0, sidebar: Sidebar.width, inspector: WorkspaceView.inspectorWidth,
              windowButtons: windowButtons)
    }

    private func layout(_ root: String, lists: String = "") throws -> CoralLayout {
        try CoralLayout.load(Data(#"{ "name": "pieces", "api": 2, "root": \#(root)\#(lists.isEmpty ? "" : ", " + lists) }"#.utf8))
    }

    private func why(_ root: String, lists: String = "") -> String {
        do {
            _ = try layout(root, lists: lists)
            return ""
        } catch {
            return (error as? CoralLayout.LoadError)?.words ?? "\(error)"
        }
    }

    private func frames(_ layout: CoralLayout, in size: CGSize? = nil) -> LayoutFrames {
        LayoutFrames(layout.root, size: size ?? self.size, measures: measures())
    }

    /// A bar of the tree's own along the window's top, clear of the window buttons, over the tab: what each test puts
    /// in the bar, and how tall the bar is.
    private func barred(_ items: String, height: Int = 44, bar: String = "") -> String {
        """
        { "type": "column", "padding": 0, "gap": 0, "children": [
            { "id": "bar", "type": "row", "size": { "px": \(height) }, "padding": [0, 8]\(bar), "children": [
              { "type": "block", "size": { "px": 100 }, "content": { "mod": "title" } }, \(items) ] },
            { "id": "main", "type": "block", "content": "coral/canvas" } ] }
        """
    }

    /// The same along the window's bottom, under a strip of the look's own that takes the window buttons' corner.
    private func stripped(_ items: String, height: Int) -> String {
        """
        { "type": "column", "padding": 0, "gap": 0, "children": [
            { "type": "block", "size": { "px": 44 }, "content": { "mod": "title" } },
            { "id": "main", "type": "block", "content": "coral/canvas" },
            { "id": "strip", "type": "row", "size": { "px": \(height) }, "gap": 8, "children": [ \(items) ] } ] }
        """
    }

    private static let three = """
        { "id": "tabs", "type": "block", "content": "coral/tab-strip" },
        { "id": "search", "type": "block", "size": { "px": 36 }, "content": "coral/search" },
        { "id": "needs", "type": "block", "size": { "px": 64 }, "content": "coral/needs-you" }
        """

    // MARK: Forms

    /// Each item draws the form its block has room for (Figma Q1): the numbers the guide tells an agent.
    func testEachItemDrawsTheFormItsBlockHasRoomFor() {
        func at(_ width: CGFloat, _ height: CGFloat = 44) -> CGSize { CGSize(width: width, height: height) }
        XCTAssertEqual(LayoutPiece.needs(at(56)), .wide)
        XCTAssertEqual(LayoutPiece.needs(at(55)), .corner)
        XCTAssertEqual(LayoutPiece.needs(at(28, 24)), .corner)
        XCTAssertEqual(LayoutPiece.search(at(420)), .field(keys: true))
        XCTAssertEqual(LayoutPiece.search(at(200)), .field(keys: true))
        XCTAssertEqual(LayoutPiece.search(at(199)), .field(keys: false))
        XCTAssertEqual(LayoutPiece.search(at(150)), .field(keys: false))
        XCTAssertEqual(LayoutPiece.search(at(149)), .button)
        XCTAssertEqual(LayoutPiece.switching(at(320, 38)), .strip)
        XCTAssertEqual(LayoutPiece.switching(at(900, 37)), .chip, "a strip too short for tabs is the chip")
        XCTAssertEqual(LayoutPiece.switching(at(319)), .chip)
        XCTAssertEqual(LayoutPiece.switching(at(120, 24)), .chip)
        XCTAssertEqual(LayoutPiece.switching(at(119)), .square)
        XCTAssertEqual(LayoutPiece.switching(at(119, 300)), .column)
        XCTAssertEqual(LayoutPiece.switching(at(44, 300)), .column)
        XCTAssertEqual(LayoutPiece.switching(at(43, 600)), .square, "a mark's square needs 44")
        XCTAssertEqual(LayoutPiece.switching(at(52, 299)), .square, "under three marks' room the square's list holds every tab")
        // A count with more digits needs more room beside its icon.
        XCTAssertEqual(LayoutPiece.needs(at(56), count: 9), .wide)
        XCTAssertEqual(LayoutPiece.needs(at(56), count: 10), .corner)
        XCTAssertEqual(LayoutPiece.needs(at(63), count: 10), .wide)
        XCTAssertEqual(LayoutPiece.needs(at(69), count: 128), .corner)
        XCTAssertTrue(LayoutPiece.counts(at(44), count: 7))
        XCTAssertFalse(LayoutPiece.counts(at(44), count: 12))
        XCTAssertTrue(LayoutPiece.cornerInside(at(28, 24)))
        XCTAssertFalse(LayoutPiece.cornerInside(at(52, 36)))
        XCTAssertEqual(LayoutPiece.switching(at(28, 24)), .square)
        XCTAssertTrue(LayoutPiece.isSmall(at(200, 27)))
        XCTAssertFalse(LayoutPiece.isSmall(at(200, 28)))
        // The strip's own least is the room rules' own for a strip, and the field's the bar's own for its center.
        XCTAssertEqual(LayoutPiece.stripLeast, CGSize(width: LayoutFrames.tabBarLeast, height: TabStrip.height))
        XCTAssertEqual(LayoutPiece.fieldLeast, TopBar.centerLeast)
        XCTAssertEqual(LayoutPiece.fieldMost, TopBar.searchWidth(windowWidth: 10_000))
        // The items are what the bar's and the strip's lists hold.
        let listed: [LayoutElement] = LayoutElement.builtIn.map(\.element).filter { element in
            let slots: Set<LayoutSlot> = element.slots
            return slots == [LayoutSlot.topbar] || slots == [LayoutSlot.tabbar]
        }
        XCTAssertEqual(Set(LayoutPiece.all), Set(listed))
    }

    /// With no size a button takes its own room, and search and the tab strip share what is left.
    func testAnItemWithNoSizeTakesItsOwnRoom() throws {
        let all = ["sidebar-toggle", "tab-strip", "search", "pick", "needs-you", "servers", "connections", "inspector-toggle"]
            .map { #"{ "type": "block", "content": "coral/\#($0)" }"# }.joined(separator: ", ")
        let layout = try layout(barred(all, bar: #", "gap": 0"#))
        XCTAssertNil(LayoutRoom.problem(layout))
        let solved = frames(layout)
        XCTAssertNil(solved[.topBar])
        // A rail of items between the tab and the inspector is not room the ⌘N composer spreads over.
        let between = try self.layout("""
            { "type": "column", "padding": 0, "gap": 0, "children": [
                { "type": "block", "size": { "px": 44 }, "content": { "mod": "title" } },
                { "type": "row", "padding": 8, "gap": 8, "children": [
                  { "type": "block", "content": "coral/canvas" },
                  { "type": "column", "size": { "px": 52 }, "children": [
                    { "type": "block", "content": "coral/tab-strip" }, { "type": "block", "content": "coral/search" },
                    { "type": "block", "content": "coral/needs-you" } ] },
                  { "type": "block", "content": "coral/inspector" } ] } ] }
            """)
        XCTAssertNil(LayoutRoom.problem(between))
        XCTAssertEqual(frames(between).canvasAndInspector, frames(between)[.canvas])
        let own = frames(CoralLayout.coral)
        XCTAssertEqual(own.canvasAndInspector, try XCTUnwrap(own[.canvas]).union(try XCTUnwrap(own[.inspector])))
        let widths: [(LayoutElement, CGFloat)] = [(.sidebarToggle, 28), (.pick, 28), (.inspectorToggle, 28), (.needsYou, 56), (.servers, 44), (.connections, 44)]
        for (piece, width) in widths {
            XCTAssertEqual(solved[piece]?.width, width, piece.words)
            XCTAssertEqual(solved[piece]?.height, 44, piece.words)
        }
        // 1320 less the bar's own padding, the title and the six buttons, in two.
        let buttons: CGFloat = 28 * 3 + 56 + 44 * 2
        let share: CGFloat = (1320 - 16 - 100 - buttons) / 2
        XCTAssertEqual(solved[.search]?.width, share)
        XCTAssertEqual(solved[.tabStrip]?.width, share)
        // Down a rail the buttons are their own side tall and the strip takes what is left: the column of marks.
        let rail = try self.layout("""
            { "type": "column", "padding": 0, "gap": 0, "children": [
                { "type": "block", "size": { "px": 44 }, "content": { "mod": "title" } },
                { "type": "row", "padding": 8, "gap": 8, "children": [
                  { "id": "rail", "type": "column", "size": { "px": 52 }, "gap": 6, "children": [
                    { "type": "block", "content": "coral/tab-strip" }, { "type": "block", "content": "coral/search" },
                    { "type": "block", "content": "coral/needs-you" } ] },
                  { "type": "block", "content": "coral/canvas" } ] } ] }
            """)
        XCTAssertNil(LayoutRoom.problem(rail))
        let railed = frames(rail)
        let left: CGFloat = 812 - 44 - 16 - 28 * 2 - 6 * 2
        XCTAssertEqual(railed[.search]?.size, CGSize(width: 52, height: 28))
        XCTAssertEqual(railed[.needsYou]?.size, CGSize(width: 52, height: 28))
        XCTAssertEqual(railed[.tabStrip]?.size, CGSize(width: 52, height: left))
        XCTAssertEqual(railed.railed, [.tabStrip, .search, .needsYou])
        XCTAssertEqual(solved.railed, [], "a row's items are not in a rail")
    }

    #if DEBUG
    /// The three sample looks (Figma Q2 to Q4) load, hold every rule, and give each item the form the frames show.
    func testTheSampleLooksDrawTheirOwnBar() throws {
        for name in PartsMenu.piecesLayouts {
            let layout = try CoralLayout.debug(name)
            XCTAssertFalse(layout.isLists, name)
            XCTAssertNil(LayoutRoom.problem(layout), name)
            XCTAssertEqual(try CoralLayout.load(Data(layout.fileText.utf8)), layout, name)
            XCTAssertFalse(layout.root.blocks.contains(.topBar), name)
            XCTAssertTrue(layout.hasTabStrip, name)
            XCTAssertEqual(layout.slotsForViews, [.pane, .floating], "\(name): no bar, sidebar or strip of Coral's to move a view to")
            // Each item keeps its form from the smallest window to a large one.
            for size in LayoutRoom.sizes + [size] {
                let solved = frames(layout, in: size)
                let tabs = try XCTUnwrap(solved[.tabStrip]), search = try XCTUnwrap(solved[.search]), needs = try XCTUnwrap(solved[.needsYou])
                switch name {
                case "pieces-bar":
                    XCTAssertEqual(LayoutPiece.switching(tabs.size), .strip)
                    XCTAssertEqual(LayoutPiece.search(search.size), .button)
                    XCTAssertEqual(LayoutPiece.needs(needs.size), .wide)
                    XCTAssertEqual(tabs.minY, 0)
                    XCTAssertFalse(LayoutPiece.isSmall(needs.size))
                    XCTAssertEqual(solved.railed, [])
                case "pieces-rail":
                    XCTAssertEqual(LayoutPiece.switching(tabs.size), .column)
                    XCTAssertEqual(LayoutPiece.search(search.size), .button)
                    XCTAssertEqual(LayoutPiece.needs(needs.size), .corner)
                    XCTAssertEqual(solved.railed, [.tabStrip, .search, .needsYou])
                default:
                    XCTAssertEqual(LayoutPiece.switching(tabs.size), .chip)
                    XCTAssertEqual(LayoutPiece.needs(needs.size), .wide)
                    for frame in [tabs, search, needs] {
                        XCTAssertTrue(LayoutPiece.isSmall(frame.size))
                        XCTAssertEqual(frame.height, 24)
                        XCTAssertEqual(frame.maxY, size.height - 2)
                    }
                    XCTAssertEqual(solved.railed, [])
                }
            }
        }
    }
    #endif

    // MARK: The rules

    /// What every layout shows is held with no bar of Coral's in the tree: each of the three as a block of its own,
    /// not hidden, under nothing hidden and in no stack.
    func testWhatEveryLayoutShowsIsHeldWithNoBar() throws {
        XCTAssertNoThrow(try layout(barred(Self.three)))
        let noNeeds = Self.three.replacingOccurrences(of: #"{ "id": "needs", "type": "block", "size": { "px": 64 }, "content": "coral/needs-you" }"#,
                                                      with: #"{ "type": "block", "content": "coral/pick" }"#)
        XCTAssertEqual(why(barred(noNeeds)), "every layout shows needs you: put coral/needs-you back")
        let noSearch = Self.three.replacingOccurrences(of: #"{ "id": "search", "type": "block", "size": { "px": 36 }, "content": "coral/search" },"#, with: "")
        XCTAssertEqual(why(barred(noSearch)), "every layout shows search: put coral/search back")
        let noTabs = Self.three.replacingOccurrences(of: #"{ "id": "tabs", "type": "block", "content": "coral/tab-strip" },"#, with: "")
        XCTAssertEqual(why(barred(noTabs)),
                       "every layout shows switching agents and projects: put coral/tab-strip, or coral/sidebar with coral/tabs and coral/projects back")
        for (id, required) in [("needs", "needs you"), ("search", "search"), ("tabs", "switching agents and projects")] {
            let hidden = Self.three.replacingOccurrences(of: #"{ "id": "\#(id)", "#, with: #"{ "id": "\#(id)", "hidden": true, "#)
            XCTAssertNotEqual(hidden, Self.three)
            XCTAssertEqual(why(barred(hidden)), "every layout always shows \(required): it can't be hidden or in a stack")
        }
        XCTAssertEqual(why(barred(Self.three, bar: #", "hidden": true"#)), "every layout always shows needs you: it can't be hidden or in a stack")
        let stacked = #"{ "type": "stack", "children": [ { "id": "a", "type": "block", "content": "coral/needs-you" }, { "id": "b", "type": "block", "content": { "mod": "x" } } ] }"#
        XCTAssertEqual(why(barred(Self.three.replacingOccurrences(of: #"{ "id": "needs", "type": "block", "size": { "px": 64 }, "content": "coral/needs-you" }"#, with: stacked))),
                       "every layout always shows needs you: it can't be hidden or in a stack")
        // An item is in the tree or in its list, never both; and a list still needs its strip in the tree.
        XCTAssertEqual(why(barred(Self.three + #", { "type": "block", "content": "coral/search" }"#)), "coral/search is there twice: once is all a layout takes")
        XCTAssertEqual(why(barred(Self.three), lists: #""topbar": { "trailing": ["coral/servers"] }"#),
                       "topbar has items but root has no coral/topbar to show them")
        // One of the optional five may be hidden: nothing every layout shows goes with it.
        XCTAssertNoThrow(try layout(barred(Self.three + #", { "id": "servers", "type": "block", "hidden": true, "content": "coral/servers" }"#)))
    }

    /// A block under the least an item is pressed at refuses its layout, with the numbers; so does one off the window,
    /// one under the window buttons, and a bar the tree names and hides.
    func testABlockWithoutRoomRefusesTheLayout() throws {
        func problem(_ root: String) throws -> String { LayoutRoom.problem(try layout(root)) ?? "" }
        XCTAssertEqual(try problem(barred(Self.three.replacingOccurrences(of: #""size": { "px": 64 }"#, with: #""size": { "px": 20 }"#))),
                       "in the smallest window (1000 × 600) coral/needs-you gets 20 × 44 points and needs 28 × 24")
        XCTAssertEqual(try problem(stripped(Self.three, height: 20)),
                       "in the smallest window (1000 × 600) coral/tab-strip gets 884 × 20 points and needs 28 × 24")
        XCTAssertEqual(try problem(stripped(Self.three, height: 24)), "", "24 tall is the small size")
        // A bar along the top that is shorter than the window buttons' row leaves them over what is under it: one of
        // Coral's own there is refused, as it always was.
        XCTAssertEqual(try problem(barred(Self.three, height: 30)),
                       "coral/canvas is under the window buttons: leave them 84 × 44 points in the window's top-left corner")
        // A neighbor that asks for more than the bar has pushes an item off the window.
        XCTAssertEqual(try problem(barred(#"{ "type": "block", "size": { "px": 5000 }, "content": { "mod": "wide" } }, "# + Self.three)),
                       "in the smallest window (1000 × 600) coral/needs-you is pushed off the window: something beside it asks for more room than there is")
        // In the window's top-left corner an item would be under the window buttons; in full screen there are none,
        // and the layout is held in every state.
        let cornered = """
            { "type": "column", "padding": 0, "gap": 0, "children": [
                { "type": "row", "size": { "px": 44 }, "children": [ \(Self.three) ] },
                { "type": "block", "content": "coral/canvas" } ] }
            """
        XCTAssertEqual(try problem(cornered), "coral/tab-strip is under the window buttons: leave them 84 × 44 points in the window's top-left corner")
        // With Coral's own air, where the tree says none, an item still sits in the buttons' row, as the bar does: it
        // is not pushed under it as a card is.
        let aired = """
            { "type": "column", "children": [
                { "type": "row", "size": { "px": 44 }, "children": [ \(Self.three) ] },
                { "type": "block", "content": "coral/canvas" } ] }
            """
        XCTAssertEqual(try problem(aired), "coral/tab-strip is under the window buttons: leave them 84 × 44 points in the window's top-left corner")
        let room = LayoutFrames(try layout(aired).root, size: size, measures: measures(windowButtons: false))
        XCTAssertEqual(room[.needsYou], CGRect(x: 1320 - 8 - 64, y: 8, width: 64, height: 44), "8 from the window's edges, in a row 44 tall")
        // A bar of Coral's that the tree names can't be hidden; one it leaves out is not asked for.
        let hiddenBar = """
            { "type": "column", "children": [
                { "type": "block", "hidden": true, "content": "coral/topbar" },
                { "type": "row", "children": [ { "type": "block", "content": "coral/sidebar" }, { "type": "block", "content": "coral/canvas" },
                  { "type": "block", "size": { "px": 40 }, "content": "coral/search" }, { "type": "block", "content": "coral/needs-you" } ] } ] }
            """
        XCTAssertEqual(LayoutRoom.problem(try layout(hiddenBar, lists: #""sidebar": ["coral/tabs", "coral/projects"]"#)),
                       "coral/topbar has no place: it can't be hidden")
    }

    /// A side that was given a width gives way before an item beside the tab loses the least it is pressed at.
    func testASideGivesWayBeforeAnItemLosesItsRoom() throws {
        let layout = try layout("""
            { "type": "row", "children": [
                { "type": "block", "size": { "px": 480 }, "content": "coral/sidebar" },
                { "type": "column", "children": [
                  { "type": "row", "size": { "px": 44 }, "children": [
                    { "type": "block", "content": "coral/search" }, { "type": "block", "content": "coral/needs-you" } ] },
                  { "type": "row", "children": [ { "type": "block", "content": "coral/canvas" }, { "type": "block", "size": { "px": 480 }, "content": "coral/inspector" } ] } ] } ] }
            """, lists: #""sidebar": ["coral/tabs", "coral/projects"]"#)
        XCTAssertNil(LayoutRoom.problem(layout))
        for width in stride(from: 1000.0, through: 1600, by: 50) {
            let solved = frames(layout, in: CGSize(width: width, height: 700))
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(solved[.needsYou]).width, LayoutPiece.least.width, "\(width)")
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(solved[.canvas]).width, LayoutFrames.canvasLeast, "\(width)")
        }
    }

    /// Found by the security review: two sides that both give way, by one measure, moved what shares their row 180
    /// points in 10 of window width, at widths the room rules don't solve. An item was then under the window buttons,
    /// or a column crossed their corner, slid under their row and pushed an item off the window's bottom. The window
    /// gives a side its wish only where every rule holds of what that makes.
    func testNoWidthBetweenTheSolvedOnesPutsAnItemWhereARuleForbids() throws {
        let sidebar = #""sidebar": ["coral/project-header", "coral/new-agent", "coral/overview", "coral/tabs", "coral/projects"]"#
        let underButtons = try layout("""
            {"type":"row","children":[{"type":"row","size":{"weight":1.4},"children":[{"type":"column","children":[{"type":"row","size":{"px":28},"children":[{"type":"block","content":{"mod":"crew-board"}},{"type":"block","size":{"px":28},"content":"coral/needs-you"}]},{"type":"block","content":{"mod":"crew-board","props":{"role":"wall"}}}]},{"type":"block","size":{"px":380},"content":"coral/sidebar"}]},{"type":"block","size":{"px":210},"content":"coral/inspector"},{"type":"column","children":[{"type":"block","content":"coral/canvas"},{"type":"block","size":{"px":28},"content":"coral/search"}]}]}
            """, lists: sidebar)
        let offBottom = try layout("""
            {"type":"row","children":[{"type":"row","size":{"weight":1.4},"children":[{"type":"block","content":{"mod":"crew-board"}},{"type":"column","size":{"px":60},"children":[{"type":"block","size":{"px":548},"content":{"mod":"crew-board","props":{"role":"wall"}}},{"type":"block","size":{"px":28},"content":"coral/needs-you"}]},{"type":"block","size":{"px":330},"content":"coral/sidebar"}]},{"type":"block","size":{"px":210},"content":"coral/inspector"},{"type":"column","children":[{"type":"block","content":"coral/canvas"},{"type":"block","size":{"px":28},"content":"coral/search"}]}]}
            """, lists: sidebar)
        let buttons = CGRect(x: 0, y: 0, width: TopBar.lightsWidth, height: TopBar.height)
        for (name, layout) in [("under the buttons", underButtons), ("off the bottom", offBottom)] {
            guard LayoutRoom.problem(layout) == nil else { continue }
            for width in stride(from: 1000.0, through: 1400, by: 1) {
                for height in [600.0, 627, 900] {
                    let window = CGSize(width: width, height: height)
                    let solved = frames(layout, in: window)
                    XCTAssertNil(LayoutJudge.problem(frames: solved.frames, blocks: solved.blocks, root: layout.root, window: window, measures: measures()),
                                 "\(name) at \(width) × \(height)")
                    let needs = try XCTUnwrap(solved[.needsYou])
                    // To the half point the rule itself allows.
                    let under = needs.intersection(buttons)
                    XCTAssertTrue(under.isNull || under.width <= 0.5 || under.height <= 0.5, "\(name) at \(width) × \(height): \(needs)")
                    XCTAssertLessThanOrEqual(needs.maxY, height + 0.5, "\(name) at \(width) × \(height)")
                }
            }
        }
    }

    // MARK: What an item opens

    /// A dropdown opens under its button from a bar along the top, exactly as it did; over it from the window's
    /// lower half; and beside it, toward the window's middle, from a rail.
    func testADropdownOpensWhereTheRoomIs() {
        let window = CGSize(width: 1320, height: 812), width = TopBar.menuWidth
        // Coral's own bar: the bell at its right end.
        let bell = CGRect(x: 1180, y: 8, width: 56, height: 28)
        let under = TopBar.menuPlace(anchor: bell, width: width, window: window, railed: false)
        XCTAssertEqual(under, .init(x: TopBar.menuX(anchor: bell, width: width, windowWidth: 1320), y: TopBar.height + 4, rises: false,
                                    maxHeight: 812 - 48 - 8, leads: false))
        // The strip's own chip, under the bar: under the chip.
        let chip = CGRect(x: 12, y: 48, width: 120, height: 30)
        XCTAssertEqual(TopBar.menuPlace(anchor: chip, width: 264, window: window, railed: false).y, 82)
        // A strip along the bottom (Figma Q4): the list rises from 4 points over its button and stays in the window.
        let low = CGRect(x: 12, y: 786, width: 200, height: 24)
        let over = TopBar.menuPlace(anchor: low, width: 280, window: window, railed: false)
        XCTAssertEqual(over, .init(x: 12, y: 782, rises: true, maxHeight: 774, leads: true))
        // A rail down the left (Figma Q3): beside the bell, its bottom on the bell's; down the right, to its left.
        let railBell = CGRect(x: 16, y: 762, width: 36, height: 36)
        let beside = TopBar.menuPlace(anchor: railBell, width: width, window: window, railed: true)
        XCTAssertEqual(beside, .init(x: 58, y: 798, rises: true, maxHeight: 790, beside: true, leads: true))
        let right = TopBar.menuPlace(anchor: CGRect(x: 1268, y: 60, width: 36, height: 36), width: width, window: window, railed: true)
        XCTAssertEqual(right, .init(x: 1268 - 6 - width, y: 60, rises: false, maxHeight: 812 - 60 - 8, beside: true, leads: false))
        // Every card stays 8 points inside the window, wherever its button is.
        for x in stride(from: -20.0, through: 1320, by: 37) {
            for y in stride(from: 0.0, through: 800, by: 41) {
                for railed in [true, false] {
                    let place = TopBar.menuPlace(anchor: CGRect(x: x, y: y, width: 30, height: 26), width: width, window: window, railed: railed)
                    XCTAssertGreaterThanOrEqual(place.x, 8)
                    XCTAssertLessThanOrEqual(place.x + width, 1312)
                    XCTAssertLessThanOrEqual(place.rises ? place.y : place.y + place.maxHeight, 804.01)
                    XCTAssertGreaterThanOrEqual(place.rises ? place.y - place.maxHeight : place.y, 7.99)
                }
            }
        }
        XCTAssertEqual(TopBar.piece(of: .needs), .needsYou)
        XCTAssertEqual(TopBar.piece(of: .switchList), .tabStrip)
        XCTAssertNil(TopBar.piece(of: .yours("deploys")))
    }

    /// The chip's and the square's list: the open project's tabs, those that need you first, then the projects. A
    /// row's id says which it is, and ↵ opens it as its own list would.
    func testTheSwitchListIsTheTabsThenTheProjects() throws {
        let model = WorkspaceModel(source: SampleWorkspace())
        let suite = "LayoutPiecesTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let ui = WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), layout: .tabsOnTop)
        let tabs = SwitchList.tabs(model)
        XCTAssertEqual(Set(tabs.map(\.id)), Set(model.tabs.filter { $0.projectID == model.selectedProjectID }.map(\.id)), "a folded group's tabs too")
        let needing = tabs.prefix { $0.status == .needsYou }
        XCTAssertFalse(needing.isEmpty)
        XCTAssertFalse(tabs.dropFirst(needing.count).contains { $0.status == .needsYou })
        let rows = SwitchList.rows(model)
        XCTAssertEqual(rows, tabs.map { .tab($0.id) } + model.listedProjects.map { .project($0.id) })
        XCTAssertEqual(TopBar.rows(for: .switchList, model: model, ui: ui), rows.map(\.id))
        for row in rows { XCTAssertEqual(SwitchList.Row(id: row.id), row) }
        XCTAssertNil(SwitchList.Row(id: "claude-1"))
        // A tab and a project of one name are two rows.
        XCTAssertNotEqual(SwitchList.Row.tab("x").id, SwitchList.Row.project("x").id)
        // It opens on the open tab's row; with Overview showing, on the first.
        let other = try XCTUnwrap(tabs.last)
        model.selectTab(other.id)
        XCTAssertEqual(SwitchList.openRow(model, home: false), SwitchList.rows(model).firstIndex(of: .tab(other.id)))
        XCTAssertEqual(SwitchList.openRow(model, home: true), 0)
        // The dot: every tab that needs the person but the one in front of them.
        let total = model.totalNeedsCount
        XCTAssertGreaterThan(total, 0)
        XCTAssertEqual(SwitchList.othersNeeding(model, home: true), total)
        let waiting = try XCTUnwrap(needing.first)
        model.selectTab(waiting.id)
        XCTAssertEqual(SwitchList.othersNeeding(model, home: false), total - 1)
        // ↵ on a row: a tab opens, a project is switched to, and the list closes.
        let actions = model.actions
        ui.toggleTopMenu(.switchList)
        TopBar.open(SwitchList.Row.tab(other.id).id, in: .switchList, actions: actions, ui: ui)
        XCTAssertEqual(model.selectedTabID, other.id)
        XCTAssertNil(ui.topMenu)
        let project = try XCTUnwrap(model.listedProjects.first { $0.id != model.selectedProjectID })
        ui.toggleTopMenu(.switchList)
        TopBar.open(SwitchList.Row.project(project.id).id, in: .switchList, actions: actions, ui: ui)
        XCTAssertEqual(model.selectedProjectID, project.id)
        XCTAssertNil(ui.topMenu)
        // A row that is neither does nothing.
        ui.toggleTopMenu(.switchList)
        TopBar.open("claude-1", in: .switchList, actions: actions, ui: ui)
        XCTAssertEqual(model.selectedProjectID, project.id)
    }

    /// The tab list's keys walk the strip's order wherever the strip is: in its list, or a block of its own.
    func testATreeWithTheStripAsABlockHasTheTabStrip() throws {
        XCTAssertTrue(CoralLayout.tabsOnTop.hasTabStrip)
        XCTAssertFalse(CoralLayout.coral.hasTabStrip)
        XCTAssertTrue(try layout(barred(Self.three)).hasTabStrip)
        // Beside a sidebar's own tab list the keys walk that list, whatever small form the strip has elsewhere.
        let both = try layout("""
            { "type": "row", "children": [ { "type": "block", "content": "coral/sidebar" },
                { "type": "column", "children": [
                  { "type": "row", "size": { "px": 44 }, "children": [ \(Self.three) ] },
                  { "type": "block", "content": "coral/canvas" } ] } ] }
            """, lists: #""sidebar": ["coral/tabs", "coral/projects"]"#)
        XCTAssertFalse(both.hasTabStrip)
    }

    /// ⌘0 in a window with no sidebar lists the projects from a button that is on screen: the bar's own, the strip's
    /// project chip, or the strip's chip or square; never a list with no place. And a rename has a field to be typed in.
    func testCommandZeroOpensAListWhoseButtonIsThere() throws {
        func ui(_ layout: CoralLayout) throws -> WorkspaceUI {
            let suite = "LayoutPiecesTests-\(UUID().uuidString)"
            addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
            return WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), layout: layout)
        }
        let onTop = try ui(.tabsOnTop)
        onTop.toggleSidebar(projectRow: 2, switchRow: 9)
        XCTAssertEqual(onTop.topMenu, .projects, "tabs on top, as it was")
        XCTAssertEqual(onTop.topMenuSelection, 2)
        let pieces = try ui(try layout(barred(Self.three)))
        pieces.toggleSidebar(projectRow: 2, switchRow: 9)
        XCTAssertEqual(pieces.topMenu, .switchList)
        XCTAssertEqual(pieces.topMenuSelection, 9)
        pieces.closeTopMenu()
        pieces.topMenuAnchors[.switcher] = CGRect(x: 300, y: 8, width: 120, height: 30)
        pieces.toggleSidebar(projectRow: 2, switchRow: 9)
        XCTAssertEqual(pieces.topMenu, .switcher, "the strip's own project chip is on screen")
        XCTAssertEqual(pieces.topMenuSelection, 2)
        // A tab's name is edited in the sidebar's list or on a strip that is drawn.
        XCTAssertTrue(try ui(.coral).showsTabNames)
        XCTAssertFalse(pieces.showsTabNames)
        pieces.stripFrame = CGRect(x: 300, y: 3, width: 600, height: 38)
        XCTAssertTrue(pieces.showsTabNames)
    }

    // MARK: Paint, pick mode, the guide

    /// An item is marks and words on whatever its block paints: it is one of the pieces Coral's own color comes back
    /// under where the paint would leave it unread, and it draws in its stronger set over any paint.
    func testAnItemOverPaintIsHeldAsTheBarIs() throws {
        let plain = try layout(barred(Self.three))
        XCTAssertEqual(frames(plain).painted(gap: gap), [])
        let painted = try layout(barred(Self.three, bar: ##", "background": "#f2e9d0""##))
        let solved = frames(painted)
        XCTAssertEqual(solved.painted(gap: gap), [.tabStrip, .search, .needsYou])
        let onWindow = solved.onWindow(gap: gap)
        // Each as large as its own drawing, in its block's middle: the strip its block's width, the two buttons theirs.
        let strip = try XCTUnwrap(solved[.tabStrip]), search = try XCTUnwrap(solved[.search]), needs = try XCTUnwrap(solved[.needsYou])
        XCTAssertEqual(onWindow.first { $0.piece == .tabStrip }?.rect, CGRect(x: strip.minX, y: 3, width: strip.width, height: 38))
        XCTAssertEqual(onWindow.first { $0.piece == .search }?.rect, CGRect(x: search.midX - 14, y: 8, width: 28, height: 28))
        XCTAssertEqual(onWindow.first { $0.piece == .needsYou }?.rect, CGRect(x: needs.midX - 28, y: 8, width: 56, height: 28))
        XCTAssertEqual(LayoutPiece.columnMost, AgentRail.width)
        XCTAssertEqual(LayoutPiece.drawn(.tabStrip, in: CGSize(width: 52, height: 400)), CGSize(width: 52, height: 400))
        XCTAssertEqual(LayoutPiece.drawn(.tabStrip, in: CGSize(width: 200, height: 24)), CGSize(width: 200, height: 24))
        XCTAssertEqual(LayoutPiece.drawn(.tabStrip, in: CGSize(width: 300, height: 44)), CGSize(width: 240, height: 30))
        XCTAssertEqual(LayoutPiece.drawn(.tabStrip, in: CGSize(width: 300, height: 29)), CGSize(width: 240, height: 29), "never taller than its block")
        XCTAssertEqual(LayoutPiece.drawn(.search, in: CGSize(width: 900, height: 44)), CGSize(width: 420, height: 28))
        XCTAssertEqual(LayoutPiece.drawn(.servers, in: CGSize(width: 28, height: 24)), CGSize(width: 24, height: 24))
        // Dark words of a light window over a dark bar, and light words over a pale one: a plate under each item.
        let dark = LayoutContrast.Shade(red: 0.06, green: 0.06, blue: 0.07, alpha: 1), light = LayoutContrast.Shade(red: 0.93, green: 0.93, blue: 0.94, alpha: 1)
        let pale = LayoutContrast.Shade(red: 0.95, green: 0.91, blue: 0.82, alpha: 1)
        let plates = solved.plates(gap: gap, base: LayoutContrast.Hull(low: dark, high: dark), chrome: dark,
                                   words: [.init(shade: light, least: LayoutContrast.wordsLeast)], increased: false) { _ in pale }
        XCTAssertEqual(Set(plates.map(\.piece)), [.tabStrip, .search, .needsYou])
        XCTAssertTrue(plates.allSatisfy { $0.strength > 0.5 && $0.radius == 8 })
        let none = solved.plates(gap: gap, base: LayoutContrast.Hull(low: dark, high: dark), chrome: dark,
                                 words: [.init(shade: light, least: LayoutContrast.wordsLeast)], increased: false) { _ in dark }
        XCTAssertEqual(none, [])
    }

    /// Pick mode's click catcher leaves the items their clicks, as it leaves Coral's bar its own.
    func testPickModeLeavesTheItemsTheirClicks() throws {
        let solved = frames(try layout(barred(Self.three)))
        XCTAssertEqual(solved.pieceRects.count, 3)
        for (rect, piece) in zip(solved.pieceRects, [LayoutElement.tabStrip, .search, .needsYou]) {
            XCTAssertTrue(try XCTUnwrap(solved[piece]).contains(rect), piece.words)
        }
        let window = CGRect(origin: .zero, size: size)
        let catcher = PickCatch(top: 0, holes: solved.pieceRects).path(in: window)
        for hole in solved.pieceRects {
            XCTAssertFalse(catcher.contains(CGPoint(x: hole.midX, y: hole.midY), eoFill: true))
        }
        XCTAssertTrue(catcher.contains(CGPoint(x: 50, y: 20), eoFill: true), "the look's own title is picked like anything else")
        XCTAssertTrue(catcher.contains(CGPoint(x: 600, y: 400), eoFill: true))
        // Under Coral's own bar nothing changes: the bar's height stays clear. A hole that reaches into the bar's
        // height is a hole only where the catcher is.
        let barred = PickCatch(top: TopBar.height, holes: [CGRect(x: 580, y: 30, width: 40, height: 40)]).path(in: window)
        XCTAssertFalse(barred.contains(CGPoint(x: 600, y: 20), eoFill: true))
        XCTAssertFalse(barred.contains(CGPoint(x: 600, y: 36), eoFill: true))
        XCTAssertFalse(barred.contains(CGPoint(x: 600, y: 60), eoFill: true))
        XCTAssertTrue(barred.contains(CGPoint(x: 600, y: 80), eoFill: true))
    }

    /// The guide tells an agent the items, the forms with the window's own numbers, and a bar that loads as it says.
    func testTheGuideTellsAnAgentHowToDrawItsOwnBar() throws {
        let places = PartFiles.places
        XCTAssertEqual(places.treeItems, ["coral/sidebar-toggle", "coral/tab-strip", "coral/search", "coral/pick", "coral/updates",
                                          "coral/usage", "coral/needs-you", "coral/servers", "coral/connections", "coral/inspector-toggle"])
        XCTAssertEqual(places.treeItemLeast, "28 × 24")
        let guide = PartGuide.agentsMarkdown(PartFiles.guideHost(for: folder))
        for line in ["A look that draws its own bar leaves `coral/topbar` out", "`\"coral/needs-you\"`",
                     "the bell with its count beside it from 56 wide", "the field from 150 wide (its key hint from 200, 420 at most)",
                     "the strip of tabs from 320 × 38, a chip with the open tab's name from 120 wide",
                     "in a block 44 to 119 wide and 300 tall or more", "with their count from 44 wide",
                     "In a block under 28 tall an item is drawn small; under 28 × 24 the layout is refused",
                     "In the window's top-left 84 × 44 put a mod", "beside it from a column 120 wide or less",
                     "or `coral/tab-strip` as a block"] {
            XCTAssertTrue(guide.contains(line), line)
        }
        XCTAssertFalse(guide.contains("Not yet drawn"))
        // The row the guide shows, over a tab, is a layout the window draws.
        let start = try XCTUnwrap(guide.range(of: #"{ "type": "row", "size": { "px": 46 }"#)), end = try XCTUnwrap(guide.range(of: "] }`. In the window's top-left"))
        let row = String(guide[start.lowerBound..<end.lowerBound]) + "] }"
        let shown = try layout(#"{ "type": "column", "padding": 0, "gap": 0, "children": [ \#(row.replacingOccurrences(of: "<folder>", with: "crew")), { "type": "block", "content": "coral/canvas" } ] }"#)
        XCTAssertNil(LayoutRoom.problem(shown))
        XCTAssertEqual(LayoutPiece.switching(try XCTUnwrap(frames(shown)[.tabStrip]).size), .strip)
    }

    // MARK: Drawn

    /// Every form is drawn, at the size its block gives: the count beside the bell and on its corner are two
    /// pictures, the small size is 24 tall, and a whole look's items draw in one pass with the sample workspace.
    func testEveryFormIsDrawn() throws {
        let model = WorkspaceModel(source: SampleWorkspace())
        let suite = "LayoutPiecesTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let ui = WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), layout: .tabsOnTop)
        let actions = model.actions
        XCTAssertGreaterThan(model.totalNeedsCount, 0)
        func drawn(_ view: some View) throws -> (size: CGSize, pixels: [UInt8]) {
            let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark))
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage)
            let rep = NSBitmapImageRep(cgImage: image)
            return (CGSize(width: image.width / 2, height: image.height / 2),
                    Array(UnsafeBufferPointer(start: try XCTUnwrap(rep.bitmapData), count: rep.bytesPerRow * rep.pixelsHigh)))
        }
        func item(_ element: LayoutElement, _ form: BarForm) -> some View {
            BarItem(element: element, actions: actions, ui: ui, windowWidth: LayoutPiece.fieldMost / 0.32, centerWidth: 160, form: form)
                .padding(8)
                .background(Theme.chrome)
        }
        let wide = try drawn(item(.needsYou, BarForm())), corner = try drawn(item(.needsYou, BarForm(counts: false, block: true)))
        XCTAssertGreaterThan(wide.size.width, corner.size.width, "the pill is beside the bell")
        XCTAssertEqual(corner.size, CGSize(width: 28 + 16, height: 28 + 16))
        // The corner's count is amber on the bell: pixels the bell alone doesn't have.
        let amber = { (pixels: [UInt8]) in stride(from: 0, to: pixels.count - 3, by: 4).filter { pixels[$0] > 200 && pixels[$0 + 1] > 130 && pixels[$0 + 2] < 90 }.count }
        XCTAssertGreaterThan(amber(corner.pixels), 40)
        XCTAssertEqual(try drawn(item(.needsYou, BarForm(counts: false, small: true, block: true))).size, CGSize(width: 24 + 16, height: 24 + 16))
        XCTAssertEqual(try drawn(item(.search, BarForm(search: .button, block: true))).size, CGSize(width: 28 + 16, height: 28 + 16))
        XCTAssertEqual(try drawn(item(.search, BarForm(search: .field(keys: false)))).size, CGSize(width: 160 + 16, height: 28 + 16))
        XCTAssertEqual(try drawn(item(.search, BarForm(small: true, search: .field(keys: true)))).size.height, 24 + 16)
        let counted = try drawn(item(.connections, BarForm())), bare = try drawn(item(.connections, BarForm(counts: false, block: true)))
        XCTAssertGreaterThanOrEqual(counted.size.width, bare.size.width)
        for element in [LayoutElement.sidebarToggle, .inspectorToggle, .servers, .connections] {
            XCTAssertEqual(try drawn(item(element, BarForm(counts: false, small: true, block: true))).size.height, 24 + 16, element.words)
        }
        #if DEBUG
        // A whole look's items, each in its block: something is drawn in every one.
        for name in PartsMenu.piecesLayouts {
            let layout = try CoralLayout.debug(name)
            let solved = frames(layout)
            let picture = try drawn(PiecesHost(frames: solved, actions: actions, ui: ui, size: size))
            XCTAssertEqual(picture.size, size, name)
            let rowBytes = picture.pixels.count / Int(size.height * 2)
            for piece in [LayoutElement.tabStrip, .search, .needsYou] {
                let frame = try XCTUnwrap(solved[piece])
                var lit = 0
                for y in stride(from: Int(frame.minY * 2), to: Int(frame.maxY * 2), by: 1) {
                    for x in stride(from: Int(frame.minX * 2), to: Int(frame.maxX * 2), by: 1) where picture.pixels[y * rowBytes + x * 4 + 3] > 40 {
                        lit += 1
                    }
                }
                XCTAssertGreaterThan(lit, 60, "\(name) \(piece.words)")
            }
        }
        #endif
    }
}

/// The items of a look on a clear ground, for a picture of them: the window's own drawing of them, with a namespace
/// for the marks.
private struct PiecesHost: View {
    let frames: LayoutFrames
    let actions: CoralActions
    let ui: WorkspaceUI
    let size: CGSize

    @Namespace private var marks

    var body: some View {
        ZStack(alignment: .topLeading) {
            LayoutPieces(frames: frames, window: size, actions: actions, ui: ui, menus: TabMenus(actions: actions, ui: ui), marks: marks)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
}
