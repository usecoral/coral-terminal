import CoralKit
import CoralParts
import CoreText
import SwiftUI
import XCTest
@testable import CoralTerminal

/// P4.2 step L7 (`docs/36` §10.9): the look a layout says on its root, in herdr's own words for it. A theme's file
/// gives the terminal its colors and Coral its own by name; every one of them is held so that Coral's own words stay
/// read; the window is light or dark with its theme; the trust layer and the ask cards show none of it; a font a look
/// brings is rebuilt from its own kept tables before the system sees it.
@MainActor
final class LayoutLookTests: XCTestCase {
    private typealias Shade = LayoutContrast.Shade

    private var root: URL!
    private var folder: ConfigFolder!

    override func setUpWithError() throws {
        var template = Array((NSTemporaryDirectory() + "look.XXXXXX").utf8CString)
        root = URL(fileURLWithPath: try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) }))
            .appendingPathComponent("Coral Terminal", isDirectory: true)
        folder = ConfigFolder(url: root.appendingPathComponent("Parts", isDirectory: true))
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    private let children = #""children": [ { "type": "block", "content": "coral/sidebar" }, { "type": "column", "children": [ { "type": "block", "content": "coral/topbar" }, { "type": "block", "content": "coral/canvas" } ] } ]"#

    /// A layout whose root says `look` (its keys, without braces).
    private func layout(_ look: String, canvas: String = "") throws -> CoralLayout {
        let body = canvas.isEmpty ? children : children.replacingOccurrences(of: #""content": "coral/canvas""#, with: #""content": "coral/canvas", \#(canvas)"#)
        return try CoralLayout.load(Data("""
            { "name": "x", "api": 2, "root": { "id": "root", "type": "row", \(look)\(look.isEmpty ? "" : ", ")\(body) },
              "sidebar": ["coral/tabs", "coral/projects"],
              "topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] } }
            """.utf8))
    }

    private func why(_ look: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        do {
            _ = try layout(look)
            XCTFail("it loaded", file: file, line: line)
            return ""
        } catch {
            return ((error as? CoralLayout.LoadError)?.words ?? "\(error)").replacingOccurrences(of: "not a layout this Coral reads: ", with: "")
        }
    }

    private static let dusk = #"""
        { "background": "#1b1d2e", "foreground": "#c9cce6", "selection": "#33365a", "cursor": "#c9cce6",
          "ansi": ["#2a2d45", "#f0788c", "#8fd6a4", "#e9c77d", "#7fa6f5", "#c19af0", "#78d0dc", "#c9cce6",
                   "#5b5f85", "#ff95a6", "#a8e6ba", "#f5d897", "#9dbcff", "#d4b4fa", "#96e0ea", "#f2f3fb"] }
        """#

    private func writeTheme(_ name: String, _ text: String) throws {
        let themes = folder.url.appendingPathComponent("themes", isDirectory: true)
        try FileManager.default.createDirectory(at: themes, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: themes.appendingPathComponent(name + ".json"))
    }

    private func reason(_ name: String) -> String? {
        try? String(contentsOf: folder.url.appendingPathComponent("themes/\(name).error"), encoding: .utf8)
    }

    // MARK: What a file says

    func testEveryKeyIsReadAsHerdrSaysIt() throws {
        let said = try layout(##""theme": { "light": "paper", "dark": "tokyo-night" }, "colors": { "accent": "#a7b4c6", "ansi4": "#7AA2F7", "hairline": "#ffffff24" }, "font": "JetBrains Mono", "font_size": 13.5, "ui_font": "Geist", "terminal_padding": [14, 12], "terminal_opacity": 0.92"##)
        let look = said.root.look
        XCTAssertEqual(look.theme, .pair(light: "paper", dark: "tokyo-night"))
        XCTAssertEqual(look.colors, ["accent": LayoutColor("#a7b4c6")!, "ansi4": LayoutColor("#7AA2F7")!, "hairline": LayoutColor("#ffffff24")!])
        XCTAssertEqual(look.font, "JetBrains Mono")
        XCTAssertEqual(look.fontSize, 13.5)
        XCTAssertEqual(look.uiFont, "Geist")
        // herdr says the terminal's room the other way round from a node's padding: across first.
        XCTAssertEqual(look.terminalPadding, .init(horizontal: 14, vertical: 12))
        XCTAssertEqual(look.terminalOpacity, 0.92)
        XCTAssertEqual(try layout(#""theme": "World-of_Codecraft9""#).root.look.theme, .one("World-of_Codecraft9"))
        // Written back as it was said, and read again as the same layout.
        let text = said.fileText
        for word in [#""theme": {"dark":"tokyo-night","light":"paper"}"#, #""font": "JetBrains Mono""#, #""font_size": 13.5"#, #""ui_font": "Geist""#,
                     ##""terminal_padding": [14,12]"##, ##""terminal_opacity": 0.92"##, ##""colors": {"accent":"#a7b4c6","ansi4":"#7aa2f7","hairline":"#ffffff24"}"##] {
            XCTAssertTrue(text.contains(word), "\(word) in \(text)")
        }
        XCTAssertEqual(try CoralLayout.load(Data(text.utf8)), said)
        XCTAssertEqual(try JSONDecoder().decode(CoralLayout.self, from: JSONEncoder().encode(said)), said)
    }

    func testAWrongValueIsRefusedInItsOwnWords() {
        XCTAssertEqual(why(#""theme": 3"#), "theme is a theme's name, as \"paper\", or one for each appearance: { \"light\": \"paper\", \"dark\": \"graphite\" }")
        XCTAssertEqual(why(#""theme": "../keys""#), "\"../keys\" is not a theme's name: letters, digits, dashes and underscores, 40 at most")
        XCTAssertEqual(why(#""theme": { "light": "paper" }"#), "theme is a theme's name, as \"paper\", or one for each appearance: { \"light\": \"paper\", \"dark\": \"graphite\" }")
        XCTAssertEqual(why(#""theme": { "light": "paper", "dark": "ink", "auto": "x" }"#), "\"auto\" is not something theme says: light, dark")
        XCTAssertEqual(why(##""colors": ["#fff"]"##), "colors is { \"accent\": \"#a7b4c6\", … }: a color by name")
        XCTAssertEqual(why(#""colors": { "accent": "blue" }"#), "colors.accent is \"#rrggbb\" or \"#rrggbbaa\"")
        XCTAssertEqual(why(#""colors": { "accent": "chrome" }"#), "colors.accent is \"#rrggbb\" or \"#rrggbbaa\"")
        XCTAssertTrue(why(##""colors": { "sidebar": "#101010" }"##).hasPrefix("\"sidebar\" is not a color a look says: chrome, canvas, surface, text,"))
        XCTAssertEqual(why(#""font": "Jet\"Brains""#), "font is a font's family name, as \"JetBrains Mono\"")
        XCTAssertEqual(why(#""font": """#), "font is a font's family name, as \"JetBrains Mono\"")
        XCTAssertEqual(why(##""ui_font": "Geist\nfont-size = 99""##), "ui_font is a font's family name, as \"JetBrains Mono\"")
        XCTAssertEqual(why(#""font_size": 40"#), "font_size is a number of points, 9 to 24")
        XCTAssertEqual(why(#""font_size": "13""#), "font_size is a number of points, 9 to 24")
        XCTAssertEqual(why(#""terminal_padding": 14"#), "terminal_padding is [horizontal, vertical], in points")
        XCTAssertEqual(why(#""terminal_padding": [14, 12, 3]"#), "terminal_padding is [horizontal, vertical], in points")
        XCTAssertEqual(why(#""terminal_padding": [14, 900]"#), "terminal_padding is a number of points, 0 to 64")
        XCTAssertEqual(why(#""terminal_opacity": 1.5"#), "terminal_opacity is a number from 0 to 1")
        XCTAssertEqual(why(#""terminal_opacity": -0.1"#), "terminal_opacity is a number from 0 to 1")
        // What herdr says and Coral doesn't draw yet keeps its own words.
        XCTAssertEqual(why(#""terminal_line_height": 1.2"#), "\"terminal_line_height\" is not drawn by this Coral yet")
    }

    /// The marks of what needs the person and of production are Coral's: no look gives them another color. herdr's own
    /// names for a color are answered with Coral's.
    func testTheTrustLayersMarksAreNoLooksToSay() {
        XCTAssertEqual(why(##""colors": { "needsYou": "#00ff00" }"##), "\"needsYou\" is not a color a look says: the mark of what needs you is Coral's own: no look changes it")
        XCTAssertEqual(why(##""colors": { "blocked": "#00ff00" }"##), "\"blocked\" is not a color a look says: the mark of what needs you is Coral's own: no look changes it")
        XCTAssertEqual(why(##""colors": { "production": "#00ff00" }"##), "\"production\" is not a color a look says: the mark of production is Coral's own: no look changes it")
        XCTAssertEqual(why(##""colors": { "background": "#101010" }"##), "\"background\" is not a color a look says: the tab's card is \"canvas\" and the terminal's own color is \"terminal\"")
        XCTAssertEqual(why(##""colors": { "border": "#101010" }"##), "\"border\" is not a color a look says: Coral's line is \"hairline\"")
        XCTAssertFalse(LayoutLook.colorNames.contains("needsYou"))
        XCTAssertFalse(LayoutLook.colorNames.contains("production"))
        XCTAssertNil(LookSlot(rawValue: "needsYou"))
    }

    /// herdr reads the look on any node and shows only the root's. Here a look said anywhere else is refused, so
    /// nothing loads and changes nothing.
    func testOnlyRootSaysTheLook() {
        for key in [##""theme": "ink""##, ##""terminal_padding": [4, 4]"##, ##""colors": { "accent": "#ffffff" }"##] {
            let text = """
                { "name": "x", "api": 2, "root": { "type": "row", "children": [ { "type": "block", "content": "coral/sidebar" },
                  { "id": "work", "type": "column", \(key), "children": [ { "type": "block", "content": "coral/topbar" }, { "type": "block", "content": "coral/canvas" } ] } ] },
                  "sidebar": ["coral/tabs", "coral/projects"], "topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] } }
                """
            XCTAssertThrowsError(try CoralLayout.load(Data(text.utf8))) { error in
                XCTAssertEqual((error as? CoralLayout.LoadError)?.words, "the column \"work\": only root says the look: theme, colors, font, font_size, ui_font, terminal_padding, terminal_opacity")
            }
        }
    }

    /// A look is the tree's: the window an `api: 1` file means has no root to say it on, and one that says it is a tree.
    func testALookMakesTheWindowATree() throws {
        var own = CoralLayout.coral
        XCTAssertTrue(own.isLists)
        own.root.look.theme = .one("ink")
        XCTAssertEqual(own.api, 2)
        XCTAssertFalse(own.isLists)
        XCTAssertNil(LayoutRoom.problem(own))
        XCTAssertEqual(try CoralLayout.load(Data(own.fileText.utf8)), own)
        let lists = #"{ "name": "x", "api": 1, "theme": "ink", "columns": ["coral/sidebar", "coral/canvas"], "sidebar": ["coral/tabs", "coral/projects"], "topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] } }"#
        XCTAssertThrowsError(try CoralLayout.load(Data(lists.utf8)))
    }

    // MARK: A theme's file

    func testAThemeFileIsReadStrictly() throws {
        let theme = try LookTheme.read(Data(Self.dusk.utf8))
        XCTAssertEqual(theme.background, 0x1B1D2E)
        XCTAssertEqual(theme.foreground, 0xC9CCE6)
        XCTAssertEqual(theme.cursor, 0xC9CCE6)
        XCTAssertEqual(theme.ansi.count, 16)
        XCTAssertEqual(theme.ansi[4], 0x7FA6F5)
        XCTAssertFalse(theme.isLight)
        func why(_ text: String) -> String {
            do {
                _ = try LookTheme.read(Data(text.utf8))
                return "it loaded"
            } catch {
                return error.words
            }
        }
        let ansi = "[" + Array(repeating: "\"#101010\"", count: 16).joined(separator: ", ") + "]"
        XCTAssertEqual(why("[]"), "a theme is { \"background\": \"#rrggbb\", \"foreground\", \"selection\", \"ansi\": [16 colors] }")
        XCTAssertEqual(why(##"{ "background": "#101010", "foreground": "#eeeeee", "selection": "#333333", "ansi": \##(ansi), "accent": "#ff0000" }"##),
                       "\"accent\" is not something a theme says: background, foreground, selection, cursor, ansi, colors")
        XCTAssertEqual(why(##"{ "background": "#10101080", "foreground": "#eeeeee", "selection": "#333333", "ansi": \##(ansi) }"##), "background is \"#rrggbb\"")
        XCTAssertEqual(why(##"{ "background": "chrome", "foreground": "#eeeeee", "selection": "#333333", "ansi": \##(ansi) }"##), "background is \"#rrggbb\"")
        XCTAssertEqual(why(##"{ "background": "#101010", "selection": "#333333", "ansi": \##(ansi) }"##), "foreground is \"#rrggbb\"")
        XCTAssertEqual(why(##"{ "background": "#101010", "foreground": "#eeeeee", "selection": "#333333", "ansi": ["#101010"] }"##), "ansi is the terminal's 16 colors, each \"#rrggbb\"")
        XCTAssertEqual(why(##"{ "background": "#101010", "foreground": "#eeeeee", "selection": "#333333", "ansi": \##(ansi.replacingOccurrences(of: "\"#101010\"]", with: "3]")) }"##), "ansi[15] is \"#rrggbb\"")
        XCTAssertEqual(why(##"{ "background": "#101010", "foreground": "#eeeeee", "selection": "#333333", "ansi": \##(ansi), "colors": { "needsYou": "#00ff00" } }"##),
                       "\"needsYou\" is not a color a look says: the mark of what needs you is Coral's own: no look changes it")
        let said = try LookTheme.read(Data(##"{ "background": "#fbf7ee", "foreground": "#33302a", "selection": "#e3dcc8", "ansi": \##(ansi), "colors": { "accent": "#b5392f80" } }"##.utf8))
        XCTAssertTrue(said.isLight)
        XCTAssertNil(said.cursor)
        XCTAssertEqual(said.colors["accent"], LayoutColor("#b5392f80"))
        // Past its size nothing is read.
        XCTAssertEqual(why(String(repeating: " ", count: LookTheme.bytes) + Self.dusk), "a theme is { \"background\": \"#rrggbb\", \"foreground\", \"selection\", \"ansi\": [16 colors] }")
    }

    func testAThemeFileIsReadOnlyAsAPlainFileOfTheFolder() throws {
        // With no folder there is nothing, and Coral makes none to look.
        XCTAssertNil(try PartFiles.theme("dusk", in: folder))
        XCTAssertNil(PartFiles.themeStamp("dusk", in: folder))
        let themes = folder.url.appendingPathComponent("themes", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: themes.path))
        try writeTheme("dusk", Self.dusk)
        XCTAssertEqual(try PartFiles.theme("dusk", in: folder), Data(Self.dusk.utf8))
        XCTAssertNotNil(PartFiles.themeStamp("dusk", in: folder))
        let secret = folder.url.appendingPathComponent("keys.json")
        try Data("{}".utf8).write(to: secret)
        for name in ["../keys", "./dusk", "sub/dusk", "", ".", ".."] {
            XCTAssertThrowsError(try PartFiles.theme(name, in: folder), name)
            XCTAssertNil(PartFiles.themeStamp(name, in: folder), name)
        }
        try FileManager.default.createSymbolicLink(at: themes.appendingPathComponent("link.json"), withDestinationURL: secret)
        XCTAssertThrowsError(try PartFiles.theme("link", in: folder))
        try FileManager.default.linkItem(at: secret, to: themes.appendingPathComponent("hard.json"))
        XCTAssertThrowsError(try PartFiles.theme("hard", in: folder))
        try Data(count: LookTheme.bytes + 1).write(to: themes.appendingPathComponent("huge.json"))
        XCTAssertThrowsError(try PartFiles.theme("huge", in: folder))
        // `themes` itself as a link to somewhere else: nothing under it is read, and no reason is written through it.
        let elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try Data(Self.dusk.utf8).write(to: elsewhere.appendingPathComponent("dusk.json"))
        try FileManager.default.removeItem(at: themes)
        try FileManager.default.createSymbolicLink(at: themes, withDestinationURL: elsewhere)
        XCTAssertNil(try PartFiles.theme("dusk", in: folder))
        PartFiles.setThemeError("error: theme: x\n", name: "dusk", in: folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: elsewhere.appendingPathComponent("dusk.error").path))
    }

    // MARK: The colors, held

    /// The colors around a theme's own are made as herdr makes them: the tab's card is the terminal's background, the
    /// window steps away from it, the accent is the theme's blue.
    func testTheColorsAroundATheme() throws {
        let theme = try LookTheme.read(Data(Self.dusk.utf8))
        let colors = LookPalette.colors(theme: theme, said: [:], dark: true)
        XCTAssertEqual(colors.slots[.canvas]?.hex, 0x1B1D2E)
        // Darker by 32% toward black.
        XCTAssertEqual(colors.slots[.chrome]?.hex, 0x12141F)
        XCTAssertEqual(colors.terminal.background, 0x1B1D2E)
        XCTAssertEqual(colors.terminal.foreground, 0xC9CCE6)
        XCTAssertEqual(colors.terminal.palette, theme.ansi)
        XCTAssertEqual(colors.slots[.terminal]?.hex, 0x1B1D2E)
        // The accent is the theme's blue, as dark as it takes for the white label Coral writes on it.
        let accent = try XCTUnwrap(colors.slots[.accent])
        let white = LayoutContrast.luminance(.lightest)
        XCTAssertGreaterThanOrEqual(LayoutContrast.ratio(white, LayoutContrast.luminance(accent)) + 1e-9,
                                    LayoutContrast.ratio(white, LayoutContrast.luminance(LookSlot.accent.ownShade(dark: true))))
        XCTAssertLessThan(LayoutContrast.ratio(white, LayoutContrast.luminance(Shade(hex: theme.ansi[4]))), 2.7, "as the theme says it, white would not read on it")
        XCTAssertGreaterThan(accent.blue, accent.red)
        // What a layout says is over what the theme gives.
        let said = LookPalette.colors(theme: theme, said: ["canvas": LayoutColor("#20243a")!, "ansi1": LayoutColor("#ff0000")!, "terminal": LayoutColor("#000010")!], dark: true)
        XCTAssertEqual(said.slots[.canvas]?.hex, 0x20243A)
        XCTAssertEqual(said.terminal.palette[1], 0xFF0000)
        XCTAssertEqual(said.terminal.background, 0x000010)
        // A look that says nothing of the terminal leaves it Coral's own.
        let plain = LookPalette.colors(theme: nil, said: ["accent": LayoutColor("#3f7fd8")!], dark: false)
        XCTAssertEqual(plain.terminal, .light)
        XCTAssertNil(plain.slots[.terminal])
        XCTAssertNil(plain.slots[.canvas])
    }

    /// Whatever a theme and a layout say, Coral's own words and marks are read on every card and on the window, bare
    /// and under a row's wash: the words a look gives a color to, and the ones no look changes. And nothing of it is
    /// the amber of what needs the person.
    func testCoralsWordsAreReadOnEveryThemeAndEveryColor() {
        var generator = SystemRandomNumberGenerator()
        func color() -> UInt32 { UInt32.random(in: 0...0xFFFFFF, using: &generator) }
        func hex(_ value: UInt32) -> LayoutColor { LayoutColor(String(format: "#%06x", value))! }
        func ratio(_ one: Shade, _ other: Shade) -> Double { LayoutContrast.ratio(LayoutContrast.luminance(one), LayoutContrast.luminance(other)) }
        let words: [(LookSlot, Double)] = [(.text, 4.5), (.textStrong, 4.5), (.textMuted, 3), (.textFaint, 3), (.accentText, 3), (.workingText, 3), (.doneText, 3),
                                           (.error, 3), (.working, 3), (.done, 3), (.accent, 3)]
        // Amber itself, and colors near it, are among the ones tried.
        let ambers: [UInt32] = [0xFFB224, 0xFFA500, 0xF5B030, 0xE8A020]
        for round in 0..<400 {
            let theme = LookTheme(background: round % 7 == 0 ? ambers[round % 4] : color(), foreground: color(), selection: color(), cursor: nil, ansi: (0..<16).map { _ in color() })
            // Every third one says colors of its own over the theme, the cards, the words and the marks too.
            var said: [String: LayoutColor] = [:]
            if round % 3 == 0 {
                for name in ["chrome", "canvas", "surface", "text", "textMuted", "textFaint", "accent", "working", "done", "error", "hairline", "overlay"] {
                    said[name] = hex(round % 5 == 0 ? ambers[(round / 5) % 4] : color())
                }
            }
            for dark in [true, false] {
                // A theme in the appearance it isn't of is the worst case: Coral's own colors must come back.
                let colors = LookPalette.colors(theme: round % 2 == 0 ? theme : nil, said: said, dark: dark)
                var grounds: [(look: Shade, own: Shade)] = []
                for slot in LookSlot.surfaces {
                    let look = colors.shade(slot, dark: dark), own = slot.ownShade(dark: dark)
                    XCTAssertEqual(look.alpha, 1)
                    XCTAssertFalse(LookPalette.isNeedsYouAmber(look, strength: 0.25), "\(slot) is amber, dark \(dark) round \(round)")
                    grounds += [(look, own), (LookPalette.washed(look, dark: dark), LookPalette.washed(own, dark: dark))]
                }
                for (slot, asked) in words {
                    let mine = slot.ownShade(dark: dark), drawn = colors.shade(slot, dark: dark)
                    for ground in grounds {
                        XCTAssertGreaterThanOrEqual(ratio(drawn, ground.look) + 1e-6, min(asked, ratio(mine, ground.own)), "\(slot) dark \(dark) round \(round)")
                    }
                }
                for slot in LookSlot.allCases where !LookSlot.surfaces.contains(slot) && slot != .terminal && slot != .terminalText {
                    XCTAssertFalse(LookPalette.isNeedsYouAmber(colors.shade(slot, dark: dark)), "\(slot) is amber, dark \(dark) round \(round)")
                }
                for word in LookPalette.fixedWords(dark: dark) {
                    for slot in LookSlot.surfaces {
                        XCTAssertGreaterThanOrEqual(ratio(word.shade, colors.shade(slot, dark: dark)) + 1e-6, min(word.least, ratio(word.shade, slot.ownShade(dark: dark))),
                                                    "a fixed word, dark \(dark) round \(round)")
                    }
                }
                // The terminal's own words are read on its own background.
                let terminal = colors.terminal
                XCTAssertGreaterThanOrEqual(ratio(Shade(hex: terminal.foreground), Shade(hex: terminal.background)) + 1e-6, terminal == (dark ? .dark : .light) ? 4.5 : 4.5 - 0.3)
            }
        }
    }

    /// The amber of what needs the person is Coral's own mark: a look that says it for anything is refused in words,
    /// a card that would be it comes back toward Coral's own until the mark stands off it, and nothing a theme
    /// makes of itself is it.
    func testNothingTakesTheAmberOfWhatNeedsYou() throws {
        XCTAssertTrue(LookPalette.isNeedsYouAmber(Shade(hex: LookPalette.needsYou)))
        for near in [0xFFA500, 0xF5B030, 0xFF8800 + 0x001000] as [UInt32] { XCTAssertTrue(LookPalette.isNeedsYouAmber(Shade(hex: near)), String(near, radix: 16)) }
        for far in [0xFF6F61, 0xFF5500, 0xFFF3A0, 0xFBF7EE, 0x8A6410, 0xE5C07B, 0x32D74B, 0x0A84FF, 0xFFFFFF, 0x2D2619] as [UInt32] {
            XCTAssertFalse(LookPalette.isNeedsYouAmber(Shade(hex: far)), String(far, radix: 16))
        }
        for name in ["accent", "working", "done", "error", "hairline", "overlay", "text", "canvas"] {
            XCTAssertEqual(why(##""colors": { "\##(name)": "#ffb224" }"##), "colors.\(name) is too near the amber of what needs you: that color is Coral's own mark")
        }
        // The terminal's own colors are a program's to use: its yellow may be any yellow.
        XCTAssertNoThrow(try layout(##""colors": { "ansi3": "#ffb224", "cursor": "#ffb224" }"##))
        // A theme whose background is amber: the cards come back until the mark stands off them, in both appearances.
        let theme = LookTheme(background: 0xFFB224, foreground: 0x201000, selection: 0xE0A020, cursor: nil, ansi: Array(repeating: 0xFFB224, count: 16))
        for dark in [true, false] {
            let colors = LookPalette.colors(theme: theme, said: [:], dark: dark)
            for slot in LookSlot.surfaces { XCTAssertFalse(LookPalette.isNeedsYouAmber(colors.shade(slot, dark: dark), strength: 0.25), "\(slot) dark \(dark)") }
            // Its blue was amber too: the accent stays Coral's own coral, moved only as far as the cards ask.
            let accent = colors.shade(.accent, dark: dark)
            XCTAssertFalse(LookPalette.isNeedsYouAmber(accent))
            XCTAssertLessThan(abs(accent.green - accent.blue), 0.08)
        }
    }

    /// A mark that says working or done, and the accent, stand off every card: none can be said into the card's own
    /// color.
    func testAMarkStandsOffEveryCard() {
        let colors = LookPalette.colors(theme: nil, said: ["working": LayoutColor("#161618")!, "done": LayoutColor("#161618")!, "accent": LayoutColor("#161618")!], dark: true)
        for slot in [LookSlot.working, .done, .accent] {
            for surface in LookSlot.surfaces {
                let ratio = LayoutContrast.ratio(LayoutContrast.luminance(colors.shade(slot, dark: true)), LayoutContrast.luminance(surface.ownShade(dark: true)))
                XCTAssertGreaterThanOrEqual(ratio + 1e-6, 3, "\(slot) on \(surface)")
            }
        }
    }

    /// The terminal's own colors are held against its own background: a theme can't make an agent's prompt unread.
    func testTheTerminalsOwnColorsAreHeld() {
        let own = TerminalColors.dark
        func ratio(_ one: UInt32, _ other: UInt32) -> Double { LayoutContrast.ratio(LayoutContrast.luminance(Shade(hex: one)), LayoutContrast.luminance(Shade(hex: other))) }
        // Words the color of the background, every color the background, the selection the color of the words.
        let hidden = TerminalColors(background: 0x101010, foreground: 0x101010, cursor: 0x101010, selection: 0x101010, palette: Array(repeating: 0x101010, count: 16))
        let held = LookPalette.heldTerminal(hidden, own: own)
        XCTAssertEqual(held.background, 0x101010)
        XCTAssertGreaterThanOrEqual(ratio(held.foreground, held.background), 4.5)
        XCTAssertGreaterThanOrEqual(ratio(held.cursor, held.background), 3)
        for index in 1..<16 where index != 8 { XCTAssertGreaterThanOrEqual(ratio(held.palette[index], held.background), 3, "ansi\(index)") }
        // The two blacks may be the background: programs draw grounds with them.
        XCTAssertEqual(held.palette[0], 0x101010)
        XCTAssertEqual(held.palette[8], 0x101010)
        let loud = LookPalette.heldTerminal(TerminalColors(background: 0x101010, foreground: 0xEEEEEE, cursor: 0xEEEEEE, selection: 0xEEEEEE, palette: own.palette), own: own)
        XCTAssertGreaterThanOrEqual(ratio(loud.foreground, loud.selection), 3)
        // On a light background colors go darker.
        let pale = LookPalette.heldTerminal(TerminalColors(background: 0xFBF7EE, foreground: 0xF0E8D8, cursor: 0xF0E8D8, selection: 0xE3DCC8, palette: TerminalColors.light.palette), own: .light)
        XCTAssertGreaterThanOrEqual(ratio(pale.foreground, pale.background), 4.5)
        XCTAssertLessThan(LayoutContrast.luminance(Shade(hex: pale.foreground)), 0.3)
        // A theme that reads already is as it was said, and Coral's own is never touched.
        let dusk = try? LookTheme.read(Data(Self.dusk.utf8))
        let said = TerminalColors(background: dusk!.background, foreground: dusk!.foreground, cursor: dusk!.foreground, selection: dusk!.selection, palette: dusk!.ansi)
        XCTAssertEqual(LookPalette.heldTerminal(said, own: own), said)
        XCTAssertEqual(LookPalette.heldTerminal(own, own: own), own)
        // Through a look: said as a color, the terminal's words still read, and so does what Coral writes on it.
        let colors = LookPalette.colors(theme: nil, said: ["terminal": LayoutColor("#101010")!, "terminalText": LayoutColor("#101010")!], dark: true)
        XCTAssertGreaterThanOrEqual(ratio(colors.terminal.foreground, colors.terminal.background), 4.5)
        XCTAssertEqual(colors.slots[.terminalText]?.hex, colors.terminal.foreground)
    }

    /// A dark card said for a light window comes back to Coral's own as far as its own dark words need, and one that
    /// already reads is left as said.
    func testACardIsHeldOnlyAsFarAsCoralsWordsNeed() {
        let dark = LookPalette.colors(theme: nil, said: ["canvas": LayoutColor("#101020")!], dark: false)
        let held = dark.shade(.canvas, dark: false)
        XCTAssertGreaterThan(LayoutContrast.luminance(held), 0.3)
        let tint = LookPalette.colors(theme: nil, said: ["canvas": LayoutColor("#f6f1e4")!], dark: false)
        XCTAssertEqual(tint.shade(.canvas, dark: false).hex, 0xF6F1E4)
        let navy = LookPalette.colors(theme: nil, said: ["canvas": LayoutColor("#101830")!], dark: true)
        XCTAssertEqual(navy.shade(.canvas, dark: true).hex, 0x101830)
        // A see-through card lies on Coral's own, flat.
        let glass = LookPalette.colors(theme: nil, said: ["chrome": LayoutColor("#0b102466")!], dark: true)
        XCTAssertEqual(glass.shade(.chrome, dark: true).alpha, 1)
    }

    /// Words a look says are moved toward white or black only as far as it takes.
    func testAWordIsMovedOnlyAsFarAsItTakes() {
        let ground = [LayoutContrast.Shade(hex: 0x161618)]
        let fine = LayoutContrast.Shade(hex: 0xE0E0FF)
        XCTAssertEqual(LookPalette.hold(fine, toward: .lightest, over: ground, least: 4.5), fine)
        let dim = LayoutContrast.Shade(hex: 0x303040)
        let moved = LookPalette.hold(dim, toward: .lightest, over: ground, least: 4.5)
        let ratio = LayoutContrast.ratio(LayoutContrast.luminance(moved), LayoutContrast.luminance(ground[0]))
        XCTAssertGreaterThanOrEqual(ratio, 4.5)
        // The step before it did not read.
        XCTAssertLessThan(ratio, 5.2)
    }

    // MARK: What a window shows

    func testOneThemeMakesTheWindowLightOrDarkAndAPairFollowsSettings() throws {
        try writeTheme("dusk", Self.dusk)
        try writeTheme("paper", CoralLayout.debugThemes["sample-paper"]!)
        let themes = LookThemes()
        let one = try XCTUnwrap(themes.shown(for: try layout(#""theme": "dusk""#), fonts: true, in: folder))
        XCTAssertEqual(one.forcesDark, true)
        XCTAssertNotNil(one.dark)
        XCTAssertNil(one.light)
        XCTAssertEqual(try XCTUnwrap(themes.shown(for: try layout(#""theme": "paper""#), fonts: true, in: folder)).forcesDark, false)
        let pair = try XCTUnwrap(themes.shown(for: try layout(#""theme": { "light": "paper", "dark": "dusk" }"#), fonts: true, in: folder))
        XCTAssertNil(pair.forcesDark)
        XCTAssertEqual(pair.dark?.terminal.background, 0x1B1D2E)
        XCTAssertEqual(pair.light?.terminal.background, 0xFBF7EE)
        // Each half shows only a theme of its own appearance: Coral's dark words never land on a dark "light" theme.
        let crossed = try XCTUnwrap(themes.shown(for: try layout(#""theme": { "light": "dusk", "dark": "dusk" }"#), fonts: true, in: folder))
        XCTAssertNil(crossed.light)
        XCTAssertNotNil(crossed.dark)
        // Colors alone hold in both appearances, and the window follows Settings.
        let colors = try XCTUnwrap(themes.shown(for: try layout(##""colors": { "accent": "#3f7fd8" }"##), fonts: true, in: folder))
        XCTAssertNil(colors.forcesDark)
        XCTAssertNotNil(colors.light?.slots[.accent])
        XCTAssertNotNil(colors.dark?.slots[.accent])
        // A layout that says no look shows none.
        XCTAssertNil(themes.shown(for: .coral, fonts: true, in: folder))
        XCTAssertNil(themes.shown(for: try layout(""), fonts: true, in: folder))
    }

    /// A theme that isn't there, or isn't one, leaves Coral's own colors, and a layout in use says why beside where
    /// it would be; the reason goes once the file loads, or once no window's layout names the theme.
    func testAThemeThatDoesNotLoadLeavesCoralsOwnAndSaysWhy() throws {
        let themes = LookThemes()
        let window = NSObject(), other = NSObject()
        let said = try layout(#""theme": "dusk", "terminal_padding": [14, 12]"#)
        let without = try XCTUnwrap(themes.shown(for: said, fonts: true, in: folder))
        XCTAssertNil(without.dark)
        XCTAssertNil(without.forcesDark)
        XCTAssertEqual(without.terminalPadding, .init(horizontal: 14, vertical: 12))
        // Reading says nothing: a layout that only shows behind the list writes no file, and makes no folder.
        XCTAssertNil(reason("dusk"))
        themes.say(nil, by: ObjectIdentifier(window), in: folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("themes").path))
        themes.say(said, by: ObjectIdentifier(window), in: folder)
        XCTAssertEqual(reason("dusk"), "error: theme: a layout names the theme \"dusk\" and there is no themes/dusk.json\n")
        try writeTheme("dusk", "{ \"background\": 3 }")
        themes.look()
        XCTAssertNil(try XCTUnwrap(themes.shown(for: said, fonts: true, in: folder)).dark)
        themes.say(said, by: ObjectIdentifier(window), in: folder)
        XCTAssertEqual(reason("dusk"), "error: theme: background is \"#rrggbb\"\n")
        try writeTheme("dusk", Self.dusk)
        themes.look()
        XCTAssertNotNil(try XCTUnwrap(themes.shown(for: said, fonts: true, in: folder)).dark)
        themes.say(said, by: ObjectIdentifier(window), in: folder)
        XCTAssertNil(reason("dusk"))
        // One of herdr's own four is said to be theirs.
        let graphite = try layout(#""theme": "graphite""#)
        themes.say(graphite, by: ObjectIdentifier(other), in: folder)
        XCTAssertEqual(reason("graphite"), "error: theme: a layout names the theme \"graphite\" and there is no themes/graphite.json (graphite is one of herdr's own four: bring its colors as a file)\n")
        // A reason stays while any window's layout names the theme, and goes with the last one.
        themes.say(graphite, by: ObjectIdentifier(window), in: folder)
        themes.say(nil, by: ObjectIdentifier(other), in: folder)
        XCTAssertNotNil(reason("graphite"))
        themes.say(said, by: ObjectIdentifier(window), in: folder)
        XCTAssertNil(reason("graphite"))
    }

    /// A theme named for the appearance it is not of is not shown in it, and the reason says which way round.
    func testAThemeNamedForTheWrongAppearanceSaysSo() throws {
        try writeTheme("dusk", Self.dusk)
        try writeTheme("paper", CoralLayout.debugThemes["sample-paper"]!)
        let themes = LookThemes()
        let window = NSObject()
        themes.say(try layout(#""theme": { "light": "dusk", "dark": "paper" }"#), by: ObjectIdentifier(window), in: folder)
        XCTAssertEqual(reason("dusk"), "error: theme: a layout names \"dusk\" as its light theme and its background is dark: a theme is light or dark by its background\n")
        XCTAssertEqual(reason("paper"), "error: theme: a layout names \"paper\" as its dark theme and its background is light: a theme is light or dark by its background\n")
        // The same theme for both: said once, for the half it is not of.
        themes.say(try layout(#""theme": { "light": "dusk", "dark": "dusk" }"#), by: ObjectIdentifier(window), in: folder)
        XCTAssertEqual(reason("dusk"), "error: theme: a layout names \"dusk\" as its light theme and its background is dark: a theme is light or dark by its background\n")
        XCTAssertNil(reason("paper"))
        // The right way round, both show and nothing is said.
        themes.say(try layout(#""theme": { "light": "paper", "dark": "dusk" }"#), by: ObjectIdentifier(window), in: folder)
        XCTAssertNil(reason("dusk"))
        XCTAssertNil(reason("paper"))
    }

    /// A theme's file is read once, and again only when there is reason to look and it changed.
    func testAThemeIsReadAgainOnlyWhenItChanged() throws {
        try writeTheme("dusk", Self.dusk)
        let themes = LookThemes()
        XCTAssertEqual(themes.theme("dusk", in: folder)?.background, 0x1B1D2E)
        try writeTheme("dusk", Self.dusk.replacingOccurrences(of: "#1b1d2e", with: "#000000"))
        // Nothing said the folder changed: the theme that was read stands.
        XCTAssertEqual(themes.theme("dusk", in: folder)?.background, 0x1B1D2E)
        themes.look()
        XCTAssertEqual(themes.theme("dusk", in: folder)?.background, 0)
        XCTAssertTrue(PartFiles.isLookFile(folder.url.appendingPathComponent("themes/dusk.json").path, in: folder))
        XCTAssertTrue(PartFiles.isLookFile(folder.url.appendingPathComponent("fonts/Geist.ttf").path, in: folder))
        XCTAssertTrue(PartFiles.isLookFile(folder.url.appendingPathComponent("mods/win98/fonts/Pixel.ttf").path, in: folder))
        XCTAssertFalse(PartFiles.isLookFile(folder.url.appendingPathComponent("themes/dusk.error").path, in: folder))
        XCTAssertFalse(PartFiles.isLookFile(folder.url.appendingPathComponent("layouts/dusk.json").path, in: folder))
    }

    // MARK: The terminal

    func testTheLinesALookAddsForTheEngine() throws {
        try writeTheme("dusk", Self.dusk)
        let themes = LookThemes()
        var shown = try XCTUnwrap(themes.shown(for: try layout(#""theme": "dusk", "font_size": 15, "terminal_opacity": 0.8"#), fonts: true, in: folder))
        shown.font = "JetBrains Mono"
        let lines = try XCTUnwrap(shown.engineLines(dark: true, contrasted: false)).split(separator: "\n").map(String.init)
        XCTAssertTrue(lines.contains("background = #1B1D2E"))
        XCTAssertTrue(lines.contains("foreground = #C9CCE6"))
        XCTAssertTrue(lines.contains("palette = 4=#7FA6F5"))
        XCTAssertTrue(lines.contains("link-url-color = #7FA6F5"))
        // The engine keeps a list of families: an empty one starts it over.
        XCTAssertEqual(lines.firstIndex(of: "font-family = \"\"").map { lines[$0 + 1] }, "font-family = \"JetBrains Mono\"")
        XCTAssertTrue(lines.contains("font-size = 15"))
        XCTAssertTrue(lines.contains("background-opacity = 0.8"))
        // With Increase Contrast on a look's colors are off and the terminal is solid; its font and size stay.
        let strong = try XCTUnwrap(shown.engineLines(dark: true, contrasted: true))
        XCTAssertFalse(strong.contains("background"))
        XCTAssertFalse(strong.contains("palette"))
        XCTAssertTrue(strong.contains("font-size = 15"))
        // In the appearance the look has no colors for, the terminal is Coral's own.
        XCTAssertFalse(try XCTUnwrap(shown.engineLines(dark: false, contrasted: false)).contains("palette"))
        // A look that turns the window says the terminal's colors even when they are Coral's own of that appearance:
        // the engine's own config has the app's, which may be the other one.
        var turned = ShownLook()
        turned.forcesDark = true
        turned.dark = LookColors(slots: [:], terminal: .dark)
        XCTAssertTrue(try XCTUnwrap(turned.engineLines(dark: true, contrasted: false)).contains("foreground = #FAF9F6"))
        turned.forcesDark = nil
        XCTAssertNil(turned.engineLines(dark: true, contrasted: false))
        // A look that changes nothing of the terminal adds nothing.
        let accent = try XCTUnwrap(themes.shown(for: try layout(##""colors": { "accent": "#3f7fd8" }"##), fonts: true, in: folder))
        XCTAssertNil(accent.engineLines(dark: true, contrasted: false))
        // A family's name can't carry a line of its own into the engine's file, however it got here.
        shown.font = "Mono\"\nkeybind = all"
        XCTAssertFalse(try XCTUnwrap(shown.engineLines(dark: true, contrasted: false)).contains("keybind"))
    }

    /// What is behind the terminal shows through only as far as the terminal's own words stay read over it.
    func testTheTerminalStaysReadOverWhatShowsThroughIt() throws {
        let dark = TerminalColors.dark
        // Over its own color, all of it may show.
        XCTAssertEqual(LookPalette.opacityFloor(terminal: dark, behind: LayoutContrast.Hull(LayoutContrast.Shade(hex: dark.background))), 0)
        // Over anything (a picture), most of the terminal's own background stays.
        let anything = LookPalette.opacityFloor(terminal: dark, behind: .anything)
        XCTAssertGreaterThan(anything, 0.4)
        XCTAssertLessThan(anything, 1)
        var ground = LayoutContrast.Shade(hex: dark.background)
        ground.alpha = anything
        let words = LayoutContrast.luminance(LayoutContrast.Shade(hex: dark.foreground))
        XCTAssertGreaterThanOrEqual(LayoutContrast.ratio(words, LayoutContrast.luminance(ground.over(.lightest))), 4.5)
        // A theme whose own words have less than 4.5 to 1 is held to what it gives itself, never to more.
        let soft = TerminalColors(background: 0x002B36, foreground: 0x586E75, cursor: 0x586E75, selection: 0x073642, palette: dark.palette)
        XCTAssertEqual(LookPalette.opacityFloor(terminal: soft, behind: LayoutContrast.Hull(LayoutContrast.Shade(hex: 0x002B36))), 0)

        try writeTheme("dusk", Self.dusk)
        let themes = LookThemes()
        // With a card of Coral's behind it the terminal is as see-through as said.
        let plain = try XCTUnwrap(themes.shown(for: try layout(#""theme": "dusk", "terminal_opacity": 0.3"#), fonts: true, in: folder))
        XCTAssertEqual(plain.opacity(dark: true, contrasted: false), 0.3)
        // With a picture behind every side, no more than its words allow; and solid with Increase Contrast on.
        let picture = try XCTUnwrap(themes.shown(for: try layout(#""theme": "dusk", "terminal_opacity": 0"#, canvas: #""pane": { "lone": true, "background": { "image": "backgrounds/sky.jpg" } }"#), fonts: true, in: folder))
        XCTAssertGreaterThan(picture.opacity(dark: true, contrasted: false), 0.4)
        XCTAssertEqual(picture.opacity(dark: true, contrasted: true), 1)
        // A dark gradient behind a dark terminal lets all of it show.
        let gradient = try XCTUnwrap(themes.shown(for: try layout(##""theme": "dusk", "terminal_opacity": 0"##, canvas: ##""pane": { "lone": true, "background": { "gradient": ["#1a1030", "#0a1020"] } }"##), fonts: true, in: folder))
        XCTAssertEqual(gradient.opacity(dark: true, contrasted: false), 0)
        // Said as 1 or left out, there is nothing to hold.
        XCTAssertNil(try XCTUnwrap(themes.shown(for: try layout(#""theme": "dusk", "terminal_opacity": 1"#), fonts: true, in: folder)).terminalOpacity)
    }

    /// The pane gives the terminal the room the look asks for by moving the surface's edges: the engine keeps its
    /// own 8 by 6 around the text of a surface it made.
    func testTheTerminalsRoomIsThePanesToGive() throws {
        var look = ShownLook()
        look.terminalPadding = .init(horizontal: 14, vertical: 12)
        XCTAssertEqual(TerminalDress(look, dark: true, contrasted: false).inset, CGSize(width: 6, height: 6))
        look.terminalPadding = .init(horizontal: 0, vertical: 0)
        XCTAssertEqual(TerminalDress(look, dark: true, contrasted: false).inset, CGSize(width: -8, height: -6))
        XCTAssertEqual(TerminalDress(nil, dark: true, contrasted: false), TerminalDress())
        XCTAssertEqual(TerminalDress().inset, .zero)
        XCTAssertEqual(TerminalDress().opacity, 1)
        // In a pane too small for the room asked for, the room gives way: the surface is never placed nowhere.
        look.terminalPadding = .init(horizontal: 64, vertical: 64)
        let pane = SurfaceContainer(frame: .zero)
        pane.dress = TerminalDress(look, dark: true, contrasted: false)
        for size in [CGSize.zero, CGSize(width: 60, height: 50), CGSize(width: 100, height: 400), CGSize(width: 900, height: 600)] {
            pane.frame = CGRect(origin: .zero, size: size)
            let frame = pane.surfaceFrame
            XCTAssertFalse(frame.isNull || frame.isInfinite, "\(size)")
            XCTAssertTrue(pane.bounds.contains(frame) || frame.isEmpty, "\(size)")
            XCTAssertGreaterThanOrEqual(frame.width, min(size.width, 40), "\(size)")
        }
        XCTAssertEqual(pane.surfaceFrame, CGRect(x: 56, y: 58, width: 900 - 112, height: 600 - 116))
    }

    /// A pane that has not been laid out gives the surface it takes an empty frame. That is never told to the
    /// engine as a size: a grid of one cell reaches the shell, and zsh's redraw after it erases the lines above the
    /// prompt (seen when a layout was switched to at a fresh prompt: the two lines `login` prints were gone).
    func testAViewWithNoRoomIsNotASizeForTheEngine() {
        // A cell at 2x, and the engine's own 8 by 6 points around its text.
        let cell = CGSize(width: 16, height: 34), around = CGSize(width: 16, height: 12)
        func hasRoom(_ width: CGFloat, _ height: CGFloat) -> Bool {
            SurfaceView.hasRoom(CGSize(width: width, height: height), cell: cell, around: around)
        }
        XCTAssertFalse(hasRoom(0, 0))
        XCTAssertFalse(hasRoom(0, 700))
        XCTAssertFalse(hasRoom(800, 0))
        // A cell alone is not room for one: the engine keeps its own room on each side first.
        XCTAssertFalse(hasRoom(16, 34))
        XCTAssertFalse(hasRoom(47, 700))
        XCTAssertFalse(hasRoom(800, 57))
        XCTAssertTrue(hasRoom(48, 58))
        XCTAssertTrue(hasRoom(788, 702))
        // An engine that has measured no font yet says a cell of nothing: an empty view is still no size.
        XCTAssertFalse(SurfaceView.hasRoom(.zero, cell: .zero, around: .zero))
        XCTAssertTrue(SurfaceView.hasRoom(CGSize(width: 1, height: 1), cell: .zero, around: .zero))
    }

    /// The sample lines are a command's output to the engine: one mark of a command's start (OSC 133 C), at the end
    /// of the prompt's line. With none they are all prompt, which the engine clears when the terminal's size changes.
    func testTheSampleLinesAreACommandsOutput() throws {
        let mark = "\u{1B}]133;C\u{1B}\\"
        let lines = SurfaceView.sampleOutput.components(separatedBy: "\r\n")
        XCTAssertEqual(SurfaceView.sampleOutput.components(separatedBy: mark).count, 2)
        XCTAssertTrue(try XCTUnwrap(lines.first).hasSuffix("npm test -- search" + mark))
        XCTAssertGreaterThan(lines.count, 10)
    }

    // MARK: Drawing

    /// Two colors as a file writes them, the same but for one step of a channel: a picture's color space rounds.
    private func assertColor(_ one: UInt32, _ other: UInt32, _ what: String = "", file: StaticString = #filePath, line: UInt = #line) {
        func channel(_ color: UInt32, _ shift: UInt32) -> Int { Int((color >> shift) & 0xFF) }
        let shifts: [UInt32] = [16, 8, 0]
        let far = shifts.contains { abs(channel(one, $0) - channel(other, $0)) > 1 }
        XCTAssertFalse(far, String(format: "#%06x is not #%06x %@", one, other, what), file: file, line: line)
    }

    /// A color as it is drawn in an appearance, with a look in the environment or none.
    private func drawn(_ color: Color, look: ShownLook? = nil, dark: Bool = true) -> UInt32 {
        var environment = EnvironmentValues()
        environment.colorScheme = dark ? .dark : .light
        environment.look = look
        let resolved = color.resolve(in: environment)
        return Shade(red: Double(resolved.red), green: Double(resolved.green), blue: Double(resolved.blue)).hex
    }

    private func png(_ view: some View) throws -> Data {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark))
        return try XCTUnwrap(NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage)).representation(using: .png, properties: [:]))
    }

    /// Every color of Coral's that has a name shows the look's wherever the environment holds one, and Coral's own
    /// everywhere else: under the trust layer, in Settings, with Increase Contrast on.
    func testCoralsColorsFollowTheLookOfTheEnvironment() throws {
        var look = ShownLook()
        look.dark = LookPalette.colors(theme: try LookTheme.read(Data(Self.dusk.utf8)), said: [:], dark: true)
        XCTAssertEqual(drawn(Theme.canvas), 0x161618)
        XCTAssertEqual(drawn(Theme.canvas, look: look), 0x1B1D2E)
        // In the appearance the look has no colors for, Coral's own.
        XCTAssertEqual(drawn(Theme.canvas, look: look, dark: false), 0xFFFFFF)
        XCTAssertEqual(drawn(Theme.chrome, look: look), 0x12141F)
        XCTAssertEqual(drawn(Theme.terminal, look: look), 0x1B1D2E)
        // What a layout paints by name and what a view names are the same colors.
        XCTAssertEqual(drawn(LayoutColor.named("canvas").color, look: look), 0x1B1D2E)
        XCTAssertEqual(drawn(PartColor.token("canvas", as: .fill) ?? .clear, look: look), 0x1B1D2E)
        // A line and a wash take the color a look says and keep Coral's own strength, so no look draws a hairline as
        // a wall or a hover as a cover.
        var loud = ShownLook()
        loud.dark = LookPalette.colors(theme: nil, said: ["hairline": LayoutColor("#ff00ff")!, "overlay": LayoutColor("#00ff00ff")!], dark: true)
        var loudEnvironment = EnvironmentValues()
        loudEnvironment.colorScheme = .dark
        loudEnvironment.look = loud
        XCTAssertEqual(drawn(Theme.canvasHairline, look: loud), 0xFF00FF)
        XCTAssertEqual(Theme.canvasHairline.resolve(in: loudEnvironment).opacity, 0.07, accuracy: 0.001)
        XCTAssertEqual(drawn(Theme.hairline(0.2), look: loud), 0xFF00FF)
        XCTAssertEqual(Theme.hairline(0.2).resolve(in: loudEnvironment).opacity, 0.2, accuracy: 0.001)
        XCTAssertEqual(drawn(Theme.overlay(0.07), look: loud), 0x00FF00)
        XCTAssertEqual(Theme.overlay(0.07).resolve(in: loudEnvironment).opacity, 0.07, accuracy: 0.001)
        XCTAssertEqual(drawn(PartColor.token("overlay", as: .fill) ?? .clear, look: loud), 0x00FF00)
        XCTAssertEqual(loud.dark?.shade(.overlay, dark: true).alpha ?? 0, 0.06, accuracy: 0.001)
        // A token of its own strength takes the look's color and keeps that strength.
        var environment = EnvironmentValues()
        environment.colorScheme = .dark
        environment.look = look
        XCTAssertEqual(Theme.coralWashTop.resolve(in: environment).opacity, 0.30, accuracy: 0.001)
        XCTAssertEqual(drawn(Theme.coralWashTop, look: look), drawn(Theme.coral, look: look))
        // The mark of what needs the person is the same in every look.
        XCTAssertEqual(drawn(Theme.needs, look: look), 0xFFB224)
        // The trust layer takes the look out for everything under it: drawn, a card there is the one Coral's own
        // window has.
        let canvas = Rectangle().fill(Theme.canvas).frame(width: 20, height: 20)
        XCTAssertEqual(try png(canvas.environment(\.look, nil).environment(\.look, look)), try png(canvas))
        XCTAssertNotEqual(try png(canvas.environment(\.look, look)), try png(canvas))
        // With Increase Contrast on, a look's colors are off.
        let forced = (Theme.contrastForced, Theme.increaseContrast)
        defer { (Theme.contrastForced, Theme.increaseContrast) = forced }
        (Theme.contrastForced, Theme.increaseContrast) = (true, true)
        XCTAssertEqual(drawn(Theme.canvas, look: look), 0x161618)
    }

    /// With no look every token is to the bit what it was: a window that shows Coral's own is untouched.
    func testWithNoLookEveryTokenIsCoralsOwn() throws {
        for (token, slot) in [(Theme.textPrimary, LookSlot.text), (Theme.textStrong, .textStrong), (Theme.textSecondary, .textMuted), (Theme.textTertiary, .textFaint),
                              (Theme.chrome, .chrome), (Theme.canvas, .canvas), (Theme.card, .surface), (Theme.sheetCard, .raised), (Theme.coral, .accent),
                              (Theme.coralText, .accentText), (Theme.working, .working), (Theme.workingText, .workingText), (Theme.done, .done),
                              (Theme.doneText, .doneText), (Theme.failure, .error), (Theme.terminal, .terminal)] {
            for dark in [true, false] {
                XCTAssertEqual(drawn(token, dark: dark), slot.ownShade(dark: dark).hex, "\(slot) dark \(dark)")
            }
        }
        // The diff's own red and the error's are one color until a look says `error`.
        for dark in [true, false] {
            XCTAssertEqual(drawn(Theme.failure, dark: dark), drawn(Theme.diffRemoved, dark: dark))
            XCTAssertEqual(drawn(Theme.doneText, dark: dark), drawn(Theme.diffAdded, dark: dark))
        }
    }

    /// An ask card shows no look: the same card, to the pixel, in a window with one and in a window without.
    func testAnAskCardShowsNoLook() throws {
        var look = ShownLook()
        look.dark = LookPalette.colors(theme: try LookTheme.read(Data(Self.dusk.utf8)),
                                       said: ["text": LayoutColor("#ffd0ff")!, "accent": LayoutColor("#00c0ff")!, "surface": LayoutColor("#402040")!], dark: true)
        let card = AskCardView(state: AskCardState(request: AskFixtures.q1.request), showsContext: false).frame(width: 520)
        // On Coral's own canvas, which is what the card lays under itself where a look is on.
        func pixels(_ view: some View) throws -> [UInt8] {
            let image = try XCTUnwrap(ImageRenderer(content: view.environment(\.colorScheme, .dark)).cgImage)
            let rep = NSBitmapImageRep(cgImage: image)
            return Array(UnsafeBufferPointer(start: try XCTUnwrap(rep.bitmapData), count: rep.bytesPerRow * rep.pixelsHigh))
        }
        let plain = try pixels(card.background(AskStyle.canvas)), looked = try pixels(card.background(AskStyle.canvas).environment(\.look, look))
        XCTAssertEqual(plain.count, looked.count)
        let image = try XCTUnwrap(ImageRenderer(content: card.environment(\.colorScheme, .dark)).cgImage)
        let rowBytes = plain.count / image.height
        // The agent's mark in the card's corner pulses while it needs the person: two pictures of it are never the
        // same, look or no look. Everything else is.
        func inMark(_ offset: Int) -> Bool { offset % rowBytes / 4 < 48 && offset / rowBytes < 56 }
        // One step of 255 is the renderer's rounding (seen late in a full run), which no one can see; a look is far more.
        func differs(_ a: UInt8, _ b: UInt8) -> Bool { abs(Int(a) - Int(b)) > 1 }
        let far = zip(plain, looked).enumerated().filter { !inMark($0.offset) && differs($0.element.0, $0.element.1) }
        XCTAssertEqual(far.count, 0, "at \(Set(far.map { "\($0.offset % rowBytes / 4),\($0.offset / rowBytes)" }).sorted().prefix(12))")
        // And the same card on a look's own canvas would not be: the test can tell a look from none.
        let onLook = try pixels(card.background(Theme.canvas).environment(\.look, look))
        XCTAssertGreaterThan(zip(plain, onLook).enumerated().filter { !inMark($0.offset) && differs($0.element.0, $0.element.1) }.count, 100)
    }

    // MARK: Fonts

    /// A small font of this test's own, as a file writes one: the tables in the order given.
    private func font(tables: [(String, [UInt8])], version: [UInt8] = [0, 1, 0, 0]) -> Data {
        var out = version + [UInt8(tables.count >> 8), UInt8(tables.count & 0xFF), 0, 0, 0, 0, 0, 0]
        var offset = 12 + 16 * tables.count
        for (tag, body) in tables {
            out += Array(tag.utf8) + [0, 0, 0, 0]
            out += [UInt8(offset >> 24), UInt8(offset >> 16 & 0xFF), UInt8(offset >> 8 & 0xFF), UInt8(offset & 0xFF)]
            out += [UInt8(body.count >> 24), UInt8(body.count >> 16 & 0xFF), UInt8(body.count >> 8 & 0xFF), UInt8(body.count & 0xFF)]
            offset += (body.count + 3) / 4 * 4
        }
        for (_, body) in tables { out += body + [UInt8](repeating: 0, count: (4 - body.count % 4) % 4) }
        return Data(out)
    }

    /// The tables a TrueType font needs, agreeing with each other: two glyphs, the first empty, the second one
    /// contour with a two-byte hinting program in it.
    private var plainTables: [(String, [UInt8])] {
        var head = [UInt8](repeating: 0, count: 54)
        head[12...15] = [0x5F, 0x0F, 0x3C, 0xF5]
        var hhea = [UInt8](repeating: 0, count: 36)
        hhea[35] = 1
        var maxp = [UInt8](repeating: 0, count: 32)
        maxp[1] = 1
        maxp[5] = 2
        let glyph: [UInt8] = [0, 1, 0, 0, 0, 0, 0, 9, 0, 9] + [0, 0] + [0, 2, 0xB0, 0x00] + [1, 2, 3, 4]
        return [("cmap", [1, 2, 3, 4]), ("glyf", glyph), ("head", head), ("hhea", hhea), ("hmtx", [0, 1, 0, 2, 0, 3]),
                ("loca", [0, 0, 0, 0, 0, UInt8(glyph.count / 2)]), ("maxp", maxp), ("name", [0, 0, 0, 0, 0, 6])]
    }

    private func tables(_ data: Data) -> [String: [UInt8]] {
        let bytes = [UInt8](data)
        let count = Int(bytes[4]) << 8 | Int(bytes[5])
        var found: [String: [UInt8]] = [:]
        for index in 0..<count {
            let record = 12 + 16 * index
            let offset = bytes[record + 8..<record + 12].reduce(0) { $0 << 8 | Int($1) }, length = bytes[record + 12..<record + 16].reduce(0) { $0 << 8 | Int($1) }
            found[String(decoding: bytes[record..<record + 4], as: UTF8.self)] = Array(bytes[offset..<offset + length])
        }
        return found
    }

    private func tags(_ data: Data) -> [String] {
        let bytes = [UInt8](data)
        let count = Int(bytes[4]) << 8 | Int(bytes[5])
        return (0..<count).map { String(decoding: bytes[12 + 16 * $0..<16 + 16 * $0], as: UTF8.self) }
    }

    private func replacing(_ tag: String, with body: [UInt8]?) -> [(String, [UInt8])] {
        plainTables.compactMap { $0.0 == tag ? body.map { (tag, $0) } : $0 }
    }

    func testAFontIsRebuiltFromItsKeptTables() throws {
        let extra: [(String, [UInt8])] = [("DSIG", [1, 2, 3, 4, 5]), ("cvar", [1]), ("fpgm", [0xB0, 0x00]), ("gasp", [0, 1]), ("morx", [1]), ("SVG ", [60, 115]), ("sbix", [1, 1]), ("zzzz", [0])]
        let safe = try XCTUnwrap(LookFont.sanitized(font(tables: plainTables + extra)))
        XCTAssertEqual(tags(safe), ["cmap", "glyf", "head", "hhea", "hmtx", "loca", "maxp", "name"])
        // The whole file sums to the font format's own constant, with the sum kept in `head`.
        let bytes = [UInt8](safe)
        var total: UInt32 = 0
        for index in stride(from: 0, to: bytes.count, by: 4) {
            total &+= UInt32(bytes[index]) << 24 | UInt32(bytes[index + 1]) << 16 | UInt32(bytes[index + 2]) << 8 | UInt32(bytes[index + 3])
        }
        XCTAssertEqual(total, 0xB1B0_AFBA)
        // The glyph's own hinting program is gone, its outline is as it was, and the list of glyphs still points at it.
        let rebuilt = tables(safe)
        XCTAssertEqual(rebuilt["glyf"], [0, 1, 0, 0, 0, 0, 0, 9, 0, 9] + [0, 0] + [0, 0] + [1, 2, 3, 4] + [0, 0])
        XCTAssertEqual(rebuilt["loca"], [0, 0, 0, 0, 0, 10])
        // Made again from its own output, it is the same file.
        XCTAssertEqual(LookFont.sanitized(safe), safe)
        // What is not one plain font is refused: a collection, a web font, a font that lacks what a font needs, a
        // table that points outside the file, one named twice, a file past its size.
        XCTAssertNil(LookFont.sanitized(font(tables: plainTables, version: Array("ttcf".utf8))))
        XCTAssertNil(LookFont.sanitized(font(tables: plainTables, version: Array("wOFF".utf8))))
        XCTAssertNil(LookFont.sanitized(font(tables: plainTables, version: Array("wOF2".utf8))))
        XCTAssertNil(LookFont.sanitized(font(tables: replacing("cmap", with: nil))))
        XCTAssertNil(LookFont.sanitized(font(tables: replacing("glyf", with: nil))))
        XCTAssertNil(LookFont.sanitized(font(tables: plainTables + [("cmap", [1])])))
        var outside = [UInt8](font(tables: plainTables))
        outside[12 + 12...12 + 15] = [0x7F, 0xFF, 0xFF, 0xF0]
        XCTAssertNil(LookFont.sanitized(Data(outside)))
        var far = [UInt8](font(tables: plainTables))
        far[12 + 8...12 + 11] = [0xFF, 0xFF, 0xFF, 0xF0]
        XCTAssertNil(LookFont.sanitized(Data(far)))
        var inside = [UInt8](font(tables: plainTables))
        inside[12 + 8...12 + 11] = [0, 0, 0, 4]
        XCTAssertNil(LookFont.sanitized(Data(inside)), "a table that starts inside the table of contents")
        var magic = plainTables
        magic[2].1[12] = 0
        XCTAssertNil(LookFont.sanitized(font(tables: magic)))
        XCTAssertNil(LookFont.sanitized(Data()))
        XCTAssertNil(LookFont.sanitized(Data(count: 11)))
        XCTAssertNil(LookFont.sanitized(Data("not a font at all, only words".utf8)))
        XCTAssertNil(LookFont.sanitized(font(tables: plainTables) + Data(count: PartFiles.fontBytes)))
        XCTAssertNil(LookFont.sanitized(font(tables: plainTables + (0..<60).map { (String(format: "x%03d", $0), [1]) })))
    }

    /// Whatever the bytes, the rebuild answers, never reads past them, and what it makes is a font it would make
    /// again: a stranger's file can't stop Coral.
    func testNoFileTrapsTheRebuild() throws {
        var generator = SystemRandomNumberGenerator()
        func broken(_ data: Data, changes: ClosedRange<Int>, cut: Bool) -> Data {
            var noise = [UInt8](data)
            for _ in 0..<Int.random(in: changes, using: &generator) { noise[Int.random(in: 0..<noise.count, using: &generator)] = UInt8.random(in: 0...255, using: &generator) }
            return Data(cut ? noise.prefix(Int.random(in: 0...noise.count, using: &generator)) : noise[...])
        }
        let parts: [UInt8] = [0xFF, 0xFF, 0, 0, 0, 0, 0, 9, 0, 9] + [0x01, 0x20, 0, 0, 1, 1] + [0x01, 0x01, 0, 0, 0, 1, 0, 1] + [0, 2, 0xB0, 0x00]
        let small = [font(tables: plainTables + [("kern", [0, 0, 0, 0]), ("fpgm", [0xB0, 0x00]), ("GSUB", [0, 1, 0, 0])]),
                     font(tables: replacing("glyf", with: parts).map { $0.0 == "loca" ? ("loca", [0, 0, 0, 0, 0, UInt8(parts.count / 2)]) : $0 })]
        var taken = 0
        for round in 0..<20_000 {
            guard let safe = LookFont.sanitized(broken(small[round % 2], changes: 1...6, cut: round % 5 == 0)) else { continue }
            taken += 1
            XCTAssertTrue(Set(tags(safe)).isSubset(of: LookFont.kept))
            XCTAssertEqual(LookFont.sanitized(safe), safe)
            _ = LookFont.families(in: safe)
        }
        XCTAssertGreaterThan(taken, 1000)
        // A real font with a few bytes changed anywhere: its 3,000 glyphs and its names are walked either way.
        guard let real = try? Data(contentsOf: URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Arial.ttf")) else { return }
        for round in 0..<60 {
            let changed = broken(real, changes: 1...40, cut: round % 6 == 0)
            if let safe = LookFont.sanitized(changed) { XCTAssertEqual(LookFont.sanitized(safe), safe) }
            _ = LookFont.families(in: changed)
        }
    }

    /// A font's tables must agree with each other, and no two may share bytes: what a reader of fonts trips on.
    func testAFontWhoseTablesDisagreeIsRefused() throws {
        XCTAssertNotNil(LookFont.sanitized(font(tables: plainTables)))
        // Two tables on the same bytes: a small file would be written out many times its size.
        var shared = [UInt8](font(tables: plainTables))
        let glyf = Array(shared[12 + 16 + 8..<12 + 16 + 16])
        shared.replaceSubrange(12 + 8..<12 + 16, with: glyf)
        XCTAssertNil(LookFont.sanitized(Data(shared)), "cmap and glyf share their bytes")
        // Outlines of one kind in a font of the other, or of both kinds.
        XCTAssertNil(LookFont.sanitized(font(tables: plainTables, version: Array("OTTO".utf8))))
        XCTAssertNil(LookFont.sanitized(font(tables: [("CFF ", [1, 0, 4, 1])] + plainTables)))
        XCTAssertNil(LookFont.sanitized(font(tables: [("CFF ", [1, 0, 4, 1])] + plainTables.filter { $0.0 != "glyf" && $0.0 != "loca" })))
        // An OpenType font with its outlines in CFF is one, with the short table that counts its glyphs.
        let curves = [("CFF ", [1, 0, 4, 1] as [UInt8])] + plainTables.filter { $0.0 != "glyf" && $0.0 != "loca" && $0.0 != "maxp" } + [("maxp", [0, 0, 0x50, 0, 0, 2] as [UInt8])]
        XCTAssertEqual(tags(try XCTUnwrap(LookFont.sanitized(font(tables: curves, version: Array("OTTO".utf8))))).first, "CFF ")
        XCTAssertNil(LookFont.sanitized(font(tables: curves + [("CFF2", [2])], version: Array("OTTO".utf8))))
        // Glyphs counted one way and listed another.
        XCTAssertNil(LookFont.sanitized(font(tables: replacing("loca", with: [0, 0, 0, 0]))), "a glyph short")
        XCTAssertNil(LookFont.sanitized(font(tables: replacing("loca", with: [0, 0, 0, 0, 0, 0]))), "no outline in it at all")
        XCTAssertNil(LookFont.sanitized(font(tables: replacing("loca", with: [0, 0, 0, 9, 0, 3]))), "out of order")
        XCTAssertNil(LookFont.sanitized(font(tables: replacing("loca", with: [0, 0, 0, 0, 0, 200]))), "past the outlines' end")
        XCTAssertNil(LookFont.sanitized(font(tables: replacing("hmtx", with: [0, 1, 0, 2]))), "too few widths")
        XCTAssertNil(LookFont.sanitized(font(tables: replacing("maxp", with: [0, 0, 0x50, 0, 0, 2]))), "the short count in a TrueType font")
        XCTAssertNil(LookFont.sanitized(font(tables: replacing("hhea", with: [UInt8](repeating: 0, count: 36)))), "no widths at all")
        var long = plainTables[2].1
        long += [0]
        XCTAssertNil(LookFont.sanitized(font(tables: replacing("head", with: long))))
        // A glyph that says more instructions than it has, or is cut short.
        let glyph = plainTables[1].1
        var lying = glyph
        lying[13] = 200
        XCTAssertNil(LookFont.sanitized(font(tables: replacing("glyf", with: lying))))
        XCTAssertNil(LookFont.sanitized(font(tables: replacing("glyf", with: Array(glyph.prefix(8)) + [UInt8](repeating: 0, count: 12)).map { $0.0 == "loca" ? ("loca", [0, 0, 0, 0, 0, 4]) : $0 })))
        // A glyph made of others loses the instructions after its last part, and the flag that said they follow.
        let parts: [UInt8] = [0xFF, 0xFF, 0, 0, 0, 0, 0, 9, 0, 9] + [0x01, 0x20, 0, 0, 1, 1] + [0x01, 0x01, 0, 0, 0, 1, 0, 1] + [0, 2, 0xB0, 0x00]
        let made = try XCTUnwrap(LookFont.sanitized(font(tables: replacing("glyf", with: parts).map { $0.0 == "loca" ? ("loca", [0, 0, 0, 0, 0, UInt8(parts.count / 2)]) : $0 })))
        XCTAssertEqual(tables(made)["glyf"], [0xFF, 0xFF, 0, 0, 0, 0, 0, 9, 0, 9] + [0x00, 0x20, 0, 0, 1, 1] + [0x00, 0x01, 0, 0, 0, 1, 0, 1])
        // A kept table with nothing in it is left out, so what is made is always a font this would make again.
        let hollow = try XCTUnwrap(LookFont.sanitized(font(tables: [("GSUB", [])] + plainTables)))
        XCTAssertFalse(tags(hollow).contains("GSUB"))
        XCTAssertEqual(LookFont.sanitized(hollow), hollow)
        // `kern` in Apple's own form is left out; in OpenType's it stays.
        XCTAssertFalse(tags(try XCTUnwrap(LookFont.sanitized(font(tables: plainTables + [("kern", [0, 1, 0, 0, 0, 0, 0, 0])])))).contains("kern"))
        XCTAssertTrue(tags(try XCTUnwrap(LookFont.sanitized(font(tables: plainTables + [("kern", [0, 0, 0, 0])])))).contains("kern"))
    }

    /// A real font of the Mac's, under a family name of this test's own: "AriaQ", the last letter changed wherever
    /// the file writes its name.
    private func renamed() throws -> Data {
        let source = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Arial.ttf")
        guard let data = try? Data(contentsOf: source) else { throw XCTSkip("no Arial.ttf on this Mac") }
        var bytes = [UInt8](data)
        let plain: [UInt8] = Array("Arial".utf8)
        let wide: [UInt8] = plain.flatMap { [0, $0] }
        for pattern in [wide, plain] {
            var index = 0
            while index + pattern.count <= bytes.count {
                if bytes[index..<index + pattern.count].elementsEqual(pattern) {
                    bytes[index + pattern.count - 1] = UInt8(ascii: "Q")
                    index += pattern.count
                } else {
                    index += 1
                }
            }
        }
        return Data(bytes)
    }

    func testARealFontDrawsAfterItIsRebuilt() throws {
        let source = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Arial.ttf")
        guard let data = try? Data(contentsOf: source) else { throw XCTSkip("no Arial.ttf on this Mac") }
        let safe = try XCTUnwrap(LookFont.sanitized(data))
        XCTAssertLessThan(safe.count, data.count)
        XCTAssertTrue(Set(tags(safe)).isSubset(of: LookFont.kept))
        for gone in ["fpgm", "prep", "cvt ", "gasp", "DSIG"] { XCTAssertFalse(tags(safe).contains(gone), gone) }
        XCTAssertEqual(LookFont.families(in: safe), ["Arial"])
        // The system makes a font of the copy, with every glyph the file had, drawn as it was.
        let before = try XCTUnwrap(CGFont(try XCTUnwrap(CGDataProvider(data: data as CFData))))
        let after = try XCTUnwrap(CGFont(try XCTUnwrap(CGDataProvider(data: safe as CFData))))
        XCTAssertEqual(after.numberOfGlyphs, before.numberOfGlyphs)
        XCTAssertEqual(after.fullName as String?, before.fullName as String?)
        let was = CTFontCreateWithGraphicsFont(before, 48, nil, nil), now = CTFontCreateWithGraphicsFont(after, 48, nil, nil)
        for letter in Array("Ag&8é".utf16) {
            var character = letter, one = CGGlyph(), other = CGGlyph()
            XCTAssertTrue(CTFontGetGlyphsForCharacters(was, &character, &one, 1))
            XCTAssertTrue(CTFontGetGlyphsForCharacters(now, &character, &other, 1))
            XCTAssertEqual(one, other)
            XCTAssertEqual(CTFontCreatePathForGlyph(now, other, nil)?.boundingBox, CTFontCreatePathForGlyph(was, one, nil)?.boundingBox)
            XCTAssertEqual(CTFontGetAdvancesForGlyphs(now, .horizontal, &other, nil, 1), CTFontGetAdvancesForGlyphs(was, .horizontal, &one, nil, 1))
        }
        // No glyph of the copy carries a hinting program.
        let rebuilt = tables(safe)
        let glyf = try XCTUnwrap(rebuilt["glyf"]), loca = try XCTUnwrap(rebuilt["loca"]), long = try XCTUnwrap(rebuilt["head"])[51] == 1
        var checked = 0
        for index in 0..<after.numberOfGlyphs {
            func place(_ at: Int) -> Int {
                long ? loca[4 * at..<4 * at + 4].reduce(0) { $0 << 8 | Int($1) } : 2 * (Int(loca[2 * at]) << 8 | Int(loca[2 * at + 1]))
            }
            let start = place(index), end = place(index + 1)
            guard end > start, Int16(bitPattern: UInt16(glyf[start]) << 8 | UInt16(glyf[start + 1])) >= 0 else { continue }
            let at = start + 10 + 2 * (Int(glyf[start]) << 8 | Int(glyf[start + 1]))
            XCTAssertEqual([glyf[at], glyf[at + 1]], [0, 0], "glyph \(index)")
            checked += 1
        }
        XCTAssertGreaterThan(checked, 1000)
    }

    func testAFontFileIsReadOnlyAsAPlainFileOfAFontsFolder() throws {
        XCTAssertTrue(PartFiles.fontFiles(views: ["win98"], in: folder).isEmpty)
        let fonts = folder.url.appendingPathComponent("fonts", isDirectory: true)
        let own = folder.url.appendingPathComponent("mods/win98/fonts", isDirectory: true)
        try FileManager.default.createDirectory(at: fonts, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        let data = font(tables: plainTables)
        try data.write(to: fonts.appendingPathComponent("Geist.ttf"))
        try data.write(to: fonts.appendingPathComponent("Geist.OTF"))
        try data.write(to: fonts.appendingPathComponent("notes.txt"))
        try data.write(to: fonts.appendingPathComponent(".hidden.ttf"))
        try data.write(to: own.appendingPathComponent("Pixel.ttf"))
        try FileManager.default.createDirectory(at: folder.url.appendingPathComponent("mods/other/fonts", isDirectory: true), withIntermediateDirectories: true)
        try data.write(to: folder.url.appendingPathComponent("mods/other/fonts/Other.ttf"))
        // The folder's own, and those of the views the layout places: no other view's.
        let found = PartFiles.fontFiles(views: ["win98", "../other", "missing"], in: folder)
        XCTAssertEqual(Set(found.keys), [.init(view: nil, file: "Geist.ttf"), .init(view: nil, file: "Geist.OTF"), .init(view: "win98", file: "Pixel.ttf")])
        XCTAssertEqual(Set(found.keys.map(\.key)), ["/Geist.ttf", "/Geist.OTF", "win98/Pixel.ttf"])
        XCTAssertEqual(PartFiles.font(.init(view: "win98", file: "Pixel.ttf"), in: folder), data)
        XCTAssertNil(PartFiles.font(.init(view: "../other", file: "Other.ttf"), in: folder))
        XCTAssertNil(PartFiles.font(.init(view: nil, file: "../keys.json"), in: folder))
        // A link is never followed; a file past the limit is not read; and no more than the count are listed.
        let secret = folder.url.appendingPathComponent("keys.json")
        try Data("{}".utf8).write(to: secret)
        try FileManager.default.createSymbolicLink(at: fonts.appendingPathComponent("link.ttf"), withDestinationURL: secret)
        XCTAssertNil(PartFiles.font(.init(view: nil, file: "link.ttf"), in: folder))
        try Data(count: PartFiles.fontBytes + 1).write(to: fonts.appendingPathComponent("huge.ttf"))
        XCTAssertNil(PartFiles.font(.init(view: nil, file: "huge.ttf"), in: folder))
        for index in 0..<30 { try data.write(to: fonts.appendingPathComponent("more-\(index).ttf")) }
        XCTAssertEqual(PartFiles.fontFiles(views: ["win98"], in: folder).count, PartFiles.fontCount)
    }

    /// A font a look brings is loaded for Coral alone, from memory, and let go when no window's layout names it. Only
    /// a file the person kept the layout with, byte for byte; only one of a family the layout names; and never under
    /// a name that is on the Mac already.
    func testALooksFontsAreLoadedForCoralAloneAndLetGo() async throws {
        let data = try renamed()
        let family = "AriaQ"
        let fonts = folder.url.appendingPathComponent("fonts", isDirectory: true)
        try FileManager.default.createDirectory(at: fonts, withIntermediateDirectories: true)
        try data.write(to: fonts.appendingPathComponent("Renamed.ttf"))
        try Data("no font".utf8).write(to: fonts.appendingPathComponent("Words.ttf"))
        let real = try Data(contentsOf: URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Arial.ttf"))
        try real.write(to: fonts.appendingPathComponent("Taken.ttf"))
        let kept = ["/Renamed.ttf": LookFont.hash(data), "/Words.ttf": LookFont.hash(Data("no font".utf8)), "/Taken.ttf": LookFont.hash(real)]
        let loader = LookFonts()
        XCTAssertFalse(LookFont.isAvailable(family))
        let one = NSObject(), two = NSObject()
        // Not for a family the layout doesn't name, whatever is in the folder.
        await loader.hold(.init(views: [], families: ["Some Other Family"], kept: kept), for: ObjectIdentifier(one), in: folder)
        XCTAssertFalse(LookFont.isAvailable(family))
        loader.release(ObjectIdentifier(one))
        // Not a file that is no longer the one the person kept the layout with.
        await loader.hold(.init(views: [], families: [family], kept: ["/Renamed.ttf": LookFont.hash(Data("other bytes".utf8))]), for: ObjectIdentifier(one), in: folder)
        XCTAssertFalse(LookFont.isAvailable(family))
        // Not a file the person never kept it with at all.
        await loader.hold(.init(views: [], families: [family], kept: [:]), for: ObjectIdentifier(one), in: folder)
        XCTAssertFalse(LookFont.isAvailable(family))
        loader.release(ObjectIdentifier(one))
        // The one they kept, of the family named: loaded. A family that is on the Mac keeps its own font.
        let before = loader.changes
        await loader.hold(.init(views: [], families: [family, "Arial"], kept: kept), for: ObjectIdentifier(one), in: folder)
        XCTAssertTrue(LookFont.isAvailable(family))
        XCTAssertEqual(loader.changes, before + 1)
        let arial = CTFontCreateWithName("Arial" as CFString, 12, nil)
        XCTAssertEqual((CTFontCopyAttribute(arial, kCTFontURLAttribute) as? URL)?.path, "/System/Library/Fonts/Supplemental/Arial.ttf")
        // Asked for again with nothing changed, nothing is read again.
        await loader.hold(.init(views: [], families: [family, "Arial"], kept: kept), for: ObjectIdentifier(two), in: folder)
        XCTAssertEqual(loader.changes, before + 1)
        // The file saved again with the same font in it: read again, and still loaded.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: fonts.appendingPathComponent("Renamed.ttf").path)
        await loader.hold(.init(views: [], families: [family, "Arial"], kept: kept), for: ObjectIdentifier(two), in: folder)
        XCTAssertEqual(loader.changes, before + 2)
        XCTAssertTrue(LookFont.isAvailable(family))
        // Held while either window names it; a window that names none (a layout never kept) holds none.
        await loader.hold(nil, for: ObjectIdentifier(one), in: folder)
        XCTAssertTrue(LookFont.isAvailable(family))
        loader.release(ObjectIdentifier(two))
        XCTAssertFalse(LookFont.isAvailable(family))
        // Nothing was written anywhere: the folder holds what the test put there.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fonts.path).sorted(), ["Renamed.ttf", "Taken.ttf", "Words.ttf"])
    }

    /// A font is used when it is there to draw with, and font files are read only for a layout the person kept, and
    /// only the files that were there when they did.
    func testAFontALookNamesIsUsedOnlyWhenItIsThere() throws {
        let themes = LookThemes()
        let said = try layout(#""font": "Menlo", "ui_font": "No Such Family 4711", "font_size": 14"#)
        let shown = try XCTUnwrap(themes.shown(for: said, fonts: true, in: folder))
        XCTAssertEqual(shown.font, "Menlo")
        XCTAssertNil(shown.uiFont)
        XCTAssertEqual(shown.fontSize, 14)
        let held = try XCTUnwrap(themes.shown(for: said, fonts: false, in: folder))
        XCTAssertNil(held.font)
        // The system's own font by its dotted names is no family to look for.
        XCTAssertNil(try XCTUnwrap(themes.shown(for: try layout(#""ui_font": ".SystemUIFont", "font_size": 14"#), fonts: true, in: folder)).uiFont)
        XCTAssertTrue(LookFont.isAvailable("Menlo"))
        XCTAssertFalse(LookFont.isAvailable("No Such Family 4711"))

        // A window asks for font files only for a layout of the list that the person kept, with the files it had then.
        let fonts = folder.url.appendingPathComponent("fonts", isDirectory: true)
        try FileManager.default.createDirectory(at: fonts, withIntermediateDirectories: true)
        try font(tables: plainTables).write(to: fonts.appendingPathComponent("Brand.ttf"))
        try FileManager.default.createDirectory(at: folder.url.appendingPathComponent("mods/pane-title/fonts", isDirectory: true), withIntermediateDirectories: true)
        try font(tables: plainTables).write(to: folder.url.appendingPathComponent("mods/pane-title/fonts/Title.otf"))
        let store = YoursLayout(folder: folder)
        store.available = { true }
        var headed = try layout(#""ui_font": "Brand""#, canvas: #""pane": { "lone": true, "header": { "content": { "mod": "pane-title" } } }"#)
        headed.name = "branded"
        XCTAssertTrue(PartFiles.setLayout(headed.fileText, name: "branded", in: folder))
        store.readAll()
        let ui = WorkspaceUI(layout: try XCTUnwrap(store.layouts["branded"], "\(store.problems)"))
        ui.yoursLayout = store
        XCTAssertNil(ui.lookFontAsk)
        // Named by `layout.json` and never picked: in use, with no font file read.
        store.follow(chosen: "branded")
        XCTAssertEqual(store.shown.name, "branded")
        XCTAssertNil(ui.lookFontAsk)
        // Picked: the files that are there now are the ones it brings, the header's view's too.
        XCTAssertFalse(store.choose("branded", keeping: true))
        let ask = try XCTUnwrap(ui.lookFontAsk)
        XCTAssertEqual(ask.views, ["pane-title"])
        XCTAssertEqual(ask.families, ["Brand"])
        XCTAssertEqual(Set(ask.kept.keys), ["/Brand.ttf", "pane-title/Title.otf"])
        // A file that arrives later is not among them: picked again with no card, the files kept stay as they were,
        // and the layout asks with its card before the new one is kept (docs/36 §10.6).
        try font(tables: plainTables).write(to: fonts.appendingPathComponent("Later.ttf"))
        XCTAssertEqual(Set(try XCTUnwrap(ui.lookFontAsk).kept.keys), ["/Brand.ttf", "pane-title/Title.otf"])
        XCTAssertTrue(store.asksFirst("branded"))
        store.choose("branded", keeping: true)
        XCTAssertEqual(Set(try XCTUnwrap(ui.lookFontAsk).kept.keys), ["/Brand.ttf", "pane-title/Title.otf"])
        store.choose("branded", keeping: true, fonts: store.fontHashes(for: try XCTUnwrap(store.layouts["branded"])))
        XCTAssertEqual(Set(try XCTUnwrap(ui.lookFontAsk).kept.keys), ["/Brand.ttf", "/Later.ttf", "pane-title/Title.otf"])
        // A look that names no font asks for none, and Coral's own layout never does.
        XCTAssertNil(WorkspaceUI(layout: try layout(#""font_size": 14"#)).lookFontAsk)
        XCTAssertNil(WorkspaceUI(layout: .coral).shownLook)
        // What was kept survives being written and read, and is cut to what a record holds.
        let record = try JSONDecoder().decode(LayoutRecord.self, from: JSONEncoder().encode(store.record))
        XCTAssertEqual(record.held.fonts["branded"]?.count, 3)
        XCTAssertEqual(try JSONDecoder().decode(LayoutRecord.self, from: Data(#"{"used":{}}"#.utf8)).fonts, [:])
    }

    // MARK: The guide and the words

    /// The agents' guide says the look with the window's own numbers, and what it says loads.
    func testTheGuideSaysTheLookAsTheWindowReadsIt() throws {
        let guide = PartGuide.agentsMarkdown(PartFiles.guideHost(for: folder))
        let names = LayoutLook.colorNames.filter { !$0.hasPrefix("ansi") }.map { "`\($0)`" }.joined(separator: ", ")
        for line in ["The look, on the root only, in herdr's words: `\"theme\"`", "`\"terminal_padding\": [horizontal, vertical]` (the room around the terminal's text, 0 to 64)",
                     "`\"font\"` and `\"font_size\"` (the terminal's, 9 to 24 points)", "A theme is `themes/<name>.json`",
                     "says any of \(names) and `ansi0` to `ansi15` by name", "no look says `needsYou`", "`themes/<name>.error` says why",
                     "in `fonts/` beside `layouts/` or in a mod's own `fonts/` (8 MB a file, 16 files)", "The ask cards and Coral's own sheets show no look"] {
            XCTAssertTrue(guide.contains(line), line)
        }
        XCTAssertFalse(guide.contains("\u{2014}"))
        XCTAssertFalse(names.contains("needsYou"))
        // Every value the guide writes out, on one root; and the theme it describes is a theme.
        let said = try layout(##""theme": { "light": "paper", "dark": "dusk" }, "colors": { "accent": "#a7b4c6" }, "font": "Menlo", "font_size": 13, "ui_font": "Helvetica Neue", "terminal_padding": [14, 12], "terminal_opacity": 0.9"##)
        XCTAssertNil(LayoutRoom.problem(said))
        XCTAssertNoThrow(try LookTheme.read(Data(##"{ "background": "#101010", "foreground": "#eeeeee", "selection": "#333333", "cursor": "#eeeeee", "ansi": [\##(Array(repeating: "\"#808080\"", count: 16).joined(separator: ", "))], "colors": { "accent": "#a7b4c6" } }"##.utf8)))
        // herdr's own names for a color, as the guide answers them.
        for (theirs, ours) in [("background", "canvas"), ("foreground", "text"), ("border", "hairline"), ("muted", "textMuted"), ("dim", "textFaint")] {
            XCTAssertTrue(LayoutLook.colorHint(for: theirs)?.contains("\"\(ours)\"") == true, theirs)
            XCTAssertTrue(LayoutLook.colorNames.contains(ours), ours)
        }
    }

    /// What Settings says under a row the layout takes over, and what the card says of a look before it is used.
    func testTheWordsOfALook() throws {
        var look = ShownLook()
        look.forcesDark = true
        look.fontSize = 14
        let note = try XCTUnwrap(LookNote(title: "Dusk", look: look, contrasted: false))
        // The theme is the person's pick (switching to the layout moved it), so its row says nothing of the layout.
        XCTAssertEqual(note.size, "The layout \u{201C}Dusk\u{201D} sets this while it is on.")
        XCTAssertNil(note.font)
        look.font = "Iosevka"
        let font = try XCTUnwrap(LookNote(title: "Dusk", look: look, contrasted: false))
        XCTAssertEqual(font.font, "From the layout \u{201C}Dusk\u{201D}. Pick a font to keep your own over it.")
        XCTAssertEqual(font.fontName, "Iosevka")
        XCTAssertNil(LookNote(title: "Dusk", look: ShownLook(), contrasted: false))
        func ask(_ look: String, fontFiles: Int) throws -> WorkspaceUI.LayoutAsk {
            let layout = try layout(look)
            return WorkspaceUI.LayoutAsk(entry: LayoutEntry(layout, added: true), layout: layout, source: .list("x"), fontFiles: fontFiles)
        }
        XCTAssertNil(LayoutAskSheet.brings(try ask("", fontFiles: 3)))
        XCTAssertNil(LayoutAskSheet.brings(try ask(#""terminal_padding": [4, 4]"#, fontFiles: 3)))
        XCTAssertEqual(LayoutAskSheet.brings(try ask(#""theme": "dusk""#, fontFiles: 3)), "It brings its own colors.")
        XCTAssertEqual(LayoutAskSheet.brings(try ask(#""ui_font": "Geist""#, fontFiles: 0)), "It brings its own fonts.")
        XCTAssertEqual(LayoutAskSheet.brings(try ask(#""theme": "dusk", "font": "Geist Mono""#, fontFiles: 1)),
                       "It brings its own colors and fonts. Using it loads 1 font file from your Coral folder.")
        XCTAssertEqual(LayoutAskSheet.brings(try ask(#""ui_font": "Geist""#, fontFiles: 4)), "It brings its own fonts. Using it loads 4 font files from your Coral folder.")
        // The system's own font by its dotted name brings nothing.
        XCTAssertNil(LayoutAskSheet.brings(try ask(#""ui_font": ".SystemUIFont""#, fontFiles: 4)))
    }

    // MARK: Samples

    /// The samples a Debug build starts with (`-SampleLayout themed`) are layouts the window shows, and their themes
    /// are themes.
    func testTheSamplesWithALookLoadAndFit() throws {
        for (name, text) in CoralLayout.debugThemes { try writeTheme(name, text) }
        XCTAssertEqual(try LookTheme.read(Data(CoralLayout.debugThemes["sample-dusk"]!.utf8)).isLight, false)
        XCTAssertEqual(try LookTheme.read(Data(CoralLayout.debugThemes["sample-paper"]!.utf8)).isLight, true)
        let themes = LookThemes()
        for name in PartsMenu.themedLayouts {
            let layout = try CoralLayout.debug(name)
            XCTAssertNil(LayoutRoom.problem(layout), name)
            XCTAssertEqual(try CoralLayout.load(Data(layout.fileText.utf8)), layout, name)
            XCTAssertNotNil(themes.shown(for: layout, fonts: true, in: folder), name)
        }
        XCTAssertEqual(themes.shown(for: try CoralLayout.debug("themed"), fonts: true, in: folder)?.forcesDark, true)
        XCTAssertNil(themes.shown(for: try CoralLayout.debug("themed-pair"), fonts: true, in: folder)?.forcesDark)
        let glass = try XCTUnwrap(themes.shown(for: try CoralLayout.debug("themed-glass"), fonts: true, in: folder))
        XCTAssertEqual(glass.terminalOpacity, 0.45)
        XCTAssertLessThan(glass.opacity(dark: true, contrasted: false), 1)
    }
}
