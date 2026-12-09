import CoreGraphics
import Foundation
import Testing
@testable import CoralParts

/// V1.4: Coral's own SVG reader. Real kinds of art draw in Light and Dark; hostile files are refused, each with its
/// reason, in time linear in their size.
@Suite struct PartSVGTests {
    static func fixture(_ kind: String, _ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "svg", subdirectory: "Fixtures/svg/\(kind)"))
        return try Data(contentsOf: url)
    }

    static func names(_ kind: String) throws -> [String] {
        let folder = try #require(Bundle.module.url(forResource: kind, withExtension: nil, subdirectory: "Fixtures/svg"))
        return try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".svg") }
            .map { String($0.dropLast(4)) }.sorted()
    }

    static let light = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
    static let dark = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

    /// Pixels as RGBA bytes, premultiplied.
    static func pixels(_ image: CGImage) -> [UInt8] {
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return bytes
    }

    static func painted(_ bytes: [UInt8]) -> Int { stride(from: 3, to: bytes.count, by: 4).filter { bytes[$0] > 0 }.count }

    // MARK: Good art draws

    @Test func everyGoodFixtureDrawsInLightAndDark() throws {
        let names = try Self.names("good")
        #expect(names.count >= 7)
        for name in names {
            let picture: PartSVG
            do { picture = try PartSVG.read(try Self.fixture("good", name)) } catch {
                Issue.record("\(name) refused: \(error)")
                continue
            }
            for ink in [Self.light, Self.dark] {
                let image = try #require(picture.image(width: 96, height: 96, currentColor: ink), "\(name)")
                #expect(Self.painted(Self.pixels(image)) > 200, "\(name) drew almost nothing")
            }
        }
    }

    @Test func currentColorFollowsTheTheme() throws {
        let picture = try PartSVG.read(try Self.fixture("good", "lucide-terminal"))
        #expect(picture.followsTheme)
        #expect(picture.width == 24 && picture.height == 24)
        for (ink, expected) in [(Self.light, UInt8(0)), (Self.dark, UInt8(255))] {
            let bytes = Self.pixels(try #require(picture.image(width: 48, height: 48, currentColor: ink)))
            // Every fully painted pixel is the ink.
            let solid = stride(from: 0, to: bytes.count, by: 4).filter { bytes[$0 + 3] == 255 }
            #expect(solid.count > 50)
            #expect(solid.allSatisfy { bytes[$0] == expected && bytes[$0 + 1] == expected && bytes[$0 + 2] == expected })
        }
    }

    @Test func aFixedColorDoesNotFollowTheTheme() throws {
        let picture = try PartSVG.read(try Self.fixture("good", "figma-export"))
        #expect(!picture.followsTheme)
        #expect(picture.clips.count == 1)
        let bytes = Self.pixels(try #require(picture.image(width: 32, height: 32, currentColor: Self.dark)))
        // The corner is outside the rounded rect, the middle of the top edge is its coral.
        #expect(bytes[3] == 0)
        let top = (1 * 32 + 16) * 4
        #expect(bytes[top] == 0xFF && bytes[top + 1] == 0x6B && bytes[top + 2] == 0x57)
    }

    @Test func gradientsInheritThroughHref() throws {
        let picture = try PartSVG.read(try Self.fixture("good", "orrery-planet"))
        #expect(picture.gradients.count == 2)
        let ring = try #require(picture.gradients.first { if case .linear = $0.kind { true } else { false } })
        #expect(ring.stops.count == 3)
        #expect(ring.transform != .identity)
        #expect(ring.objectBox)
    }

    @Test func inkscapeEditorElementsArePassedBy() throws {
        let picture = try PartSVG.read(try Self.fixture("good", "inkscape-badge"))
        // 48 mm.
        #expect(abs(picture.width - 48 * 96 / 25.4) < 0.01)
        #expect(picture.items.count == 2)
    }

    @Test func pathDataReadsEveryCommand() throws {
        var commands = 0
        let segments = try PartSVG.path("M1 2l3 4H10v5C1 2 3 4 5 6s1 1 2 2Q0 0 1 1t2 2A5 5 0 0 1 20 20z", commands: &commands)
        #expect(commands == 10)
        #expect(segments.first == .move(1, 2))
        #expect(segments[1] == .line(4, 6))
        #expect(segments[2] == .line(10, 6))
        #expect(segments[3] == .line(10, 11))
        #expect(segments.last == .close)
        // Numbers that run together, and flags with no space.
        var more = 0
        let tight = try PartSVG.path("M.5.5-1-1a1 1 0 011 1", commands: &more)
        #expect(tight[0] == .move(0.5, 0.5))
        #expect(tight[1] == .line(-1, -1))
        #expect(tight.count >= 3)
        // What follows a mistake is left out.
        var bad = 0
        #expect(try PartSVG.path("M0 0 L10 10 X 5 5 L 1 1", commands: &bad).count == 2)
        #expect(try PartSVG.path("L 0 0", commands: &bad).isEmpty)
    }

    @Test func colorsAreRead() throws {
        #expect(try PartSVG.color("#fff") == PartSVG.RGBA(1, 1, 1))
        #expect(try PartSVG.color("#FF000080").a == Double(0x80) / 255)
        #expect(try PartSVG.color("rgb(255, 0, 0)") == PartSVG.RGBA(1, 0, 0))
        #expect(try PartSVG.color("rgba(0 0 255 / 50%)") == PartSVG.RGBA(0, 0, 1, 0.5))
        let red = try PartSVG.color("hsl(0, 100%, 50%)")
        #expect(abs(red.r - 1) < 1e-9 && abs(red.g) < 1e-9 && abs(red.b) < 1e-9)
        #expect(try PartSVG.color("Teal") == PartSVG.RGBA(0, 128.0 / 255, 128.0 / 255))
        #expect(throws: PartSVG.Refusal.self) { try PartSVG.color("papayawhipx") }
        #expect(throws: PartSVG.Refusal.self) { try PartSVG.color("#12345") }
    }

    @Test func transformsCompose() throws {
        let t = try PartSVG.transform("translate(10 20) scale(2)")
        #expect(t.apply(1, 1) == (12, 22))
        let r = try PartSVG.transform("rotate(90 5 5)")
        let p = r.apply(10, 5)
        #expect(abs(p.x - 5) < 1e-9 && abs(p.y - 10) < 1e-9)
        #expect(try PartSVG.transform("nonsense(1)") == .identity)
    }

    @Test func sizeComesFromTheViewBoxWhenNotGiven() throws {
        let picture = try PartSVG.read(Data(#"<svg viewBox="0 0 40 20" width="100%"><rect width="40" height="20"/></svg>"#.utf8))
        #expect(picture.width == 40 && picture.height == 20)
        let half = try PartSVG.read(Data(#"<svg viewBox="0 0 40 20" width="20"><rect width="40" height="20"/></svg>"#.utf8))
        #expect(half.width == 20 && half.height == 10)
    }

    @Test func entitiesXMLDefinesAreRead() throws {
        let picture = try PartSVG.read(Data(#"<svg viewBox="0 0 10 10"><title>a &amp; b &#x41;</title><rect width="10" height="10" fill="&#35;f00"/></svg>"#.utf8))
        guard case .shape(let shape) = try #require(picture.items.first) else { Issue.record("no shape"); return }
        #expect(shape.fill == .color(PartSVG.RGBA(1, 0, 0)))
    }

    @Test func sniffTellsTextFromPictures() {
        #expect(PartSVG.sniff(Data("\u{FEFF}  \n<svg/>".utf8)))
        #expect(!PartSVG.sniff(Data([0x89, 0x50, 0x4E, 0x47])))
        #expect(!PartSVG.sniff(Data()))
    }

    // MARK: Code review round (2026-11-18)

    static func alpha(_ svg: String, _ x: Int, _ y: Int, side: Int = 10) throws -> UInt8 {
        let picture = try PartSVG.read(Data(svg.utf8))
        let bytes = pixels(try #require(picture.image(width: side, height: side, currentColor: light)))
        return bytes[(y * side + x) * 4 + 3]
    }

    @Test func aClipThatCoversNothingHidesWhatItClips() throws {
        let empty = ##"<svg viewBox="0 0 10 10"><clipPath id="c"></clipPath><rect width="10" height="10" clip-path="url(#c)"/></svg>"##
        #expect(try Self.alpha(empty, 5, 5) == 0)
        let hidden = ##"<svg viewBox="0 0 10 10"><clipPath id="c"><rect width="9" height="9" display="none"/></clipPath><rect width="10" height="10" clip-path="url(#c)"/></svg>"##
        #expect(try Self.alpha(hidden, 5, 5) == 0)
    }

    @Test func aClipIsTheUnionOfItsShapesEachByItsOwnRule() throws {
        let overlap = ##"<svg viewBox="0 0 10 10"><clipPath id="c"><rect width="6" height="6" clip-rule="evenodd"/><rect x="3" y="3" width="6" height="6" clip-rule="evenodd"/></clipPath><rect width="10" height="10" clip-path="url(#c)"/></svg>"##
        #expect(try Self.alpha(overlap, 1, 1) == 255)
        #expect(try Self.alpha(overlap, 4, 4) == 255)
        #expect(try Self.alpha(overlap, 8, 8) == 255)
        #expect(try Self.alpha(overlap, 8, 1) == 0)
    }

    @Test func transformsThatGrowPastDrawingAreRefused() {
        let steps = String(repeating: "scale(1e7) ", count: 16)
        let data = Data("<svg viewBox=\"0 0 1 1\"><g transform=\"\(steps)\"><g transform=\"\(steps)\"><rect width=\"1\" height=\"1\"/></g></g></svg>".utf8)
        guard case .failure(let refusal) = PartSVG.result(data) else { Issue.record("drawn"); return }
        #expect(refusal.reason.contains("transforms grow"))
    }

    @Test func browsersReadingsThatWereRefusedAreDrawn() throws {
        // A percentage size with no viewBox: 300 by 150.
        let percent = try PartSVG.read(Data(##"<svg width="100%" height="100%"><rect width="10" height="10"/></svg>"##.utf8))
        #expect(percent.width == 300 && percent.height == 150)
        // What is never drawn isn't styled: a color Coral can't read on a <title> refuses nothing.
        #expect((try? PartSVG.read(Data(##"<svg viewBox="0 0 1 1"><title fill="oops">x</title><rect width="1" height="1"/></svg>"##.utf8))) != nil)
        // A stop whose color is inherited or empty is black.
        let stops = try PartSVG.read(Data(##"<svg viewBox="0 0 1 1"><linearGradient id="g"><stop offset="0" stop-color="inherit"/><stop offset="1" stop-color=""/></linearGradient><rect width="1" height="1" fill="url(#g)"/></svg>"##.utf8))
        #expect(stops.gradients.first?.stops.map(\.color) == [PartSVG.RGBA(0, 0, 0), PartSVG.RGBA(0, 0, 0)])
        // A reference written over lines is still the file's own.
        #expect((try? PartSVG.read(Data("<svg viewBox=\"0 0 1 1\"><linearGradient id=\"g\"><stop/></linearGradient><rect width=\"1\" height=\"1\" fill=\"url(\n\t#g)\"/></svg>".utf8))) != nil)
    }

    // MARK: Hostile files are refused, each with its reason

    static let hostile: [String: String] = [
        "script": "<script>",
        "onload": "script (onload)",
        "external-href": "points outside its file",
        "external-url": "points outside its file",
        "local-file-href": "points outside its file",
        "image": "loads another picture",
        "foreign-object": "<foreignObject>",
        "billion-laughs": "DOCTYPE",
        "external-entity": "DOCTYPE",
        "undeclared-entity": "&nbsp;",
        "stylesheet-pi": "processing instruction",
        "style-sheet": "<style>",
        "style-attr-url": "points outside its file",
        "link": "link",
        "use-external": "<use>",
        "animate": "moves",
        "filter": "filter",
        "cdata": "CDATA",
        "not-svg": "isn't an SVG",
        "huge-size": "larger than 4096",
        "huge-number": "number larger",
        "cut-short": "cut short",
    ]

    @Test func everyHostileFixtureIsRefusedWithItsReason() throws {
        let names = try Self.names("hostile")
        #expect(Set(names) == Set(Self.hostile.keys))
        for name in names {
            switch PartSVG.result(try Self.fixture("hostile", name)) {
            case .success: Issue.record("\(name) was drawn")
            case .failure(let refusal):
                #expect(refusal.reason.contains(Self.hostile[name] ?? "?"), "\(name): \(refusal.reason)")
            }
        }
    }

    @Test func useEvenInsideTheFileIsNotDrawnYet() {
        let result = PartSVG.result(Data(##"<svg viewBox="0 0 10 10"><defs><rect id="r" width="5" height="5"/></defs><use href="#r"/></svg>"##.utf8))
        guard case .failure(let refusal) = result else { Issue.record("drawn"); return }
        #expect(refusal.reason.contains("<use>"))
    }

    @Test func wordsAreRefusedWithWhereToPutThem() {
        guard case .failure(let refusal) = PartSVG.result(Data(#"<svg viewBox="0 0 10 10"><text>hi</text></svg>"#.utf8)) else {
            Issue.record("drawn"); return
        }
        #expect(refusal.reason.contains("put words in the tree"))
    }

    // MARK: Limits, in linear time

    static func time(_ data: Data) -> (Result<PartSVG, PartSVG.Refusal>, Double) {
        let start = DispatchTime.now().uptimeNanoseconds
        let result = PartSVG.result(data)
        return (result, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9)
    }

    /// Hostile shapes of file at the most bytes allowed. Each is refused, and none takes long.
    static func floods() -> [(String, Data, String)] {
        let cap = PartSVG.Limits.bytes
        func filled(_ head: String, _ unit: String, _ tail: String = "") -> Data {
            var text = head
            let count = (cap - head.utf8.count - tail.utf8.count) / unit.utf8.count
            text += String(repeating: unit, count: count) + tail
            return Data(text.utf8)
        }
        return [
            ("deep nesting", filled("<svg>", "<g>"), "nest more than"),
            ("many elements", filled("<svg>", "<g/>", "</svg>"), "more than 10000 elements"),
            ("unclosed comment", filled("<svg><!--", "-"), "cut short"),
            ("unclosed attribute", filled("<svg a=\"", "x"), "cut short"),
            ("many path commands", filled("<svg><path d=\"M0 0", "L1 1", "\"/></svg>"), "longer than"),
            ("long name", filled("<svg><", "g"), "name longer"),
            ("many ampersands", filled("<svg><title>", "&amp;"), "cut short"),
            ("over the cap", Data(repeating: UInt8(ascii: " "), count: cap + 1), "over the 512 KB"),
        ]
    }

    @Test func floodsAreRefusedQuickly() {
        for (name, data, reason) in Self.floods() {
            let (result, seconds) = Self.time(data)
            switch result {
            case .success: Issue.record("\(name) was drawn")
            case .failure(let refusal): #expect(refusal.reason.contains(reason), "\(name): \(refusal.reason)")
            }
            // A debug build reads 512 KB well within this; a quadratic reader would take minutes.
            #expect(seconds < 2, "\(name) took \(seconds) s")
        }
    }

    /// Found by the fuzzer: a fill's fallback was read as another paint, so `url(#a)url(#a)…` recursed once per
    /// reference (quadratic, and deep enough to end the stack). A fallback is a color now.
    @Test func chainedReferencesAreRefusedQuickly() {
        for attribute in ["fill", "clip-path", "stroke"] {
            let chain = String(repeating: "url(#a)", count: 17_000)
            let data = Data("<svg viewBox=\"0 0 1 1\"><rect width=\"1\" height=\"1\" \(attribute)=\"\(chain)\"/></svg>".utf8)
            let (result, seconds) = Self.time(data)
            if case .success = result, attribute != "clip-path" { Issue.record("\(attribute) drawn") }
            #expect(seconds < 0.5, "\(attribute) took \(seconds) s")
        }
        let fallback = try? PartSVG.read(Data(##"<svg viewBox="0 0 1 1"><rect width="1" height="1" fill="url(#missing) #00ff00"/></svg>"##.utf8))
        guard case .shape(let shape)? = fallback?.items.first else { Issue.record("no shape"); return }
        #expect(shape.fill == .color(PartSVG.RGBA(0, 1, 0)))
    }

    @Test func pathCommandsAreCappedAcrossTheFile() {
        let path = "<path d=\"M0 0" + String(repeating: " L1 1", count: 9_000) + "\"/>"
        let data = Data(("<svg viewBox=\"0 0 1 1\">" + String(repeating: path, count: 6) + "</svg>").utf8)
        guard case .failure(let refusal) = PartSVG.result(data) else { Issue.record("drawn"); return }
        #expect(refusal.reason.contains("path commands"))
    }

    @Test func timeGrowsLinearly() {
        // The same well formed picture at a quarter and at all of the cap: about four times the time, not sixteen.
        func picture(_ count: Int) -> Data {
            Data(("<svg viewBox=\"0 0 100 100\">" + String(repeating: "<rect x=\"1\" y=\"2\" width=\"3\" height=\"4\" fill=\"#123456\"/>", count: count) + "</svg>").utf8)
        }
        _ = PartSVG.result(picture(100))
        let small = (0..<3).map { _ in Self.time(picture(2_000)).1 }.min()!
        let large = (0..<3).map { _ in Self.time(picture(8_000)).1 }.min()!
        #expect(large < small * 10, "2,000 rects: \(small) s, 8,000: \(large) s")
    }

    // MARK: What drawing costs (security review, 2026-11-18): each found by timing a file inside the read caps

    /// A clip of 4,000 commands used 7,000 times drew 28 million segments: each use now counts.
    @Test func aClipCountsEachTimeItIsUsed() {
        let clip = "<clipPath id=\"c\"><path d=\"M0 0" + String(repeating: " L1 1", count: 4_000) + "\"/></clipPath>"
        let uses = String(repeating: "<rect width=\"1\" height=\"1\" clip-path=\"url(#c)\"/>", count: 20)
        guard case .failure(let refusal) = PartSVG.result(Data(("<svg viewBox=\"0 0 1 1\">" + clip + uses + "</svg>").utf8)) else {
            Issue.record("drawn"); return
        }
        #expect(refusal.reason.contains("a clip counts each time it is used"))
        #expect((try? PartSVG.read(Data(("<svg viewBox=\"0 0 1 1\">" + clip + String(uses.prefix(uses.count / 2)) + "</svg>").utf8))) != nil)
    }

    /// 4,900 see-through groups took 2.3 s at 256 px: each is a layer the size of the picture.
    @Test func seeThroughGroupsAreCapped() {
        func groups(_ count: Int) -> Data {
            Data(("<svg viewBox=\"0 0 1 1\">" + String(repeating: "<g opacity=\".5\"><rect width=\"1\" height=\"1\"/></g>", count: count) + "</svg>").utf8)
        }
        #expect((try? PartSVG.read(groups(PartSVG.Limits.layers))) != nil)
        guard case .failure(let refusal) = PartSVG.result(groups(PartSVG.Limits.layers + 1)) else { Issue.record("drawn"); return }
        #expect(refusal.reason.contains("see-through"))
        // A shape with a fill and a stroke seen through one opacity is a layer too.
        let shapes = Data(("<svg viewBox=\"0 0 1 1\">" + String(repeating: "<rect width=\"1\" height=\"1\" stroke=\"red\" opacity=\".5\"/>", count: 65) + "</svg>").utf8)
        #expect(throws: PartSVG.Refusal.self) { try PartSVG.read(shapes) }
    }

    /// V1.6 security audit: 30 see-through groups inside one another (794 bytes) held 30 full-size layers at once,
    /// 2 GB at 4096 px. They nest at most `layerDepth` deep; side by side they still count to `layers`.
    @Test func seeThroughGroupsNestOnlyALittle() {
        func nested(_ depth: Int) -> Data {
            Data(("<svg viewBox=\"0 0 1 1\">" + String(repeating: "<g opacity=\".99\">", count: depth) + "<rect width=\"1\" height=\"1\"/>"
                  + String(repeating: "</g>", count: depth) + "</svg>").utf8)
        }
        #expect((try? PartSVG.read(nested(PartSVG.Limits.layerDepth))) != nil)
        guard case .failure(let refusal) = PartSVG.result(nested(PartSVG.Limits.layerDepth + 1)) else { Issue.record("drawn"); return }
        #expect(refusal.reason.contains("deep"))
        #expect((try? PartSVG.read(nested(30))) == nil)
        // A filled and stroked shape seen through one opacity is a layer too, and counts as one more deep.
        let shape = "<rect width=\"1\" height=\"1\" stroke=\"red\" opacity=\".5\"/>"
        let inner = Data(("<svg viewBox=\"0 0 1 1\">" + String(repeating: "<g opacity=\".9\">", count: PartSVG.Limits.layerDepth) + shape
                          + String(repeating: "</g>", count: PartSVG.Limits.layerDepth) + "</svg>").utf8)
        #expect(throws: PartSVG.Refusal.self) { try PartSVG.read(inner) }
        // Plain groups (no opacity) nest as deep as the reader allows.
        let plain = Data(("<svg viewBox=\"0 0 1 1\">" + String(repeating: "<g>", count: 20) + "<rect width=\"1\" height=\"1\"/>"
                          + String(repeating: "</g>", count: 20) + "</svg>").utf8)
        #expect((try? PartSVG.read(plain)) != nil)
    }

    /// 7,500 lines of 100,000 dashes each took 62 s: the whole file shares one count of dashes.
    @Test func dashesAreCountedAcrossTheFile() throws {
        let line = "<path d=\"M0 0L9999999 0\" stroke=\"red\" stroke-dasharray=\"100\"/>"
        let picture = try PartSVG.read(Data(("<svg viewBox=\"0 0 10 10\">" + String(repeating: line, count: 50) + "</svg>").utf8))
        let dashed = picture.items.filter { if case .shape(let shape) = $0 { !shape.dashes.isEmpty } else { false } }
        // "100" is "100 100": 50,000 dashes a line, so two lines spend the count.
        #expect(dashed.count == 2)
        #expect(picture.items.count == 50)
    }

    @Test func dashesTooFineForTheirLengthAreDrawnAsALine() throws {
        let picture = try PartSVG.read(Data(#"<svg viewBox="0 0 10 10"><path d="M0 0 L1000000 0" stroke="red" stroke-dasharray="0.001"/></svg>"#.utf8))
        guard case .shape(let shape) = try #require(picture.items.first) else { Issue.record("no shape"); return }
        #expect(shape.dashes.isEmpty)
    }
}
