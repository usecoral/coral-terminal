@testable import CoralHistory
import CoralKit
import XCTest

/// agy's transcript lines as Antigravity CLI 1.5.26 writes them (2026-12-08).
final class AntigravityTranscriptTests: XCTestCase {
    func parse(_ l: [String]) -> [JSONValue] { Transcript.lines(Data(l.joined(separator: "\n").utf8)) }

    let prompt = #"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-08T13:37:02Z","content":"<USER_REQUEST>\nRun sleep 8. Then reply OK.\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nThe current local time is: 2026-12-08T15:37:02+02:00.\n</ADDITIONAL_METADATA>"}"#
    let call = #"{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-08T13:37:08Z","model":"gemini-4-carbon-medium","input_tokens":"18510","cache_read_tokens":"0","output_tokens":"105","tool_calls":[{"name":"run_command","args":{"CommandLine":"sleep 8 && echo done","toolSummary":"Sleep and echo done"}}]}"#
    let result = #"{"step_index":2,"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-12-08T13:37:20Z","content":"Command exited with code 0."}"#
    let reply = #"{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-08T13:37:22Z","model":"gemini-4-carbon-medium","input_tokens":"2185","cache_read_tokens":"16461","output_tokens":"9","content":"OK"}"#
    let cancelled = #"{"step_index":4,"source":"MODEL","type":"GENERIC","status":"CANCELED","created_at":"2026-12-08T13:38:02Z","content":"Stopped"}"#

    func testTokensWrittenAsStringsCount() {
        let summary = AntigravityTranscript.turnSummary(parse([prompt, call, result, reply]))
        XCTAssertEqual(summary?.tokens, 18510 + 105 + 2185 + 9)
        XCTAssertEqual(summary?.message, "OK")
    }

    func testHugeTokenStringsAreDroppedNotAdded() {
        let huge = #"{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","content":"OK","input_tokens":"9223372036854775807","output_tokens":"1"}"#
        XCTAssertNil(AntigravityTranscript.tokens(parse([huge])[0]))
    }

    func testTurnEndsOnAReplyWithNoToolsOrACancel() {
        XCTAssertNil(AntigravityTranscript.turnEnded([]))
        XCTAssertEqual(AntigravityTranscript.turnEnded(parse([prompt])), false)
        XCTAssertEqual(AntigravityTranscript.turnEnded(parse([prompt, call])), false)
        XCTAssertEqual(AntigravityTranscript.turnEnded(parse([prompt, call, result])), false)
        XCTAssertEqual(AntigravityTranscript.turnEnded(parse([prompt, call, result, reply])), true)
        XCTAssertEqual(AntigravityTranscript.turnEnded(parse([prompt, call, cancelled])), true)
        XCTAssertEqual(AntigravityTranscript.turnEnded(parse([prompt, call, result, reply, prompt])), false)
    }
}
