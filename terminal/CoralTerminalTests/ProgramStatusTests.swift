import Foundation
import XCTest

/// T3.3: the agent's own OSC 7501 reports (coral-pty-host's `ProgramStatus.swift`, compiled in on its own) and what
/// they do to a tab's state next to its hooks (`AgentStates.report`, `settle`). The real host is in
/// `AgentForegroundTests.testAnAgentsStatusReportsSetItsState`.
final class ProgramStatusTests: XCTestCase {
    private let tab = UUID()
    private var states = AgentStates()

    // MARK: Scanner

    private func scan(_ text: String, splitEvery: Int? = nil) -> [ProgramStatusScanner.Found] {
        var scanner = ProgramStatusScanner()
        let bytes = Array(text.utf8)
        var found: [ProgramStatusScanner.Found] = []
        let step = splitEvery ?? max(bytes.count, 1)
        for start in stride(from: 0, to: bytes.count, by: step) {
            bytes[start..<min(start + step, bytes.count)].withUnsafeBufferPointer { found += scanner.feed($0) }
        }
        return found
    }

    func testReportsAndQueriesAreFound() {
        let stream = "hi\u{1b}]7501;?\u{07}\u{1b}[c\u{1b}]0;title\u{07}\u{1b}]7501;state=working:app=claude-code\u{1b}\\x"
            + "\u{1b}]7501;state=done:app=codex\u{07}"
        let want: [ProgramStatusScanner.Found] = [
            .query, .report(.init(state: .working, app: "claude-code")), .report(.init(state: .done, app: "codex")),
        ]
        XCTAssertEqual(scan(stream), want)
        XCTAssertEqual(scan(stream, splitEvery: 1), want, "split anywhere, the same")
        XCTAssertEqual(scan(stream, splitEvery: 5), want)
    }

    func testTheSpecsLimitsDropAReportWhole() {
        XCTAssertEqual(scan("\u{1b}]7501;state=nope:app=codex\u{07}"), [], "an unknown state")
        XCTAssertEqual(scan("\u{1b}]7501;app=codex\u{07}"), [], "no state")
        XCTAssertEqual(scan("\u{1b}]7501;state=done:msg=AA\u{07}"), [], "a message that decodes to a control character")
        XCTAssertEqual(scan("\u{1b}]7501;state=done:msg=%%%\u{07}"), [.report(.init(state: .done))],
                       "a pair with a byte outside the value set is skipped")
        XCTAssertEqual(scan("\u{1b}]7501;state=done:msg=@@@@\u{07}"), [.report(.init(state: .done))])
        XCTAssertEqual(scan("\u{1b}]7501;state=done:id=a//b\u{07}"), [], "a malformed id never falls back to the root")
        XCTAssertEqual(scan("\u{1b}]7501;state=done:" + String(repeating: "x", count: 5000) + "\u{07}"), [], "too long")
        XCTAssertEqual(scan("\u{1b}]7501;state=done:app=" + String(repeating: "a", count: 33) + "\u{07}"), [])
        XCTAssertEqual(scan("\u{1b}]7501;state=done:msg=" + String(repeating: "QUFB", count: 700) + "\u{07}"), [],
                       "a message past 2732 bytes encoded")
        XCTAssertEqual(scan("\u{1b}]7501; state = idle : app=codex :state=done\u{07}"),
                       [.report(.init(state: .done, app: "codex"))], "spaces trimmed, the last value wins")
        XCTAssertEqual(scan("\u{1b}]7501;state=blocked:kind=permission:id=build/test:app=x\u{07}"),
                       [.report(.init(state: .blocked, id: "build/test", app: "x"))])
        XCTAssertEqual(scan("\u{1b}]75010;state=done\u{07}\u{1b}]6973;state=done\u{07}"), [], "other OSCs")
    }

    // MARK: Without hooks

    @discardableResult
    private func report(_ state: ProgramStatus.State, id: String? = nil, agent: HookAgent = .claudeCode,
                        now: UInt64 = 1_000) -> AgentHookState? {
        states.report(session: tab, agent: agent, status: .init(state: state, id: id), now: now)?.state
    }

    func testWithoutHooksReportsSetTheState() {
        XCTAssertEqual(report(.idle), .idle)
        XCTAssertEqual(report(.working), .working)
        XCTAssertEqual(report(.blocked), .needsYou, "the agent asks on its own screen")
        XCTAssertNil(report(.blocked))
        XCTAssertEqual(report(.working), .working)
        XCTAssertEqual(report(.done), .done)
        XCTAssertEqual(report(.working), .working)
        XCTAssertEqual(report(.error), .done)
        XCTAssertEqual(states.entries[tab]?.hooked, false)
        XCTAssertEqual(states.entries[tab]?.reports, true)
    }

    /// pi has no hooks: its own reports (pi 1.10's `ProgramStatusReporter`, `app=pi`) are its whole state.
    func testPiSpeaksForItsTabByReports() {
        XCTAssertEqual(AgentStates.reportApps["pi"], .pi)
        XCTAssertEqual(scan("\u{1b}]7501;state=working:app=pi\u{07}"), [.report(.init(state: .working, app: "pi"))])
        XCTAssertEqual(report(.idle, agent: .pi), .idle, "pi says idle as it starts")
        XCTAssertEqual(report(.working, agent: .pi), .working)
        XCTAssertEqual(report(.blocked, agent: .pi), .needsYou, "an extension's dialog waits on the person")
        XCTAssertEqual(report(.working, agent: .pi), .working)
        XCTAssertEqual(report(.done, agent: .pi), .done)
    }

    /// pi's hooks (its session report, Coral's asks) leave its state to its reports: a SessionStart doesn't make the
    /// tab hooked, so working and done still come through.
    func testPisHooksLeaveItsStateToItsReports() {
        XCTAssertNil(states.apply(session: tab, agent: .pi, event: "SessionStart", payload: ["session_id": "p1"], mono: 1,
                                  blocking: false))
        XCTAssertEqual(report(.idle, agent: .pi), .idle)
        XCTAssertNil(states.apply(session: tab, agent: .pi, event: "SessionStart", payload: ["session_id": "p1"], mono: 2,
                                  blocking: false))
        XCTAssertEqual(report(.working, agent: .pi), .working)
        XCTAssertEqual(report(.done, agent: .pi), .done)
        XCTAssertEqual(states.entries[tab]?.hooked, false)
    }

    /// Codex says idle as it starts the next turn: a finished turn stays done until working says so.
    func testIdleAfterDoneKeepsDone() {
        report(.working)
        XCTAssertEqual(report(.done), .done)
        XCTAssertNil(report(.idle))
        XCTAssertEqual(states.entries[tab]?.state, .done)
        XCTAssertEqual(report(.working), .working)
        XCTAssertEqual(report(.idle), .idle, "Esc: the turn ends with no done")
    }

    func testAChildRecordAndClearChangeNothing() {
        XCTAssertNil(report(.working, id: "worker"))
        XCTAssertNil(states.entries[tab], "a worker's record is never the tab's")
        report(.working)
        XCTAssertNil(report(.clear))
        XCTAssertEqual(states.entries[tab]?.state, .working)
    }

    /// MS0.1: Codex's hooks review before its first prompt, as Codex 0.174 says it (`blocked` with an id, then `clear`
    /// once answered, then root reports). A started Codex held there must show Needs you, not idle.
    func testABlockedRecordNeedsYouUntilItClears() {
        XCTAssertEqual(report(.blocked, id: "startup/hooks", agent: .codex, now: 100), .needsYou)
        XCTAssertNil(report(.blocked, id: "startup/hooks", agent: .codex, now: 110), "the same ask again")
        XCTAssertEqual(report(.clear, id: "startup/hooks", agent: .codex, now: 200), .idle, "back to what it was")
        XCTAssertEqual(states.entries[tab]?.blockedRecords, [])
        XCTAssertEqual(report(.working, agent: .codex, now: 300), .working)
    }

    func testClearingAParentClearsItsChildren() {
        report(.working, agent: .codex)
        XCTAssertEqual(report(.blocked, id: "startup/hooks", agent: .codex), .needsYou)
        XCTAssertNil(report(.blocked, id: "startup/trust", agent: .codex))
        XCTAssertNil(report(.clear, id: "start", agent: .codex), "not a parent: a segment must match whole")
        XCTAssertNil(report(.idle, id: "startup/trust", agent: .codex), "one still waits")
        XCTAssertEqual(states.entries[tab]?.state, .needsYou)
        XCTAssertEqual(report(.clear, id: "startup", agent: .codex), .working)
    }

    /// A root report while a record waits: the tab still needs you, and goes back to the newest root state after.
    func testARootReportWhileBlockedIsWhatItGoesBackTo() {
        report(.blocked, id: "startup/hooks", agent: .codex)
        XCTAssertNil(report(.working, agent: .codex))
        XCTAssertEqual(states.entries[tab]?.state, .needsYou)
        XCTAssertEqual(report(.clear, id: "startup/hooks", agent: .codex), .working)
    }

    /// An ask the hooks already raised keeps the tab's state as it is when the record clears.
    func testABlockedRecordOnAnAskChangesNothing() {
        report(.blocked, agent: .codex)
        XCTAssertNil(report(.blocked, id: "call_1", agent: .codex))
        XCTAssertNil(report(.clear, id: "call_1", agent: .codex))
        XCTAssertEqual(states.entries[tab]?.state, .needsYou)
    }

    func testAHookEndsBlockedRecords() {
        report(.blocked, id: "startup/hooks", agent: .codex, now: 100)
        XCTAssertEqual(states.apply(session: tab, agent: .codex, event: "UserPromptSubmit", payload: [:], mono: 200,
                                    blocking: false)?.state, .working)
        XCTAssertEqual(states.entries[tab]?.blockedRecords, [])
        XCTAssertNil(report(.clear, id: "startup/hooks", agent: .codex, now: 300))
        XCTAssertEqual(states.entries[tab]?.state, .working)
    }

    func testBlockedRecordsAreCapped() {
        for i in 0..<AgentStates.maxBlockedRecords { report(.blocked, id: "r\(i)", agent: .codex) }
        report(.blocked, id: "one-more", agent: .codex)
        XCTAssertEqual(states.entries[tab]?.blockedRecords.count, AgentStates.maxBlockedRecords)
        XCTAssertFalse(states.entries[tab]?.blockedRecords.contains("one-more") ?? true)
    }

    func testAnotherAgentsRecordClearsNothing() {
        report(.blocked, id: "startup/hooks", agent: .codex)
        XCTAssertNil(report(.clear, id: "startup/hooks", agent: .claudeCode))
        XCTAssertEqual(states.entries[tab]?.state, .needsYou)
    }

    func testAnotherAgentTakesTheTabOver() {
        report(.working, agent: .claudeCode)
        let entry = states.report(session: tab, agent: .codex, status: .init(state: .working), now: 2_000)
        XCTAssertEqual(entry?.agent, .codex)
    }

    // MARK: With hooks

    @discardableResult
    private func hook(_ event: String, _ payload: [String: Any] = [:], mono: UInt64? = nil) -> AgentHookState? {
        states.apply(session: tab, agent: .claudeCode, event: event, payload: payload, mono: mono, blocking: false)?.state
    }

    /// Esc ends a turn with no Stop: the report ends it, and a late hook from that turn can't start it again.
    func testWithHooksAnIdleReportEndsATurnNoStopEnded() {
        XCTAssertEqual(hook("UserPromptSubmit", mono: 100), .working)
        XCTAssertNil(report(.working, now: 150), "hooks set Working")
        XCTAssertEqual(report(.idle, now: 300), .idle)
        XCTAssertNil(hook("PostToolUse", mono: 250), "started before the report")
        XCTAssertEqual(states.entries[tab]?.state, .idle)
        XCTAssertEqual(hook("UserPromptSubmit", mono: 400), .working)
    }

    /// Claude Code reports done while its Stop says a background task still runs: the hook wins.
    func testWithHooksADoneReportDoesntEndBackgroundWork() {
        XCTAssertEqual(hook("UserPromptSubmit", mono: 100), .working)
        XCTAssertNil(hook("Stop", ["background_tasks": [["status": "running"]]], mono: 200))
        XCTAssertNil(report(.done, now: 210))
        XCTAssertNil(report(.blocked, now: 220), "asks come from hooks, with their cards")
        XCTAssertEqual(states.entries[tab]?.state, .working)
        XCTAssertEqual(hook("Stop", ["background_tasks": [["status": "completed"]]], mono: 300), .done)
        XCTAssertNil(report(.idle, now: 310), "idle only ends a working turn")
        XCTAssertEqual(states.entries[tab]?.state, .done)
    }

    /// Claude Code reports idle as its turn ends; background work from the Stop goes on.
    func testWithHooksAnIdleReportDoesntEndBackgroundWork() {
        XCTAssertEqual(hook("UserPromptSubmit", mono: 100), .working)
        XCTAssertNil(report(.working, now: 150))
        XCTAssertNil(hook("Stop", ["background_tasks": [["status": "running"]]], mono: 200))
        XCTAssertNil(report(.idle, now: 210))
        XCTAssertEqual(states.entries[tab]?.state, .working)
    }

    func testAHookAfterReportsMakesTheSessionHooked() {
        report(.working)
        XCTAssertEqual(states.entries[tab]?.hooked, false)
        XCTAssertNil(hook("UserPromptSubmit", mono: 2_000))
        XCTAssertEqual(states.entries[tab]?.hooked, true)
        XCTAssertNil(report(.done, now: 3_000), "hooks now say when it's done")
        XCTAssertEqual(hook("Stop", mono: 4_000), .done)
    }

    // MARK: Settle

    private let second: UInt64 = 1_000_000_000

    func testAQuietHookedTurnSettlesToIdle() {
        XCTAssertEqual(hook("UserPromptSubmit", mono: 10 * second), .working)
        XCTAssertEqual(states.settling, [tab])
        XCTAssertNil(states.settle(session: tab, quietSince: 12 * second, now: 14 * second), "quiet only 2 s")
        XCTAssertNil(states.settle(session: tab, quietSince: 5 * second, now: 12 * second), "a hook 2 s ago")
        let settled = states.settle(session: tab, quietSince: 10 * second, now: 13 * second)
        XCTAssertEqual(settled?.state, .idle, "Idle, never Done: nothing alerts")
        XCTAssertEqual(states.settling, [])
        XCTAssertNil(hook("PostToolUse", mono: 12 * second), "a late hook from before can't start it again")
        XCTAssertEqual(hook("UserPromptSubmit", mono: 20 * second), .working)
    }

    func testAnAgentThatReportsNeverSettlesByQuiet() {
        hook("UserPromptSubmit", mono: 10 * second)
        XCTAssertNil(report(.working, now: 11 * second))
        XCTAssertEqual(states.settling, [], "its own report says when the turn ends")
        XCTAssertNil(states.settle(session: tab, quietSince: 11 * second, now: 60 * second))
    }

    func testOnlyWorkingSettles() {
        hook("UserPromptSubmit", mono: 10 * second)
        hook("Notification", ["notification_type": "permission_prompt"], mono: 11 * second)
        XCTAssertEqual(states.entries[tab]?.state, .needsYou)
        XCTAssertNil(states.settle(session: tab, quietSince: 11 * second, now: 60 * second), "waiting on you is quiet too")
    }

    // MARK: Review cases

    /// A Stop that leaves a background task running keeps Working, and the quiet that follows is the agent at rest.
    func testBackgroundWorkNeverSettles() {
        hook("UserPromptSubmit", mono: 10 * second)
        XCTAssertNil(hook("Stop", ["background_tasks": [["status": "running"]]], mono: 11 * second))
        XCTAssertEqual(states.settling, [])
        XCTAssertNil(states.settle(session: tab, quietSince: 11 * second, now: 60 * second))
    }

    /// Hooked Codex says idle as the next prompt starts; read after the prompt's hook, it must not end that turn.
    func testWithHooksIdleAfterDoneDoesntEndTheNewTurn() {
        hook("UserPromptSubmit", mono: 100)
        XCTAssertNil(report(.done, now: 150))
        XCTAssertEqual(hook("Stop", mono: 200), .done)
        XCTAssertEqual(hook("UserPromptSubmit", mono: 300), .working)
        XCTAssertNil(report(.idle, now: 310))
        XCTAssertEqual(states.entries[tab]?.state, .working)
    }

    /// Esc in the agent's own permission dialog ends the turn with no Stop.
    func testWithHooksEscAtAnAskIsIdle() {
        hook("UserPromptSubmit", mono: 100)
        hook("Notification", ["notification_type": "permission_prompt"], mono: 200)
        XCTAssertNil(report(.blocked, now: 250))
        XCTAssertEqual(report(.idle, now: 300), .idle)
    }

    /// A hooked entry left by the agent before (its exit never seen) doesn't silence the next one's reports.
    func testANewAgentReplacesALeftoverEntry() {
        hook("UserPromptSubmit", mono: 100)
        let entry = states.report(session: tab, agent: .codex, status: .init(state: .working), now: 200)
        XCTAssertEqual(entry?.agent, .codex)
        XCTAssertEqual(entry?.hooked, false)
        XCTAssertEqual(entry?.state, .working)
    }

    /// MS0.1, as seen live on 2026-12-13: Codex started with a task reports Working while its MCP servers start, then
    /// runs SessionStart and UserPromptSubmit. The SessionStart must not end that turn (a lead's `wait` heard "done").
    func testTheFirstSessionStartDoesntEndAReportedTurn() {
        _ = states.report(session: tab, agent: .codex, status: .init(state: .idle), now: 100)
        _ = states.report(session: tab, agent: .codex, status: .init(state: .working), now: 200)
        let start = states.apply(session: tab, agent: .codex, event: "SessionStart", payload: [:], mono: 300, blocking: false)
        XCTAssertNil(start)
        XCTAssertEqual(states.entries[tab]?.state, .working)
        XCTAssertEqual(states.entries[tab]?.hooked, true)
        XCTAssertNil(states.apply(session: tab, agent: .codex, event: "UserPromptSubmit", payload: [:], mono: 400, blocking: false))
        XCTAssertEqual(states.apply(session: tab, agent: .codex, event: "Stop", payload: [:], mono: 500, blocking: false)?.state, .done)
        XCTAssertEqual(states.apply(session: tab, agent: .codex, event: "SessionStart", payload: [:], mono: 600, blocking: false)?.state,
                       .idle, "a later SessionStart (a new session) is at rest")
    }

    /// A hook older than a report still says hooks reach the session.
    func testALateHookStillMarksTheSessionHooked() {
        report(.idle, now: 500)
        XCTAssertNil(hook("SessionStart", mono: 400))
        XCTAssertEqual(states.entries[tab]?.hooked, true)
    }

    /// Only agents whose output was measured to flow while they work settle by quiet.
    func testAnUnmeasuredAgentNeverSettles() {
        _ = states.apply(session: tab, agent: .copilot, event: "UserPromptSubmit", payload: [:], mono: 10 * second,
                         blocking: false)
        XCTAssertEqual(states.settling, [])
    }
}
