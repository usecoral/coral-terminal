import Darwin
import XCTest
@testable import CoralTerminal

/// Plan F.7 (docs/36 §19, P0.8): shortcuts and the layout are files in one owner-only folder. Every test
/// uses its own temp folder, never the person's.
@MainActor
final class ConfigFolderTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!

    override func setUpWithError() throws {
        var template = Array((NSTemporaryDirectory() + "cfg.XXXXXX").utf8CString)
        root = URL(fileURLWithPath: try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) }))
            .appendingPathComponent("Coral Terminal", isDirectory: true)
        folder = ConfigFolder(url: root.appendingPathComponent("Parts", isDirectory: true))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    private func mode(_ url: URL) -> mode_t {
        var info = stat()
        lstat(url.path, &info)
        return info.st_mode & 0o7777
    }

    private func text(_ file: ConfigFolder.File) throws -> String {
        try String(contentsOf: folder.url.appendingPathComponent(file.rawValue), encoding: .utf8)
    }

    private func put(_ text: String, _ file: ConfigFolder.File) throws {
        try Data(text.utf8).write(to: folder.url.appendingPathComponent(file.rawValue))
    }

    // MARK: The folder

    func testTheFolderIsMadeOwnerOnly() throws {
        try folder.prepare()
        XCTAssertEqual(mode(folder.url), 0o700)
        try folder.write(Data("{}".utf8), .keys)
        XCTAssertEqual(mode(folder.url.appendingPathComponent("keys.json")), 0o600)
        // No temp file is left beside it.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.url.path), ["keys.json"])
    }

    func testALooserFolderIsTightened() throws {
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        try folder.prepare()
        XCTAssertEqual(mode(folder.url), 0o700)
    }

    /// M1: the folder was `Parts/` and its mods were in `parts/`. The first open moves each to its new name, leaves a
    /// link under the old one, and does nothing more on the next.
    func testTheFolderFromBeforeTheRenameMovesOnce() throws {
        let config = ConfigFolder(url: root.appendingPathComponent("Config", isDirectory: true), movesOldNames: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Parts/parts/clock"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: root.appendingPathComponent("Parts/keys.json"))
        try config.prepare()
        let manager = FileManager.default
        XCTAssertEqual(try manager.destinationOfSymbolicLink(atPath: root.appendingPathComponent("Parts").path), "Config")
        XCTAssertEqual(try manager.destinationOfSymbolicLink(atPath: config.url.appendingPathComponent("parts").path), "mods")
        XCTAssertEqual(try config.read(.keys), Data("{}".utf8))
        XCTAssertEqual(PartFiles.ids(in: config), ["clock"], "found once, never through the link")
        do throws(PartProblem) {
            _ = try PartFiles.read("ghost", in: config)
            XCTFail("read a mod that isn't there")
        } catch {
            XCTAssertEqual(error.description, "mods/ghost is missing", "the link left behind is no problem")
        }
        try config.prepare()
        XCTAssertEqual(try manager.destinationOfSymbolicLink(atPath: root.appendingPathComponent("Parts").path), "Config")
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: config.url.appendingPathComponent("mods").path), ["clock"])
    }

    /// Nothing is moved over a folder that is there already, nor merged into it: both are read (`PartFiles.ids`).
    func testNothingMovesOverAFolderAlreadyThere() throws {
        let config = ConfigFolder(url: root.appendingPathComponent("Config", isDirectory: true), movesOldNames: true)
        for path in ["Parts/parts/a", "Config/mods/b", "Config/parts/c"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        try config.prepare()
        for path in ["Parts", "Config/parts"] {
            XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: root.appendingPathComponent(path).path), path)
        }
        XCTAssertEqual(PartFiles.ids(in: config), ["b", "c"])
    }

    /// An old name that is a link, or another kind of file, is no folder of this user's to move.
    func testALinkUnderTheOldNameIsNeverFollowed() throws {
        let elsewhere = root.deletingLastPathComponent().appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere.appendingPathComponent("parts/x"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Parts"), withDestinationURL: elsewhere)
        let config = ConfigFolder(url: root.appendingPathComponent("Config", isDirectory: true), movesOldNames: true)
        try config.prepare()
        XCTAssertEqual(PartFiles.ids(in: config), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: elsewhere.appendingPathComponent("parts/x").path), "left where it was")
        try FileManager.default.createSymbolicLink(at: config.url.appendingPathComponent("parts"), withDestinationURL: elsewhere.appendingPathComponent("parts"))
        XCTAssertEqual(PartFiles.ids(in: config), [])
        XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: config.url.appendingPathComponent("mods").path))
    }

    /// A folder a command names (`--folder`) or a test makes is never renamed inside.
    func testOnlyTheAppsOwnFolderMoves() throws {
        try FileManager.default.createDirectory(at: folder.url.appendingPathComponent("parts/a"), withIntermediateDirectories: true)
        try folder.prepare()
        XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: folder.url.appendingPathComponent("parts").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("mods").path))
        XCTAssertEqual(PartFiles.ids(in: folder), ["a"])
    }

    /// A `mods/` Coral refuses is said, never hidden behind an older copy in `parts/`.
    func testARefusedModsFolderIsNotHiddenByTheOldOne() throws {
        let elsewhere = root.deletingLastPathComponent().appendingPathComponent("elsewhere/x", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.url.appendingPathComponent("parts/x"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: folder.url.appendingPathComponent("mods"), withDestinationURL: elsewhere.deletingLastPathComponent())
        do throws(PartProblem) {
            _ = try PartFiles.read("x", in: folder)
            XCTFail("read through a refused mods/")
        } catch {
            XCTAssertEqual(error.description, "mods is not a plain folder")
        }
    }

    func testALinkedFolderIsRefused() throws {
        let elsewhere = root.deletingLastPathComponent().appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: folder.url, withDestinationURL: elsewhere)
        XCTAssertThrowsError(try folder.prepare()) { XCTAssertEqual($0 as? ConfigFolder.Failure, .unsafeFolder) }
        XCTAssertThrowsError(try folder.write(Data("{}".utf8), .keys))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path), [])
    }

    func testALinkedFileIsNeverReadOrWrittenThrough() throws {
        try folder.prepare()
        let target = root.deletingLastPathComponent().appendingPathComponent("target.json")
        try Data("secret".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: folder.url.appendingPathComponent("keys.json"),
                                                   withDestinationURL: target)
        XCTAssertThrowsError(try folder.read(.keys)) { XCTAssertEqual($0 as? ConfigFolder.Failure, .unsafeFile) }
        try folder.write(Data("{}".utf8), .keys)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "secret")
        XCTAssertEqual(try folder.read(.keys), Data("{}".utf8))
    }

    func testABigFileIsRefused() throws {
        try folder.prepare()
        try put(String(repeating: " ", count: ConfigFolder.maxSize + 1), .keys)
        XCTAssertThrowsError(try folder.read(.keys)) { XCTAssertEqual($0 as? ConfigFolder.Failure, .unsafeFile) }
    }

    // MARK: The formats

    func testKeysReadAsWritten() {
        XCTAssertEqual(KeysFile.combo("cmd+t"), .cmd("t"))
        XCTAssertEqual(KeysFile.combo("Command + Shift + T"), .cmd("t", shift: true))
        XCTAssertEqual(KeysFile.combo("ctrl+opt+up"), KeyCombo(key: "up", option: true, control: true))
        XCTAssertEqual(KeysFile.combo("cmd+="), .cmd("="))
        // A key press never reports a shifted symbol, so one could never fire.
        for bad in ["t", "shift+t", "cmd+", "cmd+cmd+t", "cmd+hyper+t", "cmd+pageup", "", "cmd++", "cmd+plus",
                    "cmd+shift+?", "cmd+ "] {
            XCTAssertNil(KeysFile.combo(bad), bad)
        }
        let combo = KeyCombo(key: "s", command: true, shift: true, option: true, control: true)
        XCTAssertEqual(KeysFile.text(combo), "ctrl+opt+shift+cmd+s")
        XCTAssertEqual(KeysFile.combo(KeysFile.text(combo)), combo)
    }

    func testAKeysFileKeepsIdsItDoesntKnow() throws {
        let contents = try XCTUnwrap(KeysFile.decode(Data(#"{"api":1,"keys":{"newTab":"cmd+y","later":"cmd+j"}}"#.utf8)))
        XCTAssertEqual(contents.keys, ["newTab": .cmd("y")])
        XCTAssertEqual(contents.other, ["later": "cmd+j"])
        XCTAssertEqual(KeysFile.decode(KeysFile.encode(contents)), contents)
        for bad in [#"{"api":2,"keys":{}}"#, #"{"api":true}"#, #"{"keys":{"newTab":"t"}}"#, #"{"keys":[]}"#, "nope"] {
            XCTAssertNil(KeysFile.decode(Data(bad.utf8)), bad)
        }
    }

    func testLayoutNamesAreTheLayouts() {
        XCTAssertEqual(LayoutFile.name(.side), CoralLayout.coral.name)
        XCTAssertEqual(LayoutFile.name(.top), CoralLayout.tabsOnTop.name)
        XCTAssertEqual(LayoutFile.decode(LayoutFile.encode(.own(.top))), .own(.top))
        // Any other name is a layout file of the folder (L9), when it is a name a file there can have.
        XCTAssertEqual(LayoutFile.decode(Data(#"{"api":1,"layout":"sidebar-right"}"#.utf8)), .named("sidebar-right"))
        XCTAssertEqual(LayoutFile.decode(LayoutFile.encode(.named("crew-board"))), .named("crew-board"))
        for bad in ["../keys", "Crew Board", "", "a/b", ".hidden", String(repeating: "a", count: 65)] {
            XCTAssertNil(LayoutFile.decode(Data(#"{"api":1,"layout":"\#(bad)"}"#.utf8)), bad)
        }
        // A plain name no layout can have (capitals, too long) is followed, so the window says why it didn't load.
        for misnamed in ["Pull-Requests", String(repeating: "a", count: 41)] {
            XCTAssertEqual(LayoutFile.decode(Data(#"{"api":1,"layout":"\#(misnamed)"}"#.utf8)), .named(misnamed))
        }
    }

    /// `layout.json` naming another layout than the last one Coral read or wrote there (an agent's save while Coral
    /// was closed) is a switch made elsewhere, taken once before the first window. Not on a first run, not for the
    /// same layout written again, not for a change while Coral runs, and never for a Debug sample folder.
    func testALayoutNamedWhileClosedIsASwitch() throws {
        try folder.prepare()
        let db = try TerminalDatabase.inMemory()
        try put(#"{"api":1,"layout":"orrery"}"#, .layout)
        let first = TerminalSettings(database: db, folder: folder)
        XCTAssertEqual(first.layoutChoice, "orrery")
        XCTAssertNil(first.switchedWhileClosed, "no record of what the file said before")
        // While Coral runs the windows follow the file themselves.
        try put(#"{"api":1,"layout":"cockpit"}"#, .layout)
        first.reloadFiles()
        XCTAssertEqual(first.layoutChoice, "cockpit")
        XCTAssertNil(first.switchedWhileClosed)

        // The same layout at the next launch, written again: nothing switched.
        try put(#"{ "api": 1, "layout": "cockpit" }"#, .layout)
        XCTAssertNil(TerminalSettings(database: db, folder: folder).switchedWhileClosed)
        // Another one: a switch from the one before, given once.
        try put(#"{"api":1,"layout":"orrery"}"#, .layout)
        let second = TerminalSettings(database: db, folder: folder)
        XCTAssertEqual(second.switchedWhileClosed, .some("cockpit"))
        XCTAssertEqual(second.takeSwitchWhileClosed(), .some("cockpit"))
        XCTAssertNil(second.takeSwitchWhileClosed(), "once")
        // Back to Coral's own; a choice made before the first window takes it away.
        try put(#"{"api":1,"layout":"coral"}"#, .layout)
        let third = TerminalSettings(database: db, folder: folder)
        XCTAssertEqual(third.switchedWhileClosed, .some("orrery"))
        third.layoutChoice = "cockpit"
        XCTAssertNil(third.switchedWhileClosed)

        // A Debug sample folder's file is never measured, nor its pick saved.
        let sample = ConfigFolder(url: folder.url.deletingLastPathComponent().appendingPathComponent("Sample", isDirectory: true),
                                  mirrorsToDatabase: false)
        try sample.prepare()
        try Data(#"{"api":1,"layout":"elsewhere"}"#.utf8).write(to: sample.url.appendingPathComponent("layout.json"))
        let run = TerminalSettings(database: db, folder: sample)
        XCTAssertEqual(run.layoutChoice, "elsewhere")
        XCTAssertNil(run.switchedWhileClosed)
        run.colorTheme = .one("dusk")
        XCTAssertNil(TerminalSettings(database: db).colorTheme, "the person's database keeps their own pick")
    }

    func testSampleAppearanceTakesANumberOrAName() {
        XCTAssertEqual(SettingsEffects.sampleTheme("dark"), .dark)
        XCTAssertEqual(SettingsEffects.sampleTheme(2), .dark)
        XCTAssertEqual(SettingsEffects.sampleTheme("Light"), .light)
        XCTAssertEqual(SettingsEffects.sampleTheme("1"), .light)
        XCTAssertEqual(SettingsEffects.sampleTheme("0"), .matchMac)
        XCTAssertNil(SettingsEffects.sampleTheme(nil))
    }

    /// `layout.json` names any layout of the folder (L9): the settings keep the name, and which of Coral's own two
    /// was used last, for the way back.
    func testTheLayoutInUseIsKeptByName() throws {
        try folder.prepare()
        let db = try TerminalDatabase.inMemory()
        try put(#"{"api":1,"layout":"tabs-on-top"}"#, .layout)
        let settings = TerminalSettings(database: db, folder: folder)
        XCTAssertNil(settings.layoutChoice)
        settings.layoutChoice = "crew-board"
        XCTAssertTrue(try text(.layout).contains(#""layout" : "crew-board""#))
        XCTAssertEqual(settings.tabsPlacement, .top, "Coral's own stays the one that was used last")
        XCTAssertEqual(try db.setting(TerminalSettings.Key.layoutChoice, as: String.self), "crew-board")

        // Read back by a new launch, and by an edit made in another app.
        let again = TerminalSettings(database: db, folder: folder)
        XCTAssertEqual(again.layoutChoice, "crew-board")
        XCTAssertEqual(again.tabsPlacement, .top)
        try put(#"{"api":1,"layout":"cockpit"}"#, .layout)
        again.reloadFiles()
        XCTAssertEqual(again.layoutChoice, "cockpit")
        XCTAssertNil(again.configProblem)
        try put(#"{"api":1,"layout":"coral"}"#, .layout)
        again.reloadFiles()
        XCTAssertNil(again.layoutChoice)
        XCTAssertEqual(again.tabsPlacement, .side)

        // Settings › Appearance › Tabs is Coral's own layout: another one in use steps aside for it.
        again.layoutChoice = "cockpit"
        again.showTabs(.top)
        XCTAssertNil(again.layoutChoice)
        XCTAssertTrue(try text(.layout).contains(#""layout" : "tabs-on-top""#))
        // A name no file can have is not read as a choice: the file is a problem, as before.
        try put(#"{"api":1,"layout":"../keys"}"#, .layout)
        again.reloadFiles()
        XCTAssertNil(again.layoutChoice)
        XCTAssertNotNil(again.configProblem)
    }

    /// A `layout.json` that a save can't replace (locked, a full disk) is older than what the person chose: reading it
    /// again, when the app comes forward or at the next launch, never puts its layout back. The way home lasts.
    func testAFileThatCannotBeReplacedDoesNotUndoWhatWasChosen() throws {
        try folder.prepare()
        let db = try TerminalDatabase.inMemory()
        try put(#"{"api":1,"layout":"evil"}"#, .layout)
        let settings = TerminalSettings(database: db, folder: folder)
        XCTAssertEqual(settings.layoutChoice, "evil")
        let path = folder.url.appendingPathComponent("layout.json").path
        XCTAssertEqual(chflags(path, UInt32(UF_IMMUTABLE)), 0)
        defer { chflags(path, 0) }

        settings.layoutChoice = nil
        XCTAssertEqual(settings.configProblem, "Couldn't save layout.json in the config folder.")
        XCTAssertTrue(try text(.layout).contains("evil"), "the file could not be replaced")
        settings.reloadFiles()
        XCTAssertNil(settings.layoutChoice, "the app coming forward reads nothing new")
        XCTAssertNotNil(settings.configProblem)

        let next = TerminalSettings(database: db, folder: folder)
        XCTAssertNil(next.layoutChoice, "nor does the next launch read it back")
        XCTAssertEqual(next.configProblem, "layout.json couldn't be saved in the config folder, so what you chose here stays on and the "
            + "file is out of date.")

        // Unlocked and saved by the person: their word again.
        XCTAssertEqual(chflags(path, 0), 0)
        try put(#"{"api":1,"layout":"mine"}"#, .layout)
        next.reloadFiles()
        XCTAssertEqual(next.layoutChoice, "mine")
        // And a save that goes through forgets the mark.
        next.layoutChoice = nil
        XCTAssertNil(next.configProblem)
        XCTAssertNil(TerminalSettings(database: db, folder: folder).layoutChoice)
    }

    // MARK: Settings

    func testKeysAndLayoutLoadFromTheFolder() throws {
        try folder.prepare()
        try put(#"{"api":1,"keys":{"newTab":"cmd+y"}}"#, .keys)
        try put(#"{"api":1,"layout":"tabs-on-top"}"#, .layout)
        let settings = TerminalSettings(database: try .inMemory(), folder: folder)
        XCTAssertEqual(settings.shortcuts, ["newTab": .cmd("y")])
        XCTAssertEqual(settings.tabsPlacement, .top)
        XCTAssertNil(settings.configProblem)
        // The database keeps a copy, so Back up has them.
        XCTAssertEqual(try settings.database?.setting(TerminalSettings.Key.shortcuts, as: [String: KeyCombo].self),
                       ["newTab": .cmd("y")])
    }

    func testTheFirstLaunchMovesTheSettingsIntoFiles() throws {
        let db = try TerminalDatabase.inMemory()
        try db.setSetting(["closeTab": KeyCombo.cmd("k")], for: TerminalSettings.Key.shortcuts)
        try db.setSetting(TerminalSettings.TabsPlacement.top, for: TerminalSettings.Key.tabsPlacement)
        _ = TerminalSettings(database: db, folder: folder)
        XCTAssertEqual(KeysFile.decode(try XCTUnwrap(folder.read(.keys)))?.keys, ["closeTab": .cmd("k")])
        XCTAssertEqual(LayoutFile.decode(try XCTUnwrap(folder.read(.layout))), .own(.top))
        XCTAssertEqual(mode(folder.url), 0o700)
    }

    func testAChangeIsWrittenToItsFile() throws {
        let settings = TerminalSettings(database: try .inMemory(), folder: folder)
        XCTAssertEqual(try text(.keys), "{\n  \"api\" : 1,\n  \"keys\" : {\n\n  }\n}\n")
        settings.shortcuts = ["toggleSidebar": KeyCombo(key: "b", command: true, control: true)]
        settings.tabsPlacement = .top
        XCTAssertTrue(try text(.keys).contains(#""toggleSidebar" : "ctrl+cmd+b""#))
        XCTAssertTrue(try text(.layout).contains(#""layout" : "tabs-on-top""#))
        let again = TerminalSettings(database: try .inMemory(), folder: folder)
        XCTAssertEqual(again.shortcuts, settings.shortcuts)
        XCTAssertEqual(again.tabsPlacement, .top)
    }

    func testAnUnreadableFileIsSetAsideNotOverwritten() throws {
        let db = try TerminalDatabase.inMemory()
        try db.setSetting(["newTab": KeyCombo.cmd("y")], for: TerminalSettings.Key.shortcuts)
        try folder.prepare()
        try put("{ my notes", .keys)
        let settings = TerminalSettings(database: db, folder: folder)
        // The database's copy stands, and the file is left as written until a change.
        XCTAssertEqual(settings.shortcuts, ["newTab": .cmd("y")])
        XCTAssertEqual(try text(.keys), "{ my notes")
        XCTAssertNotNil(settings.configProblem)
        settings.shortcuts = [:]
        XCTAssertEqual(try String(contentsOf: folder.url.appendingPathComponent("keys.json.previous"), encoding: .utf8),
                       "{ my notes")
        XCTAssertNil(settings.configProblem)
        XCTAssertEqual(KeysFile.decode(try XCTUnwrap(folder.read(.keys))), KeysFile.Contents())
    }

    func testKeysANewerVersionWroteSurviveASave() throws {
        try folder.prepare()
        try put(#"{"api":1,"keys":{"later":"cmd+j"}}"#, .keys)
        let settings = TerminalSettings(database: try .inMemory(), folder: folder)
        settings.shortcuts = ["newTab": .cmd("y")]
        XCTAssertEqual(KeysFile.decode(try XCTUnwrap(folder.read(.keys)))?.other, ["later": "cmd+j"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("keys.json.previous").path))
    }

    func testAnUnsafeFolderLeavesTheSettingsInTheApp() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: folder.url, withDestinationURL: root.deletingLastPathComponent())
        let db = try TerminalDatabase.inMemory()
        try db.setSetting(TerminalSettings.TabsPlacement.top, for: TerminalSettings.Key.tabsPlacement)
        let settings = TerminalSettings(database: db, folder: folder)
        XCTAssertEqual(settings.tabsPlacement, .top)
        XCTAssertNotNil(settings.configProblem)
        // Nothing is written through the link.
        settings.tabsPlacement = .side
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.deletingLastPathComponent()
            .appendingPathComponent("layout.json").path))
    }

    /// Settings' rules hold for the file too: a key the app keeps, or keys another command has, don't apply. They
    /// stay in the file as written, with a note for the row.
    func testShortcutsSettingsWouldRefuseDontApply() throws {
        try folder.prepare()
        try put(#"{"keys":{"newTab":"cmd+q","closeTab":"cmd+n","renameTab":"cmd+u"}}"#, .keys)
        let settings = TerminalSettings(database: try .inMemory(), folder: folder)
        XCTAssertEqual(settings.shortcuts, ["renameTab": .cmd("u")])
        XCTAssertEqual(settings.keysFileNotes, ["newTab": "keys.json: Quit keeps ⌘Q.",
                                                "closeTab": "keys.json: New agent already uses ⌘N."])
        settings.tabsPlacement = .top
        settings.shortcuts["renameTab"] = .cmd("j")
        XCTAssertEqual(KeysFile.decode(try XCTUnwrap(folder.read(.keys)))?.keys,
                       ["newTab": .cmd("q"), "closeTab": .cmd("n"), "renameTab": .cmd("j")])
        // Setting one in Settings replaces the file's entry and its note.
        settings.shortcuts["newTab"] = .cmd("y")
        XCTAssertNil(settings.keysFileNotes["newTab"])
        XCTAssertEqual(KeysFile.decode(try XCTUnwrap(folder.read(.keys)))?.keys["newTab"], .cmd("y"))
    }

    func testASwapInTheFileApplies() throws {
        try folder.prepare()
        try put(#"{"keys":{"newTab":"cmd+w","closeTab":"cmd+t"}}"#, .keys)
        let settings = TerminalSettings(database: try .inMemory(), folder: folder)
        XCTAssertEqual(settings.shortcuts, ["newTab": .cmd("w"), "closeTab": .cmd("t")])
        XCTAssertEqual(settings.keysFileNotes, [:])
    }

    /// An edit made in another app while Coral runs is read when Coral is active again, and a save never replaces
    /// bytes Coral hasn't read.
    func testAnEditMadeWhileRunningIsKept() throws {
        let settings = TerminalSettings(database: try .inMemory(), folder: folder)
        try put(#"{"api":1,"layout":"tabs-on-top"}"#, .layout)
        settings.reloadFiles()
        XCTAssertEqual(settings.tabsPlacement, .top)
        try put(#"{"api":1,"keys":{"newTab":"cmd+y"}}"#, .keys)
        settings.tabsPlacement = .side
        settings.shortcuts = ["closeTab": .cmd("j")]
        XCTAssertEqual(try String(contentsOf: folder.url.appendingPathComponent("keys.json.previous"), encoding: .utf8),
                       #"{"api":1,"keys":{"newTab":"cmd+y"}}"#)
        XCTAssertEqual(KeysFile.decode(try XCTUnwrap(folder.read(.keys)))?.keys, ["closeTab": .cmd("j")])
    }
}
