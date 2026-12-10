import AppKit
import XCTest
@testable import CoralTerminal

/// The settings wired into the app (T1.6): what "+" and ⌘T open, shortcuts the window reads, the engine lines.
final class SettingsWiringTests: XCTestCase {
    // MARK: "+ and ⌘T open"

    private func kind(_ choice: TerminalSettings.NewTabOpens, last: AgentKind?, open: AgentKind?,
                      installed: Set<AgentKind> = [.claudeCode, .codex]) -> AgentKind? {
        TabStarter.newTabKind(choice, lastKind: last, openTab: open) { installed.contains($0) }
    }

    func testTerminalAlwaysOpensATerminal() {
        XCTAssertNil(kind(.terminal, last: .claudeCode, open: .codex))
    }

    func testLastAgentOpensItWhileInstalled() {
        XCTAssertEqual(kind(.lastAgent, last: .codex, open: nil), .codex)
        XCTAssertNil(kind(.lastAgent, last: .openCode, open: nil), "not on this Mac: a Terminal")
        XCTAssertNil(kind(.lastAgent, last: nil, open: nil), "none yet: a Terminal")
    }

    func testSameAsTheOpenTab() {
        XCTAssertEqual(kind(.sameAsOpenTab, last: nil, open: .claudeCode), .claudeCode)
        XCTAssertNil(kind(.sameAsOpenTab, last: .codex, open: .shell), "a Terminal tab opens a Terminal")
        XCTAssertNil(kind(.sameAsOpenTab, last: .codex, open: nil), "no open tab: a Terminal")
    }

    // MARK: Shortcuts the window reads

    func testNoOverridesLeaveEveryKeyAlone() {
        XCTAssertEqual(ShortcutKeys.resolve(.cmd("t"), overrides: [:]), .untouched)
    }

    func testAMovedShortcutRunsItsCommandAndFreesTheDefault() {
        var overrides: [String: KeyCombo] = [:]
        XCTAssertTrue(ShortcutMap.set(.newTab, to: .cmd("j"), overrides: &overrides))
        XCTAssertEqual(ShortcutKeys.resolve(.cmd("j"), overrides: overrides), .command(.newTab))
        XCTAssertEqual(ShortcutKeys.resolve(.cmd("t"), overrides: overrides), .freed)
        XCTAssertEqual(ShortcutKeys.resolve(.cmd("k"), overrides: overrides), .command(.jumpInProject))
        XCTAssertEqual(ShortcutKeys.resolve(.cmd("g"), overrides: overrides), .untouched)
    }

    func testASwapRunsEachCommandOnTheOthersKeys() {
        var overrides: [String: KeyCombo] = [:]
        ShortcutMap.set(.newTab, to: .cmd("n"), overrides: &overrides)
        XCTAssertEqual(ShortcutKeys.resolve(.cmd("n"), overrides: overrides), .command(.newTab))
        XCTAssertEqual(ShortcutKeys.resolve(.cmd("t"), overrides: overrides), .command(.newAgent))
    }

    func testTheWindowsFixedKeysCantBeTaken() {
        var overrides: [String: KeyCombo] = [:]
        let jump = KeyCombo(key: "1", control: true)
        XCTAssertEqual(ShortcutMap.clash(jump, except: .newTab, overrides: overrides), .reserved("Jump to a project"))
        XCTAssertFalse(ShortcutMap.set(.newTab, to: jump, overrides: &overrides))
        XCTAssertFalse(ShortcutMap.set(.newTab, to: .cmd("t", shift: true), overrides: &overrides))
        XCTAssertTrue(overrides.isEmpty)
        for command in ShortcutCommand.allCases {
            XCTAssertNil(ShortcutMap.reserved[command.defaultCombo], "\(command)'s own default is never reserved")
        }
    }

    func testDefaultsTranslateToTheKeysTheWindowReads() {
        let up = ShortcutCommand.moveTabUp.defaultCombo
        XCTAssertEqual(ShortcutKeys.modifiers(up), [.command, .option])
        XCTAssertEqual(ShortcutKeys.keyCode(up.key), 126)
        XCTAssertEqual(ShortcutKeys.character(up), "")
        XCTAssertEqual(ShortcutKeys.character(ShortcutCommand.newTab.defaultCombo), "t")
        XCTAssertEqual(ShortcutKeys.keyCode(ShortcutCommand.textActualSize.defaultCombo.key), 29)
        XCTAssertEqual(ShortcutKeys.keyCode(ShortcutCommand.toggleSidebar.defaultCombo.key), 1)
        for command in ShortcutCommand.allCases {
            XCTAssertNotNil(ShortcutKeys.keyCode(command.defaultCombo.key), "\(command) has a key code")
        }
    }

    // MARK: Engine lines

    func testEngineLinesCarryEverySetting() {
        let text = SettingsEffects.engineLines(font: "JetBrains Mono", size: 14, cursor: .bar, blink: true)
        XCTAssertTrue(text.contains("font-family = \"JetBrains Mono\"\n"))
        XCTAssertTrue(text.contains("font-size = 14\n"))
        XCTAssertTrue(text.contains("cursor-style = bar\n"))
        XCTAssertTrue(text.contains("cursor-style-blink = true\n"))
    }

    /// Words drawn all but invisible on the background (a light theme's black on Dark) are made readable.
    func testEngineLinesKeepWordsReadable() {
        let text = SettingsEffects.engineLines(font: nil, size: 13, cursor: .block, blink: false)
        XCTAssertTrue(text.contains("minimum-contrast = 2\n"))
    }

    func testDefaultFontWritesNoFamily() {
        let text = SettingsEffects.engineLines(font: nil, size: 13, cursor: .block, blink: false)
        XCTAssertFalse(text.contains("font-family"))
        XCTAssertTrue(text.contains("font-size = 13\n"))
    }

    /// No font picked: Coral's bundled Hack, when it is there to draw with; a pick wins over it.
    func testNoFontPickedWritesTheThemesFont() {
        let text = SettingsEffects.engineLines(font: nil, size: 13, cursor: .block, blink: false, standard: "Hack")
        XCTAssertTrue(text.contains("font-family = \"Hack\"\n"))
        let picked = SettingsEffects.engineLines(font: "Menlo", size: 13, cursor: .block, blink: false, standard: "Hack")
        XCTAssertTrue(picked.contains("font-family = \"Menlo\"\n"))
        XCTAssertFalse(picked.contains("Hack"))
    }

    /// The app ships Hack and registers it for itself before the engine starts.
    @MainActor func testHackIsBundledAndRegistered() {
        BundledFonts.register()
        XCTAssertTrue(BundledFonts.hasTerminal)
        XCTAssertNotNil(Bundle.main.url(forResource: "Hack-Regular", withExtension: "ttf", subdirectory: "Fonts"))
    }

    func testAFontNameCanNeverAddALine() {
        let text = SettingsEffects.engineLines(font: "Evil\"\ncommand = /bin/sh\\", size: 99, cursor: .block,
                                               blink: false)
        let lines = text.split(separator: "\n")
        XCTAssertEqual(lines.count, 6 + TerminalColors.dark.engineLines.count,
                       "comment, font, size, cursor, blink, contrast, colors")
        XCTAssertTrue(text.contains("font-family = \"Evilcommand = /bin/sh\"\n"))
        XCTAssertFalse(lines.contains { $0.hasPrefix("command") })
        XCTAssertTrue(text.contains("font-size = 24\n"), "clamped")
    }

    func testTheTerminalFollowsTheTheme() {
        let dark = SettingsEffects.engineLines(font: nil, size: 13, cursor: .block, blink: false, colors: .dark)
        XCTAssertTrue(dark.contains("background = #121212\n"), "Charcoal in Dark")
        XCTAssertTrue(dark.contains("foreground = #FAF9F6\n"))
        let light = SettingsEffects.engineLines(font: nil, size: 13, cursor: .block, blink: false, colors: .light)
        XCTAssertTrue(light.contains("background = #FFFFFF\n"), "a light terminal in Light")
        XCTAssertTrue(light.contains("palette = 15=#9A98A0\n"))
        XCTAssertEqual(TerminalColors.light.palette.count, 16)
        XCTAssertEqual(TerminalColors.dark.palette.count, 16)
        XCTAssertEqual(TerminalColors.current(NSAppearance(named: .darkAqua)!), .dark)
        XCTAssertEqual(TerminalColors.current(NSAppearance(named: .aqua)!), .light)
    }
}

/// When you quit (S.1): what a quit does to running agents and shells, from the setting, ⌥⌘Q and an update.
@MainActor
final class QuitPlanTests: XCTestCase {
    private var saved: TerminalSettings.WhenYouQuit = .keepRunning

    override func setUp() {
        saved = TerminalSettings.shared.whenYouQuit
    }

    override func tearDown() {
        TerminalSettings.shared.whenYouQuit = saved
        QuitPlan.flipped = false
        QuitPlan.forUpdate = false
    }

    func testTheSettingDecidesAndOptionFlipsIt() {
        TerminalSettings.shared.whenYouQuit = .keepRunning
        XCTAssertFalse(QuitPlan.endsSessions)
        XCTAssertEqual(QuitPlan.flippedTitle, "Quit and End Agents")
        QuitPlan.flipped = true
        XCTAssertTrue(QuitPlan.endsSessions)

        QuitPlan.flipped = false
        TerminalSettings.shared.whenYouQuit = .endThem
        XCTAssertTrue(QuitPlan.endsSessions)
        XCTAssertEqual(QuitPlan.flippedTitle, "Quit and Keep Agents")
        QuitPlan.flipped = true
        XCTAssertFalse(QuitPlan.endsSessions)
    }

    func testAnUpdateAlwaysKeepsThem() {
        TerminalSettings.shared.whenYouQuit = .endThem
        QuitPlan.forUpdate = true
        XCTAssertFalse(QuitPlan.endsSessions)
        QuitPlan.flipped = true
        XCTAssertFalse(QuitPlan.endsSessions)
    }

    func testTheMenuHasTheOtherWayAsQuitsAlternate() throws {
        let app = try XCTUnwrap(AppDelegate.makeMainMenu().items.first?.submenu)
        let quit = try XCTUnwrap(app.items.firstIndex { $0.action == #selector(NSApplication.terminate(_:)) })
        let other = app.items[quit + 1]
        XCTAssertTrue(other.isAlternate)
        XCTAssertEqual(other.keyEquivalent, "q")
        XCTAssertEqual(other.keyEquivalentModifierMask, [.command, .option])
        XCTAssertEqual(other.action, #selector(AppDelegate.quitTheOtherWay(_:)))
    }
}
