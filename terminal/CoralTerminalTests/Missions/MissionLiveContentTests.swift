#if MISSIONS
import XCTest
@testable import CoralTerminal

/// MS3.1: the live card's words (Figma M1), where it sits in the lead's chat, and the shaper's answer kept with a plan.
final class MissionLiveContentTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_797_000_000)

    private func mission(_ state: MissionState, reason: String? = nil, atOnce: Int = 2, max: Int = 3,
                         limit: Int? = nil) -> Mission {
        try! Mission(MissionRecord(id: "M", projectID: "P", title: "Stripe billing", state: state.rawValue, shape: "split",
                                   leadTab: "L", spendLimit: limit, maxAgents: max, created: t0, updated: t0,
                                   shapeReason: reason, atOnce: atOnce))
    }

    private func step(_ key: String, _ state: StepState, position: Int, scope: [String], agent: String = "claude",
                      model: String? = nil, tab: String? = nil, waits: String? = nil) -> MissionStep {
        var record = MissionStepRecord(id: "M-\(key)", missionID: "M", position: position, title: key.capitalized,
                                       state: state.rawValue, scope: scope, agent: agent, model: model, tabID: tab,
                                       created: t0, updated: t0)
        record.waitsFor = waits.map { "M-\($0)" }
        return try! MissionStep(record)
    }

    private var m1Steps: [MissionStep] {
        [step("checkout", .running, position: 0, scope: ["web"], model: "opus", tab: "W1"),
         step("webhooks", .running, position: 1, scope: ["api/"], agent: "codex", tab: "W2"),
         step("emails", .queued, position: 2, scope: ["mail"], waits: "webhooks")]
    }

    func testTheCardSaysWhatCoralDidAndWhyAsM1Does() {
        let card = MissionLiveContent(mission: mission(.running, limit: 20), steps: m1Steps)
        XCTAssertEqual(card.header, "Started 2 agents")
        XCTAssertEqual(card.shape, "Split by folder: web/, api/ and mail/")
        XCTAssertEqual(card.reason, "No two steps share a folder, so no two writers collide.")
        XCTAssertEqual(card.rows.map(\.number), [1, 2, 3, 4])
        XCTAssertEqual(card.rows.map(\.note), ["web/", "api/", "mail/", "you press Land"])
        XCTAssertEqual(card.rows.map { $0.status?.words }, ["working", "working", nil, nil])
        XCTAssertEqual(card.rows[0].model, "opus")
        XCTAssertEqual(card.rows[1].agent, "codex")
        XCTAssertEqual(card.rows[2].waits, "waits for 2")
        XCTAssertNil(card.rows[2].agent, "a waiting step shows what it waits for, not its chip")
        XCTAssertEqual(card.rows[3].waits, "waits for 1, 3", "Land waits for every step nothing else waits for")
        XCTAssertEqual(card.facts, ["2 at once (max 3)", "Within your limit: 20% per mission"])
        XCTAssertEqual(card.spoken, "Started 2 agents, split by folder: web/, api/ and mail/. Checkout, Claude Code, working. "
                       + "Webhooks, Codex, working. Emails, Claude Code, waits for 2.")
        XCTAssertTrue(card.canStop)
        XCTAssertFalse(card.canResume)
    }

    func testTwoStepsSayTheyShareNoFiles() {
        let card = MissionLiveContent(mission: mission(.running), steps: Array(m1Steps.prefix(2)))
        XCTAssertEqual(card.reason, "web/ and api/ share no files, so two writers can't collide.")
    }

    func testOneAgentSaysTheShapersReason() {
        let reason = MissionShaper.Reason.overlap("api", "web", path: "web").words
        let card = MissionLiveContent(mission: mission(.running, reason: reason, atOnce: 1), steps: m1Steps)
        XCTAssertEqual(card.shape, "One agent at a time")
        XCTAssertEqual(card.reason, "Api and web both change web.")
        XCTAssertEqual(card.facts, [], "no at-once fact for one agent")
    }

    func testAStepWithTwoFoldersListsThemOnceInTheShape() {
        let steps = [step("api", .running, position: 0, scope: ["api", "db"], tab: "W1"),
                     step("web", .running, position: 1, scope: ["web"], tab: "W2")]
        let card = MissionLiveContent(mission: mission(.running), steps: steps)
        XCTAssertEqual(card.shape, "Split by folder: api/, db/ and web/")
        XCTAssertEqual(card.reason, "api/, db/ and web/ share no files, so two writers can't collide.")
        XCTAssertEqual(card.rows[0].note, "api/ and db/")
    }

    func testAHeldMissionsAgentsTakeNoMessageAndItsLeadHearsWhy() {
        let steps = m1Steps
        for state in [MissionState.stopped, .interrupted, .paused] {
            XCTAssertNotNil(MissionTools.sendRefusal(to: "W1", missions: [mission(state)], steps: steps), "\(state)")
            XCTAssertNotNil(MissionTools.heldLines(for: "L", missions: [mission(state)], steps: steps), "\(state)")
        }
        XCTAssertEqual(MissionTools.sendRefusal(to: "W1", missions: [mission(.stopped)], steps: steps),
                       "The person stopped this agent's mission. Don't restart its agents; tell the person what is left.")
        XCTAssertNil(MissionTools.sendRefusal(to: "W1", missions: [mission(.running)], steps: steps), "a running mission's agents take messages")
        XCTAssertNil(MissionTools.sendRefusal(to: "OTHER", missions: [mission(.stopped)], steps: steps), "a tab of no step")
        XCTAssertNil(MissionTools.heldLines(for: "L", missions: [mission(.running)], steps: steps))
        XCTAssertNil(MissionTools.heldLines(for: "X", missions: [mission(.stopped)], steps: steps))
        XCTAssertEqual(MissionTools.heldLines(for: "L", missions: [mission(.stopped)], steps: steps)?.last,
                       "the person pressed Stop: you lead it no longer. Don't restart its agents or do its steps yourself; "
                       + "tell the person what is left and wait for them.")
    }

    func testEachStateHasItsHeaderAndButtons() {
        XCTAssertEqual(MissionLiveContent(mission: mission(.shaping), steps: []).header, "Planned 0 steps")
        XCTAssertEqual(MissionLiveContent.header(.shaping, started: 0, steps: 1), "Planned 1 step")
        XCTAssertEqual(MissionLiveContent.header(.running, started: 1, steps: 3), "Started 1 agent")
        let stopped = MissionLiveContent(mission: mission(.stopped), steps: m1Steps)
        XCTAssertEqual(stopped.header, "Stopped")
        XCTAssertTrue(stopped.canStop == false && stopped.canResume == false)
        let cut = MissionLiveContent(mission: mission(.interrupted), steps: m1Steps)
        XCTAssertTrue(cut.canResume)
        XCTAssertTrue(cut.canStop)
    }

    func testFoldersAndLists() {
        XCTAssertEqual(MissionLiveContent.folders(["api/webhooks/", "db"]), "api/webhooks/ and db/")
        XCTAssertEqual(MissionLiveContent.folders(["."]), "the whole project")
        XCTAssertEqual(MissionLiveContent.list(["a", "b", "c"]), "a, b and c")
        XCTAssertEqual(MissionLiveContent.list([]), "")
    }

    func testTheCardSitsAfterTheTurnThatProposedIt() {
        let entries: [(id: String, at: Date?)] = [("p", t0.addingTimeInterval(-60)), ("s", t0.addingTimeInterval(-1)),
                                                 ("r", t0.addingTimeInterval(30))]
        XCTAssertEqual(MissionLiveContent.place(created: t0, entries: entries, hasOlder: false), .after("s"))
        XCTAssertEqual(MissionLiveContent.place(created: t0.addingTimeInterval(-90), entries: entries, hasOlder: false), .top)
        XCTAssertNil(MissionLiveContent.place(created: t0.addingTimeInterval(-90), entries: entries, hasOlder: true),
                     "older entries still to load: the card waits for them")
        XCTAssertEqual(MissionLiveContent.place(created: t0, entries: [("x", nil)], hasOlder: false), .end)
    }

    @MainActor
    func testTheCardsFollowTheStoreByLeadAndLeaveWhenLanded() {
        let cards = MissionCards()
        cards.update(missions: [mission(.running)], steps: m1Steps)
        XCTAssertEqual(cards.cards(lead: "L").map(\.id), ["M"])
        cards.update(missions: [mission(.landed)], steps: m1Steps)
        XCTAssertEqual(cards.cards(lead: "L"), [])
    }

    // MARK: The shaper's answer, kept

    func testAPlanKeepsTheShapersAnswerAndStartsHoldToIt() throws {
        var record = mission(.running).record
        record.shaped(.one(.small(files: 2)))
        XCTAssertEqual(record.shapeReason, "Small work (2 files): one agent")
        XCTAssertEqual(record.atOnce, 1)
        let one = try Mission(record)
        XCTAssertEqual(one.atOnce, 1)
        XCTAssertEqual(MissionTools.atOnceWords(1, one), "1 at work, and this plan runs one agent at a time: Small work (2 files): one agent")
        record.shaped(.split(atOnce: 5, waves: [], crowded: false))
        XCTAssertNil(record.shapeReason)
        XCTAssertEqual(try Mission(record).atOnce, 3, "never past the person's limit")
        XCTAssertEqual(MissionTools.shapeLine(.split(atOnce: 2, waves: [], crowded: true)), "shape: split, 2 at once; many steps, keep it lean")
        XCTAssertEqual(MissionTools.shapeLine(.one(.sequential)), "shape: one agent at a time (Each step waits for the one before: one agent)")
    }

    func testProposeWritesTheShapeWithTheDefaultLimit() throws {
        let db = try TerminalDatabase.inMemory()
        try db.writer.write { db in
            try ProjectRecord(id: "P", folder: "/work/P", name: "P", color: 0, pinned: false, position: 0, created: t0).insert(db)
        }
        let lead = TabItem(id: "L", projectID: "P", groupID: nil, title: "Lead", kind: .claudeCode, agentName: "Claude 1",
                           model: nil, branch: "main", status: .idle, detail: "", last: "", next: nil, lastSeen: "now")
        let json = #"[{"key":"api","title":"A","scope":["api"],"agent":"codex"},{"key":"web","title":"W","scope":["web"],"agent":"claude"}]"#
        let create = try MissionTools.decide(["op": "propose", "title": "B", "steps": json], role: .none, steps: []).get()
        try db.writeProposedPlan(create, project: "P", lead: lead, planHash: nil,
                                 missionID: "M", shape: .split(atOnce: 2, waves: [["api", "web"]], crowded: false), at: t0)
        let written = try XCTUnwrap(try db.missionToolState().missions.first)
        XCTAssertEqual(written.record.maxAgents, MissionTools.defaultMaxAgents)
        XCTAssertEqual(written.atOnce, 2)
        XCTAssertNil(written.record.shapeReason)
        let replace = try MissionTools.decide(["op": "propose", "title": "B", "steps": json], role: .lead(written), steps: []).get()
        try db.writeProposedPlan(replace, project: "P", lead: lead,
                                 planHash: nil, shape: .one(.overlap("api", "web", path: ".")), at: t0)
        let again = try XCTUnwrap(try db.missionToolState().missions.first)
        XCTAssertEqual(again.atOnce, 1)
        XCTAssertEqual(again.record.shapeReason, "api and web both change .: one agent")
    }
}
#endif
