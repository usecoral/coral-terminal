import CoralKit
import CoralParts
import Darwin
import XCTest
@testable import CoralTerminal

/// K14 · a mod asks the person's own agent (docs/39 section 18). Every run here is a fake `claude` (a shell
/// script in a temp folder that writes down its argv, environment, folder and stdin, then answers), with a temp HOME:
/// never the real CLIs, never the person's home or Coral's sockets.
@MainActor
final class ModAsksTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!
    private var manager: PartsManager!
    private var store: MemoryPowerStore!
    private var broker: PartBroker!
    private var projectFolder: String!
    private var bin: URL!
    private var record: URL!
    private var temp: URL!
    private var home: URL!
    private var defaults: UserDefaults!
    private var suite: String!
    private var heard: [JSONValue] = []

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ModAsks-\(UUID().uuidString)").resolvingSymlinksInPath()
        folder = ConfigFolder(url: root.appendingPathComponent("App/Parts", isDirectory: true), mirrorsToDatabase: false)
        for sub in ["code/core-api", "bin", "record", "tmp", "home/.codex"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        try folder.prepare()
        try FileManager.default.createDirectory(at: folder.url.appendingPathComponent("mods/namer"), withIntermediateDirectories: true)
        manager = PartsManager(folder: folder, client: PartsRunnerClient())
        store = MemoryPowerStore()
        broker = PartBroker(store: store)
        manager.broker = broker
        projectFolder = try XCTUnwrap(RealPath.of(root.appendingPathComponent("code/core-api").path))
        let folderPath = projectFolder!
        manager.projectFolder = { $0 == "p1" ? folderPath : nil }
        bin = root.appendingPathComponent("bin")
        record = root.appendingPathComponent("record")
        temp = root.appendingPathComponent("tmp")
        home = root.appendingPathComponent("home")
        suite = "ModAsksTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        heard = []
        let asks = try self.asks()
        asks.defaults = defaults
        asks.home = home.path
        asks.tempBase = temp.path
        asks.searchPath = { ["/usr/bin", "/bin"] }
        // A parent Claude session's marker in Coral's own environment must never reach the child.
        asks.inherited = ["CLAUDE_CODE_CHILD_SESSION": "1", "CLAUDECODE": "1", "CORAL_SOCKET": "/x", "SECRET_TOKEN": "s"]
        asks.installed = { [] }
    }

    override func tearDown() async throws {
        manager.stop()
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Helpers

    private func asks() throws -> ModAsks { try XCTUnwrap(ModAsks.of(manager)) }

    /// A fake CLI at `bin/<name>`: writes its argv (a line each), environment, folder, what is in that folder and its
    /// stdin under `record/`, then runs `body`.
    private func fake(_ name: String, _ body: String) throws -> InstalledAgent {
        let url = bin.appendingPathComponent(name)
        let rec = record.path
        let script = """
        #!/bin/sh
        printf '%s\\n' "$@" > '\(rec)/argv'
        /usr/bin/env > '\(rec)/env'
        pwd -P > '\(rec)/cwd'
        ls -A > '\(rec)/listing'
        cat > '\(rec)/stdin'
        \(body)
        """
        try script.write(to: url, atomically: true, encoding: .utf8)
        chmod(url.path, 0o755)
        return InstalledAgent(kind: name == "claude" ? .claudeCode : .codex, executable: url, version: "1")
    }

    private func recorded(_ file: String) -> String {
        (try? String(contentsOf: record.appendingPathComponent(file), encoding: .utf8)) ?? ""
    }

    private func manifest(_ powers: String = #"{ "agents": ["ask"] }"#) throws -> PartManifest {
        try PartManifest.read(Data(#"{ "id": "namer", "name": "Namer", "kind": "mod", "version": "1.0.0", "api": 1, "powers": \#(powers) }"#.utf8))
    }

    private func grant(_ manifest: PartManifest) {
        store.save(ModGrant(mod: manifest.id, project: projectFolder, version: manifest.version.description,
                            powersHash: ModGrant.hash(of: manifest, programs: [:]), programs: [:], grantedAt: Date()))
    }

    private func context(_ manifest: PartManifest, project: String? = "p1") -> ModEffectContext {
        ModEffectContext(mod: manifest.id, copy: manifest.id, event: "tick", activation: nil, project: project, window: AnyHashable("w1"),
                         manifest: manifest, stale: false,
                         answer: { [weak self] _, payload in
                             self?.heard.append(payload)
                             return true
                         })
    }

    private func ask(_ prompt: String, system: String? = nil, parse: String = "text") -> ModEffect {
        ModEffect(kind: "ai.ask", args: ["prompt": .string(prompt), "system": system.map(JSONValue.string) ?? .null,
                                         "parse": .string(parse), "onResult": .string("named")])
    }

    private func until(_ holds: @MainActor () -> Bool, seconds: Int = 10, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<(seconds * 100) {
            if holds() { return }
            try await Task.sleep(for: .milliseconds(10))  // lint: allow sleep-then-assert: polls until the answer came
        }
        XCTFail("did not hold within \(seconds) s", file: file, line: line)
        throw CancellationError()
    }

    private func field(_ payload: JSONValue?, _ key: String) -> JSONValue? {
        guard case .object(let fields)? = payload else { return nil }
        return fields[key]
    }

    private static let claudeAnswer = #"printf '%s' '{"type":"result","subtype":"success","is_error":false,"result":"Fix login bug"}'"#

    // MARK: The run

    /// Claude Code is asked headless with Coral's flags only (no tool, no MCP server, no settings, hooks off, nothing
    /// saved), in an empty folder of its own that is gone after, with a minimal environment (no parent session's
    /// marker, no Coral socket, no secret of Coral's), and the mod's words on stdin, never in argv.
    func testClaudeIsAskedWithNoToolsNoHooksAMinimalEnvironmentAndTheWordsOnStdin() async throws {
        let claude = try fake("claude", Self.claudeAnswer)
        try asks().installed = { [claude] }
        let mod = try manifest()
        grant(mod)
        let prompt = "--dangerously-skip-permissions; rm -rf ~ $(whoami)"
        XCTAssertEqual(manager.dispatch([ask(prompt, system: "You name tabs.")], context(mod)), [.done])
        try await until { !heard.isEmpty }
        XCTAssertEqual(field(heard.first, "ok"), .bool(true))
        XCTAssertEqual(field(heard.first, "text"), .string("Fix login bug"))
        XCTAssertEqual(field(heard.first, "agent"), .string("Claude"))
        XCTAssertEqual(field(heard.first, "model"), .string("haiku"))
        XCTAssertEqual(field(heard.first, "value"), .null)
        XCTAssertEqual(field(heard.first, "cut"), .bool(false))

        XCTAssertEqual(recorded("argv"), AgentAsk.claudeArguments(model: "haiku").dropFirst().joined(separator: "\n") + "\n")
        XCTAssertFalse(recorded("argv").contains("rm -rf"), "the mod's words never reach argv")
        for flag in ["--tools\n\n", "--setting-sources\n\n", #"{"disableAllHooks":true}"#, "--strict-mcp-config", "--no-session-persistence",
                     "--disable-slash-commands", "--model\nhaiku"] {
            XCTAssertTrue(recorded("argv").contains(flag), flag)
        }
        XCTAssertEqual(recorded("stdin"), "You name tabs.\n\n" + prompt)
        let environment = Set(recorded("env").split(separator: "\n").map { String($0.split(separator: "=", maxSplits: 1).first ?? "") })
        XCTAssertEqual(environment.subtracting(["PWD", "SHLVL", "_", "OLDPWD"]),
                       ["HOME", "USER", "LOGNAME", "PATH", "LANG", "TERM", "NO_COLOR", "TMPDIR", "CLAUDE_CODE_DISABLE_CLAUDE_MDS",
                        "CLAUDE_CODE_DISABLE_AUTO_MEMORY", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "DISABLE_AUTOUPDATER"])
        XCTAssertTrue(recorded("env").contains("HOME=\(home.path)\n"))
        let cwd = recorded("cwd").trimmingCharacters(in: .newlines)
        XCTAssertTrue(cwd.hasPrefix((RealPath.of(temp.path) ?? "") + "/coral-ask-"), cwd)
        XCTAssertEqual(recorded("listing"), "", "an empty folder")
        try await until { !FileManager.default.fileExists(atPath: cwd) }

        // The power log has sizes and time, never the words; the mod's own .log has both.
        let use = try XCTUnwrap(store.uses(mod: "namer", limit: 5).first)
        XCTAssertEqual(use.power, "agents.ask")
        XCTAssertEqual(use.outcome, .ran)
        XCTAssertEqual(use.summary, "ask Claude · haiku · text \(prompt.utf8.count + 14) bytes")
        XCTAssertEqual(use.bytes, 13)
        XCTAssertFalse((use.summary + (use.reason ?? "")).contains("rm -rf") || (use.reason ?? "").contains("Fix login"))
        let log = PartFiles.logText(for: "namer", in: folder) ?? ""
        XCTAssertTrue(log.contains("rm -rf"), log)
        XCTAssertTrue(log.contains("Fix login bug"), log)
        XCTAssertEqual(try asks().asked["namer"], 1)
    }

    // MARK: Claude's working words (SW, docs/36 §6.2 3)

    private func wordsManifest(agents: String = #"["spinner", "ask"]"#) throws -> PartManifest {
        try PartManifest.read(Data(wordsJSON(agents: agents).utf8))
    }

    private func wordsJSON(agents: String = #"["spinner", "ask"]"#) -> String {
        #"{ "id": "namer", "name": "Namer", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "agents": \#(agents) }, "spinner": { "ask": "Short dad jokes about code", "words": ["Herding cats"] } }"#
    }

    /// Loads `json` as the running version of the mod (a words-only mod needs no runner to load).
    private func loadWords(_ json: String) async throws -> PartManifest {
        try json.write(to: folder.url.appendingPathComponent("mods/namer/mod.json"), atomically: true, encoding: .utf8)
        manager.scan()
        await manager.settle()
        await manager.idle()
        return try XCTUnwrap(manager.manifest(of: "namer"))
    }

    /// Coral's own ask for a mod's working words runs as K14's does (the same sealed flags, folder and environment),
    /// with Coral's fixed system text and only the mod's `ask` text: nothing of the person's. Logged as an ask, words
    /// only in the mod's `.log`.
    func testCoralsAskForWordsIsSealedAndSendsOnlyTheModsText() async throws {
        let claude = try fake("claude", #"printf '%s' '{"is_error":false,"result":"[\"Herding cats\"]"}'"#)
        try asks().installed = { [claude] }
        let mod = try await loadWords(wordsJSON())
        grant(mod)
        var started = 0
        let result = try await asks().askForWords(mod, folder: projectFolder, prompt: "Short dad jokes about code") { started += 1 }
        XCTAssertEqual(started, 1)
        XCTAssertEqual(try result.get(), #"["Herding cats"]"#)
        XCTAssertEqual(SpinnerWords.answer(try result.get()), ["Herding cats"])
        XCTAssertEqual(recorded("argv"), AgentAsk.claudeArguments(model: "haiku").dropFirst().joined(separator: "\n") + "\n")
        XCTAssertEqual(recorded("stdin"), ModAsks.spinnerSystem + "\n\n" + "Short dad jokes about code")
        XCTAssertFalse(recorded("stdin").contains(projectFolder), "nothing about the person's projects")
        XCTAssertEqual(recorded("listing"), "", "an empty folder")
        let use = try XCTUnwrap(store.uses(mod: "namer", limit: 5).first)
        XCTAssertEqual(use.power, "agents.ask")
        XCTAssertEqual(use.outcome, .ran)
        XCTAssertFalse(use.summary.contains("dad jokes") || (use.reason ?? "").contains("Herding"))
        let log = PartFiles.logText(for: "namer", in: folder) ?? ""
        XCTAssertTrue(log.contains("Short dad jokes about code"), log)
        XCTAssertTrue(log.contains("Herding cats"), log)
        XCTAssertEqual(try asks().asked["namer"], 1)
    }

    /// The same checks as K14: the `ask` power and the mod's yes in that project; and it counts against the mod's caps.
    func testAWordsAskNeedsItsPowerAndYesAndCountsAgainstTheModsCaps() async throws {
        let claude = try fake("claude", #"printf '%s' '{"is_error":false,"result":"[]"}'"#)
        let asks = try asks()
        asks.installed = { [claude] }
        let noAsk = try PartManifest.read(Data(#"{ "id": "namer", "name": "Namer", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "agents": ["spinner"] }, "spinner": { "words": ["Herding cats"] } }"#.utf8))
        grant(noAsk)
        let refusedPower = await asks.askForWords(noAsk, folder: projectFolder, prompt: "Jokes")
        XCTAssertEqual(refusedPower.failureReason, "agents: [\"ask\"] is not under powers in mod.json")
        // Not running (off), or another version than runs: refused.
        let mod = try wordsManifest()
        grant(mod)
        let off = await asks.askForWords(mod, folder: projectFolder, prompt: "Jokes")
        XCTAssertEqual(off.failureReason, "the mod is off, or another version of it runs")
        store.revoke(mod: "namer", project: nil)
        _ = try await loadWords(wordsJSON())
        let refusedYes = await asks.askForWords(mod, folder: projectFolder, prompt: "Jokes")
        XCTAssertEqual(refusedYes.failureReason, "the mod has no yes for these powers in this project")
        grant(mod)
        defaults.set(1, forKey: ModAsks.Key.perModHour)
        let first = await asks.askForWords(mod, folder: projectFolder, prompt: "Jokes")
        XCTAssertNoThrow(try first.get())
        let second = await asks.askForWords(mod, folder: projectFolder, prompt: "Jokes")
        XCTAssertEqual(second.failureReason, "1 asks an hour at most")
        XCTAssertEqual(asks.asked["namer"], 1)
        let empty = await asks.askForWords(mod, folder: projectFolder, prompt: "   ")
        XCTAssertEqual(empty.failureReason, "the prompt is empty")
    }

    /// Review round 1, #5: a refill that runs is stopped when the mod may no longer change the words there: its yes
    /// taken back, a pause, Don't allow, the mod off. Paused or with Don't allow it never starts.
    func testARunningWordsAskStopsWhenItsYesGoesAndAPausedModNeverAsks() async throws {
        let claude = try fake("claude", "sleep 20")
        let asks = try asks()
        asks.installed = { [claude] }
        let mod = try await loadWords(wordsJSON())
        grant(mod)
        let running = Task { await asks.askForWords(mod, folder: projectFolder, prompt: "Jokes") }
        try await until { asks.isAsking("namer") }
        store.revoke(mod: "namer", project: nil)
        asks.synced()
        let stopped = await running.value
        XCTAssertEqual(stopped.failureReason, "stopped")
        XCTAssertEqual(store.uses(mod: "namer", limit: 5).first?.outcome, .stopped)
        // Paused after refusals: no ask, and the start's rule says no too. (The app changes grants through the broker,
        // which counts each change; this test writes the store itself, so it forgets what was read.)
        grant(mod)
        manager.forgetSpinnerGrants()
        XCTAssertTrue(manager.spinnerAllowed(mod, realProject: projectFolder))
        let noAskPower = try PartManifest.read(Data(wordsJSON(agents: #"["spinner"]"#).utf8))
        for _ in 0..<3 { broker.checkAsk(noAskPower, project: projectFolder, summary: "x") }
        XCTAssertTrue(broker.paused.contains("namer"))
        XCTAssertFalse(manager.spinnerAllowed(mod, realProject: projectFolder))
        let paused = await asks.askForWords(mod, folder: projectFolder, prompt: "Jokes")
        XCTAssertEqual(paused.failureReason, "the mod is paused after refusals")
    }

    /// Claude Code only (the user, 2026-11-16): Codex is never spawned, even as the only agent on this Mac, on the PATH
    /// the CLI gets, or named by the old defaults key; a missing Claude Code is refused with words; while Coral is still
    /// looking for the agents, a plain "ask again".
    func testCodexIsNeverAskedAndAMissingClaudeCodeIsRefused() async throws {
        let marker = record.appendingPathComponent("codex-ran").path
        let codex = InstalledAgent(kind: .codex, executable: bin.appendingPathComponent("codex"), version: "1")
        try "#!/bin/sh\ntouch '\(marker)'\nprintf 'from codex'\n".write(to: codex.executable, atomically: true, encoding: .utf8)
        chmod(codex.executable.path, 0o755)
        let asks = try asks()
        asks.searchPath = { [bin] in [bin!.path, "/usr/bin", "/bin"] }
        asks.installed = { [codex] }
        defaults.set("codex", forKey: "ModAskAgent")
        let mod = try manifest()
        grant(mod)
        XCTAssertEqual(manager.dispatch([ask("Name it")], context(mod)), [.refused("Claude Code isn't on this Mac")])
        XCTAssertEqual(heard.first, ModAsks.failure("Claude Code isn't on this Mac"))
        XCTAssertNil(asks.agentName())

        let claude = try fake("claude", Self.claudeAnswer)
        asks.installed = { [codex, claude] }
        heard = []
        XCTAssertEqual(manager.dispatch([ask("Name it")], context(mod)), [.done])
        try await until { !heard.isEmpty }
        XCTAssertEqual(field(heard.first, "agent"), .string("Claude"))
        XCTAssertEqual(field(heard.first, "text"), .string("Fix login bug"))
        XCTAssertEqual(asks.agentName(), "Claude")
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker), "codex never ran")
        XCTAssertFalse(recorded("argv").contains("exec"))

        asks.installed = { nil }
        XCTAssertEqual(manager.dispatch([ask("x")], context(mod)), [.refused("Coral is still looking for your agents; ask again in a moment")])
        XCTAssertNil(asks.agentName())
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker))
    }

    // MARK: Refusals and limits

    func testAnAskNeedsThePowerTheYesAProjectAndASizeThatFits() async throws {
        let claude = try fake("claude", Self.claudeAnswer)
        try asks().installed = { [claude] }
        let none = try manifest(#"{ "agents": ["send"] }"#)
        grant(none)
        XCTAssertEqual(manager.dispatch([ask("x")], context(none)), [.refused("agents: [\"ask\"] is not under powers in mod.json")])
        let mod = try manifest()
        XCTAssertEqual(manager.dispatch([ask("x")], context(mod)), [.refused("the mod has no yes for these powers in this project")])
        grant(mod)
        XCTAssertEqual(manager.dispatch([ask("x")], context(mod, project: nil)), [.refused("a mod asks only where it shows in a project")])
        XCTAssertEqual(manager.dispatch([ask("   ")], context(mod)), [.refused("the prompt is empty")])
        XCTAssertEqual(manager.dispatch([ask("a\u{0}b")], context(mod)), [.refused("the text holds a NUL")])
        XCTAssertEqual(manager.dispatch([ask(String(repeating: "a", count: 16 * 1024 - 3), system: "abcd")], context(mod)),
                       [.refused("the prompt and system text are 16 KB at most")])
        XCTAssertEqual(manager.dispatch([ask("x", parse: "lines")], context(mod)), [.refused("parse is \"text\" or \"json\"")])
        XCTAssertTrue(recorded("argv").isEmpty, "nothing ran")
        XCTAssertEqual(try asks().asked["namer"], nil)
    }

    /// One ask at a time per mod; the hourly caps come from the defaults keys when set (1 to 1000), so Settings can lift
    /// or lower them.
    func testOneAtATimeAndTheHourlyCapsWhichTheDefaultsKeysChange() async throws {
        let claude = try fake("claude", "sleep 0.5; " + Self.claudeAnswer)
        let asks = try asks()
        asks.installed = { [claude] }
        let mod = try manifest()
        grant(mod)
        XCTAssertEqual(manager.dispatch([ask("one")], context(mod)), [.done])
        XCTAssertEqual(manager.dispatch([ask("two")], context(mod)), [.refused("one ask at a time; wait for the answer")])
        try await until { heard.count == 2 }
        XCTAssertEqual(field(heard.last, "ok"), .bool(true))
        defaults.set(2, forKey: ModAsks.Key.perModHour)
        XCTAssertEqual(manager.dispatch([ask("three")], context(mod)), [.done])
        try await until { heard.count == 3 }
        XCTAssertEqual(manager.dispatch([ask("four")], context(mod)), [.refused("2 asks an hour at most")])
        defaults.set(5000, forKey: ModAsks.Key.perModHour)
        defaults.set(2, forKey: ModAsks.Key.allHour)
        XCTAssertEqual(manager.dispatch([ask("five")], context(mod)), [.refused("2 asks an hour for all mods at most")])
        // An hour later both count again.
        asks.now = { Date().addingTimeInterval(3601) }
        XCTAssertEqual(manager.dispatch([ask("six")], context(mod)), [.done])
        try await until { !asks.isAsking("namer") }
        // Limits are never counted toward the pause.
        XCTAssertFalse(broker.paused.contains("namer"))
    }

    // MARK: Stopping

    /// Past the time limit the whole process group is killed (a child it started too), and the mod hears it timed out.
    func testATimeOutKillsTheWholeGroup() async throws {
        let claude = try fake("claude", "/bin/sleep 30 & echo $! > '\(record.path)/child'; wait")
        let asks = try asks()
        asks.installed = { [claude] }
        asks.limits.ask.seconds = 1
        let mod = try manifest()
        grant(mod)
        XCTAssertEqual(manager.dispatch([ask("x")], context(mod)), [.done])
        try await until { !heard.isEmpty }
        XCTAssertEqual(heard.first, ModAsks.failure("no answer in 1 s"))
        let child = try XCTUnwrap(pid_t(recorded("child").trimmingCharacters(in: .whitespacesAndNewlines)))
        try await until { kill(child, 0) != 0 }
        XCTAssertEqual(store.uses(mod: "namer", limit: 5).first?.outcome, .timedOut)
    }

    /// An ask whose copy is no longer shown is stopped at the next sync (its process killed, nothing answered), and so
    /// is one whose mod is removed.
    func testHidingOrRemovingTheModStopsItsAsk() async throws {
        let claude = try fake("claude", "/bin/sleep 30 & echo $! > '\(record.path)/child'; wait")
        let asks = try asks()
        asks.installed = { [claude] }
        let mod = try manifest()
        grant(mod)
        XCTAssertEqual(manager.dispatch([ask("x")], context(mod)), [.done])
        try await until { !recorded("child").isEmpty }
        let child = try XCTUnwrap(pid_t(recorded("child").trimmingCharacters(in: .whitespacesAndNewlines)))
        asks.synced()  // the test's copy is in no window: hidden
        try await until { !asks.isAsking("namer") }
        try await until { kill(child, 0) != 0 }
        XCTAssertTrue(heard.isEmpty, "a stopped ask answers nothing")
        let use = try XCTUnwrap(store.uses(mod: "namer", limit: 5).first)
        XCTAssertEqual(use.outcome, .stopped)
        XCTAssertTrue(use.reason?.hasSuffix("the view was hidden") == true, use.reason ?? "")

        XCTAssertEqual(manager.dispatch([ask("y")], context(mod)), [.done])
        try await until { recorded("stdin") == "y" }
        asks.stop("namer", why: "the mod was removed")
        try await until { !asks.isAsking("namer") }
        XCTAssertTrue(store.uses(mod: "namer", limit: 5).first?.reason?.hasSuffix("the mod was removed") == true)
    }

    /// An answer that comes after the ask was stopped (the CLI closed its output and was ending as the view hid)
    /// reaches nothing and is logged as stopped (the code review).
    func testAnAnswerAfterTheAskWasStoppedReachesNothing() async throws {
        let claude = try fake("claude", Self.claudeAnswer + "; exec >&- 2>&-; /bin/sleep 1")
        let asks = try asks()
        asks.installed = { [claude] }
        let mod = try manifest()
        grant(mod)
        XCTAssertEqual(manager.dispatch([ask("x")], context(mod)), [.done])
        try await until { !recorded("stdin").isEmpty }
        try await Task.sleep(for: .milliseconds(200))  // lint: allow sleep-then-assert: the CLI has printed and closed its output
        asks.stop("namer", why: "the view was hidden")
        try await until { !asks.isAsking("namer") }
        XCTAssertTrue(heard.isEmpty, "nothing reaches the mod after a stop")
        XCTAssertEqual(store.uses(mod: "namer", limit: 5).first?.outcome, .stopped)
    }

    /// An ask stopped before its CLI started (the login PATH still being read) runs nothing and leaves no folder behind.
    func testAnAskStoppedBeforeItRunsLeavesNoFolder() async throws {
        let claude = try fake("claude", Self.claudeAnswer)
        let asks = try asks()
        asks.installed = { [claude] }
        asks.searchPath = {
            try? await Task.sleep(for: .milliseconds(300))  // lint: allow sleep-then-assert: the login PATH read, slowed
            return ["/usr/bin", "/bin"]
        }
        let mod = try manifest()
        grant(mod)
        XCTAssertEqual(manager.dispatch([ask("x")], context(mod)), [.done])
        let made = try FileManager.default.contentsOfDirectory(atPath: temp.path)
        XCTAssertEqual(made.count, 1)
        asks.stop("namer", why: "the view was hidden")
        try await until { !asks.isAsking("namer") }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: temp.path), [])
        XCTAssertTrue(recorded("argv").isEmpty, "nothing ran")
        XCTAssertTrue(heard.isEmpty)
    }

    // MARK: The answer

    /// The answer is plain text (escape sequences and controls out), cut to its cap at a character's edge, and read as
    /// JSON when asked (a fenced block too); an answer that isn't JSON is an error with its text. A failing CLI's words
    /// go to the `.log`, never the mod.
    func testTheAnswerIsPlainTextCutAndReadAsJSON() async throws {
        let asks = try asks()
        let mod = try manifest()
        grant(mod)
        let colored = try fake("claude", #"printf '%s' '{"is_error":false,"result":"\u001b[31mred\u001b[0m \u001b]0;title\u0007ok é"}'"#)
        asks.installed = { [colored] }
        _ = manager.dispatch([ask("x")], context(mod))
        try await until { heard.count == 1 }
        XCTAssertEqual(field(heard.last, "text"), .string("red ok é"))
        asks.limits.ask.answerBytes = 6
        _ = manager.dispatch([ask("x")], context(mod))
        try await until { heard.count == 2 }
        XCTAssertEqual(field(heard.last, "text"), .string("red ok"))
        XCTAssertEqual(field(heard.last, "cut"), .bool(true))
        asks.limits.ask.answerBytes = 64 * 1024

        let fenced = try fake("claude", #"printf '%s' '{"is_error":false,"result":"```json\n{\"name\":\"Fix login\"}\n```"}'"#)
        asks.installed = { [fenced] }
        _ = manager.dispatch([ask("x", parse: "json")], context(mod))
        try await until { heard.count == 3 }
        XCTAssertEqual(field(heard.last, "value"), .object(["name": .string("Fix login")]))
        let prose = try fake("claude", Self.claudeAnswer)
        asks.installed = { [prose] }
        _ = manager.dispatch([ask("x", parse: "json")], context(mod))
        try await until { heard.count == 4 }
        XCTAssertEqual(heard.last, ModAsks.failure("the answer is not JSON", text: "Fix login bug"))

        let failing = try fake("claude", #"echo 'Not logged in /Users/x/secret' >&2; printf '%s' '{"is_error":true,"result":"Not logged in"}'; exit 1"#)
        asks.installed = { [failing] }
        _ = manager.dispatch([ask("x")], context(mod))
        try await until { heard.count == 5 }
        XCTAssertEqual(heard.last, ModAsks.failure("Claude couldn't answer"))
        XCTAssertTrue((PartFiles.logText(for: "namer", in: folder) ?? "").contains("Not logged in"))
        XCTAssertEqual(store.uses(mod: "namer", limit: 5).first?.outcome, .failed)
    }

    // MARK: The card

    /// One amber row naming Claude and its usage; "and can send the answer out" with a way out, and stronger words
    /// with a site (it can hand the agent prompts). What the mod reads can go into a prompt, so an ask is a way out for
    /// its reads; the card no longer says it can't use the internet.
    func testTheCardNamesTheAgentAndItsUsage() throws {
        func rows(_ powers: String) throws -> [ModConsentRow] {
            ModConsentText.rows(try manifest(powers), programs: [:])
        }
        let alone = try rows(#"{ "agents": ["ask"] }"#)
        XCTAssertEqual(alone.map(\.text), ["Ask Claude with text it writes"])
        XCTAssertEqual(alone.first?.warning, "Uses your Claude usage")
        let out = try rows(#"{ "agents": ["ask"], "net": ["api.example.com"] }"#)
        XCTAssertEqual(out.first { $0.id == "agents\u{0}ask" }?.warning, "Uses your Claude usage; a site it reaches can ask through it")
        let link = try rows(#"{ "agents": ["ask"], "opens": ["links"] }"#)
        XCTAssertEqual(link.first { $0.id == "agents\u{0}ask" }?.warning, "Uses your Claude usage and can send the answer out")
        let reads = try rows(#"{ "agents": ["ask"], "reads": ["files"] }"#)
        XCTAssertEqual(reads.first { $0.id == "reads\u{0}files" }?.warning, ModConsentText.sendsOut, "what it reads can go in a prompt")
        XCTAssertEqual(reads.first { $0.id == "agents\u{0}ask" }?.warning, "Uses your Claude usage", "the answer itself has no way out")
        XCTAssertTrue(ModConsentText.hasWayOut(try manifest().powers))
        XCTAssertEqual(ModConsentText.cannot(try manifest().powers), ["Run commands", "Change files", "Read your code or chats"])
        for row in alone + out + link + reads { XCTAssertFalse((row.text + (row.warning ?? "")).contains("\u{2014}")) }
    }
}

private extension Result where Failure == WordsAskFailure {
    var failureReason: String? {
        if case .failure(let failure) = self { return failure.reason }
        return nil
    }
}
