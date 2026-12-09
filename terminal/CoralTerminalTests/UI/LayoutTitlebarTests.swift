import CoralKit
import XCTest
@testable import CoralTerminal

/// P8.11: the window's top as herdr's layouts say it. `"titlebar": "none"` draws the layout's own top with the window
/// buttons where `traffic_lights` says, `"system"` draws herdr's empty strip over the layout, and a `window_drag` node
/// moves the window. Coral's own pieces still never go under the buttons.
@MainActor
final class LayoutTitlebarTests: XCTestCase {
    private let size = CGSize(width: 1320, height: 812)
    private let measures = LayoutFrames.Measures(gap: WorkspaceView.gap, bar: TopBar.height, tabBar: 0, statusBar: 0,
                                                 sidebar: Sidebar.width, inspector: 0)

    /// A bar mod across the top that drags the window, a side column of mods, the open tab and Coral's pieces beside
    /// it. `root`: more keys on the root; `bar`: the bar's own keys.
    private func file(root: String = #", "titlebar": "none", "traffic_lights": [12, 16]"#,
                      bar: String = #", "window_drag": true"#) -> Data {
        Data(#"""
        { "name": "top", "api": 2, "root": { "id": "root", "type": "column", "padding": 0, "gap": 0\#(root), "children": [
          { "id": "bar", "type": "block", "size": { "px": 46 }, "content": { "mod": "chrome" }\#(bar) },
          { "id": "body", "type": "row", "children": [
            { "id": "side", "type": "block", "size": { "px": 260 }, "content": { "mod": "files" } },
            { "id": "work", "type": "column", "children": [
              { "id": "strip", "type": "row", "size": { "px": 28 }, "children": [
                { "type": "block", "content": "coral/tab-strip" },
                { "type": "block", "size": { "px": 200 }, "content": "coral/search" },
                { "type": "block", "size": { "px": 64 }, "content": "coral/needs-you" } ] },
              { "id": "main", "type": "block", "content": "coral/canvas" } ] } ] } ] } }
        """#.utf8)
    }

    private func why(_ data: Data) -> String {
        do {
            _ = try CoralLayout.load(data)
            return ""
        } catch {
            return (error as? CoralLayout.LoadError)?.words ?? "\(error)"
        }
    }

    // MARK: Reading

    func testTheWordsAreReadAndWrittenBack() throws {
        let layout = try CoralLayout.load(file())
        XCTAssertEqual(layout.root.titlebar, LayoutTitlebar(kind: .layout, lights: CGPoint(x: 12, y: 16)))
        XCTAssertTrue(try XCTUnwrap(layout.root.children.first).dragsWindow)
        XCTAssertNil(LayoutRoom.problem(layout))
        let again = try CoralLayout.load(Data(layout.fileText.utf8))
        XCTAssertEqual(again.root, layout.root, "written back the way it was read")

        let system = try CoralLayout.load(file(root: #", "titlebar": "system""#))
        XCTAssertEqual(system.root.titlebar, LayoutTitlebar(kind: .system))
        XCTAssertEqual(system.root.titlebar?.closeOrigin, LayoutTitlebar.herdrLights)
        XCTAssertNil(try CoralLayout.load(file(root: "")).root.titlebar, "a layout that says nothing: Coral's own top")
    }

    func testAWrongValueIsRefusedInWords() {
        XCTAssertTrue(why(file(root: #", "titlebar": "hidden""#)).contains("titlebar is \"none\" (the layout draws its own) or \"system\""))
        let alone = why(file(root: #", "traffic_lights": [12, 16]"#))
        XCTAssertTrue(alone.contains("traffic_lights goes with \"titlebar\": \"none\""), alone)
        let system = why(file(root: #", "titlebar": "system", "traffic_lights": [12, 16]"#))
        XCTAssertTrue(system.contains("traffic_lights goes with"), system)
        for lights in ["[12]", "[12, \"16\"]", "[-1, 16]", "[12, 900]"] {
            XCTAssertTrue(why(file(root: #", "titlebar": "none", "traffic_lights": \#(lights)"#)).contains("traffic_lights is [x, y]"), lights)
        }
        XCTAssertTrue(why(file(bar: #", "window_drag": "yes""#)).contains("window_drag is true or false"))
        XCTAssertTrue(why(file(bar: #", "titlebar": "none""#)).contains("only root says titlebar and traffic_lights"))
    }

    // MARK: Where things go

    func testTheButtonsSitWhereTheLayoutSaysAndTheBarUnderThemStays() throws {
        let layout = try CoralLayout.load(file())
        let frames = LayoutFrames(layout.root, size: size, measures: measures)
        XCTAssertEqual(LayoutFrames.buttonsRoom(layout.root.titlebar, measures), CGRect(x: 0, y: 0, width: 76, height: 36))
        let bar = try XCTUnwrap(frames.blocks.first { $0.key == "bar" })
        XCTAssertEqual(bar.frame.minX, 0, "the author left the buttons room in their own bar: it isn't moved clear of them")
        XCTAssertEqual(bar.frame.minY, 0)
        XCTAssertEqual(frames.windowDrags, [CGRect(x: 0, y: 0, width: size.width, height: 46)])
        XCTAssertTrue(frames.dragsWindow(at: CGPoint(x: 600, y: 20)))
        XCTAssertFalse(frames.dragsWindow(at: CGPoint(x: 600, y: 300)), "the open tab takes its own presses")
        XCTAssertFalse(LayoutFrames.buttonsRoom(layout.root.titlebar, .init(gap: 8, bar: 44, tabBar: 0, statusBar: 0, sidebar: 240,
                                                                             inspector: 0, windowButtons: false)) != nil,
                       "full screen: no buttons")
    }

    func testCoralsOwnPiecesStillNeverGoUnderTheButtons() throws {
        // The open tab's column in the window's top-left corner, the buttons over Coral's strip.
        let data = Data(#"""
        { "name": "top", "api": 2, "root": { "id": "root", "type": "row", "padding": 0, "gap": 0, "titlebar": "none", "traffic_lights": [12, 16],
          "children": [
            { "id": "work", "type": "column", "children": [
              { "id": "strip", "type": "row", "size": { "px": 28 }, "children": [
                { "type": "block", "content": "coral/tab-strip" },
                { "type": "block", "size": { "px": 200 }, "content": "coral/search" },
                { "type": "block", "size": { "px": 64 }, "content": "coral/needs-you" } ] },
              { "id": "main", "type": "block", "content": "coral/canvas" } ] },
            { "id": "side", "type": "block", "size": { "px": 260 }, "content": { "mod": "files" } } ] } }
        """#.utf8)
        // Coral's strip steps clear of them: the tab strip starts beside the buttons.
        let layout = try CoralLayout.load(data)
        XCTAssertNil(LayoutRoom.problem(layout))
        let frames = LayoutFrames(layout.root, size: size, measures: measures)
        XCTAssertEqual(frames[.tabStrip]?.minX, 76)
        XCTAssertLessThanOrEqual(try XCTUnwrap(frames[.tabStrip]).maxX, try XCTUnwrap(frames[.search]).minX, "nothing over search")

        // A piece with too little beside them stays under them, and is refused.
        let narrow = try CoralLayout.load(Data(String(decoding: data, as: UTF8.self).replacingOccurrences(
            of: #"{ "type": "block", "content": "coral/tab-strip" },"#,
            with: #"{ "type": "block", "size": { "px": 90 }, "content": "coral/tab-strip" }, { "type": "block", "content": { "mod": "files" } },"#).utf8))
        let problem = LayoutRoom.problem(narrow) ?? ""
        XCTAssertTrue(problem.contains("coral/tab-strip is under the window buttons"), problem)
        XCTAssertTrue(problem.contains("leave them 76 × 36 points"), problem)
    }

    func testASystemTitleBarIsAStripOverTheLayoutThatMovesTheWindow() throws {
        let layout = try CoralLayout.load(file(root: #", "titlebar": "system""#, bar: ""))
        let frames = LayoutFrames(layout.root, size: size, measures: measures)
        XCTAssertNil(LayoutFrames.buttonsRoom(layout.root.titlebar, measures), "the strip holds them, over nothing of the layout's")
        XCTAssertEqual(try XCTUnwrap(frames.blocks.first { $0.key == "bar" }).frame.minY, LayoutTitlebar.systemStrip)
        XCTAssertEqual(frames.windowDrags, [CGRect(x: 0, y: 0, width: size.width, height: LayoutTitlebar.systemStrip)])
        XCTAssertNil(LayoutRoom.problem(layout))
    }

    // MARK: A press held in a drag place

    func testAHeldPressMovesTheWindowOrLandsOnlyOnWhatWasThere() throws {
        let frames = LayoutFrames(try CoralLayout.load(file()).root, size: size, measures: measures)
        let hold = LayoutDragHold(at: CGPoint(x: 100, y: 20), frames: frames, cover: .init())
        XCTAssertFalse(hold.moves(to: CGPoint(x: 103, y: 20)))
        XCTAssertTrue(hold.moves(to: CGPoint(x: 104, y: 20)), "herdr's 4 points")
        XCTAssertTrue(hold.moves(to: CGPoint(x: 97, y: 17)), "any way")
        XCTAssertTrue(hold.lands(frames: frames, cover: .init()), "a click after all")
        // Whatever of Coral's came up while it was held: the release goes nowhere.
        for cover in [LayoutDragHold.Cover(fullScreen: true), .init(sheet: true), .init(overlay: true), .init(picking: true), .init(modAsk: true), .init(toast: 1),
                      .init(agentAsk: true)] {
            XCTAssertFalse(hold.lands(frames: frames, cover: cover), "\(cover)")
        }
        XCTAssertFalse(hold.lands(frames: nil, cover: .init()), "Coral's own list layout came")
        XCTAssertFalse(hold.lands(frames: LayoutFrames(try CoralLayout.load(file(bar: "")).root, size: size, measures: measures), cover: .init()),
                       "the layout changed")
        // An agent's ask already in the open tab doesn't take the press; the rest do.
        XCTAssertTrue(LayoutDragHold.Cover(agentAsk: true).leavesTheLayout)
        XCTAssertTrue(LayoutDragHold(at: .zero, frames: frames, cover: .init(agentAsk: true)).lands(frames: frames, cover: .init(agentAsk: true)))
        XCTAssertFalse(LayoutDragHold(at: .zero, frames: frames, cover: .init(agentAsk: true)).lands(frames: frames, cover: .init()), "it went")
    }

    // MARK: From herdr

    func testHerdrsDefaultIsTheSystemStrip() throws {
        let herdr = Data(#"""
        { "id": "root", "type": "row", "traffic_lights": [12, 16], "children": [
          { "id": "side", "type": "block", "size": { "px": 260 }, "content": { "mod": "files" } },
          { "id": "main", "type": "block", "content": { "tab": "active" } } ] }
        """#.utf8)
        let translated = try XCTUnwrap(HerdrLayout.translate(herdr, name: "plain"))
        let layout = try CoralLayout.load(translated.data)
        XCTAssertEqual(layout.root.titlebar, LayoutTitlebar(kind: .system), "herdr moves its buttons only with \"none\"")
        XCTAssertEqual(translated.setAside, [])

        let odd = Data(#"{ "id": "root", "type": "row", "titlebar": "none", "traffic_lights": [12, 900], "children": [ { "id": "main", "type": "block", "content": { "tab": "active" } } ] }"#.utf8)
        let held = try XCTUnwrap(HerdrLayout.translate(odd, name: "odd"))
        XCTAssertEqual(held.setAside, ["where the window buttons sit"])
        XCTAssertEqual(try CoralLayout.load(held.data).root.titlebar, LayoutTitlebar(kind: .layout), "herdr's own spot for them")
    }
}
