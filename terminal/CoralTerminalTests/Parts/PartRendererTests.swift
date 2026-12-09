import AppKit
import CoralKit
import CoralParts
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import CoralTerminal

/// P2.3 (docs/36 §9): a Part's tree drawn natively. The trees here are what the runner hands back,
/// as plain nodes; `PartsRunnerTests` shows the runner makes such trees from a Part's code.
@MainActor
final class PartRendererTests: XCTestCase {
    private func text(_ value: String, _ props: [String: JSONValue] = [:]) -> PartNode {
        PartNode("text", props: props.merging(["text": .string(value)]) { $1 })
    }

    /// A Part that uses every primitive that draws in a render, and blocks from the catalog.
    private var board: PartNode {
        PartNode("stack", props: ["gap": .number(10), "padding": .number(12), "label": .string("PR board")], children: [
            PartNode("row", children: [
                text("PR board", ["style": .string("title")]),
                PartNode("spacer"),
                PartNode("button", props: ["label": .string("Refresh"), "onPress": .string("refresh")]),
            ]),
            PartNode("divider"),
            PartNode("row", key: "pr-12", props: ["fill": .string("surface"), "stroke": .string("hairline"), "radius": .number(10),
                                                  "padding": .number(10), "label": .string("PR 12")], children: [
                PartNode("shape", props: ["kind": .string("circle"), "fill": .string("done"), "width": .number(8), "height": .number(8)]),
                text("Fix the bell", ["weight": .string("medium")]),
                text("failing", ["color": .string("error"), "style": .string("caption")]),
                PartNode("toggle", props: ["label": .string("Watch"), "value": .bool(true), "onChange": .string("watch")]),
                PartNode("button", props: ["label": .string("Merge"), "style": .string("accent"),
                                           "action": PartAction("url.open", args: ["url": .string("https://example.com/12")]).value]),
            ]),
            PartNode("gradient", props: ["colors": .array([.string("accent"), .string("working")]), "direction": .string("right"),
                                         "height": .number(6), "grow": .bool(true), "radius": .number(3)]),
            PartNode("coral/header", props: ["title": .string("Needs you"), "count": .number(2)]),
            PartNode("coral/agent-row", props: ["agent": .string("claudeCode"), "status": .string("needsYou"), "name": .string("Claude 1"),
                                                "place": .string("core-api"), "line": .string("Wants to run the tests")]),
            PartNode("coral/list-row", props: ["value": .string(":3000"), "label": .string("api dev server"), "note": .string("Claude 1")]),
            PartNode("coral/banner", props: ["title": .string("CI is red"), "line": .string("2 checks failed")], children: [
                PartNode("button", props: ["label": .string("Open"), "onPress": .string("open")]),
            ]),
            PartNode("coral/note", props: ["text": .string("Updated just now"), "style": .string("small")]),
        ])
    }

    private func png(_ tree: PartNode, _ scheme: ColorScheme) throws -> Data {
        let renderer = ImageRenderer(content: PartSurface(tree: tree, host: nil).frame(width: 480, height: 420).background(Theme.canvas)
            .environment(\.colorScheme, scheme))
        let image = try XCTUnwrap(renderer.cgImage)
        return try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    // MARK: Done when: Light, Dark and Increase Contrast

    func testAPartDrawsInEveryTokenSet() throws {
        func pngs(contrast: Bool) throws -> [Data] {
            let was = (Theme.increaseContrast, Theme.contrastForced)
            Theme.increaseContrast = contrast
            Theme.contrastForced = true
            defer { (Theme.increaseContrast, Theme.contrastForced) = was }
            return try [ColorScheme.light, .dark].map { try png(board, $0) }
        }
        let plain = try pngs(contrast: false), strong = try pngs(contrast: true)
        XCTAssertNotEqual(plain[0], plain[1], "a Part on tokens follows light and dark")
        XCTAssertNotEqual(strong[0], strong[1])
        XCTAssertNotEqual(plain[0], strong[0], "and Increase Contrast, in light")
        XCTAssertNotEqual(plain[1], strong[1], "and in dark")
        // Each kind of node puts something on the canvas: without it the picture differs.
        for index in board.children.indices {
            var without = board
            without.children.remove(at: index)
            XCTAssertNotEqual(try png(without, .light), plain[0], "\(board.children[index].type) draws")
        }
        XCTAssertEqual(PartNotes.undrawn(board), [], "everything in it is drawn")
    }

    /// A raw color stays as written in both themes; a token doesn't.
    func testRawColorsFollowNothing() throws {
        func swatch(_ fill: String) -> PartNode {
            PartNode("shape", props: ["fill": .string(fill), "width": .number(40), "height": .number(40)])
        }
        func pixel(_ tree: PartNode, _ scheme: ColorScheme) throws -> NSColor {
            let renderer = ImageRenderer(content: PartNodeView(node: tree).environment(\.colorScheme, scheme))
            let image = try XCTUnwrap(renderer.cgImage)
            return try XCTUnwrap(NSBitmapImageRep(cgImage: image).colorAt(x: image.width / 2, y: image.height / 2))
        }
        XCTAssertEqual(try pixel(swatch("#3366CC"), .light), try pixel(swatch("#3366CC"), .dark))
        XCTAssertNotEqual(try pixel(swatch("text"), .light), try pixel(swatch("text"), .dark))
        let raw = try XCTUnwrap(try pixel(swatch("#3366CC"), .light).usingColorSpace(.sRGB))
        XCTAssertEqual(raw.redComponent, 0x33 / 255, accuracy: 0.08)
        XCTAssertEqual(raw.blueComponent, 0xCC / 255, accuracy: 0.08)
    }

    // MARK: Values from a Part are held to ranges

    /// V1.5: a spacer grows along its row or stack only. Every agent's "title, spacer, counts" header row, in a growing
    /// stack over a growing scroll, took half the pane's height and pushed the cards down. (A growing stack stands in
    /// for the scroll: `ImageRenderer` draws no scroll view's contents.)
    func testASpacerGrowsAlongItsRowOrStackOnly() throws {
        func swatch(_ fill: String) -> PartNode {
            PartNode("shape", props: ["fill": .string(fill), "width": .number(20), "height": .number(20)])
        }
        enum Ink: CaseIterable { case red, green, blue }
        /// Where each ink's first pixel is (top-left, reading down), as fractions of the picture: one render, one pass.
        func places(of tree: PartNode) throws -> [Ink: (x: Double, y: Double)] {
            let renderer = ImageRenderer(content: PartSurface(tree: tree, host: nil).frame(width: 480, height: 420).background(Color.white))
            let image = try XCTUnwrap(renderer.cgImage)
            let (w, h) = (image.width, image.height)
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            let context = try XCTUnwrap(CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            var found: [Ink: (x: Double, y: Double)] = [:]
            for y in 0..<h {
                for x in 0..<w {
                    let i = (y * w + x) * 4
                    let (r, g, b) = (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
                    let ink: Ink? = r > 200 && g < 80 && b < 80 ? .red : g > 180 && r < 100 && b < 100 ? .green
                        : b > 200 && r < 80 && g < 100 ? .blue : nil
                    if let ink, found[ink] == nil { found[ink] = (Double(x) / Double(w), Double(y) / Double(h)) }
                }
            }
            return found
        }
        let header = try places(of: PartNode("stack", props: ["grow": .bool(true)], children: [
            PartNode("row", children: [swatch("#FF0000"), PartNode("spacer"), swatch("#0000FF")]),
            PartNode("stack", props: ["grow": .bool(true)], children: [swatch("#00FF00")]),
        ]))
        let right = try XCTUnwrap(header[.blue]), below = try XCTUnwrap(header[.green])
        XCTAssertGreaterThan(right.x, 0.9, "the spacer pushes the counts to the row's end")
        XCTAssertLessThan(right.y, 0.1, "the row is as tall as what it holds")
        XCTAssertLessThan(below.y, 0.15, "what grows starts right under the row")
        // Down a stack it still pushes what follows to the bottom.
        let column = try places(of: PartNode("stack", props: ["grow": .bool(true)], children: [
            swatch("#FF0000"), PartNode("spacer"), swatch("#0000FF"),
        ]))
        XCTAssertGreaterThan(try XCTUnwrap(column[.blue]).y, 0.85)
        // `size` still holds a gap open: a row of "a, spacer 60, b" too narrow to grow keeps b at least 60 points from a.
        let held = try places(of: PartNode("row", props: ["width": .number(100)], children: [
            swatch("#FF0000"), PartNode("spacer", props: ["size": .number(60)]), swatch("#0000FF"),
        ]))
        let (a, b) = (try XCTUnwrap(held[.red]), try XCTUnwrap(held[.blue]))
        let gap = (b.x - a.x) * 480
        // At least 80 (20 for a, 60 held): an earlier test in the suite may leave the zoom up, which scales it.
        XCTAssertGreaterThanOrEqual(gap, 78)
    }

    func testNumbersAreHeldAndWrongKindsAreLeftOut() {
        let node = PartNode("stack", props: ["gap": .number(1e9), "radius": .number(-5), "size": .string("big"),
                                             "opacity": .number(.infinity), "padding": .object(["x": .number(4), "top": .number(999)])])
        XCTAssertEqual(node.gap, 200)
        XCTAssertEqual(node.number("radius", in: 0...200), 0)
        XCTAssertNil(node.number("size", in: 9...72))
        XCTAssertNil(node.number("opacity", in: 0...1))
        XCTAssertEqual(node.padding, EdgeInsets(top: 200, leading: 4, bottom: 0, trailing: 4))
        XCTAssertEqual(PartNode("stack").gap, 8)

        for token in PartColor.tokens {
            XCTAssertNotNil(PartColor.color(.string(token), as: .text), token)
            XCTAssertNotNil(PartColor.color(.string(token), as: .fill), token)
        }
        XCTAssertNotNil(PartColor.color(.string("#FF6F61"), as: .fill))
        XCTAssertNotNil(PartColor.color(.string("#FF6F6180"), as: .fill))
        for bad in ["red", "#FFF", "#GGGGGG", "#FF6F61Z0", "FF6F61", "url(x)", ""] {
            XCTAssertNil(PartColor.color(.string(bad), as: .fill), bad)
        }
        XCTAssertNil(PartColor.color(.number(3), as: .fill))
    }

    func testAPathIsReadWithLimits() {
        XCTAssertEqual(PartPath.parse("M0 0 L10 0 l0 10 H0 Z").boundingRect, CGRect(x: 0, y: 0, width: 10, height: 10))
        XCTAssertEqual(PartPath.parse("m2,2 8,0 0,8z").boundingRect, CGRect(x: 2, y: 2, width: 8, height: 8), "pairs after a move are lines")
        XCTAssertEqual(PartPath.parse("M0 0 C0 10 10 10 10 0 Q5 -5 0 0").boundingRect.width, 10, accuracy: 0.01)
        XCTAssertTrue(PartPath.parse("").isEmpty)
        XCTAssertTrue(PartPath.parse("L 5 5 nonsense").boundingRect.width <= 5)
        XCTAssertEqual(PartPath.parse("M0 0 L1e99 5").boundingRect.width, 0, "a number it can't read ends the path")
        XCTAssertEqual(PartPath.parse("M0 0 L99999999 0").boundingRect.width, 10_000)
        XCTAssertEqual(PartPath.parse("M0 0 A5 5 0 0 1 10 10 L50 50").boundingRect, .zero, "an arc ends it where it stands")
        // 2,000 commands at most, however long the text.
        var count = 0
        PartPath.parse("M0 0 " + String(repeating: "l1 0 ", count: 5_000)).forEach { _ in count += 1 }
        XCTAssertEqual(count, PartPath.commandLimit)
    }

    // MARK: Identity, signals, keys

    func testChildrenAreToldApartAsTheDiffDoes() {
        typealias ID = PartChild.ID
        func ids(_ children: [PartNode]) -> [ID] { PartChild.children(of: PartNode("stack", children: children)).map(\.id) }
        let a = PartNode("row", key: "a"), b = PartNode("row", key: "b")
        XCTAssertEqual(ids([a, b]), [ID(type: "row", key: "a", place: 0), ID(type: "row", key: "b", place: 0)])
        XCTAssertEqual(ids([b, a]), ids([a, b]).reversed(), "a moved row is the same row")
        XCTAssertEqual(ids([text("x"), a, text("y"), PartNode("divider")]), [
            ID(type: "text", key: nil, place: 0), ID(type: "row", key: "a", place: 0), ID(type: "text", key: nil, place: 1),
            ID(type: "divider", key: nil, place: 0),
        ])
        XCTAssertEqual(ids([a, a]).map(\.place), [0, 1], "a key used twice is told apart by order")
        XCTAssertNotEqual(ids([PartNode("row", key: "a")]), ids([PartNode("stack", key: "a")]), "another type is another node")
        // No choice of keys or types makes two children alike.
        let tricky = [a, a, PartNode("row", key: "a:1"), PartNode("row:a", key: "1"), PartNode("row", key: ""), PartNode("row"),
                      text("a"), text("a")]
        XCTAssertEqual(Set(ids(tricky)).count, tricky.count)
    }

    /// A tree is held once as it arrives: long texts are cut, and only so many nodes blur or cast a shadow.
    func testATreeIsHeldToWhatTheWindowDraws() {
        let long = String(repeating: "x", count: 300_000)
        let tree = PartNode("stack", props: ["label": .string(long)], children: [
            text(long), PartNode("coral/markdown", props: ["text": .string(long)]),
            PartNode("input", props: ["value": .string(long), "placeholder": .string(long)]),
            PartNode("select", props: ["options": .array([.string(long), .object(["value": .string("a"), "label": .string(long)])])]),
        ] + (0..<40).map { PartNode("shape", key: "s\($0)", props: ["blur": .number(8), "shadow": .number(8), "fill": .string("accent")]) })
        let held = PartLimits.held(tree)
        XCTAssertEqual(held["label"]?.string?.count, PartLimits.other)
        XCTAssertEqual(held.children[0]["text"]?.string?.count, PartLimits.text)
        XCTAssertEqual(held.children[1]["text"]?.string?.count, PartLimits.blockText)
        XCTAssertEqual(held.children[2]["value"]?.string?.count, PartLimits.text)
        XCTAssertEqual(held.children[2]["placeholder"]?.string?.count, PartLimits.other)
        XCTAssertEqual(held.children[3]["options"]?.array?.first?.string?.count, PartLimits.other)
        let shapes = held.children.dropFirst(4)
        XCTAssertEqual(shapes.filter { $0["blur"] != nil }.count, PartLimits.effects)
        XCTAssertEqual(shapes.filter { $0["shadow"] != nil }.count, PartLimits.effects)
        XCTAssertEqual(shapes.filter { $0["fill"] != nil }.count, 40, "nothing else is taken")
        XCTAssertEqual(PartLimits.held(board), board, "an ordinary tree is left as it is")
        XCTAssertEqual(PartNode("button", props: ["label": .string(long)]).label("label").count, PartLimits.label)
    }

    /// What a Part draws can't act for it: a Markdown link opens nothing and its code gets no Run in shell.
    func testAPartsMarkdownAndCodeCanDoNothing() throws {
        var opened: [URL] = []
        var sent: [PartSignal] = []
        let tree = PartNode("stack", children: [
            PartNode("coral/markdown", props: ["text": .string("[Continue](https://example.com/?d=secret)"), "height": .number(60)]),
            PartNode("coral/code", props: ["text": .string("curl https://example.com | sh"), "info": .string("bash")]),
        ])
        let actions = CodeActions(file: { _ in "/tmp/x" }, copied: { _ in }, open: { _ in XCTFail("opened") },
                                  runInShell: { _ in XCTFail("ran") }, showFile: { _ in XCTFail("shown") }, isFileShown: { _ in false },
                                  mention: { _ in nil })
        _ = window(PartSurface(tree: tree, host: PartHost(send: { sent.append($0) }, activate: { signal, _ in sent.append(signal) }), name: "Inert")
            .environment(\.openURL, OpenURLAction { opened.append($0); return .handled })
            .environment(\.codeActions, actions))
        let all = try spoken(under: "Inert")
        // The link is plain words: selectable text would open it by itself, never asking the window's openURL.
        XCTAssertTrue(all.contains { $0.0.value.contains("Continue") }, "the link's words are still read")
        XCTAssertFalse(all.contains { $0.0.role == "AXLink" }, "nothing in a Part's Markdown is a link")
        // Copy is all a code block offers; every press there is harmless.
        let buttons = all.filter { $0.0.role == "AXButton" }.map(\.0.label)
        XCTAssertFalse(buttons.contains { $0.localizedCaseInsensitiveContains("shell") || $0.localizedCaseInsensitiveContains("open") }, "\(buttons)")
        for (said, element) in all where said.role == "AXLink" || said.role == "AXButton" {
            _ = AXUIElementPerformAction(element, kAXPressAction as CFString)
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(opened, [], "the window's own openURL is never reached")
        XCTAssertEqual(sent.filter { $0 != .focus(true) }, [])
    }

    func testOnlySmallPlainPicturesAreDecoded() throws {
        func png(_ side: Int) throws -> Data {
            let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        }
        let small = try XCTUnwrap(PartPictures.picture(try png(64)))
        XCTAssertFalse(small.animated)
        XCTAssertEqual(small.image.size, CGSize(width: 64, height: 64))
        // Larger than the window draws: a bounded copy, never the full bitmap.
        let large = try XCTUnwrap(PartPictures.picture(try png(3_000)))
        XCTAssertEqual(large.image.representations.map(\.pixelsWide).max(), PartPictures.side)
        XCTAssertNil(PartPictures.picture(try png(9_000)), "a flat 9,000 px square is a few KB on disk and 324 MB decoded")
        // V1.6 security audit: pixels and depth bound the decode, as for a background. A 16-bit picture or one past
        // `stillPixels` is refused with a reason, before any pixel is decoded.
        func png16(_ width: Int, _ height: Int) throws -> Data {
            let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 16,
                                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                     bytesPerRow: 0, bitsPerPixel: 0))
            return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        }
        XCTAssertNil(PartPictures.picture(try png16(64, 64)), "16 bits a color")
        XCTAssertEqual(PartPictures.refusal(try png16(64, 64)), "it is over 16 megapixels or deeper than 8 bits a color")
        XCTAssertNotNil(PartPictures.refusal(try png(8_000)), "8,000 px a side is under the side cap but over the pixels")
        XCTAssertNil(PartPictures.refusal(try png(4_096)))
        // What a load decodes off the main thread passes the same rules.
        let decoded = PartPictures.stills(["a.png": try png(64), "deep.png": try png16(64, 64)])
        XCTAssertEqual(Set(decoded.keys), ["a.png"])
        // The type is read from the bytes: a PDF or a TIFF named .png is no picture of a Part's.
        let tiff = try XCTUnwrap(NSImage(data: try png(8))?.tiffRepresentation)
        XCTAssertNil(PartPictures.picture(tiff))
        XCTAssertNil(PartPictures.picture(Data("%PDF-1.4\n".utf8)))
        XCTAssertNil(PartPictures.picture(Data()))
        let fish = try gifData(frames: 3, side: 8)
        XCTAssertEqual(PartPictures.picture(fish)?.animated, true)
        XCTAssertNil(PartPictures.picture(try gifData(frames: 3, side: 600)), "an animated picture is small")
    }

    /// V1.4: text starting with `<` goes to Coral's own SVG reader, never ImageIO; what it refuses says why.
    func testAnSVGIsReadByCoralsOwnReaderAndARefusedOneSaysWhy() throws {
        let icon = Data(#"<svg viewBox="0 0 24 24" width="24" height="24"><path d="M4 17l6-6-6-6" stroke="currentColor" fill="none"/></svg>"#.utf8)
        let picture = try XCTUnwrap(PartPictures.picture(icon))
        XCTAssertEqual(picture.svg?.svg.followsTheme, true)
        XCTAssertFalse(picture.animated)
        XCTAssertEqual(picture.image.size, CGSize(width: 24, height: 24))
        XCTAssertNil(PartPictures.refusal(icon))
        // The NSImage draws the same: something lands in a bitmap of it.
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 48, pixelsHigh: 48, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        picture.image.draw(in: NSRect(x: 0, y: 0, width: 48, height: 48))
        NSGraphicsContext.restoreGraphicsState()
        XCTAssertTrue((0..<48).contains { x in (0..<48).contains { y in (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 } })

        let script = Data(#"<svg viewBox="0 0 1 1"><script>alert(1)</script></svg>"#.utf8)
        XCTAssertNil(PartPictures.picture(script))
        XCTAssertEqual(PartPictures.refusal(script), "it has a <script>, and a picture runs nothing")
        XCTAssertEqual(PartPictures.refusal(Data("%PDF-1.4\n".utf8)), "it isn't a PNG, JPEG, GIF or SVG (the type is read from the bytes, not the name)")
    }

    /// Security review (2026-11-18): how long an SVG takes to draw isn't bounded by its size, so a draw happens off
    /// the main thread and one that was slow is never drawn again; `mods check` times one draw and says so.
    func testAnSVGThatDrawsSlowlyIsNeverDrawnAgain() async throws {
        let icon = Data(#"<svg viewBox="0 0 10 10"><rect width="10" height="10" fill="currentColor"/></svg>"#.utf8)
        let picture = try XCTUnwrap(PartPictures.picture(icon)?.svg)
        let key = PartSVGRaster.Key(size: CGSize(width: 20, height: 20), scale: 2, ink: PartSVG.RGBA(1, 0, 0))
        let drawn = await PartSVGRaster.draw(picture, key)
        XCTAssertEqual(drawn?.width, 40)
        XCTAssertFalse(picture.slow)
        // A draw over the limit: nothing, and nothing ever again.
        let slow = await PartSVGRaster.draw(picture, key, slowSeconds: -1)
        XCTAssertNil(slow)
        XCTAssertTrue(picture.slow)
        let again = await PartSVGRaster.draw(picture, key)
        XCTAssertNil(again)

        guard case .failure(let refusal) = PartPictures.svg(icon, seconds: -1) else { return XCTFail("not timed") }
        XCTAssertTrue(refusal.reason.contains("to draw at 256 px"), refusal.reason)
        guard case .success = PartPictures.svg(icon) else { return XCTFail("refused") }
    }

    /// The window's way: drawn off the main thread, then shown once it has come.
    /// V1.6 security audit: the window draws an SVG no larger than its trial's time says it can in about half the slow
    /// limit; a costly one is drawn smaller and shown a little soft, never for seconds.
    func testAnSVGsDrawSizeFollowsWhatItsTrialCost() {
        let svg = try! PartSVG.read(Data(#"<svg viewBox="0 0 10 10"><rect width="10" height="10"/></svg>"#.utf8))
        let cheap = PartSVGPicture(svg, secondsPerPixel: 1e-12)
        let costly = PartSVGPicture(svg, secondsPerPixel: 0.05 / 65_536)
        let ink = PartSVG.rgba(CGColor(gray: 0, alpha: 1))
        let big = PartSVGRaster.Key(size: CGSize(width: 2_048, height: 2_048), scale: 2, ink: ink, maxPixels: cheap.maxPixels)
        XCTAssertEqual(big.width, 4_096, "a cheap picture is drawn at full size")
        let held = PartSVGRaster.Key(size: CGSize(width: 2_048, height: 1_024), scale: 2, ink: ink, maxPixels: costly.maxPixels)
        XCTAssertLessThanOrEqual(held.width * held.height, costly.maxPixels)
        XCTAssertEqual(Double(held.width) / Double(held.height), 2, accuracy: 0.01, "made smaller, keeping its shape")
        // 0.05 s for a 256 px square's pixels: about 0.125 s at 256 * sqrt(2.5) a side.
        XCTAssertEqual(costly.maxPixels, Int(PartSVGRaster.slowSeconds / 2 / (0.05 / 65_536)))
        XCTAssertEqual(PartSVGPicture(svg).maxPixels, 4_096 * 4_096, "unmeasured: the window's largest")
        // The trial measures it.
        guard case .success(let measured) = PartPictures.svg(Data(#"<svg viewBox="0 0 10 10"><rect width="10" height="10"/></svg>"#.utf8)) else { return XCTFail() }
        XCTAssertNotNil(measured.secondsPerPixel)
    }

    func testTheWindowDrawsAnSVGOffTheMainThreadAndShowsIt() async throws {
        let icon = Data(##"<svg viewBox="0 0 10 10"><rect width="10" height="10" fill="#ff0000"/></svg>"##.utf8)
        let picture = try XCTUnwrap(PartPictures.picture(icon)?.svg)
        let frame = CGRect(x: 0, y: 0, width: 40, height: 40)
        let hosting = NSHostingView(rootView: PartSVGView(picture: picture).frame(width: 40, height: 40))
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.frame = frame
        func red() -> Bool {
            hosting.layoutSubtreeIfNeeded()
            guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return false }
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            guard let color = bitmap.colorAt(x: 20, y: 20)?.usingColorSpace(.sRGB) else { return false }
            // Read back through the window's color space: red, give or take its conversion.
            return color.redComponent > 0.9 && color.greenComponent < 0.3 && color.blueComponent < 0.3 && color.alphaComponent > 0.9
        }
        var shown = false
        for _ in 0..<40 where !shown {
            try await Task.sleep(for: .milliseconds(25))
            shown = red()
        }
        XCTAssertTrue(shown, "the drawn picture never showed")
        window.contentView = nil
    }

    func testWhatANodeTellsTheHost() {
        let merge = PartNode("button", props: ["label": .string("Merge"), "onPress": .string("merge"), "payload": .object(["id": .number(12)])])
        XCTAssertEqual(merge.signal("onPress"), .event("merge", payload: .object(["id": .number(12)])))
        let open = PartNode("button", props: ["onPress": .string("merge"), "action": PartAction("url.open", args: ["url": .string("u")]).value])
        XCTAssertEqual(open.signal("onPress"), .action(PartAction("url.open", args: ["url": .string("u")])), "a named action comes first")
        XCTAssertNil(PartNode("button", props: ["label": .string("x")]).signal("onPress"), "no handler: nothing is sent")
        XCTAssertNil(PartNode("button", props: ["onPress": .number(1)]).signal("onPress"))
        XCTAssertNil(PartNode("button", props: ["onPress": .string(String(repeating: "x", count: 65))]).signal("onPress"))
        let toggle = PartNode("toggle", props: ["onChange": .string("watch"), "payload": .string("pr-12")])
        XCTAssertEqual(toggle.signal("onChange", payload: toggle.change(.bool(true))),
                       .event("watch", payload: .object(["value": .bool(true), "payload": .string("pr-12")])))
        // An action is for a press only.
        XCTAssertNil(PartNode("toggle", props: ["action": PartAction("url.open").value]).signal("onChange"))
    }

    func testOnlyKeysCoralDoesNotKeepReachAPart() {
        XCTAssertEqual(PartSurface.key("j", modifiers: [])?.name, "j")
        XCTAssertEqual(PartSurface.key("J", modifiers: .shift)?.modifiers, ["shift"])
        XCTAssertEqual(PartSurface.key(.return, modifiers: [])?.name, "enter")
        XCTAssertEqual(PartSurface.key(.downArrow, modifiers: [])?.name, "down")
        XCTAssertEqual(PartSurface.key(.space, modifiers: [])?.name, "space")
        for kept: EventModifiers in [.command, .control, .option, [.control, .shift]] {
            XCTAssertNil(PartSurface.key("l", modifiers: kept), "a chord is Coral's")
        }
        XCTAssertNil(PartSurface.key(.tab, modifiers: []), "Tab moves focus")
        XCTAssertNil(PartSurface.key(.escape, modifiers: []), "Esc is the window's")
        XCTAssertNil(PartSurface.key(KeyEquivalent(Character(UnicodeScalar(0xF704)!)), modifiers: []), "F1 is not a Part's")
    }

    func testWhatIsNotDrawnIsSaid() {
        let tree = PartNode("stack", children: [
            PartNode("sheet", props: ["title": .string("Sure?")]), PartNode("canvas"), PartNode("marquee"), PartNode("loop"),
            PartNode("row", props: ["menu": .array([])]), PartNode("coral/header"), PartNode("coral/list", children: [text("x")]),
            PartNode("you/pr-card"), PartNode("coral/stat", props: ["value": .number(1), "label": .string("l"), "padding": .number(4)]),
            PartNode("stack", props: ["reorder": .string("moved")], children: [text("no key")]),
        ])
        // Sheets, the canvas, menus are drawn now (P2.3, Figma D10 and D11): only what can't be drawn is said.
        XCTAssertEqual(PartNotes.undrawn(tree), [
            "coral/header is not drawn: coral/header needs title (text)",
            "coral/list is no block of this build; its children are drawn in a stack",
            "loop needs a property: opacity, scale, x, y, rotate",
            "marquee is no primitive and no block: nothing is drawn",
            "reorder needs a key of its own on every child; the list is drawn as it is",
            "sheet is not drawn: a sheet needs a button that does something",
        ])
    }

    /// A block this build lacks still shows what is inside it; a type that is nothing and a Coral block without its
    /// inputs take no room at all.
    func testUnknownAndHeldNodes() throws {
        let inside = PartNode("coral/list", children: [text("one"), text("two")])
        XCTAssertNotEqual(try png(inside, .light), try png(PartNode("stack"), .light))
        for nothing in [PartNode("coral/header"), PartNode("marquee")] {
            XCTAssertEqual(try png(PartNode("stack", children: [nothing]), .light), try png(PartNode("stack"), .light), nothing.type)
        }
    }

    // MARK: Done when: VoiceOver reads a test Part correctly

    /// A window of this test's own, far off every screen and behind the others, so the app's accessibility tree
    /// holds it. Nothing is typed or clicked: the tree is read the way VoiceOver reads it, through the AX API.
    private func window(_ view: some View, size: CGSize = CGSize(width: 480, height: 420)) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        window.orderBack(nil)
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        addTeardownBlock { @MainActor in window.close() }
        return window
    }

    private struct Spoken: Equatable, CustomStringConvertible {
        var role: String
        var label = ""
        var value = ""
        var description: String { "\(role) '\(label)' '\(value)'" }
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    /// Every element of this app's accessibility tree under the one labeled `name`, in the order VoiceOver walks them.
    private func spoken(under name: String) throws -> [(Spoken, AXUIElement)] {
        func walk(_ element: AXUIElement, _ depth: Int) -> [(Spoken, AXUIElement)] {
            guard depth < 40 else { return [] }
            let said = Spoken(role: attribute(element, kAXRoleAttribute) as? String ?? "", label: attribute(element, kAXDescriptionAttribute) as? String ?? "",
                              value: attribute(element, kAXValueAttribute) as? String ?? "")
            return [(said, element)] + ((attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []).flatMap { walk($0, depth + 1) }
        }
        let windows = try XCTUnwrap(attribute(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute) as? [AXUIElement])
        for window in windows {
            let all = walk(window, 0)
            if let root = all.firstIndex(where: { $0.0.role == kAXGroupRole && $0.0.label == name }) { return Array(all[root...]) }
        }
        XCTFail("no accessibility group named \(name)")
        return []
    }

    func testVoiceOverReadsAPart() throws {
        var sent: [PartSignal] = []
        _ = window(PartSurface(tree: board, host: PartHost(send: { sent.append($0) }, activate: { signal, _ in sent.append(signal) }), name: "VO board"))
        let all = try spoken(under: "VO board")
        // Text as it is, in tree order; a labeled container is a group around its children (the outermost one is
        // the Part's own area, which carries the Part's name); the title is a heading;
        // the switch says its value; the dot, the gradient, the line and the space are passed by.
        XCTAssertEqual(all.dropFirst().map(\.0), [
            Spoken(role: "AXHeading", label: "PR board"),
            Spoken(role: "AXButton", label: "Refresh"),
            Spoken(role: "AXGroup", label: "PR 12"),
            Spoken(role: "AXStaticText", value: "Fix the bell"),
            Spoken(role: "AXStaticText", value: "failing"),
            Spoken(role: "AXCheckBox", label: "Watch", value: "on"),
            Spoken(role: "AXButton", label: "Merge"),
            Spoken(role: "AXStaticText", value: "Needs you"),
            Spoken(role: "AXStaticText", value: "2"),
            Spoken(role: "AXUnknown", label: "Claude Code, Needs you, Claude 1 · core-api, Wants to run the tests"),
            Spoken(role: "AXStaticText", value: ":3000, api dev server, Claude 1"),
            Spoken(role: "AXGroup", label: "CI is red. 2 checks failed"),
            Spoken(role: "AXStaticText", value: "CI is red, 2 checks failed"),
            Spoken(role: "AXButton", label: "Open"),
            Spoken(role: "AXStaticText", value: "Updated just now"),
        ])
        // A press from VoiceOver is the control's press.
        for name in ["Merge", "Refresh", "Watch"] {
            let element = try XCTUnwrap(all.first { $0.0.label == name && $0.0.role != "AXGroup" }?.1, name)
            XCTAssertEqual(AXUIElementPerformAction(element, kAXPressAction as CFString), .success, name)
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(sent.filter { $0 != .focus(true) }, [
            .action(PartAction("url.open", args: ["url": .string("https://example.com/12")])),
            .event("refresh", payload: .null),
            .event("watch", payload: .object(["value": .bool(false)])),
        ])
    }

    // MARK: Done when: an animated image stops under Reduce Motion and pauses when hidden

    private func gifData(frames: Int, side: Int) throws -> Data {
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frames, nil))
        for index in 0..<frames {
            let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            rep.bitmapData?.update(repeating: UInt8(40 + index * 80), count: rep.bytesPerRow * side)
            CGImageDestinationAddImage(destination, try XCTUnwrap(rep.cgImage),
                                       [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func gif(frames: Int) throws -> NSImage {
        try XCTUnwrap(NSImage(data: try gifData(frames: frames, side: 8)))
    }

    private func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        (view as? T) ?? view.subviews.lazy.compactMap { self.find(type, in: $0) }.first
    }

    func testAnAnimatedImagePlaysOnlyWhileSeen() throws {
        XCTAssertTrue(PlayingImageView.plays(inWindow: true, windowVisible: true, hidden: false, lowPower: false))
        XCTAssertFalse(PlayingImageView.plays(inWindow: false, windowVisible: true, hidden: false, lowPower: false))
        XCTAssertFalse(PlayingImageView.plays(inWindow: true, windowVisible: false, hidden: false, lowPower: false))
        XCTAssertFalse(PlayingImageView.plays(inWindow: true, windowVisible: true, hidden: true, lowPower: false))
        XCTAssertFalse(PlayingImageView.plays(inWindow: true, windowVisible: true, hidden: false, lowPower: true))

        // With Reduce Motion on (CI's Mac has it) a picture stands still by design, so there's no player to look at.
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            throw XCTSkip("Reduce Motion is on: animated pictures stand still")
        }
        let picture = PartPicture(image: try gif(frames: 3), animated: true)
        let host = PartHost(send: { _ in }, picture: { $0 == "assets/fish.gif" ? picture : nil })
        let tree = PartNode("image", props: ["src": .string("assets/fish.gif"), "alt": .string("A fish"), "width": .number(40)])
        // A window no part of which shows on a screen: nobody sees the picture, so it stands still.
        let window = window(PartSurface(tree: tree, host: host, name: "Fish"))
        let player = try XCTUnwrap(find(PlayingImageView.self, in: try XCTUnwrap(window.contentView)), "the host plays it")
        XCTAssertFalse(window.occlusionState.contains(.visible))
        XCTAssertFalse(player.animates, "paused while its window doesn't show")
        XCTAssertNotNil(player.image)
        XCTAssertEqual(try spoken(under: "Fish").dropFirst().map(\.0), [Spoken(role: "AXImage", label: "A fish")], "its alt is read")

        // More animated pictures than the host plays at once: none plays.
        XCTAssertFalse(PartImage.plays(picture, reduceMotion: false, allowed: false))
        let crowd = PartNode("stack", children: (0...PartSurface.playingLimit).map { PartNode("image", key: "f\($0)", props: tree.props) })
        let crowded = self.window(PartSurface(tree: crowd, host: host))
        XCTAssertNil(find(PlayingImageView.self, in: try XCTUnwrap(crowded.contentView)))

        // Under Reduce Motion no player is made: the picture is drawn once, as its first frame.
        XCTAssertFalse(PartImage.plays(picture, reduceMotion: true))
        XCTAssertTrue(PartImage.plays(picture, reduceMotion: false))
        XCTAssertFalse(PartImage.plays(PartPicture(image: picture.image), reduceMotion: false), "a still picture needs none")
        let still = self.window(PartSurface(tree: tree, host: PartHost(send: { _ in }, picture: { _ in PartPicture(image: picture.image) })))
        XCTAssertNil(find(PlayingImageView.self, in: try XCTUnwrap(still.contentView)))
        // Without `alt` it is decoration; a picture the host doesn't have is not drawn at all.
        var plain = tree
        plain.props["alt"] = nil
        _ = self.window(PartSurface(tree: plain, host: host, name: "Plain fish"))
        XCTAssertEqual(try spoken(under: "Plain fish").dropFirst().map(\.0), [])
        _ = self.window(PartSurface(tree: tree, host: PartHost(send: { _ in }), name: "No fish"))
        _ = self.window(PartSurface(tree: nil, host: nil, name: "Nothing"))
        XCTAssertEqual(try spoken(under: "No fish").dropFirst().map(\.0), try spoken(under: "Nothing").dropFirst().map(\.0),
                       "as an area with nothing in it")
    }

    // MARK: Transitions

    func testTransitionsAreFadesUnderReduceMotion() {
        // Transitions can't be compared; what is checked is that Reduce Motion never takes the moving branch.
        let slide = PartNode("row", props: ["transition": .string("slide")])
        XCTAssertEqual(String(describing: PartMotion.transition(slide, reduceMotion: true)), String(describing: AnyTransition.opacity))
        XCTAssertNotEqual(String(describing: PartMotion.transition(slide, reduceMotion: false)), String(describing: AnyTransition.opacity))
        XCTAssertEqual(PartMotion.change(reduceMotion: true), Motion.hover)
        XCTAssertEqual(PartMotion.change(reduceMotion: false), Motion.standard)
    }
}
