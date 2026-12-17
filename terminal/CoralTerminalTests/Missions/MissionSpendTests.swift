#if MISSIONS
import CoralKit
import CoralUsage
import XCTest
@testable import CoralTerminal

/// MS3.7 (Figma M5): a mission's spend of each vendor's week, the pause at its limit, Add, and finishing elsewhere.
@MainActor
final class MissionSpendTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_797_000_000)
    private let twoSteps = #"[{"key":"api","title":"A","scope":["api"],"agent":"claude"},{"key":"web","title":"W","scope":["web"],"agent":"codex"}]"#

    private func week(_ kind: CoralKit.AgentKind, used: Int, resets: TimeInterval = 3 * 86_400) -> ToolUsage {
        let id = kind == .claudeCode ? "claude.weekly" : "codex.10080"
        return ToolUsage(kind: kind, plan: nil, onCredits: false, limits: [
            UsageLimit(id: kind == .claudeCode ? "claude.session" : "codex.300", label: "Session", percentLeft: 1,
                       resetsAt: t0.addingTimeInterval(3600), isWeekly: false),
            UsageLimit(id: id, label: "Week", percentLeft: 100 - used, resetsAt: t0.addingTimeInterval(resets), isWeekly: true),
        ], fetchedAt: t0)
    }

    // MARK: The meter

    func testTheMeterCountsTheWeekSinceItStartedAndCarriesAReset() {
        var m = MissionSpend.Meter(vendor: "claudeCode", used: 40, resetsAt: t0.addingTimeInterval(86_400))
        XCTAssertEqual(m.spent, 0)
        m = m.reading(used: 52, resetsAt: t0.addingTimeInterval(86_400), at: t0)
        XCTAssertEqual(m.spent, 12)
        // The week reset: 12 carried, the new week counts from zero.
        m = m.reading(used: 3, resetsAt: t0.addingTimeInterval(8 * 86_400), at: t0.addingTimeInterval(86_500))
        XCTAssertEqual(m.spent, 15)
        m = m.reading(used: 9, resetsAt: t0.addingTimeInterval(8 * 86_400), at: t0.addingTimeInterval(90_000))
        XCTAssertEqual(m.spent, 21)
    }

    func testOnlyThePlansWeekIsRead() {
        let tool = ToolUsage(kind: .claudeCode, plan: nil, onCredits: false, limits: [
            UsageLimit(id: "claude.weekly.fable", label: "Fable", percentLeft: 10, resetsAt: nil, isWeekly: true),
            UsageLimit(id: "claude.weekly", label: "Week", percentLeft: 70, resetsAt: nil, isWeekly: true),
        ], fetchedAt: t0)
        XCTAssertEqual(MissionSpend.week(tool, now: t0)?.used, 30, "a model's own week isn't the plan's")
        let meters = MissionSpend.read([], tools: [tool, week(.codex, used: 5),
                                                   ToolUsage(kind: .copilot, plan: nil, onCredits: false, limits: [], fetchedAt: t0)],
                                       now: t0)
        XCTAssertEqual(meters.map(\.vendor), ["claudeCode", "codex"], "Copilot isn't metered")
    }

    // MARK: The store

    private func store(limit: Int = 20) throws -> (TerminalDatabase, String) {
        let db = try TerminalDatabase.inMemory()
        try db.writer.write { db in
            try ProjectRecord(id: "P", folder: "/work/P", name: "P", color: 0, pinned: false, position: 0, created: t0).insert(db)
        }
        let lead = TabItem(id: "L", projectID: "P", groupID: nil, title: "Lead", kind: .claudeCode, agentName: "Claude 1",
                           model: nil, branch: "main", status: .idle, detail: "", last: "", next: nil, lastSeen: "now")
        let create = try MissionTools.decide(["op": "propose", "title": "B", "steps": twoSteps], role: .none, steps: []).get()
        try db.writeProposedPlan(create, project: "P", lead: lead, planHash: nil, missionID: "M",
                                 limits: .init(mode: .smart, spendLimit: limit, maxAgents: 3), at: t0)
        return (db, "M")
    }

    private func mission(_ db: TerminalDatabase) throws -> Mission {
        try XCTUnwrap(try db.missionToolState().missions.first)
    }

    func testAMissionPausesAtItsLimitAndAddResumesIt() throws {
        let (db, id) = try store(limit: 5)
        // The first start meters from here: Claude 40% used, Codex 10%.
        try db.readSpend([week(.claudeCode, used: 40), week(.codex, used: 10)], starting: id, at: t0)
        try db.writeStepStarted(mission: id, step: "M-api", tab: "W1", branch: nil, worktree: nil, agent: "claude", model: nil, at: t0)
        XCTAssertEqual(try db.readSpend([week(.claudeCode, used: 44), week(.codex, used: 10)], at: t0), [])
        XCTAssertEqual(try mission(db).state, .running)
        XCTAssertEqual(try db.readSpend([week(.claudeCode, used: 45), week(.codex, used: 11)], at: t0), [id])
        XCTAssertEqual(try mission(db).state, .paused)
        XCTAssertEqual(try db.missionActivity(id).last?.kind, .missionPause)
        XCTAssertEqual(try db.missionActivity(id).last?.detail, #"{"percent":5,"reason":"budget"}"#)
        // Paused: no step starts, and agents at work get no message from the lead.
        let state = try db.missionToolState()
        guard case .failure = MissionTools.decide(["op": "start-step", "step": "web"], role: .lead(try mission(db)),
                                                   steps: state.steps) else { return XCTFail("a paused mission starts nothing") }
        XCTAssertNotNil(MissionTools.sendRefusal(to: "W1", missions: state.missions, steps: state.steps))
        // A read while paused pauses nothing again.
        XCTAssertEqual(try db.readSpend([week(.claudeCode, used: 47)], at: t0), [])
        // Add 5%: 10% now, 7 spent: runs again, journaled.
        XCTAssertEqual(try db.addSpend(id, percent: 5, at: t0), .running)
        XCTAssertEqual(try mission(db).record.spendLimit, 10)
        XCTAssertEqual(try db.missionActivity(id).last?.kind, .missionResume)
    }

    func testAddWithoutEnoughRoomStaysPaused() throws {
        let (db, id) = try store(limit: 5)
        try db.readSpend([week(.claudeCode, used: 40)], starting: id, at: t0)
        try db.writeStepStarted(mission: id, step: "M-api", tab: "W1", branch: nil, worktree: nil, agent: "claude", model: nil, at: t0)
        XCTAssertEqual(try db.readSpend([week(.claudeCode, used: 52)], at: t0), [id])
        XCTAssertEqual(try db.addSpend(id, percent: 5, at: t0), .paused, "12 spent, 10 allowed")
        XCTAssertEqual(try mission(db).record.spendLimit, 10)
    }

    func testAVendorWithNothingLeftToDoNeverPauses() throws {
        let (db, id) = try store(limit: 5)
        try db.readSpend([week(.claudeCode, used: 40), week(.codex, used: 10)], starting: id, at: t0)
        try db.writeStepStarted(mission: id, step: "M-api", tab: "W1", branch: nil, worktree: nil, agent: "claude", model: nil, at: t0)
        try db.moveStep("M-api", to: .done, at: t0)
        // Claude is past the limit (the lead's own use), but no Claude step is left: it runs on.
        XCTAssertEqual(try db.readSpend([week(.claudeCode, used: 60), week(.codex, used: 11)], at: t0), [])
        XCTAssertEqual(try mission(db).state, .running)
    }

    func testFinishWithTheOtherVendorMovesOnlyThePausedSteps() throws {
        let (db, id) = try store(limit: 5)
        try db.readSpend([week(.claudeCode, used: 40), week(.codex, used: 10)], starting: id, at: t0)
        try db.writeStepStarted(mission: id, step: "M-api", tab: "W1", branch: nil, worktree: "/tmp/w1", agent: "claude", model: "Opus", at: t0)
        XCTAssertEqual(try db.readSpend([week(.claudeCode, used: 46), week(.codex, used: 12)], at: t0), [id])
        let state = try db.missionToolState()
        let meters = try db.spendMeters()[id] ?? []
        let paused = try mission(db)
        let pausing = MissionSpend.pausing(meters, limit: 5, mission: paused, steps: state.steps)
        XCTAssertEqual(pausing, ["claudeCode"])
        XCTAssertEqual(MissionSpend.room(meters, limit: 5), "codex")
        let finish = MissionSpend.finishDraft(mission: paused, steps: state.steps, pausing: pausing, to: "codex")
        XCTAssertEqual(finish.draft.steps.map(\.agent), ["codex", "codex"])
        XCTAssertNil(finish.draft.steps[0].model, "the new vendor picks its own model")
        XCTAssertEqual(finish.answers, ["M-api": .work], "the Codex step stays as it is; the Claude one keeps its work")
        XCTAssertNil(MissionSpend.room(meters, limit: 1), "no vendor has room: no Finish with")
    }

    func testTheLeadHearsWhyAndAStartPastTheLimitIsRefused() throws {
        let (db, id) = try store(limit: 5)
        try db.readSpend([week(.claudeCode, used: 40), week(.codex, used: 10)], starting: id, at: t0)
        let meters = MissionSpend.read(try db.spendMeters()[id] ?? [], tools: [week(.claudeCode, used: 46)], now: t0)
        let state = try db.missionToolState()
        let api = try XCTUnwrap(state.steps.first { $0.id == "M-api" })
        let web = try XCTUnwrap(state.steps.first { $0.id == "M-web" })
        XCTAssertEqual(MissionSpend.startRefusal(meters, limit: 5, mission: try mission(db), step: api),
                       "This mission used its limit of the person's Claude Code week: 5%. Coral pauses it for the person")
        XCTAssertNil(MissionSpend.startRefusal(meters, limit: 5, mission: try mission(db), step: web))
        XCTAssertEqual(MissionSpend.pausedNote(vendors: ["claudeCode"], limit: 20),
                       "Coral paused the mission: it used 20% of the person's Claude Code week, its limit. Agents at work "
                       + "finish their turn; start nothing and send them nothing. The person picks: add to the limit, "
                       + "finish with the other vendor, or stop.")
    }

    func testWithoutUsageNothingIsMeteredOrRefused() async throws {
        let (db, id) = try store(limit: 5)
        let acts = AgentActs()
        acts.database = { db }
        acts.windows = { [] }
        acts.missionsOn = { true }
        acts.setLeads = { _ in }
        acts.setBriefs = { _ in }
        let none = await acts.spendRefusal(mission: id, step: "M-api", database: db)
        XCTAssertNil(none)
        XCTAssertEqual(try db.spendMeters()[id], nil)
        acts.usageForSpend = { [self] in [week(.claudeCode, used: 40)] }
        let first = await acts.spendRefusal(mission: id, step: "M-api", database: db)
        XCTAssertNil(first)
        XCTAssertEqual(try db.spendMeters()[id]?.map(\.vendor), ["claudeCode"], "metered from the first start")
    }

    func testThePausedCardSaysWhatWasSpentAndAsks() throws {
        let (db, id) = try store(limit: 5)
        try db.readSpend([week(.claudeCode, used: 40), week(.codex, used: 10)], starting: id, at: t0)
        try db.writeStepStarted(mission: id, step: "M-api", tab: "W1", branch: nil, worktree: nil, agent: "claude", model: nil, at: t0)
        try db.readSpend([week(.claudeCode, used: 45), week(.codex, used: 11)], at: t0)
        let utc = TimeZone(identifier: "UTC")!
        let card = MissionLiveContent(mission: try mission(db), steps: try db.missionToolState().steps,
                                      meters: try db.spendMeters()[id] ?? [], timeZone: utc)
        XCTAssertEqual(card.header, "Budget")
        XCTAssertEqual(card.shape, "Paused at 5% of your Claude week")
        XCTAssertEqual(card.reason, "Claude 5% of 5% · Codex 1% of 5%")
        XCTAssertEqual(card.budget?.finishWith, "Codex")
        XCTAssertEqual(card.facts.first, "Nothing is lost")
        XCTAssertTrue(card.facts.contains { $0.hasPrefix("Counts all Claude use since ") })
        XCTAssertTrue(card.facts.contains { $0.hasPrefix("Resets ") })
        // Running, the same mission's card is the live card.
        try db.addSpend(id, percent: 5, at: t0)
        let running = MissionLiveContent(mission: try mission(db), steps: try db.missionToolState().steps,
                                         meters: try db.spendMeters()[id] ?? [])
        XCTAssertNil(running.budget)
    }

    /// The MS3 review: a small dip in a read is no week reset, so it can't count the week twice.
    func testASmallDipIsNoResetAndABigDropIs() {
        var m = MissionSpend.Meter(vendor: "codex", used: 40, resetsAt: nil)
        m = m.reading(used: 45, resetsAt: nil, at: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(m.spent, 5)
        let dip = m.reading(used: 44, resetsAt: nil, at: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(dip.spent, 5)
        let reset = m.reading(used: 3, resetsAt: nil, at: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(reset.spent, 8, "what was counted carries, the new week counts from zero")
    }
}
#endif
