import Darwin
import Foundation
import XCTest

/// AS1 (docs/41 §2): the face's acts. The parser, the wire, the caller proof and the waits are pure and tested here as
/// they are; then `coral-terminal` runs inside a tab of a real Debug host on a scratch socket and HOME, as a tab's
/// agent would, with this test as the app. Only the host this test started is stopped.
final class FaceActTests: XCTestCase {
    private static let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers")
    private static let host = helpers.appendingPathComponent("coral-pty-host").path
    private static let face = helpers.appendingPathComponent("coral-terminal").path

    // MARK: Parsing

    private func parse(_ argv: [String], tab: String? = nil, stdin: [UInt8]? = nil) -> Result<FaceAct, FaceActParse.Failure> {
        FaceActParse.parse(argv, tab: tab, stdin: { stdin })
    }

    private func act(_ argv: [String], tab: String? = nil, stdin: [UInt8]? = nil, file: StaticString = #filePath,
                     line: UInt = #line) throws -> FaceAct {
        switch parse(argv, tab: tab, stdin: stdin) {
        case .success(let act): return act
        case .failure(let failure):
            XCTFail(failure.message, file: file, line: line)
            throw failure
        }
    }

    private func failure(_ argv: [String], stdin: [UInt8]? = nil) -> String? {
        if case .failure(let f) = parse(argv, stdin: stdin) { return f.message }
        return nil
    }

    func testEachVerbParses() throws {
        let start = try act(["start", "codex", "--model", "gpt-5", "--task", "fix the build", "--worktree", "--from", "main",
                             "--project", "core-api", "--on", "dev-box", "--name", "Builder"])
        XCTAssertEqual(start.verb, .start)
        XCTAssertEqual(start.args, ["kind": "codex", "model": "gpt-5", "task": "fix the build", "worktree": "",
                                    "from": "main", "project": "core-api", "on": "dev-box", "name": "Builder"])
        XCTAssertEqual(start.targets, [])
        XCTAssertEqual(try act(["start", "claude", "--worktree", "feat/x"]).args["worktree"], "feat/x")

        let send = try act(["send", "c7", "run the tests"])
        XCTAssertEqual(send.verb, .send)
        XCTAssertEqual(send.targets, ["c7"])
        XCTAssertEqual(send.args, ["text": "run the tests"])

        let wait = try act(["wait", "c7", "c8", "--until", "ask", "--timeout", "0", "--after", "41"])
        XCTAssertEqual(wait.targets, ["c7", "c8"])
        XCTAssertEqual(wait.args, ["until": "ask", "timeout": "0", "after": "41"])

        XCTAssertEqual(try act(["read", "c7"]).args, ["mode": "last"])
        XCTAssertEqual(try act(["read", "c7", "--turn", "3", "--max", "65536"]).args, ["mode": "turn", "turn": "3", "max": "65536"])
        XCTAssertEqual(try act(["stop", "c7", "c9"]).targets, ["c7", "c9"])
        let list = try act(["list", "--mine"])
        XCTAssertEqual(list.verb, .list)
        XCTAssertEqual(list.targets, [])

        XCTAssertEqual(try act(["group", "rename", "Release prep"]).args, ["op": "rename", "name": "Release prep"])
        XCTAssertEqual(try act(["group", "add", "c4"]).targets, ["c4"])
        XCTAssertEqual(try act(["group", "remove", "c4"]).args, ["op": "remove"])
        let new = try act(["group", "new", "Tests", "c4", "c5"])
        XCTAssertEqual(new.args, ["op": "new", "name": "Tests"])
        XCTAssertEqual(new.targets, ["c4", "c5"])
        for parsed in [start, send, wait, list, new] { XCTAssertTrue(parsed.isWellFormed && parsed.hasRightTargets) }
    }

    func testTheTabHintIsSentAndDuplicatesAreOnce() throws {
        let tab = UUID().uuidString
        let wait = try act(["wait", "c3", "c3", "c4"], tab: tab)
        XCTAssertEqual(wait.targets, ["c3", "c4"])
        XCTAssertEqual(wait.args["tab"], tab)
        XCTAssertNil(try act(["stop", "c3"], tab: "").args["tab"])
    }

    func testStdinIsReadForADash() throws {
        XCTAssertEqual(try act(["send", "c2", "-"], stdin: Array("a long message\nwith lines".utf8)).args["text"],
                       "a long message\nwith lines")
        XCTAssertEqual(try act(["start", "default", "--task", "-"], stdin: Array("do it".utf8)).args["task"], "do it")
        XCTAssertEqual(failure(["send", "c2", "-"], stdin: [UInt8](repeating: 65, count: FaceActCaps.valueBytes + 1)),
                       "send: stdin is over 32 KB")
        XCTAssertEqual(failure(["send", "c2", "-"], stdin: []), "send: the text is empty")
        XCTAssertEqual(failure(["send", "c2", "-"], stdin: nil), "send: couldn't read stdin")
        XCTAssertNotNil(failure(["send", "c2", String(repeating: "x", count: FaceActCaps.valueBytes + 1)]))
    }

    func testUsageErrors() {
        XCTAssertEqual(failure(["send"]), "send needs ALIAS, such as c7 (coral-terminal state lists them)")
        XCTAssertEqual(failure(["send", "7", "hi"]), "7 isn't an alias: c and a number, such as c7")
        XCTAssertEqual(failure(["read", "c0"]), "c0 isn't an alias: c and a number, such as c7")
        XCTAssertEqual(failure(["wait", "c2", "--until", "finished"]), "wait: --until is done, stop, ask or any, not finished")
        XCTAssertEqual(failure(["wait", "--until", "done"]), "wait needs ALIAS... (or --since SEQ for the read-only wait)")
        XCTAssertEqual(failure(["wait", "c2", "--timeout", "-1"]), "wait: --timeout takes whole seconds")
        XCTAssertEqual(failure(["wait", "c2", "--bogus"]), "wait: unknown option --bogus; see coral-terminal help")
        XCTAssertEqual(failure(["start", "codex", "--yolo"]), "start: unknown option --yolo; see coral-terminal help")
        XCTAssertEqual(failure(["start", "bash"]), "start: KIND is one of claude, codex, copilot, opencode, antigravity, pi, default, not bash")
        XCTAssertEqual(failure(["start", "codex", "--model", "a", "--model", "b"]), "start: --model is given twice")
        XCTAssertEqual(failure(["read", "c2", "--last", "--turn", "2"]), "read: --last or --turn, not both")
        XCTAssertEqual(failure(["send", "c2", "a", "b"]), "send: unexpected b")
        XCTAssertEqual(failure(["stop"]), "stop needs ALIAS...")
        XCTAssertEqual(failure(["list"]), "list takes --mine: the tabs this tab started")
        XCTAssertEqual(failure(["group", "merge"]), "group: rename, add, remove or new, not merge")
        XCTAssertEqual(failure(["group", "new", "Tests"]), "group new needs NAME and ALIAS...")
        XCTAssertNotNil(failure(["stop"] + (1...17).map { "c\($0)" }), "at most 16 aliases")
    }

    func testOnlyWaitWithoutSinceIsAnAct() {
        XCTAssertTrue(FaceActParse.isAct(command: "wait", args: ["c2"]))
        XCTAssertTrue(FaceActParse.isAct(command: "wait", args: []))
        XCTAssertFalse(FaceActParse.isAct(command: "wait", args: ["--since", "4"]))
        XCTAssertFalse(FaceActParse.isAct(command: "state", args: []))
        for verb in ["start", "send", "read", "stop", "list", "group"] { XCTAssertTrue(FaceActParse.isAct(command: verb, args: [])) }
    }

    // MARK: The wire

    func testActMessagesRoundTrip() throws {
        let id = UUID()
        let messages: [Message] = [
            .faceAct(FaceAct(id: id, verb: .send, args: ["text": "hi", "tab": UUID().uuidString], targets: ["c7"])),
            .faceActReply(FaceActReply(id: id, code: .notFromTab, lines: ["Not from a Coral tab"], final: true)),
            .faceActRelay(FaceActRelay(id: UUID(), verb: .start, args: ["kind": "codex"], caller: UUID(), targets: [])),
            .faceActAnswer(FaceActAnswer(id: id, code: .ok, lines: ["{s0}"], sessions: [UUID()])),
            .faceConfig(FaceConfig(enabled: true)),
        ]
        for message in messages {
            XCTAssertEqual(try Message(message.frame), message)
            XCTAssertEqual(try message.frame.type.sinceVersion, 16)
        }
        XCTAssertEqual(TerminalKit.protocolVersion, 17)
        XCTAssertEqual(FaceExit.allCodes, [0, 1, 2, 3, 4, 5, 6])
    }

    func testAFrameOverTheCapsIsMalformed() throws {
        let tooMany = FaceAct(verb: .stop, targets: (1...17).map { "c\($0)" })
        XCTAssertThrowsError(try Message(Message.faceAct(tooMany).frame))
        let longValue = FaceAct(verb: .send, args: ["text": String(repeating: "x", count: FaceActCaps.valueBytes + 1)], targets: ["c1"])
        XCTAssertThrowsError(try Message(Message.faceAct(longValue).frame))
        let longKey = FaceAct(verb: .list, args: [String(repeating: "k", count: 33): "v"])
        XCTAssertThrowsError(try Message(Message.faceAct(longKey).frame))
        var keys: [String: String] = [:]
        for i in 0..<17 { keys["k\(i)"] = "v" }
        XCTAssertThrowsError(try Message(Message.faceAct(FaceAct(verb: .list, args: keys)).frame))
        let notAnAlias = FaceAct(verb: .stop, targets: ["../c1"])
        XCTAssertThrowsError(try Message(Message.faceAct(notAnAlias).frame))
        let lines = FaceActReply(id: UUID(), code: .ok, lines: Array(repeating: "x", count: 65), final: true)
        XCTAssertThrowsError(try Message(Message.faceActReply(lines).frame))
        let answer = FaceActAnswer(id: UUID(), code: .ok, lines: [String(repeating: "y", count: FaceActCaps.lineBytes + 1)])
        XCTAssertThrowsError(try Message(Message.faceActAnswer(answer).frame))
    }

    func testAnAnswersTokensBecomeAliases() {
        let a = UUID(), b = UUID()
        var sessions = [a, b]
        sessions += (2...10).map { _ in UUID() }
        let answer = FaceActAnswer(id: UUID(), code: .ok, lines: ["{s0}", "started {s1} and {s10}", "{s11} stays"],
                                   sessions: sessions)
        let names = Dictionary(uniqueKeysWithValues: sessions.enumerated().map { ($0.element, "c\($0.offset + 20)") })
        XCTAssertEqual(answer.rendered { names[$0]! }, ["c20", "started c21 and c30", "{s11} stays"])
    }

    // MARK: Who calls

    private let caller = UUID(), other = UUID()

    /// agent (100, the tab's foreground leader) → zsh (101) → coral-terminal (102); a script (103 → 104 → 105 → 106)
    /// runs coral-terminal (107) four parents down.
    private func prove(peer: pid_t, onTTY: Set<String> = ["/dev/ttys001"], leader: pid_t = 100, agent: Bool = true,
                       tab: String? = nil) -> Result<UUID, FaceCaller.Refusal> {
        let parents: [pid_t: pid_t] = [102: 101, 101: 100, 100: 50, 107: 106, 106: 105, 105: 104, 104: 103, 103: 100]
        let paths: [pid_t: String] = [101: "/bin/zsh", 103: "/bin/zsh", 104: "/bin/zsh", 105: "/bin/zsh", 106: "/bin/zsh"]
        return FaceCaller.prove(peer: peer, sessions: [(caller, "/dev/ttys001"), (other, "/dev/ttys002")],
                                runsOn: { _, tty in onTTY.contains(tty) }, leader: { $0 == self.caller ? leader : 999 },
                                parent: { parents[$0] }, path: { paths[$0] }, isAgent: { _ in agent }, claimedTab: tab)
    }

    /// The face (10) under `chain` (nearest first, paths), under the agent (1000, at `leader`).
    private func chain(_ chain: [String], leader: String = "/Users/me/.local/share/claude/versions/2.1.0") -> Bool {
        var parents: [pid_t: pid_t] = [1000: 1]
        var paths: [pid_t: String] = [1000: leader]
        var pid: pid_t = 10
        for (i, path) in chain.enumerated() {
            let up = pid_t(20 + i)
            parents[pid] = up
            paths[up] = path
            pid = up
        }
        parents[pid] = 1000
        return FaceCaller.isToolShellChain(peer: 10, leader: 1000, parent: { parents[$0] }, path: { paths[$0] })
    }

    /// Codex and Claude Code as Coral's shell-integration wrappers start them (`bin/codex`, `bin/claude` exec
    /// `agent-launch.sh`, which execs the real agent, so the agent leads the tab).
    func testCodexAndClaudeCodeThroughCoralsWrappersAreProven() {
        let node = "/opt/homebrew/Cellar/node/22.23.5/bin/node"
        let platform = "/opt/homebrew/lib/node_modules/@openai/codex/node_modules/@openai/codex-darwin-arm64/vendor/aarch64-apple-darwin/bin/codex"
        let nativeCodex = platform
        // Node with execve: codex.js becomes the native binary, which leads; `zsh -lc 'coral-terminal …'` and
        // sandbox-exec each exec in place, so the face is the leader's own child.
        XCTAssertTrue(chain([], leader: nativeCodex))
        XCTAssertTrue(chain(["/bin/zsh"], leader: nativeCodex), "zsh -lc 'cd x && coral-terminal …' forks")
        // Node without execve: node (codex.js) leads and spawns the native binary.
        XCTAssertTrue(chain([nativeCodex], leader: node))
        XCTAssertTrue(chain(["/bin/zsh", nativeCodex], leader: node))
        XCTAssertTrue(chain(["/bin/bash", "/usr/bin/sandbox-exec"], leader: nativeCodex), "a sandbox that stayed a parent")
        XCTAssertFalse(chain(["/bin/bash", "/usr/bin/sandbox-exec", nativeCodex], leader: node), "four hops, even so")
        XCTAssertTrue(chain(["/opt/homebrew/lib/node_modules/@openai/codex/vendor/aarch64-apple-darwin/codex/codex"], leader: node),
                      "the older layout")
        // Claude Code: its Bash tool runs `zsh -c 'source <snapshot> && eval …'`, which forks.
        XCTAssertTrue(chain(["/bin/zsh"]))
        XCTAssertTrue(chain(["/bin/zsh"], leader: node), "Claude Code from npm runs in node")
        // Still refused: a program between, a Codex helper, the native binary with no launcher above it.
        XCTAssertFalse(chain([node], leader: node), "node build.js run by the agent")
        XCTAssertFalse(chain(["/bin/zsh", node], leader: nativeCodex), "an MCP server under Codex")
        XCTAssertFalse(chain([platform.replacingOccurrences(of: "bin/codex", with: "bin/codex-code-mode-host")], leader: node))
        XCTAssertFalse(chain([nativeCodex], leader: nativeCodex), "the native binary only stands in for a launcher")
        XCTAssertFalse(chain([nativeCodex, "/bin/zsh"], leader: node), "only next to the leader")
        XCTAssertFalse(chain(["/tmp/x/node_modules/@openai/codex/vendor/codex"], leader: node), "a codex outside vendor/…")
    }

    func testTheTabsMainAgentIsProven() {
        XCTAssertEqual(prove(peer: 102), .success(caller))
        XCTAssertEqual(prove(peer: 102, tab: caller.uuidString), .success(caller))
    }

    func testAScriptTheAgentRunsIsNotTheAgent() {
        XCTAssertEqual(prove(peer: 107), .failure(.notMainAgent), "four parents down is a script, not the agent")
    }

    func testOnlyTheAgentsToolShellMayStandBetween() {
        XCTAssertTrue(chain(["/bin/zsh"]), "claude → zsh → face")
        XCTAssertTrue(chain(["/bin/bash", "/usr/bin/sandbox-exec"]), "codex → sandbox-exec → bash → face")
        XCTAssertTrue(chain(["/opt/homebrew/Cellar/fish/3.7.1/bin/fish"]))
        XCTAssertTrue(chain(["/bin/sh", "/bin/zsh"]), "a login shell inside the tool shell")
        XCTAssertFalse(chain(["/opt/homebrew/bin/node", "/bin/zsh"]), "claude → zsh → node build.js → face")
        XCTAssertFalse(chain(["/opt/homebrew/bin/node"]), "claude → an MCP server → face")
        XCTAssertTrue(chain([]), "the agent, or a tool shell that exec'd the face in its place")
        XCTAssertFalse(chain(["/opt/homebrew/bin/python3"]), "a script the agent runs")
        XCTAssertFalse(chain(["/usr/bin/sandbox-exec"]), "a sandbox alone is no tool shell")
        XCTAssertFalse(chain(["/bin/zsh", "/bin/zsh", "/bin/zsh"]), "four hops")
        XCTAssertFalse(chain(["/tmp/zsh"]), "a shell's name elsewhere is not a shell")
        XCTAssertFalse(chain(["/opt/homebrew/Cellar/node/22/bin/zsh"]), "another formula's file named zsh")
        XCTAssertFalse(FaceCaller.isToolShellChain(peer: 10, leader: 1000, parent: { $0 == 10 ? 20 : 1000 }, path: { _ in nil }),
                       "a parent whose path can't be read")
    }

    func testAPeerOnNoSessionsTerminalIsRefused() {
        XCTAssertEqual(prove(peer: 102, onTTY: []), .failure(.notFromTab))
        XCTAssertEqual(prove(peer: 102, onTTY: ["/dev/ttys001", "/dev/ttys002"]), .failure(.notFromTab))
    }

    func testATabHintForAnotherTabIsRefused() {
        XCTAssertEqual(prove(peer: 102, tab: other.uuidString), .failure(.notFromTab))
        XCTAssertEqual(prove(peer: 102, tab: "anything"), .failure(.notFromTab))
    }

    func testAShellInFrontIsNotAnAgent() {
        XCTAssertEqual(prove(peer: 102, agent: false), .failure(.notMainAgent))
        XCTAssertEqual(prove(peer: 102, leader: 77), .failure(.notMainAgent), "another program leads the terminal")
        XCTAssertEqual(FaceCaller.Refusal.notFromTab.words, "Not from a Coral tab")
        XCTAssertEqual(FaceCaller.Refusal.notMainAgent.words, "Only the agent in a Coral tab can do this")
    }

    // MARK: Waits

    func testDoneIsATurnThatEnded() {
        let s = UUID()
        var waits = FaceWaits()
        waits.observe(s, state: .idle, seq: 2)
        XCTAssertNil(waits.word(for: s, until: .done, after: nil, since: 2), "idle from the start never ran")
        waits.observe(s, state: .run, seq: 3)
        XCTAssertNil(waits.word(for: s, until: .done, after: nil, since: 2))
        waits.observe(s, state: .ask, seq: 4)
        XCTAssertEqual(waits.word(for: s, until: .ask, after: nil, since: 2), "ask")
        XCTAssertNil(waits.word(for: s, until: .done, after: nil, since: 2))
        waits.observe(s, state: .done, seq: 5)
        XCTAssertEqual(waits.word(for: s, until: .done, after: nil, since: 2), "done")
        XCTAssertEqual(waits.word(for: s, until: .stop, after: nil, since: 2), "done")
        XCTAssertEqual(waits.tracks[s], FaceWaits.Track(state: .done, seq: 5, lastRunSeq: 3, lastStopSeq: 5))
        waits.observe(s, state: .idle, seq: 6)
        XCTAssertEqual(waits.word(for: s, until: .done, after: nil, since: 2), "done", "done then idle is still ended")
    }

    /// MS0.2b: the host replaced itself in place while two children worked; their turns ended before the new image
    /// saw any start. Taken back at rest, done or idle, a wait with no `--after` takes them as done. A session this
    /// image made keeps the strict rule.
    func testAtRestAfterAnExecIsDone() {
        let done = UUID(), quiet = UUID(), fresh = UUID()
        var waits = FaceWaits()
        waits.takenBack = [done, quiet]
        waits.observe(done, state: .done, seq: 1)
        waits.observe(quiet, state: .idle, seq: 2)
        waits.observe(fresh, state: .idle, seq: 3)
        XCTAssertEqual(waits.word(for: done, until: .done, after: nil, since: 3), "done")
        XCTAssertEqual(waits.word(for: quiet, until: .stop, after: nil, since: 3), "done")
        XCTAssertNil(waits.word(for: fresh, until: .done, after: nil, since: 3), "made here: idle may not have run yet")
        XCTAssertNil(waits.word(for: done, until: .done, after: 1, since: 3), "a lead that sent waits for the new turn")
        waits.observe(quiet, state: .run, seq: 4)
        XCTAssertNil(waits.word(for: quiet, until: .done, after: nil, since: 3), "a turn seen here runs to its end")
        // A lead sent to it: the shortcut is over, even with no --after and the message's turn not started yet.
        waits.sent(to: [done])
        XCTAssertNil(waits.word(for: done, until: .done, after: nil, since: 3))
    }

    /// MS0.2b: `send` said @12 before an exec; the new board counts from 1. That SEQ then means "any turn seen here".
    func testAnAfterFromBeforeAnExecMeansAnyTurnSeenHere() {
        XCTAssertEqual(FaceWaits.clampedAfter(12, board: 4, until: .done), 0)
        XCTAssertNil(FaceWaits.clampedAfter(12, board: 4, until: .any), "any: a change after the wait began")
        XCTAssertEqual(FaceWaits.clampedAfter(4, board: 4, until: .done), 4)
        XCTAssertNil(FaceWaits.clampedAfter(nil, board: 4, until: .done))
        let s = UUID()
        var waits = FaceWaits()
        waits.takenBack = [s]
        waits.observe(s, state: .idle, seq: 2)
        XCTAssertNil(waits.word(for: s, until: .done, after: 0, since: 4), "the message's turn hasn't run yet")
        waits.observe(s, state: .run, seq: 5)
        waits.observe(s, state: .done, seq: 6)
        XCTAssertEqual(waits.word(for: s, until: .done, after: 0, since: 4), "done")
    }

    func testAfterSkipsAnEarlierTurn() {
        let s = UUID()
        var waits = FaceWaits()
        waits.observe(s, state: .run, seq: 3)
        waits.observe(s, state: .done, seq: 4)
        // The lead sent a message at SEQ 4: the turn that ended at 4 is not its reply.
        XCTAssertNil(waits.word(for: s, until: .done, after: 4, since: 4))
        waits.observe(s, state: .run, seq: 7)
        XCTAssertNil(waits.word(for: s, until: .done, after: 4, since: 4))
        waits.observe(s, state: .idle, seq: 9)
        XCTAssertEqual(waits.word(for: s, until: .done, after: 4, since: 4), "done")
    }

    func testGoneAnswersDoneAndStop() {
        let s = UUID()
        var waits = FaceWaits()
        waits.observe(s, state: .run, seq: 3)
        XCTAssertNil(waits.word(for: s, until: .stop, after: nil, since: 3))
        waits.observe(s, state: .gone, seq: 4)
        XCTAssertEqual(waits.word(for: s, until: .stop, after: nil, since: 3), "gone")
        XCTAssertEqual(waits.word(for: s, until: .done, after: nil, since: 3), "gone")
        XCTAssertEqual(waits.word(for: UUID(), until: .done, after: nil, since: 3), "gone", "a forgotten session is gone")
    }

    /// A lead sends at SEQ 10; the child was still ending its earlier turn and goes run, done, run, done within a
    /// second. Fed each change as it happens (`AskTable.onState`), the wait answers on the new turn's end only.
    func testAFastRunDoneRunIsEachSeen() {
        let s = UUID()
        var waits = FaceWaits()
        waits.observe(s, state: .run, seq: 8)
        waits.observe(s, state: .done, seq: 11)
        XCTAssertNil(waits.word(for: s, until: .done, after: 10, since: 10), "the earlier turn's end")
        waits.observe(s, state: .run, seq: 12)
        XCTAssertNil(waits.word(for: s, until: .done, after: 10, since: 10))
        waits.observe(s, state: .done, seq: 13)
        XCTAssertEqual(waits.word(for: s, until: .done, after: 10, since: 10), "done")
        XCTAssertEqual(waits.tracks[s], FaceWaits.Track(state: .done, seq: 13, lastRunSeq: 12, lastStopSeq: 13))
    }

    func testCapsCountByCallerAndInAll() {
        let limits = FaceActLimits()
        let a = UUID(), b = UUID()
        XCTAssertTrue(limits.admits(caller: a, running: Array(repeating: a, count: 7)))
        XCTAssertFalse(limits.admits(caller: a, running: Array(repeating: a, count: 8)), "8 from one tab")
        XCTAssertTrue(limits.admits(caller: b, running: Array(repeating: a, count: 8)), "another tab still may")
        let many = (0..<64).map { _ in UUID() }
        XCTAssertFalse(limits.admits(caller: b, running: many), "64 in all")
        XCTAssertTrue(limits.admits(caller: b, running: Array(many.prefix(63))))
    }

    func testAnyIsAChangeAfterTheWaitBegan() {
        let s = UUID()
        var waits = FaceWaits()
        waits.observe(s, state: .idle, seq: 5)
        XCTAssertNil(waits.word(for: s, until: .any, after: nil, since: 5))
        XCTAssertEqual(waits.word(for: s, until: .any, after: 4, since: 5), "idle")
        waits.observe(s, state: .run, seq: 6)
        XCTAssertEqual(waits.word(for: s, until: .any, after: nil, since: 5), "run")
    }

    // MARK: The MCP face

    private func mcp(_ object: [String: Any]) -> FaceMCP.Step {
        let line = String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        return FaceMCP.handle(line, version: "1.2.3", tab: "TAB")
    }

    private func reply(_ step: FaceMCP.Step, file: StaticString = #filePath, line: UInt = #line) throws -> [String: Any] {
        guard case .reply(let text) = step else { XCTFail("not a reply: \(step)", file: file, line: line); throw CancellationError() }
        XCTAssertFalse(text.contains("\n"), "one message, one line", file: file, line: line)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], file: file, line: line)
    }

    private func call(_ tool: String, _ arguments: [String: Any]) -> FaceMCP.Step {
        mcp(["jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": ["name": tool, "arguments": arguments]])
    }

    private func calledAct(_ tool: String, _ arguments: [String: Any], file: StaticString = #filePath, line: UInt = #line) throws -> FaceAct {
        guard case .act(let id, let name, let act) = call(tool, arguments) else {
            XCTFail("\(tool) \(arguments) made no act: \(call(tool, arguments))", file: file, line: line)
            throw CancellationError()
        }
        XCTAssertEqual(id, .number(.init(7)), file: file, line: line)
        XCTAssertEqual(name, tool, file: file, line: line)
        XCTAssertEqual(act.args["tab"], "TAB", "a hint, as the CLI sends it", file: file, line: line)
        var bare = act
        bare.args["tab"] = nil
        return bare
    }

    private func toolError(_ tool: String, _ arguments: [String: Any]) throws -> String? {
        let result = try XCTUnwrap(try reply(call(tool, arguments))["result"] as? [String: Any])
        guard result["isError"] as? Bool == true else { return nil }
        return ((result["content"] as? [[String: Any]])?.first)?["text"] as? String
    }

    /// Told only what the tools do, Claude Code ran `codex exec` in its own shell instead (2026-12-10): the words must
    /// say to use them in place of another agent's CLI.
    func testMCPWordsSendAgentsToStartAgentInsteadOfACLI() throws {
        XCTAssertTrue(FaceMCP.instructions.contains("instead of running `codex exec`, `claude -p`"))
        let start = try XCTUnwrap(FaceMCP.tools.first { $0["name"] as? String == "start_agent" })
        let words = try XCTUnwrap(start["description"] as? String)
        XCTAssertTrue(words.contains("instead of running `codex exec`, `claude -p`"))
        for agent in ["Codex", "Claude Code", "OpenCode"] { XCTAssertTrue(words.contains(agent), agent) }
    }

    func testMCPInitializesAndListsItsTools() throws {
        let initialized = try reply(mcp(["jsonrpc": "2.0", "id": 1, "method": "initialize",
                                         "params": ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "t", "version": "1"]]]))
        XCTAssertEqual(initialized["id"] as? Int, 1)
        let result = try XCTUnwrap(initialized["result"] as? [String: Any])
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-06-18")
        XCTAssertEqual(result["serverInfo"] as? [String: String], ["name": "coral-terminal", "version": "1.2.3"])
        XCTAssertNotNil((result["capabilities"] as? [String: Any])?["tools"])
        let older = try reply(mcp(["jsonrpc": "2.0", "id": "a", "method": "initialize", "params": ["protocolVersion": "2025-03-26"]]))
        XCTAssertEqual((older["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-03-26")
        XCTAssertEqual(older["id"] as? String, "a")
        XCTAssertEqual(mcp(["jsonrpc": "2.0", "method": "notifications/initialized"]), .none)
        XCTAssertEqual(try reply(mcp(["jsonrpc": "2.0", "id": 2, "method": "ping"]))["result"] as? [String: String], [:])

        let listed = try XCTUnwrap(try reply(mcp(["jsonrpc": "2.0", "id": 3, "method": "tools/list"]))["result"] as? [String: Any])
        let tools = try XCTUnwrap(listed["tools"] as? [[String: Any]])
        var names = ["start_agent", "send_to_agent", "wait_for_agents", "read_agent_reply", "stop_agents", "list_my_agents", "organize_group",
                     "preview_open", "preview_look", "preview_click", "preview_type", "preview_scroll", "preview_size", "preview_log",
                     "preview_screenshot"]
        #if MISSIONS
        names += ["propose_plan", "start_step", "step_done", "offer_decision", "request_landing", "mission_status", "read_usage"]
        #endif
        XCTAssertEqual(tools.compactMap { $0["name"] as? String }, names)
        for tool in tools {
            XCTAssertFalse((tool["description"] as? String ?? "").isEmpty)
            let schema = try XCTUnwrap(tool["inputSchema"] as? [String: Any])
            XCTAssertEqual(schema["type"] as? String, "object")
            XCTAssertNotNil(schema["properties"] as? [String: Any])
        }
        let start = try XCTUnwrap(tools.first)
        XCTAssertEqual((start["inputSchema"] as? [String: Any])?["required"] as? [String], ["agent"])
        XCTAssertEqual(((start["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])
            .flatMap { ($0["agent"] as? [String: Any])?["enum"] as? [String] }, FaceActParse.kinds)
    }

    func testEachToolIsItsCLIVerbsAct() throws {
        XCTAssertEqual(try calledAct("start_agent", ["agent": "codex", "task": "fix the build", "model": "gpt-5", "worktree": true,
                                                     "branch": "feat/x", "from": "main", "project": "core-api", "name": "Builder"]).withID(nil),
                       try act(["start", "codex", "--task", "fix the build", "--model", "gpt-5", "--worktree", "feat/x",
                                "--from", "main", "--project", "core-api", "--name", "Builder"]).withID(nil))
        XCTAssertEqual(try calledAct("start_agent", ["agent": "default", "worktree": true]).args, ["kind": "default", "worktree": ""])
        XCTAssertEqual(try calledAct("start_agent", ["agent": "claude", "worktree": false]).args, ["kind": "claude"])
        XCTAssertEqual(try calledAct("send_to_agent", ["agent_id": "c7", "text": "run the tests"]).withID(nil),
                       try act(["send", "c7", "run the tests"]).withID(nil))
        let wait = try calledAct("wait_for_agents", ["agent_ids": ["c7", "c8", "c7"], "until": "ask", "after": 41])
        XCTAssertEqual(wait.verb, .wait)
        XCTAssertEqual(wait.targets, ["c7", "c8"])
        XCTAssertEqual(wait.args, ["until": "ask", "timeout": "300", "after": "41"])
        XCTAssertEqual(try calledAct("wait_for_agents", ["agent_ids": ["c7"], "timeout_seconds": 5000]).args["timeout"], "900")
        XCTAssertEqual(try calledAct("read_agent_reply", ["agent_id": "c7"]).args, ["mode": "last"])
        XCTAssertEqual(try calledAct("read_agent_reply", ["agent_id": "c7", "turn": 3, "max_bytes": 100]).args,
                       ["mode": "turn", "turn": "3", "max": "100"])
        XCTAssertEqual(try calledAct("stop_agents", ["agent_ids": ["c3", "c4"]]).targets, ["c3", "c4"])
        XCTAssertEqual(try calledAct("list_my_agents", [:]).verb, .list)
        let group = try calledAct("organize_group", ["op": "new", "name": "Tests", "agent_ids": ["c4", "c5"]])
        XCTAssertEqual(group.withID(nil), try act(["group", "new", "Tests", "c4", "c5"]).withID(nil))
        XCTAssertEqual(try calledAct("organize_group", ["op": "rename", "name": "Release"]).args, ["op": "rename", "name": "Release"])
    }

    func testBadArgumentsAreToolErrorsAndUnknownThingsAreProtocolErrors() throws {
        XCTAssertEqual(try toolError("start_agent", ["agent": "bash"]), "start: the agent is one of claude, codex, copilot, opencode, antigravity, pi, default")
        XCTAssertNotNil(try toolError("start_agent", [:]))
        XCTAssertEqual(try toolError("start_agent", ["agent": "codex", "yolo": true]), "start_agent takes no yolo")
        XCTAssertEqual(try toolError("start_agent", ["agent": "codex", "worktree": 1]), "worktree must be true or false")
        XCTAssertEqual(try toolError("send_to_agent", ["agent_id": "7", "text": "x"]), "7 isn't an alias: c and a number, such as c7")
        XCTAssertEqual(try toolError("send_to_agent", ["agent_id": "c7", "text": ""]), "send: the text is empty or over 32 KB")
        XCTAssertNotNil(try toolError("send_to_agent", ["agent_id": "c7", "text": String(repeating: "x", count: FaceActCaps.valueBytes + 1)]))
        XCTAssertEqual(try toolError("wait_for_agents", ["agent_ids": []]), "wait needs aliases, such as c7")
        XCTAssertEqual(try toolError("wait_for_agents", ["agent_ids": ["c1"], "until": "finished"]), "wait: until is done, stop, ask or any")
        XCTAssertEqual(try toolError("wait_for_agents", ["agent_ids": "c1"]), #"agent_ids must be a list of ids, such as ["c7"]"#)
        XCTAssertEqual(try toolError("wait_for_agents", ["agent_ids": ["c1"], "timeout_seconds": 1.5]), "timeout_seconds must be a whole number")
        XCTAssertEqual(try toolError("organize_group", ["op": "rename"]), "group rename needs a name")
        XCTAssertEqual(try toolError("organize_group", ["op": "add", "agent_ids": ["c1", "c2"]]), "group needs aliases, such as c7")

        let unknownTool = try reply(call("format_disk", [:]))
        XCTAssertEqual((unknownTool["error"] as? [String: Any])?["code"] as? Int, -32602)
        let unknown = try reply(mcp(["jsonrpc": "2.0", "id": 9, "method": "resources/list"]))
        XCTAssertEqual((unknown["error"] as? [String: Any])?["code"] as? Int, -32601)
        XCTAssertEqual(unknown["id"] as? Int, 9)
        guard case .reply(let garbage) = FaceMCP.handle("{not json", version: "1", tab: nil) else { return XCTFail() }
        XCTAssertTrue(garbage.contains("-32700"), garbage)
        XCTAssertEqual(FaceMCP.handle("   ", version: "1", tab: nil), .none)
    }

    /// An id goes back exactly as it came: past Int64, with a fraction, or a string.
    func testRepliesKeepTheRequestsIDAsSent() throws {
        for id in ["18446744073709551617", "1.5", "-3", #""abc""#] {
            guard case .reply(let text) = FaceMCP.handle(#"{"jsonrpc":"2.0","id":\#(id),"method":"ping"}"#, version: "1", tab: nil) else {
                return XCTFail(id)
            }
            XCTAssertTrue(text.contains(#""id":\#(id)"#), "\(id): \(text)")
        }
        guard case .act(let id, _, _) = FaceMCP.handle(
            #"{"jsonrpc":"2.0","id":9007199254740993,"method":"tools/call","params":{"name":"list_my_agents"}}"#, version: "1", tab: nil)
        else { return XCTFail() }
        XCTAssertTrue(FaceMCP.result(id: id, tool: "list_my_agents", code: .ok, lines: []).contains(#""id":9007199254740993"#))
    }

    func testOneProcessCantTakeEveryFaceConnection() {
        let admission = FaceAdmission()
        XCTAssertTrue(admission.admits(pid: 10, open: Array(repeating: 10, count: 5)))
        XCTAssertFalse(admission.admits(pid: 10, open: Array(repeating: 10, count: 6)), "6 from one MCP server")
        XCTAssertTrue(admission.admits(pid: 11, open: Array(repeating: 10, count: 6)), "another tab, or the person's state, still may")
        let many = (0..<32).map { pid_t(100 + $0) }
        XCTAssertFalse(admission.admits(pid: 11, open: many), "32 in all")
        XCTAssertTrue(admission.admits(pid: 11, open: Array(many.prefix(31))))
        XCTAssertGreaterThan(admission.total, admission.perPeer * 4)
        XCTAssertEqual(FaceActLimits(perCaller: 4).perCaller, 4)
    }

    func testResultsSayErrorsAndAWaitTimeoutIsNone() throws {
        func parsed(_ text: String) throws -> (text: String, isError: Bool) {
            let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            let result = try XCTUnwrap(object["result"] as? [String: Any])
            let content = try XCTUnwrap((result["content"] as? [[String: Any]])?.first)
            XCTAssertEqual(content["type"] as? String, "text")
            return (try XCTUnwrap(content["text"] as? String), try XCTUnwrap(result["isError"] as? Bool))
        }
        let done = try parsed(FaceMCP.result(id: .number(.init(1)), tool: "wait_for_agents", code: .ok, lines: ["c7 done", "@41"]))
        XCTAssertEqual(done.text, "c7 done\n@41")
        XCTAssertFalse(done.isError)
        let timeout = try parsed(FaceMCP.result(id: .number(.init(1)), tool: "wait_for_agents", code: .no, lines: ["c7 done", "timeout c8"]))
        XCTAssertFalse(timeout.isError, "the agent may call it again")
        XCTAssertTrue(try parsed(FaceMCP.result(id: .number(.init(1)), tool: "start_agent", code: .no, lines: ["The person said no"])).isError)
        XCTAssertTrue(try parsed(FaceMCP.result(id: .number(.init(1)), tool: "start_agent", code: .notFromTab, lines: ["Not from a Coral tab"])).isError)
        XCTAssertTrue(try parsed(FaceMCP.failed(id: .string("x"), "Coral Terminal isn't running")).isError)
        let none = try parsed(FaceMCP.result(id: .number(.init(1)), tool: "list_my_agents", code: .ok, lines: []))
        XCTAssertEqual(none.text, FaceMCP.noAgents, "an empty list says so, not a bare ok")
        XCTAssertFalse(none.isError)
        XCTAssertEqual(try parsed(FaceMCP.result(id: .number(.init(1)), tool: "stop_agents", code: .ok, lines: [])).text, "ok")
    }

    /// How Claude Code and Codex start a stdio MCP server: Claude Code spawns it straight (no shell, the same
    /// session); Codex's native binary straight too, and under a node launcher on a Node with no `execve`.
    func testAnMCPServerTheAgentStartedIsTheAgents() {
        let nativeCodex = "/opt/homebrew/lib/node_modules/@openai/codex/node_modules/@openai/codex-darwin-arm64/vendor/aarch64-apple-darwin/bin/codex"
        XCTAssertTrue(chain([]), "claude → coral-terminal mcp")
        XCTAssertTrue(chain([], leader: nativeCodex), "codex → coral-terminal mcp")
        XCTAssertTrue(chain([nativeCodex], leader: "/opt/homebrew/bin/node"), "node codex.js → codex → coral-terminal mcp")
        XCTAssertFalse(chain(["/opt/homebrew/bin/node"]), "another MCP server, in node, running ours")
        XCTAssertFalse(chain(["/usr/local/bin/uvx"]), "another MCP server's launcher")
    }

    // MARK: Through the host, from inside a tab

    /// A tab whose foreground program is named `claude` (bash with that argv[0], as npm installs show their agent) runs `coral-terminal` as its agent would:
    /// the host proves the tab, relays `start` to this test (the app) with the proven caller and turns `{s0}` into an
    /// alias; a tab hint for another tab is refused; a wait times out naming its target; a tab can't target itself.
    func testActsFromATabsAgentReachTheApp() throws {
        var template = Array((NSTemporaryDirectory() + "fa.XXXXXX").utf8CString)
        let dir = try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) })
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let socket = dir + "/h.sock"
        let host = Process()
        host.executableURL = URL(fileURLWithPath: Self.host)
        host.arguments = ["--socket", socket, "--idle-exit", "0"]
        host.environment = ["HOME": dir, "PATH": "/usr/bin:/bin", "TMPDIR": dir + "/"]
        host.standardOutput = FileHandle.nullDevice
        host.standardError = FileHandle.nullDevice
        try host.run()
        defer { host.terminate(); host.waitUntilExit() }

        var opened: HostConnection?
        for _ in 0..<100 where opened == nil {
            opened = try? HostConnection.open(path: socket, expectedListener: Self.host, version: FrameType.faceAct.sinceVersion)
            if opened == nil { usleep(30_000) }
        }
        let app = try XCTUnwrap(opened)
        defer { app.close() }
        try app.send(.askSync(lastSeq: 0))
        try app.send(.faceConfig(FaceConfig(enabled: true)))
        while true {
            guard let message = try app.receive(timeout: 5) else { return XCTFail("no askSynced") }
            if case .askSynced = message { break }
        }

        // c1: a tab running nothing the act is about. c2: the agent's tab.
        let sleeper = UUID(), tab = UUID()
        let control = try HostConnection.open(path: socket, expectedListener: Self.host, version: FrameType.askSync.sinceVersion)
        defer { control.close() }
        try control.send(.open(OpenRequest(session: sleeper, create: .init(
            cwd: dir, cols: 80, rows: 24, termProgramVersion: "0", argv: ["/bin/sleep", "30"], env: ["HOME": dir]))))
        XCTAssertEqual(try control.receive(timeout: 5), .attached(AttachedReply(session: sleeper, created: true, outputStart: 0)))
        let face = Self.face, other = UUID().uuidString
        // Each command in the agent's tool shell, as Claude Code's Bash tool runs it (`; true`: zsh doesn't exec the
        // last command, so the shell stays between). The fifth runs through a program the agent ran (perl's `system` forks), which is not the agent.
        func tool(_ command: String) -> String { "/bin/zsh -c '\(command); true'" }
        let script = """
            \(tool("\"\(face)\" start codex --task hi --socket \"\(socket)\" > \"\(dir)/o1\" 2>&1; echo $? > \"\(dir)/c1\""))
            \(tool("CORAL_TERMINAL_TAB=\(other) \"\(face)\" list --mine --socket \"\(socket)\" > \"\(dir)/o2\" 2>&1; echo $? > \"\(dir)/c2\""))
            \(tool("\"\(face)\" wait c1 --until any --timeout 1 --socket \"\(socket)\" > \"\(dir)/o3\" 2>&1; echo $? > \"\(dir)/c3\""))
            \(tool("\"\(face)\" stop c2 --socket \"\(socket)\" > \"\(dir)/o4\" 2>&1; echo $? > \"\(dir)/c4\""))
            /usr/bin/perl -e 'exit(system(@ARGV) >> 8)' "\(face)" list --mine --socket "\(socket)" > "\(dir)/o5" 2>&1; echo $? > "\(dir)/c5"
            touch "\(dir)/done"; sleep 30
            """
        try script.write(toFile: dir + "/agent.sh", atomically: true, encoding: .utf8)
        let tabControl = try HostConnection.open(path: socket, expectedListener: Self.host, version: FrameType.askSync.sinceVersion)
        defer { tabControl.close() }
        try tabControl.send(.open(OpenRequest(session: tab, create: .init(
            cwd: dir, cols: 80, rows: 24, termProgramVersion: "0", argv: ["/bin/bash", "-c", "exec -a claude /bin/bash \"\(dir)/agent.sh\""], env: ["HOME": dir]))))
        XCTAssertEqual(try tabControl.receive(timeout: 5), .attached(AttachedReply(session: tab, created: true, outputStart: 0)))

        // The start reaches the app with the tab the host proved, the hint gone.
        func read(_ name: String) -> String { (try? String(contentsOfFile: dir + "/" + name, encoding: .utf8)) ?? "" }
        var relay: FaceActRelay?
        for _ in 0..<50 where relay == nil {
            guard let message = try? app.receive(timeout: 10) else { break }
            if case .faceActRelay(let r) = message { relay = r }
        }
        let start = try XCTUnwrap(relay, "no relay reached the app: \(read("o1")) \(read("c1"))")
        XCTAssertEqual(start.verb, .start)
        XCTAssertEqual(start.caller, tab)
        XCTAssertEqual(start.args, ["kind": "codex", "task": "hi"])
        XCTAssertEqual(start.targets, [])
        try app.send(.faceActAnswer(FaceActAnswer(id: start.id, code: .ok, lines: ["{s0}"], sessions: [sleeper])))

        for _ in 0..<200 where !FileManager.default.fileExists(atPath: dir + "/done") { usleep(50_000) }
        XCTAssertEqual(read("o1"), "c1\n")
        XCTAssertEqual(read("c1"), "0\n")
        XCTAssertEqual(read("o2"), "Not from a Coral tab\n")
        XCTAssertEqual(read("c2"), "5\n")
        XCTAssertEqual(read("o3"), "timeout c1\n")
        XCTAssertEqual(read("c3"), "1\n")
        XCTAssertEqual(read("o4"), "c2 is this tab\n")
        XCTAssertEqual(read("c4"), "2\n")
        XCTAssertEqual(read("o5"), "Only the agent in a Coral tab can do this\n")
        XCTAssertEqual(read("c5"), "5\n")
    }

    /// AS1 MCP: the agent in a tab (bash with argv[0] `claude`) starts `coral-terminal mcp` as its own child, as
    /// Claude Code starts a stdio server, and pipes it an initialize, the tool list and two calls. The start reaches the
    /// test-as-app with the tab the host proved, its answer comes back as the call's result, a bad call is a tool error
    /// at once, and at the end of stdin the server waits for the call still running, then exits 0. Stdout holds
    /// JSON-RPC lines only.
    func testAnAgentsMCPServerStartsAnAgentThroughTheHost() throws {
        var template = Array((NSTemporaryDirectory() + "fm.XXXXXX").utf8CString)
        let dir = try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) })
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let socket = dir + "/h.sock"
        let host = Process()
        host.executableURL = URL(fileURLWithPath: Self.host)
        host.arguments = ["--socket", socket, "--idle-exit", "0"]
        host.environment = ["HOME": dir, "PATH": "/usr/bin:/bin", "TMPDIR": dir + "/"]
        host.standardOutput = FileHandle.nullDevice
        host.standardError = FileHandle.nullDevice
        try host.run()
        defer { host.terminate(); host.waitUntilExit() }
        var opened: HostConnection?
        for _ in 0..<100 where opened == nil {
            opened = try? HostConnection.open(path: socket, expectedListener: Self.host, version: FrameType.faceAct.sinceVersion)
            if opened == nil { usleep(30_000) }
        }
        let app = try XCTUnwrap(opened)
        defer { app.close() }
        try app.send(.askSync(lastSeq: 0))
        while true {
            guard let message = try app.receive(timeout: 5) else { return XCTFail("no askSynced") }
            if case .askSynced = message { break }
        }

        let input = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"start_agent","arguments":{"agent":"codex","task":"hi"}}}"#,
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"start_agent","arguments":{"agent":"bash"}}}"#,
        ].joined(separator: "\n") + "\n"
        try input.write(toFile: dir + "/in.jsonl", atomically: true, encoding: .utf8)
        let script = """
            "\(Self.face)" mcp --socket "\(socket)" < "\(dir)/in.jsonl" > "\(dir)/out.jsonl" 2> "\(dir)/err"; echo $? > "\(dir)/code"
            touch "\(dir)/done"; sleep 30
            """
        try script.write(toFile: dir + "/agent.sh", atomically: true, encoding: .utf8)
        let tab = UUID()
        let tabControl = try HostConnection.open(path: socket, expectedListener: Self.host, version: FrameType.askSync.sinceVersion)
        defer { tabControl.close() }
        try tabControl.send(.open(OpenRequest(session: tab, create: .init(
            cwd: dir, cols: 80, rows: 24, termProgramVersion: "0", argv: ["/bin/bash", "-c", "exec -a claude /bin/bash \"\(dir)/agent.sh\""], env: ["HOME": dir]))))
        XCTAssertEqual(try tabControl.receive(timeout: 5), .attached(AttachedReply(session: tab, created: true, outputStart: 0)))

        func read(_ name: String) -> String { (try? String(contentsOfFile: dir + "/" + name, encoding: .utf8)) ?? "" }
        var relay: FaceActRelay?
        for _ in 0..<50 where relay == nil {
            guard let message = try? app.receive(timeout: 10) else { break }
            if case .faceActRelay(let r) = message { relay = r }
        }
        let start = try XCTUnwrap(relay, "no relay reached the app: \(read("out.jsonl")) \(read("err"))")
        XCTAssertEqual(start.verb, .start)
        XCTAssertEqual(start.caller, tab)
        XCTAssertEqual(start.args, ["kind": "codex", "task": "hi"])
        try app.send(.faceActAnswer(FaceActAnswer(id: start.id, code: .ok, lines: ["{s0}"], sessions: [tab])))

        for _ in 0..<200 where !FileManager.default.fileExists(atPath: dir + "/done") { usleep(50_000) }
        XCTAssertEqual(read("code"), "0\n", read("err"))
        let lines = read("out.jsonl").split(separator: "\n").map(String.init)
        var byID: [Int: [String: Any]] = [:]
        for line in lines {
            let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], line)
            XCTAssertEqual(object["jsonrpc"] as? String, "2.0")
            byID[try XCTUnwrap(object["id"] as? Int)] = object
        }
        XCTAssertEqual(lines.count, 4, "the notification gets nothing")
        XCTAssertEqual(((byID[1]?["result"] as? [String: Any])?["serverInfo"] as? [String: Any])?["name"] as? String, "coral-terminal")
        XCTAssertEqual(((byID[2]?["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.count, FaceMCP.tools.count)
        let started = try XCTUnwrap(byID[3]?["result"] as? [String: Any])
        XCTAssertEqual(started["isError"] as? Bool, false)
        XCTAssertEqual((started["content"] as? [[String: Any]])?.first?["text"] as? String, "c1", "the tab's own alias, from {s0}")
        XCTAssertEqual((byID[4]?["result"] as? [String: Any])?["isError"] as? Bool, true)
    }

    /// The test runner is on no tab's terminal: the host refuses it before anything else, and a usage error never
    /// reaches the host.
    func testFromOutsideATabTheActIsRefused() throws {
        var template = Array((NSTemporaryDirectory() + "fo.XXXXXX").utf8CString)
        let dir = try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) })
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let socket = dir + "/h.sock"
        let host = Process()
        host.executableURL = URL(fileURLWithPath: Self.host)
        host.arguments = ["--socket", socket, "--idle-exit", "0"]
        host.environment = ["HOME": dir, "PATH": "/usr/bin:/bin", "TMPDIR": dir + "/"]
        host.standardOutput = FileHandle.nullDevice
        host.standardError = FileHandle.nullDevice
        try host.run()
        defer { host.terminate(); host.waitUntilExit() }
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: socket) { usleep(30_000) }

        let outside = try run(["start", "claude", "--socket", socket])
        XCTAssertEqual(outside.code, 5)
        XCTAssertEqual(outside.out, "Not from a Coral tab\n")
        #if MISSIONS
        // MS2.6: the mission verbs go through the same proof, before anything reads their op.
        for argv in [["mission", "status"], ["mission", "usage"], ["mission", "start-step", "api"], ["mission", "step-done"]] {
            let refused = try run(argv + ["--socket", socket])
            XCTAssertEqual(refused.code, 5, argv.joined(separator: " "))
            XCTAssertEqual(refused.out, "Not from a Coral tab\n", argv.joined(separator: " "))
        }
        #endif
        let usage = try run(["wait", "--until", "done", "--socket", socket])
        XCTAssertEqual(usage.code, 2)
        XCTAssertEqual(usage.out, "")
        XCTAssertTrue(usage.err.contains("wait needs ALIAS"), usage.err)
    }

    private func run(_ args: [String]) throws -> (code: Int32, out: String, err: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Self.face)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self), String(decoding: errData, as: UTF8.self))
    }
}

private extension FaceAct {
    /// The act with a fixed id, to compare two made apart.
    func withID(_ id: UUID?) -> FaceAct {
        var copy = self
        copy.id = id ?? UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
        return copy
    }
}

private extension FaceExit {
    static var allCodes: [Int32] { [FaceExit.ok, .no, .usage, .noWindow, .limit, .notFromTab, .off].map(\.rawValue) }
}
