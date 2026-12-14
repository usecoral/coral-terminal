import CoralKit
import XCTest
@testable import CoralTerminal

/// Themes (2026-11-15, Figma TH1 to TH3): one pick colors every window. Coral's own is Coral Light and Charcoal, Black
/// keeps the true black Dark had; a theme file has one side; a layout that names a theme moves the pick when it is
/// switched to, and the way back puts it back; a font the person picked stays over a layout's. Every test has its
/// own temp folder; nothing reads or writes the person's own.
@MainActor
final class ThemePickTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!

    override func setUpWithError() throws {
        var template = Array((NSTemporaryDirectory() + "themes.XXXXXX").utf8CString)
        root = URL(fileURLWithPath: try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) }))
        folder = ConfigFolder(url: root.appendingPathComponent("Parts", isDirectory: true))
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func layout(_ look: String) throws -> CoralLayout {
        let body = #""children": [ { "type": "block", "content": "coral/sidebar" }, { "type": "column", "children": [ { "type": "block", "content": "coral/topbar" }, { "type": "block", "content": "coral/canvas" } ] } ]"#
        return try CoralLayout.load(Data("""
            { "name": "x", "api": 2, "root": { "id": "root", "type": "row", \(look)\(look.isEmpty ? "" : ", ")\(body) },
              "sidebar": ["coral/tabs", "coral/projects"],
              "topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] } }
            """.utf8))
    }

    private func writeTheme(_ name: String, background: String) throws {
        let themes = folder.url.appendingPathComponent("themes", isDirectory: true)
        try FileManager.default.createDirectory(at: themes, withIntermediateDirectories: true)
        let ansi = Array(repeating: "\"#9a9ab0\"", count: 16).joined(separator: ", ")
        let text = ##"{ "background": "\##(background)", "foreground": "#e8e8f0", "selection": "#44465a", "ansi": [\##(ansi)] }"##
        try Data(text.utf8).write(to: themes.appendingPathComponent(name + ".json"))
    }

    // MARK: Coral's own

    func testCharcoalIsDarkAndEveryColorReads() {
        let charcoal = TerminalColors.dark
        XCTAssertEqual(charcoal.background, 0x121212)
        XCTAssertEqual(charcoal.foreground, 0xFAF9F6)
        func ratio(_ one: UInt32, _ other: UInt32) -> Double {
            LayoutContrast.ratio(LayoutContrast.luminance(.init(hex: one)), LayoutContrast.luminance(.init(hex: other)))
        }
        XCTAssertGreaterThanOrEqual(ratio(charcoal.foreground, charcoal.background), 4.5)
        // The 14 colors programs write words in; 0 and 8 are the blacks.
        for index in charcoal.palette.indices where index != 0 && index != 8 {
            XCTAssertGreaterThanOrEqual(ratio(charcoal.palette[index], charcoal.background), 4.5, "ansi\(index)")
        }
        XCTAssertGreaterThanOrEqual(ratio(charcoal.foreground, charcoal.selection), 4.5)
        // Holding changes nothing of Coral's own.
        XCTAssertEqual(LookPalette.heldTerminal(charcoal, own: charcoal), charcoal)
        XCTAssertEqual(TerminalColors.black.background, 0x000000)
    }

    func testNothingPickedIsCoralsOwnAndBlackChangesOnlyTheDarkTerminal() throws {
        let themes = LookThemes()
        let plain = try layout("")
        XCTAssertNil(themes.shown(for: plain, fonts: true, in: folder, picked: .some(nil)))
        XCTAssertNil(themes.shown(for: plain, fonts: true, in: folder, picked: .some(.one("coral"))))
        let black = try XCTUnwrap(themes.shown(for: plain, fonts: true, in: folder, picked: .some(.one("black"))))
        XCTAssertNil(black.forcesDark, "both sides: the window follows Settings")
        XCTAssertNil(black.light)
        let dark = try XCTUnwrap(black.dark)
        XCTAssertEqual(dark.terminal, .black)
        // The window keeps Coral's own cards: only the terminal's own colors change.
        XCTAssertEqual(Set(dark.slots.keys), [.terminal, .terminalText])
        XCTAssertEqual(black.engineLines(dark: true, contrasted: false)?.contains("background = #000000"), true)
        XCTAssertNil(black.engineLines(dark: false, contrasted: false))
    }

    // MARK: Theme files

    func testAThemeFileHasOneSideAndKeepsTheWindowOnIt() throws {
        try writeTheme("dusk", background: "#1a1b26")
        try writeTheme("sand", background: "#f6f1e7")
        let themes = LookThemes()
        let plain = try layout("")
        XCTAssertEqual(themes.shown(for: plain, fonts: true, in: folder, picked: .some(.one("dusk")))?.forcesDark, true)
        XCTAssertEqual(themes.shown(for: plain, fonts: true, in: folder, picked: .some(.one("sand")))?.forcesDark, false)
        // One that isn't there shows Coral's own.
        XCTAssertNil(themes.shown(for: plain, fonts: true, in: folder, picked: .some(.one("gone"))))

        let entries = themes.entries(in: folder, files: true)
        let featured = BundledThemes.featured.map(\.title)
        XCTAssertEqual(entries.map(\.title), ["Coral", "Black"] + featured + ["dusk", "sand"])
        XCTAssertEqual(entries.suffix(2).map(\.sides), ["Dark only", "Light only"])
        XCTAssertEqual(entries[0...1].map(\.sides), ["Light and Dark", "Light and Dark"])
        XCTAssertEqual(entries[2 + featured.count].pick, .one("dusk"))
        XCTAssertNil(entries[0].pick)
        // Files are listed only in a build that places views; Coral's own and the gallery's always.
        XCTAssertEqual(themes.entries(in: folder, files: false).map(\.title), ["Coral", "Black"] + featured)
        // A file that takes one of Coral's names isn't listed: Coral's own wins.
        try writeTheme("black", background: "#202020")
        XCTAssertEqual(themes.entries(in: folder, files: true).filter { $0.title == "Black" }.count, 1)
        XCTAssertEqual(LookThemes.shownEntry(.one("gone"), in: entries)?.title, "Coral")
    }

    func testThePickWinsOverTheLayoutsThemeInAWindowAndNotInItsDrawing() throws {
        try writeTheme("dusk", background: "#1a1b26")
        let themes = LookThemes()
        let said = try layout(#""theme": "dusk""#)
        // The small drawing of a layout shows its own theme.
        XCTAssertEqual(themes.shown(for: said, fonts: false, in: folder)?.forcesDark, true)
        // A window shows the person's pick.
        XCTAssertNil(themes.shown(for: said, fonts: true, in: folder, picked: .some(nil)))
    }

    func testAFontThePersonPickedStaysOverTheLayouts() throws {
        let themes = LookThemes()
        let said = try layout(#""font": "Menlo""#)
        XCTAssertEqual(themes.shown(for: said, fonts: true, in: folder, picked: .some(nil))?.font, "Menlo")
        XCTAssertNil(themes.shown(for: said, fonts: true, in: folder, picked: .some(nil), ownFont: true)?.font)
    }

    // MARK: Settings

    func testThePickIsKeptAndALayoutsSwitchSaysWhatItReplaced() throws {
        let database = try TerminalDatabase.inMemory()
        let settings = TerminalSettings(database: database)
        settings.colorTheme = .one("black")
        XCTAssertEqual(TerminalSettings(database: database).colorTheme, .one("black"), "kept")
        settings.switchTheme(to: .one("dusk"), byLayout: "Cockpit")
        XCTAssertEqual(settings.colorTheme, .one("dusk"))
        XCTAssertEqual(settings.themeSwitch, .init(layout: "Cockpit", before: .one("black")))
        // Picking a theme takes the line away.
        settings.colorTheme = nil
        XCTAssertNil(settings.themeSwitch)
        // Coral's own by name is nothing picked, from a layout's switch and from what was kept.
        settings.colorTheme = .one("coral")
        XCTAssertNil(settings.colorTheme)
        settings.colorTheme = .one("black")
        settings.switchTheme(to: LayoutLook.ThemeChoice.one("coral").picked, byLayout: "Plain")
        XCTAssertNil(settings.colorTheme)
        XCTAssertEqual(settings.themeSwitch?.before, .one("black"))
        // A pair a layout named codes and reads back.
        settings.colorTheme = .pair(light: "sand", dark: "dusk")
        XCTAssertEqual(TerminalSettings(database: database).colorTheme, .pair(light: "sand", dark: "dusk"))
        settings.resetAll()
        XCTAssertNil(settings.colorTheme)
    }

    // MARK: Actions

    func testLookThemeTakesAThemesName() throws {
        XCTAssertEqual(try CoralAction(name: "look.theme", arguments: ["black"]), .lookTheme("black"))
        XCTAssertThrowsError(try CoralAction(name: "look.theme", arguments: ["../evil"]))
        XCTAssertThrowsError(try CoralAction(name: "look.theme", arguments: [""]))
        XCTAssertEqual(CoralAction.Name.lookTheme.fromViews, .free)
        let item = try XCTUnwrap(CommandList.entry(for: .lookTheme))
        XCTAssertEqual(item.pick, .theme)
        XCTAssertEqual(CommandList.action(item, choice: "black", in: WorkspaceModel(source: SampleWorkspace())), .lookTheme("black"))
    }
}
