import CoralKit
import XCTest
@testable import CoralTerminal

/// The gallery's themes in the app (Figma TG1 to TG4): the bundle, how a pick finds them, which side one sets, Random,
/// the grid's list, files Coral writes and theme links. Every test that touches files has its own temp folder.
@MainActor
final class GalleryThemesTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!

    override func setUpWithError() throws {
        var template = Array((NSTemporaryDirectory() + "gthemes.XXXXXX").utf8CString)
        root = URL(fileURLWithPath: try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) }))
        folder = ConfigFolder(url: root.appendingPathComponent("Parts", isDirectory: true))
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: The bundle

    func testTheBundleHasAll189AndEachReadsAsAThemeFile() throws {
        let all = BundledThemes.all
        XCTAssertEqual(all.count, 189)
        XCTAssertEqual(Set(all.map(\.slug)).count, all.count, "slugs are unique")
        for theme in all {
            XCTAssertTrue(LayoutLook.isThemeName(theme.slug), theme.slug)
            XCTAssertNil(CoralTheme(name: theme.slug), "\(theme.slug) is one of Coral's own")
            XCTAssertEqual(BundledThemes.slug(theme.title), theme.slug, "the site's slug rule")
            XCTAssertEqual(theme.theme.ansi.count, 16)
            // What Save as my theme writes reads back the same, through the strict reader.
            XCTAssertEqual(try LookTheme.read(Data(theme.theme.fileText.utf8)), theme.theme, theme.slug)
            XCTAssertFalse(theme.license.isEmpty)
            XCTAssertTrue(theme.source.isEmpty || theme.source.hasPrefix("https://"), theme.slug)
        }
        XCTAssertEqual(all.filter { !$0.isLight }.count, 151)
    }

    func testTheSlugRule() {
        XCTAssertEqual(BundledThemes.slug("Catppuccin Mocha"), "catppuccin-mocha")
        XCTAssertEqual(BundledThemes.slug("  Rosé -- Pine!  "), "ros-pine")
        XCTAssertEqual(BundledThemes.slug("0x96f"), "0x96f")
        XCTAssertEqual(BundledThemes.slug("GitHub Dark (Default)"), "github-dark-default")
    }

    /// A theme whose selection Ghostty draws by inverting (selection = foreground) gets a quarter of the way from the
    /// background to the foreground; the others keep Ghostty's own. Held to the site's list when the repo is there.
    func testTheSelectionRule() throws {
        let first = try XCTUnwrap(BundledThemes.theme("0x96f"))
        XCTAssertEqual(first.theme.background, 0x262427)
        XCTAssertEqual(first.theme.foreground, 0xFCFCFA)
        XCTAssertEqual(first.theme.selection, 0x5C5A5C, "mix(#262427, #fcfcfa, 0.25), rounded")

        let site = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("site/lib/ghostty-themes.json")
        guard let data = try? Data(contentsOf: site) else { throw XCTSkip("no site list beside the tests") }
        struct List: Decodable {
            struct Entry: Decodable { let name: String; let bg: String; let fg: String; let selBg: String }
            let themes: [Entry]
        }
        func hex(_ text: String) -> UInt32 { UInt32(text.dropFirst(), radix: 16)! }
        func mix(_ a: UInt32, _ b: UInt32) -> UInt32 {
            [16, 8, 0].reduce(0) { out, shift in
                let x = Double((a >> UInt32(shift)) & 0xFF), y = Double((b >> UInt32(shift)) & 0xFF)
                return out | UInt32((x + (y - x) * 0.25).rounded(.toNearestOrAwayFromZero)) << UInt32(shift)
            }
        }
        let list = try JSONDecoder().decode(List.self, from: data)
        XCTAssertEqual(list.themes.count, 189)
        var inverted = 0
        for entry in list.themes {
            let theme = try XCTUnwrap(BundledThemes.theme(BundledThemes.slug(entry.name)), entry.name)
            if entry.selBg.lowercased() == entry.fg.lowercased() {
                inverted += 1
                XCTAssertEqual(theme.theme.selection, mix(hex(entry.bg), hex(entry.fg)), entry.name)
            } else {
                XCTAssertEqual(theme.theme.selection, hex(entry.selBg), entry.name)
            }
        }
        XCTAssertEqual(inverted, 41)
    }

    func testABadEntryIsLeftOut() {
        let ansi = Array(repeating: "\"#808080\"", count: 16).joined(separator: ",")
        let good = ##"{"background":"#000000","foreground":"#ffffff","selection":"#333333","ansi":[\##(ansi)]}"##
        let text = """
            [{"slug":"fine","title":"Fine","license":"MIT","source":"https://x","theme":\(good)},
             {"slug":"fine","title":"Again","license":"MIT","source":"https://x","theme":\(good)},
             {"slug":"coral","title":"Coral","license":"MIT","source":"https://x","theme":\(good)},
             {"slug":"bad name","title":"Bad","license":"MIT","source":"https://x","theme":\(good)},
             {"slug":"extra","title":"Extra","license":"MIT","source":"https://x","theme":{"background":"#000000","wat":1}}]
            """
        XCTAssertEqual(BundledThemes.load(Data(text.utf8)).map(\.slug), ["fine"])
    }

    func testTheFeaturedFamiliesAreThereAndEachSideIsItsOwn() throws {
        XCTAssertEqual(BundledThemes.featured.count, 10)
        for featured in BundledThemes.featured {
            switch featured.pick {
            case .one(let name):
                XCTAssertNotNil(BundledThemes.theme(name), name)
            case .pair(let light, let dark):
                XCTAssertEqual(BundledThemes.theme(light)?.isLight, true, light)
                XCTAssertEqual(BundledThemes.theme(dark)?.isLight, false, dark)
            }
        }
    }

    // MARK: Finding a theme by its name

    func testAGalleryNameWorksWithoutFilesAndAFileOfThatNameWins() throws {
        let themes = LookThemes()
        XCTAssertEqual(themes.theme("nord", in: folder, files: false)?.background, BundledThemes.theme("nord")?.theme.background)
        XCTAssertEqual(themes.theme("nord", in: folder, files: true)?.background, BundledThemes.theme("nord")?.theme.background)
        XCTAssertNil(themes.theme("coral", in: folder, files: false), "Coral's own need no theme")
        XCTAssertNil(themes.theme("nothing-here", in: folder, files: true))

        let themesFolder = folder.url.appendingPathComponent("themes", isDirectory: true)
        try FileManager.default.createDirectory(at: themesFolder, withIntermediateDirectories: true)
        let mine = LookTheme(background: 0x101010, foreground: 0xEEEEEE, selection: 0x444444, ansi: Array(repeating: 0x888888, count: 16))
        try Data(mine.fileText.utf8).write(to: themesFolder.appendingPathComponent("nord.json"))
        themes.look()
        XCTAssertEqual(themes.theme("nord", in: folder, files: true)?.background, 0x101010, "the person's file wins")
        XCTAssertEqual(themes.theme("nord", in: folder, files: false)?.background, BundledThemes.theme("nord")?.theme.background,
                       "files only where views are placed")

        // A window shows a gallery theme by its one side, as a file's.
        let plain = try CoralLayout.load(Data("""
            { "name": "x", "api": 2, "root": { "id": "root", "type": "row", "children": [ { "type": "block", "content": "coral/sidebar" }, { "type": "column", "children": [ { "type": "block", "content": "coral/topbar" }, { "type": "block", "content": "coral/canvas" } ] } ] },
              "sidebar": ["coral/tabs", "coral/projects"], "topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] } }
            """.utf8))
        XCTAssertEqual(themes.shown(for: plain, fonts: true, in: folder, picked: .some(.one("molokai")))?.forcesDark, true)
        XCTAssertEqual(themes.shown(for: plain, fonts: true, in: folder, picked: .some(.one("github-light-default")))?.forcesDark, false)
    }

    func testTheGridListsWhatThePersonAdded() {
        let themes = LookThemes()
        let entries = themes.entries(in: folder, files: false, added: ["molokai", "nope", "kanagawa-wave"])
        XCTAssertEqual(entries.map(\.title), ["Coral", "Black"] + BundledThemes.featured.map(\.title) + ["Molokai"],
                       "a name the app doesn't have is left out, one the grid has already isn't twice")
        XCTAssertEqual(entries.last?.detail, "Dark only")
        XCTAssertEqual(entries.first { $0.title == "Kanagawa" }?.detail, "Dark only")
        XCTAssertEqual(entries.first { $0.title == "Nord" }?.detail, "Light + Dark")
        // A pair More themes made shows as its own tile, so the pick has its ring.
        let mixed = themes.entries(in: folder, files: false, extra: .pair(light: "coral", dark: "molokai"))
        XCTAssertEqual(mixed.last?.title, "Coral + Molokai")
        XCTAssertEqual(LookThemes.shownEntry(.pair(light: "coral", dark: "molokai"), in: mixed)?.title, "Coral + Molokai")
    }

    func testThePreviewShowsTheSideThePickShows() {
        let themes = LookThemes()
        XCTAssertEqual(themes.shownSide(nil, dark: true, in: folder, files: false).colors, .dark)
        let mocha = themes.shownSide(.pair(light: "catppuccin-latte", dark: "catppuccin-mocha"), dark: true, in: folder, files: false)
        XCTAssertEqual(mocha.name, "catppuccin-mocha")
        XCTAssertTrue(mocha.dark)
        // One side keeps the window on it, whatever Settings say.
        let dracula = themes.shownSide(.one("molokai"), dark: false, in: folder, files: false)
        XCTAssertEqual(dracula.name, "molokai")
        XCTAssertTrue(dracula.dark)
    }

    // MARK: Which side a theme sets

    func testADarkThemeSetsDarkAndALightOneLightTheOtherSideStays() {
        func use(_ name: String, over pick: LayoutLook.ThemeChoice?) -> LayoutLook.ThemeChoice? {
            ThemeSides.use(name, light: BundledThemes.theme(name)?.isLight ?? false, over: pick) { BundledThemes.theme($0)?.isLight }
        }
        XCTAssertEqual(use("molokai", over: nil), .pair(light: "coral", dark: "molokai"))
        XCTAssertEqual(use("github-light-default", over: nil), .pair(light: "github-light-default", dark: "coral"))
        XCTAssertEqual(use("catppuccin-macchiato", over: .pair(light: "catppuccin-latte", dark: "catppuccin-mocha")),
                       .pair(light: "catppuccin-latte", dark: "catppuccin-macchiato"))
        XCTAssertEqual(use("catppuccin-latte", over: .one("catppuccin-mocha")), .pair(light: "catppuccin-latte", dark: "catppuccin-mocha"),
                       "a one-sided pick keeps its side")
        XCTAssertEqual(use("nord", over: .one("github-light-default")), .pair(light: "github-light-default", dark: "nord"))
        XCTAssertEqual(use("nord", over: .one("molokai")), .one("nord"), "a one-sided pick stays one-sided")
        XCTAssertEqual(use("github-light-default", over: .one("black")), .pair(light: "github-light-default", dark: "black"),
                       "Coral's own are pair members")
        XCTAssertEqual(use("nord", over: .one("gone")), .pair(light: "coral", dark: "nord"), "a pick that doesn't load is Coral's own")
        // Coral's own both ways is nothing picked; Coral Light with Black is Black.
        XCTAssertNil(ThemeSides.use("coral", light: false, over: .pair(light: "coral", dark: "molokai")) { _ in nil })
        XCTAssertEqual(ThemeSides.use("black", light: false, over: nil) { _ in nil }, .one("black"))
        XCTAssertEqual(ThemeSides.use("coral", light: true, over: .pair(light: "github-light-default", dark: "black")) { _ in nil }, .one("black"))
    }

    /// A one-sided pick keeps the windows on its side whatever Appearance says: what replaces it on that side keeps
    /// them there, so Keep or Use never flips the windows back to Coral's other side.
    func testKeepingOverAOneSidedPickKeepsWhatShows() throws {
        let isLight: (String) -> Bool? = { BundledThemes.theme($0)?.isLight }
        XCTAssertEqual(ThemeSides.use("tokyonight", light: false, over: .one("kanagawa-wave"), isLight: isLight), .one("tokyonight"))
        XCTAssertEqual(ThemeSides.use("nord-light", light: true, over: .one("github-light-default"), isLight: isLight), .one("nord-light"))
        // The other side makes a pair that keeps the one-sided theme where it was.
        XCTAssertEqual(ThemeSides.use("nord-light", light: true, over: .one("kanagawa-wave"), isLight: isLight),
                       .pair(light: "nord-light", dark: "kanagawa-wave"))
        // Through Keep, with the windows on Kanagawa's dark side while Appearance is Light.
        let settings = TerminalSettings(database: try TerminalDatabase.inMemory())
        settings.colorTheme = .one("kanagawa-wave")
        let trial = ThemeTrial()
        trial.rollAgain(dark: true)
        let rolled = try XCTUnwrap(trial.roll?.slug)
        trial.keep(settings)
        XCTAssertEqual(settings.colorTheme, .one(rolled))
    }

    func testInUseSaysTheSide() {
        let pick = LayoutLook.ThemeChoice.pair(light: "catppuccin-latte", dark: "catppuccin-mocha")
        XCTAssertEqual(ThemeSides.inUse("catppuccin-mocha", in: pick, isLight: false), true)
        XCTAssertEqual(ThemeSides.inUse("catppuccin-latte", in: pick, isLight: true), false)
        XCTAssertNil(ThemeSides.inUse("catppuccin-frappe", in: pick, isLight: false))
        XCTAssertEqual(ThemeSides.inUse("molokai", in: .one("molokai"), isLight: false), true)
        XCTAssertNil(ThemeSides.inUse("molokai", in: nil, isLight: false))
    }

    // MARK: Random

    func testRandomNeverShowsTheSameTwiceInARow() {
        var random = SplitMix(seed: 7)
        let candidates = BundledThemes.all.filter { !$0.isLight }.map(\.slug)
        var last: String?
        var seen = Set<String>()
        for _ in 0..<1000 {
            let next = ThemeRoll.next(from: candidates, after: last, using: &random)
            XCTAssertNotNil(next)
            XCTAssertNotEqual(next, last)
            XCTAssertTrue(candidates.contains(next ?? ""))
            seen.insert(next ?? "")
            last = next
        }
        XCTAssertGreaterThan(seen.count, 100, "it goes round them all")
        XCTAssertEqual(ThemeRoll.next(from: ["only"], after: "only", using: &random), "only")
        XCTAssertNil(ThemeRoll.next(from: [], after: nil, using: &random))
    }

    func testRandomTriesTheSideShownAndKeepAddsIt() throws {
        let settings = TerminalSettings(database: try TerminalDatabase.inMemory())
        let trial = ThemeTrial()
        trial.rollAgain(dark: true)
        let first = try XCTUnwrap(trial.roll)
        XCTAssertEqual(BundledThemes.theme(first.slug)?.isLight, false)
        XCTAssertEqual(trial.trying, .some(.one(first.slug)))
        XCTAssertNil(settings.colorTheme, "nothing changes for good")
        trial.rollAgain(dark: true)
        XCTAssertNotEqual(trial.roll?.slug, first.slug)
        XCTAssertEqual(trial.roll?.count, 2)
        trial.back()
        XCTAssertNil(trial.trying)
        XCTAssertNil(trial.roll)

        trial.rollAgain(dark: false)
        let light = try XCTUnwrap(trial.roll?.slug)
        XCTAssertEqual(BundledThemes.theme(light)?.isLight, true)
        trial.use(light, settings)
        XCTAssertEqual(settings.addedThemes, [light])
        XCTAssertNil(trial.trying)
        guard case .pair(let pairLight, _)? = settings.colorTheme else { return XCTFail("a pair") }
        XCTAssertEqual(pairLight, light)
    }

    // MARK: The grid's list

    func testAddedThemesAreKept() throws {
        let database = try TerminalDatabase.inMemory()
        let settings = TerminalSettings(database: database)
        settings.addTheme("molokai")
        settings.addTheme("molokai")
        settings.addTheme("not-a-gallery-theme")
        settings.addTheme("nord")
        XCTAssertEqual(settings.addedThemes, ["molokai", "nord"])
        XCTAssertEqual(TerminalSettings(database: database).addedThemes, ["molokai", "nord"], "kept")
        // What was kept is read strictly: names the app doesn't have and repeats go.
        try database.setSetting(["nord", "gone", "nord", "../x", "molokai"], for: TerminalSettings.Key.addedThemes)
        XCTAssertEqual(TerminalSettings(database: database).addedThemes, ["nord", "molokai"])
        settings.resetAll()
        XCTAssertEqual(settings.addedThemes, [])
        XCTAssertEqual(TerminalSettings(database: database).addedThemes, [])
    }

    // MARK: Files Coral writes

    /// The folder may not tell "Nord.json" from "nord.json", and a file wins over the gallery's theme of its name: a
    /// name of another case is taken too.
    func testANameOfAnotherCaseIsTaken() throws {
        for name in ["Nord", "NORD", "CORAL", "Coral", "Black", "Catppuccin-Mocha", "catppuccin-MOCHA"] {
            XCTAssertTrue(ThemeNames.reserved(name), name)
        }
        XCTAssertFalse(ThemeNames.reserved("Sunset"))
        let text = try XCTUnwrap(BundledThemes.theme("nord")).theme.fileText
        XCTAssertEqual(PartFiles.addTheme(named: "Nord", in: folder, text: text, taken: ThemeNames.reserved), "Nord-2")
        XCTAssertEqual(PartFiles.addTheme(named: "CORAL", in: folder, text: text, taken: ThemeNames.reserved), "CORAL-2")
        XCTAssertEqual(PartFiles.addTheme(named: "Catppuccin-Mocha", in: folder, text: text, taken: ThemeNames.reserved), "Catppuccin-Mocha-2")
        // A file the person has, by another case.
        XCTAssertEqual(PartFiles.addTheme(named: "Sunset", in: folder, text: text, taken: ThemeNames.reserved), "Sunset")
        XCTAssertEqual(PartFiles.freeThemeName("sunset", in: folder, taken: ThemeNames.reserved), "sunset-2")
        XCTAssertEqual(PartFiles.addTheme(named: "sunset", in: folder, text: text, taken: ThemeNames.reserved), "sunset-2")
        XCTAssertEqual(PartFiles.addTheme(named: "nord-2", in: folder, text: text, taken: ThemeNames.reserved), "nord-2-2",
                       "Nord-2 is there")
        let themes = LookThemes()
        XCTAssertEqual(themes.theme("nord", in: folder, files: true), BundledThemes.theme("nord")?.theme, "nothing shadows the gallery's")
    }

    func testAThemeFileIsNeverWrittenOverAndNeverTakesAGalleryName() throws {
        let theme = try XCTUnwrap(BundledThemes.theme("nord")).theme
        let reserved: (String) -> Bool = { CoralTheme(name: $0) != nil || BundledThemes.theme($0) != nil }
        XCTAssertEqual(PartFiles.freeThemeName("sunset", in: folder, taken: reserved), "sunset")
        XCTAssertEqual(PartFiles.addTheme(named: "sunset", in: folder, text: theme.fileText, taken: reserved), "sunset")
        XCTAssertEqual(PartFiles.freeThemeName("sunset", in: folder, taken: reserved), "sunset-2")
        XCTAssertEqual(PartFiles.addTheme(named: "sunset", in: folder, text: "{}", taken: reserved), "sunset-2")
        XCTAssertEqual(PartFiles.addTheme(named: "nord", in: folder, text: theme.fileText, taken: reserved), "nord-2", "a gallery name is taken")
        XCTAssertEqual(PartFiles.addTheme(named: "coral", in: folder, text: theme.fileText, taken: reserved), "coral-2")
        let file = folder.url.appendingPathComponent("themes/sunset.json")
        XCTAssertEqual(try LookTheme.read(Data(contentsOf: file)), theme, "the first is as written")
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.url.appendingPathComponent("themes").path)
        XCTAssertFalse(names.contains { $0.hasSuffix(".tmp") })
    }

    // MARK: Links

    private func link(_ text: String) -> ThemeLink? {
        URL(string: text).flatMap { ThemeLink($0) { BundledThemes.theme($0) != nil } }
    }

    private let ansi: String = (0..<16).map { (index: Int) -> String in
        let red: Int = index * 9, green: Int = 40 + index * 5, blue: Int = 200 - index * 7
        return String(format: "%02x%02x%02x", red, green, blue)
    }.joined(separator: ",")

    func testALinkNamesAGalleryTheme() {
        XCTAssertEqual(link("coral-terminal://theme?name=nord")?.kind, .builtIn("nord"))
        XCTAssertEqual(link("coral-terminal://theme/?name=catppuccin-mocha")?.kind, .builtIn("catppuccin-mocha"))
        XCTAssertEqual(link("CORAL-TERMINAL://theme?name=nord")?.kind, .builtIn("nord"))
        XCTAssertNil(link("coral-terminal://theme?name=not-there"), "a name alone must be one of the gallery's")
        XCTAssertNil(link("coral-terminal://theme?name=coral"), "Coral's own need no link")
    }

    func testALinkCarriesASharedThemesColorsOnly() throws {
        let text = "coral-terminal://theme?name=sunset&background=1A1B26&foreground=c0caf5&selection=283457&cursor=c0caf5&ansi=\(ansi)"
        let read = try XCTUnwrap(link(text))
        guard case .custom(let name, let theme) = read.kind else { return XCTFail("custom") }
        XCTAssertEqual(name, "sunset")
        XCTAssertEqual(theme.background, 0x1A1B26)
        XCTAssertEqual(theme.cursor, 0xC0CAF5)
        XCTAssertEqual(theme.ansi.count, 16)
        // Without a cursor, too; and the link it makes reads back the same.
        let plain = try XCTUnwrap(link("coral-terminal://theme?name=sunset&background=1a1b26&foreground=c0caf5&selection=283457&ansi=\(ansi)"))
        if case .custom(_, let theme) = plain.kind { XCTAssertNil(theme.cursor) } else { XCTFail("custom") }
        XCTAssertEqual(ThemeLink(read.url) { _ in false }, read)
        XCTAssertEqual(ThemeLink(plain.url) { _ in false }, plain)
        // A gallery name with colors is a shared theme of that name, never the gallery's.
        let named = try XCTUnwrap(link("coral-terminal://theme?name=nord&background=000000&foreground=ffffff&selection=333333&ansi=\(ansi)"))
        if case .custom(let name, _) = named.kind { XCTAssertEqual(name, "nord") } else { XCTFail("custom") }
    }

    func testALinkThatIsntExactlyOneIsRefused() {
        let colors = "background=000000&foreground=ffffff&selection=333333&ansi=\(ansi)"
        let refused = [
            "coral-terminal://themes?name=nord",
            "coral-terminal://install?name=nord",
            "coral-terminal://theme.evil?name=nord",
            "coral-terminal://theme",
            "coral-terminal://theme?",
            "coral-terminal://theme?name=",
            "coral-terminal://theme?name",
            "coral-terminal://theme?name=nord&name=dracula",
            "coral-terminal://theme?name=nord&extra=1",
            "coral-terminal://theme?name=../nord",
            "coral-terminal://theme?name=nord%2F..",
            "coral-terminal://theme?name=-nord",
            "coral-terminal://theme/path?name=nord",
            "coral-terminal://theme?name=nord#frag",
            "coral-terminal://user@theme?name=nord",
            "coral-terminal://theme:80?name=nord",
            "https://theme?name=nord",
            "coral-terminal://theme?name=x&background=000000",
            "coral-terminal://theme?name=x&\(colors)&background=000000",
            "coral-terminal://theme?name=x&background=#000000&foreground=ffffff&selection=333333&ansi=\(ansi)",
            "coral-terminal://theme?name=x&background=00000&foreground=ffffff&selection=333333&ansi=\(ansi)",
            "coral-terminal://theme?name=x&background=gggggg&foreground=ffffff&selection=333333&ansi=\(ansi)",
            "coral-terminal://theme?name=x&background=000000&foreground=ffffff&selection=333333&ansi=\(ansi),000000",
            "coral-terminal://theme?name=x&background=000000&foreground=ffffff&selection=333333&ansi=\(ansi.dropLast(7))",
            "coral-terminal://theme?name=x&background=000000&foreground=ffffff&selection=333333&cursor=zz&ansi=\(ansi)",
            "coral-terminal://theme?name=x&foreground=ffffff&selection=333333&ansi=\(ansi)",
            "coral-terminal://theme?name=x&background=000000&foreground=ffffff&ansi=\(ansi)",
            "coral-terminal://theme?name=x&background=000000&foreground=ffffff&selection=333333",
            "coral-terminal://theme?name=\(String(repeating: "a", count: 41))",
            "coral-terminal://theme?name=x&\(colors)&pad=\(String(repeating: "a", count: 2100))",
            "coral-terminal://theme?name=x&\(colors)&colors=%7B%7D",
            "coral-terminal://theme?name=x&background=%20%20%20000&foreground=ffffff&selection=333333&ansi=\(ansi)",
        ]
        for text in refused {
            XCTAssertNil(link(text), text)
        }
        // 2 KB at most, whatever is in it.
        let long = "coral-terminal://theme?name=nord" + String(repeating: "&", count: 2100)
        XCTAssertNil(link(long))
    }

    /// Mutated links never crash the reader, and what it takes is always a whole theme or a gallery name.
    func testMutatedLinksAreReadSafely() throws {
        var random = SplitMix(seed: 42)
        let seeds = ["coral-terminal://theme?name=nord",
                     "coral-terminal://theme?name=sunset&background=1a1b26&foreground=c0caf5&selection=283457&cursor=c0caf5&ansi=\(ansi)"]
        let alphabet = Array("abcdefABCDEF0123456789&=?#%/:,.-_ @\u{0}\u{E9}\u{FF0F}")
        var taken = 0
        for round in 0..<600 {
            var chars = Array(seeds[round % seeds.count])
            for _ in 0..<Int.random(in: 1...6, using: &random) {
                let at = Int.random(in: 0..<chars.count, using: &random)
                switch Int.random(in: 0..<4, using: &random) {
                case 0: chars[at] = alphabet.randomElement(using: &random)!
                case 1: chars.insert(alphabet.randomElement(using: &random)!, at: at)
                case 2: if chars.count > 1 { chars.remove(at: at) }
                default:
                    let copy = Array(chars[at..<min(at + 8, chars.count)])
                    chars.insert(contentsOf: copy, at: at)
                }
            }
            guard let url = URL(string: String(chars)), let read = ThemeLink(url, known: { BundledThemes.theme($0) != nil }) else { continue }
            taken += 1
            switch read.kind {
            case .builtIn(let name):
                XCTAssertNotNil(BundledThemes.theme(name))
            case .custom(let name, let theme):
                XCTAssertTrue(LayoutLook.isThemeName(name))
                XCTAssertEqual(theme.ansi.count, 16)
                XCTAssertEqual(try LookTheme.read(Data(theme.fileText.utf8)), theme)
            }
            XCTAssertLessThanOrEqual(url.absoluteString.utf8.count, ThemeLink.bytes)
        }
        // Random bytes, too.
        for _ in 0..<300 {
            let bytes = (0..<Int.random(in: 0..<120, using: &random)).map { _ in UInt8.random(in: 32...126, using: &random) }
            if let url = URL(string: "coral-terminal://theme?" + String(decoding: bytes, as: UTF8.self)),
               let read = ThemeLink(url, known: { BundledThemes.theme($0) != nil }), case .custom(let name, _) = read.kind {
                XCTAssertTrue(LayoutLook.isThemeName(name))
            }
        }
        XCTAssertGreaterThan(taken, 0, "some mutations still read")
    }

    // MARK: A link's sheet

    private func makeTrial() -> ThemeTrial {
        let trial = ThemeTrial()
        trial.openAppearance = {}
        return trial
    }

    func testALinkNeverReplacesAnAskThatIsUp() throws {
        let nord = ThemeLink(kind: .builtIn("nord")), molokai = ThemeLink(kind: .builtIn("molokai"))
        let trial = makeTrial()
        XCTAssertTrue(trial.receive(nord, sheetUp: false))
        XCTAssertEqual(trial.offer?.link, nord)
        XCTAssertFalse(trial.receive(molokai, sheetUp: true), "its sheet is up")
        XCTAssertFalse(trial.receive(molokai, sheetUp: false), "its sheet is still the ask")
        XCTAssertEqual(trial.offer?.link, nord)
        // Another sheet of Settings: ignored too.
        XCTAssertFalse(makeTrial().receive(nord, sheetUp: true))
    }

    func testALinkWaitsForMoreThemesToGo() async throws {
        let nord = ThemeLink(kind: .builtIn("nord"))
        let trial = makeTrial()
        trial.moreShown = true
        XCTAssertTrue(trial.receive(nord, sheetUp: true))
        XCTAssertFalse(trial.moreShown, "More themes closes")
        XCTAssertNil(trial.offer, "not while it is still going")
        XCTAssertFalse(trial.receive(nord, sheetUp: false), "one link at a time")
        trial.moreDismissed()
        for _ in 0..<20 where trial.offer == nil { await Task.yield() }
        XCTAssertEqual(trial.offer?.link, nord)
    }

    // MARK: More themes

    func testMoreThemesSearchesByNameAnyCaseAndAccent() {
        XCTAssertEqual(MoreThemesSheet.matches("CATPPUCCIN", side: .all).count, 4)
        XCTAssertEqual(MoreThemesSheet.matches("catppuccin", side: .light).map(\.slug), ["catppuccin-latte"])
        XCTAssertEqual(MoreThemesSheet.matches("catppuccin", side: .dark).count, 3)
        XCTAssertTrue(MoreThemesSheet.matches("ros\u{E9}", side: .all).contains { $0.slug == "rose-pine" })
        XCTAssertEqual(MoreThemesSheet.matches("", side: .all).count, 189)
        XCTAssertTrue(MoreThemesSheet.matches("zzzz", side: .all).isEmpty)
    }
}

/// A small seeded generator, so a run can be repeated.
private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
