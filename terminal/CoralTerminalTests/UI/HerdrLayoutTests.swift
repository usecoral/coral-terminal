import CoralKit
import XCTest
@testable import CoralTerminal

/// P8.8 (decided 2026-11-24): a herdr layout is translated on the way in. Its colors take Coral's names, what Coral
/// doesn't draw is set aside and said, and needs you, search and a way to switch are added where Coral's own bar sits.
/// Only Coral's copy changes; what can't be translated stays refused with its reason.
@MainActor
final class HerdrLayoutTests: XCTestCase {
    /// herdr's own arrangement: a side column the window's full height, its own bar over the work area, the open tab
    /// under it in a frame. `extra`: more keys on the root.
    private func herdr(_ extra: String = "", side: String = #"{ "id": "files", "type": "block", "content": { "mod": "files" } }"#,
                       bar: String = #"{ "id": "bar", "type": "block", "size": { "px": 40 }, "content": { "mod": "workspace-chrome" } }"#) -> Data {
        Data(#"""
        { "id": "root", "type": "row", "cloned_from": { "name": "main", "version": "0.1.10" }, "preview": "layouts/x.svg"\#(extra),
          "children": [
            { "id": "side", "type": "column", "size": { "px": 260 }, "children": [ \#(side) ] },
            { "id": "work", "type": "column", "children": [
              \#(bar),
              { "id": "main", "type": "block", "content": { "tab": "active", "pane": { "gap": 8, "background": "background",
                  "border": { "width": 1, "color": "border" }, "focus": { "width": 1, "color": "accent" }, "lone": true } } } ] } ] }
        """#.utf8)
    }

    private func translate(_ data: Data, name: String = "t3") throws -> HerdrLayout.Translated {
        try XCTUnwrap(HerdrLayout.translate(data, name: name))
    }

    private func tree(_ translated: HerdrLayout.Translated) throws -> JSONValue {
        try XCTUnwrap(JSONDecoder().decode(JSONValue.self, from: translated.data)["root"])
    }

    private func node(_ tree: JSONValue, _ id: String) -> JSONValue? {
        if tree["id"]?.string == id { return tree }
        for child in tree["children"]?.array ?? [] { if let found = node(child, id) { return found } }
        return nil
    }

    private func load(_ translated: HerdrLayout.Translated) throws -> CoralLayout {
        let layout = try CoralLayout.load(translated.data)
        XCTAssertNil(LayoutRoom.problem(layout))
        return layout
    }

    // MARK: The file

    func testHerdrsFileBecomesCoralsAndLoads() throws {
        let translated = try translate(herdr())
        let layout = try load(translated)
        XCTAssertEqual(layout.name, "t3")
        XCTAssertEqual(layout.api, 2)
        XCTAssertEqual(layout.clonedFrom, "main")
        XCTAssertEqual(translated.setAside, [], "the gallery's preview is no part of the window")
        XCTAssertNil(HerdrLayout.translate(Data(try JSONEncoder().encode(CoralLayout.coral)), name: "x"), "Coral's own file is read as it is")
        XCTAssertNil(HerdrLayout.translate(Data(#"{ "hello": 1 }"#.utf8), name: "x"), "no node at the top: no layout")
        XCTAssertEqual(HerdrLayout.name(ofFile: "My_Layout.json"), "my-layout")
        XCTAssertEqual(HerdrLayout.name(ofFile: "日本.json"), "added")
    }

    // MARK: Colors

    func testHerdrsColorNamesTakeCoralsInEachPlace() throws {
        let side = #"""
        { "id": "files", "type": "block", "content": { "mod": "files" }, "background": "background",
          "border": { "width": 1, "color": "border" } },
        { "id": "list", "type": "block", "content": { "mod": "spaces" }, "background": { "gradient": ["canvas", "#0b2a57"], "angle": 165 } }
        """#
        let translated = try translate(herdr(##", "background": "canvas", "divider": { "width": 1, "color": "border" }, "colors": { "background": "#101010", "foreground": "#eeeeee", "border": "#333333", "input": "#444444", "accent": "#7aa2f7" }"##,
                                             side: side))
        let root = try tree(translated)
        XCTAssertEqual(root["background"], .string("chrome"), "herdr's canvas is behind the cards: Coral's chrome")
        XCTAssertEqual(root["divider"]?["color"], .string("hairline"))
        XCTAssertEqual(node(root, "files")?["background"], .string("surface"), "on a node, herdr's background is a card")
        XCTAssertEqual(node(root, "files")?["border"]?["color"], .string("hairline"))
        XCTAssertEqual(node(root, "list")?["background"]?["gradient"], .array([.string("chrome"), .string("#0b2a57")]))
        let pane = node(root, "main")?["content"]?["pane"]
        XCTAssertEqual(pane?["background"], .string("canvas"), "in a tab's frame, herdr's background is the tab's own card")
        XCTAssertEqual(pane?["border"]?["color"], .string("hairline"))
        XCTAssertEqual(pane?["focus"]?["color"], .string("accent"))
        // A look's colors: herdr's names as Coral's hints say, each color once (the first of two that land on one).
        XCTAssertEqual(root["colors"], .object(["canvas": .string("#101010"), "text": .string("#eeeeee"), "hairline": .string("#333333"),
                                                 "accent": .string("#7aa2f7")]))
        XCTAssertEqual(translated.setAside, ["the \"input\" color"])
        _ = try load(translated)
    }

    func testAColorOrAPictureCoralCantTakeIsSetAsideForCoralsOwn() throws {
        let side = #"""
        { "id": "files", "type": "block", "content": { "mod": "files" }, "background": { "image": "mods/files/bg.png", "fit": "cover" } },
        { "id": "odd", "type": "block", "content": { "mod": "odd" }, "background": "sparkle", "border": { "width": 1, "color": "glow" } },
        { "id": "sky", "type": "block", "content": { "mod": "sky" }, "background": { "image": "backgrounds/sky.jpg" } }
        """#
        let translated = try translate(herdr(##", "colors": { "blocked": "#ff0000", "accent": "#ffb224", "chrome": "red" }"##, side: side))
        let root = try tree(translated)
        XCTAssertNil(node(root, "files")?["background"], "herdr keeps a mod's picture beside its code: Coral can't read it there")
        XCTAssertNil(node(root, "odd")?["background"])
        XCTAssertNil(node(root, "odd")?["border"])
        XCTAssertEqual(node(root, "sky")?["background"]?["image"], .string("backgrounds/sky.jpg"), "a picture Coral reads stays")
        XCTAssertNil(root["colors"], "Coral's own amber, its mark of what needs you, and a color that isn't hex")
        XCTAssertEqual(translated.setAside, ["the \"accent\" color", "the \"chrome\" color", "the \"blocked\" color",
                                             "a background picture", "a background color", "a border's color"])
        _ = try load(translated)
    }

    // MARK: What Coral doesn't draw

    func testWhatCoralDoesntDrawIsSetAsideAndSaid() throws {
        let side = #"""
        { "id": "files", "type": "block", "content": { "mod": "files" }, "window_drag": true, "focus": true, "font_weight": 500,
          "theme": "graphite", "resizable": false },
        { "id": "ghost", "type": "block", "content": { "mod": "keys" }, "size": { "px": 0 } },
        { "id": "empty", "type": "row", "children": [] }
        """#
        let translated = try translate(herdr(#", "titlebar": "none", "traffic_lights": [12, 16], "link_handlers": [], "sparkle": 1"#, side: side))
        // The window's top is read as herdr reads it (P8.11): nothing of it is set aside.
        XCTAssertEqual(translated.setAside, ["link handlers", "\"sparkle\"", "a focus line on a block", "font weight"])
        let root = try tree(translated)
        let files = try XCTUnwrap(node(root, "files"))
        for key in ["focus", "font_weight", "resizable"] { XCTAssertNil(files[key], key) }
        XCTAssertEqual(files["window_drag"], .bool(true))
        XCTAssertEqual(root["titlebar"], .string("none"))
        XCTAssertEqual(root["traffic_lights"], .array([.number(12), .number(16)]))
        XCTAssertNil(files["theme"], "herdr shows only the root's look: said on a node it changes nothing there either")
        XCTAssertEqual(node(root, "ghost")?["hidden"], .bool(true), "a block sized to nothing is hidden here")
        XCTAssertNil(node(root, "ghost")?["size"])
        XCTAssertNil(node(root, "empty"), "a row with nothing in it draws nothing")
        _ = try load(translated)

        XCTAssertEqual(HerdrLayout.words(for: "titlebar", .string("system")), "the title bar")
        XCTAssertEqual(HerdrLayout.words(for: "a\nb", nil), "\"a b\"", "a key is one plain line")
    }

    func testWhatCantBeTranslatedStaysRefusedWithItsReason() throws {
        // A block with children in it (an empty list is passed over, as herdr does).
        let side = #"{ "id": "files", "type": "block", "content": { "mod": "files" }, "children": [ { "type": "block", "content": { "mod": "keys" } } ] }"#
        let translated = try translate(herdr(side: side))
        XCTAssertThrowsError(try CoralLayout.load(translated.data)) {
            XCTAssertEqual(($0 as? CoralLayout.LoadError)?.words, "not a layout this Coral reads: a block has content, not children")
        }
        let header = try translate(herdr(bar: #"{ "id": "bar", "type": "block", "size": { "px": 40 }, "content": { "mod": "x" }, "padding": "lots" }"#))
        XCTAssertThrowsError(try CoralLayout.load(header.data)) {
            XCTAssertEqual(($0 as? CoralLayout.LoadError)?.words, "not a layout this Coral reads: padding is a number of points, or [vertical, horizontal]")
        }
    }

    // MARK: What every layout shows

    func testNeedsYouSearchAndTabsAreAddedOverTheOpenTab() throws {
        let translated = try translate(herdr())
        XCTAssertEqual(translated.added, ["tab strip", "search", "needs you"])
        let root = try tree(translated)
        let work = try XCTUnwrap(node(root, "work")?["children"]?.array)
        XCTAssertEqual(work.map { $0["id"]?.string }, ["bar", "coral-bar", "main"], "under herdr's own bar, over the open tab")
        XCTAssertEqual(work[1]["children"]?.array?.map { $0["content"]?.string }, ["coral/tab-strip", "coral/search", "coral/needs-you"])
        XCTAssertEqual(work[1]["size"]?["px"], .number(28))
        let layout = try load(translated)
        XCTAssertTrue(layout.root.shownBlocks.contains(.needsYou))
        XCTAssertTrue(layout.root.shownBlocks.contains(.search))
    }

    func testALayoutThatHasThemGetsNothingAdded() throws {
        let bar = #"""
        { "id": "bar", "type": "row", "size": { "px": 40 }, "children": [
          { "id": "strip", "type": "block", "content": "coral/tab-strip" },
          { "id": "find", "type": "block", "size": { "px": 200 }, "content": "coral/search" },
          { "id": "needs", "type": "block", "size": { "px": 64 }, "content": "coral/needs-you" } ] }
        """#
        let translated = try translate(herdr(bar: bar))
        XCTAssertEqual(translated.added, [])
        XCTAssertEqual(try tree(translated)["children"]?.array?.count, 2)
        _ = try load(translated)
        // Only what is missing: a layout with search keeps its own, and gets the rest.
        let some = try translate(herdr(bar: #"{ "id": "find", "type": "block", "size": { "px": 40 }, "content": "coral/search" }"#))
        XCTAssertEqual(some.added, ["tab strip", "needs you"])
        _ = try load(some)
    }

    func testOpenTabStraightUnderARowGetsTheStripOverTheWindow() throws {
        let data = Data(#"""
        { "id": "root", "type": "row", "theme": "paper", "terminal_menu": "menu", "children": [
          { "id": "coral-bar", "type": "block", "size": { "px": 240 }, "content": { "mod": "files" } },
          { "id": "main", "type": "block", "content": { "tab": "active" } } ] }
        """#.utf8)
        let translated = try translate(data)
        let root = try tree(translated)
        XCTAssertEqual(root["type"], .string("column"))
        XCTAssertEqual(root["id"], .string("coral-root"))
        XCTAssertEqual(root["theme"], .string("paper"), "the look stays the root's")
        XCTAssertEqual(root["terminal_menu"], .string("menu"))
        let children = try XCTUnwrap(root["children"]?.array)
        XCTAssertEqual(children[0]["id"], .string("coral-bar-2"), "an id the file already has is never taken")
        XCTAssertNil(children[1]["theme"])
        XCTAssertNoThrow(try CoralLayout.load(translated.data))
    }

    /// What herdr's reader passes over and Coral's would refuse (P8.11): an empty `children` beside a block's content
    /// (the gallery's chat layouts) and a word said as `null`.
    func testWhatHerdrPassesOverIsPassedOver() throws {
        let side = #"{ "id": "files", "type": "block", "content": { "mod": "files" }, "children": [], "padding": null }"#
        let translated = try translate(herdr(side: side))
        let files = try XCTUnwrap(node(try tree(translated), "files"))
        XCTAssertNil(files["children"])
        XCTAssertNil(files["padding"])
        XCTAssertEqual(translated.setAside, [])
        _ = try load(translated)
    }

    // MARK: Settings › Add from a File…

    func testAddFromAFileReadsAHerdrFileTranslated() throws {
        var template = Array((NSTemporaryDirectory() + "herdr.XXXXXX").utf8CString)
        let root = URL(fileURLWithPath: try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) }))
        defer { try? FileManager.default.removeItem(at: root) }
        let store = YoursLayout(folder: ConfigFolder(url: root.appendingPathComponent("Parts", isDirectory: true)))
        store.available = { true }
        let file = root.appendingPathComponent("herdr-t3.json")
        try herdr(#", "titlebar": "none""#).write(to: file)
        let read = try store.readOutsideNoted(file)
        XCTAssertEqual(read.layout.name, "herdr-t3")
        XCTAssertEqual(read.setAside, [])
        XCTAssertEqual(read.layout.root.titlebar, LayoutTitlebar(kind: .layout))
        XCTAssertEqual(read.added, ["tab strip", "search", "needs you"])
        XCTAssertEqual(try store.readOutside(file), read.layout)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), String(decoding: herdr(#", "titlebar": "none""#), as: UTF8.self),
                       "the author's bytes are never written")
    }
    // MARK: Review fixes

    func testAManyKeyLayoutSaysTwelveThingsAndCountsTheRest() throws {
        let keys = (0..<20).map { #", "herdr-\#($0)": 1"# }.joined()
        let translated = try translate(herdr(keys))
        XCTAssertEqual(translated.setAside.count, HerdrLayout.setAsideShown + 1)
        XCTAssertEqual(translated.setAside.last, "and 8 more")
        XCTAssertEqual(Set(translated.setAside.dropLast()).count, HerdrLayout.setAsideShown, "each once")
        _ = try load(translated)
    }

    func testAStackWhoseFaceWentShowsItsFirst() throws {
        let side = #"""
        { "id": "faces", "type": "stack", "active": "gone", "children": [
          { "id": "gone", "type": "column", "children": [] },
          { "id": "files", "type": "block", "content": { "mod": "files" } } ] }
        """#
        let root = try tree(try translate(herdr(side: side)))
        XCTAssertNil(node(root, "faces")?["active"])
        XCTAssertEqual(node(root, "faces")?["children"]?.array?.count, 1)
    }

    func testDimIsFaintInEveryPlace() throws {
        XCTAssertEqual(HerdrLayout.paintName("dim", background: "surface"), "textFaint")
        XCTAssertEqual(HerdrLayout.lookName("dim"), "textFaint")
        XCTAssertEqual(LayoutColor.hint(for: "dim"), "Coral's faint words are \"textFaint\"")
    }

    func testTheCardSaysWhatComingOverChanged() {
        var ask = WorkspaceUI.LayoutAsk(entry: LayoutEntry(CoralLayout.coral, added: true), layout: .coral,
                                        source: .file(URL(fileURLWithPath: "/tmp/x.json")))
        XCTAssertEqual(LayoutAskSheet.changes(ask), [], "a file already Coral's: nothing to say")
        ask.added = ["tab strip", "search", "needs you"]
        ask.setAside = ["no title bar", "window blur"]
        XCTAssertEqual(LayoutAskSheet.changes(ask), ["Coral adds: tab strip, search, needs you", "Coral doesn't do yet: no title bar, window blur"])
    }
}
