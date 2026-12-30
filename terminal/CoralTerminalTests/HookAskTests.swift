import Darwin
import Foundation
import XCTest
@testable import CoralTerminal

/// Held hooks as asks (T0.12 step 2b): the real coral-hook from the app under test, a Debug coral-pty-host serving the
/// hook socket in a short scratch HOME's `run` folder (every host does, T0.14), and app clients answering through the
/// ask table.
/// coral-hook finds only this host's socket: Coral.app's lives under the real HOME. Only processes this test started
/// are signalled.
final class HookAskTests: XCTestCase {
    private static let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers")
    private static let host = helpers.appendingPathComponent("coral-pty-host").path
    private static let hook = helpers.appendingPathComponent("coral-hook").path
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/asks")
    private var home = ""
    private var socketPath = ""
    private var hostProcess: Process?
    /// coral-hook run by a test has no agent terminal of this host's, so the host holds any session's asks, except
    /// in the test that checks it doesn't.
    private var extraHostArguments: [String] {
        name.contains("ForeignAgent") ? [] : ["--test-hook-any-session"]
    }

    override func setUpWithError() throws {
        // Short: the hook socket is HOME + "/Library/Application Support/Coral Terminal/run/hook-h.sock" (104 bytes
        // max). The host's own socket sits beside it, where coral-hook looks.
        var template = Array("/tmp/cha.XXXXXX".utf8CString)
        home = try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) })
        socketPath = HostSocket.runFolder(home: home) + "/h.sock"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Self.host)
        p.arguments = ["--socket", socketPath, "--idle-exit", "0"] + extraHostArguments
        p.environment = ["HOME": home, "PATH": "/usr/bin:/bin", "TMPDIR": home + "/"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        hostProcess = p
        let hookSocket = HostSocket.hookPath(hostSocket: socketPath, agent: false)
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: hookSocket) { usleep(30_000) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: hookSocket), "the host serves the hook socket")
    }

    override func tearDown() {
        if let hostProcess, hostProcess.isRunning {
            hostProcess.terminate()
            hostProcess.waitUntilExit()
        }
        try? FileManager.default.removeItem(atPath: home)
    }

    /// A Claude Code permission ask held by the host: two clients race, one wins, and coral-hook prints exactly the
    /// winner's reply, as Claude Code would read it.
    func testAHeldPermissionIsAnsweredOnceAndTheHookPrintsTheReply() throws {
        let a = try Client(open())
        let b = try Client(open())
        for client in [a, b] { try client.sync(after: 0) }
        let hook = try startHook("A1-claude-PermissionRequest.json")
        let event = try a.waitForAnyOpen()
        try b.waitForOpen(event.id)
        XCTAssertEqual(FaceAskSummary.from(payload: event.payload)?.kind, .perm)
        XCTAssertEqual(FaceAskSummary.from(payload: event.payload)?.subject, #"python3 -c "print(6*7)""#)

        let allow = Array(#"{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}"#.utf8)
        let deny = Array(#"{"hookSpecificOutput":{"decision":{"behavior":"deny"},"hookEventName":"PermissionRequest"}}"#.utf8)
        let answerA = HeldAskAnswer(answerID: UUID(), askID: event.id, reply: allow)
        let answerB = HeldAskAnswer(answerID: UUID(), askID: event.id, reply: deny)
        try a.connection.send(.askAnswer(answerA))
        try b.connection.send(.askAnswer(answerB))
        let ra = try a.waitForResult(answerA.answerID)
        let rb = try b.waitForResult(answerB.answerID)
        XCTAssertTrue((ra == .won) != (rb == .won), "\(ra) \(rb)")
        let winner = ra == .won ? allow : deny

        let (status, output) = try hook.finish()
        XCTAssertEqual(status, 0)
        XCTAssertEqual(output, String(decoding: winner, as: UTF8.self) + "\n")
    }

    /// pi's ask (Coral Terminal's pi extension runs `coral-hook --agent pi`) is held like Claude Code's, and coral-hook
    /// prints the card's answer, which the extension reads.
    func testPisAskIsHeldAndTheHookPrintsTheAnswer() throws {
        let client = try Client(open())
        try client.sync(after: 0)
        let hook = try startHook("P1-pi-PermissionRequest.json")
        let event = try client.waitForAnyOpen()
        XCTAssertEqual(FaceAskSummary.from(payload: event.payload)?.subject, "git push --dry-run origin main")
        let deny = Array(#"{"hookSpecificOutput":{"decision":{"behavior":"deny"},"hookEventName":"PermissionRequest"}}"#.utf8)
        let answer = HeldAskAnswer(answerID: UUID(), askID: event.id, reply: deny)
        try client.connection.send(.askAnswer(answer))
        XCTAssertEqual(try client.waitForResult(answer.answerID), .won)
        let (status, output) = try hook.finish()
        XCTAssertEqual(status, 0)
        XCTAssertEqual(output, String(decoding: deny, as: UTF8.self) + "\n")
    }

    /// The agent's own screen answered first: Claude Code ends the hook, and the host sees it gone within its probe
    /// interval. The ask ends withdrawn by the source, and a late answer gets `already(withdrawn)`.
    func testAHookThatEndsFirstWithdrawsItsAsk() throws {
        let client = try Client(open())
        try client.sync(after: 0)
        let hook = try startHook("A1-claude-PermissionRequest.json")
        let event = try client.waitForAnyOpen()
        hook.process.terminate()
        hook.process.waitUntilExit()
        let started = Date()
        let resolution = try client.waitForResolution(event.id)
        XCTAssertEqual(resolution.state, .withdrawn)
        XCTAssertEqual(resolution.by, 0)
        // lint: allow duration-assert: upper bound well below the hold time it must not wait out
        XCTAssertLessThan(Date().timeIntervalSince(started), 2, "seen within the probe interval")
        let late = HeldAskAnswer(answerID: UUID(), askID: event.id, reply: [])
        try client.connection.send(.askAnswer(late))
        XCTAssertEqual(try client.waitForResult(late.answerID), .already(.withdrawn, by: 0))
    }

    /// The app hands a held ask back (its tab shows Terminal): the hook returns with no reply, so the agent shows its
    /// own prompt, and the ask ends withdrawn.
    func testAReleasedAskGoesBackToTheAgent() throws {
        let client = try Client(open())
        try client.sync(after: 0)
        let hook = try startHook("A1-claude-PermissionRequest.json")
        let event = try client.waitForAnyOpen()
        try client.connection.send(.askRelease(askID: event.id))
        XCTAssertEqual(try client.waitForResolution(event.id).state, .withdrawn)
        let (status, output) = try hook.finish()
        XCTAssertEqual(status, 0)
        XCTAssertEqual(output, "", "no reply: the agent shows its own prompt")
        let late = HeldAskAnswer(answerID: UUID(), askID: event.id, reply: [])
        try client.connection.send(.askAnswer(late))
        XCTAssertEqual(try client.waitForResult(late.answerID), .already(.withdrawn, by: 0))
    }

    /// An ask from an agent that isn't in one of the host's sessions (the user's own agents elsewhere, while Coral.app
    /// is quit) is closed at once with no reply: no ask, and the agent shows its own prompt.
    func testAForeignAgentsAskIsNeverHeld() throws {
        let client = try Client(open())
        try client.sync(after: 0)
        let started = Date()
        let (status, output) = try startHook("A1-claude-PermissionRequest.json").finish()
        XCTAssertEqual(status, 0)
        XCTAssertEqual(output, "", "no reply: the agent shows its own prompt")
        // lint: allow duration-assert: upper bound well below the hold time it must not wait out
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        XCTAssertThrowsError(try client.connection.receive(timeout: 0.5)) {
            XCTAssertEqual($0 as? HostConnectionError, .timedOut)
        }
    }

    /// A hook that isn't an ask is closed at once with no reply, and makes no ask: only the agent's state moves.
    func testAHookThatIsNotAnAskReturnsAtOnce() throws {
        let client = try Client(open())
        try client.sync(after: 0)
        let started = Date()
        let (status, output) = try startHook("A1-claude-PreToolUse.json").finish()
        XCTAssertEqual(status, 0)
        XCTAssertEqual(output, "")
        // lint: allow duration-assert: upper bound well below the hold time it must not wait out
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        XCTAssertEqual(try client.waitForState(.working).agent, .claudeCode)
        XCTAssertThrowsError(try client.connection.receive(timeout: 0.5)) {
            XCTAssertEqual($0 as? HostConnectionError, .timedOut)
        }
    }

    /// Allowed in the agent's own dialog: Claude Code keeps the hook running, so the call's `PostToolUse` (paired with
    /// its `PreToolUse`) withdraws the ask, and the hook exits with no reply.
    func testThePostToolUseOfTheHeldCallWithdrawsIt() throws {
        let client = try Client(open())
        try client.sync(after: 0)
        XCTAssertEqual(try startHook("A1-claude-PreToolUse.json").finish().0, 0)
        let hook = try startHook("A1-claude-PermissionRequest.json")
        let event = try client.waitForAnyOpen()
        // Another call of the same session finishing leaves it open.
        _ = try startHook("A1-claude-PostToolUse.json") { $0["tool_use_id"] = "toolu_other" }.finish()
        XCTAssertNil(try client.resolution(event.id, within: 1))
        _ = try startHook("A1-claude-PostToolUse.json").finish()
        let resolution = try client.waitForResolution(event.id)
        XCTAssertEqual(resolution.state, .withdrawn)
        XCTAssertEqual(try hook.finish().1, "", "no reply: the agent already has its answer")
    }

    /// The session went on (a new prompt, a stop): every ask it holds is withdrawn; another session's ask stays.
    func testTheSessionMovingOnWithdrawsItsAsks() throws {
        let client = try Client(open())
        try client.sync(after: 0)
        let hook = try startHook("A1-claude-PermissionRequest.json")
        let event = try client.waitForAnyOpen()
        let other = try startHook("A1-claude-PermissionRequest.json") { $0["session_id"] = "another-session" }
        let otherEvent = try client.waitForAnyOpen()
        _ = try startHook("A1-claude-PreToolUse.json") { $0["hook_event_name"] = "UserPromptSubmit" }.finish()
        XCTAssertEqual(try client.waitForResolution(event.id).state, .withdrawn)
        XCTAssertEqual(try hook.finish().1, "")
        XCTAssertNil(try client.resolution(otherEvent.id, within: 1))
        other.process.terminate()
    }

    /// Denied in the agent's own dialog: no hook fires, only a `tool_result` for the call reaches the transcript.
    /// Lines from before the ask don't count.
    func testADenyInTheTranscriptWithdrawsIt() throws {
        let transcript = home + "/t.jsonl"
        let result = { (id: String) in
            #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":""# + id
                + #"","is_error":true,"content":"The user doesn't want to proceed"}]}}"# + "\n"
        }
        let callID = "toolu_01DRSWenUGoSHZvMvfEMbhhb"
        try (result(callID)).write(toFile: transcript, atomically: true, encoding: .utf8)
        let client = try Client(open())
        try client.sync(after: 0)
        let at = { (p: inout [String: Any]) in p["transcript_path"] = transcript }
        XCTAssertEqual(try startHook("A1-claude-PreToolUse.json", at).finish().0, 0)
        let hook = try startHook("A1-claude-PermissionRequest.json", at)
        let event = try client.waitForAnyOpen()
        let file = try XCTUnwrap(FileHandle(forWritingAtPath: transcript))
        file.seekToEndOfFile()
        file.write(Data(result("toolu_other").utf8))
        XCTAssertNil(try client.resolution(event.id, within: 1.2), "an old line or another call's result")
        // Written in two parts, as a buffered writer may, with at least one probe (every 0.5 s, 0.1 s leeway) between.
        let line = Data(result(callID).utf8)
        file.write(line.prefix(30))
        // lint: allow sleep-then-assert: a deliberate pause between the two halves of one line
        usleep(1_200_000)
        file.write(line.dropFirst(30))
        try file.close()
        XCTAssertEqual(try client.waitForResolution(event.id).state, .withdrawn)
        XCTAssertEqual(try hook.finish().1, "")
    }

    /// The transcript replaced by a shorter file (rewritten, or moved over): the tail starts again from the top.
    func testADenyInAReplacedTranscriptWithdrawsIt() throws {
        let transcript = home + "/t.jsonl"
        let callID = "toolu_01DRSWenUGoSHZvMvfEMbhhb"
        try String(repeating: #"{"type":"summary"}"# + "\n", count: 50).write(toFile: transcript, atomically: true, encoding: .utf8)
        let client = try Client(open())
        try client.sync(after: 0)
        let at = { (p: inout [String: Any]) in p["transcript_path"] = transcript }
        XCTAssertEqual(try startHook("A1-claude-PreToolUse.json", at).finish().0, 0)
        let hook = try startHook("A1-claude-PermissionRequest.json", at)
        let event = try client.waitForAnyOpen()
        let denied = #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":""# + callID
            + #"","is_error":true}]}}"# + "\n"
        try denied.write(toFile: transcript, atomically: true, encoding: .utf8)
        XCTAssertEqual(try client.waitForResolution(event.id).state, .withdrawn)
        XCTAssertEqual(try hook.finish().1, "")
    }

    // MARK: Agent states (T3.1)

    /// The agent's hooks move its session's state: a prompt means working, a held ask needs you, and an answer that
    /// wins means working again.
    func testHooksSetTheAgentsState() throws {
        let client = try Client(open())
        try client.sync(after: 0)
        _ = try startHook("A1-claude-PreToolUse.json") { $0["hook_event_name"] = "UserPromptSubmit" }.finish()
        let working = try client.waitForState(.working)
        XCTAssertEqual(working.session, Self.anyTTYSession)
        XCTAssertEqual(working.agent, .claudeCode)
        let hook = try startHook("A1-claude-PermissionRequest.json")
        let event = try client.waitForAnyOpen()
        let needsYou = try client.waitForState(.needsYou)
        XCTAssertLessThan(needsYou.seq, event.seq, "the state goes out first, from the same counter")
        let allow = Array(#"{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}"#.utf8)
        let answer = HeldAskAnswer(answerID: UUID(), askID: event.id, reply: allow)
        try client.connection.send(.askAnswer(answer))
        XCTAssertEqual(try client.waitForResult(answer.answerID), .won)
        XCTAssertGreaterThan(try client.waitForState(.working).seq, needsYou.seq)
        XCTAssertEqual(try hook.finish().1, String(decoding: allow, as: UTF8.self) + "\n")
    }

    /// Questions and plans have cards (T3.6, T3.7), Codex's question on `PreToolUse` too: each is held for the app,
    /// and the session needs you.
    func testQuestionsAndPlansAreHeldForTheirCards() throws {
        let client = try Client(open())
        try client.sync(after: 0)
        for fixture in ["Q1-claude-PermissionRequest.json", "P1-claude-PermissionRequest.json", "Q4-codex-PreToolUse.json"] {
            let hook = try startHook(fixture)
            let event = try client.waitForAnyOpen()
            let answer = HeldAskAnswer(answerID: UUID(), askID: event.id, reply: Array("{}".utf8))
            try client.connection.send(.askAnswer(answer))
            XCTAssertEqual(try client.waitForResult(answer.answerID), .won, fixture)
            XCTAssertEqual(try hook.finish().1, "{}\n", fixture)
        }
    }

    /// Claude Code's MCP form (A5) is held for its card: the hook prints the card's reply, which Claude reads instead
    /// of drawing its own form.
    func testAFormIsHeldForItsCard() throws {
        let client = try Client(open())
        try client.sync(after: 0)
        let hook = try startHook("A5-claude-Elicitation.json")
        let event = try client.waitForAnyOpen()
        let reply = Array(#"{"hookSpecificOutput":{"action":"decline","hookEventName":"Elicitation"}}"#.utf8)
        let answer = HeldAskAnswer(answerID: UUID(), askID: event.id, reply: reply)
        try client.connection.send(.askAnswer(answer))
        XCTAssertEqual(try client.waitForResult(answer.answerID), .won)
        XCTAssertEqual(try hook.finish().1, String(decoding: reply, as: UTF8.self) + "\n")
    }

    /// A URL form opens a page in Claude Code: nothing to hold, the hook returns at once.
    func testAURLFormIsNotHeld() throws {
        let client = try Client(open())
        try client.sync(after: 0)
        let started = Date()
        let (status, output) = try startHook("A5-claude-Elicitation.json") { $0["mode"] = "url" }.finish()
        XCTAssertEqual(status, 0)
        XCTAssertEqual(output, "")
        // lint: allow duration-assert: upper bound well below the hold time it must not wait out
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }

    /// No app open to show a card: the form goes straight back, so Claude draws its own.
    func testAFormWithNoAppOpenGoesBack() throws {
        let started = Date()
        let (status, output) = try startHook("A5-claude-Elicitation.json").finish()
        XCTAssertEqual(status, 0)
        XCTAssertEqual(output, "")
        // lint: allow duration-assert: upper bound well below the hold time it must not wait out
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }

    /// The last app closes while a form waits: the form goes back, and so does Claude's turn to draw it.
    func testAFormGoesBackWhenTheLastAppCloses() throws {
        let client = try Client(open())
        try client.sync(after: 0)
        let hook = try startHook("A5-claude-Elicitation.json")
        _ = try client.waitForAnyOpen()
        client.connection.close()
        let started = Date()
        XCTAssertEqual(try hook.finish().1, "")
        // lint: allow duration-assert: upper bound well below the hold time it must not wait out
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }

    // MARK: With Coral.app running (asks everywhere, 2026-10-29)

    /// Coral.app closes a form unanswered (it has no card for one): the hook goes on waiting for the terminal's card.
    func testWithCoralRunningAFormWaitsForTheTerminal() throws {
        let coral = try FakeCoral(home: home, reply: "")
        let client = try Client(open())
        try client.sync(after: 0)
        let hook = try startHook("A5-claude-Elicitation.json")
        let event = try client.waitForAnyOpen()
        XCTAssertTrue(coral.waitForEnvelope(), "Coral.app got the form too")
        // lint: allow sleep-then-assert: proves the hook is still waiting, which only waiting can show
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertTrue(hook.process.isRunning, "Coral's empty close doesn't end the wait")
        let reply = Array(#"{"hookSpecificOutput":{"action":"accept","content":{},"hookEventName":"Elicitation"}}"#.utf8)
        let answer = HeldAskAnswer(answerID: UUID(), askID: event.id, reply: reply)
        try client.connection.send(.askAnswer(answer))
        XCTAssertEqual(try client.waitForResult(answer.answerID), .won)
        XCTAssertEqual(try hook.finish().1, String(decoding: reply, as: UTF8.self) + "\n")
    }

    /// Coral.app runs: the hook sends the ask to it and to the host. Answered in the terminal's card first, the
    /// hook prints that reply and exits, which ends Coral's copy.
    func testWithCoralRunningTheTerminalsAnswerWins() throws {
        let coral = try FakeCoral(home: home, reply: nil)
        let client = try Client(open())
        try client.sync(after: 0)
        let hook = try startHook("A1-claude-PermissionRequest.json")
        let event = try client.waitForAnyOpen()
        XCTAssertTrue(coral.waitForEnvelope(), "Coral.app got the ask too")
        let allow = Array(#"{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}"#.utf8)
        let answer = HeldAskAnswer(answerID: UUID(), askID: event.id, reply: allow)
        try client.connection.send(.askAnswer(answer))
        XCTAssertEqual(try client.waitForResult(answer.answerID), .won)
        XCTAssertEqual(try hook.finish().1, String(decoding: allow, as: UTF8.self) + "\n")
        XCTAssertTrue(coral.waitForHookGone(), "Coral's copy ends with the hook")
    }

    /// Answered on Coral's island first: the hook prints Coral's reply, and the terminal's card is withdrawn.
    func testWithCoralRunningCoralsAnswerWins() throws {
        let reply = #"{"hookSpecificOutput":{"decision":{"behavior":"deny","message":"no"},"hookEventName":"PermissionRequest"}}"#
        let coral = try FakeCoral(home: home, reply: reply, after: 0.5)
        let client = try Client(open())
        try client.sync(after: 0)
        let hook = try startHook("A1-claude-PermissionRequest.json")
        let event = try client.waitForAnyOpen()
        XCTAssertEqual(try hook.finish().1, reply + "\n")
        XCTAssertEqual(try client.waitForResolution(event.id).state, .withdrawn)
        XCTAssertTrue(coral.waitForEnvelope())
    }

    /// A routine hook goes to both: Coral's reply (its context or note) is what the agent gets, and the host still
    /// sees the agent's state.
    func testWithCoralRunningRoutineHooksReachBoth() throws {
        let reply = #"{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","additionalContext":"note"}}"#
        let coral = try FakeCoral(home: home, reply: reply, after: 0.2)
        let client = try Client(open())
        try client.sync(after: 0)
        let hook = try startHook("A1-claude-PreToolUse.json") { $0["hook_event_name"] = "UserPromptSubmit" }
        XCTAssertEqual(try client.waitForState(.working).session, Self.anyTTYSession)
        XCTAssertEqual(try hook.finish().1, reply + "\n")
        XCTAssertTrue(coral.waitForEnvelope())
    }

    /// A client that syncs late gets every session's current state before `askSynced`.
    func testALateSyncGetsTheCurrentState() throws {
        let early = try Client(open())
        try early.sync(after: 0)
        _ = try startHook("A1-claude-PreToolUse.json") { $0["hook_event_name"] = "UserPromptSubmit" }.finish()
        let working = try early.waitForState(.working)

        let late = try open()
        try late.send(.askSync(lastSeq: working.seq))
        var states: [AgentStateEvent] = []
        while let m = try late.receive(timeout: 5) {
            if case .agentState(let e) = m { states.append(e) }
            if case .askSynced(let seq) = m {
                XCTAssertGreaterThanOrEqual(seq, working.seq)
                break
            }
        }
        XCTAssertEqual(states, [working])
    }

    /// BG-A: a Stop that leaves a background shell running keeps the tab working and sends a version 13 client the
    /// list, which a late sync gets too; an older client hears none of it. The next turn empties it.
    func testAVersion13ClientHearsWhatStillRuns() throws {
        func background(from connection: HostConnection) throws -> [AgentBackgroundEvent] {
            var events: [AgentBackgroundEvent] = []
            try connection.send(.askSync(lastSeq: 0))
            while let m = try connection.receive(timeout: 5) {
                if case .agentBackground(let e) = m { events.append(e) }
                if case .askSynced = m { break }
            }
            return events
        }
        let client = try Client(open(version: TerminalKit.protocolVersion))
        try client.sync(after: 0)
        _ = try startHook("A1-claude-PreToolUse.json") { $0["hook_event_name"] = "UserPromptSubmit" }.finish()
        _ = try client.waitForState(.working)
        _ = try startHook("A1-claude-PreToolUse.json") {
            $0["hook_event_name"] = "Stop"
            $0["background_tasks"] = [["id": "b1", "type": "shell", "status": "running", "command": "npm run bench"]]
        }.finish()
        // The Stop reached the host once a new client's sync carries the list.
        let deadline = Date().addingTimeInterval(5)
        var late: [AgentBackgroundEvent] = []
        while late.isEmpty, Date() < deadline { late = try background(from: try open(version: TerminalKit.protocolVersion)) }
        XCTAssertEqual(late.map { $0.tasks.map(\.label) }, [["npm run bench"]])
        XCTAssertEqual(late.first?.session, Self.anyTTYSession)
        XCTAssertNotNil(late.first?.turnEnded)
        XCTAssertEqual(try background(from: try open(version: TerminalKit.strictTypingVersion)), [],
                       "a version 12 client never gets the frame")

        let watching = try open(version: TerminalKit.protocolVersion)
        XCTAssertEqual(try background(from: watching).count, 1)
        _ = try startHook("A1-claude-PreToolUse.json") { $0["hook_event_name"] = "UserPromptSubmit" }.finish()
        var cleared: AgentBackgroundEvent?
        while cleared == nil, let m = try watching.receive(timeout: 5) {
            if case .agentBackground(let e) = m { cleared = e }
        }
        XCTAssertEqual(cleared?.tasks, [], "a new turn empties it")
    }

    /// R.5: a version 9 client hears when each state began, just before the state and with its number. An ask in the
    /// middle doesn't start the turn's count again, a later sync says the same moment, and an older client hears none.
    func testAVersion9ClientHearsWhenEachStateBegan() throws {
        let before = Date().addingTimeInterval(-1)
        let client = try Client(open(version: FrameType.agentSince.sinceVersion))
        let old = try Client(open(version: FrameType.agentForeground.sinceVersion))
        for c in [client, old] { try c.sync(after: 0) }
        _ = try startHook("A1-claude-PreToolUse.json") { $0["hook_event_name"] = "UserPromptSubmit" }.finish()
        let working = try client.waitForState(.working)
        let turn = try XCTUnwrap(try client.since(for: working), "sent before its state")
        XCTAssertGreaterThan(turn.since, before)
        XCTAssertLessThan(turn.since, Date().addingTimeInterval(1))

        let hook = try startHook("A1-claude-PermissionRequest.json")
        let event = try client.waitForAnyOpen()
        let needsYou = try client.waitForState(.needsYou)
        let wait = try XCTUnwrap(try client.since(for: needsYou))
        XCTAssertGreaterThanOrEqual(wait.milliseconds, turn.milliseconds)
        let allow = Array(#"{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}"#.utf8)
        let answer = HeldAskAnswer(answerID: UUID(), askID: event.id, reply: allow)
        try client.connection.send(.askAnswer(answer))
        XCTAssertEqual(try client.waitForResult(answer.answerID), .won)
        let again = try client.waitForState(.working)
        XCTAssertEqual(try client.since(for: again)?.milliseconds, turn.milliseconds, "the turn's start, not the answer")
        _ = try hook.finish()

        let late = try syncedMessages(open(version: FrameType.agentSince.sinceVersion))
        let stateAt = try XCTUnwrap(late.firstIndex { if case .agentState = $0 { true } else { false } })
        XCTAssertGreaterThan(stateAt, 0)
        XCTAssertEqual(late[stateAt - 1], .agentSince(AgentSinceEvent(seq: again.seq, session: again.session,
                                                                      milliseconds: turn.milliseconds)))
        XCTAssertEqual(late[stateAt], .agentState(again))

        // An ask nothing closed, then your next message: a new turn, counted from the message.
        Thread.sleep(forTimeInterval: 0.05)
        let left = try startHook("A1-claude-PermissionRequest.json")
        _ = try client.waitForAnyOpen()
        _ = try client.waitForState(.needsYou)
        _ = try startHook("A1-claude-PreToolUse.json") { $0["hook_event_name"] = "UserPromptSubmit" }.finish()
        let next = try client.waitForState(.working)
        XCTAssertGreaterThan(try XCTUnwrap(try client.since(for: next)).milliseconds, turn.milliseconds)
        _ = try left.finish()

        _ = try old.waitForState(.working)
        XCTAssertNil(try old.since(for: working), "never sent to a version 8 client")
        let lateOld = try syncedMessages(open(version: FrameType.agentForeground.sinceVersion))
        XCTAssertFalse(lateOld.contains { if case .agentSince = $0 { true } else { false } })
        XCTAssertTrue(lateOld.contains { if case .agentState = $0 { true } else { false } })
    }

    /// Copilot names its event in the envelope (`--event`), camelCase: its ask needs you, and the call it then runs
    /// in its own prompt means working again, so its tab never sticks at Needs you.
    func testCopilotsEventsSetTheState() throws {
        let client = try Client(open())
        try client.sync(after: 0)
        let ask: [String: Any] = ["v": 1, "agent": "copilot", "event": "permissionRequest",
                                  "payload": ["sessionId": "c1", "toolName": "bash", "toolArgs": ["command": "ls"]]]
        XCTAssertEqual(try sendRaw(ask), [], "no card for Copilot yet: handed back at once")
        XCTAssertEqual(try client.waitForState(.needsYou).agent, .copilot)
        XCTAssertEqual(try sendRaw(["v": 1, "agent": "copilot", "event": "postToolUse",
                                    "payload": ["sessionId": "c1", "toolName": "bash"]]), [])
        _ = try client.waitForState(.working)
        XCTAssertEqual(try sendRaw(["v": 1, "agent": "copilot", "event": "agentStop", "payload": ["sessionId": "c1"]]), [])
        _ = try client.waitForState(.done)
    }

    /// Antigravity's camelCase events, read in Claude Code's shape: its first model call starts the turn, its
    /// `ask_question` is held as a Codex-style question and answered in agy's own shape, and Stop ends the turn. A
    /// client that greeted before version 15 gets `.other` for the agent; one at 15 gets `.antigravity`.
    func testAntigravityEventsSetTheStateAndItsQuestionIsHeld() throws {
        let old = try Client(open())
        let new = try Client(open(version: TerminalKit.antigravityVersion))
        for client in [old, new] { try client.sync(after: 0) }
        func agy(_ event: String, _ extra: [String: Any] = [:]) -> [String: Any] {
            var payload: [String: Any] = ["hookEventName": event, "conversationId": "28f5f967-af93-4530-b7a5-f5880251a77d",
                                          "rootConversationId": "28f5f967-af93-4530-b7a5-f5880251a77d", "cwd": "/tmp"]
            payload.merge(extra) { _, new in new }
            return ["v": 1, "agent": "antigravity", "host": "tui", "payload": payload]
        }
        XCTAssertEqual(try sendRaw(agy("PreInvocation", ["invocationNum": 0, "lastUserInput": "Seal the gate"])), [])
        XCTAssertEqual(try new.waitForState(.working).agent, .antigravity)
        XCTAssertEqual(try old.waitForState(.working).agent, .other)

        let ask = agy("PreToolUse", ["stepIdx": 4, "toolCall": ["id": "c1", "name": "ask_question", "args": [
            "questions": [["question": "Red or Blue?", "options": ["Red", "Blue"], "is_multi_select": false]]]]])
        var printed: [UInt8] = []
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            printed = (try? self.sendRaw(ask)) ?? []
            done.signal()
        }
        let event = try new.waitForAnyOpen()
        let held = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(event.payload)) as? [String: Any])
        let payload = try XCTUnwrap(held["payload"] as? [String: Any])
        XCTAssertEqual(payload["tool_name"] as? String, "request_user_input")
        XCTAssertEqual(payload["hook_event_name"] as? String, "PreToolUse")
        XCTAssertEqual(held["event"] as? String, "PreToolUse")
        let reply = Array(#"{"decision":"deny","reason":"The user already answered this question in Coral: Blue"}"#.utf8)
        let answer = HeldAskAnswer(answerID: UUID(), askID: event.id, reply: reply)
        try new.connection.send(.askAnswer(answer))
        XCTAssertEqual(try new.waitForResult(answer.answerID), .won)
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(printed, reply)

        XCTAssertEqual(try sendRaw(agy("Stop", ["terminationReason": "NO_TOOL_CALL"])), [])
        _ = try new.waitForState(.done)
    }

    /// Claude Code's auto mode block is handed back, and the agent takes it as a denial and goes on: no Needs you.
    func testAnAutoModeBlockDoesntNeedYou() throws {
        let client = try Client(open())
        try client.sync(after: 0)
        _ = try startHook("A1-claude-PreToolUse.json") { $0["hook_event_name"] = "UserPromptSubmit" }.finish()
        _ = try client.waitForState(.working)
        let block: [String: Any] = ["v": 1, "payload": ["hook_event_name": "PermissionDenied", "session_id": "s1",
                                                        "tool_name": "Bash", "tool_input": ["command": "rm -rf build"]]]
        XCTAssertEqual(try sendRaw(block), [])
        XCTAssertNil(try client.state(.needsYou, within: 0.5))
        XCTAssertNil(try client.anyOpen(within: 0.1))
    }

    /// A held line goes out whole in one `askOpen` frame: one too long for it is closed with no reply, at once,
    /// never held where no client could see it.
    func testAnAskTooLongForAFrameIsClosedWithNoReply() throws {
        let client = try Client(open())
        try client.sync(after: 0)
        var envelope: [String: Any] = ["v": 1, "payload": ["hook_event_name": "PermissionRequest", "tool_name": "Bash",
                                                           "tool_input": ["command": "ls"]]]
        let base = try JSONSerialization.data(withJSONObject: envelope).count
        // Over the frame's room by a little, under the old 1 MiB line limit.
        envelope["pad"] = String(repeating: "x", count: Frame.maxLength - 20 - base - 10)
        let line = try JSONSerialization.data(withJSONObject: envelope)
        XCTAssertGreaterThan(line.count, Frame.maxLength - 1024, "over the host's `HookListener.lineLimit`")
        XCTAssertLessThan(line.count, Frame.maxLength)
        let started = Date()
        XCTAssertEqual(try sendRaw(line: Array(line)), [])
        // lint: allow duration-assert: upper bound well below the hold time it must not wait out
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        XCTAssertNil(try client.anyOpen(within: 0.5), "never held")
    }

    // MARK: Agent sessions (v5)

    /// The session id in a hook's payload reaches version 5 clients as the tab's agent session, once per change; a
    /// version 4 client never sees one, and a subagent's own id never counts.
    func testHooksReportTheAgentSessionToVersion5ClientsOnly() throws {
        let old = try Client(open())
        let new = try Client(open(version: FrameType.agentSession.sinceVersion))
        for client in [old, new] { try client.sync(after: 0) }
        _ = try startHook("A1-claude-PreToolUse.json").finish()
        XCTAssertEqual(try new.agentSession(within: 5),
                       AgentSessionEvent(session: Self.anyTTYSession, agent: .claudeCode, id: Self.fixtureSession))
        XCTAssertEqual(try old.waitForState(.working).agent, .claudeCode)
        XCTAssertNil(try old.agentSession(within: 0.5), "never sent to a version 4 client")

        _ = try startHook("A1-claude-PreToolUse.json").finish()
        XCTAssertNil(try new.agentSession(within: 0.5), "the same id again changes nothing")
        _ = try startHook("A1-claude-PreToolUse.json") { $0["session_id"] = "sub-session"; $0["agent_id"] = "a1b2" }.finish()
        _ = try startHook("A1-claude-PreToolUse.json") { $0["session_id"] = "../../etc/passwd" }.finish()
        XCTAssertNil(try new.agentSession(within: 0.5), "a subagent's id and a bad id are never reported")

        // Claude Code's /clear: a new session id in the same tab.
        _ = try startHook("A1-claude-PreToolUse.json") { $0["session_id"] = "2b7c0d4e-new" }.finish()
        let cleared = AgentSessionEvent(session: Self.anyTTYSession, agent: .claudeCode, id: "2b7c0d4e-new")
        XCTAssertEqual(try new.agentSession(within: 5), cleared)

        // A late sync replays the latest, after the states and before askSynced; only at version 5.
        let late = try syncedMessages(open(version: FrameType.agentSession.sinceVersion))
        XCTAssertEqual(late.compactMap { if case .agentSession(let e) = $0 { e } else { nil } }, [cleared])
        let lastState = try XCTUnwrap(late.lastIndex { if case .agentState = $0 { true } else { false } })
        let sessionAt = try XCTUnwrap(late.firstIndex { if case .agentSession = $0 { true } else { false } })
        XCTAssertLessThan(lastState, sessionAt)
        let lateOld = try syncedMessages(open())
        XCTAssertFalse(lateOld.contains { if case .agentSession = $0 { true } else { false } })
        XCTAssertTrue(lateOld.contains { if case .agentState = $0 { true } else { false } })
    }

    /// A hook from inside one of the host's own sessions names that session; once the session ends, its agent
    /// session is forgotten and a new sync no longer sends it.
    func testASessionsEndForgetsItsAgentSession() throws {
        let data = try Data(contentsOf: Self.fixtures.appendingPathComponent("A1-claude-PreToolUse.json"))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let payloadFile = home + "/payload.json"
        try JSONSerialization.data(withJSONObject: try XCTUnwrap(object["payload"])).write(to: URL(fileURLWithPath: payloadFile))
        let app = try Client(open(version: FrameType.agentSession.sinceVersion))
        try app.sync(after: 0)

        let session = UUID()
        let window = try HostConnection.open(path: socketPath, expectedListener: Self.host)
        try window.send(.open(OpenRequest(session: session, create: .init(
            cwd: home, cols: 80, rows: 24, termProgramVersion: "0.1.0",
            argv: ["/bin/sh", "-c", "\(Shell.quote(Self.hook)) < \(Shell.quote(payloadFile)); exec /bin/sleep 30"],
            env: ["HOME": home, "PATH": "/usr/bin:/bin"]))))
        XCTAssertEqual(try window.receive(timeout: 5), .attached(AttachedReply(session: session, created: true, outputStart: 0)))
        XCTAssertEqual(try app.agentSession(within: 10),
                       AgentSessionEvent(session: session, agent: .claudeCode, id: Self.fixtureSession))

        try app.connection.send(.close(CloseRequest(session: session)))
        let deadline = Date().addingTimeInterval(10)
        var ended = false
        while !ended, let m = try window.receive(timeout: max(0.1, deadline.timeIntervalSinceNow)) {
            if case .exit = m { ended = true }
        }
        XCTAssertTrue(ended)
        // The host forgets it on the same turn it sends the exit.
        let late = try syncedMessages(open(version: FrameType.agentSession.sinceVersion))
        XCTAssertFalse(late.contains { if case .agentSession(let e) = $0 { e.session == session } else { false } })
    }

    /// BG-D: an agent whose turn ends with its dev server up is done, with the port in the list; the server gone, so is
    /// its row, and the agent stays done. A stand-in agent in a real session: its shell prints to `tasks/<id>.output`,
    /// as Claude Code's do.
    func testAServerLeftOpenIsDoneUntilItStops() throws {
        let port = Int.random(in: 20_000..<40_000)
        try FileManager.default.createDirectory(atPath: home + "/tasks", withIntermediateDirectories: true)
        for (file, payload) in [("prompt", ["hook_event_name": "UserPromptSubmit", "session_id": "s1"]),
                                ("stop", ["hook_event_name": "Stop", "session_id": "s1", "background_tasks": [
                                    ["id": "srv1", "type": "shell", "status": "running", "description": "Dev server",
                                     "command": "npm run dev"]]])] as [(String, [String: Any])] {
            try JSONSerialization.data(withJSONObject: payload).write(to: URL(fileURLWithPath: "\(home)/\(file).json"))
        }
        let hook = Shell.quote(Self.hook)
        let script = """
        cd \(home); \(hook) < prompt.json
        /usr/bin/nc -lk 127.0.0.1 \(port) > tasks/srv1.output 2>&1 < /dev/null & server=$!
        \(hook) < stop.json
        while [ ! -e over ]; do /bin/sleep 0.1; done; kill $server; exec /bin/sleep 60
        """
        let (states, list) = try leftOpen(script) { list in
            if list.tasks.first?.port == port { FileManager.default.createFile(atPath: self.home + "/over", contents: nil) }
            return list.tasks.isEmpty
        }
        XCTAssertEqual(states, [.working, .done], "done once, and still done with the server gone")
        XCTAssertEqual(list, [port])
    }

    /// Runs `script` as a session's program until `ends` says a list is the last: the states it had, and each port listed.
    private func leftOpen(_ script: String, seconds: TimeInterval = 30,
                          ends: (AgentBackgroundEvent) -> Bool) throws -> ([AgentHookState], [Int]) {
        let app = try open(version: TerminalKit.protocolVersion)
        try app.send(.askSync(lastSeq: 0))
        let session = UUID()
        let window = try HostConnection.open(path: socketPath, expectedListener: Self.host)
        try window.send(.open(OpenRequest(session: session, create: .init(
            cwd: home, cols: 120, rows: 40, termProgramVersion: "0.1.0", argv: ["/bin/sh", "-c", script],
            env: ["HOME": home, "PATH": "/usr/bin:/bin"]))))
        defer { try? app.send(.close(CloseRequest(session: session))) }
        var states: [AgentHookState] = [], ports: [Int] = [], served = false
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline, let m = try? app.receive(timeout: max(0.1, deadline.timeIntervalSinceNow)) {
            switch m {
            case .agentState(let e) where e.session == session: states.append(e.state)
            case .agentBackground(let e) where e.session == session:
                for case let port? in e.tasks.map(\.port) where !ports.contains(port) { ports.append(port) }
                served = served || !e.tasks.isEmpty
                if ends(e), served { return (states, ports) }
            default: break
            }
        }
        return (states, ports)
    }


    // MARK: Harness

    /// The session id in every `A1-claude-*` fixture.
    private static let fixtureSession = "1960e286-8e01-458c-8e22-36665ec89485"

    /// Syncs `connection` from scratch and returns what came before `askSynced`.
    private func syncedMessages(_ connection: HostConnection) throws -> [Message] {
        try connection.send(.askSync(lastSeq: 0))
        var messages: [Message] = []
        while let m = try connection.receive(timeout: 5) {
            if case .askSynced = m { return messages }
            messages.append(m)
        }
        throw HostConnectionError.closed
    }

    /// Writes `envelope` to the hook socket as coral-hook does (one line, then a half-close) and returns what the
    /// host sent back before it closed, without the NUL bytes it checks a held hook with.
    private func sendRaw(_ envelope: [String: Any]) throws -> [UInt8] {
        try sendRaw(line: Array(try JSONSerialization.data(withJSONObject: envelope)))
    }

    private func sendRaw(line: [UInt8]) throws -> [UInt8] {
        let path = HostSocket.hookPath(hostSocket: socketPath, agent: false)
        let fd = try HostSocket.connect(to: path, expectedListener: Self.host)
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        // The host may close before it has read it all: the rest has nowhere to go.
        _ = try? writeAll(fd, line + [0x0A])
        shutdown(fd, SHUT_WR)
        var out: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { break }
            out += buffer[0..<n].filter { $0 != 0 }
        }
        return out
    }

    /// The real pi (when this Mac has pi and node) with Coral's extension, its guard and the real coral-hook, under a
    /// host that keeps only its own sessions' hooks (as the app runs it: "ForeignAgent" in the name turns off the test
    /// switch). pi answers from a local test model, so no account is used. pi's session report gives the tab pi's own
    /// session id (Chat follows it, even for a pi typed in a tab); its state still comes from its own reports; and a
    /// risky call's ask reaches the host as this tab's card. (Before coral-hook sent pi's terminal, the host dropped
    /// every pi hook.)
    func testARealPiReportsItsSessionAndAsksNoForeignAgent() throws {
        let node = ["/opt/homebrew/bin/node", "/usr/local/bin/node"].first(where: FileManager.default.isExecutableFile)
        guard let pi = ["/opt/homebrew/bin/pi", "/usr/local/bin/pi"].first(where: FileManager.default.isExecutableFile),
              let node else { throw XCTSkip("pi or node isn't installed") }
        let port = Int.random(in: 41_000..<49_000)
        try #"""
            import { createServer } from "node:http"
            const chunk = (delta, finish = null) => `data: ${JSON.stringify({ id: "x", object: "chat.completion.chunk", created: 1, model: "test", choices: [{ index: 0, delta, finish_reason: finish }] })}\n\n`
            createServer((req, res) => {
              let body = ""; req.on("data", (d) => (body += d)); req.on("end", () => {
                let msgs = []; try { msgs = JSON.parse(body).messages ?? [] } catch {}
                const last = msgs[msgs.length - 1]
                res.writeHead(200, { "Content-Type": "text/event-stream" })
                if (last?.role === "user" && JSON.stringify(last.content).includes("push")) {
                  res.write(chunk({ role: "assistant", tool_calls: [{ index: 0, id: "c1", type: "function", function: { name: "bash", arguments: JSON.stringify({ command: "git push --dry-run" }) } }] }))
                  res.write(chunk({}, "tool_calls")); res.end("data: [DONE]\n\n"); return
                }
                res.write(chunk({ role: "assistant", content: "Hi there." })); res.write(chunk({}, "stop")); res.end("data: [DONE]\n\n")
              })
            }).listen(Number(process.argv[2]), "127.0.0.1")
            """#.write(toFile: home + "/model.mjs", atomically: true, encoding: .utf8)
        let model = Process()
        model.executableURL = URL(fileURLWithPath: node)
        model.arguments = [home + "/model.mjs", String(port)]
        model.standardOutput = FileHandle.nullDevice
        model.standardError = FileHandle.nullDevice
        try model.run()
        defer { model.terminate() }
        try AgentHooks.piExtensionTemplate.replacingOccurrences(of: AgentHooks.piHookPlaceholder, with: GuardQuote.json(Self.hook))
            .write(toFile: home + "/coral.js", atomically: true, encoding: .utf8)
        try AgentGuard.piGuard(guardFolder: home + "/g").write(toFile: home + "/guard.js", atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(atPath: home + "/.pi", withIntermediateDirectories: true)
        try #"{"providers":{"test":{"baseUrl":"http://127.0.0.1:\#(port)/v1","api":"openai-completions","apiKey":"x","models":[{"id":"test"}]}}}"#
            .write(toFile: home + "/.pi/models.json", atomically: true, encoding: .utf8)
        let session = UUID()
        let window = try HostConnection.open(path: socketPath, expectedListener: Self.host)
        try window.send(.open(OpenRequest(session: session, create: .init(
            cwd: home, cols: 100, rows: 30, termProgramVersion: "0.1.0", argv: ["/bin/sh"],
            env: ["HOME": home, "PS1": "$ ", "ENV": ""]))))
        _ = try window.receive(timeout: 5)
        let app = try open(version: TerminalKit.piVersion)
        try app.send(.askSync(lastSeq: 0))
        let bin = (pi as NSString).deletingLastPathComponent + ":" + (node as NSString).deletingLastPathComponent
        try window.send(.input(Array(("PATH=\(bin):/usr/bin:/bin PI_CODING_AGENT_DIR=\(home)/.pi \(pi) --no-extensions "
            + "--no-skills --no-context-files --offline --model test/test -e \(home)/coral.js -e \(home)/guard.js\n").utf8)))
        var states: [AgentHookState] = [], ids: [String] = [], asked: HeldAskEvent?
        func listen(until done: () -> Bool, timeout: TimeInterval) {
            let deadline = Date().addingTimeInterval(timeout)
            while !done(), Date() < deadline {
                while (try? window.receive(timeout: 0.05)) != nil {}
                switch try? app.receive(timeout: 0.2) {
                case .agentState(let e)? where e.session == session: states.append(e.state)
                case .agentSession(let e)? where e.session == session: ids.append(e.id)
                case .askOpen(let e)?: asked = e
                default: break
                }
            }
        }
        listen(until: { !ids.isEmpty && states.last == .idle }, timeout: 25)
        XCTAssertEqual(ids.count, 1, "pi's session report")
        let files = (try? FileManager.default.subpathsOfDirectory(atPath: home + "/.pi/sessions")) ?? []
        try app.send(.agentType(AgentTypeRequest(requestID: UUID(), session: session, agent: .pi, text: "hi")))
        listen(until: { states.last == .done }, timeout: 25)
        XCTAssertEqual(states, [.idle, .working, .done], "its state from its own reports")
        let written = (try? FileManager.default.subpathsOfDirectory(atPath: home + "/.pi/sessions")) ?? files
        XCTAssertTrue(written.contains { $0.hasSuffix("_\(ids.first ?? "-").jsonl") }, "the id names pi's session file")
        try app.send(.agentType(AgentTypeRequest(requestID: UUID(), session: session, agent: .pi, text: "please push")))
        listen(until: { asked != nil }, timeout: 20)
        XCTAssertEqual(asked?.session, session, "the risky call's ask is this tab's card")
        try window.send(.input([3, 3]))
    }

    /// Item 6: the real pi as a manager. Its tools extension starts `coral-terminal mcp` as pi's own child; the model
    /// sees `mcp__coral_terminal__start_agent` and the guide, the host proves the tab (pi is its foreground agent) and the
    /// start reaches this test-as-app, whose answer comes back as the tool's result. As a mission's lead, pi's guard
    /// then refuses a write by guard.sh's own lead rules, and leaves the `seen` mark from the MCP call alone.
    func testARealPiStartsAnAgentWithCoralsToolsAndCantEditAsALeadForeignAgent() throws {
        let node = ["/opt/homebrew/bin/node", "/usr/local/bin/node"].first(where: FileManager.default.isExecutableFile)
        guard let pi = ["/opt/homebrew/bin/pi", "/usr/local/bin/pi"].first(where: FileManager.default.isExecutableFile),
              let node else { throw XCTSkip("pi or node isn't installed") }
        let port = Int.random(in: 41_000..<49_000)
        try #"""
            import { createServer } from "node:http"
            import { appendFileSync } from "node:fs"
            const chunk = (delta, finish = null) => `data: ${JSON.stringify({ id: "x", object: "chat.completion.chunk", created: 1, model: "test", choices: [{ index: 0, delta, finish_reason: finish }] })}\n\n`
            const call = (res, name, args) => {
              res.write(chunk({ role: "assistant", tool_calls: [{ index: 0, id: "c" + Date.now(), type: "function", function: { name, arguments: JSON.stringify(args) } }] }))
              res.write(chunk({}, "tool_calls")); res.end("data: [DONE]\n\n")
            }
            createServer((req, res) => {
              let body = ""; req.on("data", (d) => (body += d)); req.on("end", () => {
                let j = {}; try { j = JSON.parse(body) } catch {}
                const msgs = j.messages ?? [], last = msgs[msgs.length - 1], tools = msgs.filter((m) => m.role === "tool").length
                appendFileSync(process.argv[3], JSON.stringify({ tools: (j.tools ?? []).map((t) => t.function?.name),
                  system: JSON.stringify(msgs[0]?.content ?? ""), last: JSON.stringify(last?.content ?? "") }) + "\n")
                res.writeHead(200, { "Content-Type": "text/event-stream" })
                if (tools === 0) return call(res, "mcp__coral_terminal__start_agent", { agent: "codex", task: "hi" })
                if (tools === 1) return call(res, "write", { path: "x.txt", content: "x" })
                res.write(chunk({ role: "assistant", content: "Done." })); res.write(chunk({}, "stop")); res.end("data: [DONE]\n\n")
              })
            }).listen(Number(process.argv[2]), "127.0.0.1")
            """#.write(toFile: home + "/model.mjs", atomically: true, encoding: .utf8)
        let model = Process()
        model.executableURL = URL(fileURLWithPath: node)
        model.arguments = [home + "/model.mjs", String(port), home + "/requests.jsonl"]
        model.standardOutput = FileHandle.nullDevice
        model.standardError = FileHandle.nullDevice
        try model.run()
        defer { model.terminate() }
        // Coral's guard folder, with this agent leading a mission; the tools extension as Coral writes it, pointed at
        // this test's host.
        let guardFolder = home + "/g"
        try FileManager.default.createDirectory(atPath: guardFolder + "/agents/T1", withIntermediateDirectories: true)
        try AgentGuard.script.write(toFile: guardFolder + "/guard.sh", atomically: true, encoding: .utf8)
        try "lead\n".write(toFile: guardFolder + "/agents/T1/lead", atomically: true, encoding: .utf8)
        try AgentGuard.piGuard(guardFolder: guardFolder).write(toFile: home + "/guard.js", atomically: true, encoding: .utf8)
        let face = Self.helpers.appendingPathComponent("coral-terminal").path
        let tools = AgentHooks(guard: AgentGuard(folder: URL(fileURLWithPath: guardFolder)), hookBinary: URL(fileURLWithPath: Self.hook),
                               agentTools: true).piTools()
            .replacingOccurrences(of: #"args: ["mcp"]"#, with: #"args: ["mcp", "--socket", "# + GuardQuote.json(socketPath) + "]")
        XCTAssertTrue(tools.contains(socketPath))
        try tools.write(toFile: home + "/tools.js", atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(atPath: home + "/.pi", withIntermediateDirectories: true)
        try #"{"providers":{"test":{"baseUrl":"http://127.0.0.1:\#(port)/v1","api":"openai-completions","apiKey":"x","models":[{"id":"test"}]}}}"#
            .write(toFile: home + "/.pi/models.json", atomically: true, encoding: .utf8)

        let app = try open(version: FrameType.faceAct.sinceVersion)
        try app.send(.askSync(lastSeq: 0))
        try app.send(.faceConfig(FaceConfig(enabled: true)))
        // pi itself is the tab's program, so its node is the foreground leader, as when Coral starts it.
        let session = UUID()
        let window = try HostConnection.open(path: socketPath, expectedListener: Self.host)
        let bin = (pi as NSString).deletingLastPathComponent + ":" + (node as NSString).deletingLastPathComponent
        try window.send(.open(OpenRequest(session: session, create: .init(
            cwd: home, cols: 100, rows: 30, termProgramVersion: "0.1.0",
            argv: [pi, "--no-skills", "--no-context-files", "--offline", "--model", "test/test",
                   "-e", home + "/guard.js", "-e", home + "/tools.js", "-p", "go"],
            env: ["HOME": home, "PATH": bin + ":/usr/bin:/bin", "PI_CODING_AGENT_DIR": home + "/.pi", "CORAL_GUARD_AGENT": "T1"]))))
        var relay: FaceActRelay?
        let deadline = Date().addingTimeInterval(40)
        while relay == nil, Date() < deadline {
            while (try? window.receive(timeout: 0.05)) != nil {}
            if case .faceActRelay(let r)? = try? app.receive(timeout: 0.2) { relay = r }
        }
        func read(_ name: String) -> String { (try? String(contentsOfFile: home + "/" + name, encoding: .utf8)) ?? "" }
        let start = try XCTUnwrap(relay, "no start reached the app: \(read("requests.jsonl"))")
        XCTAssertEqual(start.verb, .start)
        XCTAssertEqual(start.caller, session, "the host proved pi's tab")
        XCTAssertEqual(start.args["kind"], "codex")
        XCTAssertEqual(start.args["task"], "hi")
        try app.send(.faceActAnswer(FaceActAnswer(id: start.id, code: .ok, lines: ["{s0}"], sessions: [session])))

        let finished = Date().addingTimeInterval(30)
        while read("requests.jsonl").split(separator: "\n").count < 3, Date() < finished {
            while (try? window.receive(timeout: 0.05)) != nil {}
            _ = try? app.receive(timeout: 0.1)
        }
        let requests = read("requests.jsonl").split(separator: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
        }
        XCTAssertEqual(requests.count, 3, read("requests.jsonl"))
        guard requests.count == 3 else { return }
        XCTAssertTrue((requests[0]["tools"] as? [String])?.contains("mcp__coral_terminal__start_agent") == true, "declared to the model")
        XCTAssertTrue((requests[0]["system"] as? String)?.contains("use start_agent instead") == true, "the guide")
        XCTAssertEqual(requests[1]["last"] as? String, #""c1""#, "the start's answer, as the tool's result")
        XCTAssertTrue((requests[2]["last"] as? String)?.contains("you lead a mission") == true, "\(requests[2]["last"] ?? "")")
        XCTAssertFalse(FileManager.default.fileExists(atPath: home + "/x.txt"), "the lead wrote nothing")
        XCTAssertTrue(FileManager.default.fileExists(atPath: guardFolder + "/agents/T1/seen"))
    }

    /// The host session an agent outside every session's terminal maps to under `--test-hook-any-session`.
    private static let anyTTYSession = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    private func open(version: Int = FrameType.askSync.sinceVersion) throws -> HostConnection {
        try HostConnection.open(path: socketPath, expectedListener: Self.host, version: version)
    }

    private final class RunningHook {
        let process: Process
        let output: Pipe
        /// Signalled by the process's termination handler, set before it ran: no wait on a thread that may miss it.
        let exited: DispatchSemaphore

        init(process: Process, output: Pipe, exited: DispatchSemaphore) {
            self.process = process
            self.output = output
            self.exited = exited
        }

        func finish(timeout: TimeInterval = 10) throws -> (Int32, String) {
            if exited.wait(timeout: .now() + timeout) == .timedOut {
                XCTFail("coral-hook didn't exit: \(HookStall.describe(process))")
                process.terminate()
                process.waitUntilExit()
            }
            return (process.terminationStatus,
                    String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
        }
    }

    /// Runs coral-hook as the fixture's agent would (`--agent codex` for Codex): only HOME and PATH, the fixture's
    /// payload (after `change`) on stdin.
    private func startHook(_ fixture: String, _ change: (inout [String: Any]) -> Void = { _ in }) throws -> RunningHook {
        let data = try Data(contentsOf: Self.fixtures.appendingPathComponent(fixture))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var fields = try XCTUnwrap(object["payload"] as? [String: Any])
        change(&fields)
        let payload = try JSONSerialization.data(withJSONObject: fields)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Self.hook)
        if let agent = object["agent"] as? String, agent != "claude" { p.arguments = ["--agent", agent] }
        p.environment = ["HOME": home, "PATH": "/usr/bin:/bin"]
        let input = Pipe()
        let output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        try p.run()
        input.fileHandleForWriting.write(payload)
        try input.fileHandleForWriting.close()
        return RunningHook(process: p, output: output, exited: exited)
    }
}

/// One subscribed app client (as in AskTests).
private final class Client {
    let connection: HostConnection
    private var kept: [Message] = []

    init(_ connection: HostConnection) { self.connection = connection }

    func sync(after lastSeq: UInt64) throws {
        try connection.send(.askSync(lastSeq: lastSeq))
        _ = try next { if case .askSynced = $0 { true } else { false } }
    }

    func waitForAnyOpen() throws -> HeldAskEvent {
        guard case .askOpen(let e) = try next(where: { if case .askOpen = $0 { true } else { false } }) else {
            throw HostConnectionError.unexpected
        }
        return e
    }

    /// Any ask opened within `seconds`, else nil.
    func anyOpen(within seconds: TimeInterval) throws -> HeldAskEvent? {
        do {
            guard case .askOpen(let e) = try next(timeout: seconds, where: { if case .askOpen = $0 { true } else { false } })
            else { return nil }
            return e
        } catch HostConnectionError.timedOut {
            return nil
        }
    }

    /// The next agent state event in `state` within `seconds`, else nil.
    func state(_ state: AgentHookState, within seconds: TimeInterval) throws -> AgentStateEvent? {
        do {
            guard case .agentState(let e) = try next(timeout: seconds, where: {
                if case .agentState(let e) = $0 { e.state == state } else { false }
            }) else { return nil }
            return e
        } catch HostConnectionError.timedOut {
            return nil
        }
    }

    /// The next agent session event within `seconds`, else nil.
    func agentSession(within seconds: TimeInterval) throws -> AgentSessionEvent? {
        do {
            guard case .agentSession(let e) = try next(timeout: seconds, where: {
                if case .agentSession = $0 { true } else { false }
            }) else { return nil }
            return e
        } catch HostConnectionError.timedOut {
            return nil
        }
    }

    /// When `state` began, as the host said just before it (v9); nil when it said nothing.
    func since(for state: AgentStateEvent) throws -> AgentSinceEvent? {
        do {
            guard case .agentSince(let e) = try next(timeout: 0.3, where: {
                if case .agentSince(let e) = $0 { e.seq == state.seq && e.session == state.session } else { false }
            }) else { return nil }
            return e
        } catch HostConnectionError.timedOut {
            return nil
        }
    }

    /// The next agent state event in `state`.
    func waitForState(_ state: AgentHookState) throws -> AgentStateEvent {
        guard case .agentState(let e) = try next(where: { if case .agentState(let e) = $0 { e.state == state } else { false } })
        else { throw HostConnectionError.unexpected }
        return e
    }

    func waitForOpen(_ id: UUID) throws {
        _ = try next { if case .askOpen(let e) = $0 { e.id == id } else { false } }
    }

    func waitForResult(_ answerID: UUID) throws -> AnswerOutcome {
        guard case .askResult(let r) = try next(where: { if case .askResult(let r) = $0 { r.answerID == answerID } else { false } })
        else { throw HostConnectionError.unexpected }
        return r.outcome
    }

    func waitForResolution(_ ask: UUID) throws -> HeldAskResolution {
        guard case .askResolved(let r) = try next(where: { if case .askResolved(let r) = $0 { r.askID == ask } else { false } })
        else { throw HostConnectionError.unexpected }
        return r
    }

    /// The ask's resolution if one comes within `seconds`, else nil.
    func resolution(_ ask: UUID, within seconds: TimeInterval) throws -> HeldAskResolution? {
        do {
            guard case .askResolved(let r) = try next(timeout: seconds, where: {
                if case .askResolved(let r) = $0 { r.askID == ask } else { false }
            }) else { return nil }
            return r
        } catch HostConnectionError.timedOut {
            return nil
        }
    }

    private func next(timeout: TimeInterval = 5, where match: (Message) -> Bool) throws -> Message {
        if let i = kept.firstIndex(where: match) { return kept.remove(at: i) }
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            guard let m = try connection.receive(timeout: max(0.01, deadline.timeIntervalSinceNow)) else {
                throw HostConnectionError.closed
            }
            if match(m) { return m }
            kept.append(m)
        }
    }
}

/// A stand-in for Coral.app's socket under the test's HOME: takes one hook, keeps its envelope, and replies after
/// `after` seconds (or never), then notices when the hook goes away.
private final class FakeCoral {
    private let listener: Int32
    private let gotEnvelope = DispatchSemaphore(value: 0)
    private let hookGone = DispatchSemaphore(value: 0)

    init(home: String, reply: String?, after: TimeInterval = 0) throws {
        let dir = home + "/Library/Application Support/Coral"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let path = dir + "/coral.sock"
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        listener = fd
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in path.utf8.enumerated() { raw[i] = b }
        }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(fd, 4) == 0 else { throw POSIXError(.EADDRINUSE) }
        Thread.detachNewThread { [gotEnvelope, hookGone] in
            let fd = accept(fd, nil, nil)
            guard fd >= 0 else { return }
            var buffer = [UInt8](repeating: 0, count: 65536)
            while read(fd, &buffer, buffer.count) > 0 {}
            gotEnvelope.signal()
            if let reply {
                Thread.sleep(forTimeInterval: after)
                _ = reply.withCString { write(fd, $0, strlen($0)) }
                close(fd)
                return
            }
            // The hook ends its side: a write then fails (or poll says hung up).
            let end = Date() + 10
            var pfd = pollfd(fd: fd, events: Int16(POLLHUP), revents: 0)
            while Date() < end {
                pfd.revents = 0
                if poll(&pfd, 1, 100) > 0, pfd.revents & Int16(POLLHUP) != 0 {
                    hookGone.signal()
                    break
                }
            }
            close(fd)
        }
    }

    deinit { close(listener) }

    func waitForEnvelope() -> Bool { gotEnvelope.wait(timeout: .now() + 5) == .success }
    func waitForHookGone() -> Bool { hookGone.wait(timeout: .now() + 5) == .success }
}

/// What a hook that didn't exit in time was doing, for the failure message: whether it still runs (a hang in
/// coral-hook) or had already exited (a missed wait), and if it runs, a one-second sample of its stacks in the log.
enum HookStall {
    static func describe(_ process: Process) -> String {
        guard process.isRunning else { return "it had already exited (status \(process.terminationStatus))" }
        let sample = Process()
        sample.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        sample.arguments = [String(process.processIdentifier), "1", "-mayDie"]
        let out = Pipe()
        sample.standardOutput = out
        sample.standardError = out
        if (try? sample.run()) != nil {
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            sample.waitUntilExit()
            print("coral-hook \(process.processIdentifier) stall sample:\n\(text)")
        }
        return "it still runs (pid \(process.processIdentifier); its stacks are in the log)"
    }
}
