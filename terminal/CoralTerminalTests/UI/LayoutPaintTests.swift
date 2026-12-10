import CoralKit
import CoralParts
import SwiftUI
import XCTest
@testable import CoralTerminal

/// P4.2 step L6 (`docs/36` §10.7): what a node paints and the room it keeps, in herdr's own words for them. A file
/// says each key as herdr's layouts do and is written back as it was said; what a node says is exactly its room, so
/// a layout can run edge to edge; paint is behind every piece and Coral's own words stay read over it; a picture is
/// one plain file of `backgrounds/` or of a view's `assets/`, and nothing else on the disk.
@MainActor
final class LayoutPaintTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!

    private let gap = WorkspaceView.gap
    private let size = CGSize(width: 1320, height: 812)

    override func setUpWithError() throws {
        var template = Array((NSTemporaryDirectory() + "paint.XXXXXX").utf8CString)
        root = URL(fileURLWithPath: try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) }))
            .appendingPathComponent("Coral Terminal", isDirectory: true)
        folder = ConfigFolder(url: root.appendingPathComponent("Parts", isDirectory: true))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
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

    private func frames(_ layout: CoralLayout, windowButtons: Bool = true) -> LayoutFrames {
        LayoutFrames(layout.root, size: size, measures: .init(gap: gap, bar: TopBar.height, tabBar: 0, statusBar: 0, sidebar: Sidebar.width,
                                                              inspector: 0, windowButtons: windowButtons))
    }

    private let bar = #"{ "type": "block", "content": "coral/topbar" }"#
    private let side = #"{ "type": "block", "content": "coral/sidebar" }"#
    private let canvas = #"{ "type": "block", "content": "coral/canvas" }"#

    /// The window with `node` as the last child of a column under the bar and the canvas.
    private func with(_ node: String) -> String {
        #"{ "type": "column", "children": [ \#(bar), { "type": "row", "children": [ \#(side), \#(canvas) ] }, \#(node) ] }"#
    }

    // MARK: Reading and writing

    func testEveryKeyIsReadAsHerdrSaysIt() throws {
        let layout = try layout(##"""
            { "id": "root", "type": "column", "background": "chrome", "children": [
              { "type": "block", "content": "coral/topbar" },
              { "id": "body", "type": "row", "padding": [10, 12], "gap": 6,
                "background": { "gradient": ["#192344", "#080e20"], "angle": 90 }, "children": [
                { "id": "side", "type": "column", "padding": 0, "radius": 14, "shadow": "sm",
                  "border": { "width": 1, "color": "#FFFFFF1F" }, "children": [ { "type": "block", "content": "coral/sidebar" } ] },
                { "id": "main", "type": "block", "content": "coral/canvas",
                  "background": { "image": "backgrounds/sky.jpg", "fit": "contain" } },
                { "id": "wall", "type": "block", "size": { "px": 200 }, "content": { "mod": "crew-board" },
                  "background": { "image": "parts/crew-board/assets/wall.png" }, "border": { "color": "accent" } } ] } ] }
            """##)
        let rows = layout.root.children
        XCTAssertEqual(layout.root.paint.background, .color(.named("chrome")))
        let body = rows[1]
        XCTAssertEqual(body.padding, LayoutPadding(vertical: 10, horizontal: 12))
        XCTAssertEqual(body.gap, 6)
        XCTAssertEqual(body.paint.background, .gradient([.raw(red: 0x19, green: 0x23, blue: 0x44, alpha: 255), .raw(red: 0x08, green: 0x0e, blue: 0x20, alpha: 255)],
                                                        angle: 90))
        let side = body.children[0]
        XCTAssertEqual(side.padding, LayoutPadding(vertical: 0, horizontal: 0))
        XCTAssertEqual(side.paint.radius, 14)
        XCTAssertEqual(side.paint.shadow, .sm)
        XCTAssertEqual(side.paint.border, .init(width: 1, color: .raw(red: 255, green: 255, blue: 255, alpha: 0x1f)))
        XCTAssertEqual(body.children[1].paint.background?.picture, LayoutPicture(path: "backgrounds/sky.jpg", fit: .contain))
        XCTAssertEqual(body.children[2].paint.background?.picture?.source, .view(part: "crew-board", file: "wall.png"))
        // A border that says only its color is one point wide; a picture fills its node unless it says otherwise.
        XCTAssertEqual(body.children[2].paint.border, .init(width: 1, color: .named("accent")))
        XCTAssertEqual(body.children[2].paint.background?.picture?.fit, .cover)
        XCTAssertEqual(layout.root.pictures.count, 2)
        XCTAssertEqual(layout.root.backgroundFiles, ["sky.jpg"])
        // Neither kind of window that only a list means: the tree is drawn from its frames.
        XCTAssertFalse(layout.isLists)
    }

    /// "Move to" and "Remove from window" write the file from what was read: a look must come back as it was said.
    func testALayoutIsWrittenBackWithItsPaint() throws {
        let layout = try layout(##"""
            { "id": "root", "type": "column", "background": "#12141cF0", "children": [
              { "type": "block", "content": "coral/topbar" },
              { "id": "body", "type": "row", "padding": [10, 12], "gap": 0, "radius": 8.5,
                "background": { "gradient": ["chrome", "#080e20", "surface"], "angle": 165 }, "children": [
                { "type": "block", "content": "coral/sidebar", "padding": 4, "shadow": "lg" },
                { "type": "block", "content": "coral/canvas", "border": { "width": 2, "color": "hairline" },
                  "background": { "image": "backgrounds/sky.jpg", "fit": "contain" } } ] } ] }
            """##)
        XCTAssertEqual(try CoralLayout.load(Data(layout.fileText.utf8)), layout, layout.fileText)
        XCTAssertEqual(try CoralLayout.load(try JSONEncoder().encode(layout)), layout)
        XCTAssertTrue(layout.fileText.contains(#""padding": [10,12], "gap": 0"#), layout.fileText)
        XCTAssertTrue(layout.fileText.contains(##""background": "#12141cf0""##), layout.fileText)
        XCTAssertTrue(layout.fileText.contains(#""radius": 8.5"#), layout.fileText)
        XCTAssertTrue(layout.fileText.contains(#""shadow": "lg""#), layout.fileText)
        // A file with none of it is written as it always was.
        let plain = try self.layout(with(#"{ "type": "block", "content": "coral/statusbar" }"#))
        for key in LayoutPaint.keys + ["padding", "gap"] { XCTAssertFalse(plain.fileText.contains("\"\(key)\""), key) }
    }

    func testAWrongValueIsRefusedInWords() {
        func node(_ keys: String) -> String { why(with(#"{ "type": "block", "content": "coral/statusbar", \#(keys) }"#)) }
        let unread = "not a layout this Coral reads: "
        XCTAssertEqual(node(#""background": "mauve""#), unread + "\"mauve\" is not a color: \(LayoutColor.names.joined(separator: ", ")), or \"#rrggbb\"")
        XCTAssertEqual(node(#""background": 7"#),
                       unread + "background is a color, { \"gradient\": [\"#2a6cbd\", \"#0b2a57\"], \"angle\": 165 } or { \"image\": \"backgrounds/sky.jpg\", \"fit\": \"cover\" }")
        // herdr's own names for what Coral calls something else are answered with Coral's.
        XCTAssertEqual(node(#""background": "background""#), unread + "\"background\" is not a color here: Coral's cards are \"surface\"")
        XCTAssertEqual(node(#""border": { "color": "border" }"#), unread + "\"border\" is not a color here: Coral's line is \"hairline\"")
        // The mark of what runs on production is the trust layer's own.
        XCTAssertTrue(node(#""background": "production""#).hasPrefix(unread + "\"production\" is not a color"))
        XCTAssertFalse(LayoutColor.names.contains("production"))
        XCTAssertEqual(node(##""background": { "gradient": ["#000000"] }"##), unread + "gradient is 2 to 8 colors")
        XCTAssertEqual(node(##""background": { "gradient": ["#000000", "#ffffff"], "angel": 3 }"##),
                       unread + "\"angel\" is not something a gradient says: gradient, angle")
        XCTAssertEqual(node(##""background": { "gradient": ["#000000", "#ffffff"], "angle": "down" }"##),
                       unread + "angle is a number of degrees: 180 runs from the top down")
        XCTAssertEqual(node(#""background": { "image": "backgrounds/sky.jpg", "fit": "stretch" }"#), unread + "fit is \"cover\" or \"contain\"")
        XCTAssertEqual(node(#""border": 1"#), unread + "border is { \"width\": 1, \"color\": \"hairline\" }")
        XCTAssertEqual(node(#""border": { "width": 65 }"#), unread + "a border's width is a number of points, 0 to 64")
        XCTAssertEqual(node(#""border": { "width": 1, "style": "dashed" }"#), unread + "\"style\" is not something a border says: width, color")
        XCTAssertEqual(node(#""radius": -1"#), unread + "radius is a number of points, 0 to 10000")
        XCTAssertEqual(node(#""radius": "round""#), unread + "radius is a number of points, 0 to 10000")
        XCTAssertEqual(node(#""shadow": "xl""#), unread + "shadow is \"sm\", \"md\" or \"lg\"")
        XCTAssertEqual(node(#""padding": [1, 2, 3]"#), unread + "padding is a number of points, or [vertical, horizontal]")
        XCTAssertEqual(node(#""padding": 10001"#), unread + "padding is a number of points, 0 to 10000")
        XCTAssertEqual(node(#""padding": [4, -1]"#), unread + "padding is a number of points, 0 to 10000")
        XCTAssertEqual(node(#""gap": "8""#), unread + "gap is a number of points, 0 to 10000")
        // The room between children is a row's or a column's to say.
        XCTAssertEqual(node(#""gap": 8"#), "a block: only a row or a column has gap: it is the room between children")
        // What herdr says on a node that this Coral still doesn't draw keeps its own words.
        XCTAssertEqual(node(#""preview": "layouts/a.svg""#), unread + "\"preview\" is not drawn by this Coral yet")
        for key in LayoutPaint.keys + ["padding", "gap"] { XCTAssertFalse(LayoutNode.notYet.contains(key), key) }
    }

    func testAColorIsANameOrSixOrEightHexDigits() {
        XCTAssertEqual(LayoutColor("#2a6cBD"), .raw(red: 0x2a, green: 0x6c, blue: 0xbd, alpha: 255))
        XCTAssertEqual(LayoutColor("#2a6cbd80")?.text, "#2a6cbd80")
        XCTAssertEqual(LayoutColor("#2A6CBDFF")?.text, "#2a6cbd")
        XCTAssertEqual(LayoutColor("chrome"), .named("chrome"))
        for name in LayoutColor.names { XCTAssertEqual(LayoutColor(name)?.text, name) }
        // An integer parser takes a sign, a space and letters of other alphabets: every digit is looked at.
        for wrong in ["#+a6cbd", "#-a6cbd", "# a6cbd", "#2a6cb", "#2a6cbd8", "2a6cbd", "#2a6cbg", "#２a6cbd", "", "#", "Chrome", "#2a6cbd80ff"] {
            XCTAssertNil(LayoutColor(wrong), wrong)
        }
        // Every name is a color the window can draw.
        for name in LayoutColor.names where name != "chrome" { XCTAssertNotNil(PartColor.token(name, as: .fill), name) }
    }

    // MARK: Pictures

    /// A picture is named, never pointed at: one plain name in one of two folders.
    func testAPictureIsAFileOfBackgroundsOrOfAViewsAssets() {
        XCTAssertEqual(LayoutPicture(path: "backgrounds/sky.jpg")?.source, .backgrounds("sky.jpg"))
        XCTAssertEqual(LayoutPicture(path: "parts/crew-board/assets/wall_2.PNG")?.source, .view(part: "crew-board", file: "wall_2.PNG"))
        for path in ["backgrounds/sky.jpg", "mods/crew-board/assets/wall.png"] { XCTAssertEqual(LayoutPicture(path: path)?.path, path) }
        // M1: a mod's picture from before reads the same, and is written as the mod's.
        XCTAssertEqual(LayoutPicture(path: "parts/crew-board/assets/wall.png")?.path, "mods/crew-board/assets/wall.png")
        let wrong = [
            "sky.jpg", "/etc/passwd", "~/Pictures/sky.jpg", "backgrounds/../layout.json", "backgrounds/../../keys.json", "backgrounds/./sky.jpg",
            "backgrounds//sky.jpg", "backgrounds/sub/sky.jpg", "backgrounds/.hidden.png", "backgrounds/", "backgrounds", "backgrounds/sky.jpg/",
            "backgrounds/sky jpg", "backgrounds/sky\u{0}.jpg", "backgrounds/s\u{202E}gnp.exe", "backgrounds/" + String(repeating: "a", count: 65),
            "Backgrounds/sky.jpg", "parts/crew-board/wall.png", "parts/crew-board/assets/../main.js", "parts/../assets/wall.png",
            "parts/Crew/assets/wall.png", "parts/crew-board/assets/sub/wall.png", "parts/crew-board/sample/wall.png", "layouts/sky.jpg",
            "mods/crew/art/wall.png", "file:///tmp/sky.jpg", "https://example.com/sky.jpg", "",
        ]
        for path in wrong { XCTAssertNil(LayoutPicture(path: path), path) }
        let unread = "not a layout this Coral reads: "
        let place = "image is a picture in backgrounds/ or in a mod's assets, as \"backgrounds/sky.jpg\" or \"mods/<mod>/assets/wall.png\""
        func node(_ image: String) -> String { why(with(#"{ "type": "block", "content": "coral/statusbar", "background": { "image": \#(image) } }"#)) }
        XCTAssertEqual(node(#""../../keys.json""#), unread + place)
        XCTAssertEqual(node("3"), unread + place)
        // herdr keeps a mod's pictures beside its code.
        XCTAssertEqual(node(#""mods/crew/art/rooftop.png""#), unread + place + " (a mod's pictures are in its \"assets/\")")
    }

    func testALayoutNamesFourPicturesAtMost() throws {
        func blocks(_ count: Int) -> String {
            (1...count).map { #"{ "type": "block", "content": { "mod": "wall" }, "background": { "image": "backgrounds/\#($0).png" } }"# }
                .joined(separator: ", ")
        }
        XCTAssertNoThrow(try layout(with(#"{ "type": "row", "children": [ \#(blocks(4)) ] }"#)))
        XCTAssertEqual(why(with(#"{ "type": "row", "children": [ \#(blocks(5)) ] }"#)), "root: a layout paints with 4 pictures at most")
        // The same picture in many places is one picture.
        let same = (1...6).map { _ in #"{ "type": "block", "content": { "mod": "wall" }, "background": { "image": "backgrounds/1.png" } }"# }
        XCTAssertNoThrow(try layout(with(#"{ "type": "row", "children": [ \#(same.joined(separator: ", ")) ] }"#)))
    }

    private func png(width: Int, height: Int) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.1, green: 0.2, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    /// The bytes are a stranger's and are decoded in the app: a PNG or a JPEG by what the data says, one frame, its
    /// size read before a pixel is, drawn from a bounded copy.
    func testABackgroundIsDecodedOnlyWhenItIsPlainlyAPicture() throws {
        let small = try png(width: 40, height: 20)
        let image = try XCTUnwrap(PartPictures.background(small))
        XCTAssertEqual([image.width, image.height], [40, 20])
        // A photo larger than a window is drawn from a copy no longer than the limit.
        let wide = try XCTUnwrap(PartPictures.background(try png(width: 4000, height: 50)))
        XCTAssertLessThanOrEqual(max(wide.width, wide.height), PartPictures.backgroundSide)
        // Past four times the limit nothing is decoded at all.
        XCTAssertNil(PartPictures.background(try png(width: PartPictures.backgroundSide * 4 + 1, height: 1)))
        // Nor of one whose header says more pixels than a large photo has, whatever its sides: a PNG is decoded whole.
        XCTAssertNil(PartPictures.background(try png(width: 8_000, height: 5_001)))
        XCTAssertGreaterThan(8_000 * 5_001, PartPictures.backgroundPixels)
        XCTAssertNil(PartPictures.background(Data("not a picture".utf8)))
        XCTAssertNil(PartPictures.background(Data()))
        // Another kind of picture, whatever its name would say: a GIF and a TIFF.
        let rep = NSBitmapImageRep(cgImage: image)
        XCTAssertNil(PartPictures.background(try XCTUnwrap(rep.representation(using: .gif, properties: [:]))))
        XCTAssertNil(PartPictures.background(try XCTUnwrap(rep.representation(using: .tiff, properties: [:]))))
        XCTAssertNotNil(PartPictures.background(try XCTUnwrap(rep.representation(using: .jpeg, properties: [:]))))
        // Sixteen bits a color takes twice the memory to decode and to keep: 8 or none.
        let deep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 12, pixelsHigh: 12, bitsPerSample: 16, samplesPerPixel: 4, hasAlpha: true,
                                                  isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        XCTAssertNil(PartPictures.background(try XCTUnwrap(deep.representation(using: .png, properties: [:]))))
        // An SVG is text that draws: never.
        XCTAssertNil(PartPictures.background(Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"/>"#.utf8)))
    }

    /// Read as a layout's own file is: a plain file of this user's with one name, never through a link.
    func testABackgroundFileIsReadOnlyAsAPlainFileOfTheFolder() throws {
        // With no folder there is nothing, and Coral makes none.
        XCTAssertNil(PartFiles.background("sky.png", in: folder))
        let backgrounds = folder.url.appendingPathComponent("backgrounds", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backgrounds.path))
        try FileManager.default.createDirectory(at: backgrounds, withIntermediateDirectories: true)
        let data = try png(width: 8, height: 8)
        try data.write(to: backgrounds.appendingPathComponent("sky.png"))
        XCTAssertEqual(PartFiles.background("sky.png", in: folder), data)
        let stamp = try XCTUnwrap(PartFiles.backgroundStamp("sky.png", in: folder))
        XCTAssertEqual(stamp.size, Int64(data.count))
        XCTAssertNil(PartFiles.background("missing.png", in: folder))
        XCTAssertNil(PartFiles.backgroundStamp("missing.png", in: folder))
        // A name that is a path is no name.
        let secret = folder.url.appendingPathComponent("keys.json")
        try Data("{}".utf8).write(to: secret)
        for name in ["../keys.json", "./sky.png", "sub/sky.png", "", ".", ".."] {
            XCTAssertNil(PartFiles.background(name, in: folder), name)
            XCTAssertNil(PartFiles.backgroundStamp(name, in: folder), name)
        }
        // A link is never followed, to a file here or anywhere; nor is a second name for a file.
        try FileManager.default.createSymbolicLink(at: backgrounds.appendingPathComponent("link.png"), withDestinationURL: secret)
        XCTAssertNil(PartFiles.background("link.png", in: folder))
        try FileManager.default.linkItem(at: secret, to: backgrounds.appendingPathComponent("hard.png"))
        XCTAssertNil(PartFiles.background("hard.png", in: folder))
        // A folder under the name, and a file past the limit.
        try FileManager.default.createDirectory(at: backgrounds.appendingPathComponent("dir.png"), withIntermediateDirectories: true)
        XCTAssertNil(PartFiles.background("dir.png", in: folder))
        try Data(count: PartFiles.backgroundBytes + 1).write(to: backgrounds.appendingPathComponent("huge.png"))
        XCTAssertNil(PartFiles.background("huge.png", in: folder))
        // `backgrounds` itself as a link to somewhere else: nothing under it is read.
        let elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try data.write(to: elsewhere.appendingPathComponent("sky.png"))
        try FileManager.default.removeItem(at: backgrounds)
        try FileManager.default.createSymbolicLink(at: backgrounds, withDestinationURL: elsewhere)
        XCTAssertNil(PartFiles.background("sky.png", in: folder))
        XCTAssertNil(PartFiles.backgroundStamp("sky.png", in: folder))
    }

    func testPicturesAreHeldWhileAWindowNamesThemAndLetGoAfter() async throws {
        let backgrounds = folder.url.appendingPathComponent("backgrounds", isDirectory: true)
        try FileManager.default.createDirectory(at: backgrounds, withIntermediateDirectories: true)
        try png(width: 8, height: 8).write(to: backgrounds.appendingPathComponent("sky.png"))
        try Data("no picture".utf8).write(to: backgrounds.appendingPathComponent("text.png"))
        let pictures = LayoutPictures()
        let one = NSObject(), two = NSObject()
        await pictures.hold(["sky.png", "text.png", "missing.png"], for: ObjectIdentifier(one), in: folder)
        XCTAssertEqual(Array(pictures.images.keys), ["sky.png"])
        XCTAssertEqual(pictures.images["sky.png"]?.width, 8)
        // The file saved again as another picture is read again; one that is the same is not.
        try png(width: 16, height: 8).write(to: backgrounds.appendingPathComponent("sky.png"))
        await pictures.hold(["sky.png"], for: ObjectIdentifier(two), in: folder)
        XCTAssertEqual(pictures.images["sky.png"]?.width, 16)
        // Held while either window names it.
        await pictures.hold([], for: ObjectIdentifier(one), in: folder)
        XCTAssertNotNil(pictures.images["sky.png"])
        pictures.release(ObjectIdentifier(two))
        XCTAssertTrue(pictures.images.isEmpty)
        // A file taken away is no longer drawn.
        await pictures.hold(["sky.png"], for: ObjectIdentifier(one), in: folder)
        XCTAssertNotNil(pictures.images["sky.png"])
        try FileManager.default.removeItem(at: backgrounds.appendingPathComponent("sky.png"))
        await pictures.hold(["sky.png"], for: ObjectIdentifier(one), in: folder)
        XCTAssertNil(pictures.images["sky.png"])
    }

    // MARK: Room

    /// A row or a column that says `gap` keeps exactly that between its children, beside the bar too; one that
    /// doesn't keeps Coral's own.
    func testGapIsTheRoomBetweenChildren() throws {
        let said = frames(try layout(#"{ "type": "column", "gap": 20, "children": [ \#(bar), { "type": "row", "gap": 30, "children": [ \#(side), \#(canvas) ] } ] }"#))
        let sidebar = try XCTUnwrap(said[.sidebar]), main = try XCTUnwrap(said[.canvas])
        XCTAssertEqual(sidebar.minY, TopBar.height + 20)
        XCTAssertEqual(main.minX - sidebar.maxX, 30)
        XCTAssertEqual(sidebar.minX, gap, "Coral's own air to the window's edge stays: no padding was said")
        XCTAssertEqual(main.maxX, size.width - gap)
        let none = frames(try layout(#"{ "type": "column", "children": [ \#(bar), { "type": "row", "gap": 0, "children": [ \#(side), \#(canvas) ] } ] }"#))
        XCTAssertEqual(try XCTUnwrap(none[.canvas]).minX, try XCTUnwrap(none[.sidebar]).maxX)
        XCTAssertEqual(try XCTUnwrap(none[.sidebar]).minY, TopBar.height, "the bar keeps none unless the column says one")
        let unsaid = frames(try layout(#"{ "type": "column", "children": [ \#(bar), { "type": "row", "children": [ \#(side), \#(canvas) ] } ] }"#))
        XCTAssertEqual(try XCTUnwrap(unsaid[.canvas]).minX - (try XCTUnwrap(unsaid[.sidebar])).maxX, gap)
    }

    /// A node that says `padding` keeps exactly that, and nothing under it keeps Coral's own air: a layout can run
    /// to the window's edge.
    func testPaddingIsExactlyTheRoom() throws {
        let padded = frames(try layout(#"{ "type": "column", "children": [ \#(bar), { "type": "row", "padding": [16, 24], "children": [ \#(side), \#(canvas) ] } ] }"#))
        XCTAssertEqual(padded[.sidebar], CGRect(x: 24, y: TopBar.height + 16, width: Sidebar.width, height: size.height - TopBar.height - 32))
        XCTAssertEqual(padded[.canvas], CGRect(x: 24 + Sidebar.width + gap, y: TopBar.height + 16,
                                               width: size.width - 48 - Sidebar.width - gap, height: size.height - TopBar.height - 32))
        let flush = frames(try layout(#"{ "type": "column", "children": [ \#(bar), { "type": "row", "padding": 0, "gap": 0, "children": [ \#(side), \#(canvas) ] } ] }"#))
        XCTAssertEqual(flush[.sidebar], CGRect(x: 0, y: TopBar.height, width: Sidebar.width, height: size.height - TopBar.height))
        XCTAssertEqual(flush[.canvas], CGRect(x: Sidebar.width, y: TopBar.height, width: size.width - Sidebar.width, height: size.height - TopBar.height))
        // A block's own padding is inside it: its paint fills the cell, what it holds sits inside.
        let block = frames(try layout(#"{ "type": "column", "children": [ \#(bar), { "type": "row", "children": [ \#(side), { "type": "block", "content": "coral/canvas", "padding": [6, 10], "background": "surface" } ] } ] }"#))
        let cell = try XCTUnwrap(block.paints.first).rect
        XCTAssertEqual(cell.maxX, size.width, "the cell reaches the window's edge: the padding is its air")
        XCTAssertEqual(cell.maxY, size.height)
        XCTAssertEqual(block[.canvas], cell.insetBy(dx: 10, dy: 6))
        // The rest of the window keeps Coral's own: only what is under the node that said it changes.
        XCTAssertEqual(try XCTUnwrap(block[.sidebar]).minX, gap)
        XCTAssertEqual(try XCTUnwrap(block[.sidebar]).maxY, size.height - gap)
    }

    /// A file with none of the new keys is solved to the point as it was before them.
    func testAFileThatSaysNoneOfItIsWhereItWas() throws {
        for order: [LayoutElement] in [[.sidebar, .canvas, .inspector], [.canvas, .sidebar], [.canvas]] {
            let measures = LayoutFrames.Measures(gap: gap, bar: TopBar.height, tabBar: TabStrip.height, statusBar: 28, sidebar: Sidebar.width,
                                                 inspector: WorkspaceView.inspectorWidth)
            let frames = LayoutFrames(.lists(order), size: size, measures: measures)
            let before = LayoutColumns(order, widths: [.sidebar: Sidebar.width, .inspector: WorkspaceView.inspectorWidth], size: size, gap: gap,
                                       top: TopBar.height + TabStrip.height + gap, bottom: 28 + gap)
            for column in order { XCTAssertEqual(frames[column], before[column]) }
            XCTAssertTrue(frames.paints.isEmpty)
        }
    }

    /// A border is inside the node's edge and takes its width of the room: nothing the node holds is under it.
    func testABorderTakesItsWidthOfTheRoom() throws {
        let frames = frames(try layout(#"{ "type": "column", "children": [ \#(bar), { "type": "row", "border": { "width": 3 }, "children": [ \#(side), { "type": "block", "content": "coral/canvas", "border": { "width": 2 } } ] } ] }"#))
        let row = try XCTUnwrap(frames.paints.first { $0.path == [1] }).rect
        XCTAssertEqual(row, CGRect(x: 0, y: TopBar.height, width: size.width, height: size.height - TopBar.height))
        // Coral's air stays inside the border: a border is no padding.
        XCTAssertEqual(try XCTUnwrap(frames[.sidebar]).minX, 3 + gap)
        let card = try XCTUnwrap(frames.paints.first { $0.path == [1, 1] }).rect
        XCTAssertEqual(card.maxX, size.width - 3 - gap)
        XCTAssertEqual(frames[.canvas], card.insetBy(dx: 2, dy: 2))
        // Nothing the row holds is under its line.
        for piece in [LayoutElement.sidebar, .canvas] { XCTAssertTrue(row.insetBy(dx: 3, dy: 3).contains(try XCTUnwrap(frames[piece]))) }
    }

    /// The bar, a strip, the sidebar and the inspector keep their own sizes inside their node's padding and border.
    func testCoralsOwnPiecesKeepTheirSizesInsideTheirPadding() throws {
        let frames = frames(try layout(#"{ "type": "row", "padding": 0, "children": [ { "type": "block", "content": "coral/sidebar", "padding": [50, 10], "border": { "width": 1 } }, { "type": "column", "children": [ { "type": "block", "content": "coral/topbar", "padding": [0, 20] }, \#(canvas) ] } ] }"#))
        XCTAssertEqual(try XCTUnwrap(frames[.sidebar]).width, Sidebar.width)
        XCTAssertEqual(try XCTUnwrap(frames[.sidebar]).minX, 11)
        XCTAssertEqual(try XCTUnwrap(frames[.sidebar]).minY, 51)
        XCTAssertEqual(try XCTUnwrap(frames[.topBar]).height, TopBar.height)
        XCTAssertEqual(try XCTUnwrap(frames[.topBar]).minY, 0)
        // A column of the sidebar and views' blocks is still as wide as the sidebar, around its own padding.
        let column = self.frames(try layout(#"{ "type": "row", "children": [ { "type": "column", "padding": 6, "children": [ \#(side), { "type": "block", "size": { "px": 120 }, "content": { "mod": "crew" } } ] }, { "type": "column", "children": [ \#(bar), \#(canvas) ] } ] }"#))
        XCTAssertEqual(try XCTUnwrap(column[.sidebar]).width, Sidebar.width)
        XCTAssertEqual(try XCTUnwrap(column.blocks.first).frame.width, Sidebar.width)
    }

    /// Where each node's paint goes: a row's, a column's and a stack's fill their cell, a block's its card.
    func testWhatIsPaintedAndWhere() throws {
        let layout = try layout(##"""
            { "id": "root", "type": "row", "background": "chrome", "children": [
              { "id": "side", "type": "column", "background": "#101820", "radius": 5000, "children": [
                { "type": "block", "content": "coral/sidebar" },
                { "id": "note", "type": "block", "size": { "px": 100 }, "content": { "mod": "notes" }, "background": "surface" },
                { "id": "gone", "type": "block", "hidden": true, "size": { "px": 100 }, "content": { "mod": "notes", "props": { "n": 2 } }, "background": "accent" } ] },
              { "type": "column", "children": [ { "type": "block", "content": "coral/topbar" },
                { "id": "main", "type": "block", "content": "coral/canvas", "shadow": "md" } ] } ] }
            """##)
        let frames = frames(layout)
        // A parent before its children, and nothing for a node that is hidden.
        XCTAssertEqual(frames.paints.map(\.path), [[], [0], [0, 1], [1, 1]])
        XCTAssertEqual(frames.paints[0].rect, CGRect(origin: .zero, size: size))
        let column = frames.paints[1]
        XCTAssertEqual(column.rect.minX, 0)
        XCTAssertEqual(column.rect.height, size.height)
        // A corner is as round as the box can be.
        XCTAssertEqual(column.radius, column.rect.width / 2)
        // A view's block that says no radius keeps the corners Coral's own cards have, and so does what it paints.
        let note = try XCTUnwrap(frames.blocks.first)
        XCTAssertEqual(frames.paints[2].rect, note.frame)
        XCTAssertEqual(frames.paints[2].radius, MainPane.radius)
        XCTAssertEqual(note.radius, MainPane.radius)
        XCTAssertEqual(LayoutFrames.Measures(gap: 0, bar: 0, tabBar: 0, statusBar: 0, sidebar: 0, inspector: 0).corner, YoursBlock.radius)
        // One of Coral's own as a block: square unless the file says.
        XCTAssertEqual(frames.paints[3].rect, frames[.canvas])
        XCTAssertEqual(frames.paints[3].radius, 0)
        // No paint is under the window's top-left card by accident: the sidebar still leaves the window buttons their room.
        XCTAssertEqual(try XCTUnwrap(frames[.sidebar]).minY, TopBar.height)
    }

    func testAViewsBlockIsCutToItsNodesCorners() throws {
        func block(_ keys: String) throws -> LayoutFrames.Block {
            let layout = try layout(with(#"{ "type": "block", "size": { "px": 120 }, "content": { "mod": "notes" }\#(keys) }"#))
            return try XCTUnwrap(frames(layout).blocks.first)
        }
        XCTAssertEqual(try block("").radius, 12)
        XCTAssertEqual(try block(#", "radius": 0"#).radius, 0)
        XCTAssertEqual(try block(#", "radius": 20"#).radius, 20)
        // Less what its own padding and border keep; never under none.
        XCTAssertEqual(try block(#", "radius": 20, "padding": 6, "border": { "width": 2 }"#).radius, 12)
        XCTAssertEqual(try block(#", "radius": 4, "padding": 6"#).radius, 0)
        XCTAssertEqual(try block(#", "radius": 5000"#).radius, 60)
        // Room above and below only: the view starts where the box's sides are straight or nearly, so by the larger.
        XCTAssertEqual(try block(#", "padding": [16, 0]"#).radius, 0)
        XCTAssertEqual(try block(#", "padding": [5, 0]"#).radius, 7)
        XCTAssertEqual(try block(#", "padding": [0, 16]"#).radius, 0)
    }

    // MARK: What the window can show

    /// Padding and gap are room as a size is: what they leave is held to every rule a file is.
    func testRoomTakenByPaddingAndGapIsHeldToTheRoomRules() throws {
        func problem(_ root: String) throws -> String? { LayoutRoom.problem(try layout(root)) }
        let tree = { (keys: String) in #"{ "type": "column", "children": [ \#(self.bar), { "type": "row"\#(keys), "children": [ \#(self.side), \#(self.canvas) ] } ] }"# }
        XCTAssertNil(try problem(tree("")))
        XCTAssertNil(try problem(tree(#", "padding": 8, "gap": 8"#)))
        XCTAssertNil(try problem(tree(#", "padding": 0, "gap": 0"#)))
        // A padding of 5,000 is a size of 5,000 by another name.
        XCTAssertEqual(try problem(tree(#", "padding": 5000"#)), "in the smallest window (1000 × 600) coral/sidebar gets 252 × 0 points and needs 200 × 240")
        XCTAssertEqual(try problem(tree(#", "gap": 5000"#)), "in the smallest window (1000 × 600) coral/canvas gets 0 × 548 points and needs 320 × 240")
        XCTAssertEqual(try problem(tree(#", "border": { "width": 64 }, "padding": [200, 0]"#)),
                       "in the smallest window (1000 × 600) coral/sidebar gets 252 × 28 points and needs 200 × 240")
        // On a block of Coral's own, too.
        XCTAssertNotNil(try problem(#"{ "type": "column", "children": [ \#(bar), { "type": "row", "children": [ \#(side), { "type": "block", "content": "coral/canvas", "padding": 4000 } ] } ] }"#))
        // The bar pushed down by a padding is not at the window's top.
        XCTAssertEqual(try problem(#"{ "type": "column", "padding": 8, "children": [ \#(bar), { "type": "row", "children": [ \#(side), \#(canvas) ] } ] }"#),
                       "coral/topbar is not at the window's top: this Coral draws it only there yet")
        // A view's block squeezed to nothing by its own padding.
        XCTAssertEqual(try problem(with(#"{ "type": "block", "size": { "px": 40 }, "padding": 30, "content": { "mod": "notes" } }"#)),
                       "in the smallest window (1000 × 600) the mod \"notes\" gets no room")
    }

    /// A card of Coral's leaves the window buttons their room by itself. A node that says its own padding took that
    /// over: it leaves it too, or the file is refused.
    /// Any card along the window's top that starts before the buttons' room ends leaves it, not only the one in
    /// the corner: a narrow block, or the sidebar folded to its rail, may be all that is before it.
    func testACardBesideANarrowOneStillLeavesTheWindowButtonsTheirRoom() throws {
        let layout = try layout(#"{ "type": "row", "children": [ { "type": "block", "size": { "px": 48 }, "content": { "mod": "brand" } }, \#(side), { "type": "column", "children": [ \#(bar), \#(canvas) ] } ] }"#)
        XCTAssertNil(LayoutRoom.problem(layout))
        let frames = frames(layout)
        let sidebar = try XCTUnwrap(frames[.sidebar])
        XCTAssertEqual(sidebar.minX, gap + 48 + gap)
        XCTAssertLessThan(sidebar.minX, TopBar.lightsWidth)
        XCTAssertEqual(sidebar.minY, TopBar.height)
        XCTAssertEqual(LayoutFrames.Measures(gap: 0, bar: 0, tabBar: 0, statusBar: 0, sidebar: 0, inspector: 0).buttons, TopBar.lightsWidth)
        // In full screen there are none, and past their room a card starts at the top as it did.
        XCTAssertEqual(try XCTUnwrap(self.frames(layout, windowButtons: false)[.sidebar]).minY, gap)
        let wide = try self.layout(#"{ "type": "row", "children": [ { "type": "block", "size": { "px": 120 }, "content": { "mod": "brand" } }, \#(side), { "type": "column", "children": [ \#(bar), \#(canvas) ] } ] }"#)
        XCTAssertEqual(try XCTUnwrap(self.frames(wide)[.sidebar]).minY, gap)
        // The sidebar folded to its rail is as wide as their room: what is beside it starts clear of them.
        let folded = try self.layout(#"{ "type": "row", "children": [ \#(side), \#(canvas), { "type": "column", "size": { "px": 500 }, "children": [ \#(bar) ] } ] }"#)
        let rail = LayoutFrames(folded.root, size: size, measures: .init(gap: gap, bar: TopBar.height, tabBar: 0, statusBar: 0, sidebar: AgentRail.width, inspector: 0))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(rail[.canvas]).minX, TopBar.lightsWidth)
        XCTAssertEqual(try XCTUnwrap(rail[.canvas]).minY, gap)
    }

    func testOneOfCoralsOwnUnderTheWindowButtonsIsRefused() throws {
        func problem(_ root: String) throws -> String? { LayoutRoom.problem(try layout(root)) }
        let work = #"{ "type": "column", "children": [ \#(bar), \#(canvas) ] }"#
        XCTAssertNil(try problem(#"{ "type": "row", "children": [ \#(side), \#(work) ] }"#))
        XCTAssertEqual(try problem(#"{ "type": "row", "padding": 0, "children": [ \#(side), \#(work) ] }"#),
                       "coral/sidebar is under the window buttons: leave them 84 × 44 points in the window's top-left corner")
        // Left by the block's own padding, or by a view's block over it.
        XCTAssertNil(try problem(#"{ "type": "row", "padding": 0, "children": [ { "type": "block", "content": "coral/sidebar", "padding": [44, 0] }, \#(work) ] }"#))
        XCTAssertNil(try problem(#"{ "type": "row", "padding": 0, "children": [ { "type": "column", "gap": 0, "children": [ { "type": "block", "size": { "px": 46 }, "content": { "mod": "brand" } }, \#(side) ] }, \#(work) ] }"#))
    }

    /// A layout that draws its own bar (L5): Coral's bar's items as blocks of their own, and no `topbar` lists.
    private func barless(_ root: String) throws -> CoralLayout {
        try CoralLayout.load(Data("""
            { "name": "x", "api": 2, "root": \(root), "sidebar": ["coral/tabs", "coral/projects"] }
            """.utf8))
    }

    private let pieces = #"""
        { "type": "row", "size": { "px": 32 }, "gap": 6, "resizable": false, "children": [
          { "type": "block", "content": "coral/tab-strip" },
          { "type": "block", "size": { "px": 36 }, "content": "coral/search" },
          { "type": "block", "size": { "px": 56 }, "content": "coral/needs-you" } ] }
        """#

    /// A view of the person's draws clear of the window buttons wherever its block lies, padding or not (G2's Agent
    /// board: a root padded 8 put the board's title under them). A tall block starts under their row, one in their
    /// row starts after them, and its box (what it paints) stays where the padding put it.
    func testAViewUnderAPaddingDrawsClearOfTheWindowButtons() throws {
        // The Agent board as the gallery run made it, but for its sidebar.
        let board = try barless(#"""
            { "type": "column", "background": "chrome", "padding": 8, "gap": 8, "children": [
              { "id": "main", "type": "row", "gap": 8, "children": [
                { "id": "board", "type": "block", "size": { "weight": 1 }, "min": 220, "background": "canvas", "content": { "mod": "agent-board" } },
                \#(side), { "type": "block", "size": { "px": 326 }, "content": "coral/canvas" } ] },
              { "type": "row", "size": { "px": 32 }, "gap": 6, "resizable": false, "children": [
                { "type": "block", "content": "coral/tab-strip" },
                { "type": "block", "size": { "px": 36 }, "content": "coral/search" },
                { "type": "block", "size": { "px": 56 }, "content": "coral/needs-you" } ] } ] }
            """#)
        XCTAssertNil(LayoutRoom.problem(board))
        let block = try XCTUnwrap(frames(board).blocks.first)
        XCTAssertEqual(block.frame.minX, 8)
        XCTAssertEqual(block.frame.minY, TopBar.height)
        XCTAssertEqual(block.radius, 0)
        // Its paint stays the padding's: the box runs to the window's top, under the buttons.
        let paint = try XCTUnwrap(frames(board).paints.first { $0.path == [0, 0] })
        XCTAssertEqual(paint.rect.minY, 8)
        // In full screen there are none, and it starts where the padding says.
        XCTAssertEqual(try XCTUnwrap(frames(board, windowButtons: false).blocks.first).frame.minY, 8)

        // A short block in their row keeps its height and starts after them.
        let work = #"{ "type": "column", "children": [ \#(bar), \#(canvas) ] }"#
        let brand = try layout(#"{ "type": "row", "padding": 0, "children": [ { "type": "column", "gap": 0, "children": [ { "type": "block", "size": { "px": 46 }, "content": { "mod": "brand" } }, \#(side) ] }, \#(work) ] }"#)
        XCTAssertNil(LayoutRoom.problem(brand))
        let short = try XCTUnwrap(frames(brand).blocks.first).frame
        XCTAssertEqual(short.minX, TopBar.lightsWidth)
        XCTAssertEqual(short.minY, 0)
        XCTAssertEqual(short.height, 46)
        // A block's own padding counts the same as its parent's.
        let own = try layout(#"{ "type": "row", "children": [ { "type": "block", "size": { "px": 120 }, "padding": 4, "content": { "mod": "notes" } }, \#(side), \#(work) ] }"#)
        XCTAssertNil(LayoutRoom.problem(own))
        XCTAssertEqual(try XCTUnwrap(frames(own).blocks.first).frame.minY, TopBar.height)
        // Coral's own card in the corner already left the room, and the view is drawn just where it was.
        let card = try layout(#"{ "type": "row", "children": [ { "type": "block", "size": { "px": 120 }, "content": { "mod": "notes" } }, \#(side), \#(work) ] }"#)
        XCTAssertEqual(try XCTUnwrap(frames(card).blocks.first).frame, CGRect(x: gap, y: TopBar.height, width: 120, height: size.height - TopBar.height - gap))
    }

    /// A view's block with no room clear of the window buttons stays where it was, under them, as before G2: a layout
    /// that loaded then still loads.
    func testAViewWithNoRoomClearOfTheWindowButtonsStaysWhereItWas() throws {
        // A 60 × 30 brand in the corner, a title beside it, and the window under them.
        let corner = try barless(#"""
            { "type": "column", "padding": 0, "gap": 0, "children": [
              { "type": "row", "size": { "px": 30 }, "gap": 0, "children": [
                { "type": "block", "size": { "px": 60 }, "content": { "mod": "brand" } },
                { "type": "block", "content": { "mod": "title" } } ] },
              { "type": "row", "children": [ { "type": "block", "size": { "px": 100 }, "content": { "mod": "rail" } }, \#(side), \#(canvas) ] },
              \#(pieces) ] }
            """#)
        XCTAssertNil(LayoutRoom.problem(corner))
        XCTAssertEqual(try XCTUnwrap(frames(corner).blocks.first { $0.path == [0, 0] }).frame, CGRect(x: 0, y: 0, width: 60, height: 30))
        // The title beside it starts after them, in their row.
        let title = try XCTUnwrap(frames(corner).blocks.first { $0.path == [0, 1] }).frame
        XCTAssertEqual(title.minX, TopBar.lightsWidth)
        XCTAssertEqual(title.height, 30)
    }

    /// A view keeps its size where its parent has room beside the window buttons (herdr's brand block in the corner
    /// loads as it did), and is never cut to a sliver: under the least it stays where it was.
    func testAViewInTheCornerMovesBesideTheWindowButtonsKeepingItsSize() throws {
        func corner(_ width: Int, _ height: Int, beside: String = "") throws -> CoralLayout {
            try barless(#"""
                { "type": "column", "padding": 0, "gap": 0, "children": [
                  { "type": "row", "size": { "px": \#(height) }, "gap": 0, "children": [
                    { "type": "block", "size": { "px": \#(width) }, "background": "canvas", "content": { "mod": "brand" } }\#(beside) ] },
                  { "type": "row", "children": [ { "type": "block", "size": { "px": 100 }, "content": { "mod": "rail" } }, \#(side), \#(canvas) ] },
                  \#(pieces) ] }
                """#)
        }
        for (width, height) in [(60, 30), (90, 44)] {
            let layout = try corner(width, height)
            XCTAssertNil(LayoutRoom.problem(layout), "\(width) × \(height)")
            let solved = frames(layout)
            let brand = try XCTUnwrap(solved.blocks.first { $0.path == [0, 0] })
            XCTAssertEqual(brand.frame, CGRect(x: TopBar.lightsWidth, y: 0, width: CGFloat(width), height: CGFloat(height)))
            // Its paint moves with it.
            XCTAssertEqual(try XCTUnwrap(solved.paints.first { $0.path == [0, 0] }).rect, brand.frame)
        }
        // A view beside it takes that room: 90 wide, cut beside the buttons would be 6 wide, under the least.
        let crowded = try corner(90, 44, beside: #", { "type": "block", "content": { "mod": "title" } }"#)
        XCTAssertNil(LayoutRoom.problem(crowded))
        XCTAssertEqual(try XCTUnwrap(frames(crowded).blocks.first { $0.path == [0, 0] }).frame, CGRect(x: 0, y: 0, width: 90, height: 44))
    }

    /// A mod floating over a padded root is placed clear of the window buttons, as a view's block is.
    func testAFloatOverAPaddedRootStaysClearOfTheWindowButtons() throws {
        let layout = try barless(#"""
            { "type": "column", "padding": 8, "gap": 8,
              "floating": [ { "id": "note", "content": { "mod": "note" }, "edge": "top", "align": "start", "peek": 44 } ],
              "children": [ { "type": "row", "children": [ { "type": "block", "size": { "px": 100 }, "content": { "mod": "rail" } }, \#(side), \#(canvas) ] },
                \#(pieces) ] }
            """#)
        XCTAssertNil(LayoutRoom.problem(layout))
        let buttons = CGRect(x: 0, y: 0, width: TopBar.lightsWidth, height: TopBar.height)
        let room = try XCTUnwrap(frames(layout).floats.first).room
        XCTAssertFalse(room.intersects(buttons), "\(room)")
    }

    // MARK: Coral's own words stay read

    private typealias Shade = LayoutContrast.Shade

    private func shade(_ hex: UInt32, alpha: Double = 1) -> Shade {
        let rgb = RGB(hex: hex)
        return Shade(red: rgb.r, green: rgb.g, blue: rgb.b, alpha: alpha)
    }

    // Coral's own, Dark and Light (`Theme`): the window, its words, its quieter words, its faint words in the set
    // drawn over paint, and the count of what needs the person.
    private typealias Own = (chrome: Shade, words: Shade, quiet: Shade, faint: Shade, needs: Shade)
    private var dark: Own { (shade(0x0E0E10), shade(0xEDEDEF), shade(0xA1A1AA), shade(0x8A8A93), shade(0xFFB224)) }
    private var light: Own { (shade(0xF1F0ED), shade(0x1D1D20), shade(0x6E6D75), shade(0x86848C), shade(0xB45309)) }

    private func words(_ own: Own) -> [LayoutContrast.Words] {
        [.init(shade: own.words, least: LayoutContrast.wordsLeast), .init(shade: own.quiet, least: LayoutContrast.quietLeast),
         .init(shade: own.faint, least: LayoutContrast.quietLeast), .init(shade: own.needs, least: LayoutContrast.quietLeast)]
    }

    func testTheMeasureIsWCAGs() {
        XCTAssertEqual(LayoutContrast.luminance(.lightest), 1, accuracy: 1e-9)
        XCTAssertEqual(LayoutContrast.luminance(.darkest), 0, accuracy: 1e-9)
        XCTAssertEqual(LayoutContrast.ratio(1, 0), 21, accuracy: 1e-9)
        XCTAssertEqual(LayoutContrast.ratio(0.2, 0.2), 1, accuracy: 1e-9)
        // #767676 on white is the well-known 4.54 to 1.
        XCTAssertEqual(LayoutContrast.ratio(LayoutContrast.luminance(shade(0x767676)), 1), 4.54, accuracy: 0.01)
    }

    private func plate(_ hull: LayoutContrast.Hull, _ own: Own) -> Double {
        LayoutContrast.plate(over: hull, chrome: own.chrome, words: words(own))
    }

    func testCoralsOwnColorGoesBackOnlyWhereItsWordsWouldNotBeRead() {
        // Coral's own window needs nothing, in either appearance.
        XCTAssertEqual(plate(.init(dark.chrome), dark), 0)
        XCTAssertEqual(plate(.init(light.chrome), light), 0)
        // A dark look under light words, a light one under dark words: nothing.
        XCTAssertEqual(plate(.init(shade(0x192344)), dark), 0)
        XCTAssertEqual(plate(.init(low: shade(0x080e20), high: shade(0x1b2550)), dark), 0)
        // A little lighter and the faint words (the search field's label, the bar's marks) need a little of it.
        XCTAssertEqual(plate(.init(low: shade(0x2f362c), high: shade(0x475042)), dark), 0.2, accuracy: 0.001)
        // A mid gray leaves the faint words at 1.5 to 1 with none: more than half goes back.
        XCTAssertGreaterThan(plate(.init(shade(0x808080)), dark), 0.5)
        XCTAssertGreaterThan(plate(.init(shade(0x808080)), light), 0.5)
        // A light tint in Light is read as it is.
        XCTAssertEqual(plate(.init(shade(0xE4E8F0)), light), 0)
        XCTAssertEqual(plate(.init(.lightest), light), 0)
        // The window painted the words' own color: nearly all of Coral's own goes back.
        XCTAssertGreaterThan(plate(.init(.lightest), dark), 0.6)
        XCTAssertLessThan(plate(.init(.lightest), dark), 1)
        XCTAssertGreaterThan(plate(.init(.darkest), light), 0.6)
        XCTAssertGreaterThan(plate(.init(dark.words), dark), 0.6)
        // A picture may show any color.
        XCTAssertGreaterThan(plate(.anything, dark), 0.6)
        XCTAssertGreaterThan(plate(.anything, light), 0.6)
        XCTAssertLessThan(plate(.anything, dark), 1)
    }

    /// Whatever is painted, with the plate under them the words keep their contrast: 4.5 and 3 to 1, or what Coral's
    /// own window gives where that is less.
    func testWithThePlateTheWordsAreAlwaysRead() {
        var generator = SystemRandomNumberGenerator()
        func random() -> Shade {
            Shade(red: Double.random(in: 0...1, using: &generator), green: Double.random(in: 0...1, using: &generator),
                  blue: Double.random(in: 0...1, using: &generator))
        }
        for own in [dark, light] {
            let chromeLight = LayoutContrast.luminance(own.chrome)
            let held = words(own).map {
                LayoutContrast.Words(shade: $0.shade, least: min($0.least, LayoutContrast.ratio(LayoutContrast.luminance($0.shade), chromeLight)))
            }
            for _ in 0..<400 {
                let hull = LayoutContrast.Hull(random()).with(.init(random()))
                let strength = plate(hull, own)
                var color = own.chrome
                color.alpha = strength
                XCTAssertTrue(LayoutContrast.reads(held, over: hull.under(color)), "\(hull) at \(strength)")
                // And every stronger one does too: the strength found is no lucky gap.
                for stronger in stride(from: strength, through: 1, by: 0.02) {
                    color.alpha = stronger
                    XCTAssertTrue(LayoutContrast.reads(held, over: hull.under(color)), "\(hull) at \(stronger)")
                }
            }
        }
    }

    func testWhatLiesBehindAPiece() {
        let piece = CGRect(x: 0, y: 0, width: 100, height: 40)
        let chrome = dark.chrome
        // Nothing painted behind it: the window is Coral's own there.
        XCTAssertNil(LayoutContrast.hull(behind: piece, of: [], over: chrome))
        XCTAssertNil(LayoutContrast.hull(behind: piece, of: [.init(rect: CGRect(x: 200, y: 0, width: 50, height: 50), radius: 0, shades: [.lightest])], over: chrome))
        // One color over all of it replaces what was there.
        let red = Shade(red: 1, green: 0, blue: 0)
        XCTAssertEqual(LayoutContrast.hull(behind: piece, of: [.init(rect: piece.insetBy(dx: -5, dy: -5), radius: 0, shades: [red])], over: chrome), .init(red))
        // Over part of it, or with round corners: what was there may still show.
        for behind in [LayoutContrast.Behind(rect: CGRect(x: 0, y: 0, width: 50, height: 40), radius: 0, shades: [red]),
                       .init(rect: piece.insetBy(dx: -5, dy: -5), radius: nil, shades: [red])] {
            XCTAssertEqual(LayoutContrast.hull(behind: piece, of: [behind], over: chrome), LayoutContrast.Hull(red).with(.init(chrome)))
        }
        // A round corner cuts into the box: a piece well inside it is all under the paint, one near its corner is not.
        let box = piece.insetBy(dx: -5, dy: -5)
        XCTAssertEqual(LayoutContrast.hull(behind: piece, of: [.init(rect: box, radius: 16, shades: [red])], over: chrome), .init(red))
        XCTAssertEqual(LayoutContrast.hull(behind: piece, of: [.init(rect: box, radius: 20, shades: [red])], over: chrome),
                       LayoutContrast.Hull(red).with(.init(chrome)))
        // A see-through color is mixed with what is under it; a gradient may show anything between its colors.
        let half = Shade(red: 1, green: 1, blue: 1, alpha: 0.5)
        let mixed = try? XCTUnwrap(LayoutContrast.hull(behind: piece, of: [.init(rect: piece, radius: 0, shades: [half])], over: .darkest))
        XCTAssertEqual(mixed?.low.red ?? 0, 0.5, accuracy: 1e-9)
        let gradient = LayoutContrast.hull(behind: piece, of: [.init(rect: piece, radius: 0, shades: [red, Shade(red: 0, green: 0, blue: 1)])], over: chrome)
        XCTAssertEqual(gradient, .init(low: Shade(red: 0, green: 0, blue: 0), high: Shade(red: 1, green: 0, blue: 1)))
        // A picture may show any color, and a later whole color hides it again.
        XCTAssertEqual(LayoutContrast.hull(behind: piece, of: [.init(rect: piece, radius: nil, shades: nil)], over: chrome), .anything)
        XCTAssertEqual(LayoutContrast.hull(behind: piece, of: [.init(rect: piece, radius: nil, shades: nil), .init(rect: piece, radius: 0, shades: [red])],
                                           over: chrome), .init(red))
    }

    /// The window's own pieces that draw their words on the window get Coral's color back where a layout's paint
    /// would leave them unread, and nothing where it wouldn't.
    func testThePlatesOfAPaintedWindow() throws {
        func plates(_ background: String, increased: Bool = false, own: Own? = nil) throws -> [LayoutPlate] {
            let own = own ?? dark
            let layout = try layout(#"{ "type": "row", "background": \#(background), "children": [ \#(side), { "type": "column", "children": [ \#(bar), \#(canvas) ] } ] }"#)
            return frames(layout).plates(gap: gap, base: .init(own.chrome), chrome: own.chrome, words: words(own), increased: increased) { color in
                switch color {
                case .named: own.chrome
                case .raw(let red, let green, let blue, let alpha):
                    Shade(red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255, alpha: Double(alpha) / 255)
                }
            }
        }
        // Coral's own color, and a dark look in Dark: nothing is added.
        XCTAssertEqual(try plates(#""chrome""#), [])
        XCTAssertEqual(try plates(##""#192344""##), [])
        XCTAssertEqual(try plates(##"{ "gradient": ["#192344", "#080e20"], "angle": 180 }"##), [])
        // White under Dark's words: the bar and the sidebar get it back; the canvas is a card with its own fill.
        let white = try plates(##""#ffffff""##)
        XCTAssertEqual(Set(white.map(\.piece)), [.topBar, .sidebar])
        for plate in white { XCTAssertGreaterThan(plate.strength, 0.6) }
        // The same dark look in Light leaves Light's dark words unread.
        XCTAssertEqual(Set(try plates(##""#192344""##, own: light).map(\.piece)), [.topBar, .sidebar])
        // A picture, whatever it shows.
        XCTAssertEqual(Set(try plates(#"{ "image": "backgrounds/sky.jpg" }"#).map(\.piece)), [.topBar, .sidebar])
        // Under Increase Contrast no paint stays under a piece, a dark one either; with no paint nothing is drawn.
        XCTAssertEqual(try plates(##""#192344""##, increased: true).map(\.strength), [1, 1])
        let plain = try layout(#"{ "type": "row", "children": [ \#(side), { "type": "column", "children": [ \#(bar), \#(canvas) ] } ] }"#)
        XCTAssertEqual(frames(plain).plates(gap: gap, base: .init(dark.chrome), chrome: dark.chrome, words: words(dark), increased: true) { _ in .lightest }, [])
        XCTAssertEqual(frames(plain).painted(gap: gap), [])
        // Paint that is not behind a piece asks for nothing: here only the canvas's own node is painted.
        let canvasOnly = try layout(##"{ "type": "row", "children": [ \##(side), { "type": "column", "children": [ \##(bar), { "type": "block", "content": "coral/canvas", "background": "#ffffff" } ] } ] }"##)
        XCTAssertEqual(frames(canvasOnly).plates(gap: gap, base: .init(dark.chrome), chrome: dark.chrome, words: words(dark), increased: false) { _ in .lightest }, [])
        XCTAssertEqual(frames(canvasOnly).painted(gap: gap), [])
    }

    /// The colors the plate is measured with are the ones the window draws.
    func testThemeColorsAreWhatTheMeasureReads() {
        var environment = EnvironmentValues()
        environment.colorScheme = .dark
        let chrome = Shade(Theme.chrome, in: environment)
        XCTAssertEqual(chrome.red, dark.chrome.red, accuracy: 0.01)
        XCTAssertEqual(chrome.blue, dark.chrome.blue, accuracy: 0.01)
        let raw = Shade(LayoutColor.raw(red: 255, green: 128, blue: 0, alpha: 128).color, in: environment)
        XCTAssertEqual(raw.red, 1, accuracy: 0.01)
        XCTAssertEqual(raw.green, 128.0 / 255, accuracy: 0.01)
        XCTAssertEqual(raw.alpha, 128.0 / 255, accuracy: 0.01)
    }

    /// A node's line is a color too, and a piece that reaches past its node's room lies over the line.
    func testALineBehindAPieceIsMeasured() throws {
        // The sidebar is as wide as it is; a row 300 wide with a 44-point line leaves it 212, so it lies over the line.
        let layout = try layout(##"{ "type": "row", "padding": 0, "gap": 0, "children": [ { "type": "row", "size": { "px": 300 }, "padding": [44, 0], "border": { "width": 44, "color": "#ededef" }, "children": [ \##(side) ] }, { "type": "column", "children": [ \##(bar), \##(canvas) ] } ] }"##)
        let frames = frames(layout)
        let sidebar = try XCTUnwrap(frames[.sidebar]), box = try XCTUnwrap(frames.paints.first).rect
        XCTAssertFalse(box.insetBy(dx: 44, dy: 44).contains(sidebar))
        XCTAssertEqual(frames.painted(gap: gap), [.sidebar])
        let plates = frames.plates(gap: gap, base: .init(dark.chrome), chrome: dark.chrome, words: words(dark), increased: false) { _ in self.dark.words }
        XCTAssertEqual(plates.map(\.piece), [.sidebar])
        XCTAssertGreaterThan(try XCTUnwrap(plates.first).strength, 0.6)
    }

    /// A child that asks for more room than its parent has paints no further than the parent reaches.
    func testPaintStaysInsideTheRoomOfTheNodeItIsIn() throws {
        let layout = try layout(##"""
            { "type": "row", "padding": 0, "gap": 0, "children": [
              { "id": "thin", "type": "row", "size": { "px": 1 }, "children": [
                { "id": "huge", "type": "row", "size": { "px": 10000 }, "radius": 30, "border": { "width": 44, "color": "textFaint" }, "background": "#ffffff", "children": [
                  { "type": "block", "content": { "mod": "notes" } } ] } ] },
              { "type": "column", "children": [ \##(bar), { "type": "row", "children": [ \##(side), \##(canvas) ] } ] } ] }
            """##)
        let frames = frames(layout)
        let huge = try XCTUnwrap(frames.paints.first { $0.path == [0, 0] })
        XCTAssertEqual(huge.rect, CGRect(x: 0, y: 0, width: 1, height: size.height))
        XCTAssertEqual(huge.radius, 0, "square where it is cut")
        XCTAssertFalse(huge.rect.intersects(try XCTUnwrap(frames[.topBar]).insetBy(dx: -1, dy: 0).offsetBy(dx: 2, dy: 0)))
        // And a whole tree of them: every paint is inside the paint of every node it is in.
        for paint in frames.paints {
            for other in frames.paints where other.path.count < paint.path.count && Array(paint.path.prefix(other.path.count)) == other.path {
                XCTAssertTrue(other.rect.insetBy(dx: -0.5, dy: -0.5).contains(paint.rect), "\(paint.path) in \(other.path)")
            }
            XCTAssertTrue(CGRect(origin: .zero, size: size).contains(paint.rect))
        }
    }

    /// Where the window is glass, what is behind it is the desktop's: a see-through color over it is measured over
    /// anything, not over Coral's own color.
    func testOverGlassASeeThroughColorIsMeasuredOverAnything() throws {
        let layout = try layout(##"{ "type": "row", "background": "#ffffff40", "children": [ \##(side), { "type": "column", "children": [ \##(bar), \##(canvas) ] } ] }"##)
        func plates(base: LayoutContrast.Hull) -> [LayoutPlate] {
            frames(layout).plates(gap: gap, base: base, chrome: dark.chrome, words: words(dark), increased: false) { _ in
                Shade(red: 1, green: 1, blue: 1, alpha: 0.25)
            }
        }
        let solid = plates(base: .init(dark.chrome))
        let tint = shade(0x0F0F13, alpha: 0.42)
        let glass = plates(base: LayoutContrast.Hull.anything.under(tint))
        XCTAssertEqual(Set(glass.map(\.piece)), [.topBar, .sidebar])
        XCTAssertGreaterThan(try XCTUnwrap(glass.first).strength, (solid.first?.strength ?? 0) + 0.1)
    }

    /// A layout is held in every state of the window, at its smallest and at a large size each way: a piece that
    /// goes away gives its room to the others, and a tall narrow window is not a small one made larger.
    func testALayoutIsHeldInEveryStateOfTheWindow() throws {
        func problem(_ root: String) throws -> String? { LayoutRoom.problem(try layout(root)) }
        let inspector = #"{ "type": "block", "content": "coral/inspector" }"#
        XCTAssertEqual(LayoutRoom.State.allCases.count, 8)
        XCTAssertEqual(LayoutRoom.State.allCases.first, LayoutRoom.State())
        XCTAssertEqual(LayoutRoom.sizes.count, 4)
        // Coral's own and every sample pass in all of them.
        for layout in CoralLayout.builtIn { XCTAssertNil(LayoutRoom.problem(layout), layout.name) }
        for name in CoralLayout.debugFiles.keys.sorted() { XCTAssertNil(LayoutRoom.problem(try CoralLayout.debug(name)), name) }
        // An inspector with no room in the smallest window, which then lies over the sidebar in a taller one.
        XCTAssertEqual(try problem(#"{ "type": "row", "children": [ { "type": "column", "children": [ \#(bar), { "type": "row", "children": [ { "type": "block", "content": "coral/canvas", "min": 700 }, { "type": "block", "content": "coral/inspector", "padding": [300, 0] } ] } ] }, \#(side) ] }"#),
                       "in the smallest window (1000 × 600) coral/inspector gets 248 × 0 points and needs 200 × 120")
        // The inspector's frame a point wide: it is drawn as wide as it is, over what is beside it.
        XCTAssertEqual(try problem(#"{ "type": "column", "children": [ \#(bar), { "type": "row", "children": [ { "type": "column", "size": { "px": 1 }, "children": [ \#(inspector) ] }, \#(side), \#(canvas) ] } ] }"#),
                       "in the smallest window (1000 × 600) coral/inspector gets 1 × 548 points and needs 200 × 120")
        // The inspector closed (as whenever Overview shows) leaves the canvas under the window buttons.
        XCTAssertEqual(try problem(#"{ "type": "row", "padding": 0, "gap": 0, "children": [ { "type": "column", "children": [ { "type": "block", "content": "coral/inspector", "size": { "px": 220 }, "padding": [44, 0] }, \#(canvas) ] }, { "type": "column", "size": { "px": 480 }, "children": [ \#(bar), \#(side) ] } ] }"#),
                       "coral/canvas is under the window buttons with the inspector closed: leave them 84 × 44 points in the window's top-left corner")
        // The bar's row a point tall, held open only by the inspector beside the bar.
        XCTAssertNotNil(try problem(#"{ "type": "column", "children": [ { "type": "row", "size": { "px": 1 }, "children": [ \#(inspector), \#(bar) ] }, { "type": "row", "children": [ \#(side), \#(canvas) ] } ] }"#))
        // The sidebar above the canvas once the inspector closes.
        XCTAssertEqual(try problem(#"{ "type": "column", "children": [ \#(bar), { "type": "row", "children": [ \#(side) ] }, { "type": "row", "children": [ \#(inspector), \#(canvas) ] } ] }"#),
                       "coral/sidebar is above or under coral/canvas: this Coral draws it only beside it yet")
        // A view's block that has room beside the sidebar and none beside its rail.
        XCTAssertEqual(try problem(#"{ "type": "row", "children": [ { "type": "column", "children": [ \#(side), { "type": "block", "size": { "px": 80 }, "padding": [0, 84], "content": { "mod": "notes" } } ] }, { "type": "column", "children": [ \#(bar), \#(canvas) ] } ] }"#),
                       "in the smallest window (1000 × 600) with the sidebar folded the mod \"notes\" gets no room")
    }

    func testSixteenNodesOfALayoutCastAShadowAtMost() throws {
        func blocks(_ count: Int) -> String {
            Array(repeating: #"{ "type": "block", "content": { "mod": "wall" }, "shadow": "sm" }"#, count: count).joined(separator: ", ")
        }
        XCTAssertNoThrow(try layout(with(#"{ "type": "row", "children": [ \#(blocks(16)) ] }"#)))
        XCTAssertEqual(why(with(#"{ "type": "row", "children": [ \#(blocks(17)) ] }"#)), "root: 16 nodes of a layout have a shadow at most")
    }

    // MARK: The agents' guide

    /// The guide says paint with the window's own names and numbers, and what it says loads.
    func testTheGuideSaysPaintAsTheWindowReadsIt() throws {
        let guide = PartGuide.agentsMarkdown(PartFiles.guideHost(for: folder))
        for line in ["`\"background\"` (a color; `{ \"gradient\": [\"#2a6cbd\", \"#0b2a57\"], \"angle\": 165 }`; or `{ \"image\": \"backgrounds/sky.jpg\", \"fit\": \"cover\" }`",
                     "`\"mods/<mod>/assets/<file>\"`; 4 pictures a layout at most",
                     "A color is " + LayoutColor.names.map { "`\($0)`" }.joined(separator: ", ") + " or `#rrggbb[aa]`",
                     "`\"padding\": 0` with `\"gap\": 0` runs edge to edge", "the top-left 84 × 44 points",
                     "Paint is behind every piece, never over one"] {
            XCTAssertTrue(guide.contains(line), line)
        }
        XCTAssertFalse(guide.contains("\u{2014}"))
        XCTAssertEqual(PartFiles.places.treeButtons, "\(Int(TopBar.lightsWidth)) × \(Int(TopBar.height))")
        // Every value the guide writes out, on one node.
        let said = try layout(with(##"""
            { "type": "row", "padding": [8, 12], "gap": 0, "radius": 10, "shadow": "sm", "border": { "width": 1, "color": "hairline" },
              "background": { "gradient": ["#2a6cbd", "#0b2a57"], "angle": 165 }, "children": [
              { "type": "block", "content": { "mod": "wall" }, "padding": 8, "background": { "image": "backgrounds/sky.jpg", "fit": "cover" } } ] }
            """##))
        XCTAssertNil(LayoutRoom.problem(said))
        // And its sentence on running edge to edge, with the room it says to leave.
        let flush = try layout(#"{ "type": "row", "padding": 0, "gap": 0, "children": [ { "type": "block", "content": "coral/sidebar", "padding": [44, 0] }, { "type": "column", "gap": 0, "children": [ \#(bar), \#(canvas) ] } ] }"#)
        XCTAssertNil(LayoutRoom.problem(flush))
        XCTAssertEqual(frames(flush)[.canvas]?.maxX, size.width)
    }

    /// The two painted samples a Debug build starts with (`-SampleLayout painted`) are layouts the window shows.
    func testThePaintedSamplesLoadAndFit() throws {
        for name in ["painted", "painted-picture"] {
            let layout = try CoralLayout.debug(name)
            XCTAssertNil(LayoutRoom.problem(layout), name)
            XCTAssertFalse(frames(layout).paints.isEmpty, name)
            XCTAssertEqual(try CoralLayout.load(Data(layout.fileText.utf8)), layout, name)
        }
        XCTAssertEqual(try CoralLayout.debug("painted-picture").root.backgroundFiles, ["sample.png"])
    }

    // MARK: Drawing

    func testAGradientsLineIsCSSs() {
        let box = CGSize(width: 200, height: 100)
        func line(_ angle: Double) -> [Double] {
            let line = LayoutPaintView.line(angle: angle, in: box)
            return [line.start.x, line.start.y, line.end.x, line.end.y].map { (Double($0) * 1000).rounded() / 1000 }
        }
        XCTAssertEqual(line(180), [0.5, 0, 0.5, 1])
        XCTAssertEqual(line(0), [0.5, 1, 0.5, 0])
        XCTAssertEqual(line(90), [0, 0.5, 1, 0.5])
        XCTAssertEqual(line(270), [1, 0.5, 0, 0.5])
        XCTAssertEqual(line(540), line(180))
        // On a slant the line runs past the box, so the first and last colors reach the corners.
        let slant = LayoutPaintView.line(angle: 135, in: box)
        XCTAssertLessThan(slant.start.x, 0.5)
        XCTAssertLessThan(slant.start.y, 0)
        XCTAssertGreaterThan(slant.end.y, 1)
    }

    /// The list's drawing shows a layout's colors only once the person kept it, and never a picture.
    func testTheDrawingOfALayoutHasItsPaint() throws {
        let layout = try layout(##"{ "type": "row", "background": "#192344", "children": [ \##(side), { "type": "column", "children": [ \##(bar), \##(canvas) ] } ] }"##)
        let paints = LayoutThumb.frames(of: layout).paints
        XCTAssertEqual(paints.count, 1)
        XCTAssertEqual(paints.first?.rect, CGRect(origin: .zero, size: LayoutThumb.window))
        XCTAssertFalse(LayoutThumb(layout: layout).paints)
    }
}
