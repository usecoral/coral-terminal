#if MISSIONS
import GRDB
import XCTest
@testable import CoralTerminal

/// MS3.8: Undo split turns a running split into one step with the whole plan; the card says so (M1.6).
final class MissionUndoSplitTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_797_000_000)

    private func mission(state: String = "running", reason: String? = nil, mode: String = "smart") -> Mission {
        var record = MissionRecord(id: "M", projectID: "P", title: "Stripe billing", state: state, shape: "split",
                                   leadTab: "L", maxAgents: 3, created: t0, updated: t0, atOnce: 2)
        record.shapeReason = reason
        record.mode = mode
        return try! Mission(record)
    }

    private func step(_ key: String, _ position: Int, _ scope: [String], state: StepState = .running,
                      tab: String? = nil, agent: String = "claude") -> MissionStep {
        var record = MissionStepRecord(id: "M-\(key)", missionID: "M", position: position, title: key.capitalized,
                                       state: state.rawValue, scope: scope, agent: agent, tabID: tab,
                                       worktree: tab.map { "/wt/\($0)" }, created: t0, updated: t0)
        record.branch = tab.map { "coral/m-\($0)" }
        return try! MissionStep(record)
    }

    private var steps: [MissionStep] {
        [step("checkout", 0, ["web"], tab: "W1"), step("webhooks", 1, ["api"], tab: "W2", agent: "codex")]
    }

    // MARK: When the card offers it

    func testARunningSplitOffersUndoSplit() {
        XCTAssertTrue(MissionUndoSplit.can(mission(), steps: steps))
    }

    func testOneAgentAStoppedMissionOrAPlanWaitingForStartDont() {
        XCTAssertFalse(MissionUndoSplit.can(mission(reason: "Small work (3 files): one agent"), steps: steps))
        XCTAssertFalse(MissionUndoSplit.can(mission(state: "stopped"), steps: steps))
        XCTAssertFalse(MissionUndoSplit.can(mission(state: "shaping", mode: "askFirst"), steps: steps))
        XCTAssertFalse(MissionUndoSplit.can(mission(), steps: [steps[0]]))
    }

    // MARK: The one-step version

    func testTheFirstStartedStepKeepsTheWholePlan() throws {
        let queuedFirst = [step("checkout", 0, ["web"], state: .queued), step("webhooks", 1, ["api"], tab: "W2")]
        XCTAssertEqual(MissionUndoSplit.keeper(mission(), steps: queuedFirst)?.id, "M-webhooks")
        let draft = try MissionUndoSplit.draft(mission(), steps: steps).get()
        XCTAssertEqual(draft.steps.count, 1)
        XCTAssertEqual(draft.steps[0].id, "M-checkout")
        XCTAssertEqual(draft.steps[0].title, "Stripe billing")
        XCTAssertEqual(draft.steps[0].folders, "api/, web/")
        XCTAssertEqual(draft.steps[0].agent, "claude", "same agent and model: it restarts in its own tab")
        XCTAssertNil(draft.steps[0].waitsFor)
        XCTAssertEqual(MissionEdit.problems(draft).first?.words, "One step is not a mission: keep two or more, or Stop")
        XCTAssertTrue(MissionEdit.problems(draft, allowOne: true).isEmpty)
    }

    func testApplyRestartsTheKeeperInItsTabAndStopsTheOthers() throws {
        let draft = try MissionUndoSplit.draft(mission(), steps: steps).get()
        let plan = MissionEdit.plan(original: steps, draft: draft, hasWork: ["M-checkout"], answers: ["M-checkout": .work])
        XCTAssertEqual(plan.acts, [.brief(step: "M-checkout", tab: "W1"), .stop(step: "M-webhooks", tab: "W2")])
        XCTAssertTrue(plan.asks.isEmpty, "Undo split never asks keep or clean: the work is kept")
    }

    func testTooManyFoldersForOneStepIsRefused() {
        let many = (0..<9).map { step("s\($0)", $0, ["f\($0)"], tab: "T\($0)") }
        guard case .failure(.tooManyFolders(9)) = MissionUndoSplit.draft(mission(), steps: many) else { return XCTFail() }
    }

    func testTheTasteNoteIsTheSplitsFolders() {
        XCTAssertEqual(MissionUndoSplit.note(mission(), steps: steps),
                       .init(kind: .undoSplit, project: "P", folders: ["api", "web"]))
    }

    // MARK: Words

    func testTheKeepersBriefNamesWhereTheOthersWorkIs() {
        let words = MissionUndoSplit.briefWords(own: "Build /billing", others: [(steps[1], "Handle checkout.session.completed")])
        XCTAssertTrue(words.hasPrefix("Build /billing"))
        XCTAssertTrue(words.contains("- Webhooks (api): branch coral/m-W2, worktree /wt/W2"))
        XCTAssertTrue(words.contains("  Handle checkout.session.completed"))
        XCTAssertTrue(words.contains("git merge <branch>"))
        XCTAssertEqual(MissionUndoSplit.ownWords(words), "Build /billing")
        XCTAssertNil(MissionUndoSplit.ownWords(MissionUndoSplit.briefWords(own: nil, others: [])))
        XCTAssertEqual(MissionUndoSplit.ownWords("plain"), "plain")
    }

    func testANotStartedStepHasNothingToGather() {
        let words = MissionUndoSplit.briefWords(own: nil, others: [(step("docs", 2, ["docs"], state: .queued), nil)])
        XCTAssertTrue(words.contains("- Docs (docs): not started, nothing to gather"))
    }

    func testTheLeadHearsNotToStartTheStoppedSteps() {
        XCTAssertTrue(MissionUndoSplit.leadNote(keeper: "checkout", started: true).contains("don't start it again"))
        XCTAssertTrue(MissionUndoSplit.leadNote(keeper: "checkout", started: false).contains("Start checkout when it may start"))
    }

    func testTheSplitComingBackRunsAsManyAsCanAtOnce() {
        let s = [MissionShaper.Step(key: "a", scope: ["a"], waitsFor: nil), MissionShaper.Step(key: "b", scope: ["b"], waitsFor: nil),
                 MissionShaper.Step(key: "c", scope: ["c"], waitsFor: "a")]
        XCTAssertEqual(MissionUndoSplit.atOnce(s, maxAgents: 3), 2)
        XCTAssertEqual(MissionUndoSplit.atOnce(s, maxAgents: 1), 1)
    }

    // MARK: Store and card

    private func store() throws -> TerminalDatabase {
        let db = try TerminalDatabase.inMemory()
        try db.writer.write { db in
            try ProjectRecord(id: "P", folder: "/work/P", name: "P", color: 0, pinned: false, position: 0, created: t0).insert(db)
            try mission().record.insert(db)
            for step in steps { try step.record.insert(db) }
        }
        return db
    }

    private func undo(_ db: TerminalDatabase) throws {
        let state = try db.missionToolState()
        let m = state.missions.first { $0.id == "M" }!
        let draft = try MissionUndoSplit.draft(m, steps: state.steps).get()
        let plan = MissionEdit.plan(original: state.steps, draft: draft, hasWork: ["M-checkout"], answers: ["M-checkout": .work])
        try db.writeMissionEdit(draft, plan: plan, seen: MissionEdit.seen(state.steps, mission: "M"), by: .undoSplit,
                                at: t0.addingTimeInterval(60))
        try db.reshape("M", reason: MissionUndoSplit.reason, atOnce: 1, at: t0.addingTimeInterval(60))
    }

    func testAPersonsEditStillCantLeaveOneStep() throws {
        let db = try store()
        let state = try db.missionToolState()
        let draft = try MissionUndoSplit.draft(state.missions[0], steps: state.steps).get()
        let plan = MissionEdit.plan(original: state.steps, draft: draft, hasWork: [], answers: [:])
        XCTAssertThrowsError(try db.writeMissionEdit(draft, plan: plan, seen: MissionEdit.seen(state.steps, mission: "M"),
                                                     by: .person, at: t0))
    }

    func testAfterUndoSplitTheCardSaysOneAgentNowAndFoldsTheStoppedStep() throws {
        let db = try store()
        try undo(db)
        let state = try db.missionToolState()
        XCTAssertEqual(state.steps.map(\.id), ["M-checkout"])
        XCTAssertEqual(state.steps[0].record.scope, ["api", "web"])
        XCTAssertEqual(state.steps[0].record.tabID, "W1", "it restarts in its own tab")
        XCTAssertEqual(state.missions[0].atOnce, 1)
        let previous = try XCTUnwrap(db.previousVersions(["M"])["M"])
        XCTAssertEqual(previous.by, .undoSplit)
        let card = MissionLiveContent(mission: state.missions[0], steps: state.steps, previous: previous)
        XCTAssertEqual(card.header, "Undid the split")
        XCTAssertEqual(card.shape, "One agent now")
        XCTAssertEqual(card.reason, "Claude Code took the whole plan and gathers the work of Webhooks")
        XCTAssertEqual(card.rows.map(\.title), ["Stripe billing", "Webhooks", "Land"])
        XCTAssertEqual(card.rows[0].note, "api/ and web/")
        XCTAssertEqual(card.rows[1].note, "api/")
        XCTAssertTrue(card.rows[1].stopped)
        XCTAssertEqual(card.rows[1].number, 2)
        XCTAssertEqual(card.rows[2].number, 3, "Land comes after the stopped step")
        XCTAssertEqual(card.rows[0].marks, [], "no renamed or was-folder tags: the line says what happened")
        XCTAssertEqual(card.change?.applied, "Split undone")
        XCTAssertEqual(card.change?.outcome, "Coral will remember this")
        XCTAssertFalse(card.canUndoSplit)
        XCTAssertTrue(card.canEdit, "Undo changes brings the split back")
    }

    func testUndoChangesBringsTheSplitBack() throws {
        let db = try store()
        try undo(db)
        let previous = try XCTUnwrap(db.previousVersions(["M"])["M"])
        var state = try db.missionToolState()
        let draft = MissionChange.draft(previous.steps, mission: state.missions[0], steps: state.steps)
        let plan = MissionEdit.plan(original: state.steps, draft: draft, hasWork: ["M-checkout"], answers: ["M-checkout": .work])
        try db.writeMissionEdit(draft, plan: plan, seen: MissionEdit.seen(state.steps, mission: "M"), by: .undo,
                                at: t0.addingTimeInterval(120))
        state = try db.missionToolState()
        XCTAssertEqual(state.steps.map(\.id).sorted(), ["M-checkout", "M-webhooks"])
        XCTAssertEqual(state.steps.first { $0.id == "M-checkout" }?.record.scope, ["web"])
    }

    /// The person's pick (2026-12-17): the card can say the limit needs usage access, so it marks which fact is the limit.
    func testTheCardKnowsWhichFactIsTheSpendLimit() {
        var m = mission()
        m.record.spendLimit = 20
        let card = MissionLiveContent(mission: m, steps: steps)
        XCTAssertEqual(card.limitFact, "Within your limit: 20% per mission")
        XCTAssertTrue(card.facts.contains(card.limitFact!))
        XCTAssertNil(MissionLiveContent(mission: mission(), steps: steps).limitFact)
    }
}
#endif
