import XCTest
@testable import CoralTerminal

/// The Settings window's model (T1.6): defaults, saving every property, clamping, unreadable values, reset.
@MainActor
final class SettingsModelTests: XCTestCase {
    private typealias K = TerminalSettings.Key

    private func assertDefaults(_ s: TerminalSettings, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(s.onLaunch, .lastProject, file: file, line: line)
        XCTAssertFalse(s.openAtLogin, file: file, line: line)
        XCTAssertTrue(s.menuBarIcon, file: file, line: line)
        XCTAssertEqual(s.newTabOpens, .terminal, file: file, line: line)
        XCTAssertEqual(s.worktreeEnvFiles, .copy, file: file, line: line)
        XCTAssertEqual(s.worktreeSetupsAllowed, [], file: file, line: line)
        XCTAssertNil(s.homeStartFolder, file: file, line: line)
        XCTAssertEqual(s.repoOffersOff, [], file: file, line: line)
        XCTAssertNil(s.defaultAgent, file: file, line: line)
        XCTAssertEqual(s.newAgentFace, .terminal, file: file, line: line)
        XCTAssertEqual(s.talkMicrophone, .automatic, file: file, line: line)
        XCTAssertEqual(s.talkKey, .rightOption, file: file, line: line)
        XCTAssertTrue(s.talkSendWhenStop, file: file, line: line)
        XCTAssertFalse(s.askNameAndGroup, file: file, line: line)
        XCTAssertEqual(s.whenYouQuit, .keepRunning, file: file, line: line)
        XCTAssertTrue(s.askBeforeQuit, file: file, line: line)
        XCTAssertTrue(s.askBeforeClose, file: file, line: line)
        XCTAssertTrue(s.checkForUpdates, file: file, line: line)
        XCTAssertTrue(s.whatsNewAfterUpdates, file: file, line: line)
        XCTAssertTrue(s.agentUpdates, file: file, line: line)
        XCTAssertFalse(s.agentsStartAgents, "off until the person turns it on", file: file, line: line)
        #if MISSIONS
        XCTAssertFalse(s.missions, "off until the person turns it on", file: file, line: line)
        XCTAssertEqual(s.missionMode, .smart, file: file, line: line)
        XCTAssertEqual(s.missionSpend, 20, file: file, line: line)
        XCTAssertEqual(s.missionAgents, 3, file: file, line: line)
        #endif
        XCTAssertEqual(s.theme, .matchMac, file: file, line: line)
        XCTAssertNil(s.colorTheme, file: file, line: line)
        XCTAssertEqual(s.addedThemes, [], file: file, line: line)
        XCTAssertEqual(s.tabsPlacement, .side, file: file, line: line)
        XCTAssertNil(s.layoutChoice, file: file, line: line)
        XCTAssertNil(s.terminalFont, file: file, line: line)
        XCTAssertEqual(s.terminalFontSize, 13, file: file, line: line)
        XCTAssertEqual(s.chatText, .standard, file: file, line: line)
        XCTAssertEqual(s.chatWidth, 640, file: file, line: line)
        XCTAssertEqual(s.cursorShape, .block, file: file, line: line)
        XCTAssertFalse(s.cursorBlink, file: file, line: line)
        XCTAssertTrue(s.notifyNeedsYou, file: file, line: line)
        XCTAssertTrue(s.notifyFinished, file: file, line: line)
        XCTAssertTrue(s.notifyOnlyWhenAway, file: file, line: line)
        XCTAssertEqual(s.notifySound, "Glass", file: file, line: line)
        XCTAssertTrue(s.dockBadge, file: file, line: line)
        XCTAssertEqual(s.crashReports, .ask, file: file, line: line)
        XCTAssertTrue(s.suggestAsYouType, file: file, line: line)
        XCTAssertTrue(s.suggestChoicesOnTab, file: file, line: line)
        XCTAssertTrue(s.editorInPane, file: file, line: line)
        XCTAssertEqual(s.putAwayIdle, .after7, file: file, line: line)
        XCTAssertTrue(s.putAwayMerged, file: file, line: line)
        XCTAssertTrue(s.keepOpenPR, file: file, line: line)
        XCTAssertEqual(s.atLimit, .ask, file: file, line: line)
        XCTAssertEqual(s.suggestGreyFrom, .theirs, file: file, line: line)
        XCTAssertEqual(s.suggestAcceptKey, KeyCombo(key: "right"), file: file, line: line)
        XCTAssertEqual(s.shortcuts, [:], file: file, line: line)
    }

    /// Every property off its default.
    private func changeAll(_ s: TerminalSettings) {
        s.onLaunch = .overview
        s.openAtLogin = true
        s.menuBarIcon = false
        s.newTabOpens = .sameAsOpenTab
        s.homeStartFolder = "/Users/x/code"
        s.repoOffersOff = ["/Users/x/code/old"]
        s.defaultAgent = .codex
        s.newAgentFace = .chat
        s.askNameAndGroup = true
        s.handOffAt = 60
        s.whenYouQuit = .endThem
        s.askBeforeQuit = false
        s.askBeforeClose = false
        s.checkForUpdates = false
        s.whatsNewAfterUpdates = false
        s.agentUpdates = false
        s.agentsStartAgents = true
        #if MISSIONS
        s.missions = true
        s.missionMode = .askFirst
        s.missionSpend = 5
        s.missionAgents = 1
        #endif
        s.theme = .dark
        s.colorTheme = .one("black")
        s.addedThemes = ["nord"]
        s.tabsPlacement = .top
        s.layoutChoice = "crew-board"
        s.terminalFont = "Menlo"
        s.terminalFontSize = 15
        s.chatText = .larger
        s.chatWidth = 900
        s.cursorShape = .underline
        s.cursorBlink = true
        s.notifyNeedsYou = false
        s.notifyFinished = false
        s.notifyOnlyWhenAway = false
        s.notifySound = "None"
        s.dockBadge = false
        s.crashReports = .never
        s.suggestAsYouType = false
        s.suggestChoicesOnTab = false
        s.editorInPane = false
        s.putAwayIdle = .after14
        s.putAwayMerged = false
        s.keepOpenPR = false
        s.atLimit = .nothing
        s.suggestGreyFrom = .coral
        s.suggestAcceptKey = KeyCombo(key: "tab")
        s.worktreeEnvFiles = .ask
        s.worktreeSetupsAllowed = [String(repeating: "a", count: 64)]
        s.shortcuts = [ShortcutCommand.renameTab.rawValue: .cmd("j")]
        s.previewReplay = false
        s.previewOpensLinks = true
        s.previewStartSize = "iPhone16Pro"
        s.talkMicrophone = .device(uid: "BuiltInMicrophoneDevice")
        s.talkKey = .off
        s.talkSendWhenStop = false
    }

    func testFreshHasDefaults() throws {
        let s = TerminalSettings(database: try .inMemory())
        assertDefaults(s)
        XCTAssertNil(s.lastWriteError)
    }

    func testEveryPropertyIsSaved() throws {
        let db = try TerminalDatabase.inMemory()
        let first = TerminalSettings(database: db)
        changeAll(first)
        XCTAssertNil(first.lastWriteError)
        XCTAssertEqual(Set(try db.allSettingKeys()), Set(TerminalSettings.allKeys))

        let s = TerminalSettings(database: db)
        XCTAssertFalse(s.previewReplay)
        XCTAssertEqual(s.talkMicrophone, .device(uid: "BuiltInMicrophoneDevice"))
        XCTAssertEqual(s.talkKey, .off)
        XCTAssertFalse(s.talkSendWhenStop)
        XCTAssertEqual(s.putAwayIdle, .after14)
        XCTAssertFalse(s.putAwayMerged)
        XCTAssertFalse(s.keepOpenPR)
        XCTAssertEqual(s.atLimit, .nothing)
        XCTAssertTrue(s.previewOpensLinks)
        XCTAssertEqual(s.previewStartSize, "iPhone16Pro")
        XCTAssertEqual(s.onLaunch, .overview)
        XCTAssertTrue(s.openAtLogin)
        XCTAssertFalse(s.menuBarIcon)
        XCTAssertEqual(s.newTabOpens, .sameAsOpenTab)
        XCTAssertEqual(s.homeStartFolder, "/Users/x/code")
        XCTAssertEqual(s.repoOffersOff, ["/Users/x/code/old"])
        XCTAssertEqual(s.defaultAgent, .codex)
        XCTAssertEqual(s.newAgentFace, .chat)
        XCTAssertTrue(s.askNameAndGroup)
        XCTAssertEqual(s.whenYouQuit, .endThem)
        XCTAssertFalse(s.askBeforeQuit)
        XCTAssertFalse(s.askBeforeClose)
        XCTAssertFalse(s.checkForUpdates)
        XCTAssertFalse(s.agentUpdates)
        XCTAssertEqual(s.theme, .dark)
        XCTAssertEqual(s.colorTheme, .one("black"))
        XCTAssertEqual(s.addedThemes, ["nord"])
        XCTAssertEqual(s.tabsPlacement, .top)
        XCTAssertEqual(s.layoutChoice, "crew-board")
        XCTAssertEqual(s.terminalFont, "Menlo")
        XCTAssertEqual(s.terminalFontSize, 15)
        XCTAssertEqual(s.chatText, .larger)
        XCTAssertEqual(s.chatWidth, 900)
        XCTAssertEqual(s.cursorShape, .underline)
        XCTAssertTrue(s.cursorBlink)
        XCTAssertFalse(s.notifyNeedsYou)
        XCTAssertFalse(s.notifyFinished)
        XCTAssertFalse(s.notifyOnlyWhenAway)
        XCTAssertEqual(s.notifySound, "None")
        XCTAssertFalse(s.dockBadge)
        XCTAssertEqual(s.handOffAt, 60)
        XCTAssertEqual(s.crashReports, .never)
        XCTAssertEqual(s.shortcuts, [ShortcutCommand.renameTab.rawValue: .cmd("j")])
    }

    func testSnappedValuesAreSaved() throws {
        let db = try TerminalDatabase.inMemory()
        let first = TerminalSettings(database: db)
        first.handOffAt = 77
        first.terminalFontSize = 99
        XCTAssertEqual(first.handOffAt, 80)
        let again = TerminalSettings(database: db)
        XCTAssertEqual(again.handOffAt, 80, "the snapped mark is what's stored")
        XCTAssertEqual(again.terminalFontSize, TerminalSettings.fontSizes.upperBound)
    }

    func testUnchangedValueIsNotWritten() throws {
        let db = try TerminalDatabase.inMemory()
        let s = TerminalSettings(database: db)
        s.theme = .matchMac
        s.askBeforeQuit = true
        XCTAssertEqual(try db.allSettingKeys(), [])
    }

    func testFontSizeIsClamped() throws {
        let db = try TerminalDatabase.inMemory()
        let s = TerminalSettings(database: db)
        s.terminalFontSize = 40
        XCTAssertEqual(s.terminalFontSize, 24)
        XCTAssertEqual(TerminalSettings(database: db).terminalFontSize, 24)
        s.terminalFontSize = 2
        XCTAssertEqual(s.terminalFontSize, 9)
        XCTAssertEqual(TerminalSettings(database: db).terminalFontSize, 9)
        s.terminalFontSize = .nan
        XCTAssertEqual(s.terminalFontSize, 13)
    }

    func testStoredOutOfRangeSizeLoadsClamped() throws {
        let db = try TerminalDatabase.inMemory()
        try db.setSetting(99.0, for: K.terminalFontSize)
        XCTAssertEqual(TerminalSettings(database: db).terminalFontSize, 24)
    }

    func testUnreadableValuesKeepDefaults() throws {
        let db = try TerminalDatabase.inMemory()
        try db.setSetting("nonsense", for: K.defaultAgent)
        try db.setSetting(5, for: K.theme)
        try db.setSetting("sideways", for: K.newAgentFace)
        try db.setSetting("yes", for: K.cursorBlink)
        let s = TerminalSettings(database: db)
        XCTAssertNil(s.defaultAgent)
        XCTAssertEqual(s.theme, .matchMac)
        XCTAssertEqual(s.newAgentFace, .terminal)
        XCTAssertFalse(s.cursorBlink)
    }

    func testNilDefaultAgentRemovesTheKey() throws {
        let db = try TerminalDatabase.inMemory()
        let s = TerminalSettings(database: db)
        s.defaultAgent = .claudeCode
        XCTAssertTrue(try db.allSettingKeys().contains(K.defaultAgent))
        XCTAssertEqual(try db.setting(K.defaultAgent, as: String.self), "claudeCode")
        s.defaultAgent = nil
        XCTAssertFalse(try db.allSettingKeys().contains(K.defaultAgent))
        s.terminalFont = "Menlo"
        s.terminalFont = nil
        XCTAssertFalse(try db.allSettingKeys().contains(K.terminalFont))
    }

    func testResetAll() throws {
        let db = try TerminalDatabase.inMemory()
        let s = TerminalSettings(database: db)
        changeAll(s)
        try db.setSetting(5, for: K.chatText)
        s.resetAll()
        assertDefaults(s)
        XCTAssertNil(s.lastWriteError)
        XCTAssertEqual(try db.allSettingKeys(), [])
        assertDefaults(TerminalSettings(database: db))
    }

    func testKeysAreUnique() {
        XCTAssertEqual(Set(TerminalSettings.allKeys).count, TerminalSettings.allKeys.count)
        #if MISSIONS
        XCTAssertEqual(TerminalSettings.allKeys.count, 56)
        XCTAssertTrue(TerminalSettings.allKeys.contains(TerminalSettings.Key.missions))
        #else
        XCTAssertEqual(TerminalSettings.allKeys.count, 52)
        #endif
        XCTAssertEqual(TerminalSettings.handOffMark(80), 80)
        XCTAssertEqual(TerminalSettings.handOffMark(77), 80)
        XCTAssertEqual(TerminalSettings.handOffMark(5), 50, "a stored value outside the menu falls to the nearest mark")
        XCTAssertEqual(TerminalSettings.handOffMark(TerminalSettings.handOffOff), TerminalSettings.handOffOff, "Off stays off")
    }

    func testEmptyShortcutsRemoveTheKeyAndUnknownIdsDrop() throws {
        let db = try TerminalDatabase.inMemory()
        let s = TerminalSettings(database: db)
        s.shortcuts = [ShortcutCommand.overview.rawValue: .cmd("2")]
        XCTAssertTrue(try db.allSettingKeys().contains(K.shortcuts))
        s.shortcuts = [:]
        XCTAssertFalse(try db.allSettingKeys().contains(K.shortcuts))
        try db.setSetting(["gone": KeyCombo.cmd("g"), "overview": .cmd("2"),
                           "newTab": KeyCombo(key: "c", control: true)], for: K.shortcuts)
        XCTAssertEqual(TerminalSettings(database: db).shortcuts, ["overview": .cmd("2")])
        // A command taken off a now-reserved key goes back to its default; another command that took that default
        // meanwhile goes back to its own.
        let overviewDefault = ShortcutCommand.overview.defaultCombo
        try db.setSetting(["overview": KeyCombo(key: "d", control: true), "newTab": overviewDefault,
                           "closeTab": KeyCombo.cmd("2")], for: K.shortcuts)
        XCTAssertEqual(TerminalSettings(database: db).shortcuts, ["closeTab": .cmd("2")])
        try db.setSetting("bad", for: K.crashReports)
        XCTAssertEqual(TerminalSettings(database: db).crashReports, .ask)
    }

    // MARK: Recently closed (Privacy page)

    func testClosedTabCountAndClear() throws {
        let db = try TerminalDatabase.inMemory()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        for p in ["P", "Q"] {
            try db.save(ProjectRecord(id: p, folder: "/work/\(p)", name: p, color: 0xAF52DE, pinned: false,
                                      position: 0, created: t0))
        }
        for (i, (id, project)) in [("T1", "P"), ("T2", "P"), ("T3", "Q")].enumerated() {
            try db.save(TabRecord(id: id, projectID: project, groupID: nil, position: i, title: id, kind: .shell,
                                  agentKind: nil, sessionID: "S-\(id)", transcriptPath: nil, cwd: "/work",
                                  branch: nil, worktree: nil, pinned: false, created: t0, lastSeen: t0))
        }
        XCTAssertEqual(try db.closedTabCount(), 0)
        XCTAssertEqual(try db.clearRecentlyClosed(), 0)
        for id in ["T1", "T2", "T3"] { try db.closeTab(id: id, at: t0) }
        XCTAssertEqual(try db.closedTabCount(), 3)
        XCTAssertEqual(try db.clearRecentlyClosed(), 3)
        XCTAssertEqual(try db.closedTabCount(), 0)
        XCTAssertEqual(try db.recentlyClosed(project: "P", limit: 10).count, 0)

        // What the Privacy page reads and does, through `StoredReading` and `PrivacyActions` (P0.1).
        try db.save(TabRecord(id: "T4", projectID: "P", groupID: nil, position: 0, title: "T4", kind: .shell,
                              agentKind: nil, sessionID: "S-T4", transcriptPath: nil, cwd: "/work", branch: nil,
                              worktree: nil, pinned: false, created: t0, lastSeen: t0))
        try db.closeTab(id: "T4", at: t0)
        let settings = TerminalSettings(database: db)
        let stored: StoredReading = settings
        XCTAssertEqual(stored.closedTabCount(), 1)
        try PrivacyActions.clearRecentlyClosed(settings)
        XCTAssertEqual(stored.closedTabCount(), 0)
        XCTAssertNil(stored.newestSnapshot(), "an in-memory database has no snapshots, and the real folder isn't read")
    }
}
