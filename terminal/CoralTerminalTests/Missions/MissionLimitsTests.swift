#if MISSIONS
import CoralKit
import CoralUsage
import XCTest
@testable import CoralTerminal

/// MS3.6 (Figma M6): each Settings › Missions choice reaches the next mission proposed, and only that one.
@MainActor
final class MissionLimitsTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_797_000_000)
    private let twoSteps = #"[{"key":"api","title":"A","scope":["api"],"agent":"codex"},{"key":"web","title":"W","scope":["web"],"agent":"claude"}]"#

    private func store() throws -> TerminalDatabase {
        let db = try TerminalDatabase.inMemory()
        try db.writer.write { db in
            try ProjectRecord(id: "P", folder: "/work/P", name: "P", color: 0, pinned: false, position: 0, created: t0).insert(db)
        }
        return db
    }

    private let lead = TabItem(id: "L", projectID: "P", groupID: nil, title: "Lead", kind: .claudeCode, agentName: "Claude 1",
                               model: nil, branch: "main", status: .idle, detail: "", last: "", next: nil, lastSeen: "now")

    private func propose(_ db: TerminalDatabase, _ id: String, _ limits: MissionLimits) throws -> Mission {
        let create = try MissionTools.decide(["op": "propose", "title": id, "steps": twoSteps], role: .none, steps: []).get()
        var shape: MissionShaper.Shape?
        if case .create(_, let steps, _) = create {
            shape = MissionShaper.shape(MissionTools.shaperSteps(steps), files: [], maxAgents: limits.maxAgents)
        }
        try db.writeProposedPlan(create, project: "P", lead: lead, planHash: nil, missionID: id, shape: shape,
                                 limits: limits, at: t0)
        return try XCTUnwrap(try db.missionToolState().missions.first { $0.id == id })
    }

    func testSettingsAreTheNextMissionsLimits() throws {
        let settings = TerminalSettings(database: try .inMemory())
        settings.missionMode = .handsOff
        settings.missionSpend = 5
        settings.missionAgents = 1
        XCTAssertEqual(MissionLimits(mode: settings.missionMode, spendLimit: settings.missionSpend, maxAgents: settings.missionAgents),
                       MissionLimits(mode: .handsOff, spendLimit: 5, maxAgents: 1))
        // Off the menu: held to the nearest choice.
        settings.missionSpend = 17
        XCTAssertEqual(settings.missionSpend, 20)
        settings.missionAgents = 9
        XCTAssertEqual(settings.missionAgents, AgentTrees.workingLimit)
        settings.missionAgents = 0
        XCTAssertEqual(settings.missionAgents, 1)
        XCTAssertEqual(MissionLimits.standard, MissionLimits(mode: .smart, spendLimit: 20, maxAgents: 3))
    }

    func testAgentsAtOnceHoldsTheSplit() throws {
        let db = try store()
        let three = try propose(db, "A", .init(mode: .smart, spendLimit: 20, maxAgents: 3))
        XCTAssertEqual(three.record.maxAgents, 3)
        XCTAssertEqual(three.atOnce, 2, "two folders, both may work")
        let one = try propose(db, "B", .init(mode: .smart, spendLimit: 20, maxAgents: 1))
        XCTAssertEqual(one.record.maxAgents, 1)
        XCTAssertEqual(one.atOnce, 1)
        XCTAssertEqual(one.record.shapeReason, "1 agent at once in your settings: one agent")
        // The store holds a second start past the limit.
        try db.writeStepStarted(mission: "B", step: "B-api", tab: "W", branch: nil, worktree: nil, agent: "codex", model: nil, at: t0)
        XCTAssertEqual(try db.reserveStep(mission: "B", step: "B-web", maxAgents: one.atOnce, at: t0)?.words,
                       "1 of 1 agents at once are at work")
    }

    func testSpendPerMissionIsKeptAndTheLeadHearsIt() throws {
        let db = try store()
        let mission = try propose(db, "A", .init(mode: .smart, spendLimit: 10, maxAgents: 3))
        XCTAssertEqual(mission.record.spendLimit, 10)
        let card = MissionLiveContent(mission: mission, steps: [])
        XCTAssertTrue(card.facts.contains("Within your limit: 10% per mission"))
        let codex = ToolUsage(kind: .codex, plan: nil, onCredits: false,
                              limits: [UsageLimit(id: "codex.300", label: "Session", percentLeft: 40, resetsAt: nil, isWeekly: false)],
                              fetchedAt: t0)
        let lines = try MissionUsage.lines([codex], consented: true, maxAgents: 3, spendLimit: mission.record.spendLimit,
                                           now: t0).get()
        XCTAssertTrue(lines.contains("Coral pauses this mission at 10% of the person's week: plan to finish within it."))
    }

    func testTheModeIsKeptPerMissionAndANewVersionKeepsItsLimits() throws {
        let db = try store()
        let hands = try propose(db, "A", .init(mode: .handsOff, spendLimit: 30, maxAgents: 2))
        XCTAssertEqual(hands.record.mode, MissionMode.handsOff.rawValue)
        let ask = try propose(db, "B", .init(mode: .askFirst, spendLimit: 20, maxAgents: 3))
        XCTAssertEqual(ask.record.mode, MissionMode.askFirst.rawValue)
        XCTAssertNil(ask.record.personStart)
        // Settings changed since: a new version of A keeps what A started with.
        let replace = try MissionTools.decide(["op": "propose", "title": "A2", "steps": twoSteps], role: .lead(hands), steps: []).get()
        try db.writeProposedPlan(replace, project: "P", lead: lead, planHash: nil,
                                 limits: .init(mode: .askFirst, spendLimit: 5, maxAgents: 1), at: t0)
        let again = try XCTUnwrap(try db.missionToolState().missions.first { $0.id == "A" })
        XCTAssertEqual(again.record.mode, MissionMode.handsOff.rawValue)
        XCTAssertEqual(again.record.spendLimit, 30)
        XCTAssertEqual(again.record.maxAgents, 2)
    }

    // MARK: Ask first (M1.5)

    private func start(_ db: TerminalDatabase, _ mission: String, _ key: String) throws -> MissionTools.Refusal? {
        let state = try db.missionToolState()
        let m = try XCTUnwrap(state.missions.first { $0.id == mission })
        if case .failure(let refusal) = MissionTools.decide(["op": "start-step", "step": key], role: .lead(m), steps: state.steps) {
            return refusal
        }
        return nil
    }

    func testAskFirstStartsNothingUntilThePersonsStart() throws {
        let db = try store()
        let ask = try propose(db, "A", .init(mode: .askFirst, spendLimit: 20, maxAgents: 3))
        XCTAssertTrue(ask.waitsForStart)
        XCTAssertEqual(try start(db, "A", "api")?.words, MissionTools.waitForStart)
        XCTAssertEqual(MissionTools.statusLines(ask, steps: try db.missionToolState().steps).last, MissionTools.waitForStart)
        let card = MissionLiveContent(mission: ask, steps: try db.missionToolState().steps)
        XCTAssertTrue(card.canStart)
        XCTAssertEqual(card.header, "Plan ready · 2 steps, 2 at once. Nothing runs until you start it.")
        XCTAssertTrue(card.spoken.hasPrefix("Plan ready"))

        XCTAssertTrue(try db.personStarted("A", at: t0))
        XCTAssertFalse(try db.personStarted("A", at: t0), "a second Start does nothing")
        let started = try XCTUnwrap(try db.missionToolState().missions.first { $0.id == "A" })
        XCTAssertFalse(started.waitsForStart)
        XCTAssertNil(try start(db, "A", "api"))
        XCTAssertFalse(MissionLiveContent(mission: started, steps: try db.missionToolState().steps).canStart)
        XCTAssertEqual(MissionTools.startedNote(started, steps: try db.missionToolState().steps),
                       "The person pressed Start on the plan's card. Start the steps now, up to 2 at once: start_step api, start_step web.")
    }

    func testSmartAndHandsOffStartAtOnce() throws {
        let db = try store()
        for (id, mode) in [("S", MissionMode.smart), ("H", .handsOff)] {
            let mission = try propose(db, id, .init(mode: mode, spendLimit: 20, maxAgents: 3))
            XCTAssertFalse(mission.waitsForStart)
            XCTAssertNil(try start(db, id, "api"))
            XCTAssertFalse(try db.personStarted(id, at: t0), "only an Ask first plan waits for Start")
            XCTAssertFalse(MissionLiveContent(mission: mission, steps: try db.missionToolState().steps).canStart)
        }
        XCTAssertEqual(MissionLiveContent.readyWords(steps: 3, atOnce: 1), "Plan ready · 3 steps, one at a time. Nothing runs until you start it.")
    }

    func testStartOnTheCardWritesTheYes() throws {
        let db = try store()
        _ = try propose(db, "A", .init(mode: .askFirst, spendLimit: 20, maxAgents: 3))
        var on = false
        let acts = AgentActs()
        acts.database = { db }
        acts.windows = { [] }
        acts.now = { self.t0 }
        acts.missionsOn = { on }
        acts.setLeads = { _ in }
        acts.setBriefs = { _ in }
        XCTAssertEqual(acts.startMission("A"), MissionTools.offWords, "Missions off: nothing starts")
        on = true
        XCTAssertNil(acts.startMission("A"))
        XCTAssertNotNil(try db.missionToolState().missions.first { $0.id == "A" }?.record.personStart)
        XCTAssertEqual(acts.startMission("A"), "This plan isn't waiting for Start")
    }
}
#endif
