@testable import CoralTerminal
import CoralKit
import XCTest

/// R.2: the inspector's This turn, from the transcript after the last prompt.
final class ThisTurnTests: XCTestCase {
    typealias E = ConversationEntry
    typealias Row = TabInspector.Row
    private let asked = Date(timeIntervalSince1970: 1_000_000)
    private let clock: (Date) -> String = { _ in "9:12" }

    private func turn(_ tail: [E]) -> [E] {
        [E(id: "p0", kind: .prompt, at: asked.addingTimeInterval(-600), text: "earlier"),
         E(id: "s0", kind: .steps, steps: [.init(kind: .read, text: "old.ts")]),
         E(id: "e0", kind: .turnEnd, duration: 30),
         E(id: "p1", kind: .prompt, at: asked, text: "Get p95 under 200 ms")] + tail
    }

    func testNothingBeforeAnyTurn() {
        XCTAssertEqual(ThisTurn.rows([], working: false, clock: clock), [])
        XCTAssertEqual(ThisTurn.rows([E(id: "r", kind: .reply, text: "hi")], working: false, clock: clock), [])
    }

    func testCountsOnlyTheLastTurn() {
        let rows = ThisTurn.rows(turn([
            E(id: "s1", kind: .steps, steps: [.init(kind: .read, text: "query.ts"), .init(kind: .read, text: "query.ts"),
                                             .init(kind: .read, text: "bench.ts"), .init(kind: .command, text: "npm test")]),
            E(id: "r1", kind: .reply, text: "Looking"),
            E(id: "s2", kind: .steps, steps: [.init(kind: .edit, text: "query.ts", added: 3, removed: 1),
                                             .init(kind: .edit, text: "query.ts"), .init(kind: .search, text: "p95")]),
            E(id: "e1", kind: .turnEnd, duration: 134),
        ]), working: false, clock: clock)
        XCTAssertEqual(rows, [Row(label: "Asked", value: "9:12"), Row(label: "Read", value: "2 files"),
                              Row(label: "Edited", value: "1 file"), Row(label: "Ran", value: "1 command"),
                              Row(label: "Searched", value: "1 time"), Row(label: "Took", value: "2m 14s")])
    }

    func testWorkingCountsUpFromThePrompt() {
        let rows = ThisTurn.rows(turn([E(id: "s1", kind: .steps, steps: [.init(kind: .web, text: "docs")])]),
                                 working: true, now: asked.addingTimeInterval(240), clock: clock)
        XCTAssertEqual(rows, [Row(label: "Asked", value: "9:12"), Row(label: "Web", value: "1 lookup"),
                              Row(label: "Working", value: "4m")])
        XCTAssertFalse(ThisTurn.rows(turn([]), working: false, clock: clock).contains { $0.label == "Working" },
                       "an idle turn with no end shows no running time")
    }

    func testAMessageSentMidTurnDoesNotSplitIt() {
        let rows = ThisTurn.rows(turn([
            E(id: "s1", kind: .steps, steps: [.init(kind: .read, text: "a.ts"), .init(kind: .read, text: "b.ts")]),
            E(id: "q", kind: .prompt, at: asked.addingTimeInterval(120), text: "also check c.ts"),
            E(id: "s2", kind: .steps, steps: [.init(kind: .read, text: "c.ts")]),
        ]), working: true, now: asked.addingTimeInterval(300), clock: clock)
        XCTAssertEqual(rows, [Row(label: "Asked", value: "9:12"), Row(label: "Read", value: "3 files"),
                              Row(label: "Working", value: "5m")])
    }

    func testAFinishedTurnStaysUntilTheNextStarts() {
        let done = turn([E(id: "s1", kind: .steps, steps: [.init(kind: .command, text: "make")]),
                         E(id: "e1", kind: .turnEnd, at: asked.addingTimeInterval(60))])
        XCTAssertEqual(ThisTurn.rows(done, working: false, clock: clock),
                       [Row(label: "Asked", value: "9:12"), Row(label: "Ran", value: "1 command"),
                        Row(label: "Done", value: "9:12")], "an end with no duration says when it finished")
    }

    func testATurnCutByThePageSaysItMayBeMore() {
        let page = [E(id: "s1", kind: .steps, at: asked, steps: [.init(kind: .read, text: "a.ts")]),
                    E(id: "q", kind: .prompt, at: asked.addingTimeInterval(60), text: "mid-turn note"),
                    E(id: "s2", kind: .steps, steps: [.init(kind: .edit, text: "a.ts")])]
        XCTAssertEqual(ThisTurn.rows(page, working: true, partial: true, now: asked.addingTimeInterval(600), clock: clock),
                       [Row(label: "Read", value: "1+ files"), Row(label: "Edited", value: "1+ files"),
                        Row(label: "Working", value: "over 10m")])
    }

    func testRunningTimeMovesByTheMinute() {
        XCTAssertEqual(ThisTurn.minutes(42), "under 1m")
        XCTAssertEqual(ThisTurn.minutes(134), "2m")
        XCTAssertEqual(ThisTurn.minutes(3800), "1h 3m")
    }

    func testAFailureSaysSo() {
        let rows = ThisTurn.rows(turn([E(id: "f", kind: .failure, text: "API error")]), working: false, clock: clock)
        XCTAssertEqual(rows.last, Row(label: "Stopped", value: "on an error"))
        let next = turn([E(id: "f", kind: .failure, text: "API error"),
                         E(id: "p2", kind: .prompt, at: asked.addingTimeInterval(60), text: "try again")])
        XCTAssertEqual(ThisTurn.rows(next, working: true, now: asked.addingTimeInterval(90), clock: clock).last,
                       Row(label: "Working", value: "under 1m"), "a prompt after a failure starts a new turn")
    }
}

/// R.2: the inspector's Context: tokens from the newest usage in the transcript, the share only from the agent.
final class ContextUseTests: XCTestCase {
    typealias Reading = ContextUse.Reading

    func testClaudeGivesTokensButNoGuessedShare() {
        let lines = [
            #"{"type":"assistant","message":{"model":"claude-opus-5-5","usage":{"input_tokens":5,"cache_read_input_tokens":100000}}}"#,
            #"{"type":"user","message":{"content":"hi"}}"#,
            #"{"type":"assistant","message":{"model":"claude-opus-5-5","usage":{"input_tokens":2,"cache_creation_input_tokens":98,"cache_read_input_tokens":249900,"output_tokens":800}}}"#,
            #"{"type":"assistant","message":{"model":"<synthetic>","usage":{"input_tokens":0}}}"#,
        ]
        XCTAssertEqual(ContextUse.reading(lines: lines, kind: .claudeCode), Reading(tokens: 250_800, used: nil),
                       "Claude compacts at a point its file doesn't name: no share of the model's 1M")
        let sidechain = lines + [#"{"type":"assistant","isSidechain":true,"message":{"model":"claude-opus-5-5","usage":{"input_tokens":4000}}}"#]
        XCTAssertEqual(ContextUse.reading(lines: sidechain, kind: .claudeCode)?.tokens, 250_800,
                       "a subagent's reply isn't the session's")
    }

    func testCodexUsesItsOwnWindow() {
        let lines = [
            #"{"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"total_tokens":100000,"reasoning_output_tokens":5000},"model_context_window":475000}}}"#,
            #"{"type":"event_msg","payload":{"type":"agent_message","message":"done"}}"#,
        ]
        XCTAssertEqual(ContextUse.reading(lines: lines, kind: .codex), Reading(tokens: 95_000, used: 0.2))
        XCTAssertNil(ContextUse.reading(lines: [#"{"type":"event_msg","payload":{"type":"token_count","info":null}}"#],
                                        kind: .codex))
    }

    /// Claude Code 2.1.326's prompt area as it draws it near compaction (the screenshot of 2026-12-04).
    private func screen(readout: String, above: String = "✻ Slithering… (25s · ↓ 2.1k tokens)") -> String {
        let line = String(repeating: "─", count: 60)
        return """
        ● I'll make sure docs/HANDOFF.md is current.

        \(above)
                                                   \(readout)
        \(line)
        ❯ \u{20}
        \(line)
          ⏵⏵ auto mode on (shift+tab to cycle) · esc to interrupt
        """
    }

    private func used(_ screen: String) -> Double? {
        if case .box(let used) = ContextUse.claudeScreen(screen) { return used }
        return nil
    }

    func testClaudesOwnLineGivesTheShare() throws {
        XCTAssertEqual(try XCTUnwrap(used(screen(readout: "2% until auto-compact"))), 0.98, accuracy: 1e-9)
        XCTAssertEqual(used(screen(readout: "auto-compact is next")), 1)
        XCTAssertEqual(try XCTUnwrap(used(screen(readout: "87% context used"))), 0.87, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(used(screen(readout: "Context low (4% remaining) · /compact to free up space"))),
                       0.96, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(used(screen(readout: "12% until auto-compact · Update available"))), 0.88, accuracy: 1e-9)
        // Right-aligned after a hint on the same row, over the box or under it.
        XCTAssertEqual(try XCTUnwrap(used(screen(readout: "? for shortcuts                    12% until auto-compact"))),
                       0.88, accuracy: 1e-9)
        let line = String(repeating: "─", count: 40)
        let footer = "\(line)\n❯ hi\n\(line)\n  ⏵⏵ accept edits on (shift+tab to cycle)          5% until auto-compact"
        XCTAssertEqual(try XCTUnwrap(used(footer)), 0.95, accuracy: 1e-9)
    }

    func testTheSameWordsElsewhereDontCount() {
        XCTAssertEqual(ContextUse.claudeScreen(screen(readout: "")), .box(used: nil), "the box with no line: no share")
        // Said in the conversation, right over the box or higher up.
        XCTAssertEqual(ContextUse.claudeScreen(screen(readout: "", above: "● It says 2% until auto-compact")), .box(used: nil))
        XCTAssertEqual(ContextUse.claudeScreen("2% until auto-compact\n\nmore\nlines\nand\nmore\n" + screen(readout: "")),
                       .box(used: nil))
        // Typed into the prompt box.
        let line = String(repeating: "─", count: 40)
        XCTAssertEqual(ContextUse.claudeScreen("\(line)\n❯ why 2% until auto-compact\n\(line)"), .box(used: nil))
        XCTAssertEqual(ContextUse.claudeScreen("2% until auto-compact"), .noBox, "no prompt box: not Claude's own line")
        XCTAssertNil(ContextUse.claudeReadout("102% until auto-compact"))
    }

    func testATallDraftStillFindsTheLine() throws {
        let line = String(repeating: "─", count: 40)
        let draft = (1...15).map { "  line \($0) of a long draft" }.joined(separator: "\n")
        let text = "● done\n                    3% until auto-compact\n\(line)\n❯ start\n\(draft)\n\(line)\n  ? for shortcuts"
        XCTAssertEqual(try XCTUnwrap(used(text)), 0.97, accuracy: 1e-9)
    }

    func testClaudesShareIsHeldOnlyWhileItsBoxIsHidden() {
        let a = URL(fileURLWithPath: "/tmp/a.jsonl"), b = URL(fileURLWithPath: "/tmp/b.jsonl")
        var share = ContextUse.ClaudeShare()
        XCTAssertNil(share.next(file: a, tokens: 300_000, screen: .box(used: nil)), "no line yet: tokens only")
        XCTAssertEqual(share.next(file: a, tokens: 371_000, screen: .box(used: 0.98)), 0.98)
        XCTAssertEqual(share.next(file: a, tokens: 372_000, screen: .noBox), 0.98, "an ask over the box keeps it")
        XCTAssertEqual(share.next(file: a, tokens: 372_000, screen: nil), 0.98, "no terminal to read keeps it")
        XCTAssertNil(share.next(file: a, tokens: 372_000, screen: .box(used: nil)),
                     "the box back without the line (after /compact, before the file shows it): dropped")
        _ = share.next(file: a, tokens: 371_000, screen: .box(used: 0.98))
        XCTAssertNil(share.next(file: a, tokens: 40_000, screen: .noBox), "the file's tokens shrank: dropped")
        _ = share.next(file: a, tokens: 371_000, screen: .box(used: 0.98))
        XCTAssertNil(share.next(file: b, tokens: 371_000, screen: .noBox), "another session file (/clear): dropped")
    }

    func testTokenCounts() {
        XCTAssertEqual(ThisTurn.tokens(840), "840")
        XCTAssertEqual(ThisTurn.tokens(12_400), "12.4k")
        XCTAssertEqual(ThisTurn.tokens(38_000), "38k")
        XCTAssertEqual(ThisTurn.tokens(1_250_000), "1.3M")
        XCTAssertEqual(ThisTurn.tokens(999_960), "1M")
    }
}
