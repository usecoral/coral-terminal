@testable import CoralHistory
import CoralKit
import XCTest

/// pi's session lines as pi 1.10 writes them (2026-12-15, a real session against a local test model; the system
/// prompt shortened).
final class PiTranscriptTests: XCTestCase {
    func parse(_ l: [String]) -> [JSONValue] { Transcript.lines(Data(l.joined(separator: "\n").utf8)) }

    let header = #"{"type":"session","version":3,"id":"0193a2b4-c0de-7000-8000-000000000001","timestamp":"2026-12-15T09:50:08.056Z","cwd":"/tmp/proj"}"#
    let model = #"{"type":"model_change","id":"33f7d6ac","parentId":null,"timestamp":"2026-12-15T09:50:08.086Z","provider":"fake","modelId":"fake"}"#
    let system = #"{"type":"message","id":"393affaf","parentId":"33f7d6ac","timestamp":"2026-12-15T09:50:08.090Z","message":{"role":"system","content":"","sections":{"preamble":"You are a coding assistant running inside pi."},"timestamp":1797328208089}}"#
    let prompt = #"{"type":"message","id":"f3d5164b","parentId":"393affaf","timestamp":"2026-12-15T09:50:08.090Z","message":{"role":"user","content":[{"type":"text","text":"what is in this folder?"}],"timestamp":1797328208089}}"#
    let call = #"{"type":"message","id":"39bfc99a","parentId":"f3d5164b","timestamp":"2026-12-15T09:50:08.117Z","message":{"role":"assistant","content":[{"type":"text","text":"Let me look."},{"type":"toolCall","id":"call_1","name":"bash","arguments":{"command":"ls -la"}}],"api":"openai-completions","provider":"fake","model":"fake","usage":{"input":120,"output":30,"cacheRead":0,"cacheWrite":0,"reasoning":0,"totalTokens":150,"cost":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0,"total":0.0025,"totalFromProvider":false}},"stopReason":"toolUse","timestamp":1797328208098}}"#
    let result = #"{"type":"message","id":"cb6b2bf6","parentId":"39bfc99a","timestamp":"2026-12-15T09:50:08.126Z","message":{"role":"toolResult","toolCallId":"call_1","toolName":"bash","content":[{"type":"text","text":"notes.txt"}],"isError":false,"timestamp":1797328208126}}"#
    let reply = #"{"type":"message","id":"a8119bef","parentId":"cb6b2bf6","timestamp":"2026-12-15T09:50:08.131Z","message":{"role":"assistant","content":[{"type":"text","text":"The folder is empty apart from notes.txt."}],"api":"openai-completions","provider":"fake","model":"fake","usage":{"input":120,"output":30,"cacheRead":0,"cacheWrite":0,"totalTokens":150,"cost":{"total":0.0025}},"stopReason":"stop","timestamp":1797328208127}}"#

    func testItsLinesAreKnownAndNoOtherAgentsAre() {
        XCTAssertTrue(PiTranscript.matches(parse([header])))
        XCTAssertTrue(PiTranscript.matches(parse([prompt])))
        XCTAssertFalse(PiTranscript.matches(parse([#"{"type":"user","message":{"role":"user","content":"hi"},"uuid":"u1"}"#])),
                       "a Claude Code line")
    }

    func testTheConversationReadsAsChat() {
        let entries = ConversationReader.entries(lines: parse([header, model, system, prompt, call, result, reply]))
        let prompts = entries.filter { $0.kind == .prompt }
        XCTAssertEqual(prompts.count, 1)
        XCTAssertEqual(prompts.first?.text, "what is in this folder?")
        let all = entries.map(\.text).joined(separator: "\n")
        XCTAssertTrue(all.contains("The folder is empty apart from notes.txt."), all)
        XCTAssertFalse(all.contains("coding assistant running inside pi"), "the system prompt isn't the conversation")
        XCTAssertEqual(PiTranscript.peekLines(parse([header, prompt, call, result, reply]), limit: 4).map(\.text),
                       ["what is in this folder?", "Let me look.", "Ran ls -la", "The folder is empty apart from notes.txt."])
    }

    func testTurnEndsWhenTheAssistantStopsWithoutATool() {
        XCTAssertNil(PiTranscript.turnEnded([]))
        XCTAssertEqual(PiTranscript.turnEnded(parse([header, prompt])), false)
        XCTAssertEqual(PiTranscript.turnEnded(parse([header, prompt, call])), false)
        XCTAssertEqual(PiTranscript.turnEnded(parse([header, prompt, call, result])), false)
        XCTAssertEqual(PiTranscript.turnEnded(parse([header, prompt, call, result, reply])), true)
        let aborted = reply.replacingOccurrences(of: #""stopReason":"stop""#, with: #""stopReason":"aborted""#)
        XCTAssertEqual(PiTranscript.turnEnded(parse([header, prompt, call, result, aborted])), true)
    }

    func testTheDoneCardCountsTokensCostAndReply() {
        let summary = PiTranscript.turnSummary(parse([header, prompt, call, result, reply]))
        XCTAssertEqual(summary?.tokens, 300)
        XCTAssertEqual(summary?.costUSD ?? 0, 0.005, accuracy: 1e-9)
        XCTAssertEqual(summary?.message, "The folder is empty apart from notes.txt.")
    }

    /// /tree went back to the prompt and pi answered again: the conversation is the newest branch, not both.
    func testOnlyTheNewestBranchCounts() {
        let other = #"{"type":"message","id":"b1b1b1b1","parentId":"f3d5164b","timestamp":"2026-12-15T09:51:00.000Z","message":{"role":"assistant","content":[{"type":"text","text":"Second try."}],"usage":{"input":1,"output":1},"stopReason":"stop","timestamp":1797328260000}}"#
        let texts = PiTranscript.items(parse([header, prompt, call, result, reply, other])).compactMap { item -> String? in
            if case .reply(let t) = item.event { t } else { nil }
        }
        XCTAssertEqual(texts, ["Second try."])
        // A file's tail that starts past the branch's root keeps the older lines it has.
        XCTAssertEqual(PiTranscript.items(parse([call, result, reply])).count, 4)
    }

    /// pi's auto-retry: the failed reply, then a context edit that takes it out, then the retry. While pi waits to
    /// retry the turn isn't over, and the error never shows.
    func testARetriedErrorIsLeftOut() {
        let failed = #"{"type":"message","id":"e0e0e0e0","parentId":"cb6b2bf6","timestamp":"2026-12-15T09:50:09.000Z","message":{"role":"assistant","content":[],"errorMessage":"overloaded","usage":{"input":0,"output":0},"stopReason":"error","timestamp":1}}"#
        let edit = #"{"type":"context_edit","id":"c1c1c1c1","parentId":"e0e0e0e0","timestamp":"2026-12-15T09:50:09.100Z","targetId":"e0e0e0e0","replacement":null}"#
        let retried = reply.replacingOccurrences(of: #""parentId":"cb6b2bf6""#, with: #""parentId":"c1c1c1c1""#)
        XCTAssertEqual(PiTranscript.turnEnded(parse([header, prompt, call, result, failed, edit])), false, "waiting to retry")
        XCTAssertEqual(PiTranscript.turnEnded(parse([header, prompt, call, result, failed, edit, retried])), true)
        let entries = ConversationReader.entries(lines: parse([header, prompt, call, result, failed, edit, retried]))
        XCTAssertFalse(entries.contains { $0.kind == .failure }, "no error shown for a retried reply")
        XCTAssertEqual(entries.filter { $0.kind == .prompt }.count, 1)
    }

    func testEditsCountTheirLines() {
        let edit = #"{"type":"message","id":"e1","parentId":"f3d5164b","timestamp":"2026-12-15T09:52:00.000Z","message":{"role":"assistant","content":[{"type":"toolCall","id":"c2","name":"edit","arguments":{"path":"/tmp/proj/src/a.ts","edits":[{"oldText":"a\nb","newText":"a\nB\nc"},{"oldText":"x","newText":"y"}]}}],"stopReason":"toolUse","timestamp":1}}"#
        let summary = PiTranscript.turnSummary(parse([header, prompt, edit]))
        XCTAssertEqual(summary?.filesChanged, ["/tmp/proj/src/a.ts"])
        guard case .step(let call)? = PiTranscript.items(parse([header, prompt, edit])).last?.event,
              let d = PiTranscript.describe(call) else { return XCTFail("no step") }
        XCTAssertEqual(d.step.added, 4)
        XCTAssertEqual(d.step.removed, 3)
    }
}
