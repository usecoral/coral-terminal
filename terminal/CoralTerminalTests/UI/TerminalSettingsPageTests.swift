import XCTest
@testable import CoralTerminal

/// The terminal settings pages (Figma T1 to T3): the Simple view's sections, notes and lines, the Text view's
/// changed lines and secret chips, the add sheet's checks and preview, the way in from Connections, the page's
/// center on the sample, and names added as secrets staying secret (on temp folders only).
@MainActor
final class TerminalSettingsPageTests: XCTestCase {
    private typealias Model = TerminalSettingsPageModel

    private var bullets: String { ShellSettings.bullets }

    private func sampleSnapshot(_ text: String = SampleShellSettings.text) async throws -> ShellSettingsSnapshot {
        try await SampleShellSettings(text: text).read()
    }

    // MARK: Simple (T1)

    func testSectionsComeInFigmaOrderWithTheirWords() async throws {
        let sections = Model.sections(try await sampleSnapshot())
        XCTAssertEqual(sections.map(\.kind), [.secret, .shortcut, .folder, .setting])
        XCTAssertEqual(sections.map(\.title), ["Secrets", "Shortcuts", "Folders for apps", "Settings"])
        XCTAssertEqual(sections.map(\.line), [
            "Agents can read these unless you hide them", "Short words that run a longer command",
            "Where the terminal looks for programs", "Plain values programs read",
        ])
        XCTAssertEqual(sections[0].entries.map(\.name), ["GEMINI_API_KEY", "STRIPE_SECRET_KEY"])
        XCTAssertEqual(sections[2].entries.map(\.name), ["~/.local/bin", "/opt/homebrew/bin"])
    }

    func testAnEmptySectionStillShowsItsHead() async throws {
        let sections = Model.sections(try await sampleSnapshot("alias gs='git status'\n"))
        XCTAssertEqual(sections.map(\.kind), [.secret, .shortcut, .folder, .setting], "every head shows, to add one")
        XCTAssertEqual(sections.map(\.entries.count), [0, 1, 0, 0])
    }

    func testRowsSayWhatTheyAre() async throws {
        let snapshot = try await sampleSnapshot()
        let secret = try XCTUnwrap(snapshot.secrets.first)
        XCTAssertNil(secret.value, "a secret's value is never read back")
        XCTAssertEqual(Model.shownValue(secret), String(repeating: "\u{2022}", count: 12))
        XCTAssertEqual(Model.editStart(secret), "", "a secret's field starts empty")
        XCTAssertEqual(Model.secretNote("GEMINI_API_KEY"), "OpenCode can log in with it")
        XCTAssertNil(Model.secretNote("STRIPE_SECRET_KEY"))

        let folder = try XCTUnwrap(snapshot.folders.first)
        XCTAssertNil(Model.shownValue(folder), "a folder's path is its name")
        XCTAssertEqual(Model.editStart(folder), "~/.local/bin")
        XCTAssertEqual(Model.folderNote("~/.local/bin"), "Claude Code is here")
        XCTAssertEqual(Model.folderNote("/opt/homebrew/bin"), "Homebrew apps")
        XCTAssertNil(Model.folderNote("/usr/local/bin"))

        let shortcut = try XCTUnwrap(snapshot.shortcuts.first)
        XCTAssertEqual(Model.shownValue(shortcut), "git status")
        XCTAssertEqual(Model.editTitle(shortcut), "Edit")
        var twice = shortcut
        twice.editable = false
        XCTAssertEqual(Model.editTitle(twice), "Edit in Text")
    }

    func testANameSetTwiceOffersEditInText() async throws {
        let snapshot = try await sampleSnapshot("export EDITOR=code\nexport EDITOR=vim\n")
        XCTAssertEqual(snapshot.settings.map(Model.editTitle), ["Edit in Text", "Edit in Text"])
        XCTAssertEqual(Model.rowIDs(snapshot.settings), ["setting:EDITOR", "setting:EDITOR#2"])
    }

    func testRowIDsStayWhenALineAboveGoes() async throws {
        let sample = SampleShellSettings()
        var snapshot = try await sample.read()
        let before = Model.rowIDs(snapshot.settings)
        try await sample.remove(try XCTUnwrap(snapshot.shortcuts.first), in: snapshot)
        snapshot = try await sample.read()
        XCTAssertEqual(Model.rowIDs(snapshot.settings), before, "rows don't all animate when one above goes")
    }

    func testOtherLinesLineAndFooters() async throws {
        XCTAssertNil(Model.otherLinesLine(0))
        XCTAssertEqual(Model.otherLinesLine(1), "1 more line Coral leaves as it is")
        let snapshot = try await sampleSnapshot()
        XCTAssertEqual(Model.otherLinesLine(snapshot.otherLines), "14 more lines Coral leaves as they are")
        XCTAssertEqual(Model.simpleFooter("~/.zshrc"), "~/.zshrc · Coral keeps a copy for 7 days before every change")
        XCTAssertEqual(Model.textFooter("~/.zshrc"),
                       "~/.zshrc · Secret values stay hidden. Coral keeps a copy for 7 days before every change.")
    }

    func testPutBackAndRemoveAskInPlainWords() {
        let now = Date()
        let backup = SettingsBackup(id: "a", kind: "settings-save", display: "~/.zshrc", realPath: "/h/.zshrc",
                                    at: now.addingTimeInterval(-300), hash: "")
        XCTAssertEqual(Model.putBackQuestion(backup, now: now), "Put back the version from 5 min ago?")
        XCTAssertEqual(Model.relative(now, now: now), "a moment ago")

        let secret = ShellSettingEntry(kind: .secret, name: "GEMINI_API_KEY", value: nil, index: 0, editable: true)
        XCTAssertEqual(Model.removeTitle(secret), "Remove GEMINI_API_KEY?")
        XCTAssertEqual(Model.removeLine(secret), "OpenCode logs in with it and stops working until you log it in another way. Agents and terminals that start later won't have it. Coral keeps a copy for 7 days.")
        var plain = secret
        plain.name = "STRIPE_SECRET_KEY"
        XCTAssertEqual(Model.removeLine(plain), "Agents and terminals that start later won't have it. Coral keeps a copy for 7 days.")
        let setting = ShellSettingEntry(kind: .setting, name: "EDITOR", value: "code", index: 1, editable: true)
        XCTAssertEqual(Model.removeLine(setting), "Coral keeps a copy for 7 days.")
        // One sentence for who stops working, shared with C2f.
        XCTAssertEqual(ConnectionWords.stopsWorking("GEMINI_API_KEY"),
                       "OpenCode logs in with it and stops working until you log it in another way.")
        XCTAssertNil(ConnectionWords.stopsWorking("STRIPE_SECRET_KEY"))
    }

    // MARK: Text (T2)

    func testChangedLinesMarkWhatIsNewOrEdited() {
        let original = "a\nb\nc\n"
        XCTAssertEqual(Model.changedLines(original: original, edited: original), [])
        XCTAssertEqual(Model.changedCount(original: original, edited: original), 0)
        // One added after b.
        XCTAssertEqual(Model.changedLines(original: original, edited: "a\nb\nnew\nc\n"), [2])
        XCTAssertEqual(Model.changedCount(original: original, edited: "a\nb\nnew\nc\n"), 1)
        // One edited in place counts once.
        XCTAssertEqual(Model.changedLines(original: original, edited: "a\nB\nc\n"), [1])
        XCTAssertEqual(Model.changedCount(original: original, edited: "a\nB\nc\n"), 1)
        // One taken out: nothing to mark, one changed.
        XCTAssertEqual(Model.changedLines(original: original, edited: "a\nc\n"), [])
        XCTAssertEqual(Model.changedCount(original: original, edited: "a\nc\n"), 1)
        XCTAssertEqual(Model.changedLine(1), "1 line changed. New terminals and agents get it; running ones keep what they had.")
        XCTAssertEqual(Model.changedLine(3).prefix(16), "3 lines changed.")
    }

    func testLinesIgnoreTheFinalBreak() {
        XCTAssertEqual(Model.lines("a\nb\n").count, 2)
        XCTAssertEqual(Model.lines("a\nb").count, 2)
        XCTAssertEqual(Model.lines("").count, 1)
    }

    func testChipsAreTheSecretsAndTheTextShowsThemAsDots() async throws {
        let snapshot = try await sampleSnapshot()
        XCTAssertEqual(Model.chips(snapshot).map(\.name), ["GEMINI_API_KEY", "STRIPE_SECRET_KEY"])
        XCTAssertTrue(snapshot.maskedText.contains("export GEMINI_API_KEY=\(bullets)"))
        XCTAssertFalse(snapshot.maskedText.contains("AIzaSy"))
    }

    // MARK: Add (T3)

    func testAddIsValidOnlyForALineItCanWrite() {
        let home = "/Users/you"
        func valid(_ kind: ShellSettingEntry.Kind, _ name: String, _ value: String = "") -> Bool {
            Model.isValid(TerminalSettingsDraft(kind: kind, name: name, value: value), syntax: .sh, home: home)
        }
        XCTAssertFalse(valid(.secret, "OPENAI_API_KEY"), "a secret needs a value")
        XCTAssertTrue(valid(.secret, "OPENAI_API_KEY", "sk-1"))
        XCTAssertFalse(valid(.secret, "1BAD", "x"))
        XCTAssertFalse(valid(.setting, "PATH", "x"), "PATH is the folders' job")
        XCTAssertFalse(valid(.setting, "A", "two\nlines"))
        XCTAssertTrue(valid(.setting, "EDITOR", "vim"))
        XCTAssertFalse(valid(.shortcut, "-x", "ls"))
        XCTAssertFalse(valid(.shortcut, "gs"))
        XCTAssertTrue(valid(.shortcut, "gs", "git status"))
        XCTAssertFalse(valid(.folder, "bin"), "a folder must be absolute or under ~")
        XCTAssertFalse(valid(.folder, "/a:b"))
        XCTAssertTrue(valid(.folder, "~/bin"))
        XCTAssertTrue(valid(.folder, "/opt/tools/bin"))
    }

    func testThePreviewIsTheLineWithASecretAsDots() {
        let home = "/Users/you"
        let secret = TerminalSettingsDraft(kind: .secret, name: "OPENAI_API_KEY", value: "sk-very-secret")
        let preview = Model.preview(secret, syntax: .sh, home: home)
        XCTAssertEqual(preview, "export OPENAI_API_KEY=\(bullets)")
        XCTAssertFalse(preview.contains("sk-very-secret"))
        XCTAssertFalse(Model.preview(secret, syntax: .fish, home: home).contains("sk-very-secret"))
        XCTAssertEqual(Model.preview(TerminalSettingsDraft(kind: .shortcut, name: "gs", value: "git status"),
                                     syntax: .sh, home: home), "alias gs='git status'")
        XCTAssertEqual(Model.preview(TerminalSettingsDraft(kind: .folder, name: "~/bin"), syntax: .sh, home: home),
                       "export PATH=\"$HOME/bin:$PATH\"")
        XCTAssertEqual(Model.previewTitle("~/.zshrc"), "Adds this line to ~/.zshrc")
        XCTAssertEqual(Model.addNote(.secret), "New terminals and agents get it. Hide it from one agent in Connections.")
        XCTAssertEqual(Model.addNote(.folder), "New terminals get it.")
    }

    func testFieldsAndKindsAreNamedPlainly() {
        XCTAssertEqual(ShellSettingEntry.Kind.allCases.map(Model.kindTitle),
                       ["Secret", "Shortcut", "Folder for apps", "Setting"])
        XCTAssertEqual(Model.fieldTitles(.secret).name, "Name")
        XCTAssertEqual(Model.fieldTitles(.shortcut).name, "Word")
        XCTAssertEqual(Model.fieldTitles(.shortcut).value, "Command")
        XCTAssertNil(Model.fieldTitles(.folder).value)
        XCTAssertEqual(Model.folderInput("/Users/you/bin", home: "/Users/you"), "~/bin")
        XCTAssertEqual(Model.folderInput("/Users/you", home: "/Users/you"), "~")
        XCTAssertEqual(Model.folderInput("/Users/younger/bin", home: "/Users/you"), "/Users/younger/bin")
    }

    func testExistsFindsTheRowToEdit() async throws {
        let snapshot = try await sampleSnapshot()
        XCTAssertEqual(Model.existing("gs", kind: .shortcut, in: snapshot)?.value, "git status")
        XCTAssertEqual(Model.existing("EDITOR", kind: .secret, in: snapshot)?.kind, .setting,
                       "a secret named like a setting opens the setting")
        XCTAssertEqual(Model.existing("~/.local/bin", kind: .folder, in: snapshot)?.kind, .folder)
        XCTAssertNil(Model.existing("nope", kind: .shortcut, in: snapshot))
    }

    // MARK: Center

    func testTheCenterChangesTheSampleAndReadsItBack() async throws {
        let center = TerminalSettingsCenter(source: SampleShellSettings(), home: SampleShellSettings.home)
        await center.refresh()
        XCTAssertEqual(center.snapshot?.secrets.count, 2)
        XCTAssertNil(center.lastVersion)

        try await center.add(.secret, name: "MY_THING", value: "plain-but-secret")
        XCTAssertEqual(center.snapshot?.secrets.map(\.name), ["GEMINI_API_KEY", "STRIPE_SECRET_KEY", "MY_THING"])
        XCTAssertFalse(center.snapshot?.settings.contains { $0.name == "MY_THING" } ?? true)
        XCTAssertFalse(center.snapshot?.maskedText.contains("plain-but-secret") ?? true)
        XCTAssertNotNil(center.lastVersion, "a copy was kept")

        do {
            try await center.add(.shortcut, name: "gs", value: "x")
            XCTFail("no error")
        } catch {
            XCTAssertEqual(error as? ShellSettingsError, .exists("gs"))
        }

        let editor = try XCTUnwrap(center.snapshot?.settings.first { $0.name == "EDITOR" })
        try await center.setValue(editor, to: "vim")
        XCTAssertEqual(center.snapshot?.settings.first { $0.name == "EDITOR" }?.value, "vim")

        let base = try XCTUnwrap(center.snapshot)
        center.textDraft = TerminalTextDraft(text: base.maskedText + "setopt NO_BEEP\n", base: base)
        try await center.saveText(try XCTUnwrap(center.textDraft))
        XCTAssertTrue(center.snapshot?.maskedText.hasSuffix("setopt NO_BEEP\n") ?? false)

        try await center.putBackLastVersion()
        XCTAssertFalse(center.snapshot?.maskedText.contains("NO_BEEP") ?? true, "the last version is back")

        let dev = try XCTUnwrap(center.snapshot?.shortcuts.first { $0.name == "dev" })
        try await center.remove(dev)
        XCTAssertEqual(center.snapshot?.shortcuts.map(\.name), ["gs", "ll"])
    }

    func testTheCenterReadsAgainWhenAChangeFails() async throws {
        let sample = SampleShellSettings()
        let center = TerminalSettingsCenter(source: sample, home: SampleShellSettings.home)
        await center.refresh()
        let stale = try XCTUnwrap(center.snapshot)
        // Changed elsewhere since the page read it.
        try await sample.add(.setting, name: "OTHER", value: "1", in: stale)
        do {
            try await center.setValue(try XCTUnwrap(stale.settings.first), to: "x")
            XCTFail("no error")
        } catch {
            XCTAssertEqual(error as? ShellSettingsError, .changedSinceRead)
        }
        XCTAssertTrue(center.snapshot?.settings.contains { $0.name == "OTHER" } ?? false, "it shows as it is now")
    }

    func testAStaleTextDraftNeverWritesOverAChangeMadeOutside() async throws {
        let sample = SampleShellSettings()
        let center = TerminalSettingsCenter(source: sample, home: SampleShellSettings.home)
        await center.refresh()
        let base = try XCTUnwrap(center.snapshot)
        let draft = TerminalTextDraft(text: base.maskedText + "setopt NO_BEEP\n", base: base)
        center.textDraft = draft

        // Changed outside, and read again by the page (the snapshot is new; the draft keeps its base).
        try await sample.add(.setting, name: "OTHER", value: "1", in: base)
        await center.refresh()
        XCTAssertNotEqual(center.snapshot?.fileHash, base.fileHash)
        do {
            try await center.saveText(draft)
            XCTFail("no error")
        } catch {
            XCTAssertEqual(error as? ShellSettingsError, .changedSinceRead)
        }
        XCTAssertEqual(center.textDraft, draft, "the draft stays until it is discarded")
        let now = try await sample.read()
        XCTAssertTrue(now.maskedText.contains("export OTHER='1'"), "the outside change is kept")
        XCTAssertFalse(now.maskedText.contains("NO_BEEP"))
        XCTAssertEqual(Model.staleDraftLine,
                       "It changed since you started editing. Discard your edit to see the new version.")
    }

    func testAppAndSampleCentersAreApart() {
        XCTAssertTrue(TerminalSettingsCenter.center(sample: true) === TerminalSettingsCenter.sample)
        XCTAssertTrue(TerminalSettingsCenter.center(sample: false) === TerminalSettingsCenter.app)
        XCTAssertTrue(TerminalSettingsCenter.sample.source is SampleShellSettings, "the sample never touches a file")
    }

    // MARK: Entry and navigation

    private func makeUI() throws -> WorkspaceUI {
        let suite = "TerminalSettingsPageTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    }

    func testTheLinksOpenTheTerminalSettingsAndBackGoesToConnections() throws {
        let ui = try makeUI()
        ui.showConnections()
        ui.showConnectionDetail(Model.pageID)
        XCTAssertTrue(ui.connectionsShown)
        XCTAssertEqual(ui.connectionsDetail, "terminal-settings")
        ui.hideConnectionDetail()
        XCTAssertNil(ui.connectionsDetail, "‹ Connections, Esc and ⌘[ go back to C1")
        XCTAssertTrue(ui.connectionsShown)

        // From a secret's page (C2d).
        ui.showConnectionDetail("secret:GEMINI_API_KEY")
        ui.showConnectionDetail(Model.pageID)
        XCTAssertEqual(ui.connectionsDetail, Model.pageID)
    }

    func testThePageIDIsNoConnection() {
        for prefix in ["tool:", "login:", "secret:"] { XCTAssertFalse(Model.pageID.hasPrefix(prefix)) }
    }

    func testSheetKeysClearOnlyTheirOwn() throws {
        let ui = try makeUI()
        let first = WorkspaceUI.SheetKeys(cancel: {}, confirm: {})
        let second = WorkspaceUI.SheetKeys(cancel: {}, confirm: {})
        XCTAssertNotEqual(first.id, second.id)
        ui.connectionsSheet = second
        // The first one going leaves the second's keys alone.
        if ui.connectionsSheet?.id == first.id { ui.connectionsSheet = nil }
        XCTAssertEqual(ui.connectionsSheet?.id, second.id)
    }
}

/// Names the user adds as secrets stay secret, however they are named: in a temp home, with the names file in a
/// temp support folder (never the real Application Support).
final class MarkedSecretsTests: XCTestCase {
    private var root: URL!
    private var home: URL!
    private var support: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("MarkedSecretsTests-\(UUID().uuidString)")
        home = root.appendingPathComponent("home", isDirectory: true)
        support = root.appendingPathComponent("support", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
        try super.tearDownWithError()
    }

    private var namesFile: URL { support.appendingPathComponent("secret-names.json") }

    private func settings(marked: Set<String> = []) -> ShellSettings {
        ShellSettings(home: home, backups: support.appendingPathComponent("backups", isDirectory: true),
                      tmp: support.appendingPathComponent("tmp", isDirectory: true), shellPath: "/bin/zsh",
                      markedSecrets: marked)
    }

    private func write(_ text: String) throws {
        try Data(text.utf8).write(to: home.appendingPathComponent(".zshrc"))
    }

    func testTheNamesFileSitsBesideTheBackups() {
        XCTAssertEqual(settings().secretNames.file.path, namesFile.path)
        XCTAssertEqual(ShellSettings(shellPath: "/bin/zsh").secretNames.file.path,
                       // lint: allow live-host: compares a path only; nothing is read or written
                       AgentGuard.appSupportFolder.appendingPathComponent("secret-names.json").path)
    }

    func testASecretAddedUnderAPlainNameReadsBackAsASecret() async throws {
        try write("export EDITOR=code\n")
        var snapshot = try await settings().read()
        try await settings().add(.secret, name: "MY_THING", value: "hunter2-value", in: snapshot)

        // A fresh reader: the name comes from the file.
        snapshot = try await settings().read()
        XCTAssertEqual(snapshot.secrets.map(\.name), ["MY_THING"])
        XCTAssertNil(snapshot.secrets.first?.value)
        XCTAssertFalse(snapshot.settings.contains { $0.name == "MY_THING" })
        XCTAssertFalse(snapshot.maskedText.contains("hunter2"))
        XCTAssertTrue(snapshot.maskedText.contains("export MY_THING=\(ShellSettings.bullets)"))
        // The file itself has the value: only Coral's view hides it.
        let file = try String(decoding: Data(contentsOf: home.appendingPathComponent(".zshrc")), as: UTF8.self)
        XCTAssertTrue(file.contains("export MY_THING='hunter2-value'"))
    }

    func testTheNamesFileHoldsNamesOnlyPrivately() async throws {
        try write("")
        let snapshot = try await settings().read()
        try await settings().add(.secret, name: "MY_THING", value: "hunter2-value", in: snapshot)
        let data = try Data(contentsOf: namesFile)
        XCTAssertEqual(try JSONDecoder().decode([String].self, from: data), ["MY_THING"])
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("hunter2"))
        let mode = try (FileManager.default.attributesOfItem(atPath: namesFile.path)[.posixPermissions] as? NSNumber)?
            .intValue
        XCTAssertEqual(mode, 0o600)
        // A setting is not recorded.
        let next = try await settings().read()
        try await settings().add(.setting, name: "PLAIN", value: "1", in: next)
        XCTAssertEqual(try JSONDecoder().decode([String].self, from: Data(contentsOf: namesFile)), ["MY_THING"])
    }

    func testMarkedSecretsAreHiddenInPlainEntriesAndOtherLines() async throws {
        try write("export FOO=bar-value-long\nFOO=bar-value-long; echo hi\n")
        let plain = try await settings().read()
        XCTAssertEqual(plain.settings.map(\.name), ["FOO"])

        let marked = try await settings(marked: ["FOO"]).read()
        XCTAssertEqual(marked.secrets.map(\.name), ["FOO"])
        XCTAssertTrue(marked.settings.isEmpty)
        XCTAssertFalse(marked.maskedText.contains("bar-value-long"), "every line with it is masked")

        // The text view's save puts the hidden values back.
        try await settings(marked: ["FOO"]).saveText(marked.maskedText + "echo done\n", basedOn: marked)
        let file = try String(decoding: Data(contentsOf: home.appendingPathComponent(".zshrc")), as: UTF8.self)
        XCTAssertEqual(file, "export FOO=bar-value-long\nFOO=bar-value-long; echo hi\necho done\n")
    }

    func testANamesFileCoralCantTrustAddsNothingAndRefusesTheSecret() async throws {
        try write("")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let elsewhere = root.appendingPathComponent("elsewhere.json")
        try Data(#"["EDITOR"]"#.utf8).write(to: elsewhere)
        try FileManager.default.createSymbolicLink(at: namesFile, withDestinationURL: elsewhere)
        XCTAssertEqual(settings().secretNames.load(), [], "a symlink is never followed")

        let snapshot = try await settings().read()
        do {
            try await settings().add(.secret, name: "MY_THING", value: "v", in: snapshot)
            XCTFail("no error")
        } catch {
            XCTAssertEqual(error as? ShellSettingsError, .failed("the secret's name"))
        }
        let file = try String(decoding: Data(contentsOf: home.appendingPathComponent(".zshrc")), as: UTF8.self)
        XCTAssertEqual(file, "", "nothing written when its name couldn't be kept")
        XCTAssertEqual(try String(decoding: Data(contentsOf: elsewhere), as: UTF8.self), #"["EDITOR"]"#)
    }

    func testTheSampleKeepsAddedSecretNamesInMemory() async throws {
        let sample = SampleShellSettings(text: "")
        let snapshot = try await sample.read()
        try await sample.add(.secret, name: "MY_THING", value: "v-123456789", in: snapshot)
        let read = try await sample.read()
        XCTAssertEqual(read.secrets.map(\.name), ["MY_THING"])
        XCTAssertFalse(read.maskedText.contains("v-123456789"))
        let marked = try await SampleShellSettings(text: "export FOO=1\n", markedSecrets: ["FOO"]).read()
        XCTAssertEqual(marked.secrets.map(\.name), ["FOO"])
    }
}
