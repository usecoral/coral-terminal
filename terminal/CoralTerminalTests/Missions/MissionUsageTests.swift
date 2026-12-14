#if MISSIONS
import CoralKit
import CoralUsage
import XCTest
@testable import CoralTerminal

/// MS2.5: what `read_usage` tells a lead, and only after the person's yes.
final class MissionUsageTests: XCTestCase {
    // 2027-01-15 12:00 UTC, a Friday.
    private let now = Date(timeIntervalSince1970: 1_800_014_400)
    private let utc = TimeZone(identifier: "UTC")!

    private func limit(_ id: String, _ label: String, _ left: Int, resets: TimeInterval?, weekly: Bool = false) -> UsageLimit {
        UsageLimit(id: id, label: label, percentLeft: left, resetsAt: resets.map { now.addingTimeInterval($0) }, isWeekly: weekly)
    }

    func testTheLeadGetsEachLimitItsResetAndWhenItRunsOut() throws {
        // Session: 4 h into its 5 h window with 80% used, so empty in about an hour at this pace, before the reset.
        let claude = ToolUsage(kind: .claudeCode, plan: "Max", onCredits: false, limits: [
            limit("claude.session", "Session", 20, resets: 3600 + 60),
            limit("claude.weekly", "Week", 70, resets: 3 * 86_400, weekly: true),
        ], fetchedAt: now)
        let codex = ToolUsage(kind: .codex, plan: "Plus", onCredits: true, limits: [limit("codex.300", "Session", 100, resets: nil)],
                              fetchedAt: now)
        let copilot = ToolUsage(kind: .copilot, plan: "Pro", onCredits: false, limits: [limit("copilot.premium", "Premium", 50, resets: nil)],
                                fetchedAt: now)
        let lines = try MissionUsage.lines([claude, codex, copilot], consented: true, maxAgents: 3, now: now, timeZone: utc).get()
        XCTAssertEqual(lines, [
            "Claude Code (Max): Session 20% left, resets 13:01, at this pace empty at 12:59, before it resets; Week 70% left, resets Mon 12:00",
            "Codex (Plus): Session 100% left; past the plan's limits, on extra usage",
            "This mission runs up to 3 agents at once. Say in your plan what its steps may use of this, in a line.",
        ])
    }

    func testBeforeAnyMissionTheLinesSayNoAgentsAtOnce() throws {
        let codex = ToolUsage(kind: .codex, plan: nil, onCredits: false, limits: [limit("codex.300", "Session", 40, resets: nil)], fetchedAt: now)
        XCTAssertEqual(try MissionUsage.lines([codex], consented: true, maxAgents: nil, now: now, timeZone: utc).get(),
                       ["Codex: Session 40% left", "Say in your plan what its steps may use of this, in a line."])
    }

    func testNothingWithoutTheYesOrBeforeAnyRead() {
        let claude = ToolUsage(kind: .claudeCode, plan: "Max", onCredits: false, limits: [limit("claude.session", "Session", 50, resets: 600)],
                               fetchedAt: now)
        guard case .failure(let off) = MissionUsage.lines([claude], consented: false, maxAgents: 1, now: now) else { return XCTFail() }
        XCTAssertEqual(off.code.rawValue, MissionTools.Refusal(code: .off, words: "").code.rawValue)
        XCTAssertEqual(off.words, MissionUsage.needsYes)
        guard case .failure(let none) = MissionUsage.lines([], consented: true, maxAgents: 1, now: now) else { return XCTFail() }
        XCTAssertEqual(none.words, MissionUsage.nothingYet)
        XCTAssertFalse(MissionUsage.needsYes.contains("—"))
    }

    func testTimesReadLocally() {
        XCTAssertEqual(MissionUsage.time(now.addingTimeInterval(3600), now: now, timeZone: utc), "13:00")
        XCTAssertEqual(MissionUsage.time(now.addingTimeInterval(86_400), now: now, timeZone: utc), "Sat 12:00")
        XCTAssertEqual(MissionUsage.time(now.addingTimeInterval(10 * 86_400), now: now, timeZone: utc), "Jan 25 12:00")
    }
}
#endif
