import Darwin
import Foundation
import XCTest

/// The read-only agent face (T0.12 step 3): the line format on the recorded ask fixtures, and `coral-terminal` against
/// a real Debug host on a scratch socket and HOME (only the host this test started is stopped).
final class AgentFaceTests: XCTestCase {
    private static let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers")
    private static let host = helpers.appendingPathComponent("coral-pty-host").path
    private static let face = helpers.appendingPathComponent("coral-terminal").path
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/asks")

    private func line(_ fixture: String) throws -> FaceLine {
        let data = try Data(contentsOf: Self.fixtures.appendingPathComponent(fixture))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let ask = FaceAskSummary.from(payload: try XCTUnwrap(object["payload"] as? [String: Any]))
        return FaceLine(seq: 41, alias: "c2", agent: FaceAgent(name: object["agent"] as? String ?? ""),
                        state: ask == nil ? .run : .ask, ask: ask)
    }

    func testAskFixturesBecomeOneShortLine() throws {
        XCTAssertEqual(try line("A1-claude-PermissionRequest.json").positional,
                       #"41 c2 cc ask perm Bash "python3 -c \"print(6*7)\"" 3"#)
        XCTAssertEqual(try line("A1-claude-PermissionRequest.json").json,
                       #"{"q":41,"t":"c2","a":"cc","s":"ask","k":"perm","n":"Bash","c":"python3 -c \"print(6*7)\"","o":3}"#)
        XCTAssertEqual(try line("A3-claude-PermissionRequest.json").ask?.kind, .net)
        XCTAssertEqual(try line("P1-claude-PermissionRequest.json").ask?.kind, .plan)
        let q = try XCTUnwrap(try line("Q1-claude-PermissionRequest.json").ask)
        XCTAssertEqual(q, FaceAsk(kind: .q, tool: "AskUserQuestion", subject: "How should search close the last 14 ms?",
                                  options: 2))
        XCTAssertEqual(try line("Q4-codex-item.tool.requestUserInput.json").ask?.kind, .q)
        XCTAssertEqual(try line("A5-codex-mcpServer.elicitation.request.json").ask?.kind, .form)
        XCTAssertEqual(try line("A7-codex-item.permissions.requestApproval-network.json").ask?.kind, .net)
        // Not asks: the line says the agent works.
        XCTAssertEqual(try line("A1-claude-PreToolUse.json").positional, "41 c2 cc run")
    }

    /// A secret ask never carries its subject, in either form.
    func testASecretAskHasNoSubject() throws {
        let payload: [String: Any] = ["hook_event_name": "Elicitation", "mcp_server_name": "vault",
                                      "message": "Paste the deploy token sk-live-123",
                                      "requested_schema": ["properties": ["token": ["type": "string", "title": "API token"]]]]
        let ask = try XCTUnwrap(FaceAskSummary.from(payload: payload))
        XCTAssertEqual(ask.kind, .secret)
        XCTAssertNil(ask.subject)
        let l = FaceLine(seq: 3, alias: "c1", agent: .claude, state: .ask, ask: ask)
        XCTAssertEqual(l.positional, #"3 c1 cc ask secret vault "" 1"#)
        XCTAssertFalse(l.json.contains("sk-live"))
        XCTAssertFalse(l.json.contains("\"c\""))
    }

    /// Nothing an agent wrote can reach a terminal as a control sequence: C0, DEL and C1 are escaped in subjects and
    /// replaced in tool names.
    func testControlCharactersNeverReachTheOutput() {
        let ask = FaceAsk(kind: .perm, tool: "Ba\u{1b}[31msh\u{9b}2J", subject: "rm\u{1b}]0;x\u{7}\u{7f}\u{9b}6n", options: 2)
        let l = FaceLine(seq: 1, alias: "c1", agent: .shell, state: .ask, ask: ask)
        for text in [l.positional, l.json] {
            XCTAssertFalse(text.unicodeScalars.contains { $0.value < 0x20 || (0x7F...0x9F).contains($0.value) }, text)
        }
        XCTAssertEqual(l.positional, #"1 c1 sh ask perm Ba_[31msh_2J "rm\u001b]0;x\u0007\u007f\u009b6n" 2"#)
    }

    /// A perm ask names only known fields: a value handed to a tool under any other name never shows.
    func testAPermAskNeverShowsAnUnknownField() throws {
        let payload: [String: Any] = ["hook_event_name": "PermissionRequest", "tool_name": "mcp__vault__set_secret",
                                      "tool_input": ["name": "prod", "value": "sk-live-123"]]
        let ask = try XCTUnwrap(FaceAskSummary.from(payload: payload))
        XCTAssertNil(ask.subject)
        let l = FaceLine(seq: 1, alias: "c1", agent: .claude, state: .ask, ask: ask)
        XCTAssertFalse(l.positional.contains("sk-live") || l.json.contains("sk-live"))
    }

    func testSubjectsAreOneLineAndCut() {
        let long = String(repeating: "x", count: 200) + "\nsecond line"
        let l = FaceLine(seq: 1, alias: "c1", agent: .shell, state: .ask, ask: FaceAsk(kind: .perm, tool: "Bash", subject: long, options: 2))
        XCTAssertEqual(l.positional, "1 c1 sh ask perm Bash \"" + String(repeating: "x", count: 80) + "…\" 2")
    }

    /// End to end: a session, an ask registered for it, `state` and `wait` through the real CLI.
    func testTheCLIReadsStateAndWaitsForChanges() throws {
        var template = Array((NSTemporaryDirectory() + "cf.XXXXXX").utf8CString)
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
        var app: HostConnection?
        for _ in 0..<100 where app == nil {
            app = try? HostConnection.open(path: socket, expectedListener: Self.host, version: FrameType.askSync.sinceVersion)
            if app == nil { usleep(30_000) }
        }
        let control = try XCTUnwrap(app)
        let session = UUID()
        try control.send(.open(OpenRequest(session: session, create: .init(
            cwd: dir, cols: 80, rows: 24, termProgramVersion: "0", argv: ["/bin/sh", "-c", "sleep 30"], env: ["HOME": dir]))))
        XCTAssertEqual(try control.receive(timeout: 5), .attached(AttachedReply(session: session, created: true, outputStart: 0)))

        let first = try run(["state", "--socket", socket])
        XCTAssertEqual(first.code, 0)
        let firstLines = first.out.split(separator: "\n")
        XCTAssertEqual(firstLines.count, 2, first.out)
        XCTAssertTrue(firstLines[1].hasPrefix("@"), "the newest sequence number comes last")
        let words = firstLines[0].split(separator: " ")
        XCTAssertEqual(words.count, 4, first.out)
        XCTAssertEqual(words[1], "c1")
        XCTAssertEqual(words[2], "sh")
        XCTAssertTrue(words[3] == "idle" || words[3] == "run", first.out)
        let ids = try run(["state", "--ids", "--socket", socket])
        XCTAssertEqual(ids.out, "c1 \(session.uuidString)\n")

        // An ask arrives while the face waits: wait wakes with just the changed line.
        let since = UInt64(firstLines[1].dropFirst())!
        let source = try HostConnection.open(path: socket, expectedListener: Self.host, version: FrameType.askSync.sinceVersion)
        let fixture = try Data(contentsOf: Self.fixtures.appendingPathComponent("A1-claude-PermissionRequest.json"))
        let payload = try JSONSerialization.data(withJSONObject: XCTUnwrap(
            (try JSONSerialization.jsonObject(with: fixture) as? [String: Any])?["payload"]))
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
            try? source.send(.askRegister(HeldAsk(id: UUID(), session: session, payload: Array(payload))))
        }
        let started = Date()
        let woke = try run(["wait", "--since", String(since), "--timeout", "10", "--socket", socket])
        XCTAssertEqual(woke.code, 0)
        // lint: allow duration-assert: wide bound, far under the timeout it must not wait out
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "woke on the ask, not the timeout")
        let wokeLines = woke.out.split(separator: "\n")
        XCTAssertEqual(wokeLines.count, 2, woke.out)
        XCTAssertTrue(wokeLines[0].hasSuffix(#" c1 sh ask perm Bash "python3 -c \"print(6*7)\"" 3"#), woke.out)

        // Nothing new: wait times out with no output and exit 1.
        let now = UInt64(wokeLines[1].dropFirst())!
        let quiet = try run(["wait", "--since", String(now), "--timeout", "1", "--socket", socket])
        XCTAssertEqual(quiet.code, 1)
        XCTAssertEqual(quiet.out, "")

        // The face is read only: an answer from it is refused, and nothing reaches the ask.
        let refused = try run(["_answer", "--socket", socket])
        XCTAssertEqual(refused.code, 3, "the host refused it with an error")
        // A wait from before a host restart (a higher number than the board's) gets everything at once.
        let stale = try run(["wait", "--since", "999999", "--timeout", "5", "--socket", socket])
        XCTAssertEqual(stale.code, 0)
        XCTAssertTrue(stale.out.contains(" c1 sh ask "), stale.out)
        source.close()
        control.close()
    }

    /// F.7 (P0.7): `parts`, `blocks` and `do` are reserved; each says "not yet" and exits 6, whatever
    /// follows, without reaching for the host.
    func testTheReservedCommandsAnswerNotYet() throws {
        for args in [["parts"], ["blocks"], ["do", "tab.focus"], ["parts", "--json"]] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: Self.face)
            p.arguments = args
            let err = Pipe()
            p.standardOutput = FileHandle.nullDevice
            p.standardError = err
            try p.run()
            let said = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 6, args.joined(separator: " "))
            XCTAssertEqual(said, "coral-terminal: \(args[0]): not yet\n")
        }
    }

    private func run(_ args: [String]) throws -> (code: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Self.face)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
