import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// P4.2 step L3 (docs/36 §10.1): a view of the person's own as a block of the window's
/// tree. The window draws such a tree; one view fills several blocks, each a copy of its own in the real runner with
/// its block's `props` and its own state; a block that asks for more room than there is never lies over Coral's own
/// pieces; and one block can be taken out of the window or moved to a slot.
@MainActor
final class YoursBlocksTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!
    private var manager: PartsManager!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("YoursBlocks-\(UUID().uuidString)").resolvingSymlinksInPath()
        folder = ConfigFolder(url: root.appendingPathComponent("App/Parts", isDirectory: true), mirrorsToDatabase: false)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try folder.prepare()
        manager = PartsManager(folder: folder, client: PartsRunnerClient())
        await manager.client.setPacing(.zero)
    }

    override func tearDown() async throws {
        manager.stop()
        manager.holdBlocks([:])
        await manager.idle()
        for id in manager.parts.keys { await manager.client.unload(part: id) }
        try? FileManager.default.removeItem(at: root)
    }

    private func needsRunner() throws {
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
    }

    private func load(_ json: String) throws -> CoralLayout { try CoralLayout.load(Data(json.utf8)) }

    private static let measures = LayoutFrames.Measures(gap: WorkspaceView.gap, bar: TopBar.height, tabBar: 0, statusBar: 0,
                                                        sidebar: Sidebar.width, inspector: 0)

    // MARK: The layout

    /// The Debug sample (Figma U2's scene) is a layout the window draws: three blocks of one view, each in its room,
    /// none over Coral's own pieces, each with its own key and props.
    func testTheSampleWithOneViewInThreeBlocksIsDrawn() throws {
        let layout = try load(PartsMenu.crewLayout)
        XCTAssertFalse(layout.isLists)
        XCTAssertNil(LayoutRoom.problem(layout))
        XCTAssertEqual(layout.slot(of: "crew-board"), .window)
        XCTAssertEqual(try load(layout.fileText), layout, "it survives its own file")

        let frames = LayoutFrames(layout.root, size: LayoutRoom.smallest, measures: Self.measures)
        XCTAssertEqual(frames.blocks.map(\.key), ["today", "wall", "strip"])
        XCTAssertEqual(frames.blocks.map(\.view.props), [.object(["role": .string("today")]), .object(["role": .string("wall")]),
                                                        .object(["role": .string("header")])])
        let wall = try XCTUnwrap(frames.blocks.first { $0.key == "wall" }).frame
        let strip = try XCTUnwrap(frames.blocks.first { $0.key == "strip" }).frame
        let today = try XCTUnwrap(frames.blocks.first { $0.key == "today" }).frame
        XCTAssertEqual(wall.width, 300)
        XCTAssertEqual(strip.height, 44)
        XCTAssertEqual(today.height, 132)
        let canvas = try XCTUnwrap(frames[.canvas]), sidebar = try XCTUnwrap(frames[.sidebar]), bar = try XCTUnwrap(frames[.topBar])
        // Coral keeps its 8 points between a block and what is beside it.
        XCTAssertEqual(canvas.minX - wall.maxX, WorkspaceView.gap)
        XCTAssertEqual(canvas.minY - strip.maxY, WorkspaceView.gap)
        XCTAssertEqual(today.minY - sidebar.maxY, WorkspaceView.gap)
        for block in [wall, strip, today] {
            for piece in [canvas, sidebar, bar] { XCTAssertTrue(block.intersection(piece).isEmpty) }
            XCTAssertTrue(CGRect(origin: .zero, size: LayoutRoom.smallest).contains(block))
        }

        // What the manager keeps a copy for: every block, by its key, with what it is for.
        let places = layout.blockPlaces
        XCTAssertEqual(Set(places.keys.map(\.name)), ["crew-board.b.today", "crew-board.b.wall", "crew-board.b.shift", "crew-board.b.strip"],
                       "the stack's other face too")
        XCTAssertEqual(places[PartPlace(id: "crew-board", block: "wall")], .some(.object(["role": .string("wall")])))
    }

    /// A stack shows its active child, and a block with no id is told apart by where it is. A copy's name is never a
    /// view's own nor an edit's trial.
    func testAStackShowsOneFaceAndBlocksAreKeyedByIdOrPlace() throws {
        let layout = try load(#"""
            { "name": "x", "api": 2, "root": { "type": "column", "children": [
                { "type": "block", "content": "coral/topbar" },
                { "type": "row", "children": [
                  { "type": "block", "content": "coral/sidebar" },
                  { "type": "block", "content": "coral/canvas" },
                  { "id": "side", "type": "stack", "size": { "px": 200 }, "active": "b", "children": [
                    { "id": "a", "type": "block", "content": { "mod": "notes", "props": { "page": 1 } } },
                    { "id": "b", "type": "block", "content": { "mod": "notes", "props": { "page": 2 } } } ] },
                  { "type": "block", "size": { "px": 100 }, "content": { "mod": "notes" } } ] } ] },
              "sidebar": ["coral/project-header", "coral/tabs", "coral/projects"],
              "topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] } }
            """#)
        XCTAssertNil(LayoutRoom.problem(layout))
        let frames = LayoutFrames(layout.root, size: CGSize(width: 1400, height: 800), measures: Self.measures)
        XCTAssertEqual(frames.blocks.map(\.key), ["b", "_1_3"], "the stack's other face has no place")
        XCTAssertEqual(frames.blocks[0].frame.width, 200)
        // The copies are kept for every block, shown or not.
        XCTAssertEqual(Set(layout.blockPlaces.keys.map(\.name)), ["notes.b.a", "notes.b.b", "notes.b._1_3"])
        XCTAssertEqual(PartPlace(id: "notes").name, "notes")
        for name in layout.blockPlaces.keys.map(\.name) {
            XCTAssertFalse(PartFiles.isID(name), "no view's folder can be named as a copy is")
            XCTAssertNotEqual(name, "notes" + PartsManager.trial)
        }
    }

    /// A view's block that asks for more room than its row has would lie over what is beside it. The window refuses
    /// the layout, with the view named.
    func testABlockThatAsksForTooMuchIsRefused() throws {
        func layout(_ size: String) throws -> CoralLayout {
            try load(#"""
                { "name": "x", "api": 2, "root": { "type": "column", "children": [
                    { "type": "block", "content": "coral/topbar" },
                    { "type": "row", "children": [
                      { "type": "column", "size": { "px": 300 }, "children": [
                        { "type": "row", "children": [ { "type": "block", "size": \#(size), "content": { "mod": "wide" } } ] } ] },
                      { "type": "block", "content": "coral/canvas" },
                      { "type": "block", "content": "coral/sidebar" } ] } ] },
                  "sidebar": ["coral/project-header", "coral/tabs", "coral/projects"],
                  "topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] } }
                """#)
        }
        XCTAssertNil(LayoutRoom.problem(try layout(#"{ "weight": 1 }"#)))
        let over = try XCTUnwrap(LayoutRoom.problem(try layout(#"{ "px": 5000 }"#)))
        XCTAssertTrue(over.contains("the mod \"wide\""), over)
        XCTAssertTrue(over.contains("pushed off the window") || over.contains("drawn over each other"), over)
    }

    /// A column of the sidebar and a view's block is as wide as the sidebar. One that holds Coral's bar over the
    /// sidebar shares its row as it did before views could be blocks, so a tree L2 took is still taken.
    func testOnlyAColumnOfTheSidebarAndViewsIsAsWideAsTheSidebar() throws {
        let barOverSidebar = try load(#"""
            { "name": "x", "api": 2, "root": { "type": "row", "children": [
                { "type": "column", "children": [
                  { "type": "block", "content": "coral/topbar" }, { "type": "block", "content": "coral/sidebar" } ] },
                { "type": "column", "children": [ { "type": "block", "content": "coral/canvas" } ] } ] },
              "sidebar": ["coral/project-header", "coral/tabs", "coral/projects"],
              "topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] } }
            """#)
        XCTAssertNil(LayoutRoom.problem(barOverSidebar))
        let frames = LayoutFrames(barOverSidebar.root, size: LayoutRoom.smallest, measures: Self.measures)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(frames[.topBar]).width, 480, "the bar keeps its half of the row")

        let crew = LayoutFrames(try load(PartsMenu.crewLayout).root, size: LayoutRoom.smallest, measures: Self.measures)
        XCTAssertEqual(try XCTUnwrap(crew[.sidebar]).width, Sidebar.width)
        XCTAssertEqual(try XCTUnwrap(crew.blocks.first { $0.key == "today" }).frame.width, Sidebar.width)
    }

    /// "Remove from window" and "Move to" for one block: the block goes and the rest of the tree takes its room; a
    /// column left with nothing goes with it; the view's other blocks stay.
    func testOneBlockIsRemovedOrMovedAndTheRestStays() throws {
        let layout = try load(PartsMenu.crewLayout)
        let frames = LayoutFrames(layout.root, size: LayoutRoom.smallest, measures: Self.measures)
        let wall = try XCTUnwrap(frames.blocks.first { $0.key == "wall" })
        XCTAssertEqual(layout.block(at: wall.path)?.props, .object(["role": .string("wall")]))

        let without = try XCTUnwrap(layout.removingBlock(at: wall.path))
        XCTAssertNoThrow(try without.check())
        XCTAssertNil(LayoutRoom.problem(without))
        XCTAssertEqual(Set(without.blockPlaces.keys.compactMap(\.block)), ["today", "strip", "shift"])
        let after = LayoutFrames(without.root, size: LayoutRoom.smallest, measures: Self.measures)
        XCTAssertEqual(after.blocks.map(\.key), ["today", "shift", "strip"], "the stack shows the face that is left")
        let bare = try XCTUnwrap(without.removingBlock(at: try XCTUnwrap(after.blocks.first { $0.key == "shift" }).path))
        let last = LayoutFrames(bare.root, size: LayoutRoom.smallest, measures: Self.measures)
        XCTAssertGreaterThan(try XCTUnwrap(last[.canvas]).width, try XCTUnwrap(frames[.canvas]).width, "the canvas took the stack's room")

        // Moved to the sidebar: the block is gone from the tree and the view is a section, once.
        let moved = try layout.movingBlock(at: wall.path, to: .sidebar)
        XCTAssertEqual(moved.views(in: .sidebar).map(\.part), ["crew-board"])
        XCTAssertEqual(Set(moved.blockPlaces.keys.compactMap(\.block)), ["today", "strip", "shift"])
        XCTAssertEqual(try load(moved.fileText), moved)

        // Nothing but a view's block is taken out this way.
        XCTAssertNil(layout.removingBlock(at: [0, 0]), "Coral's sidebar is not a view's block")
        XCTAssertNil(layout.removingBlock(at: [9]))

        // The only child of a column goes with its column; a stack whose face it was shows its first.
        let nested = try load(#"""
            { "name": "x", "api": 2, "root": { "type": "row", "children": [
                { "type": "block", "content": "coral/sidebar" },
                { "type": "column", "children": [
                  { "type": "block", "content": "coral/topbar" }, { "type": "block", "content": "coral/canvas" } ] },
                { "id": "extra", "type": "column", "size": { "px": 200 }, "children": [
                  { "id": "pages", "type": "stack", "active": "two", "children": [
                    { "id": "one", "type": "block", "content": { "mod": "notes" } },
                    { "id": "two", "type": "block", "content": { "mod": "notes" } } ] } ] } ] },
              "sidebar": ["coral/project-header", "coral/tabs", "coral/projects"],
              "topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] } }
            """#)
        let one = try XCTUnwrap(nested.removingBlock(at: [2, 0, 1]))
        XCTAssertNoThrow(try one.check())
        XCTAssertEqual(one.root.children[2].children[0].active, nil, "the face that left is no longer named")
        XCTAssertEqual(Array(one.blockPlaces.keys.compactMap(\.block)), ["one"])
        let none = try XCTUnwrap(one.removingBlock(at: [2, 0, 0]))
        XCTAssertEqual(none.root.children.count, 2, "the stack and its column went with their last block")
        XCTAssertTrue(none.blockPlaces.isEmpty)
    }

    /// Through the person's own layout file: one block out, said as any refusal is when what is left can't be shown.
    func testRemovingABlockWritesThePersonsFile() throws {
        let store = YoursLayout(folder: folder)
        store.available = { true }
        XCTAssertTrue(PartFiles.setLayout(PartsMenu.crewLayout, name: "crew-board", in: folder))
        store.readAll()
        XCTAssertTrue(store.choose("crew-board", keeping: true))
        XCTAssertNil(store.problems["crew-board"])
        let shown = store.shown
        let frames = LayoutFrames(shown.root, size: LayoutRoom.smallest, measures: Self.measures)
        let strip = try XCTUnwrap(frames.blocks.first { $0.key == "strip" })
        try store.removeBlock(at: strip.path, in: shown)
        XCTAssertEqual(Set(store.shown.blockPlaces.keys.compactMap(\.block)), ["today", "wall", "shift"])
        let text = try String(contentsOf: try XCTUnwrap(PartFiles.layoutsURL(in: folder)).appendingPathComponent("crew-board.json"), encoding: .utf8)
        XCTAssertFalse(text.contains("\"strip\""))
        XCTAssertTrue(text.contains("\"api\": 2"))
        XCTAssertThrowsError(try store.removeBlock(at: [0, 0], in: store.shown)) {
            XCTAssertEqual($0 as? YoursLayout.Failure, .refused("no mod is there"))
        }
        // The file changed while a menu was open: the path the person pointed at now holds another block (the wall's
        // sits where the strip's column was). Nothing is moved.
        let now = store.shown
        let wall = try XCTUnwrap(LayoutFrames(now.root, size: LayoutRoom.smallest, measures: Self.measures).blocks.first { $0.key == "wall" })
        XCTAssertEqual(now.blockPlace(at: wall.path), wall.place)
        XCTAssertThrowsError(try store.removeBlock(at: wall.path, expecting: strip.place, in: now)) {
            XCTAssertEqual($0 as? YoursLayout.Failure, .refused("the layout changed under it"))
        }
        XCTAssertEqual(Set(store.shown.blockPlaces.keys.compactMap(\.block)), ["today", "wall", "shift"])
        XCTAssertNoThrow(try store.removeBlock(at: wall.path, expecting: wall.place, in: now))
    }

    // MARK: Showing, hiding and turning (layout.show, hide, toggle, select)

    private var toasts: [Toast] = []

    private func makeUI(_ layout: CoralLayout) throws -> WorkspaceUI {
        let suite = "YoursBlocksTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let ui = WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), layout: layout)
        ui.partsAvailable = { true }
        ui.toastSink = { [weak self] in self?.toasts.append($0) }
        return ui
    }

    private func keys(_ layout: CoralLayout) -> [String] {
        LayoutFrames(layout.root, size: LayoutRoom.smallest, measures: Self.measures).blocks.map(\.key)
    }

    /// A command shows and hides a node and turns a stack, by id, over what the file says and without writing it. One
    /// that sets a node back to what the file says is forgotten.
    func testACommandShowsHidesAndTurnsOverTheFile() throws {
        let file = try load(PartsMenu.crewLayout)
        var clicks = LayoutClicks()
        XCTAssertEqual(clicks.applied(to: file), file)

        try clicks.record(.toggle("today"), over: file)
        XCTAssertEqual(keys(clicks.applied(to: file)), ["wall", "strip"])
        XCTAssertNil(LayoutClicks.problem(clicks.applied(to: file)))
        try clicks.record(.select(stack: "board", child: "shift"), over: file)
        XCTAssertEqual(keys(clicks.applied(to: file)), ["shift", "strip"])
        XCTAssertEqual(clicks.applied(to: file).blockPlaces, file.blockPlaces, "every copy is still held, shown or not")
        try clicks.record(.hide("today"), over: file)
        XCTAssertEqual(keys(clicks.applied(to: file)), ["shift", "strip"], "hiding what is hidden changes nothing")
        try clicks.record(.show("today"), over: file)
        try clicks.record(.select(stack: "board", child: "wall"), over: file)
        XCTAssertTrue(clicks.isEmpty, "back to what the file says: nothing is kept")
        XCTAssertEqual(clicks.applied(to: file), file)

        // What it names must be there, and be what the command takes.
        XCTAssertThrowsError(try clicks.record(.toggle("nope"), over: file)) { XCTAssertEqual($0 as? LayoutClicks.Failure, .unknown("nope")) }
        XCTAssertThrowsError(try clicks.record(.select(stack: "today", child: "wall"), over: file)) {
            XCTAssertEqual($0 as? LayoutClicks.Failure, .notStack("today"))
        }
        XCTAssertThrowsError(try clicks.record(.select(stack: "board", child: "today"), over: file)) {
            XCTAssertEqual($0 as? LayoutClicks.Failure, .notChild(stack: "board", child: "today"))
        }
        XCTAssertTrue(clicks.isEmpty)
    }

    /// An edit to the file wins: a click stays only while the file still says what it said when the click was made.
    func testAnEditToTheFileWinsOverAClick() throws {
        let file = try load(PartsMenu.crewLayout)
        var clicks = LayoutClicks()
        try clicks.record(.hide("today"), over: file)
        try clicks.record(.select(stack: "board", child: "shift"), over: file)

        // The file now names the other face itself, and hides the block itself: both clicks are overtaken.
        let edited = try load(PartsMenu.crewLayout
            .replacingOccurrences(of: #""active": "wall""#, with: #""active": "shift""#)
            .replacingOccurrences(of: #"{ "id": "today", "type": "block","#, with: #"{ "id": "today", "type": "block", "hidden": true,"#))
        XCTAssertNotEqual(edited, file)
        var after = clicks
        after.prune(for: edited)
        XCTAssertTrue(after.isEmpty)
        XCTAssertEqual(clicks.applied(to: edited), edited, "a click made over another file's words is not applied")

        // An edit somewhere else leaves them standing; a node that is gone takes its click with it.
        let elsewhere = try load(PartsMenu.crewLayout.replacingOccurrences(of: #""size": { "px": 44 }"#, with: #""size": { "px": 52 }"#))
        var kept = clicks
        kept.prune(for: elsewhere)
        XCTAssertEqual(kept, clicks)
        XCTAssertEqual(keys(clicks.applied(to: elsewhere)), ["shift", "strip"])
        let today = try XCTUnwrap(LayoutFrames(file.root, size: LayoutRoom.smallest, measures: Self.measures).blocks.first { $0.key == "today" })
        var gone = clicks
        gone.prune(for: try XCTUnwrap(file.removingBlock(at: today.path)))
        XCTAssertEqual(gone.shown, [:])
        XCTAssertEqual(gone.faces.keys.sorted(), ["board"])
    }

    /// In the window: the layout follows a command, nothing that always shows can be hidden by one, and a refusal is
    /// said in a toast with the file's own words. A file read again keeps the clicks that still stand.
    func testTheWindowFollowsACommandAndRefusesWhatAFileCouldNotSay() throws {
        let file = try load(PartsMenu.crewLayout)
        let ui = try makeUI(file)
        XCTAssertTrue(ui.changeLayout(.select(stack: "board", child: "shift")))
        XCTAssertEqual(keys(ui.layout), ["today", "shift", "strip"])
        XCTAssertTrue(ui.changeLayout(.toggle("today")))
        XCTAssertEqual(keys(ui.layout), ["shift", "strip"])
        XCTAssertFalse(ui.changeLayout(.hide("today")), "already hidden")
        XCTAssertEqual(toasts.count, 0)

        // The bar holds search and needs you; the sidebar is the way to switch.
        for (id, words) in [("bar", "every layout always shows"), ("sidebar", "every layout always shows")] {
            toasts = []
            XCTAssertFalse(ui.changeLayout(.hide(id)), id)
            XCTAssertEqual(toasts.count, 1, id)
            XCTAssertTrue(toasts.first?.text.contains(words) == true, toasts.first?.text ?? id)
        }
        // The open tab's block may be hidden, as herdr's may (P8.11): needs you stays, and it is shown again.
        toasts = []
        XCTAssertTrue(ui.changeLayout(.hide("main")))
        XCTAssertEqual(ui.layout.root.canvasReveal, [.show("main")])
        XCTAssertTrue(ui.changeLayout(.show("main")))
        XCTAssertEqual(toasts.count, 0)
        // So is hiding a column that holds one of them.
        toasts = []
        XCTAssertFalse(ui.changeLayout(.hide("work")))
        XCTAssertEqual(toasts.count, 1)
        XCTAssertTrue(toasts.first?.text.contains("every layout always shows") == true, toasts.first?.text ?? "")
        XCTAssertFalse(ui.changeLayout(.toggle("nope")))
        XCTAssertTrue(toasts.last?.text.contains("no node of this layout is called \"nope\"") == true)
        XCTAssertEqual(keys(ui.layout), ["shift", "strip"], "nothing moved")

        // The file is read again with an edit elsewhere: the clicks stand. With an edit there: the file wins.
        ui.setLayout(try load(PartsMenu.crewLayout.replacingOccurrences(of: #""size": { "px": 44 }"#, with: #""size": { "px": 52 }"#)))
        XCTAssertEqual(keys(ui.layout), ["shift", "strip"])
        ui.setLayout(try load(PartsMenu.crewLayout.replacingOccurrences(of: #""active": "wall""#, with: #""active": "shift""#)))
        XCTAssertEqual(ui.layoutClicks.faces, [:])
        XCTAssertEqual(ui.layoutClicks.shown.keys.sorted(), ["today"])
    }

    /// What a command changed is never written into the person's file: "Move to" and "Remove from window" write the
    /// file's own words. It is one layout's, and gone with another. And one row of ⌘K puts everything back.
    func testWhatACommandChangedIsNeverWrittenAndResetPutsEverythingBack() async throws {
        let store = YoursLayout(folder: folder)
        store.available = { true }
        XCTAssertTrue(PartFiles.setLayout(PartsMenu.crewLayout, name: "crew-board", in: folder))
        store.readAll()
        XCTAssertTrue(store.choose("crew-board", keeping: true))
        let ui = try makeUI(store.shown)
        ui.yoursLayout = store
        let file = try XCTUnwrap(PartFiles.layoutsURL(in: folder)).appendingPathComponent("crew-board.json")
        XCTAssertTrue(ui.changeLayout(.hide("today")))
        XCTAssertTrue(ui.changeLayout(.select(stack: "board", child: "shift")))
        XCTAssertEqual(keys(ui.layout), ["shift", "strip"])

        // A block is taken out of the window: the file changes, and says nothing of what the commands did.
        let strip = try XCTUnwrap(LayoutFrames(ui.layout.root, size: LayoutRoom.smallest, measures: Self.measures).blocks.first { $0.key == "strip" })
        ui.removeYoursBlock(strip)
        let written = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(written.contains("\"strip\""))
        XCTAssertFalse(written.contains("\"hidden\""), written)
        XCTAssertTrue(written.contains("\"active\": \"wall\""), written)
        XCTAssertEqual(keys(ui.layout), ["shift"], "and the window still shows what they did")
        XCTAssertEqual(ui.layoutAsFiled, store.shown)

        // ⌘K lists the way back only while there is one to take.
        let reset = try XCTUnwrap(CommandList.entry(for: .layoutReset))
        let model = WorkspaceModel(source: SampleWorkspace())
        XCTAssertEqual(reset.title, "Reset layout to default")
        XCTAssertTrue(CommandList.available(reset, in: model, layout: ui.layout))
        XCTAssertFalse(CommandList.available(reset, in: model, layout: .coral))
        XCTAssertEqual(try CoralAction(name: "layout.reset", arguments: []), .layoutReset)
        XCTAssertFalse(LayoutClicks.Change.actions.contains("layout.reset"), "a view's button can't run it")

        // Reset: Coral's own shows, the person's layout stays in the list, and Undo brings it back.
        toasts = []
        XCTAssertTrue(ui.resetLayout())
        // Between a tree and the window a list means, the window fades out and back in: the swap lands a moment later.
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(ui.layout, .coral)
        XCTAssertTrue(ui.layoutClicks.isEmpty)
        XCTAssertNil(store.chosen)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), written, "nothing of theirs is moved or changed")
        XCTAssertEqual(toasts.last?.text, "Layout reset to default")
        XCTAssertFalse(ui.resetLayout(), "nothing left to reset")
        try XCTUnwrap(ui.toastAction(for: try XCTUnwrap(toasts.last).id))()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(store.chosen, "crew-board")
        XCTAssertEqual(ui.layoutAsFiled, store.shown, "the person's layout, as its file says it")
        XCTAssertEqual(keys(ui.layout), ["shift"], "and what the commands had changed over it")

        // Another layout has its own nodes, whatever they are called: a change made here doesn't follow there.
        XCTAssertTrue(ui.changeLayout(.show("today")))
        ui.setLayout(.tabsOnTop)
        XCTAssertTrue(ui.layoutClicks.isEmpty)
        try await Task.sleep(for: .milliseconds(400))
    }

    /// The window a list means has no names of the file's own, a stack's face is told by which child shows, and what
    /// can't stand over a new file goes while the rest stays.
    func testListsHaveNoNamesAndAFaceIsTheChildThatShows() throws {
        var clicks = LayoutClicks()
        XCTAssertThrowsError(try clicks.record(.hide("statusbar"), over: .coral)) {
            XCTAssertEqual($0 as? LayoutClicks.Failure, .unknown("statusbar"))
        }
        XCTAssertThrowsError(try clicks.record(.hide("columns"), over: .tabsOnTop))

        // No `active` in the file: the first child shows. Reordered, another does: the click is overtaken.
        let bare = PartsMenu.crewLayout.replacingOccurrences(of: #" "active": "wall","#, with: "")
        XCTAssertNotEqual(bare, PartsMenu.crewLayout)
        let file = try load(bare)
        try clicks.record(.select(stack: "board", child: "wall"), over: file)
        XCTAssertTrue(clicks.isEmpty, "the face that shows already")
        try clicks.record(.select(stack: "board", child: "shift"), over: file)
        XCTAssertEqual(clicks.faces["board"], .init(child: "shift", file: "wall"))
        let swapped = try load(bare.replacingOccurrences(of: #""id": "wall", "type": "block", "content": { "mod": "crew-board", "props": { "role": "wall" } } },"#,
                                                         with: #""id": "wall0", "type": "block", "content": { "mod": "crew-board", "props": { "role": "wall" } } },"#))
        var after = clicks
        after.settle(over: swapped)
        XCTAssertTrue(after.isEmpty, "the file's own face changed")

        // A file that now needs what one click hides keeps the other click.
        var two = LayoutClicks()
        let crew = try load(PartsMenu.crewLayout)
        try two.record(.hide("today"), over: crew)
        try two.record(.hide("strip"), over: crew)
        let needy = try load(PartsMenu.crewLayout.replacingOccurrences(of: #""size": { "px": 132 }"#, with: #""size": { "px": 133 }"#))
        two.settle(over: needy)
        XCTAssertEqual(two.shown.keys.sorted(), ["strip", "today"], "both still stand over an edit elsewhere")
    }

    /// A press on a view's button reaches the window through the manager, and nothing but the layout's four does.
    func testAViewsButtonRunsOnlyTheLayoutsFour() async throws {
        try needsRunner()
        try write("pages", view: Self.pages)
        manager.scan()
        await manager.settle()
        await manager.idle()
        var ran: [PartAction] = []
        manager.runsAction = { action, view, _ in
            guard LayoutClicks.Change(action) != nil else { return false }
            XCTAssertEqual(view, "pages")
            ran.append(action)
            return true
        }
        let one = PartPlace(id: "pages", block: "one")
        manager.holdBlocks([one: nil])
        manager.appeared(one)
        await manager.idle()
        manager.receive(.action(PartAction("layout.toggle", args: ["id": .string("today")])), from: one.name)
        manager.receive(.action(PartAction("url.open", args: ["url": .string("https://example.com")])), from: "pages")
        manager.receive(.action(PartAction("layout.reset")), from: "pages")
        manager.receive(.action(PartAction("layout.hide", args: ["id": .string("../x")])), from: "pages")
        XCTAssertEqual(ran.map(\.action), ["layout.toggle"])
        let log = try String(contentsOf: folder.url.appendingPathComponent("mods/pages/.log"), encoding: .utf8)
        XCTAssertTrue(log.contains("action url.open was not run"), log)
        XCTAssertTrue(log.contains("action layout.reset was not run"), log)
        XCTAssertTrue(log.contains("action layout.hide was not run"), log)
    }

    /// The four are named actions (a key, the command line) and what a view's button may ask for, with herdr's own
    /// names and arguments. Nothing but an id gets through.
    func testTheLayoutCommandsAreNamedActionsAndAViewsButtonMayRunThem() throws {
        XCTAssertEqual(try CoralAction(name: "layout.toggle", arguments: ["today"]), .layoutNode("today", hidden: nil))
        XCTAssertEqual(try CoralAction(name: "layout.show", arguments: ["today"]), .layoutNode("today", hidden: false))
        XCTAssertEqual(try CoralAction(name: "layout.hide", arguments: ["today"]), .layoutNode("today", hidden: true))
        XCTAssertEqual(try CoralAction(name: "layout.select", arguments: ["board", "shift"]), .layoutSelect(stack: "board", child: "shift"))
        XCTAssertThrowsError(try CoralAction(name: "layout.hide", arguments: ["../x"]))
        XCTAssertThrowsError(try CoralAction(name: "layout.select", arguments: ["board"]))
        for action in [CoralAction.layoutNode("a", hidden: nil), .layoutNode("a", hidden: true), .layoutNode("a", hidden: false),
                       .layoutSelect(stack: "a", child: "b")] {
            XCTAssertTrue(LayoutClicks.Change.actions.contains(action.name.rawValue), action.name.rawValue)
        }

        XCTAssertEqual(LayoutClicks.Change(PartAction("layout.toggle", args: ["id": .string("today")])), .toggle("today"))
        XCTAssertEqual(LayoutClicks.Change(PartAction("layout.select", args: ["stack": .string("board"), "child": .string("shift")])),
                       .select(stack: "board", child: "shift"))
        XCTAssertNil(LayoutClicks.Change(PartAction("layout.toggle", args: ["id": .string("Not An Id")])))
        XCTAssertNil(LayoutClicks.Change(PartAction("layout.toggle", args: ["id": .number(3)])))
        XCTAssertNil(LayoutClicks.Change(PartAction("layout.select", args: ["stack": .string("side")])))
        XCTAssertNil(LayoutClicks.Change(PartAction("url.open", args: ["url": .string("https://example.com")])), "no other action runs")
    }

    // MARK: Pick mode

    /// Each block is its own thing to point at, and all of a view's blocks are the view's.
    func testEachBlockIsItsOwnPickTarget() {
        let wall = PickTarget.block(id: "crew-board", key: "wall")
        XCTAssertEqual(wall.id, "crew-board")
        XCTAssertNotEqual(wall, PickTarget.block(id: "crew-board", key: "strip"))
        XCTAssertNotEqual(wall, PickTarget.placed(id: "crew-board"))
    }

    // MARK: The runner

    private static let pages = """
    import { stack, text, button } from "coral/primitives";
    export const state = { count: 0 };
    export function onEvent(name, payload, state) {
      if (name === "add") return { count: state.count + 1 };
    }
    export function view({ state, props, slot }) {
      return stack({}, text("page " + (props.page ?? "none")), text("count " + state.count), text("slot " + slot),
        button("Add", { onPress: "add" }));
    }
    """

    private func write(_ id: String, view: String) throws {
        let part = folder.url.appendingPathComponent("mods/\(id)")
        try FileManager.default.createDirectory(at: part, withIntermediateDirectories: true)
        try #"{ "id": "\#(id)", "name": "Pages", "kind": "mod", "version": "1.0.0", "api": 1 }"#
            .write(to: part.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        try view.write(to: part.appendingPathComponent("view.js"), atomically: true, encoding: .utf8)
    }

    private func lines(_ place: PartPlace) -> [String] {
        manager.tree(at: place)?.children.compactMap { $0["text"]?.string } ?? []
    }

    private func data(page: Int?) -> JSONValue {
        guard case .object(var data) = PartData.empty else { return .null }
        data["slot"] = .string("window")
        data["props"] = page.map { .object(["page": .number(Double($0))]) } ?? .object([:])
        return .object(data)
    }

    /// One view in two blocks, in the real runner: each block draws with its own `props`, keeps its own state, and
    /// starts over when its `props` change or the view is saved again. A block the layout lets go ends.
    func testOneViewInTwoBlocksRunsACopyForEach() async throws {
        try needsRunner()
        try write("pages", view: Self.pages)
        manager.scan()
        await manager.settle()
        await manager.idle()
        XCTAssertNil(manager.parts["pages"]?.problem)

        let one = PartPlace(id: "pages", block: "one"), two = PartPlace(id: "pages", block: "two")
        manager.holdBlocks([one: .object(["page": .number(1)]), two: .object(["page": .number(2)])])
        manager.setData(data(page: 1), at: one)
        manager.setData(data(page: 2), at: two)
        manager.appeared(one)
        manager.appeared(two)
        await manager.idle()
        XCTAssertEqual(lines(one), ["page 1", "count 0", "slot window"])
        XCTAssertEqual(lines(two), ["page 2", "count 0", "slot window"])
        // The runner is one for every test class: only this view's own are counted.
        func running() async throws -> Set<String> {
            let stats = await manager.client.stats()
            return Set(try XCTUnwrap(stats).parts.keys.filter { $0.hasPrefix("pages") })
        }
        let started = try await running()
        XCTAssertEqual(started, ["pages", "pages.b.one", "pages.b.two"])

        // A press in one block is that block's alone.
        manager.receive(.event("add", payload: .null), from: one.name)
        manager.receive(.event("add", payload: .null), from: one.name)
        await manager.idle()
        XCTAssertEqual(lines(one)[1], "count 2")
        XCTAssertEqual(lines(two)[1], "count 0")
        XCTAssertEqual(lines(PartPlace(id: "pages")).dropFirst().first, "count 0", "nor the view's own copy")

        // The same block held for something else starts over; the other goes on.
        manager.receive(.event("add", payload: .null), from: two.name)
        await manager.idle()
        manager.holdBlocks([one: .object(["page": .number(9)]), two: .object(["page": .number(2)])])
        manager.setData(data(page: 9), at: one)
        await manager.idle()
        XCTAssertEqual(lines(one), ["page 9", "count 0", "slot window"])
        XCTAssertEqual(lines(two)[1], "count 1")

        // A saved edit reaches every block.
        try write("pages", view: Self.pages.replacingOccurrences(of: "\"page \"", with: "\"sheet \""))
        manager.scan()
        await manager.settle()
        await manager.idle()
        XCTAssertNil(manager.parts["pages"]?.problem)
        XCTAssertEqual(lines(one).first, "sheet 9")
        XCTAssertEqual(lines(two).first, "sheet 2")

        // A block the layout no longer holds ends in the runner, and an event on its way to it goes nowhere.
        manager.holdBlocks([two: .object(["page": .number(2)])])
        manager.receive(.event("add", payload: .null), from: one.name)
        await manager.idle()
        XCTAssertNil(manager.tree(at: one))
        let left = try await running()
        XCTAssertEqual(left, ["pages", "pages.b.two"])
        XCTAssertNil(manager.parts["pages"]?.problem)
    }

    /// What a block is for is compared as what it says, not as text: a layout read again (another block added) leaves
    /// a block with several props running, with its state. And a copy stays while any window holds its block.
    func testABlockKeepsItsStateWhenTheLayoutIsReadAgainAndWhileAnyWindowHoldsIt() async throws {
        try needsRunner()
        try write("pages", view: Self.pages)
        manager.scan()
        await manager.settle()
        await manager.idle()
        let one = PartPlace(id: "pages", block: "one"), two = PartPlace(id: "pages", block: "two")
        func props() -> JSONValue {
            .object(["page": .number(1), "role": .string("wall"), "limit": .number(5), "tone": .string("mint"), "wide": .bool(true)])
        }
        manager.holdBlocks([one: props()], for: "a")
        manager.setData(data(page: 1), at: one)
        manager.appeared(one)
        await manager.idle()
        manager.receive(.event("add", payload: .null), from: one.name)
        await manager.idle()
        XCTAssertEqual(lines(one)[1], "count 1")
        for _ in 0..<20 {
            manager.holdBlocks([one: props(), two: .object(["page": .number(2)])], for: "a")
            manager.holdBlocks([one: props()], for: "a")
        }
        await manager.idle()
        XCTAssertEqual(lines(one)[1], "count 1", "the same props, said again, start nothing over")

        // A second window holds the same block; the first lets go of it; the copy goes on. Then nobody holds it.
        manager.holdBlocks([one: props()], for: "b")
        manager.holdBlocks([:], for: "a")
        await manager.idle()
        XCTAssertEqual(lines(one)[1], "count 1")
        manager.holdBlocks([:], for: "b")
        await manager.idle()
        XCTAssertNil(manager.tree(at: one))
    }

    /// A view whose code fails for one block's props alone: the view says so (the block shows the line, not an empty
    /// cell), its other block goes on, and the view is no longer "stopped" once the failing block is for something
    /// its code can draw.
    func testACopyThatFailsIsSaidAndClearsWhenItDrawsAgain() async throws {
        try needsRunner()
        try write("pages", view: Self.pages.replacingOccurrences(of: "return stack({},", with: "if (props.page === 13) throw new Error(\"unlucky\");\n  return stack({},"))
        manager.scan()
        await manager.settle()
        await manager.idle()
        XCTAssertNil(manager.parts["pages"]?.problem)
        let one = PartPlace(id: "pages", block: "one"), two = PartPlace(id: "pages", block: "two")
        manager.holdBlocks([one: .object(["page": .number(13)]), two: .object(["page": .number(2)])])
        manager.setData(data(page: 13), at: one)
        manager.setData(data(page: 2), at: two)
        manager.appeared(one)
        manager.appeared(two)
        await manager.idle()
        XCTAssertNil(manager.tree(at: one))
        XCTAssertEqual(lines(two).first, "page 2")
        guard case .stopped(let why)? = manager.parts["pages"]?.problem else { return XCTFail("the view says a copy failed") }
        XCTAssertTrue(why.contains("unlucky"), why)
        XCTAssertFalse(why.contains(".b."), "the copy's name never shows: \(why)")

        // The other block's good draws don't hide it.
        manager.receive(.event("add", payload: .null), from: two.name)
        await manager.idle()
        XCTAssertNotNil(manager.parts["pages"]?.problem)

        manager.holdBlocks([one: .object(["page": .number(1)]), two: .object(["page": .number(2)])])
        manager.setData(data(page: 1), at: one)
        await manager.idle()
        XCTAssertEqual(lines(one).first, "page 1")
        XCTAssertNil(manager.parts["pages"]?.problem)
    }

    /// The longest names a file can give (a 40-letter folder, a 40-letter block id) still load in the runner, with a
    /// file of the view's own beside its entry.
    func testTheLongestNamesLoad() async throws {
        try needsRunner()
        let id = String(repeating: "v", count: 40), key = String(repeating: "k", count: 40)
        try write(id, view: "import { words } from \"./lib/words.js\";\n" + Self.pages.replacingOccurrences(of: "\"page \"", with: "words"))
        let lib = folder.url.appendingPathComponent("mods/\(id)/lib")
        try FileManager.default.createDirectory(at: lib, withIntermediateDirectories: true)
        try "export const words = \"page \";\n".write(to: lib.appendingPathComponent("words.js"), atomically: true, encoding: .utf8)
        manager.scan()
        await manager.settle()
        await manager.idle()
        XCTAssertNil(manager.parts[id]?.problem)
        let place = PartPlace(id: id, block: key)
        manager.holdBlocks([place: .object(["page": .number(4)])])
        manager.setData(data(page: 4), at: place)
        manager.appeared(place)
        await manager.idle()
        XCTAssertEqual(lines(place).first, "page 4")
        XCTAssertNil(manager.parts[id]?.problem)
    }

    /// The window draws before the folder is read: a block that shows before its view has loaded, and before the layout
    /// said it holds it, is drawn once both have happened.
    func testABlockThatShowsBeforeItsViewLoadsIsDrawnWhenItDoes() async throws {
        try needsRunner()
        let one = PartPlace(id: "pages", block: "one")
        manager.setData(data(page: 1), at: one)
        manager.appeared(one)
        await manager.idle()
        XCTAssertNil(manager.tree(at: one))
        manager.holdBlocks([one: .object(["page": .number(1)])])
        try write("pages", view: Self.pages)
        manager.scan()
        await manager.settle()
        await manager.idle()
        XCTAssertEqual(lines(one), ["page 1", "count 0", "slot window"])

        // And the other way round: the view is there, the layout names the block after it showed.
        let two = PartPlace(id: "pages", block: "two")
        manager.setData(data(page: 2), at: two)
        manager.appeared(two)
        await manager.idle()
        XCTAssertNil(manager.tree(at: two))
        manager.holdBlocks([one: .object(["page": .number(1)]), two: .object(["page": .number(2)])])
        await manager.idle()
        XCTAssertEqual(lines(two).first, "page 2")
        XCTAssertEqual(lines(one).first, "page 1", "the one that ran goes on")
    }

    /// The Debug sample's view draws each of its three places from `props`, in the real runner, with nothing for the
    /// check to say and nothing left undrawn.
    func testTheSampleViewDrawsItsThreeBlocks() async throws {
        try needsRunner()
        let id = PartsMenu.crewID
        let part = folder.url.appendingPathComponent("mods/\(id)")
        try FileManager.default.createDirectory(at: part, withIntermediateDirectories: true)
        try PartsMenu.sampleManifest(id, name: "Crew Board", slots: ["window"])
            .write(to: part.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        try PartsMenu.crewView.write(to: part.appendingPathComponent("view.js"), atomically: true, encoding: .utf8)
        manager.scan()
        await manager.settle()
        await manager.idle()
        XCTAssertNil(manager.parts[id]?.problem)

        let held = try load(PartsMenu.crewLayout).blockPlaces
        manager.holdBlocks(held)
        for (place, props) in held {
            guard case .object(var data) = PartData.empty else { return XCTFail("the data is an object") }
            data["slot"] = .string("window")
            data["props"] = props ?? .object([:])
            data["project"] = .object(["name": .string("core-api")])
            manager.setData(.object(data), at: place)
            manager.appeared(place)
        }
        await manager.idle()
        func all(_ node: PartNode) -> [String] { (node["text"]?.string.map { [$0] } ?? []) + node.children.flatMap(all) }
        let words = Dictionary(uniqueKeysWithValues: try held.keys.map { place in
            (try XCTUnwrap(place.block), all(try XCTUnwrap(manager.tree(at: place), place.name)))
        })
        XCTAssertEqual(words["wall"]?.first, "CREW")
        XCTAssertEqual(words["strip"]?.prefix(2).map { $0 }, ["CREW BOARD", "core-api"])
        XCTAssertEqual(words["today"]?.first, "TODAY")
        for place in held.keys { XCTAssertEqual(PartNotes.undrawn(try XCTUnwrap(manager.tree(at: place))), []) }
        XCTAssertNil(manager.parts[id]?.problem)
    }
}
