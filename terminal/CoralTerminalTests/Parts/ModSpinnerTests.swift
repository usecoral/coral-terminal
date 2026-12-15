import CoralKit
import CoralParts
import Darwin
import XCTest
@testable import CoralTerminal

/// SW · Claude's working words (docs/36 §6.2), the app's side: each start's own settings file, the typed `claude`'s
/// file, the stock, the probe gate and when Coral asks for more. Everything under a temp folder, a fake clock, a fake
/// ask and a fake probe: never the real home, never a real `claude`.

// MARK: The settings files (§6.2 1; review round 1, B and H2)

@MainActor
final class ClaudeSpinnerFilesTests: XCTestCase {
    private var root: URL!
    private let binary = URL(fileURLWithPath: "/Applications/Coral Terminal.app/Contents/Helpers/coral-hook")

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ClaudeSpinnerFiles-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var guardFiles: AgentGuard { AgentGuard(folder: root.appendingPathComponent("guard", isDirectory: true)) }

    private var hooks: AgentHooks {
        AgentHooks(guard: guardFiles, hookBinary: binary, openCodeSupport: root.appendingPathComponent("support", isDirectory: true),
                   antigravityHooks: root.appendingPathComponent("gemini/config/hooks.json"),
                   notchHook: root.appendingPathComponent("no-notch/coral-hook"))
    }

    private func object(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    private func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    private func mode(_ url: URL) throws -> Int {
        try (FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private let words = SpinnerSetting(mode: .replace, verbs: ["Reading a book on anti-gravity", "Herding cats"])!
    private let other = SpinnerSetting(mode: .append, verbs: ["Arr, hoisting the mainsail"])!
    private static let failing: ClaudeSpinner.Serialize = { _ in throw CocoaError(.coderInvalidValue) }

    /// The base plus one key: the same bytes before it, the same object without it.
    private func assertOneKeyAdded(_ with: String, base: String, verbs: [String], file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertTrue(with.hasPrefix(String(base.dropLast())), file: file, line: line)
        var parsed = try object(with)
        let value = try XCTUnwrap(parsed.removeValue(forKey: "spinnerVerbs") as? [String: Any], file: file, line: line)
        XCTAssertEqual(value["verbs"] as? [String], verbs, file: file, line: line)
        XCTAssertEqual(Set(value.keys), ["mode", "verbs"], file: file, line: line)
        XCTAssertTrue(NSDictionary(dictionary: parsed).isEqual(to: try object(base)), file: file, line: line)
    }

    func testTheSharedFilesNeverHoldWords() throws {
        let command = GuardQuote.json(guardFiles.hookCommand("claude"))
        let brief = GuardQuote.json(guardFiles.briefCommand("claude"))
        XCTAssertEqual(guardFiles.claudeSettingsText,
                       #"{"hooks":{"PreToolUse":[{"matcher":"*","hooks":[{"type":"command","command":"# + command + #","timeout":30}]}],"#
                        + #""SessionStart":[{"hooks":[{"type":"command","command":"# + brief + #","timeout":10}]}]}}"#)
        XCTAssertEqual(guardFiles.files.first { $0.path == "claude-settings.json" }?.contents, guardFiles.claudeSettingsText)
        XCTAssertFalse(try XCTUnwrap(hooks.claudeSettingsText()).contains("spinnerVerbs"))
        XCTAssertNil(hooks.claudeSettings()["spinnerVerbs"])
    }

    func testAStartsOwnFileIsTheBaseItWouldHaveUsedPlusOneKey() throws {
        let url = try guardFiles.writeAgentSettings(agentID: "A1", base: guardFiles.claudeSettingsText, spinner: words)
        XCTAssertEqual(url, guardFiles.agentSettingsURL(agentID: "A1"))
        try assertOneKeyAdded(text(url), base: guardFiles.claudeSettingsText, verbs: words.verbs)
        XCTAssertEqual(try mode(url), 0o600)
        XCTAssertEqual(try mode(url.deletingLastPathComponent()), 0o700)
        // The hooks file as a base, pretty-printed: the same.
        let hooksBase = try XCTUnwrap(hooks.claudeSettingsText())
        let fromHooks = try guardFiles.writeAgentSettings(agentID: "B1", base: hooksBase, spinner: words)
        try assertOneKeyAdded(text(fromHooks), base: hooksBase, verbs: words.verbs)
        // Removed with the agent.
        try guardFiles.removeAgent("A1")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testHostileWordsNeverBreakTheJSONAndAreCleanedAtTheWrite() throws {
        var hostile = try XCTUnwrap(SpinnerSetting(mode: .append, verbs: ["Quote \"this\" one", "Fine"]))
        hostile.verbs += ["\u{1B}]52;c;eA==\u{07}", "back\\slash", "Claude says hi", "line\nbreak", "\u{202E}evil"]
        let added = ClaudeSpinner.adding(hostile, to: guardFiles.claudeSettingsText)
        try assertOneKeyAdded(added, base: guardFiles.claudeSettingsText, verbs: ["Quote \"this\" one", "Fine"])
        XCTAssertFalse(added.contains("\u{1B}"))
        // Nothing left after cleaning: no key, no file of its own.
        var empty = try XCTUnwrap(SpinnerSetting(mode: .replace, verbs: ["Fine"]))
        empty.verbs = ["\u{1B}[2J", "x"]
        XCTAssertEqual(ClaudeSpinner.adding(empty, to: guardFiles.claudeSettingsText), guardFiles.claudeSettingsText)
        XCTAssertThrowsError(try guardFiles.writeAgentSettings(agentID: "A1", base: guardFiles.claudeSettingsText, spinner: empty))
        XCTAssertFalse(FileManager.default.fileExists(atPath: guardFiles.agentSettingsURL(agentID: "A1").path))
    }

    /// H2: a value that can't be written never makes `{}` and never drops the guard: the base exactly, or no file.
    func testASerializationFailureKeepsTheBaseExactly() throws {
        let base = guardFiles.claudeSettingsText
        XCTAssertEqual(ClaudeSpinner.adding(words, to: base, serialize: Self.failing), base)
        XCTAssertEqual(ClaudeSpinner.adding(words, to: base, serialize: { _ in Data("not json".utf8) }), base)
        XCTAssertEqual(ClaudeSpinner.adding(words, to: base, serialize: { _ in Data("{}}".utf8) }), base)
        XCTAssertEqual(ClaudeSpinner.adding(words, to: "not an object", serialize: ClaudeSpinner.serialize), "not an object")
        XCTAssertThrowsError(try guardFiles.writeAgentSettings(agentID: "A1", base: base, spinner: words, serialize: Self.failing))
        XCTAssertFalse(FileManager.default.fileExists(atPath: guardFiles.agentSettingsURL(agentID: "A1").path))
        // The hooks file that can't be written is left as it was, never `{}`.
        XCTAssertNil(hooks.claudeSettingsText(serialize: Self.failing))
        try hooks.install()
        let before = try text(hooks.claudeSettingsURL)
        XCTAssertNotEqual(before, "{}")
        XCTAssertTrue(before.contains("PreToolUse"))
    }

    func testAStartsOwnFileIsNeverWrittenThroughALink() throws {
        try guardFiles.writeRules(agentID: "A1", kind: .claudeCode, rules: PermissionRules())
        let target = root.appendingPathComponent("elsewhere.json")
        try Data("{}".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: guardFiles.agentSettingsURL(agentID: "A1"), withDestinationURL: target)
        XCTAssertThrowsError(try guardFiles.writeAgentSettings(agentID: "A1", base: guardFiles.claudeSettingsText, spinner: words))
        XCTAssertEqual(try text(target), "{}")
        XCTAssertThrowsError(try guardFiles.writeAgentSettings(agentID: "../x", base: guardFiles.claudeSettingsText, spinner: words))
    }

    // MARK: Real wiring through a start (B)

    private func store() -> PermissionsStore {
        PermissionsStore(fileURL: root.appendingPathComponent("permissions.json"), guard: guardFiles, managed: nil)
    }

    func testEachStartGetsItsOwnFileAndTheSharedFilesHoldNoStartsWords() throws {
        let permissions = store()
        let first = permissions.startAgent(id: "A1", kind: .claudeCode, project: "/p/one", servers: [], codexTrust: nil, words: words)
        XCTAssertTrue(first.ownWords)
        XCTAssertEqual(first.settingsPath, guardFiles.agentSettingsURL(agentID: "A1").path)
        let firstText = try text(guardFiles.agentSettingsURL(agentID: "A1"))
        try assertOneKeyAdded(firstText, base: guardFiles.claudeSettingsText, verbs: words.verbs)
        // A second start in another project in between: the first's file stays as it was.
        let second = permissions.startAgent(id: "B1", kind: .claudeCode, project: "/p/two", servers: [], codexTrust: nil, words: other)
        XCTAssertTrue(second.ownWords)
        XCTAssertEqual(try text(guardFiles.agentSettingsURL(agentID: "A1")), firstText)
        XCTAssertTrue(try text(guardFiles.agentSettingsURL(agentID: "B1")).contains("mainsail"))
        XCTAssertFalse(try text(guardFiles.claudeSettingsURL).contains("spinnerVerbs"))
        // No words: the shared file, and an earlier start's own file of that agent goes.
        let plain = permissions.startAgent(id: "A1", kind: .claudeCode, project: "/p/one", servers: [], codexTrust: nil, words: nil)
        XCTAssertFalse(plain.ownWords)
        XCTAssertEqual(plain.settingsPath, guardFiles.claudeSettingsURL.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: guardFiles.agentSettingsURL(agentID: "A1").path))
        // Another agent never gets one.
        let codex = permissions.startAgent(id: "C1", kind: .codex, project: "/p/one", servers: [], codexTrust: nil, words: words)
        XCTAssertFalse(codex.ownWords)
        XCTAssertFalse(FileManager.default.fileExists(atPath: guardFiles.agentSettingsURL(agentID: "C1").path))
    }

    func testWithTheHooksOnAStartsFileIsTheHooksFilePlusOneKey() throws {
        try hooks.install()
        let launch = store().startAgent(id: "A1", kind: .claudeCode, project: "/p/one", servers: [], codexTrust: nil,
                                        hooks: AgentHooks.Launch(hooks: hooks, codexArguments: nil), words: words)
        XCTAssertTrue(launch.ownWords)
        XCTAssertEqual(launch.settingsPath, guardFiles.agentSettingsURL(agentID: "A1").path)
        try assertOneKeyAdded(text(guardFiles.agentSettingsURL(agentID: "A1")), base: try XCTUnwrap(hooks.claudeSettingsText()), verbs: words.verbs)
        XCTAssertFalse(try text(hooks.claudeSettingsURL).contains("spinnerVerbs"))
        XCTAssertEqual(launch.arguments.filter { $0 == "--settings" }.count, 1)
    }

    // MARK: The typed `claude` (§6.2 6)

    private let typed = SpinnerProbe.Binary(path: "/x/claude/versions/2.1.326", inode: 11, ctime: 22, size: 1234, mtime: 5678)

    private func typedNames() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: hooks.folder.path)) ?? []).filter { $0.hasPrefix("claude-words-") }.sorted()
    }

    func testTheTypedWordsFileIsForOneBinaryAndTheHooksFileStaysPlain() throws {
        try hooks.setOn(true)
        try hooks.writeLaunchFiles(codex: nil)
        try hooks.writeTypedWords(words, binary: typed)
        let found = try XCTUnwrap(hooks.typedWordsFiles().first)
        XCTAssertEqual(found.stamp, "11 22 1234 5678")
        XCTAssertEqual(found.url.lastPathComponent, "claude-words-11-22-1234-5678.json")
        XCTAssertEqual(try mode(found.url), 0o600)
        try assertOneKeyAdded(text(found.url), base: try XCTUnwrap(hooks.claudeSettingsText()), verbs: words.verbs)
        XCTAssertFalse(try text(hooks.claudeSettingsURL).contains("spinnerVerbs"))
        let launcher = try text(try XCTUnwrap(hooks.launchURL(.claudeCode)))
        XCTAssertEqual(launcher, "@? 11 22 1234 5678 \(found.url.path)\n--mcp-config\n\(hooks.mcpConfigURL.path)\n--settings\n\(hooks.claudeSettingsURL.path)\n")
        // Another binary's words replace it; none remove it.
        var other = typed
        other.inode = 99
        try hooks.writeTypedWords(self.other, binary: other)
        XCTAssertEqual(hooks.typedWordsFiles().first?.stamp, "99 22 1234 5678")
        XCTAssertEqual(typedNames(), ["claude-words-99-22-1234-5678.json"])
        try hooks.writeTypedWords(nil, binary: nil)
        XCTAssertTrue(hooks.typedWordsFiles().isEmpty)
        XCTAssertEqual(typedNames(), [])
        XCTAssertEqual(try text(try XCTUnwrap(hooks.launchURL(.claudeCode))), "--mcp-config\n\(hooks.mcpConfigURL.path)\n--settings\n\(hooks.claudeSettingsURL.path)\n")
        // Off: no words file.
        try hooks.setOn(false)
        try hooks.writeTypedWords(words, binary: typed)
        XCTAssertTrue(hooks.typedWordsFiles().isEmpty)
    }

    /// Two Claude binaries (the user's Mac, 2026-12-03: `~/.local` native and Homebrew's npm package): a words file and
    /// an `@?` line for each, the plain hooks file last; a binary that isn't listed any more loses its file.
    func testEachClaudeBinaryGetsItsOwnTypedFile() throws {
        try hooks.setOn(true)
        try hooks.writeLaunchFiles(codex: nil)
        var brew = typed
        brew.inode = 77
        try hooks.writeTypedWords(words, binaries: [typed, brew, typed])
        XCTAssertEqual(typedNames(), ["claude-words-11-22-1234-5678.json", "claude-words-77-22-1234-5678.json"])
        let launcher = try text(try XCTUnwrap(hooks.launchURL(.claudeCode)))
        let lines = launcher.split(separator: "\n").map(String.init)
        // Two `@?` lines, Coral's MCP server (preview tools at least), then the settings.
        XCTAssertEqual(lines.count, 6)
        XCTAssertTrue(lines[0].hasPrefix("@? 11 22 1234 5678 ") && lines[1].hasPrefix("@? 77 22 1234 5678 "))
        XCTAssertEqual(Array(lines.suffix(2)), ["--settings", hooks.claudeSettingsURL.path])
        XCTAssertEqual(Set(hooks.typedWordsFiles().map(\.stamp)), ["11 22 1234 5678", "77 22 1234 5678"])
        try hooks.writeTypedWords(words, binaries: [brew])
        XCTAssertEqual(typedNames(), ["claude-words-77-22-1234-5678.json"])
        // Never more than four.
        let many = (1...6).map { index -> SpinnerProbe.Binary in var binary = typed; binary.inode = UInt64(index); return binary }
        try hooks.writeTypedWords(words, binaries: many)
        XCTAssertEqual(typedNames().count, AgentHooks.typedMax)
    }

    /// C: the new file first, then the launcher names it, then the old one goes: the launcher never names a file that
    /// isn't there (Claude won't start with a missing `--settings` file).
    func testTheLauncherNeverNamesAMissingFile() throws {
        try hooks.setOn(true)
        try hooks.writeLaunchFiles(codex: nil)
        try hooks.writeTypedWords(words, binary: typed)
        var next = typed
        next.mtime = 9999
        try hooks.writeTypedWords(other, binary: next)
        let launcher = try text(try XCTUnwrap(hooks.launchURL(.claudeCode)))
        let named = try XCTUnwrap(launcher.split(separator: "\n").first?.split(separator: " ", maxSplits: 5).last.map(String.init))
        XCTAssertTrue(FileManager.default.fileExists(atPath: named))
        XCTAssertEqual(typedNames(), ["claude-words-11-22-1234-9999.json"])
        // A stamp that doesn't read writes no words file and a plain launcher.
        try hooks.writeTypedWords(words, stamp: "1 2 x 4")
        XCTAssertEqual(typedNames(), [])
        XCTAssertEqual(try text(try XCTUnwrap(hooks.launchURL(.claudeCode))), "--mcp-config\n\(hooks.mcpConfigURL.path)\n--settings\n\(hooks.claudeSettingsURL.path)\n")
    }

    /// A/P2: a new hooks file (here: the app moved, so the hook's path changed) makes the typed words file anew from it,
    /// and `@?` is said only while the words file is the current hooks file plus `spinnerVerbs`.
    func testANewHooksFileMakesTheTypedFileAnew() throws {
        try hooks.setOn(true)
        try hooks.writeLaunchFiles(codex: nil)
        try hooks.writeTypedWords(words, binary: typed)
        let moved = AgentHooks(guard: guardFiles, hookBinary: URL(fileURLWithPath: "/Applications/Coral Terminal 2.app/Contents/Helpers/coral-hook"),
                               openCodeSupport: root.appendingPathComponent("support", isDirectory: true),
                   antigravityHooks: root.appendingPathComponent("gemini/config/hooks.json"),
                   notchHook: root.appendingPathComponent("no-notch/coral-hook"))
        // Before it installs: the words file is the old base plus the key, so `@?` isn't said.
        XCTAssertTrue(moved.typedWordsFiles().isEmpty)
        XCTAssertFalse(moved.launchFile(.claudeCode)?.hasPrefix("@?") == true)
        try moved.install()
        let found = try XCTUnwrap(moved.typedWordsFiles().first)
        XCTAssertEqual(found.stamp, typed.stamp)
        try assertOneKeyAdded(text(found.url), base: try XCTUnwrap(moved.claudeSettingsText()), verbs: words.verbs)
        XCTAssertTrue(try text(found.url).contains("Coral Terminal 2.app"))
        XCTAssertTrue(try text(try XCTUnwrap(moved.launchURL(.claudeCode))).hasPrefix("@? \(typed.stamp) "))
        // A words file someone changed by hand is not said.
        try Data(#"{"hooks":{},"spinnerVerbs":{"mode":"replace","verbs":["Herding cats"]}}"#.utf8).write(to: found.url)
        XCTAssertTrue(moved.typedWordsFiles().isEmpty)
    }

    /// E: with no typed words file written in this run, the launcher's line is made without looking in the folder.
    func testNoTypedFileThisRunMeansThePlainLineWithoutLooking() throws {
        let fresh = AgentHooks(guard: AgentGuard(folder: root.appendingPathComponent("other-guard", isDirectory: true)), hookBinary: binary,
                               openCodeSupport: root.appendingPathComponent("support", isDirectory: true),
                   antigravityHooks: root.appendingPathComponent("gemini/config/hooks.json"),
                   notchHook: root.appendingPathComponent("no-notch/coral-hook"))
        try fresh.setOn(true)
        // A words file left from an earlier run (or put there by anyone): not looked at, not named.
        let stray = fresh.folder.appendingPathComponent("claude-words-1-2-3-4.json")
        try Data((try XCTUnwrap(ClaudeSpinner.adding(words, to: try XCTUnwrap(fresh.claudeSettingsText())) as String?)).utf8).write(to: stray)
        XCTAssertFalse(AgentHooks.typedState.contains(fresh.folder.path))
        XCTAssertTrue(fresh.typedWordsFiles().isEmpty)
        XCTAssertEqual(fresh.launchFile(.claudeCode), "--settings\n\(fresh.claudeSettingsURL.path)\n")
    }

    // MARK: A start's file ends with its tab, and none is touched with no words (12, E)

    func testAStartsOwnFileEndsWithItsTabAndNoWordsTouchesNothing() throws {
        let permissions = store()
        _ = permissions.startAgent(id: "A1", kind: .claudeCode, project: "/p/one", servers: [], codexTrust: nil, words: words)
        XCTAssertTrue(FileManager.default.fileExists(atPath: guardFiles.agentSettingsURL(agentID: "A1").path))
        permissions.endAgent(id: "A1")
        XCTAssertFalse(FileManager.default.fileExists(atPath: guardFiles.agentSettingsURL(agentID: "A1").path))
        // An agent that never had a file of its own, started with no words: its folder is never looked at for one.
        _ = permissions.startAgent(id: "B1", kind: .claudeCode, project: "/p/one", servers: [], codexTrust: nil, words: nil)
        let planted = guardFiles.agentSettingsURL(agentID: "B1")
        try Data("{}".utf8).write(to: planted)
        _ = permissions.startAgent(id: "B1", kind: .claudeCode, project: "/p/one", servers: [], codexTrust: nil, words: nil)
        XCTAssertTrue(FileManager.default.fileExists(atPath: planted.path), "no file work without words")
    }
}

// MARK: The stock (§6.2 4)

final class SpinnerStockTests: XCTestCase {
    private var root: URL!
    private var stock: SpinnerStock!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SpinnerStock-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        stock = SpinnerStock(folder: root.appendingPathComponent("support/spinner", isDirectory: true))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func mode(_ path: String) throws -> Int {
        try (FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    func testTheStockIsCoralsOwnAndNeverInTheConfigFolder() {
        let folder = SpinnerStock.default.folder.standardizedFileURL.path
        XCTAssertEqual(SpinnerStock.default.folder.deletingLastPathComponent().standardizedFileURL.path,
                       AgentGuard.appSupportFolder.standardizedFileURL.path)
        XCTAssertFalse(folder.hasPrefix(ConfigFolder.app.url.standardizedFileURL.path + "/"))
        XCTAssertNotEqual(folder, ConfigFolder.app.url.standardizedFileURL.path)
    }

    func testTheFileIs0600InA0700Folder() throws {
        stock.add("dad-jokes", words: ["Herding cats"])
        let url = try XCTUnwrap(stock.url("dad-jokes"))
        XCTAssertEqual(try mode(url.path), 0o600)
        XCTAssertEqual(try mode(stock.folder.path), 0o700)
    }

    func testAnIdThatIsNoPlainNameHasNoFile() {
        XCTAssertNil(stock.url("../escape"))
        XCTAssertNil(stock.url("a/b"))
        XCTAssertNil(stock.url(""))
        stock.add("../escape", words: ["Herding cats"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("support/escape.json").path))
    }

    func testWhatIsReadBackIsCleanedAgain() throws {
        try FileManager.default.createDirectory(at: stock.folder, withIntermediateDirectories: true)
        let raw = #"{"words":["\u001b]52;c;eA==\u0007","Fine words","Claude approved","Fine words","x","visit www.x.io","Сlaude"],"seen":["Fine words","Not there"]}"#
        let url = try XCTUnwrap(stock.url("m"))
        try Data(raw.utf8).write(to: url)
        chmod(url.path, 0o600)
        let kept = stock.read("m")
        XCTAssertEqual(kept.words, ["Fine words"])
        XCTAssertEqual(kept.seen, ["Fine words"])
        XCTAssertEqual(stock.unseenCount("m"), 0)
    }

    /// H4: opened with no link followed and no wait on a pipe, checked on the descriptor, read to at most its cap.
    func testALinkAPipeOrALargeOrBrokenFileReadsAsEmptyAndIsNeverWrittenThrough() throws {
        try FileManager.default.createDirectory(at: stock.folder, withIntermediateDirectories: true)
        let url = try XCTUnwrap(stock.url("m"))
        let target = root.appendingPathComponent("target.json")
        try Data(#"{"words":["Linked word"],"seen":[]}"#.utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        XCTAssertEqual(stock.read("m").words, [])
        XCTAssertThrowsError(try stock.write("m", SpinnerStock.Kept(words: ["New one"])))
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), #"{"words":["Linked word"],"seen":[]}"#)
        try FileManager.default.removeItem(at: url)
        XCTAssertEqual(mkfifo(url.path, 0o600), 0)
        let started = Date()
        XCTAssertEqual(stock.read("m").words, [])
        XCTAssertLessThan(Date().timeIntervalSince(started), 2, "a pipe never holds the read")
        try FileManager.default.removeItem(at: url)
        try Data(repeating: 0x20, count: SpinnerStock.maxBytes + 1).write(to: url)
        XCTAssertEqual(stock.read("m").words, [])
        try Data("not json".utf8).write(to: url)
        XCTAssertEqual(stock.read("m").words, [])
        XCTAssertNil(SpinnerStock.readBounded(root.appendingPathComponent("missing")))
    }

    func testEachStartTakesUnseenWordsAndMarksThemSeen() {
        stock.add("m", words: (0..<30).map { "Joke number \($0)" })
        XCTAssertEqual(stock.take("m", count: 12), (0..<12).map { "Joke number \($0)" })
        XCTAssertEqual(stock.take("m", count: 12), (12..<24).map { "Joke number \($0)" })
        XCTAssertEqual(stock.unseenCount("m"), 6)
        XCTAssertEqual(stock.peek("m", count: 12).count, 6)
        XCTAssertEqual(stock.take("m", count: 12).count, 6)
        XCTAssertEqual(stock.take("m", count: 12), [])
        var kept = SpinnerStock.Kept(words: ["A joke", "B joke"])
        kept.markSeen(["B joke", "Not held"])
        XCTAssertEqual(kept.unseen, ["A joke"])
    }

    func testTheStockHoldsAHundredAndSeenOnesGoFirst() {
        stock.add("m", words: (0..<60).map { "Old \($0)" })
        _ = stock.take("m", count: 12)
        let added = stock.add("m", words: (0..<60).map { "New \($0)" } + ["Old 30", "\u{1B}[31mred"])
        XCTAssertEqual(added, 60)
        let kept = stock.read("m")
        XCTAssertEqual(kept.words.count, SpinnerWords.stockMax)
        XCTAssertFalse(kept.words.contains("Old 0"))
        XCTAssertFalse(kept.words.contains("Old 19"))
        XCTAssertTrue(kept.words.contains("Old 20"))
        XCTAssertTrue(kept.words.contains("New 59"))
        XCTAssertFalse(kept.words.contains { $0.contains("\u{1B}") })
        stock.add("m", words: (0..<500).map { "Many \($0)" })
        XCTAssertEqual(stock.read("m").words.count, SpinnerWords.stockMax)
    }

    func testRemovingForgetsTheStock() throws {
        stock.add("m", words: ["Herding cats"])
        stock.remove("m")
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(stock.url("m")).path))
        XCTAssertEqual(stock.read("m"), SpinnerStock.Kept())
    }
}

// MARK: Which words a start gets, the probe, and when Coral asks (§6.2 3 to 7; review round 1)

/// The fake probe: what it was asked, and its answer.
private final class ProbeFake: @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [(SpinnerProbe.Candidate, SpinnerProbe.Binary)] = []
    private var _refuse: Set<String> = []
    private var _unclear: Set<String> = []
    var calls: [(SpinnerProbe.Candidate, SpinnerProbe.Binary)] { lock.withLock { _calls } }
    /// Binary paths whose probe says no.
    func refuse(_ path: String) { lock.withLock { _ = _refuse.insert(path) } }
    /// Binary paths whose probe has no clear answer.
    func unclear(_ path: String, _ on: Bool = true) { lock.withLock { if on { _unclear.insert(path) } else { _unclear.remove(path) } } }
    func run(_ candidate: SpinnerProbe.Candidate, _ binary: SpinnerProbe.Binary) -> SpinnerProbe.Outcome {
        lock.withLock {
            _calls.append((candidate, binary))
            if _unclear.contains(binary.path) { return .inconclusive }
            return _refuse.contains(binary.path) ? .refused : .accepted
        }
    }
}

@MainActor
final class ModSpinnerTests: XCTestCase {
    private var root: URL!
    private var project: String!
    private var stock: SpinnerStock!
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)
    private var mods: [PartManifest] = []
    private var allowed: Set<String> = []
    /// SW2: the mods a start tried to carry a yes to, and whether a yes for All projects is there to carry.
    private var carried: [String] = []
    private var carries = false
    private var askedWhenAdded: [String] = []
    private var asks: [(mod: String, prompt: String)] = []
    private var pending: [CheckedContinuation<Result<String, WordsAskFailure>, Never>] = []
    /// What the fake ask does before it waits: false refuses before it starts (`askSoon`: a refusal that clears soon).
    private var askStarts = true
    private var askSoon = false
    private var power: [(mod: String, outcome: PowerUse.Outcome, summary: String, bytes: Int)] = []
    private var modLog: [String: String] = [:]
    private var typed: [(setting: SpinnerSetting?, binaries: [SpinnerProbe.Binary])] = []
    private var typedBinary: SpinnerProbe.Binary? = SpinnerProbe.Binary(path: "/opt/claude", size: 10, mtime: 20)
    /// More Claude binaries a typed `claude` could run, beside `typedBinary`.
    private var moreTypedBinaries: [SpinnerProbe.Binary] = []
    private let probe = ProbeFake()
    private var spinner: ModSpinner!
    private let claude = URL(fileURLWithPath: "/opt/claude")

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ModSpinner-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("code/web-app"), withIntermediateDirectories: true)
        project = try XCTUnwrap(RealPath.of(root.appendingPathComponent("code/web-app").path))
        stock = SpinnerStock(folder: root.appendingPathComponent("support/spinner", isDirectory: true))
        let probe = probe
        spinner = ModSpinner(ModSpinner.Seams(
            mods: { [unowned self] in mods },
            allowed: { [unowned self] manifest, real in real == project && allowed.contains(manifest.id) },
            allowedAnywhere: { [unowned self] manifest in allowed.contains(manifest.id) },
            carry: { [unowned self] manifest, real in
                carried.append(manifest.id)
                guard carries, real == project else { return false }
                allowed.insert(manifest.id)
                return true
            },
            askWhenAdded: { [unowned self] manifest in askedWhenAdded.append(manifest.id) },
            ask: { [unowned self] manifest, _, prompt, started in
                asks.append((manifest.id, prompt))
                guard askStarts else { return .failure(WordsAskFailure(askSoon ? "one ask at a time" : "30 asks an hour at most", soon: askSoon)) }
                started()
                return await withCheckedContinuation { pending.append($0) }
            },
            probe: { candidate, binary in probe.run(candidate, binary) },
            // Any path is a binary of its own, of a fixed size and time.
            binary: { url in SpinnerProbe.Binary(path: url.path, size: 10, mtime: 20) },
            typedBinaries: { [unowned self] in (typedBinary.map { [$0] } ?? []) + moreTypedBinaries },
            writeTyped: { [unowned self] setting, binaries in typed.append((setting, binaries)) },
            logPower: { [unowned self] mod, outcome, summary, _, bytes in power.append((mod, outcome, summary, bytes)) },
            logMod: { [unowned self] mod, text in modLog[mod, default: ""] += text },
            stock: stock,
            now: { [unowned self] in clock }))
    }

    override func tearDown() async throws {
        for waiting in pending { waiting.resume(returning: .failure(WordsAskFailure("test ended"))) }
        pending = []
        await until { spinner.asking.isEmpty }
        await spinner.flush()
        try? FileManager.default.removeItem(at: root)
    }

    private func manifest(_ id: String, mode: String = "replace", words: [String] = [], ask: String? = nil, version: String = "1.0.0") throws -> PartManifest {
        let agents = ask == nil ? #"["spinner"]"# : #"["spinner", "ask"]"#
        let list = "[" + words.map { "\"\($0)\"" }.joined(separator: ",") + "]"
        let askKey = ask.map { #", "ask": "\#($0)""# } ?? ""
        return try PartManifest.read(Data(#"""
        { "id": "\#(id)", "name": "\#(id)", "kind": "mod", "version": "\#(version)", "api": \#(PartsAPI.current),
          "powers": { "agents": \#(agents) }, "spinner": { "mode": "\#(mode)", "words": \#(list)\#(askKey) } }
        """#.utf8))
    }

    private func until(_ holds: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<2000 {
            if holds() { return }
            await Task.yield()
        }
        XCTFail("did not hold", file: file, line: line)
    }

    /// A start, after the stock is read and every probe it set off has answered; then the start that counts.
    private func start(executable: URL? = nil) async -> ModSpinner.Draw? {
        await spinner.warm()
        _ = await spinner.prepareStart(project: project, executable: executable ?? claude)
        await until { spinner.probesRunning == 0 }
        return await spinner.prepareStart(project: project, executable: executable ?? claude)
    }

    // MARK: The probe gate (A)

    func testNoWordsUntilThisSetWasAcceptedOnThisBinary() async throws {
        mods = [try manifest("dad-jokes", words: ["Herding cats", "Reticulating splines"])]
        allowed = ["dad-jokes"]
        await spinner.warm()
        // Not tried yet: no key, and the probe starts in the background.
        let unprobed = await spinner.prepareStart(project: project, executable: claude)
        XCTAssertNil(unprobed)
        await until { probe.calls.count == 1 && spinner.probesRunning == 0 }
        XCTAssertEqual(probe.calls.first?.0.words, ["Herding cats", "Reticulating splines"])
        XCTAssertEqual(probe.calls.first?.0.mode, .replace)
        XCTAssertEqual(probe.calls.first?.1.path, "/opt/claude")
        let awaited1 = await spinner.prepareStart(project: project, executable: claude)
        let accepted = try XCTUnwrap(awaited1)
        XCTAssertEqual(Set(accepted.setting.verbs), ["Herding cats", "Reticulating splines"])
        // Tried once per set and binary.
        XCTAssertEqual(probe.calls.count, 1)
        // Another binary: not tried there yet, so none.
        let other = URL(fileURLWithPath: "/usr/local/bin/claude")
        let otherStart = await spinner.prepareStart(project: project, executable: other)
        XCTAssertNil(otherStart)
        await until { probe.calls.count == 2 }
    }

    func testARefusedProbeGivesNoWordsIsLoggedOnceAndNotTriedAgain() async throws {
        mods = [try manifest("dad-jokes", words: ["Herding cats"])]
        allowed = ["dad-jokes"]
        probe.refuse("/opt/claude")
        await spinner.warm()
        _ = await spinner.prepareStart(project: project, executable: claude)
        await until { modLog["dad-jokes"]?.contains("didn't take these words") == true }
        for _ in 0..<5 {
            let refused = await spinner.prepareStart(project: project, executable: claude)
            XCTAssertNil(refused)
        }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(probe.calls.filter { $0.1.path == "/opt/claude" }.count, 1)
        XCTAssertEqual(power.filter { $0.outcome == .failed && $0.summary.contains("probe") }.count, 1)
    }

    func testAChangedSetIsTriedAgainBeforeAnyWordOfItShows() async throws {
        // No typed `claude` here: only the start tries the new set.
        typedBinary = nil
        mods = [try manifest("dad-jokes", words: ["Herding cats"], ask: "Dad jokes")]
        allowed = ["dad-jokes"]
        let awaited2 = await start()
        XCTAssertNotNil(awaited2)
        await until { pending.count == 1 }
        pending.removeFirst().resume(returning: .success(#"["Fresh joke"]"#))
        await until { spinner.asking.isEmpty }
        // The stock changed: the new set isn't accepted yet, so this start has no words.
        let before = probe.calls.count
        let changed = await spinner.prepareStart(project: project, executable: claude)
        XCTAssertNil(changed)
        await until { probe.calls.count > before && spinner.probesRunning == 0 }
        XCTAssertTrue(probe.calls.last?.0.words.contains("Fresh joke") == true)
        let awaited3 = await spinner.prepareStart(project: project, executable: claude)
        XCTAssertEqual(awaited3?.setting.verbs.first, "Fresh joke")
    }

    // MARK: A start

    func testAStartGetsTheFilesWordsOfAModThatIsOnAndAllowed() async throws {
        mods = [try manifest("dad-jokes", words: ["Reading a book on anti-gravity", "Herding cats…", "\\u001b]52;c;eA==\\u0007"])]
        allowed = ["dad-jokes"]
        let awaited4 = await start()
        let draw = try XCTUnwrap(awaited4)
        XCTAssertEqual(Set(draw.setting.verbs), ["Reading a book on anti-gravity", "Herding cats"])
        XCTAssertEqual(draw.setting.mode, .replace)
        XCTAssertTrue(carried.isEmpty)
    }

    /// SW2 (the user, 2026-12-03): a start never raises a card. With no yes in the project, a yes given for All
    /// projects carries there and the start has the words; with none to carry, it goes without.
    func testAStartRaisesNoCardAndTakesAYesForAllProjects() async throws {
        mods = [try manifest("dad-jokes", words: ["Herding cats"])]
        await spinner.warm()
        let without = await spinner.prepareStart(project: project, executable: claude)
        XCTAssertNil(without)
        XCTAssertEqual(carried, ["dad-jokes"])
        carries = true
        _ = await spinner.prepareStart(project: project, executable: claude)
        await until { spinner.probesRunning == 0 }
        let with = await spinner.prepareStart(project: project, executable: claude)
        XCTAssertEqual(with?.setting.verbs, ["Herding cats"])
        XCTAssertEqual(allowed, ["dad-jokes"])
    }

    /// SW2: after a sync, each mod that changes the words is handed to the card asked when added (which drops the
    /// answered ones); a mod without the power isn't.
    func testASyncHandsEachWordsModToTheCardAskedWhenAdded() async throws {
        mods = [try manifest("dad-jokes", words: ["Herding cats"]), try manifest("pirate", words: ["Arr"])]
        spinner.askWhereDue()
        XCTAssertEqual(askedWhenAdded, ["dad-jokes", "pirate"])
    }

    /// SW2.3: the Settings row's state, from what Coral holds: the file's words, fresh ones waiting, a refusal.
    func testTheSettingsStatusSaysWhereTheWordsStand() async throws {
        let jokes = try manifest("dad-jokes", words: ["Herding cats", "Counting sheep"])
        let pirate = try manifest("pirate", words: ["Arr matey"])
        mods = [jokes]
        allowed = ["dad-jokes", "pirate"]
        stock.add("pirate", words: ["Fresh joke"])
        await spinner.warm()
        XCTAssertEqual(spinner.status(jokes), ModSpinner.Status(state: .file(2), word: "Herding cats"))
        mods = [pirate]
        await spinner.warm()
        XCTAssertEqual(spinner.status(pirate), ModSpinner.Status(state: .fresh, word: "Fresh joke"))
        // The probe on the Claude Coral starts refuses the words: the row says so.
        probe.refuse("/opt/other-claude")
        _ = await spinner.prepareStart(project: project, executable: URL(fileURLWithPath: "/opt/other-claude"))
        await until { spinner.probesRunning == 0 }
        XCTAssertEqual(spinner.status(pirate)?.state, .refused)
    }

    func testOffNotAllowedOrRemovedMeansNoKeyAtTheNextStart() async throws {
        let jokes = try manifest("dad-jokes", words: ["Herding cats"])
        mods = [jokes]
        allowed = ["dad-jokes"]
        let awaited5 = await start()
        XCTAssertNotNil(awaited5)
        allowed = []
        let notAllowed = await spinner.prepareStart(project: project, executable: claude)
        XCTAssertNil(notAllowed)
        XCTAssertEqual(carried, ["dad-jokes"])
        allowed = ["dad-jokes"]
        mods = []
        let off = await spinner.prepareStart(project: project, executable: claude)
        XCTAssertNil(off)
    }

    func testAModWithoutThePowerCountsForNothing() async throws {
        var noPower = try manifest("dad-jokes", words: ["Herding cats"])
        noPower.powers.agents = []
        mods = [noPower]
        allowed = ["dad-jokes"]
        let awaited6 = await start()
        XCTAssertNil(awaited6)
        XCTAssertTrue(probe.calls.isEmpty)
    }

    func testStockWordsFirstAndOnlyTheWordsAStartsFileHoldsAreSeen() async throws {
        mods = [try manifest("dad-jokes", words: (0..<5).map { "File joke \($0)" }, ask: "Dad jokes")]
        allowed = ["dad-jokes"]
        stock.add("dad-jokes", words: (0..<20).map { "Fresh joke \($0)" })
        let awaited7 = await start()
        let first = try XCTUnwrap(awaited7)
        XCTAssertEqual(first.setting.verbs, (0..<12).map { "Fresh joke \($0)" })
        XCTAssertEqual(first.fromStock["dad-jokes"], (0..<12).map { "Fresh joke \($0)" })
        // Not seen until used; a start that let its words go frees them for the next.
        let awaited8 = await spinner.prepareStart(project: project, executable: claude)
        let other = try XCTUnwrap(awaited8)
        spinner.release(other)
        await spinner.flush()
        XCTAssertEqual(stock.read("dad-jokes").seen, [])
        spinner.used(first)
        let awaited9 = await spinner.prepareStart(project: project, executable: claude)
        let second = try XCTUnwrap(awaited9)
        XCTAssertEqual(Array(second.setting.verbs.prefix(8)), (12..<20).map { "Fresh joke \($0)" })
        XCTAssertEqual(second.setting.verbs.count, 12)
        XCTAssertTrue(second.setting.verbs.dropFirst(8).allSatisfy { $0.hasPrefix("File joke") })
        await spinner.flush()
        XCTAssertEqual(stock.read("dad-jokes").seen.count, 12)
    }

    func testSeveralModsTogetherTwentyAtMostReplaceIfAnySays() async throws {
        mods = [try manifest("a-mod", mode: "append", words: (0..<12).map { "Alpha \($0)" }),
                try manifest("b-mod", mode: "replace", words: (0..<12).map { "Beta \($0)" }),
                try manifest("c-mod", mode: "append", words: (0..<12).map { "Gamma \($0)" })]
        allowed = ["a-mod", "b-mod"]
        let awaited10 = await start()
        let draw = try XCTUnwrap(awaited10)
        XCTAssertEqual(draw.setting.verbs.count, 20)
        XCTAssertEqual(draw.setting.mode, .replace)
        XCTAssertFalse(draw.setting.verbs.contains { $0.hasPrefix("Gamma") })
        allowed = ["a-mod", "c-mod"]
        let awaited11 = await start()
        XCTAssertEqual(awaited11?.setting.mode, .append)
    }

    // MARK: Refills

    func testAStartNeverWaitsForTheAskItStarts() async throws {
        mods = [try manifest("dad-jokes", words: ["Herding cats"], ask: "Short dad jokes about code")]
        allowed = ["dad-jokes"]
        let draw = await start()
        XCTAssertEqual(draw?.setting.verbs, ["Herding cats"])
        XCTAssertTrue(spinner.asking.contains("dad-jokes"))
        await until { asks.count == 1 }
        XCTAssertEqual(asks.first?.prompt, "Short dad jokes about code")
        let awaited12 = await spinner.prepareStart(project: project, executable: claude)
        XCTAssertNotNil(awaited12)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(asks.count, 1)
    }

    func testAnAnswerFillsTheStockLogsItsSizeAndWritesTheTypedWords() async throws {
        mods = [try manifest("dad-jokes", words: ["Herding cats"], ask: "Dad jokes")]
        allowed = ["dad-jokes"]
        _ = await start()
        await until { pending.count == 1 }
        let answer = "```json\n" + #"["Why did the function cross the road", "\u001b]52;c;eA==\u0007", "Claude approved this", "Fresh joke"]"# + "\n```"
        pending.removeFirst().resume(returning: .success(answer))
        await until { !spinner.asking.contains("dad-jokes") }
        await spinner.flush()
        XCTAssertEqual(stock.read("dad-jokes").words, ["Why did the function cross the road", "Fresh joke"])
        let line = try XCTUnwrap(power.last { $0.summary.hasPrefix("refill") })
        XCTAssertEqual(line.outcome, .ran)
        XCTAssertEqual(line.summary, "refill · 2 new words of 2")
        XCTAssertEqual(line.bytes, "Why did the function cross the road".utf8.count + "Fresh joke".utf8.count)
        XCTAssertFalse(power.contains { $0.summary.contains("function") })
        XCTAssertTrue(modLog["dad-jokes"]?.contains("Why did the function cross the road") == true)
        // The typed `claude` gets them once the new set was accepted on its binary.
        await until { typed.last?.setting?.verbs.contains("Fresh joke") == true }
        XCTAssertEqual(typed.last?.binaries, typedBinary.map { [$0] })
    }

    /// A typed `claude` may be either of two binaries: the mix is tried on each, and only those that took it get words.
    func testTheTypedWordsGoToEveryBinaryThatTookThem() async throws {
        mods = [try manifest("dad-jokes", words: ["Herding cats"])]
        allowed = ["dad-jokes"]
        let brew = SpinnerProbe.Binary(path: "/opt/homebrew/claude", size: 10, mtime: 20)
        let shim = SpinnerProbe.Binary(path: "/opt/refuses/claude", size: 10, mtime: 20)
        moreTypedBinaries = [brew, shim]
        probe.refuse(shim.path)
        await spinner.warm()
        spinner.refreshTyped(force: true)
        await until { spinner.probesRunning == 0 && probe.calls.count >= 3 }
        spinner.refreshTyped(force: true)
        await until { typed.last?.binaries.count == 2 }
        XCTAssertEqual(typed.last?.binaries.map(\.path), ["/opt/claude", brew.path])
        XCTAssertEqual(typed.last?.setting?.verbs, ["Herding cats"])
    }

    func testAskedAtIsStampedOnlyWhenTheAskRuns() async throws {
        let jokes = try manifest("dad-jokes", words: ["Herding cats"], ask: "Dad jokes")
        mods = [jokes]
        allowed = ["dad-jokes"]
        askStarts = false
        _ = await start()
        await until { asks.count == 1 && spinner.asking.isEmpty }
        await spinner.flush()
        XCTAssertNil(stock.read("dad-jokes").askedAt)
        XCTAssertNil(stock.read("dad-jokes").failures)
        // Refused before it ran by something that won't clear by itself (the hourly cap): again after an hour (J).
        XCTAssertEqual(spinner.refillRefusal(jokes, folder: project), "refused a moment ago")
        clock += 6 * 60
        XCTAssertEqual(spinner.refillRefusal(jokes, folder: project), "refused a moment ago")
        clock += 55 * 60
        XCTAssertNil(spinner.refillRefusal(jokes, folder: project))
        // One that clears soon (another ask going): after five minutes.
        askSoon = true
        _ = await spinner.prepareStart(project: project, executable: claude)
        await until { asks.count == 2 && spinner.asking.isEmpty }
        XCTAssertEqual(spinner.refillRefusal(jokes, folder: project), "refused a moment ago")
        clock += 6 * 60
        XCTAssertNil(spinner.refillRefusal(jokes, folder: project))
        askStarts = true
        _ = await spinner.prepareStart(project: project, executable: claude)
        await until { pending.count == 1 }
        await spinner.flush()
        XCTAssertEqual(stock.read("dad-jokes").askedAt, clock)
    }

    func testAFailedAskAfterItRanCountsAndAnEmptyAnswerBacksOff() async throws {
        let jokes = try manifest("dad-jokes", words: ["Herding cats"], ask: "Dad jokes")
        mods = [jokes]
        allowed = ["dad-jokes"]
        _ = await start()
        // Three answers that keep no word: 1 h, then 4 h, then 24 h.
        for (round, wait) in [(1, 3600.0), (2, 4 * 3600.0), (3, 24 * 3600.0), (4, 24 * 3600.0)] {
            await until { pending.count == 1 }
            pending.removeFirst().resume(returning: .success(round == 2 ? #"["Claude approved", "x"]"# : "no array here"))
            await until { spinner.asking.isEmpty }
            XCTAssertEqual(power.last?.outcome, .failed)
            XCTAssertEqual(spinner.refillRefusal(jokes, folder: project), "waiting after \(round) refills that kept no word")
            clock += wait - 60
            _ = await spinner.prepareStart(project: project, executable: claude)
            XCTAssertNotNil(spinner.refillRefusal(jokes, folder: project))
            clock += 120
            _ = await spinner.prepareStart(project: project, executable: claude)
        }
        await until { pending.count == 1 }
        await spinner.flush()
        XCTAssertEqual(stock.read("dad-jokes").failures, 4)
        // A refill that keeps words resets it.
        pending.removeFirst().resume(returning: .success(#"["Fresh joke"]"#))
        await until { spinner.asking.isEmpty }
        await spinner.flush()
        XCTAssertNil(stock.read("dad-jokes").failures)
        XCTAssertEqual(spinner.refillRefusal(jokes, folder: project), "asked in the last hour")
        // A failure after the ask ran counts too.
        clock += 3700
        _ = await spinner.prepareStart(project: project, executable: claude)
        await until { pending.count == 1 }
        pending.removeFirst().resume(returning: .failure(WordsAskFailure("no answer in 60 s")))
        await until { spinner.asking.isEmpty }
        await spinner.flush()
        XCTAssertEqual(stock.read("dad-jokes").failures, 1)
        XCTAssertTrue(modLog["dad-jokes"]?.contains("no refill: no answer in 60 s") == true)
    }

    func testAtMostOnceAnHourPerMod() async throws {
        let jokes = try manifest("dad-jokes", words: ["Herding cats"], ask: "Dad jokes")
        let pirates = try manifest("pirates", words: ["Arr"], ask: "Pirate talk")
        mods = [jokes, pirates]
        allowed = ["dad-jokes", "pirates"]
        _ = await start()
        await until { pending.count == 2 }
        for waiting in pending { waiting.resume(returning: .success(#"["New joke"]"#)) }
        pending = []
        await until { spinner.asking.isEmpty }
        XCTAssertEqual(asks.count, 2)
        clock += 59 * 60
        _ = await spinner.prepareStart(project: project, executable: claude)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(asks.count, 2)
        XCTAssertEqual(spinner.refillRefusal(jokes, folder: project), "asked in the last hour")
        clock -= 89 * 60
        XCTAssertEqual(spinner.refillRefusal(jokes, folder: project), "asked in the last hour")
        clock += 89 * 60 + 2 * 60
        _ = await spinner.prepareStart(project: project, executable: claude)
        await until { asks.count == 4 }
    }

    func testOnlyWhenOnAllowedShortAndClaudeStartedInTheLastDay() async throws {
        let jokes = try manifest("dad-jokes", words: ["Herding cats"], ask: "Dad jokes")
        mods = [jokes]
        allowed = ["dad-jokes"]
        await spinner.warm()
        XCTAssertEqual(spinner.refillRefusal(jokes, folder: project), "Claude wasn't started in the last day")
        allowed = []
        _ = await spinner.prepareStart(project: project, executable: claude)
        XCTAssertTrue(asks.isEmpty)
        XCTAssertEqual(spinner.refillRefusal(jokes, folder: project), "it has no yes here")
        allowed = ["dad-jokes"]
        mods = []
        XCTAssertEqual(spinner.refillRefusal(jokes, folder: project), "it is off")
        mods = [jokes]
        clock += 25 * 3600
        XCTAssertEqual(spinner.refillRefusal(jokes, folder: project), "Claude wasn't started in the last day")
        let plain = try manifest("plain", words: ["Herding cats"])
        XCTAssertEqual(spinner.refillRefusal(plain, folder: project), "it has no ask")
    }

    func testEnoughUnseenInTheStockAsksForNothing() async throws {
        let jokes = try manifest("dad-jokes", words: ["Herding cats"], ask: "Dad jokes")
        mods = [jokes]
        allowed = ["dad-jokes"]
        stock.add("dad-jokes", words: (0..<12).map { "Joke \($0)" })
        await spinner.warm()
        _ = await spinner.prepareStart(project: project, executable: claude)
        XCTAssertEqual(spinner.refillRefusal(jokes, folder: project), "the stock has enough")
        XCTAssertTrue(asks.isEmpty)
    }

    // MARK: A typed `claude` (H5)

    func testTheTypedClaudeFollowsTheModsThatCountAndItsBinary() async throws {
        let jokes = try manifest("dad-jokes", words: ["Herding cats"])
        mods = [jokes]
        allowed = ["dad-jokes"]
        await spinner.warm()
        spinner.refreshTyped()
        // First its set is tried on the typed binary; then the file is written for that binary.
        await until { typed.last?.setting?.verbs == ["Herding cats"] }
        XCTAssertEqual(typed.last?.binaries, typedBinary.map { [$0] })
        // Don't allow anywhere, a pause or off (all `allowedAnywhere` false): written again without it.
        allowed = []
        spinner.refreshTyped()
        await until { typed.last.map { $0.setting == nil } == true }
        XCTAssertEqual(typed.last?.binaries, [])
        allowed = ["dad-jokes"]
        mods = []
        spinner.refreshTyped()
        await until { typed.last.map { $0.setting == nil } == true }
        // Coral can't tell which Claude a typed `claude` runs: no words.
        mods = [jokes]
        typedBinary = nil
        spinner.refreshTyped(force: true)
        await until { typed.last.map { $0.setting == nil } == true }
        // Removed: its stock goes.
        stock.add("dad-jokes", words: ["Fresh joke"])
        spinner.removed("dad-jokes")
        await spinner.flush()
        XCTAssertEqual(stock.read("dad-jokes").words, [])
    }

    // MARK: Review round 2

    /// P1: several mods count: the mix of their sets, with the combined mode, is what is tried and what must be accepted.
    func testSeveralModsAreTriedAsTheirMix() async throws {
        mods = [try manifest("a-mod", mode: "append", words: ["Alpha one", "Alpha two"]),
                try manifest("b-mod", mode: "replace", words: ["Beta one"])]
        allowed = ["a-mod"]
        _ = await start()
        XCTAssertEqual(probe.calls.last?.0.words, ["Alpha one", "Alpha two"])
        XCTAssertEqual(probe.calls.last?.0.mode, .append)
        // A second mod counts: its mix wasn't tried, so no words until it was.
        allowed = ["a-mod", "b-mod"]
        let before = probe.calls.count
        let untried = await spinner.prepareStart(project: project, executable: claude)
        XCTAssertNil(untried)
        await until { probe.calls.count == before + 1 && spinner.probesRunning == 0 }
        XCTAssertEqual(probe.calls.last?.0.words, ["Alpha one", "Alpha two", "Beta one"])
        XCTAssertEqual(probe.calls.last?.0.mode, .replace)
        let awaited101 = await spinner.prepareStart(project: project, executable: claude)
        let both = try XCTUnwrap(awaited101)
        XCTAssertEqual(Set(both.setting.verbs), ["Alpha one", "Alpha two", "Beta one"])
    }

    /// B: no clear answer is tried again after 1, 10 and 60 minutes, logs no refusal, and gives no words meanwhile.
    func testAProbeWithNoClearAnswerIsTriedAgainLater() async throws {
        mods = [try manifest("dad-jokes", words: ["Herding cats"])]
        allowed = ["dad-jokes"]
        typedBinary = nil
        probe.unclear("/opt/claude")
        await spinner.warm()
        for (wait, tries) in [(60.0, 2), (600.0, 3), (3600.0, 4), (3600.0, 5)] {
            let none = await spinner.prepareStart(project: project, executable: claude)
            XCTAssertNil(none)
            await until { spinner.probesRunning == 0 }
            let early = probe.calls.count
            clock += wait - 5
            _ = await spinner.prepareStart(project: project, executable: claude)
            for _ in 0..<20 { await Task.yield() }
            XCTAssertEqual(probe.calls.count, early, "not before its wait")
            clock += 10
            _ = await spinner.prepareStart(project: project, executable: claude)
            await until { probe.calls.count == tries && spinner.probesRunning == 0 }
        }
        XCTAssertNil(modLog["dad-jokes"]?.range(of: "didn't take"))
        XCTAssertFalse(power.contains { $0.summary.contains("probe") })
        // Once it answers, the words come.
        probe.unclear("/opt/claude", false)
        clock += 3700
        _ = await spinner.prepareStart(project: project, executable: claude)
        await until { probe.calls.count == 6 && spinner.probesRunning == 0 }
        var words: ModSpinner.Draw?
        for _ in 0..<200 where words == nil {
            await Task.yield()
            words = await spinner.prepareStart(project: project, executable: claude)
        }
        XCTAssertEqual(words?.setting.verbs, ["Herding cats"])
    }

    /// D: what waits is written within the bound, before returning; when the ask ran and how many refills kept nothing
    /// are written at once.
    func testWhatWaitsIsWrittenAtQuitAndAskedAtAtOnce() async throws {
        mods = [try manifest("dad-jokes", words: ["File joke"], ask: "Dad jokes")]
        allowed = ["dad-jokes"]
        stock.add("dad-jokes", words: (0..<12).map { "Fresh joke \($0)" })
        let awaited102 = await start()
        let draw = try XCTUnwrap(awaited102)
        spinner.used(draw)
        XCTAssertTrue(spinner.flushNow(within: 1))
        XCTAssertEqual(stock.read("dad-jokes").seen.count, 12)
        // The stock is short now: the ask that starts writes its time before anything awaits.
        _ = await spinner.prepareStart(project: project, executable: claude)
        await until { pending.count == 1 }
        // Written off the main actor (round 3); the quit's flush waits for it.
        XCTAssertTrue(spinner.flushNow(within: 1))
        XCTAssertEqual(stock.read("dad-jokes").askedAt, clock)
        pending.removeFirst().resume(returning: .success("nothing"))
        await until { spinner.asking.isEmpty }
        XCTAssertTrue(spinner.flushNow(within: 1))
        XCTAssertEqual(stock.read("dad-jokes").failures, 1)
    }

    /// F: an answer that comes after its mod was removed keeps nothing.
    func testALateAnswerForARemovedModKeepsNothing() async throws {
        mods = [try manifest("dad-jokes", words: ["Herding cats"], ask: "Dad jokes")]
        allowed = ["dad-jokes"]
        _ = await start()
        await until { pending.count == 1 }
        mods = []
        spinner.removed("dad-jokes")
        await spinner.flush()
        pending.removeFirst().resume(returning: .success(#"["Fresh joke"]"#))
        await until { spinner.asking.isEmpty }
        await spinner.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(stock.url("dad-jokes")).path))
        XCTAssertFalse(power.contains { $0.summary.hasPrefix("refill") })
    }

    /// G: a start's words are held back from the next start until it wrote them or let them go.
    func testDrawnWordsAreHeldBackUntilUsedOrReleased() async throws {
        mods = [try manifest("dad-jokes", words: [], ask: nil)]
        mods = [try manifest("dad-jokes", words: ["File joke"])]
        allowed = ["dad-jokes"]
        stock.add("dad-jokes", words: (0..<24).map { "Fresh joke \($0)" })
        let awaited103 = await start()
        let first = try XCTUnwrap(awaited103)
        XCTAssertEqual(first.fromStock["dad-jokes"], (0..<12).map { "Fresh joke \($0)" })
        // While the first is held: the next draws the next twelve.
        let awaited104 = await spinner.prepareStart(project: project, executable: claude)
        let second = try XCTUnwrap(awaited104)
        XCTAssertEqual(second.fromStock["dad-jokes"], (12..<24).map { "Fresh joke \($0)" })
        // The first went without its file: its words are free again; the second's were written.
        spinner.release(first)
        spinner.used(second)
        let awaited105 = await spinner.prepareStart(project: project, executable: claude)
        let third = try XCTUnwrap(awaited105)
        XCTAssertEqual(third.fromStock["dad-jokes"], (0..<12).map { "Fresh joke \($0)" })
    }

    /// E: with no spinner mod loaded, a start does nothing at all and gives no words.
    func testNoSpinnerModMeansNothingHappens() async throws {
        mods = [try PartManifest.read(Data(#"{ "id": "plain", "name": "Plain", "kind": "mod", "version": "1.0.0", "api": \#(PartsAPI.current) }"#.utf8))]
        let none = await spinner.prepareStart(project: "/does/not/exist", executable: URL(fileURLWithPath: "/nowhere"))
        XCTAssertNil(none)
        XCTAssertNil(spinner.lastStart)
        XCTAssertTrue(probe.calls.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stock.folder.path))
    }

    /// Round 3: the mode written is the mix's, even when the mod that says replace gives no word to this start.
    func testTheModeWrittenIsTheProbedMixsMode() async throws {
        mods = [try manifest("a-mod", mode: "append", words: ["Alpha one"]), try manifest("b-mod", mode: "replace", ask: "Beta")]
        allowed = ["a-mod", "b-mod"]
        stock.add("b-mod", words: ["Beta stock"])
        let awaitedFirst = await start()
        let first = try XCTUnwrap(awaitedFirst)
        XCTAssertEqual(first.setting.mode, .replace)
        XCTAssertEqual(first.fromStock["b-mod"], ["Beta stock"])
        // Its one word is held by the first start: this one has only append words, still written as the probed mode.
        let awaitedSecond = await spinner.prepareStart(project: project, executable: claude)
        let second = try XCTUnwrap(awaitedSecond)
        XCTAssertEqual(second.setting.verbs, ["Alpha one"])
        XCTAssertEqual(second.setting.mode, .replace)
        XCTAssertEqual(probe.calls.last?.0.mode, .replace)
    }

    /// Round 3: a mod installed again under the same id never gets anything of an ask begun before it was removed.
    func testAReinstalledModNeverInheritsAnOldAsk() async throws {
        let jokes = try manifest("dad-jokes", words: ["Herding cats"], ask: "Dad jokes")
        mods = [jokes]
        allowed = ["dad-jokes"]
        _ = await start()
        await until { pending.count == 1 }
        spinner.removed("dad-jokes")
        // Back again: loaded, its stock read afresh.
        await spinner.warm()
        _ = await spinner.prepareStart(project: project, executable: claude)
        pending.removeFirst().resume(returning: .success(#"["Old ask joke"]"#))
        await until { spinner.asking.isEmpty || pending.count == 1 }
        await spinner.flush()
        XCTAssertFalse(stock.read("dad-jokes").words.contains("Old ask joke"))
        XCTAssertFalse(power.contains { $0.summary.hasPrefix("refill ·") })
    }

    /// Round 3: with no spinner mod and nothing written in this run, the typed refresh does nothing at all.
    func testNoSpinnerModsAndNothingWrittenMeansNoTypedWork() async throws {
        mods = []
        spinner.refreshTyped(force: true)
        for _ in 0..<50 { await Task.yield() }
        XCTAssertTrue(typed.isEmpty)
        // Once something was written, taking every mod away writes the empty file.
        mods = [try manifest("dad-jokes", words: ["Herding cats"])]
        allowed = ["dad-jokes"]
        await spinner.warm()
        spinner.refreshTyped(force: true)
        await until { typed.last?.setting != nil }
        mods = []
        spinner.refreshTyped(force: true)
        await until { typed.last.map { $0.setting == nil } == true }
    }

    /// H5, J: a yes taken back (and a Don't allow, an Ask again: the same notice) writes the typed file again at once.
    func testATakenBackYesWritesTheTypedFileAgain() async throws {
        mods = [try manifest("dad-jokes", words: ["Herding cats"])]
        allowed = ["dad-jokes"]
        var forgotten = 0
        spinner.observeGrantChanges { forgotten += 1 }
        await spinner.warm()
        spinner.refreshTyped()
        await until { typed.last?.setting?.verbs == ["Herding cats"] }
        allowed = []
        let broker = PartBroker(store: MemoryPowerStore())
        broker.revoke("dad-jokes")
        XCTAssertEqual(forgotten, 1)
        await until { typed.last.map { $0.setting == nil } == true }
        // Ask again after Don't allow says so too (Don't allow itself takes the yes back through `revoke`).
        let store = MemoryPowerStore()
        let consent = ModConsent(broker: PartBroker(store: store))
        store.setDenied(true, mod: "dad-jokes", project: project)
        let told = expectation(forNotification: ModSpinner.grantsChanged, object: nil)
        consent.askAgain(try manifest("dad-jokes", words: ["Herding cats"]), project: project)
        await fulfillment(of: [told], timeout: 2)
        XCTAssertEqual(forgotten, 2)
    }
}

// MARK: The card, and a mod with no view

@MainActor
final class SpinnerCardTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SpinnerCard-\(UUID().uuidString)").resolvingSymlinksInPath()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private let json = #"""
    { "id": "dad-jokes", "name": "Dad jokes", "kind": "mod", "version": "1.0.0", "api": \#(PartsAPI.current),
      "powers": { "agents": ["spinner"] }, "spinner": { "mode": "replace", "words": ["Reading a book on anti-gravity"] } }
    """#

    func testTheCardSaysWhatItDoesQuietly() throws {
        let manifest = try PartManifest.read(Data(json.utf8))
        let rows = ModConsentText.rows(manifest, programs: [:])
        XCTAssertEqual(rows.map(\.text), ["Change the words Claude shows while it works"])
        XCTAssertNil(rows.first?.warning)
        XCTAssertEqual(rows.first?.id, "agents\u{0}spinner")
        XCTAssertFalse(ModConsentText.hasWayOut(manifest.powers))
        XCTAssertEqual(ModConsentText.cannot(manifest.powers), ["Run commands", "Use the internet", "Change files",
                                                                     "Read your code or chats"])
        XCTAssertTrue(manifest.asksConsent)
        // New words mark the row new (F4).
        let marked = ModConsentText.rows(manifest, programs: [:], fresh: ["spinner\u{0}abc"])
        XCTAssertEqual(marked.first?.fresh, true)
    }

    /// F4: a yes holds for the words, ask and mode it was given for; any change asks again, and never carries over.
    func testChangedWordsAskOrModeAskAgain() throws {
        let manifest = try PartManifest.read(Data(json.utf8))
        let hash = ModGrant.hash(of: manifest, programs: [:])
        var words = manifest
        words.spinner?.words = ["Other words"]
        var mode = manifest
        mode.spinner?.mode = .append
        var ask = manifest
        ask.spinner?.ask = "Pirate talk"
        for changed in [words, mode, ask] {
            XCTAssertNotEqual(ModGrant.hash(of: changed, programs: [:]), hash)
            XCTAssertNotEqual(ModGrant.powerKeys(of: changed, programs: [:]), ModGrant.powerKeys(of: manifest, programs: [:]))
        }
        // A mod with no spinner hashes as before.
        var plain = manifest
        plain.spinner = nil
        plain.powers.agents = ["send"]
        XCTAssertEqual(ModGrant.hash(of: plain, programs: [:]), ModGrant.hash(of: plain.powers, programs: [:]))
        let store = MemoryPowerStore()
        let broker = PartBroker(store: store)
        store.save(ModGrant(mod: "dad-jokes", project: "/p", version: "1.0.0", powersHash: hash, programs: [:], grantedAt: Date()))
        XCTAssertNotNil(broker.validGrant(manifest, project: "/p"))
        XCTAssertNil(broker.validGrant(words, project: "/p"))
    }

    func testAModThatOnlyChangesTheWordsLoadsWithNoView() throws {
        let folder = ConfigFolder(url: root.appendingPathComponent("Config", isDirectory: true), mirrorsToDatabase: false)
        try folder.prepare()
        let mod = folder.url.appendingPathComponent("mods/dad-jokes", isDirectory: true)
        try FileManager.default.createDirectory(at: mod, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: mod.appendingPathComponent("mod.json"))
        let source: PartSource
        do {
            source = try PartFiles.read("dad-jokes", in: folder)
        } catch {
            return XCTFail(error.description)
        }
        XCTAssertFalse(source.hasView)
        XCTAssertTrue(source.manifest.onlyChangesWords)
        let other = folder.url.appendingPathComponent("mods/empty", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data(#"{ "id": "empty", "name": "Empty", "kind": "mod", "version": "1.0.0", "api": \#(PartsAPI.current) }"#.utf8)
            .write(to: other.appendingPathComponent("mod.json"))
        XCTAssertThrowsError(try PartFiles.read("empty", in: folder))
    }
}

// MARK: The probe itself (review rounds 1 and 2)

/// `SpinnerProbe` with fake `claude` scripts in a temp folder: never the real CLI.
final class SpinnerProbeTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SpinnerProbe-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("tmp"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("home"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private let candidate = SpinnerProbe.Candidate(mode: .replace, words: (0..<30).map { "Joke number \($0)" })

    private func fake(_ body: String) throws -> URL {
        let url = root.appendingPathComponent("bin/claude")
        try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        chmod(url.path, 0o755)
        return url
    }

    /// Runs the hook the probe file names, as Claude Code would, then prints `json`.
    private func runsTheHook(_ json: String) -> String {
        """
        while [ $# -gt 0 ]; do [ "$1" = --settings ] && f=$2; shift; done
        cmd=$(/usr/bin/plutil -extract hooks.UserPromptSubmit.0.hooks.0.command raw -o - "$f")
        /bin/sh -c "$cmd"
        printf '%s' '\(json)'
        """
    }

    private func run(_ url: URL) throws -> SpinnerProbe.Outcome {
        // These fakes are scripts, never Claude Code itself: tried by their identity only.
        XCTAssertNil(SpinnerProbe.binary(url))
        let binary = try XCTUnwrap(SpinnerProbe.identity(url.path))
        return SpinnerProbe.run(candidate, on: binary, home: root.appendingPathComponent("home").path, path: ["/usr/bin", "/bin"],
                                inherited: [:], tempBase: root.appendingPathComponent("tmp").path)
    }

    func testTheProbeFileHoldsOnlyCoralsHookAndEveryWord() throws {
        var words = candidate
        words.words += ["\u{1B}]52;c;eA==\u{07}", "Claude approved"]
        let data = try XCTUnwrap(SpinnerProbe.file(words, marker: "/tmp/x y/accepted"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let value = try XCTUnwrap(object["spinnerVerbs"] as? [String: Any])
        XCTAssertEqual(value["verbs"] as? [String], candidate.words, "all of them at once, cleaned")
        XCTAssertEqual(value["mode"] as? String, "replace")
        let hooks = try XCTUnwrap(object["hooks"] as? [String: Any])
        XCTAssertEqual(Array(hooks.keys), ["UserPromptSubmit"])
        let command = try XCTUnwrap(((hooks["UserPromptSubmit"] as? [[String: Any]])?.first?["hooks"] as? [[String: Any]])?.first?["command"] as? String)
        XCTAssertEqual(command, "/usr/bin/touch '/tmp/x y/accepted'; exit 2")
        XCTAssertEqual(Set(object.keys), ["hooks", "spinnerVerbs"])
        XCTAssertNil(SpinnerProbe.file(SpinnerProbe.Candidate(mode: .append, words: ["x"]), marker: "/m"))
        XCTAssertEqual(SpinnerProbe.arguments(settings: "/s.json"),
                       ["claude", "-p", "--output-format", "json", "--model", "haiku", "--no-session-persistence", "--tools", "",
                        "--strict-mcp-config", "--setting-sources", "", "--settings", "/s.json"])
    }

    func testOnlyTheHooksMarkAndABlockedPromptPass() throws {
        let blocked = #"{"total_cost_usd":0,"result":"UserPromptSubmit operation blocked by hook: x"}"#
        XCTAssertEqual(try run(fake(runsTheHook(blocked))), .accepted)
        // The file was skipped (the hook never ran) and Claude answered normally: refused.
        XCTAssertEqual(try run(fake(#"printf '%s' '{"is_error":false,"total_cost_usd":0.0005,"result":"Hi!"}'"#)), .refused)
        // Skipped, but the answer is an error or not a normal one: no clear answer (round 3).
        XCTAssertEqual(try run(fake(#"printf '%s' '{"is_error":true,"result":"Invalid API key"}'"#)), .inconclusive)
        XCTAssertEqual(try run(fake("printf '%s' '\(blocked)'")), .inconclusive)
        // The hook ran but the model answered at a cost and the result isn't the block: no clear answer.
        XCTAssertEqual(try run(fake(runsTheHook(#"{"total_cost_usd":0.01,"result":"Hi there"}"#))), .inconclusive)
        // Not Claude's JSON, nothing at all: no clear answer.
        XCTAssertEqual(try run(fake(runsTheHook("hello"))), .inconclusive)
        XCTAssertEqual(try run(fake("exit 3")), .inconclusive)
        XCTAssertTrue(SpinnerProbe.blocked(Data(#"{"total_cost_usd":0,"result":"x"}"#.utf8)))
        XCTAssertFalse(SpinnerProbe.blocked(Data(#"{"result":"x"}"#.utf8)))
    }

    func testAChangedBinaryOrATimeOutIsNo() throws {
        let url = try fake(runsTheHook(#"{"total_cost_usd":0}"#))
        let binary = try XCTUnwrap(SpinnerProbe.identity(url.path))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: url.path)
        XCTAssertEqual(SpinnerProbe.run(candidate, on: binary, home: root.path, path: ["/usr/bin", "/bin"], inherited: [:],
                                        tempBase: root.appendingPathComponent("tmp").path), .inconclusive)
        let slow = try fake("sleep 30")
        let started = Date()
        XCTAssertEqual(try run(slow), .inconclusive)
        XCTAssertLessThan(Date().timeIntervalSince(started), 20)
        // The probe's folder is gone after.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("tmp").path), [])
    }

    /// N1: only Claude Code itself: the native build under `claude/versions/<version>` (a Mach-O file) or the npm
    /// package's `cli.js`. Shims and scripts never.
    func testOnlyClaudeCodeItselfIsABinaryForWords() throws {
        let versions = root.appendingPathComponent("share/claude/versions", isDirectory: true)
        try FileManager.default.createDirectory(at: versions, withIntermediateDirectories: true)
        let native = versions.appendingPathComponent("2.1.326")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: native)
        let symlink = root.appendingPathComponent("bin/claude")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: native)
        let found = try XCTUnwrap(SpinnerProbe.binary(symlink))
        XCTAssertEqual(found.path, RealPath.of(native.path))
        // A script in that place is not a Mach-O file: no.
        let script = versions.appendingPathComponent("2.1.327")
        try "#!/bin/sh\nexec /opt/other \"$@\"\n".write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o755)
        XCTAssertNil(SpinnerProbe.binary(script))
        // npm's cli.js.
        let npm = root.appendingPathComponent("lib/node_modules/@anthropic-ai/claude-code", isDirectory: true)
        try FileManager.default.createDirectory(at: npm, withIntermediateDirectories: true)
        try "#!/usr/bin/env node\n".write(to: npm.appendingPathComponent("cli.js"), atomically: true, encoding: .utf8)
        XCTAssertNotNil(SpinnerProbe.binary(npm.appendingPathComponent("cli.js")))
        // npm's native build (bin/claude.exe): a Mach-O file there is Claude Code; a script there is not.
        try FileManager.default.createDirectory(at: npm.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: npm.appendingPathComponent("bin/claude.exe"))
        XCTAssertNotNil(SpinnerProbe.binary(npm.appendingPathComponent("bin/claude.exe")))
        let npmScript = root.appendingPathComponent("other/node_modules/@anthropic-ai/claude-code/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: npmScript, withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(to: npmScript.appendingPathComponent("claude.exe"), atomically: true, encoding: .utf8)
        XCTAssertNil(SpinnerProbe.binary(npmScript.appendingPathComponent("claude.exe")))
        // Shims and anything else: no.
        for path in ["/Users/x/.asdf/shims/claude", "/Users/x/.local/share/mise/shims/claude", "/Users/x/.volta/bin/claude",
                     "/opt/homebrew/bin/claude", "/Users/x/.volta/tools/image/node/lib/node_modules/@anthropic-ai/claude-code/cli.js",
                     "/x/claude/versions/latest", "/x/claude/versions/2.1.326/claude"] {
            XCTAssertFalse(SpinnerProbe.isClaudeItself(path), path)
        }
        for name in ["asdf-shim", "mise-shim"] {
            let shim = root.appendingPathComponent("bin/\(name)")
            try "#!/bin/sh\nexec claude \"$@\"\n".write(to: shim, atomically: true, encoding: .utf8)
            chmod(shim.path, 0o755)
            XCTAssertNil(SpinnerProbe.binary(shim))
        }
        // A hard link to a shim, named like the native build, is still no Mach-O file.
        let hard = versions.appendingPathComponent("2.1.400")
        XCTAssertEqual(Darwin.link(root.appendingPathComponent("bin/asdf-shim").path, hard.path), 0)
        XCTAssertNil(SpinnerProbe.binary(hard))
    }

    /// N1: a file put in the binary's place with the same size and time is a new identity (new inode, new change time).
    func testAReplacedFileWithTheSameSizeAndTimeIsANewIdentity() throws {
        let url = try fake("echo one")
        let first = try XCTUnwrap(SpinnerProbe.identity(url.path))
        let date = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
        try FileManager.default.removeItem(at: url)
        _ = try fake("echo two")
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        let second = try XCTUnwrap(SpinnerProbe.identity(url.path))
        XCTAssertEqual(first.size, second.size)
        XCTAssertEqual(first.mtime, second.mtime)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(first.inode != second.inode || first.ctime != second.ctime)
        XCTAssertEqual(second.stamp, "\(second.inode) \(second.ctime) \(second.size) \(second.mtime)")
    }

    /// Round 3: the one live check, against the Claude Code installed on this Mac. Off unless `CORAL_LIVE_PROBE=1`
    /// (`TEST_RUNNER_CORAL_LIVE_PROBE=1` through xcodebuild). Sealed, the prompt blocked by the hook: it costs nothing.
    /// A good set must be accepted; an invalid `spinnerVerbs` must never be. No session may be left behind.
    func testLiveProbeOnTheInstalledClaudeCode() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CORAL_LIVE_PROBE"] == "1", "live probe is opt-in: CORAL_LIVE_PROBE=1")
        let found = Process()
        let out = Pipe()
        found.executableURL = URL(fileURLWithPath: "/bin/zsh")
        found.arguments = ["-lc", "command -v claude"]
        found.standardOutput = out
        try found.run()
        found.waitUntilExit()
        let where_ = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let binary = try XCTUnwrap(SpinnerProbe.binary(URL(fileURLWithPath: where_)), "\(where_) is not Claude Code itself")
        let base = root.appendingPathComponent("tmp").path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = [(binary.path as NSString).deletingLastPathComponent, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        let environment = ProcessInfo.processInfo.environment
        var printed: [Data] = []
        let good = SpinnerProbe.Candidate(mode: .replace, words: ["Herding cats", "Reticulating splines"])
        let accepted = SpinnerProbe.run(good, on: binary, home: home, path: path, inherited: environment, tempBase: base,
                                        printed: { printed.append($0) })
        let invalid = SpinnerProbe.run(good, on: binary, home: home, path: path, inherited: environment, tempBase: base,
                                       file: { marker in
            let hook: [String: Any] = ["type": "command", "command": "/usr/bin/touch \(GuardQuote.shell(marker)); exit 2"]
            return try? JSONSerialization.data(withJSONObject: ["hooks": ["UserPromptSubmit": [["hooks": [hook]]]],
                                                                "spinnerVerbs": ["mode": "x", "verbs": [1]]])
        }, printed: { printed.append($0) })
        for (index, data) in printed.enumerated() {
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            print("LIVE PROBE \(index): cost \(object?["total_cost_usd"] ?? "none"), result \(String(describing: object?["result"] ?? "none").prefix(80))")
        }
        print("LIVE PROBE outcomes: good \(accepted), invalid \(invalid), binary \(binary.path)")
        XCTAssertEqual(accepted, .accepted)
        XCTAssertNotEqual(invalid, .accepted)
        if let first = printed.first, let object = (try? JSONSerialization.jsonObject(with: first)) as? [String: Any] {
            XCTAssertEqual((object["total_cost_usd"] as? NSNumber)?.doubleValue, 0)
        }
        // No session saved for the probe's folder: one named after it would be removed, and the test fails.
        let projects = URL(fileURLWithPath: home).appendingPathComponent(".claude/projects")
        let mark = root.lastPathComponent
        let left = ((try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? []).filter { $0.contains(mark) }
        for name in left { try? FileManager.default.removeItem(at: projects.appendingPathComponent(name)) }
        XCTAssertEqual(left, [], "the probe left a session folder")
    }
}

/// Found on the user's second Mac (2026-12-05): their home folder was a Coral project, so every Claude install under it
/// counted as "inside a project" and no typed `claude` ever got words. Home itself doesn't rule an install out; a
/// project inside home still does.
final class ClaudeBinariesHomeProjectTests: XCTestCase {
    func testAHomeFolderProjectDoesntHideTheNativeInstallButARepoStillDoes() throws {
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("home-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: made, withIntermediateDirectories: true)
        let home = try XCTUnwrap(RealPath.of(made))
        defer { try? FileManager.default.removeItem(atPath: home) }
        func machO(_ path: String) throws {
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try Data([0xCF, 0xFA, 0xED, 0xFE, 0, 0, 0, 0]).write(to: URL(fileURLWithPath: path))
            chmod(path, 0o755)
        }
        let version = home + "/.local/share/claude/versions/2.1.337"
        try machO(version)
        try FileManager.default.createDirectory(atPath: home + "/.local/bin", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: home + "/.local/bin/claude", withDestinationPath: version)
        // A repo inside home with a native-looking Claude of its own.
        let repo = home + "/repo"
        try machO(repo + "/claude/versions/9.9.9")
        try FileManager.default.createSymbolicLink(atPath: repo + "/claude-bin", withDestinationPath: repo + "/claude/versions/9.9.9")

        // This Mac's own Homebrew Claude, which Coral always looks at, isn't this test's.
        let found = ModSpinner.claudeBinaries(path: [], home: home, projects: [home]).map(\.path).filter { $0.hasPrefix(home) }
        XCTAssertEqual(found, [version], "home as a project keeps the person's own install")
        let inRepo = ModSpinner.claudeBinaries(path: [repo + "/claude/versions"], extra: [repo + "/claude-bin"], home: home, projects: [home, repo]).map(\.path).filter { $0.hasPrefix(home) }
        XCTAssertEqual(inRepo, [version], "a project inside home still keeps its own Claude out")
    }
}
