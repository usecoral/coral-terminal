import AppKit
import XCTest
@testable import CoralTerminal

/// Saved prompts (T5.12): the key check (SP4), blanks (SP2), the store, the `/` menu (SP1) and the agents' own
/// commands, read from a temp HOME only.
@MainActor
final class SavedPromptsTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SavedPromptsTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    // MARK: SP4 key check

    func testKeysAreFound() {
        let cases: [(String, String)] = [
            ("Run a test charge with sk_live_51HxQ8a9TzQwErTy and tell me", "Stripe live key"),
            ("use sk_test_4eC39HqLyjWDarjtT1zdp7dc", "Stripe test key"),
            ("token ghp_aBcDeFgHiJkLmNoPqRsTuVwXyZ0123456789", "GitHub token"),
            ("AKIAIOSFODNN7EXAMPLE is the key", "AWS access key"),
            ("sbp_0123456789abcdef0123456789abcdef01234567", "Supabase key"),
            ("export KEY=sk-ant-api03-abcdefghijklmnopqrstuvwxyz012345", "Anthropic key"),
            ("sk-proj-abcdefghijklmnopqrstuvwxyz0123", "OpenAI key"),
            ("eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NSJ9.SflKxwRJSMeKKF2QT4fwpM", "token (JWT)"),
            ("-----BEGIN RSA PRIVATE KEY-----", "private key"),
            ("secret = Zx8q2LmP9vR4tY7wK1nB5cH3jF6gD0sA", "key or token"),
        ]
        for (text, kind) in cases {
            XCTAssertEqual(SecretScan.first(in: text)?.kind, kind, text)
        }
    }

    func testPlainTextIsNotAKey() {
        let plain = [
            "Read the diff on {branch}, list what could break, run the tests.",
            "Revert 3f2a9c1e5b7d4f6a8c0e2b4d6f8a0c2e4b6d8f0a please",
            "wt/fix-the-flaky-auth-test-in-the-login-flow_now",
            "Get /search p95 under 200 ms. Keep every test green.",
            "sha256 9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08",
        ]
        for text in plain { XCTAssertNil(SecretScan.first(in: text), text) }
    }

    func testRemoveItTakesOnlyTheKey() throws {
        let text = "Run a test charge on {endpoint} with sk_live_51HxQ8a9TzQwErTy and tell me  if it fires."
        let finding = try XCTUnwrap(SecretScan.first(in: text))
        XCTAssertEqual(SecretScan.removing(finding, from: text),
                       "Run a test charge on {endpoint} with and tell me  if it fires.")
        XCTAssertNil(SecretScan.first(in: SecretScan.removing(finding, from: text)))
    }

    // MARK: SP2 blanks

    func testTemplateParts() {
        XCTAssertEqual(PromptTemplate.parts("Run {test}, find why"), [.text("Run "), .blank("test"), .text(", find why")])
        XCTAssertEqual(PromptTemplate.blanks(in: "on {branch} into {base branch}"), ["branch", "base branch"])
        // Code and JSON in braces stay text.
        XCTAssertEqual(PromptTemplate.blanks(in: #"send { "a": 1 } and {}"#), [])
        XCTAssertEqual(PromptTemplate.filled("on {branch}.", values: ["main"]), "on main.")
        XCTAssertNil(PromptTemplate.filled("on {branch}.", values: [""]))
    }

    func testWords() {
        XCTAssertEqual(PromptTemplate.word(from: "Review before merge"), "review-before-merge")
        XCTAssertEqual(PromptTemplate.word(from: "  Fix the failing test! "), "fix-the-failing-test")
        XCTAssertTrue(PromptTemplate.isValidWord("review-merge"))
        XCTAssertFalse(PromptTemplate.isValidWord("Review"))
        XCTAssertFalse(PromptTemplate.isValidWord("-x"))
        XCTAssertFalse(PromptTemplate.isValidWord(""))
    }

    /// A text view as the message box builds it: TextKit 1 with the blanks' layout manager.
    private func box() -> NSTextView {
        let storage = NSTextStorage()
        let layout = BlankLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 400, height: 1000))
        layout.addTextContainer(container)
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200), textContainer: container)
        view.allowsUndo = true
        return view
    }

    /// The filled text is exactly the template with the value in place: nothing of the blank's name, no braces.
    func testFillingABlankGivesExactlyTheText() throws {
        let view = box()
        let storage = try XCTUnwrap(view.textStorage)
        storage.setAttributedString(ComposerBlanks.attributed(template: "Read the diff on {branch}, then {step}."))
        XCTAssertEqual(view.string, "Read the diff on branch, then step.")
        XCTAssertEqual(ComposerBlanks.unfilledCount(in: storage), 2)

        XCTAssertTrue(ComposerBlanks.selectNext(in: view))
        XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), "branch")
        let first = try XCTUnwrap(ComposerBlanks.blank(at: view.selectedRange(), in: storage))
        XCTAssertNotNil(ComposerBlanks.fill(first, with: "wt/search-p95", in: view))
        XCTAssertEqual(ComposerBlanks.unfilledCount(in: storage), 1)

        // Typing into the next blank replaces its name.
        XCTAssertTrue(ComposerBlanks.selectNext(in: view))
        let (result, mark) = ComposerBlanks.willChange(view.selectedRange(), replacement: "x", in: view)
        XCTAssertEqual(result, .handled)
        XCTAssertNotNil(mark)
        XCTAssertEqual(ComposerBlanks.unfilledCount(in: storage), 0)
        XCTAssertEqual(view.string, "Read the diff on wt/search-p95, then x.")
    }

    func testEmptyingAFilledBlankPutsItBack() throws {
        let view = box()
        let storage = try XCTUnwrap(view.textStorage)
        storage.setAttributedString(ComposerBlanks.attributed(template: "on {branch}."))
        ComposerBlanks.selectNext(in: view)
        let blank = try XCTUnwrap(ComposerBlanks.blank(at: view.selectedRange(), in: storage))
        _ = ComposerBlanks.fill(blank, with: "main", in: view)
        let filled = try XCTUnwrap(ComposerBlanks.blanks(in: storage).first)
        XCTAssertEqual(ComposerBlanks.willChange(filled.range, replacement: "", in: view).0, .handled)
        XCTAssertEqual(view.string, "on branch.")
        XCTAssertEqual(ComposerBlanks.unfilledCount(in: storage), 1)
    }

    func testDeletingIntoAnEmptyBlankRemovesIt() throws {
        let view = box()
        let storage = try XCTUnwrap(view.textStorage)
        storage.setAttributedString(ComposerBlanks.attributed(template: "on {branch}."))
        // Backspace with the caret at the blank's end.
        let last = NSRange(location: 8, length: 1)
        XCTAssertEqual(ComposerBlanks.willChange(last, replacement: "", in: view).0, .handled)
        XCTAssertEqual(view.string, "on .")
        XCTAssertEqual(ComposerBlanks.blanks(in: storage).count, 0)
    }

    func testComposerKeys() throws {
        func key(_ code: UInt16, _ mods: NSEvent.ModifierFlags = []) -> ComposerKey? {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0,
                                         windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                         isARepeat: false, keyCode: code)
            return event.flatMap(ComposerKey.init)
        }
        XCTAssertEqual(key(36), .enter)
        XCTAssertEqual(key(36, .command), .commandEnter)
        XCTAssertNil(key(36, .shift), "⇧↵ stays a new line")
        XCTAssertEqual(key(48, .shift), .shiftTab)
        XCTAssertEqual(key(53), .escape)
        XCTAssertNil(key(0))
    }

    // MARK: Store

    private func record(_ name: String, word: String, text: String = "Do it", project: String? = nil,
                        uses: Int = 0) -> SavedPromptRecord {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        return SavedPromptRecord(id: UUID().uuidString, name: name, text: text, word: word, project: project,
                                 projectName: project == nil ? nil : "core-api", uses: uses, created: t, updated: t,
                                 lastUsed: nil)
    }

    func testStoreKeepsPromptsAndRefusesKeys() throws {
        let db = try TerminalDatabase(fileURL: root.appendingPathComponent("terminal.sqlite"))
        try db.save(record("Speed goal", word: "speed", text: "Get {endpoint} under {ms} ms.", uses: 2))
        try db.save(record("Release note", word: "note"))
        XCTAssertEqual(try db.savedPrompts().map(\.word), ["speed", "note"])

        XCTAssertThrowsError(try db.save(record("Check payments", word: "charge",
                                                text: "Charge with sk_test_4eC39HqLyjWDarjtT1zdp7dc"))) { error in
            XCTAssertEqual(error as? SavedPromptError, .looksLikeAKey("Stripe test key"))
        }
        XCTAssertThrowsError(try db.save(record("", word: "x")))
        XCTAssertEqual(try db.savedPrompts().count, 2)

        let note = try XCTUnwrap(try db.savedPrompts().first { $0.word == "note" })
        try db.recordUse(ofPrompt: note.id, at: Date())
        try db.recordUse(ofPrompt: note.id, at: Date())
        try db.recordUse(ofPrompt: note.id, at: Date())
        XCTAssertEqual(try db.savedPrompts().first?.word, "note", "most used first")
        try db.deleteSavedPrompt(id: note.id)
        XCTAssertEqual(try db.savedPrompts().map(\.word), ["speed"])
        // Owner-only file, as every other table's.
        let mode = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent("terminal.sqlite").path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        try db.close()
    }

    func testModelScopesByProject() throws {
        let model = SavedPromptsModel(database: try TerminalDatabase.inMemory())
        XCTAssertTrue(model.save(record("Everywhere", word: "all")))
        XCTAssertTrue(model.save(record("Only here", word: "here", project: "/code/core-api")))
        XCTAssertTrue(model.save(record("Elsewhere", word: "there", project: "/code/web-app")))
        XCTAssertEqual(Set(model.prompts(for: "/code/core-api").map(\.word)), ["all", "here"])
        XCTAssertEqual(model.prompts(for: nil).map(\.word), ["all"])
        XCTAssertNotNil(model.taken(word: "here", project: "/code/core-api", except: nil))
        XCTAssertNil(model.taken(word: "here", project: "/code/web-app", except: nil))
        XCTAssertNotNil(model.taken(word: "all", project: "/code/web-app", except: nil))
        XCTAssertFalse(model.save(record("Key", word: "key", text: "AKIAIOSFODNN7EXAMPLE")))
        XCTAssertNotNil(model.lastError)

        model.showAgentCommands = false
        let again = SavedPromptsModel(database: model.database)
        XCTAssertFalse(again.showAgentCommands)
    }

    // MARK: SP1 menu

    func testMenuQuery() {
        XCTAssertEqual(SlashMenu.query(for: "/"), "")
        XCTAssertEqual(SlashMenu.query(for: "/rev"), "rev")
        XCTAssertNil(SlashMenu.query(for: "/compact now"))
        XCTAssertNil(SlashMenu.query(for: "hello /x"))
        XCTAssertNil(SlashMenu.query(for: "/a/b"))
    }

    func testMenuOrderAndFilter() {
        let prompts = [record("Review before merge", word: "review-merge", text: "Read the diff on {branch}"),
                       record("Fix the failing test", word: "fix-test", text: "Run {test}")]
        let commands = AgentCommands.claudeBuiltIns
        let all = SlashMenu.rows(query: "", prompts: prompts, commands: commands, canSaveLast: true)
        XCTAssertEqual(all.prefix(3).map(\.id), ["p:\(prompts[0].id)", "p:\(prompts[1].id)", "save-last"])
        XCTAssertEqual(all.count, 3 + commands.count)

        let rev = SlashMenu.rows(query: "rev", prompts: prompts, commands: commands, canSaveLast: true)
        XCTAssertEqual(rev.first, .prompt(prompts[0]))
        XCTAssertFalse(rev.contains(.saveLast))
        XCTAssertTrue(rev.contains(.command(commands.first { $0.word == "security-review" }!)))

        let model = SlashMenu.rows(query: "mod", prompts: prompts, commands: commands, canSaveLast: false)
        XCTAssertEqual(model.first, .command(commands.first { $0.word == "model" }!))
        XCTAssertTrue(commands.first { $0.word == "model" }!.opensInTerminal)
        XCTAssertEqual(commands.first { $0.word == "model" }!.trailing, "opens in Terminal")
    }

    // MARK: The agents' own commands

    private func write(_ text: String, _ path: String, in base: URL) throws {
        let url = base.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func testClaudeCommandsComeFromItsFiles() throws {
        let home = root.appendingPathComponent("home")
        let project = root.appendingPathComponent("project")
        try write("---\ndescription: Ship it\n---\nDo the thing", ".claude/commands/ship.md", in: home)
        try write("No front matter", ".claude/commands/git/commit.md", in: home)
        try write("---\nname: handoff\ndescription: \"Hand off the chat\"\n---\n", ".claude/skills/handoff/SKILL.md", in: home)
        try write("---\nname: hidden\nuser-invocable: false\n---\n", ".claude/skills/hidden/SKILL.md", in: home)
        try write("---\ndescription: Project only\n---\n", ".claude/commands/deploy.md", in: project)
        try write("x", ".claude/commands/bad name!.md", in: home)
        // A plugin turned on, installed inside Claude Code's plugins folder, and one pointing elsewhere.
        let pluginRoot = home.appendingPathComponent(".claude/plugins/cache/m/figma/1.0")
        try write("---\ndescription: Use Figma\n---\n", "skills/figma-use/SKILL.md", in: pluginRoot)
        try write("---\ndescription: Outside\n---\n", "commands/evil.md", in: root.appendingPathComponent("elsewhere"))
        try write(#"{"enabledPlugins": {"figma@m": true, "evil@m": true, "off@m": false}}"#,
                  ".claude/settings.json", in: home)
        try write(#"""
            {"version": 2, "plugins": {
              "figma@m": [{"scope": "user", "installPath": "\#(pluginRoot.path)"}],
              "evil@m": [{"scope": "user", "installPath": "\#(root.appendingPathComponent("elsewhere").path)"}]
            }}
            """#, ".claude/plugins/installed_plugins.json", in: home)

        let commands = AgentCommands.load(kind: .claudeCode, folder: project.path, home: home)
        let words = commands.map(\.word)
        XCTAssertEqual(Array(words.prefix(AgentCommands.claudeBuiltIns.count)), AgentCommands.claudeBuiltIns.map(\.word))
        XCTAssertTrue(words.contains("ship"))
        XCTAssertTrue(words.contains("commit"), "a subfolder's command keeps its own name")
        XCTAssertTrue(words.contains("handoff"))
        XCTAssertTrue(words.contains("deploy"))
        XCTAssertTrue(words.contains("figma:figma-use"))
        XCTAssertFalse(words.contains("hidden"))
        XCTAssertFalse(words.contains { $0.contains("evil") }, "a plugin path outside ~/.claude/plugins is never read")
        XCTAssertFalse(words.contains { $0.contains("bad") })
        XCTAssertEqual(commands.first { $0.word == "ship" }?.label, "Ship it")
        XCTAssertEqual(commands.first { $0.word == "handoff" }?.label, "Hand off the chat")
        XCTAssertEqual(commands.first { $0.word == "commit" }?.label, "commit")
        XCTAssertEqual(commands.first { $0.word == "deploy" }?.source, .project)
        XCTAssertEqual(commands.first { $0.word == "figma:figma-use" }?.trailing, "figma")
    }

    func testOtherAgents() {
        let home = root.appendingPathComponent("empty")
        XCTAssertEqual(AgentCommands.load(kind: .codex, folder: nil, home: home), AgentCommands.codexBuiltIns)
        XCTAssertEqual(AgentCommands.load(kind: .openCode, folder: nil, home: home), [])
        XCTAssertEqual(AgentCommands.load(kind: .claudeCode, folder: nil, home: home), AgentCommands.claudeBuiltIns)
    }

    func testFrontMatterAndLabels() {
        let header = AgentCommands.frontMatter("---\nname: x\ndescription: 'Say hi'\n  nested: no\n---\nbody: no")
        XCTAssertEqual(header, ["name": "x", "description": "Say hi"])
        XCTAssertEqual(AgentCommands.frontMatter("no header"), [:])
        XCTAssertEqual(AgentCommands.label("a\u{0007}b", fallback: "f"), "a b")
        XCTAssertEqual(AgentCommands.label(String(repeating: "x", count: 300), fallback: "f").count,
                       AgentCommands.maxLabel)
        XCTAssertEqual(AgentCommands.label(">", fallback: "f"), "f")
    }

    // MARK: Picks

    func testPickKinds() {
        XCTAssertEqual(PromptPicks.kind(of: "branch"), .branch)
        XCTAssertEqual(PromptPicks.kind(of: "base branch"), .branch)
        XCTAssertEqual(PromptPicks.kind(of: "test"), .test)
        XCTAssertEqual(PromptPicks.kind(of: "tag"), .tag)
        XCTAssertEqual(PromptPicks.kind(of: "file"), .file)
        XCTAssertNil(PromptPicks.kind(of: "endpoint"))
    }

    func testBranchPicksFromGit() async throws {
        let repo = root.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        for args in [["init", "-q", "-b", "main"], ["-c", "user.email=t@t", "-c", "user.name=t", "-c", "commit.gpgsign=false", "commit", "-q",
                                                   "--allow-empty", "-m", "x"], ["branch", "release/2.0"]] {
            let run = await ConnectionsReader.runCLI(Worktrees.git, ["-C", repo.path] + args, .seconds(10))
            XCTAssertEqual(run?.status, 0, run?.err ?? "")
        }
        let picks = await PromptPicks.picks(for: "branch", folder: repo.path, branch: "wt/search-p95", changed: [])
        XCTAssertEqual(picks.first, "wt/search-p95")
        XCTAssertEqual(Set(picks), ["wt/search-p95", "main", "release/2.0"])
        let files = await PromptPicks.picks(for: "file", folder: repo.path, branch: "",
                                            changed: [repo.path + "/a.swift", repo.path + "/a.swift"])
        XCTAssertEqual(files, ["a.swift"])
        let none = await PromptPicks.picks(for: "endpoint", folder: repo.path, branch: "", changed: [])
        XCTAssertEqual(none, [])
    }
}
