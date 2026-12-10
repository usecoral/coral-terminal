import CoralHistory
import CoralKit
import XCTest

/// K8 · a session's usage and head, from fixture lines only: no real transcript is read.
final class SessionUsageTests: XCTestCase {
    private func parse(_ l: [String]) -> [JSONValue] { Transcript.lines(Data(l.joined(separator: "\n").utf8)) }

    private func claudeReply(id: String, input: Int, output: Int, read: Int = 0, write: Int = 0, model: String = "claude-opus-4-8",
                             sidechain: Bool = false) -> String {
        #"{"type":"assistant","isSidechain":\#(sidechain),"timestamp":"2026-11-15T10:00:00.000Z","message":{"id":"\#(id)","model":"\#(model)","content":[{"type":"text","text":"ok"}],"usage":{"input_tokens":\#(input),"output_tokens":\#(output),"cache_read_input_tokens":\#(read),"cache_creation_input_tokens":\#(write)}}}"#
    }

    private let prompt = #"{"type":"user","cwd":"/Users/t/code/app","sessionId":"s1","timestamp":"2026-11-15T09:59:00.000Z","message":{"role":"user","content":"fix it"}}"#

    func testClaudeCountsEachMessageOnceAndSkipsSubagents() throws {
        let usage = try XCTUnwrap(SessionUsageReader.read(lines: parse([
            prompt,
            claudeReply(id: "m1", input: 10, output: 5, read: 100, write: 20),
            // The same message's second content line repeats its usage: counted once.
            claudeReply(id: "m1", input: 10, output: 7, read: 100, write: 20),
            claudeReply(id: "sub", input: 1_000, output: 1_000, sidechain: true),
            claudeReply(id: "m2", input: 3, output: 2, read: 130),
        ])))
        XCTAssertEqual(usage.turns, 1)
        XCTAssertEqual(usage.input, 13)
        XCTAssertEqual(usage.output, 9)
        XCTAssertEqual(usage.cacheRead, 230)
        XCTAssertEqual(usage.cacheWrite, 20)
        XCTAssertEqual(usage.model, "claude-opus-4-8")
        XCTAssertEqual(usage.contextTokens, 135)
        XCTAssertNotNil(usage.costUSD)
        XCTAssertFalse(usage.cut)
    }

    func testAnUnpricedModelLeavesTheCostUnknown() throws {
        let usage = try XCTUnwrap(SessionUsageReader.read(lines: parse([prompt, claudeReply(id: "m1", input: 1, output: 1, model: "someone-else")])))
        XCTAssertNil(usage.costUSD)
    }

    func testCodexTakesTheNewestRunningTotals() throws {
        let lines = parse([
            #"{"timestamp":"2026-11-15T10:00:00.000Z","type":"session_meta","payload":{"id":"c1","cwd":"/Users/t/code/app"}}"#,
            #"{"type":"turn_context","payload":{"model":"gpt-5-codex"}}"#,
            #"{"type":"event_msg","payload":{"type":"user_message","message":"hi"}}"#,
            #"{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":50,"cached_input_tokens":20,"output_tokens":5},"last_token_usage":{"total_tokens":55},"model_context_window":272000}}}"#,
            #"{"type":"event_msg","payload":{"type":"user_message","message":"again"}}"#,
            #"{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":90,"cached_input_tokens":40,"output_tokens":9},"last_token_usage":{"total_tokens":60,"reasoning_output_tokens":4},"model_context_window":272000}}}"#,
        ])
        let usage = try XCTUnwrap(SessionUsageReader.read(lines: lines))
        XCTAssertEqual(usage.turns, 2)
        XCTAssertEqual(usage.input, 50)
        XCTAssertEqual(usage.cacheRead, 40)
        XCTAssertEqual(usage.output, 9)
        XCTAssertEqual(usage.contextTokens, 56)
        XCTAssertEqual(usage.contextWindow, 272_000)
        XCTAssertEqual(usage.model, "gpt-5-codex")
        XCTAssertNil(usage.costUSD)
    }

    func testNothingKnownIsNil() {
        XCTAssertNil(SessionUsageReader.read(lines: parse([#"{"type":"summary","summary":"x"}"#])))
    }

    func testTheHeadNamesTheFolderAndTheStart() throws {
        let claude = try XCTUnwrap(SessionHead.read(lines: parse([#"{"type":"summary"}"#, prompt])))
        XCTAssertEqual(claude.cwd, "/Users/t/code/app")
        XCTAssertEqual(claude.id, "s1")
        XCTAssertFalse(claude.isCodex)
        XCTAssertNotNil(claude.startedAt)
        let codex = try XCTUnwrap(SessionHead.read(lines: parse([
            #"{"timestamp":"2026-11-15T10:00:00.000Z","type":"session_meta","payload":{"id":"c1","cwd":"/Users/t/code/app"}}"#,
        ])))
        XCTAssertEqual(codex.cwd, "/Users/t/code/app")
        XCTAssertEqual(codex.id, "c1")
        XCTAssertTrue(codex.isCodex)
    }

    func testAReadPastTheStartSaysItIsCut() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SessionUsage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("s.jsonl")
        let lines = [prompt] + (1...40).map { claudeReply(id: "m\($0)", input: 1, output: 1) }
        try lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        let whole = try XCTUnwrap(SessionUsageReader.read(transcriptAt: file.path))
        XCTAssertEqual(whole.output, 40)
        XCTAssertFalse(whole.cut)
        let end = try XCTUnwrap(SessionUsageReader.read(transcriptAt: file.path, maxBytes: 2_000))
        XCTAssertTrue(end.cut)
        XCTAssertLessThan(end.output, 40)
    }

    // MARK: The review round

    func testTheNewestReplyByLineGivesTheContextAndModelWhateverItsId() throws {
        let noID = #"{"type":"assistant","timestamp":"2026-11-15T10:00:00.000Z","message":{"model":"claude-sonnet-4-5","content":[],"usage":{"input_tokens":1,"output_tokens":1}}}"#
        let usage = try XCTUnwrap(SessionUsageReader.read(lines: parse([prompt, noID, claudeReply(id: "m1", input: 7, output: 3)])))
        XCTAssertEqual(usage.model, "claude-opus-4-8")
        XCTAssertEqual(usage.contextTokens, 10)
        let last = try XCTUnwrap(SessionUsageReader.read(lines: parse([prompt, claudeReply(id: "m1", input: 7, output: 3), noID])))
        XCTAssertEqual(last.model, "claude-sonnet-4-5", "a reply with no id written last is the newest")
        XCTAssertEqual(last.contextTokens, 2)
    }

    func testAFirstLineLargerThanTheFirstReadStillNamesTheFolder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SessionHead-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("s.jsonl")
        let big = String(repeating: "A", count: 600 * 1024)
        let line = #"{"type":"user","cwd":"/Users/t/code/app","sessionId":"s1","timestamp":"2026-11-15T09:59:00.000Z","message":{"role":"user","content":"\#(big)"}}"#
        try (line + "\n").write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(SessionHead.read(file.path)?.cwd, "/Users/t/code/app")
    }

    func testCopilotsLogNamesItsFolder() {
        let head = SessionHead.read(lines: parse([#"{"type":"session.start","timestamp":"2026-11-15T09:59:00.000Z","data":{"context":{"cwd":"/Users/t/code/app"}}}"#]))
        XCTAssertEqual(head?.cwd, "/Users/t/code/app")
    }

    func testShellModeIsNeverAPromptAndItsCommandIsAStep() {
        let lines = parse([
            #"{"type":"user","timestamp":"2026-11-15T10:00:00.000Z","message":{"role":"user","content":"<bash-input>cat .env</bash-input>"}}"#,
            #"{"type":"user","timestamp":"2026-11-15T10:00:01.000Z","message":{"role":"user","content":"<bash-stdout>API_KEY=PLANTED</bash-stdout><bash-stderr></bash-stderr>"}}"#,
            #"{"type":"user","timestamp":"2026-11-15T10:00:02.000Z","message":{"role":"user","content":[{"type":"text","text":"<bash-stderr>oops</bash-stderr>"}]}}"#,
        ])
        let entries = ConversationReader.entries(lines: lines)
        XCTAssertFalse(entries.contains { $0.kind == .prompt })
        XCTAssertEqual(entries.flatMap(\.steps).map(\.text), ["cat .env"])
        XCTAssertFalse(String(describing: entries).contains("PLANTED"))
        XCTAssertNil(SessionStory.story(head: nil, tail: lines).about.flatMap { $0.contains("bash") ? $0 : nil })
    }
}
