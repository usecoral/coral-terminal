import CoralHistory
import CoralKit
import XCTest

/// Claude Code saves some of its progress updates as `thinking` blocks marked `thinkingDisplay: "updates"`.
final class ProgressUpdateTests: XCTestCase {
    let lines: [JSONValue] = {
        func assistant(_ id: String, _ block: String, _ extra: String = "") -> String {
            #"{"type":"assistant",\#(extra)"timestamp":"2026-12-24T06:00:10.000Z","message":{"id":"\#(id)","model":"claude-opus-5-6","content":[\#(block)]}}"#
        }
        let updates = #""thinkingDisplay":"updates","#
        func bash(_ s: String) -> String { #"{"type":"tool_use","id":"t","name":"Bash","input":{"command":"\#(s)"}}"# }
        return Transcript.lines(Data([
            #"{"type":"user","timestamp":"2026-12-24T06:00:00.000Z","message":{"role":"user","content":"Why is it slow?"}}"#,
            assistant("m1", #"{"type":"thinking","thinking":"","signature":"s"}"#, updates),
            assistant("m1", bash("one")),
            assistant("m2", #"{"type":"thinking","thinking":"Four causes are confirmed.\n\n","signature":"s"}"#, updates),
            assistant("m2", bash("two")),
            assistant("m3", #"{"type":"thinking","thinking":"private","signature":"s"}"#),
            assistant("m3", bash("three")),
            assistant("m4", #"{"type":"text","text":"Fixed."}"#),
        ].joined(separator: "\n").utf8))
    }()

    func testChatShowsUpdatesBetweenSteps() {
        let entries = ConversationReader.entries(lines: lines)
        XCTAssertEqual(entries.map(\.kind), [.prompt, .steps, .reply, .steps, .reply, .turnEnd])
        XCTAssertEqual(entries.filter { $0.kind == .reply }.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) },
                       ["Four causes are confirmed.", "Fixed."])
        XCTAssertEqual(entries.filter { $0.kind == .steps }.map(\.steps.count), [1, 2])
    }

    func testPeekAndBriefShowUpdates() {
        XCTAssertEqual(TranscriptTail.lines(from: lines, limit: 10).filter { $0.kind == .text }.map(\.text),
                       ["Four causes are confirmed.", "Fixed."])
        let said = BriefInput.condense(lines).lines.filter { if case .claude = $0 { true } else { false } }
        XCTAssertEqual(said, [.claude("Four causes are confirmed."), .claude("Fixed.")])
    }
}
