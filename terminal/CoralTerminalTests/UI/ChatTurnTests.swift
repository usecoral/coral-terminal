import CoralHistory
import XCTest
@testable import CoralTerminal

/// T0.12: with no hook to say so, an agent's own file says whether its newest turn ended (`ChatSession.turnEnded`).
final class ChatTurnTests: XCTestCase {
    private func ended(_ jsonl: String) -> Bool? {
        ChatSession.turnEnded(Transcript.lines(Data(jsonl.utf8)))
    }

    func testClaudeCodeTurns() {
        let prompt = #"{"type":"user","message":{"role":"user","content":"hi"}}"#
        let toolUse = #"{"type":"assistant","message":{"stop_reason":"tool_use","content":[]}}"#
        let toolResult = #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result"}]}}"#
        let answer = #"{"type":"assistant","message":{"stop_reason":"end_turn","content":[]}}"#
        let meta = #"{"type":"user","isMeta":true,"message":{"content":"<command>"}}"#
        let snapshot = #"{"type":"file-history-snapshot"}"#
        XCTAssertEqual(ended(prompt), false, "a prompt starts a turn")
        XCTAssertEqual(ended([prompt, toolUse].joined(separator: "\n")), false)
        XCTAssertEqual(ended([prompt, toolUse, toolResult].joined(separator: "\n")), false)
        XCTAssertEqual(ended([prompt, toolUse, toolResult, answer].joined(separator: "\n")), true)
        XCTAssertEqual(ended([prompt, answer, meta, snapshot].joined(separator: "\n")), true, "meta lines don't count")
        let model = #"{"type":"user","message":{"role":"user","content":"<command-name>/model</command-name>"}}"#
        let said = #"{"type":"user","message":{"role":"user","content":"<local-command-stdout>Set model to Opus 5.6</local-command-stdout>"}}"#
        XCTAssertEqual(ended([prompt, answer, model, said].joined(separator: "\n")), true, "/model runs no turn")
        XCTAssertEqual(ended([answer, prompt].joined(separator: "\n")), false, "the next prompt starts the next turn")
        XCTAssertEqual(ended(#"{"type":"user","toolEndsTurn":true}"#), true)
        XCTAssertNil(ended(snapshot), "nothing decides")
        let interrupted = #"{"type":"user","message":{"content":[{"type":"text","text":"[Request interrupted by user]"}]}}"#
        let interruptedTool = #"{"type":"user","message":{"content":[{"type":"tool_result","content":"[Request interrupted by user for tool use]"}]}}"#
        XCTAssertEqual(ended([prompt, toolUse, interrupted].joined(separator: "\n")), true, "Esc ends the turn")
        XCTAssertEqual(ended([prompt, toolUse, interruptedTool].joined(separator: "\n")), true)
    }

    func testCodexTurns() {
        let started = #"{"type":"event_msg","payload":{"type":"task_started"}}"#
        let item = #"{"type":"event_msg","payload":{"type":"item_completed"}}"#
        let complete = #"{"type":"event_msg","payload":{"type":"task_complete"}}"#
        let tokens = #"{"type":"event_msg","payload":{"type":"token_count"}}"#
        let aborted = #"{"type":"event_msg","payload":{"type":"turn_aborted"}}"#
        XCTAssertEqual(ended([started, item].joined(separator: "\n")), false)
        XCTAssertEqual(ended([started, item, complete, tokens].joined(separator: "\n")), true)
        XCTAssertEqual(ended([complete, started].joined(separator: "\n")), false)
        XCTAssertEqual(ended([started, aborted].joined(separator: "\n")), true)
    }
}
