import XCTest
@testable import CoralTerminal

/// Saved commands (T2.14): the store's checks, what shows where, run counts for the offer, the Run box's sections,
/// and the commands found in a project (temp folders only).
@MainActor
final class SavedCommandsTests: XCTestCase {
    private var root: URL!
    private var database: TerminalDatabase!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SavedCommandsTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        database = try TerminalDatabase.inMemory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func command(_ name: String, _ line: String, alias: String? = nil, project: String? = "/p/ibd50",
                         uses: Int = 0) -> SavedCommandRecord {
        SavedCommandRecord(id: UUID().uuidString, name: name, command: line, alias: alias, project: project,
                           projectName: project.map { ($0 as NSString).lastPathComponent }, runsHere: false, uses: uses,
                           created: Date(), updated: Date(), lastUsed: nil)
    }

    // MARK: Checks

    func testSavesAndReadsBack() throws {
        let bot = command("Run bot", "  ./run_bot.sh start ", alias: "bot")
        try database.save(bot)
        let all = try database.savedCommands()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all.first?.command, "./run_bot.sh start", "trimmed")
        XCTAssertEqual(all.first?.alias, "bot")
        try database.recordUse(ofCommand: bot.id, at: Date())
        XCTAssertEqual(try database.savedCommands().first?.uses, 1)
        try database.deleteSavedCommand(id: bot.id)
        XCTAssertTrue(try database.savedCommands().isEmpty)
    }

    func testRefusesEmptyAndKeys() {
        XCTAssertThrowsError(try database.save(command("", "ls"))) { XCTAssertEqual($0 as? SavedCommandError, .empty) }
        XCTAssertThrowsError(try database.save(command("Deploy", "  "))) { XCTAssertEqual($0 as? SavedCommandError, .empty) }
        for line in ["curl -H 'Authorization: Bearer ghp_aBcDeFgHiJkLmNoPqRsTuVwXyZ0123456789' api",
                     "STRIPE_KEY=sk_live_51HxQ8a9TzQwErTy npm start",
                     "mysql --password=hunter2hunter2 db"] {
            XCTAssertThrowsError(try database.save(command("Bad", line)), line) { error in
                guard case .looksLikeAKey = error as? SavedCommandError else { return XCTFail("\(error)") }
            }
        }
        XCTAssertTrue((try? database.savedCommands())?.isEmpty ?? false, "nothing that looks like a key is kept")
    }

    func testAliasRules() throws {
        XCTAssertThrowsError(try database.save(command("A", "ls", alias: "two words"))) {
            XCTAssertEqual($0 as? SavedCommandError, .badAlias)
        }
        XCTAssertThrowsError(try database.save(command("A", "ls", alias: "-x"))) {
            XCTAssertEqual($0 as? SavedCommandError, .badAlias)
        }
        XCTAssertThrowsError(try database.save(command("A", "ls", alias: "cd"))) {
            XCTAssertEqual($0 as? SavedCommandError, .badAlias, "a builtin")
        }
        XCTAssertThrowsError(try database.save(command("L", "ls -lt", alias: "ls"), taken: { $0 == "ls" })) {
            XCTAssertEqual($0 as? SavedCommandError, .aliasTaken("ls"))
        }
        try database.save(command("Run bot", "./run_bot.sh start", alias: "bot"))
        XCTAssertThrowsError(try database.save(command("Other bot", "./other.sh", alias: "bot"))) {
            XCTAssertEqual($0 as? SavedCommandError, .aliasInUse("bot"))
        }
        // The same alias in another project, or Everywhere, is fine: the project's wins inside it.
        XCTAssertNoThrow(try database.save(command("Web bot", "./bot.sh", alias: "bot", project: "/p/web")))
        XCTAssertNoThrow(try database.save(command("Any bot", "./bot.sh", alias: "bot", project: nil)))
        // Editing keeps its own alias.
        var bot = try XCTUnwrap(try database.savedCommands().first { $0.name == "Run bot" })
        bot.name = "Start the bot"
        XCTAssertNoThrow(try database.save(bot))
    }

    func testRefusesMultiLineAndRiskyAliases() throws {
        XCTAssertThrowsError(try database.save(command("Two", "cd bot\n./run.sh"))) {
            XCTAssertEqual($0 as? SavedCommandError, .multiLine)
        }
        XCTAssertThrowsError(try database.save(command("Wipe", "rm -rf ./build ~/old", alias: "wipe"))) {
            XCTAssertEqual($0 as? SavedCommandError, .riskyAlias)
        }
        XCTAssertNoThrow(try database.save(command("Wipe", "rm -rf ./build ~/old")), "saved, with no alias: Run asks first")
    }

    func testAliasArgumentsJoinTheCommand() {
        XCTAssertEqual(CommandAliases.argsEnd("npm test; "), "npm test")
        XCTAssertEqual(CommandAliases.argsEnd("make dev"), "make dev")
        // The comment line has no quote in it: with interactive_comments off, bash would read a ' there as opening one.
        for shell in CommandAliases.Shell.allCases {
            let first = CommandAliases.render([.init(name: "bot", command: "x")], shell: shell).split(separator: "\n").first
            XCTAssertFalse(first?.contains("'") ?? true, "\(shell)")
        }
    }

    func testSavedByItsAliasIsNotOffered() throws {
        let store = SavedCommandsStore(database: { self.database })
        try database.save(command("Run bot", "./run_bot.sh start", alias: "bot", project: "/p/ibd50"))
        store.loadIfNeeded()
        XCTAssertTrue(store.isSaved("bot", project: "/p/ibd50"))
        XCTAssertTrue(store.isSaved("bot --dry-run", project: "/p/ibd50"))
        XCTAssertFalse(store.isSaved("botany", project: "/p/ibd50"))
    }

    func testShownSplitsProjectAndEverywhere() {
        let all = [command("b", "b", uses: 1), command("a", "a", uses: 5), command("c", "c", project: nil),
                   command("w", "w", project: "/p/web")]
        let shown = SavedCommands.shown(all, project: "/p/ibd50")
        XCTAssertEqual(shown.here.map(\.name), ["a", "b"], "most used first")
        XCTAssertEqual(shown.everywhere.map(\.name), ["c"])
        XCTAssertEqual(SavedCommands.shown(all, project: nil).here, [])
        XCTAssertEqual(SavedCommands.aliases([command("x", "./x", alias: "x"), command("y", "./y")]),
                       [CommandAliases.Alias(name: "x", command: "./x", projectFolder: "/p/ibd50")])
    }

    func testSuggestedName() {
        XCTAssertEqual(SavedCommands.suggestedName(for: "./run_bot.sh start"), "run_bot.sh start")
        XCTAssertEqual(SavedCommands.suggestedName(for: "echo one\necho two"), "echo one")
        XCTAssertEqual(SavedCommands.suggestedName(for: String(repeating: "a", count: 60)).count, 40)
    }

    // MARK: The offer and history

    func testOffersOnlyLinesWorthSaving() {
        for line in ["claude", "claude -c", "claude --resume abc123", "codex", "agy", "/opt/homebrew/bin/claude",
                     "npx opencode", "FOO=1 claude", "sudo codex", "ls", "y", "npm", "make", "cd src",
                     "cd ~/projects/coral", "git status", "git pull", "clear", "vim README.md", "  ", ""] {
            XCTAssertFalse(SavedCommandsStore.worthOffering(line), line)
        }
        for line in ["./run_bot.sh restart", "./deploy.sh", "docker compose up -d", "npm run dev -- --port 3001",
                     "git log --oneline -20", "cat log.txt | grep error", "make clean && make", "~/bin/sync",
                     "PORT=3001 npm run dev"] {
            XCTAssertTrue(SavedCommandsStore.worthOffering(line), line)
        }
        XCTAssertFalse(SavedCommandsStore.worthOffering(String(repeating: "a ", count: 300)), "over 400 characters")
    }

    func testRunCountsInTheProjectOnly() throws {
        let now = Date()
        for (text, folder, ago) in [("./run_bot.sh restart", "/p/ibd50", 60.0), ("./run_bot.sh restart", "/p/ibd50/src", 3600),
                                    ("./run_bot.sh restart", "/p/ibd50", 2 * 86400), ("./run_bot.sh restart", "/p/ibd50", 9 * 86400),
                                    ("./run_bot.sh restart", "/p/ibd500", 60), ("./run_bot.sh restart", "/p/web", 60),
                                    ("ls", "/p/ibd50", 30)] {
            try database.addShellCommand(CommandEntry(text: text, folder: folder, exit: 0, at: now.addingTimeInterval(-ago)))
        }
        let week = now.addingTimeInterval(-7 * 86400)
        XCTAssertEqual(try database.runCount(of: "./run_bot.sh restart", inProject: "/p/ibd50", since: week), 3,
                       "the folder and below, this week; not /p/ibd500")
        XCTAssertEqual(try database.recentCommands(inProject: "/p/ibd50", limit: 8), ["ls", "./run_bot.sh restart"])
        XCTAssertFalse(try database.offerDismissed("./run_bot.sh restart", project: "/p/ibd50"))
        try database.dismissOffer(of: "./run_bot.sh restart", project: "/p/ibd50")
        try database.dismissOffer(of: "./run_bot.sh restart", project: "/p/ibd50")
        XCTAssertTrue(try database.offerDismissed("./run_bot.sh restart", project: "/p/ibd50"))
        XCTAssertFalse(try database.offerDismissed("./run_bot.sh restart", project: "/p/web"))
    }

    func testStoreTracksRunsAndPicksTheClickedLine() {
        let store = SavedCommandsStore(database: { self.database })
        store.tab("t1", runs: .init(text: "./run_bot.sh start", folder: "/p/ibd50"))
        let bot = command("Run bot", "./run_bot.sh start", alias: "bot")
        XCTAssertEqual(store.runningTab(of: bot, among: ["t0", "t1"]), "t1")
        store.tab("t1", runs: nil)
        XCTAssertNil(store.runningTab(of: bot, among: ["t1"]))
        store.tab("t2", runs: .init(text: "bot --dry-run", folder: "/p/ibd50"))
        XCTAssertEqual(store.runningTab(of: bot, among: ["t2"]), "t2", "run by its alias")
        store.tab("t2", runs: .init(text: "botany", folder: "/p/ibd50"))
        XCTAssertNil(store.runningTab(of: bot, among: ["t2"]))
        store.tab("t3", runs: .init(text: "git status", folder: "/p"))
        store.tab("t3", runs: nil)
        store.tab("t3", runs: .init(text: "make test", folder: "/p"))
        store.tab("t3", runs: nil)
        XCTAssertEqual(store.line(in: "t3", rowText: "~/p ❯ git status"), "git status")
        XCTAssertEqual(store.line(in: "t3", rowText: "some output"), "make test", "else the last")
        XCTAssertEqual(store.lastFolder["t3"], "/p")
        store.tabClosed("t3")
        XCTAssertNil(store.line(in: "t3", rowText: nil))
    }

    func testRunSectionsFilterAllThree() throws {
        let store = SavedCommandsStore(database: { self.database })
        let folder = root.path
        try database.save(command("Run bot", "./run_bot.sh start", alias: "bot", project: folder))
        try database.save(command("Free port 3000", "lsof -ti :3000 | xargs kill", alias: "freeport", project: nil))
        store.loadIfNeeded()
        let all = RunPanel.sections(project: folder, query: "", store: store)
        XCTAssertEqual(all.here.count, 1)
        XCTAssertEqual(all.everywhere.count, 1)
        XCTAssertEqual(RunPanel.sections(project: folder, query: "freep", store: store).all.count, 1, "by alias")
        XCTAssertEqual(RunPanel.sections(project: folder, query: "run_bot", store: store).here.count, 1, "by command")
        XCTAssertEqual(RunPanel.sections(project: nil, query: "", store: store).here.count, 0, "Home: Everywhere only")
        XCTAssertTrue(store.isSaved("./run_bot.sh start", project: folder))
        XCTAssertFalse(store.isSaved("./run_bot.sh start", project: "/elsewhere"))
    }

    // MARK: Found in the project

    func testFindsScriptsPackageMakeAndJust() throws {
        let fm = FileManager.default
        let script = root.appendingPathComponent("run_bot.sh")
        try "#!/bin/sh\necho hi\n".write(to: script, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try "#!/bin/sh\n".write(to: root.appendingPathComponent("notrunnable.sh"), atomically: true, encoding: .utf8)
        try #"{"scripts": {"dev": "next dev", "bad; rm -rf /": "x"}}"#
            .write(to: root.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try "".write(to: root.appendingPathComponent("pnpm-lock.yaml"), atomically: true, encoding: .utf8)
        try ".PHONY: test\nCC := clang\nREGISTRY = ghcr.io:443/org\nCFLAGS += -I a:b\ntest: build\n\tgo test\nbuild lint:\n\tgo build\n%.o: %.c\n"
            .write(to: root.appendingPathComponent("Makefile"), atomically: true, encoding: .utf8)
        try "set shell := [\"bash\"]\ndeploy env='prod':\n  echo\nexport X := '1'\n"
            .write(to: root.appendingPathComponent("justfile"), atomically: true, encoding: .utf8)
        let found = ProjectCommands.find(in: root.path).map(\.command)
        XCTAssertEqual(found, ["./run_bot.sh", "pnpm run dev", "make test", "make build", "make lint", "just deploy"])
    }

    func testFoundNamesCarryNoShellSyntax() {
        XCTAssertTrue(ProjectCommands.isPlain("build:prod"))
        for bad in ["a b", "$(x)", "a;b", "-rf", "a`b`", "a|b", ""] { XCTAssertFalse(ProjectCommands.isPlain(bad), bad) }
    }
}
