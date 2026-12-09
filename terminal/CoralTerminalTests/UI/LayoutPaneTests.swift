import CoralKit
import CoralParts
import SwiftUI
import XCTest
@testable import CoralTerminal

/// P4.2 step L8 (`docs/36` §10.8): how each side of the open tab is framed, in herdr's own words for a pane's frame,
/// and a view of the person's own as every side's header. A file says the frame on the canvas's block and is written
/// back as it was said; a key left out keeps Coral's own; the room the frame takes is held to the room rules; a
/// side's background never leaves a tab's own words unread; which side is open and which one needs the person stay
/// Coral's to say; and a header's button runs the commands of the tab it sits on and of no other.
@MainActor
final class LayoutPaneTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!

    override func setUpWithError() throws {
        var template = Array((NSTemporaryDirectory() + "pane.XXXXXX").utf8CString)
        root = URL(fileURLWithPath: try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) }))
            .appendingPathComponent("Coral Terminal", isDirectory: true)
        folder = ConfigFolder(url: root.appendingPathComponent("Parts", isDirectory: true))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    private let bar = #"{ "type": "block", "content": "coral/topbar" }"#
    private let side = #"{ "type": "block", "content": "coral/sidebar" }"#

    /// The window with the canvas's block saying `pane`.
    private func window(_ pane: String) -> String {
        #"{ "type": "column", "children": [ \#(bar), { "type": "row", "children": [ \#(side), { "id": "main", "type": "block", "content": "coral/canvas", "pane": \#(pane) } ] } ] }"#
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

    private let herdrs = ##"""
        { "gap": 6, "radius": 6, "background": "surface", "border": { "width": 1, "color": "hairline" },
          "focus": { "width": 2, "color": "accent" }, "lone": true,
          "header": { "content": { "mod": "pane-title", "props": { "dense": true } }, "height": 28, "position": "bottom", "reveal": "hover" } }
        """##

    // MARK: Reading and writing

    func testAPanesFrameIsReadAsHerdrSaysIt() throws {
        let layout = try layout(window(herdrs))
        let frame = try XCTUnwrap(layout.paneFrame)
        XCTAssertEqual(frame.gap, 6)
        XCTAssertEqual(frame.radius, 6)
        XCTAssertEqual(frame.background, .color(.named("surface")))
        XCTAssertEqual(frame.border, .init(width: 1, color: .named("hairline")))
        XCTAssertEqual(frame.focus, .init(width: 2, color: .named("accent")))
        XCTAssertTrue(frame.lone)
        let header = try XCTUnwrap(frame.header)
        XCTAssertEqual(header.view, LayoutView("pane-title", props: .object(["dense": .bool(true)])))
        XCTAssertEqual(header.height, 28)
        XCTAssertEqual(header.position, .bottom)
        XCTAssertEqual(header.reveal, .hover)
        XCTAssertEqual(layout.headerView?.part, "pane-title")
        // A frame on the canvas makes the window a tree's, whatever shape the tree has.
        XCTAssertFalse(layout.isLists)

        // What a header leaves out is herdr's own: 30 tall, on top, always there. And a frame may say nothing at all.
        let plain = try XCTUnwrap(try self.layout(window(#"{ "header": { "content": { "mod": "pane-title" } } }"#)).paneFrame)
        XCTAssertEqual(plain.header, .init(view: LayoutView("pane-title"), height: 30, position: .top, reveal: .always))
        // A line that says only its width: a border is Coral's hairline, the open side's line its accent.
        let widths = try XCTUnwrap(try self.layout(window(#"{ "border": { "width": 2 }, "focus": {} }"#)).paneFrame)
        XCTAssertEqual(widths.border, .init(width: 2, color: .named("hairline")))
        XCTAssertEqual(widths.focus, .init(width: 1, color: .named("accent")))
        XCTAssertFalse(plain.lone)
        XCTAssertNil(plain.gap)
        XCTAssertEqual(try self.layout(window("{}")).paneFrame, LayoutPaneFrame())
        XCTAssertNil(try self.layout(#"{ "type": "column", "children": [ \#(bar), { "type": "row", "children": [ \#(side), { "type": "block", "content": "coral/canvas" } ] } ] }"#).paneFrame)
        // A background is whatever a node's is: a gradient, or a picture, which counts among the layout's own.
        let pictured = try self.layout(window(#"{ "background": { "image": "backgrounds/sky.jpg", "fit": "contain" } }"#))
        XCTAssertEqual(pictured.paneFrame?.background?.picture, LayoutPicture(path: "backgrounds/sky.jpg", fit: .contain))
        XCTAssertEqual(pictured.root.backgroundFiles, ["sky.jpg"])
    }

    /// "Move to" and "Remove from window" write the file from what was read: a frame comes back as it was said.
    func testALayoutIsWrittenBackWithItsFrame() throws {
        let layout = try layout(window(herdrs))
        XCTAssertEqual(try CoralLayout.load(Data(layout.fileText.utf8)), layout, layout.fileText)
        XCTAssertEqual(try CoralLayout.load(try JSONEncoder().encode(layout)), layout)
        XCTAssertTrue(layout.fileText.contains(#""pane": {"#), layout.fileText)
        XCTAssertTrue(layout.fileText.contains(#""lone":true"#), layout.fileText)
        let gradient = try self.layout(window(##"{ "background": { "gradient": ["#192344", "#080e20"], "angle": 90 }, "gap": 0, "radius": 0 }"##))
        XCTAssertEqual(try CoralLayout.load(Data(gradient.fileText.utf8)), gradient, gradient.fileText)
        // A file with none of it is written as it always was.
        let plain = try self.layout(#"{ "type": "column", "children": [ \#(bar), { "type": "row", "children": [ \#(side), { "type": "block", "content": "coral/canvas" } ] } ] }"#)
        XCTAssertFalse(plain.fileText.contains("\"pane\""))
        // The sample a Debug build starts with survives its own file and fits every state of the window.
        let framed = try CoralLayout.debug(PartsMenu.framedLayout)
        XCTAssertEqual(try CoralLayout.load(Data(framed.fileText.utf8)), framed)
        XCTAssertNil(LayoutRoom.problem(framed))
        XCTAssertEqual(framed.headerView?.part, PartsMenu.framedID)
    }

    func testAWrongValueIsRefusedInWords() {
        func pane(_ pane: String) -> String { why(window(pane)) }
        let unread = "not a layout this Coral reads: "
        XCTAssertEqual(pane("6"), unread + "pane is { \"gap\": 6, \"radius\": 6, \"border\": { … }, \"focus\": { … }, \"lone\": true, \"header\": { … } }")
        XCTAssertEqual(pane(#"{ "gaps": 6 }"#), unread + "\"gaps\" is not something a pane's frame says: gap, radius, background, border, focus, lone, header")
        XCTAssertEqual(pane(#"{ "shadow": "md" }"#), unread + "\"shadow\" on a pane is not drawn by this Coral yet")
        XCTAssertEqual(pane(#"{ "gap": -1 }"#), unread + "a pane's gap is a number of points, 0 to 10000")
        XCTAssertEqual(pane(#"{ "radius": "round" }"#), unread + "a pane's radius is a number of points, 0 to 32")
        // A side is cut to its corners, the terminal's last lines and an ask's buttons with it: herdr's gallery
        // reaches 16, and a corner of 10,000 would make a side a lens.
        XCTAssertEqual(pane(#"{ "radius": 33 }"#), unread + "a pane's radius is a number of points, 0 to 32")
        XCTAssertEqual(LayoutPaneFrame.radiusLimit, 32)
        // The amber edge is Coral's mark on a side that needs the person: no side wears it by a file's word.
        for key in ["border", "focus"] {
            XCTAssertEqual(pane("{ \"\(key)\": { \"width\": 2, \"color\": \"needsYou\" } }"),
                           unread + "\"needsYou\" is Coral's own mark on a side that needs you: it is not a pane's line")
        }
        XCTAssertEqual(pane(#"{ "lone": "yes" }"#), unread + "lone is true or false")
        XCTAssertEqual(pane(#"{ "focus": 1 }"#), unread + "focus is { \"width\": 1, \"color\": \"accent\" }")
        XCTAssertEqual(pane(#"{ "focus": { "width": 65 } }"#), unread + "a focus line's width is a number of points, 0 to 64")
        XCTAssertEqual(pane(#"{ "focus": { "border": { "width": 1 } } }"#), unread + "\"border\" is not something a focus line says: width, color")
        XCTAssertEqual(pane(#"{ "border": { "width": 65 } }"#), unread + "a border's width is a number of points, 0 to 64")
        // herdr's own names for what Coral calls something else are answered with Coral's.
        XCTAssertEqual(pane(#"{ "background": "background" }"#), unread + "\"background\" is not a color here: Coral's cards are \"surface\"")
        XCTAssertEqual(pane(#"{ "border": { "width": 1, "color": "border" } }"#), unread + "\"border\" is not a color here: Coral's line is \"hairline\"")
        XCTAssertEqual(pane(#"{ "header": { "content": { "mod": "pane", "part": "pane" } } }"#), unread + "a header's content says \"mod\" once, not \"part\" too")
        XCTAssertEqual(pane(#"{ "header": { "content": { "view": "pane" } } }"#), unread + "\"view\" is not something a header's content says: mod, props")
        let shape = "header is { \"content\": { \"mod\": \"<a mod's folder>\" }, \"height\": 30, \"position\": \"top\", \"reveal\": \"always\" }"
        XCTAssertEqual(pane(#"{ "header": "pane-title" }"#), unread + shape)
        XCTAssertEqual(pane(#"{ "header": { "height": 30 } }"#), unread + shape)
        XCTAssertEqual(pane(#"{ "header": { "content": {} } }"#), unread + "a header's content needs \"mod\": a mod's folder name")
        XCTAssertEqual(pane(#"{ "header": { "content": { "mod": "Pane Title" } } }"#), unread + "\"Pane Title\" is not a mod's name: lowercase letters, digits and dashes")
        XCTAssertEqual(pane(#"{ "header": { "content": { "mod": "pane-title", "props": 3 } } }"#), unread + "props is { … }: what the header is for")
        XCTAssertEqual(pane(#"{ "header": { "content": { "mod": "pane-title" }, "size": 30 } }"#),
                       unread + "\"size\" is not something a pane's header says: content, height, position, reveal")
        for height in ["11", "201", "\"tall\""] {
            XCTAssertEqual(pane(#"{ "header": { "content": { "mod": "pane-title" }, "height": \#(height) } }"#), unread + "a header's height is a number of points, 12 to 200")
        }
        XCTAssertEqual(pane(#"{ "header": { "content": { "mod": "pane-title" }, "position": "left" } }"#), unread + "position is \"top\" or \"bottom\"")
        XCTAssertEqual(pane(#"{ "header": { "content": { "mod": "pane-title" }, "reveal": "never" } }"#), unread + "reveal is \"always\" or \"hover\"")
        var deep = "{}"
        for _ in 0..<LayoutNode.propsDepth { deep = #"{ "a": \#(deep) }"# }
        XCTAssertEqual(pane(#"{ "header": { "content": { "mod": "pane-title", "props": \#(deep) } } }"#), unread + "props nests more than 8 deep")
        // The frame is the canvas's block's to say, and herdr's place for it is answered with Coral's.
        XCTAssertEqual(why(#"{ "type": "column", "children": [ \#(bar), { "type": "row", "pane": { "gap": 6 }, "children": [ \#(side), { "type": "block", "content": "coral/canvas" } ] } ] }"#),
                       "a row: only coral/canvas's block has pane: it frames the open tab's sides")
        XCTAssertEqual(why(#"{ "type": "column", "children": [ \#(bar), { "type": "row", "children": [ { "type": "block", "content": "coral/sidebar", "pane": {} }, { "type": "block", "content": "coral/canvas" } ] } ] }"#),
                       "a block: only coral/canvas's block has pane: it frames the open tab's sides")
        // herdr says it inside `{ "tab": "active" }`, which is read (L12, `LayoutHeldTests`): said in both places, refused.
        XCTAssertEqual(why(#"{ "type": "column", "children": [ \#(bar), { "type": "row", "children": [ \#(side), { "type": "block", "pane": { "gap": 6 }, "content": { "tab": "active", "pane": { "gap": 6 } } } ] } ] }"#),
                       unread + "pane is said once: on the block or in its content, not both")
        // What herdr says on a node itself, not a pane, keeps its own words.
        XCTAssertTrue(LayoutNode.notYet.contains("focus"))
    }

    /// A pane's picture is one of the layout's four.
    func testAPanesPictureCountsAmongTheLayoutsOwn() throws {
        func nodes(_ count: Int) -> String {
            (0..<count).map { #"{ "type": "block", "content": { "mod": "wall" }, "background": { "image": "backgrounds/p\#($0).png" } }"# }.joined(separator: ", ")
        }
        func tree(_ count: Int) -> String {
            #"{ "type": "column", "children": [ \#(bar), { "type": "row", "children": [ \#(side), { "type": "block", "content": "coral/canvas", "pane": { "background": { "image": "backgrounds/sky.jpg" } } }, \#(nodes(count)) ] } ] }"#
        }
        XCTAssertEqual(try layout(tree(3)).root.pictures.count, 4)
        XCTAssertEqual(why(tree(4)), "root: a layout paints with 4 pictures at most")
    }

    // MARK: Which side is framed, and its line

    func testOnlyAPairIsFramedUnlessTheFileSaysLone() {
        XCTAssertTrue(LayoutPaneFrame().frames(paired: true))
        XCTAssertFalse(LayoutPaneFrame().frames(paired: false))
        var lone = LayoutPaneFrame()
        lone.lone = true
        XCTAssertTrue(lone.frames(paired: false))
    }

    /// The file's line, or Coral's own where the file says none. A side that needs the person is Coral's to mark,
    /// whatever the file draws.
    func testTheLineASideWears() {
        let accent = LayoutPaint.Border(width: 2, color: .named("accent"))
        let hair = LayoutPaint.Border(width: 3, color: .raw(red: 1, green: 2, blue: 3, alpha: 255))
        func line(_ frame: LayoutPaneFrame?, open: Bool, paired: Bool = true, asking: Bool = false) -> PaneLine {
            PaneLine(frame, open: open, paired: paired, asking: asking)
        }
        // No frame: as before L8.
        XCTAssertEqual(line(nil, open: false), PaneLine(ink: .hairline, width: 1))
        XCTAssertEqual(line(nil, open: true), PaneLine(ink: .open, width: 1.5))
        XCTAssertEqual(line(nil, open: false, asking: true), PaneLine(ink: .needs, width: 1.5))
        // A frame that says neither line keeps Coral's own; a tab on its own has no brighter edge.
        XCTAssertEqual(line(LayoutPaneFrame(), open: true), PaneLine(ink: .open, width: 1.5))
        XCTAssertEqual(line(LayoutPaneFrame(), open: true, paired: false), PaneLine(ink: .hairline, width: 1))
        var frame = LayoutPaneFrame()
        frame.border = hair
        XCTAssertEqual(line(frame, open: false), PaneLine(ink: .file(hair.color), width: 3))
        // `focus` left out: Coral's brighter edge, as wide as the file's line.
        XCTAssertEqual(line(frame, open: true), PaneLine(ink: .open, width: 3))
        XCTAssertEqual(line(frame, open: true, paired: false), PaneLine(ink: .file(hair.color), width: 3))
        frame.focus = accent
        XCTAssertEqual(line(frame, open: true), PaneLine(ink: .file(accent.color), width: 2))
        XCTAssertEqual(line(frame, open: true, paired: false), PaneLine(ink: .file(accent.color), width: 2))
        XCTAssertEqual(line(frame, open: false), PaneLine(ink: .file(hair.color), width: 3))
        // The amber edge is never the file's to take away, nor to thin.
        XCTAssertEqual(line(frame, open: false, asking: true), PaneLine(ink: .needs, width: 3))
        frame.border = .init(width: 0, color: .named("hairline"))
        XCTAssertEqual(line(frame, open: false, asking: true), PaneLine(ink: .needs, width: 1.5))
        // The widest of the two is what a side's pieces are kept clear of, so nothing moves when the open side changes.
        XCTAssertEqual(frame.line, 2)
        XCTAssertNil(LayoutPaneFrame().line)
        // Never under Coral's own brighter and amber edges, which a framed side wears too.
        var thin = LayoutPaneFrame()
        thin.border = .init(width: 1, color: .named("hairline"))
        XCTAssertEqual(thin.line, 1.5)
        XCTAssertEqual(line(thin, open: true).width, 1.5)
    }

    // MARK: Room

    /// The frame's own room is the canvas's to find: a line 60 points wide or a header 200 tall never leaves an
    /// agent's prompt a sliver.
    func testTheRoomAFrameTakesIsHeldToTheRoomRules() throws {
        var frame = LayoutPaneFrame()
        XCTAssertTrue(frame.take(ownGap: 8) == (0, 0))
        frame.gap = 6
        XCTAssertTrue(frame.take(ownGap: 8) == (0, 0), "a narrower gap gives room")
        frame.gap = 20
        frame.border = .init(width: 2, color: .named("hairline"))
        frame.focus = .init(width: 3, color: .named("accent"))
        frame.header = .init(view: LayoutView("pane-title"), height: 40)
        // The header's own room, and the line Coral may still draw under it (a side that needs you, hooks off, the
        // way back to both sides).
        XCTAssertEqual(LayoutPaneFrame.notesRoom, 34)
        XCTAssertTrue(frame.take(ownGap: 8) == (24, 80))
        // A header that shows only under the pointer keeps its room: no view lies over a tab, where an agent's
        // prompt, the message box and an ask are.
        frame.header?.reveal = .hover
        XCTAssertTrue(frame.take(ownGap: 8) == (24, 80))
        frame.header?.position = .bottom
        XCTAssertTrue(frame.take(ownGap: 8) == (24, 80))
        frame.header = nil
        XCTAssertTrue(frame.take(ownGap: 8) == (24, 6), "no header, no line of Coral's under one")

        XCTAssertNil(LayoutRoom.problem(try layout(window(herdrs))))
        XCTAssertNil(LayoutRoom.problem(try layout(window(#"{ "gap": 16, "border": { "width": 6 }, "header": { "content": { "mod": "pane-title" }, "height": 74 } }"#))))
        // The canvas of this window gets 724 × 548 in the smallest window.
        XCTAssertEqual(LayoutRoom.problem(try layout(window(#"{ "header": { "content": { "mod": "pane-title" }, "height": 200 }, "border": { "width": 64 } }"#))),
                       "in the smallest window (1000 × 600) coral/canvas gets 724 × 548 points and needs 576 × 602 with its pane frames")
        XCTAssertEqual(LayoutRoom.problem(try layout(window(#"{ "gap": 600 }"#))),
                       "in the smallest window (1000 × 600) coral/canvas gets 724 × 548 points and needs 912 × 240 with its pane frames")
        // A canvas with no frame is refused in the words it always was.
        XCTAssertEqual(LayoutRoom.problem(try layout(#"{ "type": "column", "children": [ \#(bar), { "type": "row", "children": [ \#(side), { "type": "block", "content": "coral/canvas", "size": { "px": 100 } }, { "type": "block", "content": { "mod": "wall" } } ] } ] }"#)),
                       "in the smallest window (1000 × 600) coral/canvas gets 100 × 548 points and needs 320 × 240")
    }

    // MARK: A tab's own words stay read

    private typealias Shade = LayoutContrast.Shade

    private func shade(_ color: LayoutColor) -> Shade {
        guard case .raw(let red, let green, let blue, let alpha) = color else { return .lightest }
        return Shade(red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255, alpha: Double(alpha) / 255)
    }

    private func hex(_ text: String) -> LayoutColor { LayoutColor(text)! }

    /// A side's `background` is the file's; the tab's header, its chat and its banners are written over it. Coral's
    /// card color goes back at the least strength that reads, and none where the paint already does.
    func testASidesBackgroundKeepsTheTabsWordsRead() {
        let card = Shade(red: 0.11, green: 0.12, blue: 0.14)
        let words = [LayoutContrast.Words(shade: Shade(red: 0.95, green: 0.95, blue: 0.96), least: LayoutContrast.wordsLeast),
                     .init(shade: Shade(red: 0.62, green: 0.64, blue: 0.68), least: LayoutContrast.quietLeast)]
        let window = LayoutContrast.Hull(Shade(red: 0.08, green: 0.09, blue: 0.10))
        func plate(_ background: LayoutPaint.Background, over base: LayoutContrast.Hull? = nil) -> Double {
            LayoutPaneFrame.plate(over: background, behind: base ?? window, card: card, words: words, shade: shade)
        }
        // A dark look under light words needs nothing; white under them takes most of the card back.
        XCTAssertEqual(plate(.color(hex("#101826"))), 0)
        XCTAssertGreaterThan(plate(.color(hex("#ffffff"))), 0.7)
        // A gradient is measured at every color it runs through.
        XCTAssertEqual(plate(.gradient([hex("#101826"), hex("#0a0f1a")], angle: 90)), 0)
        XCTAssertEqual(plate(.gradient([hex("#101826"), hex("#ffffff")], angle: 90)), plate(.color(hex("#ffffff"))))
        // A picture may show any color.
        let picture = LayoutPaint.Background.picture(LayoutPicture(path: "backgrounds/sky.jpg")!)
        XCTAssertEqual(plate(picture), plate(.color(hex("#ffffff"))))
        // A see-through color is measured over what the layout paints behind the canvas, not over Coral's own window.
        XCTAssertEqual(plate(.color(hex("#10182680"))), 0)
        XCTAssertGreaterThan(plate(.color(hex("#10182680")), over: .anything), 0)
        // With the plate at the strength found, and at every stronger one, every word reads.
        var seed: UInt64 = 0x5eed
        func next() -> UInt8 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return UInt8(truncatingIfNeeded: seed >> 33)
        }
        for _ in 0..<300 {
            let color = LayoutColor.raw(red: next(), green: next(), blue: next(), alpha: next())
            let strength = plate(.color(color))
            let held = words.map { LayoutContrast.Words(shade: $0.shade, least: min($0.least, LayoutContrast.ratio(LayoutContrast.luminance($0.shade), LayoutContrast.luminance(card)))) }
            for step in stride(from: strength, through: 1, by: 0.02) {
                var back = card
                back.alpha = step
                XCTAssertTrue(LayoutContrast.reads(held, over: window.under(shade(color)).under(back)), "\(color.text) at \(step)")
            }
        }
    }

    // MARK: The header's copies

    private func makeUI(_ layout: CoralLayout) throws -> WorkspaceUI {
        let suite = "LayoutPaneTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), layout: layout)
    }

    /// One copy a side and a window, named so that no node's id, no block's path and no other window's copy is it.
    func testAHeaderRunsACopyForEachSideOfEachWindow() throws {
        let layout = try layout(window(herdrs))
        let one = try makeUI(layout), two = try makeUI(layout)
        XCTAssertNotEqual(one.serial, two.serial)
        let view = try XCTUnwrap(layout.headerView)
        let first = one.headerPlace(.first, of: view), second = one.headerPlace(.second, of: view)
        XCTAssertEqual(first.name, "pane-title.b._h0_\(one.serial)")
        XCTAssertEqual(second.name, "pane-title.b._h1_\(one.serial)")
        XCTAssertNotEqual(one.headerPlace(.first, of: view), two.headerPlace(.first, of: view))
        XCTAssertEqual(one.headerPlaces(of: layout), [first: view.props, second: view.props])
        // The window holds them as it holds a block's copy, with the file's own props.
        XCTAssertEqual(one.heldBlockPlaces, [first: view.props, second: view.props])
        XCTAssertEqual(try makeUI(try self.layout(window("{}"))).heldBlockPlaces, [:])
        // A copy's name says its side and its window, and nothing else is read as one.
        XCTAssertTrue(PaneHeader.place(ofCopy: first.name).map { $0 == (.first, one.serial) } ?? false)
        XCTAssertTrue(PaneHeader.place(ofCopy: second.name).map { $0 == (.second, one.serial) } ?? false)
        for name in ["pane-title", "pane-title.b.strip", "pane-title.b._1_3", "pane-title.b._h2_1", "pane-title.b._h0", "pane-title.b._h0_x", "pane-title.b._h0_1_2"] {
            XCTAssertNil(PaneHeader.place(ofCopy: name), name)
        }
        XCTAssertFalse(PartFiles.isID(PaneHeader.key(.first, window: 1)), "no node's id is a header's key")
        // A copy that has drawn nothing (its view isn't in the folder) is no header: Coral's own row shows.
        XCTAssertFalse(PaneHeader.draws(first))
        XCTAssertFalse(PaneHeader.draws(nil))
        // The card that asks before a layout from someone else counts the header's view among those it places.
        XCTAssertEqual(layout.views.map(\.part), [])
        XCTAssertEqual(layout.viewsWithHeader.map(\.part), ["pane-title"])
    }

    /// A header is told what Coral's own row showed of its tab, by the names the guide gives.
    func testWhatAHeaderIsToldOfItsTab() throws {
        let model = WorkspaceModel(source: SampleWorkspace())
        let tab = try XCTUnwrap(model.tabs.first { $0.isAgent })
        let facts = PaneFacts(side: .second, paired: true, open: true, zoomed: false, compact: true, face: .chat, switches: true, changes: "+3 −1", position: .bottom)
        let data = PartData.header(model, tab: tab, dark: true, props: .object(["dense": .bool(true)]), facts: facts)
        guard case .object(let object) = data, case .object(let pane)? = object["pane"] else { return XCTFail("no pane") }
        XCTAssertEqual(object["slot"], .string("header"))
        XCTAssertEqual(object["slot"], .string(PartGuide.header))
        XCTAssertEqual(object["props"], .object(["dense": .bool(true)]))
        XCTAssertEqual(object["theme"], .string("dark"))
        XCTAssertEqual(Set(pane.keys), Set(PartGuide.paneFields.map(\.name)))
        XCTAssertEqual(pane["tab"], .string(tab.id))
        XCTAssertEqual(pane["name"], .string(tab.agentName))
        XCTAssertEqual(pane["line"], .string(tab.headerLine))
        XCTAssertEqual(pane["side"], .string("right"))
        XCTAssertEqual(pane["focused"], .bool(true))
        XCTAssertEqual(pane["face"], .string("chat"))
        XCTAssertEqual(pane["position"], .string("bottom"))
        XCTAssertEqual(pane["compact"], .bool(true))
        XCTAssertEqual(pane["changes"], .string("+3 −1"))
        // Everything else a view gets is what any view gets: the project and its agents.
        XCTAssertEqual(Set(object.keys), Set(PartGuide.data.map(\.name) + ["pane"]))
        // A tab on its own says so, and one whose agent changed nothing has no count.
        var alone = facts
        alone.paired = false
        alone.changes = nil
        guard case .object(let other) = PartData.header(model, tab: tab, dark: false, props: nil, facts: alone), case .object(let lone)? = other["pane"] else {
            return XCTFail("no pane")
        }
        XCTAssertEqual(lone["side"], .string("only"))
        XCTAssertNil(lone["changes"])
        XCTAssertEqual(other["props"], .object([:]))
    }

    // MARK: A header's buttons

    /// A header's button runs the commands of the tab it sits on, by the names Coral's own actions have, and no other
    /// action is one of them.
    func testAHeadersButtonRunsItsOwnTabsCommands() throws {
        XCTAssertEqual(PaneHeaderAction.actions, ["tab.close", "tab.focus", "tab.changes", "split.new", "split.zoom", "split.swap",
                                                  "split.separate", "agent.face"])
        // Hand off types Coral's request into the agent: a button's words are the view's, so it is not a button's.
        for other in ["tab.handoff", "tab.rename", "tab.new", "layout.use", "layout.reset", "url.open", "clipboard.write", "split.with", "project.switch", ""] {
            XCTAssertNil(PaneHeaderAction(rawValue: other), other)
        }
        // None of them is one of the layout's four, which any view's button runs.
        XCTAssertTrue(Set(PaneHeaderAction.actions).isDisjoint(with: LayoutClicks.Change.actions))

        let model = WorkspaceModel(source: SampleWorkspace())
        let actions = model.actions
        let ui = try makeUI(try layout(window(herdrs)))
        let order = model.sidebarOrder(model.selectedProjectID).map(\.id)
        let left = try XCTUnwrap(model.tabs.first { $0.id == order[0] }), right = try XCTUnwrap(model.tabs.first { $0.id == order[3] })
        XCTAssertTrue(actions.perform(.splitWith(left.id, right.id)))
        actions.perform(.tabFocus(left.id))
        XCTAssertEqual(model.canvasSides.map(\.id), [left.id, right.id])

        // A press on the other side's header opens that side first, as a click anywhere on it does.
        PaneHeaderAction.focus.run(on: right, ui: ui, actions: actions)
        XCTAssertEqual(model.selectedTabID, right.id)
        PaneHeaderAction.zoom.run(on: left, ui: ui, actions: actions)
        XCTAssertEqual(model.selectedTabID, left.id)
        XCTAssertEqual(model.split(of: left.id)?.zoomed, true)
        PaneHeaderAction.zoom.run(on: left, ui: ui, actions: actions)
        XCTAssertEqual(model.split(of: left.id)?.zoomed, false)
        PaneHeaderAction.swap.run(on: left, ui: ui, actions: actions)
        XCTAssertEqual(model.split(of: left.id).map { [$0.left, $0.right] }, [right.id, left.id])
        XCTAssertEqual(model.canvasSides.map(\.id), [right.id, left.id])
        // The Chat and Terminal switch, which Coral's own row no longer draws on such a layout.
        let agent = try XCTUnwrap([left, right].first { $0.isAgent })
        let before = ui.face(for: agent)
        PaneHeaderAction.face.run(on: agent, ui: ui, actions: actions)
        XCTAssertNotEqual(ui.face(for: agent), before)
        // A close ends the tab it sits on and leaves the other one, which was never made the open one for it.
        actions.perform(.tabFocus(left.id))
        PaneHeaderAction.close.run(on: right, ui: ui, actions: actions)
        XCTAssertNil(model.tabs.first { $0.id == right.id })
        XCTAssertNotNil(model.tabs.first { $0.id == left.id })
        XCTAssertEqual(model.canvasSides.map(\.id), [left.id])
        // Zoom on a tab that is in no pair does nothing.
        PaneHeaderAction.zoom.run(on: left, ui: ui, actions: actions)
        XCTAssertNil(model.split(of: left.id))
    }

    /// A press in a header reaches the window with the copy it was pressed in; with no window of that copy's, one of
    /// the header's own is dropped, and anything else is not the header's to run.
    func testAnActionIsRunOnlyForTheWindowItsCopyIsOf() {
        let gone = "pane-title.b._h0_\(Int.max)"
        XCTAssertTrue(WorkspaceWindowController.runHeaderAction(PartAction("tab.close"), view: "pane-title", copy: gone), "known, and dropped")
        XCTAssertFalse(WorkspaceWindowController.runHeaderAction(PartAction("tab.close"), view: "pane-title", copy: "pane-title"), "not a header's copy")
        XCTAssertFalse(WorkspaceWindowController.runHeaderAction(PartAction("tab.close"), view: "pane-title", copy: "pane-title.b.strip"))
        XCTAssertFalse(WorkspaceWindowController.runHeaderAction(PartAction("tab.rename"), view: "pane-title", copy: gone))
        XCTAssertFalse(WorkspaceWindowController.runHeaderAction(PartAction("layout.use", args: ["layout": .string("x")]), view: "pane-title", copy: gone))
    }

    /// A list's move can come from a key (⌥↑) or the end of a drag: none of a header's commands is the action of one.
    func testAMoveIsNeverOneOfAHeadersCommands() {
        func list(_ action: String) -> PartNode {
            PartNode("stack", props: ["reorder": PartAction(action).value], children: [
                PartNode("row", key: "a", children: []), PartNode("row", key: "b", children: []),
            ])
        }
        for action in PaneHeaderAction.actions {
            XCTAssertNil(PartReorderList.signal(for: list(action), key: "a", from: 0, to: 1), action)
        }
        XCTAssertNotNil(PartReorderList.signal(for: list("layout.toggle"), key: "a", from: 0, to: 1))
    }

    /// A frame that says nothing changes nothing: the window a list means is still held as a list's.
    func testAnEmptyFrameLeavesTheWindowAsItWas() throws {
        func lists(_ pane: String) -> String {
            #"{ "type": "column", "children": [ { "type": "block", "content": "coral/topbar" }, { "type": "block", "content": "coral/tabbar" }, { "type": "row", "children": [ { "type": "block", "content": "coral/sidebar" }, { "type": "block", "content": "coral/canvas", "pane": \#(pane) }, { "type": "block", "content": "coral/inspector" } ] }, { "type": "block", "content": "coral/statusbar" } ] }"#
        }
        XCTAssertTrue(try layout(lists("{}")).isLists)
        XCTAssertFalse(try layout(lists(#"{ "gap": 6 }"#)).isLists)
    }

    // MARK: The agents' guide

    /// The guide says pane frames with the window's own names and numbers, and what it says loads.
    func testTheGuideSaysPaneFramesAsTheWindowReadsThem() throws {
        let guide = PartGuide.agentsMarkdown(PartFiles.guideHost(for: folder))
        let said = #"{ "gap": 6, "radius": 6, "background": "surface", "border": { "width": 1, "color": "hairline" }, "focus": { "width": 1, "color": "accent" }, "lone": true, "header": { "content": { "mod": "<folder>" }, "height": 30, "position": "top", "reveal": "always" } }"#
        for line in ["on the `coral/canvas` block, in herdr's words: `\"pane\": \(said)`", "a tab on its own only with `\"lone\": true`",
                     "`\"height\"` 12 to 200", "`\"radius\"` is 32 at most", "a `menu` on its nodes doesn't open", "It gets `slot: \"header\"` and its tab as `pane`: " + PartGuide.paneFields.map { "`\($0.name)`" }.joined(separator: ", "),
                     "`button(\"Close\", { action: { action: \"tab.close\" } })`, and " + PaneHeaderAction.actions.dropFirst().map { "`\($0)`" }.joined(separator: ", "),
                     "draw the Chat and Terminal switch (`agent.face`) while `pane.switches`", "A mod that isn't there or didn't load leaves Coral's row"] {
            XCTAssertTrue(guide.contains(line), line)
        }
        XCTAssertFalse(guide.contains("\u{2014}"))
        XCTAssertEqual(PartFiles.places.headerActions, PaneHeaderAction.actions)
        let frame = try XCTUnwrap(try layout(window(said.replacingOccurrences(of: "<folder>", with: "pane-title"))).paneFrame)
        XCTAssertEqual(frame.header, .init(view: LayoutView("pane-title")))
        XCTAssertEqual(frame.focus, .init(width: 1, color: .named("accent")))
        // The types an agent's editor reads say the same tab.
        let types = PartGuide.types()
        XCTAssertTrue(types.contains("interface Pane {"))
        XCTAssertTrue(types.contains("pane?: Pane;"))
        for field in PartGuide.paneFields { XCTAssertTrue(types.contains("    \(field.name): \(field.type);"), field.name) }
        // The sample's own view asks for nothing but what the guide names.
        for action in ["tab.changes", "agent.face", "split.new", "split.zoom", "tab.close"] {
            XCTAssertTrue(PartsMenu.framedView.contains("\"\(action)\""), action)
            XCTAssertNotNil(PaneHeaderAction(rawValue: action))
        }
    }
}
