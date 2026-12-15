import XCTest
@testable import CoralTerminal

/// How an agent starts: the command each kind gets, the one-time script and its files, and finding agents.
/// Scripts run for real against a fake agent in a temp home; no real agent CLI ever runs.
final class LaunchTests: XCTestCase {
    private var root: URL!
    /// A home with a space and a quote in its path, so every quoted path is tested.
    private var home: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("LaunchTests-\(UUID().uuidString)")
        home = root.appendingPathComponent("home it's", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Helpers

    private func launch(_ arguments: [String] = [], environment: [String: String] = [:],
                        unset: [String] = []) -> PermissionLaunch {
        PermissionLaunch(arguments: arguments, environment: environment, liveGuard: false, unsetVariables: unset)
    }

    private func mode(_ url: URL) throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
    }

    /// A fake agent: writes `$0`, each argument, its folder and some variables, NUL-separated, to `record`.
    private func fakeAgent(record: URL) throws -> URL {
        let bin = root.appendingPathComponent("bin dir/it's", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let agent = bin.appendingPathComponent("fake agent")
        let script = """
            #!/bin/sh
            {
              printf '%s\\0' "$0" "$@"
              printf 'PWD=%s\\0' "$(pwd -P)"
              printf 'HIDDEN=%s\\0' "${HIDDEN-unset}"
              printf 'EXPORTED=%s\\0' "${EXPORTED-unset}"
              printf 'CLAUDECODE=%s\\0' "${CLAUDECODE-unset}"
              printf 'CLAUDE_CODE_CHILD_SESSION=%s\\0' "${CLAUDE_CODE_CHILD_SESSION-unset}"
            } > \(Shell.quote(record.path))
            """
        try script.write(to: agent, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agent.path)
        return agent
    }

    private struct Run { var status: Int32; var out: String }

    /// Runs `script` the way the tab's shell would (`sh <path>`), with a parent environment that holds a hidden
    /// secret and the variables a parent Claude leaves behind. stdout isn't a terminal.
    private func run(_ script: StartScript) throws -> Run {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.scriptURL.path]
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": home.path, "HIDDEN": "secret-value",
                               "CLAUDECODE": "1", "CLAUDE_CODE_CHILD_SESSION": "1"]
        process.currentDirectoryURL = root
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Run(status: process.terminationStatus, out: String(decoding: data, as: UTF8.self))
    }

    private func syntaxCheck(_ url: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-n", url.path]
        let err = Pipe()
        process.standardError = err
        try process.run()
        process.waitUntilExit()
        let message = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(process.terminationStatus, 0, message)
    }

    private func workFolder() throws -> URL {
        let folder = root.appendingPathComponent("work dir/it's here", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    // MARK: promptText

    func testPromptTextTrimsAndGuardsALeadingDash() {
        XCTAssertEqual(StartScript.promptText("  fix the bug \n"), "fix the bug")
        XCTAssertEqual(StartScript.promptText("--help me"), " --help me")
        XCTAssertEqual(StartScript.promptText("\n -rf everything"), " -rf everything")
        XCTAssertEqual(StartScript.promptText("a - b"), "a - b")
        XCTAssertEqual(StartScript.promptText("@README.md please review"), " @README.md please review",
                       "pi reads a word starting with @ as a file to include")
        XCTAssertEqual(StartScript.promptText("line 1\nline 2"), "line 1\nline 2")
    }

    /// K10 review: a one-word task (`update`, `logout`, `mcp`, `exec`, `apply`, `doctor`, `install`) is still a message,
    /// for every start: a leading space, so no CLI matches it as its subcommand. A person's own slash command stays one.
    func testPromptTextKeepsAOneWordTaskAMessageAndASlashCommandAsTyped() {
        for word in ["update", "logout", "mcp", "exec", "apply", "doctor", "install", "resume"] {
            XCTAssertEqual(StartScript.promptText(word), " " + word)
        }
        XCTAssertEqual(StartScript.promptText("/review"), " /review", "one word, so spaced; Claude Code trims and still runs it")
        XCTAssertEqual(StartScript.promptText("/review the auth module"), "/review the auth module")
        XCTAssertEqual(StartScript.promptText("fix the login bug"), "fix the login bug")
    }

    // MARK: Script, run for real

    /// Every kind, with a stand-in CLI that records its words: a one-word task reaches it as " logout", never as the
    /// bare word a CLI would take for its subcommand.
    func testAOneWordTaskReachesEveryKindAsAMessage() throws {
        let folder = try workFolder()
        for kind in [AgentKind.claudeCode, .codex, .copilot, .openCode] {
            let record = root.appendingPathComponent("record-\(kind.rawValue)")
            let agent = try fakeAgent(record: record)
            let command = StartCommand.make(kind: kind, executable: agent, launch: launch(), model: nil)
            let script = StartScript.make(home: home)
            try script.write(command: command, workingFolder: folder.path, agentName: kind.displayName, folderShown: "~/x", task: "logout")
            XCTAssertEqual(try run(script).status, 0, kind.rawValue)
            let fields = String(decoding: try Data(contentsOf: record), as: UTF8.self).split(separator: "\0").map(String.init)
            let words = Array(command.words.drop { $0 != agent.path })
            let argv = Array(fields.prefix(words.count + (command.promptFlag == nil ? 1 : 2)))
            XCTAssertEqual(argv.last, " logout", kind.rawValue)
            XCTAssertFalse(argv.contains("logout"), kind.rawValue)
        }
    }

    func testScriptStartsTheAgentWithTheTaskAsOneWord() throws {
        let record = root.appendingPathComponent("record")
        let agent = try fakeAgent(record: record)
        let folder = try workFolder()
        let pwned = root.appendingPathComponent("pwned")
        let task = """
            Fix the "login" bug, it's in 'auth'
            then $(touch \(pwned.path)) and `touch \(pwned.path)2` ; echo $HOME
            last line \\n
            """
        let command = StartCommand.make(
            kind: .copilot, executable: agent,
            launch: launch(["--plugin-dir", "/guard dir/it's"], environment: ["EXPORTED": "a 'b' $c `d`"],
                           unset: ["HIDDEN"]),
            model: "gpt-6")
        XCTAssertEqual(Array(command.words.prefix(3)), ["/usr/bin/env", "-u", "HIDDEN"])

        let script = StartScript.make(home: home)
        try script.write(command: command, workingFolder: folder.path, agentName: "Copilot",
                         folderShown: "~/work dir/it's here", task: task)
        let text = try String(contentsOf: script.scriptURL, encoding: .utf8)
        XCTAssertEqual(text, script.text(command: command, workingFolder: folder.path, agentName: "Copilot",
                                         folderShown: "~/work dir/it's here"))
        XCTAssertEqual(try String(contentsOf: script.promptURL, encoding: .utf8), task)
        for piece in ["login", "touch", "auth", "last line"] { XCTAssertFalse(text.contains(piece), piece) }
        try syntaxCheck(script.scriptURL)

        let result = try run(script)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.out, "")
        let fields = String(decoding: try Data(contentsOf: record), as: UTF8.self)
            .split(separator: "\0", omittingEmptySubsequences: false).map(String.init).dropLast()
        let words = Array(command.words.drop { $0 != agent.path })
        let argv = Array(fields.prefix(words.count + 2))
        XCTAssertEqual(argv, words + ["-i", task])
        XCTAssertEqual(argv.last?.components(separatedBy: "\n").count, 3)
        XCTAssertEqual(Array(fields.dropFirst(words.count + 2)), [
            "PWD=\(Worktrees.canonical(folder.path))",
            "HIDDEN=unset", "EXPORTED=a 'b' $c `d`", "CLAUDECODE=unset", "CLAUDE_CODE_CHILD_SESSION=unset",
        ])
        XCTAssertFalse(FileManager.default.fileExists(atPath: pwned.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: pwned.path + "2"))
        XCTAssertEqual(script.readStatus(), .started)
        XCTAssertFalse(FileManager.default.fileExists(atPath: script.scriptURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: script.promptURL.path))
    }

    /// The task is the last word for Claude Code, after the session id and model.
    func testScriptPassesTheTaskLastWithoutAFlag() throws {
        let record = root.appendingPathComponent("record")
        let agent = try fakeAgent(record: record)
        let folder = try workFolder()
        let command = StartCommand.make(kind: .claudeCode, executable: agent, launch: launch(), model: "opus")
        let script = StartScript.make(home: home)
        try script.write(command: command, workingFolder: folder.path, agentName: "Claude Code",
                         folderShown: "~/x", task: "-v please")
        try syntaxCheck(script.scriptURL)
        XCTAssertEqual(try run(script).status, 0)
        let fields = String(decoding: try Data(contentsOf: record), as: UTF8.self)
            .split(separator: "\0").map(String.init)
        XCTAssertEqual(Array(fields.prefix(command.words.count + 1)), command.words + [" -v please"])
    }

    /// A quick start has no task: no task file, and the agent runs with its words alone, so it opens on its own
    /// prompt. Every other step stays.
    func testScriptWithNoTaskStartsTheAgentBare() throws {
        let folder = try workFolder()
        for task: String? in [nil, "", "  \n "] {
            let record = root.appendingPathComponent("record-\(UUID().uuidString)")
            let agent = try fakeAgent(record: record)
            let command = StartCommand.make(kind: .copilot, executable: agent,
                                            launch: launch(environment: ["EXPORTED": "x"], unset: ["HIDDEN"]),
                                            model: "gpt-6")
            XCTAssertEqual(command.promptFlag, "-i")
            let script = StartScript.make(home: home)
            try script.write(command: command, workingFolder: folder.path, agentName: "Copilot", folderShown: "~/x",
                             task: task)
            XCTAssertFalse(FileManager.default.fileExists(atPath: script.promptURL.path), "no task file")
            let text = try String(contentsOf: script.scriptURL, encoding: .utf8)
            XCTAssertEqual(text, script.text(command: command, workingFolder: folder.path, agentName: "Copilot",
                                             folderShown: "~/x", withTask: false))
            XCTAssertFalse(text.contains("prompt"), text)
            XCTAssertFalse(text.contains("'-i'"), text)
            let exec = "exec " + command.words.map(Shell.quote).joined(separator: " ")
            XCTAssertTrue(text.hasSuffix(exec + "\n"), text)
            // Every other line is the same as a start with a task, in the same order.
            let withTask = script.text(command: command, workingFolder: folder.path, agentName: "Copilot",
                                       folderShown: "~/x").components(separatedBy: "\n")
            XCTAssertEqual(withTask.filter { !$0.contains("prompt") }, text.components(separatedBy: "\n")
                .filter { $0 != exec })
            try syntaxCheck(script.scriptURL)

            let result = try run(script)
            XCTAssertEqual(result.status, 0)
            XCTAssertEqual(result.out, "")
            let fields = String(decoding: try Data(contentsOf: record), as: UTF8.self)
                .split(separator: "\0", omittingEmptySubsequences: false).map(String.init).dropLast()
            let words = Array(command.words.drop { $0 != agent.path })
            XCTAssertEqual(Array(fields.prefix(words.count)), words)
            XCTAssertEqual(Array(fields.dropFirst(words.count)), [
                "PWD=\(Worktrees.canonical(folder.path))",
                "HIDDEN=unset", "EXPORTED=x", "CLAUDECODE=unset", "CLAUDE_CODE_CHILD_SESSION=unset",
            ], "argv is the words exactly")
            XCTAssertEqual(script.readStatus(), .started)
            XCTAssertFalse(FileManager.default.fileExists(atPath: script.scriptURL.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: script.promptURL.path))
        }
    }

    func testMissingExecutable() throws {
        let gone = root.appendingPathComponent("gone dir/it's/claude")
        let command = StartCommand.make(kind: .claudeCode, executable: gone, launch: launch(), model: nil)
        let script = StartScript.make(home: home)
        try script.write(command: command, workingFolder: try workFolder().path, agentName: "Claude Code",
                         folderShown: "~/x", task: "hi")
        try syntaxCheck(script.scriptURL)
        let result = try run(script)
        XCTAssertEqual(result.status, 127)
        XCTAssertEqual(result.out, "Coral: claude isn't on this Mac anymore, so Claude Code didn't start.\n")
        XCTAssertEqual(script.readStatus(), .missing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: script.promptURL.path))
    }

    func testMissingFolder() throws {
        let agent = try fakeAgent(record: root.appendingPathComponent("record"))
        let command = StartCommand.make(kind: .codex, executable: agent, launch: launch(), model: nil)
        let script = StartScript.make(home: home)
        try script.write(command: command, workingFolder: root.appendingPathComponent("no such/it's").path,
                         agentName: "Codex", folderShown: "~/code/it's gone", task: "hi")
        let result = try run(script)
        XCTAssertEqual(result.status, 1)
        XCTAssertEqual(result.out, "Coral: ~/code/it's gone is gone, so Codex didn't start.\n")
        XCTAssertEqual(script.readStatus(), .noFolder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("record").path))
    }

    func testMissingPromptFile() throws {
        let agent = try fakeAgent(record: root.appendingPathComponent("record"))
        let command = StartCommand.make(kind: .codex, executable: agent, launch: launch(), model: nil)
        let script = StartScript.make(home: home)
        try script.write(command: command, workingFolder: try workFolder().path, agentName: "Codex",
                         folderShown: "~/x", task: "hi")
        try FileManager.default.removeItem(at: script.promptURL)
        XCTAssertEqual(try run(script).status, 1)
        XCTAssertEqual(script.readStatus(), .failed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: script.scriptURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("record").path))
    }

    func testUnreadablePromptFile() throws {
        let agent = try fakeAgent(record: root.appendingPathComponent("record"))
        let command = StartCommand.make(kind: .codex, executable: agent, launch: launch(), model: nil)
        let script = StartScript.make(home: home)
        try script.write(command: command, workingFolder: try workFolder().path, agentName: "Codex",
                         folderShown: "~/x", task: "hi")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: script.promptURL.path)
        XCTAssertEqual(try run(script).status, 1)
        XCTAssertEqual(script.readStatus(), .failed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: script.promptURL.path))
    }

    // MARK: Files

    func testTypedLineQuotesThePath() {
        let script = StartScript(id: "0123456789ab", folder: StartScript.folder(home: URL(fileURLWithPath: "/Users/o'k")))
        XCTAssertEqual(script.typedLine, #" sh '/Users/o'\''k/.coral/start/0123456789ab.sh'"#)
    }

    func testMakeGivesFreshHexIDs() {
        let ids = (0..<20).map { _ in StartScript.make(home: home).id }
        XCTAssertEqual(Set(ids).count, 20)
        for id in ids {
            XCTAssertEqual(id.count, 12)
            XCTAssertTrue(id.allSatisfy { "0123456789abcdef".contains($0) }, id)
        }
        XCTAssertEqual(StartScript.make(home: home).folder, home.appendingPathComponent(".coral/start", isDirectory: true))
    }

    func testWriteMakesPrivateFilesAndFolders() throws {
        let command = StartCommand.make(kind: .codex, executable: URL(fileURLWithPath: "/bin/echo"), launch: launch(),
                                        model: nil)
        let script = StartScript.make(home: home)
        try script.write(command: command, workingFolder: "/", agentName: "Codex", folderShown: "/", task: "hi")
        XCTAssertEqual(try mode(home.appendingPathComponent(".coral")), 0o700)
        XCTAssertEqual(try mode(script.folder), 0o700)
        XCTAssertEqual(try mode(script.scriptURL), 0o600)
        XCTAssertEqual(try mode(script.promptURL), 0o600)
    }

    func testWriteTightensALooseFolder() throws {
        let folder = StartScript.folder(home: home)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        let command = StartCommand.make(kind: .codex, executable: URL(fileURLWithPath: "/bin/echo"), launch: launch(),
                                        model: nil)
        try StartScript.make(home: home).write(command: command, workingFolder: "/", agentName: "Codex",
                                               folderShown: "/", task: "hi")
        XCTAssertEqual(try mode(folder), 0o700)
    }

    func testWriteRefusesALinkedCoralFolder() throws {
        let elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".coral"),
                                                   withDestinationURL: elsewhere)
        let command = StartCommand.make(kind: .codex, executable: URL(fileURLWithPath: "/bin/echo"), launch: launch(),
                                        model: nil)
        XCTAssertThrowsError(try StartScript.make(home: home).write(
            command: command, workingFolder: "/", agentName: "Codex", folderShown: "/", task: "hi"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path), [])
    }

    func testWriteRefusesALinkedStartFolder() throws {
        let elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".coral"),
                                                withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: StartScript.folder(home: home), withDestinationURL: elsewhere)
        let command = StartCommand.make(kind: .codex, executable: URL(fileURLWithPath: "/bin/echo"), launch: launch(),
                                        model: nil)
        XCTAssertThrowsError(try StartScript.make(home: home).write(
            command: command, workingFolder: "/", agentName: "Codex", folderShown: "/", task: "hi"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path), [])
    }

    func testWriteNeverOverwrites() throws {
        let command = StartCommand.make(kind: .codex, executable: URL(fileURLWithPath: "/bin/echo"), launch: launch(),
                                        model: nil)
        let script = StartScript.make(home: home)
        try FileManager.default.createDirectory(at: script.folder, withIntermediateDirectories: true)
        // A task file already there: nothing is written.
        try Data("theirs".utf8).write(to: script.promptURL)
        XCTAssertThrowsError(try script.write(command: command, workingFolder: "/", agentName: "Codex",
                                              folderShown: "/", task: "mine"))
        XCTAssertEqual(try String(contentsOf: script.promptURL, encoding: .utf8), "theirs")
        XCTAssertFalse(FileManager.default.fileExists(atPath: script.scriptURL.path))
        // A script already there: the task file just written is removed again.
        try FileManager.default.removeItem(at: script.promptURL)
        try Data("theirs".utf8).write(to: script.scriptURL)
        XCTAssertThrowsError(try script.write(command: command, workingFolder: "/", agentName: "Codex",
                                              folderShown: "/", task: "mine"))
        XCTAssertEqual(try String(contentsOf: script.scriptURL, encoding: .utf8), "theirs")
        XCTAssertFalse(FileManager.default.fileExists(atPath: script.promptURL.path))
        // A link where the task file goes is never followed.
        try FileManager.default.removeItem(at: script.scriptURL)
        let target = root.appendingPathComponent("target")
        try FileManager.default.createSymbolicLink(at: script.promptURL, withDestinationURL: target)
        XCTAssertThrowsError(try script.write(command: command, workingFolder: "/", agentName: "Codex",
                                              folderShown: "/", task: "mine"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    }

    func testReadStatus() throws {
        let script = StartScript.make(home: home)
        XCTAssertNil(script.readStatus())
        try FileManager.default.createDirectory(at: script.folder, withIntermediateDirectories: true)
        for (text, status) in [("started\n", StartScript.Status.started), ("  missing ", .missing),
                               ("nofolder\n", .noFolder), ("failed", .failed)] {
            try Data(text.utf8).write(to: script.statusURL)
            XCTAssertEqual(script.readStatus(), status, text)
        }
        for text in ["", "started; rm -rf ~", "STARTED", "noFolder"] {
            try Data(text.utf8).write(to: script.statusURL)
            XCTAssertNil(script.readStatus(), text)
        }
    }

    func testCleanUpRemovesEveryFile() throws {
        let script = StartScript.make(home: home)
        let command = StartCommand.make(kind: .codex, executable: URL(fileURLWithPath: "/bin/echo"), launch: launch(),
                                        model: nil)
        try script.write(command: command, workingFolder: "/", agentName: "Codex", folderShown: "/", task: "hi")
        try Data("started\n".utf8).write(to: script.statusURL)
        script.cleanUp()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: script.folder.path), [])
        script.cleanUp()
    }

    func testSweepRemovesOnlyOldStartFiles() throws {
        let folder = StartScript.folder(home: home)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = Date().addingTimeInterval(-25 * 3600)
        for name in ["a.sh", "a.prompt", "a.status", "b.sh", "notes.txt"] {
            let url = folder.appendingPathComponent(name)
            try Data("x".utf8).write(to: url)
            if name != "b.sh" { try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path) }
        }
        StartScript.sweep(home: home)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["b.sh", "notes.txt"])
        StartScript.sweep(home: home, olderThan: 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["notes.txt"])
        // No folder: nothing to do.
        StartScript.sweep(home: root.appendingPathComponent("nobody"))
    }

    // MARK: StartCommand

    private let exe = URL(fileURLWithPath: "/Users/me/my tools/it's/agent")

    func testClaudeCode() throws {
        let command = StartCommand.make(kind: .claudeCode, executable: exe,
                                        launch: launch(["--settings", "/g/claude-settings.json"],
                                                       environment: ["CORAL_GUARD_AGENT": "A1"]),
                                        model: "opus")
        let id = try XCTUnwrap(command.sessionID)
        XCTAssertNotNil(UUID(uuidString: id))
        XCTAssertEqual(id, id.lowercased())
        XCTAssertEqual(command.words, [exe.path, "--settings", "/g/claude-settings.json", "--session-id", id,
                                       "--model", "opus"])
        XCTAssertNil(command.promptFlag)
        XCTAssertEqual(command.environment, ["CORAL_GUARD_AGENT": "A1"])

        let given = "0F3A2B4C-1D2E-4F50-8A9B-0C1D2E3F4A5B"
        let picked = StartCommand.make(kind: .claudeCode, executable: exe, launch: launch(), model: nil,
                                       sessionID: given)
        XCTAssertEqual(picked.sessionID, given.lowercased())
        XCTAssertEqual(picked.words, [exe.path, "--session-id", given.lowercased()])
        let notUUID = StartCommand.make(kind: .claudeCode, executable: exe, launch: launch(), model: nil,
                                        sessionID: "--dangerously-skip-permissions")
        XCTAssertNotEqual(notUUID.sessionID, "--dangerously-skip-permissions")
        XCTAssertNotNil(notUUID.sessionID.flatMap(UUID.init(uuidString:)))
    }

    func testCodex() {
        let command = StartCommand.make(kind: .codex, executable: exe, launch: launch(["-c", "x=1"]),
                                        model: "gpt-6-mini")
        XCTAssertEqual(command.words, [exe.path, "-c", "x=1", "-m", "gpt-6-mini"])
        XCTAssertNil(command.promptFlag)
        XCTAssertNil(command.sessionID)
        XCTAssertEqual(StartCommand.make(kind: .codex, executable: exe, launch: launch(), model: nil).words, [exe.path])
    }

    func testCopilot() {
        let command = StartCommand.make(kind: .copilot, executable: exe, launch: launch(["--plugin-dir", "/g"]),
                                        model: "claude-sonnet-5")
        XCTAssertEqual(command.words, [exe.path, "--plugin-dir", "/g", "--model", "claude-sonnet-5"])
        XCTAssertEqual(command.promptFlag, "-i")
    }

    func testOpenCodeMergesTheModelIntoItsConfig() throws {
        let config = #"{"permission":{"vercel_*":"deny"},"plugin":["file:///guard/opencode/"]}"#
        let command = StartCommand.make(
            kind: .openCode, executable: exe,
            launch: launch(["--standalone"], environment: ["OPENCODE_CONFIG_CONTENT": config, "CORAL_GUARD_AGENT": "A1"]),
            model: "anthropic/claude-sonnet-5")
        XCTAssertEqual(command.words, [exe.path, "--standalone"])
        XCTAssertEqual(command.promptFlag, "--prompt")
        XCTAssertEqual(command.environment["OPENCODE_CONFIG_CONTENT"],
                       #"{"model":"anthropic/claude-sonnet-5","permission":{"vercel_*":"deny"},"plugin":["file:///guard/opencode/"]}"#)
        XCTAssertEqual(command.environment["CORAL_GUARD_AGENT"], "A1")

        // No config yet: one with just the model; "--standalone" added.
        let fresh = StartCommand.make(kind: .openCode, executable: exe, launch: launch(), model: "openai/gpt-6")
        XCTAssertEqual(fresh.words, [exe.path, "--standalone"])
        XCTAssertEqual(fresh.environment, ["OPENCODE_CONFIG_CONTENT": #"{"model":"openai/gpt-6"}"#])

        // Twice in the launch: once in the words. No model: config untouched.
        let twice = StartCommand.make(kind: .openCode, executable: exe,
                                      launch: launch(["--standalone", "--x", "--standalone"],
                                                     environment: ["OPENCODE_CONFIG_CONTENT": config]),
                                      model: nil)
        XCTAssertEqual(twice.words, [exe.path, "--standalone", "--x"])
        XCTAssertEqual(twice.environment["OPENCODE_CONFIG_CONTENT"], config)

        // The real launch PermissionLaunch makes for OpenCode.
        var rules = PermissionRules()
        rules.setTool("vercel", on: false)
        let real = PermissionLaunch.withoutGuard(kind: .openCode, rules: rules, servers: ["vercel"])
        let started = StartCommand.make(kind: .openCode, executable: exe, launch: real, model: "a/b")
        XCTAssertEqual(started.words.filter { $0 == "--standalone" }.count, 1)
        let merged = try XCTUnwrap(started.environment["OPENCODE_CONFIG_CONTENT"])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(merged.utf8)) as? [String: Any])
        XCTAssertEqual(object["model"] as? String, "a/b")
        XCTAssertEqual(object["permission"] as? [String: String], ["vercel_*": "deny"])
    }

    func testUnsafeModelIsDropped() {
        for model in ["-rf", "a b", "--dangerously-skip-permissions", "$(id)", ""] {
            XCTAssertEqual(StartCommand.make(kind: .codex, executable: exe, launch: launch(), model: model).words,
                           [exe.path], model)
            XCTAssertEqual(StartCommand.make(kind: .openCode, executable: exe, launch: launch(), model: model)
                .environment, [:], model)
        }
    }

    func testHiddenVariablesGoThroughEnv() {
        let command = StartCommand.make(kind: .codex, executable: exe,
                                        launch: launch(["-c", "y=2"], unset: ["AWS_SECRET", "GH_TOKEN", "bad name"]),
                                        model: "gpt-6")
        XCTAssertEqual(command.words, ["/usr/bin/env", "-u", "AWS_SECRET", "-u", "GH_TOKEN", exe.path, "-c", "y=2",
                                       "-m", "gpt-6"])
    }

    func testBadVariableNamesAreDropped() {
        let command = StartCommand.make(kind: .codex, executable: exe,
                                        launch: launch(environment: ["GOOD_1": "a", "BAD-KEY": "b", "x;rm": "c",
                                                                     "1ST": "d"]),
                                        model: nil)
        XCTAssertEqual(command.environment, ["GOOD_1": "a"])
    }

    // MARK: InstalledAgents

    func testVersionFromOutput() {
        XCTAssertEqual(InstalledAgents.version(fromOutput: "2.1.311 (Claude Code)"), "2.1.311")
        XCTAssertEqual(InstalledAgents.version(fromOutput: "codex-cli 0.162.0"), "0.162.0")
        XCTAssertEqual(InstalledAgents.version(fromOutput: "opencode 1.2.4\n"), "1.2.4")
        XCTAssertEqual(InstalledAgents.version(fromOutput: "GitHub Copilot CLI 0.0.354.\n"), "0.0.354")
        XCTAssertNil(InstalledAgents.version(fromOutput: ""))
        XCTAssertNil(InstalledAgents.version(fromOutput: "error"))
        XCTAssertNil(InstalledAgents.version(fromOutput: "error: v2 not found"))
    }

    func testParsePATH() {
        let output = """
            Welcome back! nvm is loading __CORAL_PATH__ (old)
            __CORAL_PATH__/opt/homebrew/bin:relative/bin:/Users/me/.local/bin::/usr/bin:/opt/homebrew/bin:./x:/bin\
            __CORAL_PATH__
            [oh-my-zsh] done
            """
        XCTAssertEqual(InstalledAgents.parsePATH(output),
                       ["/opt/homebrew/bin", "/Users/me/.local/bin", "/usr/bin", "/bin"])
        XCTAssertEqual(InstalledAgents.parsePATH("__CORAL_PATH__/a:/b__CORAL_PATH__"), ["/a", "/b"])
        XCTAssertNil(InstalledAgents.parsePATH("/usr/bin:/bin"))
        XCTAssertNil(InstalledAgents.parsePATH("__CORAL_PATH__/usr/bin"))
        XCTAssertNil(InstalledAgents.parsePATH("__CORAL_PATH____CORAL_PATH__"))
        XCTAssertNil(InstalledAgents.parsePATH("__CORAL_PATH__relative:bin__CORAL_PATH__"))
    }

    /// `pi --offline --list-models` as pi 1.10 prints it, and its saved default.
    func testPisModelListAndDefault() {
        let list = """
            provider   model                               context  max-out  thinking  images
            anthropic  claude-opus-5-5                     1M       128K     yes       yes
            google     gemini-3.5-flash                    1.0M     65.5K    yes       yes
            google     gemini-3.5-flash                    1.0M     65.5K    yes       yes
            """
        let settings = Data(#"{"defaultProvider":"google","defaultModel":"gemini-3.5-flash"}"#.utf8)
        let models = AgentModelLists.pi(list: list, settings: settings)
        XCTAssertEqual(models?.options.map(\.id), ["anthropic/claude-opus-5-5", "google/gemini-3.5-flash"])
        XCTAssertEqual(models?.options.first?.name, "claude-opus-5-5 (anthropic)")
        XCTAssertEqual(models?.defaultName, "gemini-3.5-flash (google)")
        XCTAssertNil(AgentModelLists.pi(list: "No models available. Use /login or set an API key environment variable.\n",
                                        settings: nil), "no provider signed in (pi 1.10's own words)")
        XCTAssertNil(AgentModelLists.pi(list: list, settings: nil)?.defaultName)
    }

    func testTheLoginShellsPiVariables() {
        let output = "noise__CORAL_PATH__/usr/bin__CORAL_PATH__PI_CODING_AGENT_DIR=/Users/x/pi\nPI_CODING_AGENT_SESSION_DIR=\nHOME=/x\n"
        XCTAssertEqual(InstalledAgents.parseVariables(output), ["PI_CODING_AGENT_DIR": "/Users/x/pi"],
                       "only pi's, only absolute paths")
        XCTAssertEqual(InstalledAgents.parsePATH(output), ["/usr/bin"], "PATH as before")
    }

    /// The login shell's command runs in zsh, bash and fish alike: PATH, then pi's variables, nothing else.
    func testTheLoginCommandRunsInEveryShell() throws {
        let script = #"printf "__CORAL_PATH__%s__CORAL_PATH__" "$PATH"; "# + InstalledAgents.variablesCommand
        for shell in ["/bin/zsh", "/bin/bash", "/bin/tcsh", "/bin/csh", "/opt/homebrew/bin/fish", "/usr/local/bin/fish"]
        where FileManager.default.isExecutableFile(atPath: shell) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: shell)
            p.arguments = ["-c", script]
            p.environment = ["PATH": "/usr/bin:/bin", "PI_CODING_AGENT_DIR": "/Users/x/pi", "SECRET": "nope"]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            try p.run()
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            XCTAssertEqual(InstalledAgents.parsePATH(text), ["/usr/bin", "/bin"], shell)
            XCTAssertEqual(InstalledAgents.parseVariables(text), ["PI_CODING_AGENT_DIR": "/Users/x/pi"], shell)
            XCTAssertFalse(text.contains("nope"), "\(shell): nothing else leaves the shell")
        }
    }

    func testNamesAndInstallPages() {
        XCTAssertEqual(InstalledAgents.kinds, [.claudeCode, .codex, .openCode, .copilot, .antigravity, .pi])
        XCTAssertEqual(InstalledAgents.kinds.map(InstalledAgents.executableName), ["claude", "codex", "opencode", "copilot", "agy", "pi"])
        XCTAssertEqual(InstalledAgents.installURL(.pi).absoluteString, "https://pi.dev")
        XCTAssertEqual(InstalledAgents.installURL(.antigravity).absoluteString, "https://antigravity.google/docs/cli")
        XCTAssertEqual(InstalledAgents.installURL(.claudeCode).absoluteString,
                       "https://docs.anthropic.com/en/docs/claude-code/setup")
        XCTAssertEqual(InstalledAgents.installURL(.codex).absoluteString, "https://github.com/openai/codex")
        XCTAssertEqual(InstalledAgents.installURL(.openCode).absoluteString, "https://opencode.ai/docs")
        XCTAssertEqual(InstalledAgents.installURL(.copilot).absoluteString, "https://github.com/github/copilot-cli")
    }

    func testLocateOnALoginPATH() throws {
        let fm = FileManager.default
        let plain = root.appendingPathComponent("plain", isDirectory: true)
        let shims = root.appendingPathComponent("mise shims", isDirectory: true)
        try fm.createDirectory(at: plain, withIntermediateDirectories: true)
        try fm.createDirectory(at: shims.appendingPathComponent("codex"), withIntermediateDirectories: true)
        try Data().write(to: plain.appendingPathComponent("opencode"))
        try Data().write(to: shims.appendingPathComponent("opencode"))
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shims.appendingPathComponent("opencode").path)
        let dirs = ["relative", plain.path, shims.path]
        XCTAssertEqual(InstalledAgents.locate("opencode", in: dirs)?.path, shims.appendingPathComponent("opencode").path)
        XCTAssertNil(InstalledAgents.locate("codex", in: dirs))
        XCTAssertNil(InstalledAgents.locate("../plain/opencode", in: dirs))
        XCTAssertNil(InstalledAgents.locate("", in: dirs))
    }
}
