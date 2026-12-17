#if MISSIONS
import GRDB
import XCTest
@testable import CoralTerminal

/// MS3.3: the edit form's draft, its live checks, what changed, and what Apply does to each step's agent.
final class MissionEditTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_797_000_000)

    private var mission: Mission {
        try! Mission(MissionRecord(id: "M", projectID: "P", title: "Stripe billing", state: "running", shape: "split",
                                   leadTab: "L", maxAgents: 3, created: t0, updated: t0, atOnce: 2))
    }

    private func step(_ key: String, _ state: StepState, _ position: Int, _ scope: [String], agent: String = "claude",
                      model: String? = nil, tab: String? = nil, worktree: String? = nil, waits: String? = nil) -> MissionStep {
        var record = MissionStepRecord(id: "M-\(key)", missionID: "M", position: position, title: key.capitalized,
                                       state: state.rawValue, scope: scope, agent: agent, model: model, tabID: tab,
                                       worktree: worktree, created: t0, updated: t0)
        record.waitsFor = waits.map { "M-\($0)" }
        return try! MissionStep(record)
    }

    private var steps: [MissionStep] {
        [step("checkout", .running, 0, ["web"], model: "opus", tab: "W1", worktree: "/wt/checkout"),
         step("webhooks", .running, 1, ["api/"], agent: "codex", tab: "W2", worktree: "/wt/webhooks"),
         step("review", .queued, 2, ["docs"], waits: "webhooks")]
    }

    private func draft() -> MissionEdit.Draft { MissionEdit.draft(mission: mission, steps: steps) }

    // MARK: Draft

    func testTheDraftIsThePlanAsItIs() {
        let d = draft()
        XCTAssertEqual(d.steps.map(\.key), ["checkout", "webhooks", "review"])
        XCTAssertEqual(d.steps.map(\.folders), ["web/", "api/", "docs/"])
        XCTAssertEqual(d.steps[2].waitsFor, "M-webhooks")
        XCTAssertEqual(d.planVersion, 1)
        XCTAssertTrue(MissionEdit.problems(d).isEmpty)
        XCTAssertFalse(MissionEdit.isEdited(original: steps, draft: d))
    }

    func testFoldersAreReadFromWhatIsTyped() {
        XCTAssertEqual(MissionEdit.scope("api/, db/ "), ["api", "db"])
        XCTAssertEqual(MissionEdit.scope("web/src/  lib"), ["web/src", "lib"])
        XCTAssertEqual(MissionEdit.scope("./"), ["."])
        XCTAssertEqual(MissionEdit.scope(" , "), [])
    }

    // MARK: Checks

    func testOverlappingFoldersAreCaughtAsTheyAreTyped() {
        var d = draft()
        d.steps[1].folders = "web/lib"
        XCTAssertEqual(MissionEdit.problems(d), [.init(rows: [1, 2], words: "Steps 1 and 2 both change web/: make them one step")])
        d.steps[1].folders = "."
        XCTAssertEqual(MissionEdit.problems(d).first?.words, "Steps 1 and 2 both change the whole project: make them one step")
    }

    func testAWaitsForLoopIsCaughtOnceWithEveryStepInIt() {
        var d = draft()
        d.steps[1].waitsFor = "M-review"
        XCTAssertEqual(MissionEdit.problems(d), [.init(rows: [2, 3], words: "Steps 2 and 3 wait for each other in a loop")])
        d.steps[0].waitsFor = "M-checkout"
        XCTAssertTrue(MissionEdit.problems(d).contains(.init(rows: [1], words: "Step 1 can't wait for itself")))
    }

    func testAThreeStepLoopNamesAllThree() {
        var d = draft()
        d.steps[0].waitsFor = "M-review"
        d.steps[1].waitsFor = "M-checkout"
        XCTAssertEqual(MissionEdit.problems(d), [.init(rows: [1, 2, 3], words: "Steps 1, 2 and 3 wait for each other in a loop")])
    }

    func testAChainIntoALoopReportsOnlyTheLoop() {
        var d = draft()
        d.steps[0].waitsFor = "M-webhooks"
        d.steps[1].waitsFor = "M-review"
        d.steps[2].waitsFor = "M-webhooks"
        XCTAssertEqual(MissionEdit.problems(d).map(\.rows), [[2, 3]])
    }

    func testWaitingForADroppedStepIsCaught() {
        var d = draft()
        d.steps.remove(at: 1)
        XCTAssertEqual(MissionEdit.problems(d), [.init(rows: [2], words: "Step 2 waits for a step that's gone")])
    }

    func testFieldsNeedATitleAndAFolderInsideTheProject() {
        var d = draft()
        d.steps[0].title = "  "
        d.steps[1].folders = "../secrets"
        d.steps[2].folders = ""
        XCTAssertEqual(MissionEdit.problems(d).map(\.words), [
            "Step 1 needs a title", "../secrets isn't a folder in the project", "Step 3 needs a folder",
        ])
        d.steps[1].folders = "/etc"
        XCTAssertEqual(MissionEdit.problems(d)[1].words, "/etc isn't a folder in the project")
    }

    func testOneStepIsNotAMission() {
        var d = draft()
        d.steps = [d.steps[0]]
        XCTAssertEqual(MissionEdit.problems(d).map(\.words), ["One step is not a mission: keep two or more, or Stop"])
    }

    func testAPlanThatPassesTheFormPassesTheLeadsOwnChecks() throws {
        var d = draft()
        d.steps.append(.init(id: "new-1", key: MissionEdit.newKey(title: "Emails", taken: Set(d.steps.map(\.key))),
                             isNew: true, title: "Emails", folders: "mail/", agent: "codex", waitsFor: "M-checkout"))
        XCTAssertTrue(MissionEdit.problems(d).isEmpty)
        let json = String(decoding: try JSONEncoder().encode(MissionEdit.faceSteps(d)), as: UTF8.self)
        guard case .success(let parsed) = FaceMission.steps(json) else { return XCTFail("the lead's checks refused it") }
        XCTAssertEqual(parsed.last?.waitsFor, "checkout")
    }

    // MARK: What changed

    func testOnlyTitleFoldersAgentAndModelRestartAStep() {
        var d = draft()
        d.steps.swapAt(0, 1)              // order: no restart
        d.steps[2].waitsFor = nil         // waits-for: no restart
        XCTAssertTrue(MissionEdit.isEdited(original: steps, draft: d))
        XCTAssertEqual(Set(MissionEdit.changes(original: steps, draft: d).values), [.same])
        d.steps[0].model = "gpt-5.5"
        XCTAssertEqual(MissionEdit.changes(original: steps, draft: d)["M-webhooks"], .changed)
        d.steps[1].folders = "web"        // same folder, typed without the slash
        XCTAssertEqual(MissionEdit.changes(original: steps, draft: d)["M-checkout"], .same)
    }

    func testAddedAndRemovedSteps() {
        var d = draft()
        d.steps.remove(at: 2)
        d.steps.append(.init(id: "new-1", key: "emails", isNew: true, title: "Emails", folders: "mail", agent: "claude"))
        let changes = MissionEdit.changes(original: steps, draft: d)
        XCTAssertEqual(changes["M-review"], .removed)
        XCTAssertEqual(changes["new-1"], .added)
    }

    // MARK: Apply

    func testEditingOneStepLeavesTheOthersRunning() {
        var d = draft()
        d.steps[0].title = "Checkout page with taxes"
        let plan = MissionEdit.plan(original: steps, draft: d, hasWork: [], answers: [:])
        XCTAssertEqual(plan, .init(acts: [.brief(step: "M-checkout", tab: "W1")], asks: []))
    }

    func testAChangedStepWithWorkWaitsForThePersonsAnswer() {
        var d = draft()
        d.steps[0].title = "Checkout page with taxes"
        let asked = MissionEdit.plan(original: steps, draft: d, hasWork: ["M-checkout"], answers: [:])
        XCTAssertEqual(asked, .init(acts: [], asks: ["M-checkout"]))
        let kept = MissionEdit.plan(original: steps, draft: d, hasWork: ["M-checkout"], answers: ["M-checkout": .work])
        XCTAssertEqual(kept.acts, [.brief(step: "M-checkout", tab: "W1")])
        let clean = MissionEdit.plan(original: steps, draft: d, hasWork: ["M-checkout"], answers: ["M-checkout": .clean])
        XCTAssertEqual(clean.acts, [.fresh(step: "M-checkout", tab: "W1")])
    }

    func testAnotherAgentOrModelStartsANewAgentInTheSameWorktree() {
        var d = draft()
        d.steps[1].agent = "claude"
        XCTAssertEqual(MissionEdit.plan(original: steps, draft: d, hasWork: [], answers: [:]).acts,
                       [.newAgent(step: "M-webhooks", tab: "W2", folder: "/wt/webhooks")])
    }

    func testAQueuedStepIsOnlyRewrittenAndADroppedOneStops() {
        var d = draft()
        d.steps[2].title = "Review both"
        XCTAssertEqual(MissionEdit.plan(original: steps, draft: d, hasWork: [], answers: [:]), .init())
        d.steps.remove(at: 1)
        d.steps[1].waitsFor = nil
        XCTAssertEqual(MissionEdit.plan(original: steps, draft: d, hasWork: ["M-webhooks"], answers: [:]).acts,
                       [.stop(step: "M-webhooks", tab: "W2")])
    }

    // MARK: Words

    func testNewKeysAreShortUniqueAndSafe() {
        XCTAssertEqual(MissionEdit.newKey(title: "Add e-mails & receipts!", taken: []), "add-e-mails-r")
        XCTAssertEqual(MissionEdit.newKey(title: "Emails", taken: ["emails"]), "emails-2")
        XCTAssertEqual(MissionEdit.newKey(title: "שלום", taken: []), "step")
        XCTAssertTrue(FaceMission.isKey(MissionEdit.newKey(title: String(repeating: "x", count: 99), taken: [])))
    }

    func testTheRestartNoteSaysWhatChangedAndWhereTheWorkIs() {
        var d = draft()
        d.steps[0].title = "Checkout with taxes"
        d.steps[0].folders = "web, lib/tax"
        let note = MissionEdit.restartNote(old: steps[0], new: d.steps[0], keptWork: true)
        XCTAssertTrue(note.hasPrefix("The person changed this step in Coral: its title, from \"Checkout\" to \"Checkout with taxes\" and its folders, from web to web, lib/tax."))
        XCTAssertTrue(note.contains("git status and git log"))
        XCTAssertFalse(MissionEdit.restartNote(old: steps[0], new: d.steps[0], keptWork: false).contains("git log"))
    }

    func testARestartedStepsTabFollowsItsNewTitleUnlessThePersonNamedIt() {
        XCTAssertEqual(MissionEdit.tabTitle(current: "GET /loans endpoint", old: "GET /loans endpoint", new: "with paging"),
                       "with paging")
        XCTAssertNil(MissionEdit.tabTitle(current: "My loans tab", old: "GET /loans endpoint", new: "with paging"))
        XCTAssertNil(MissionEdit.tabTitle(current: "Same", old: "Same", new: "Same"))
    }

    func testTheLeadHearsWhatThePersonChanged() {
        var d = draft()
        d.steps[0].title = "Checkout with taxes"
        d.steps.append(.init(id: "new-1", key: "emails", isNew: true, title: "Emails", folders: "mail", agent: "claude"))
        let note = MissionEdit.leadNote(changes: MissionEdit.changes(original: steps, draft: d), draft: d, restarted: 1)
        XCTAssertEqual(note, "The person edited the plan in Coral: changed checkout; added emails. Coral restarted that "
                       + "step's agent; don't start it again. Read mission_status for the plan as it is now, and start "
                       + "the new steps when they may start.")
    }

    // MARK: Store

    /// A store with the mission and its steps as `steps` has them, links included.
    private func store() throws -> TerminalDatabase {
        let db = try TerminalDatabase.inMemory()
        try db.writer.write { db in
            try ProjectRecord(id: "P", folder: "/work/P", name: "P", color: 0, pinned: false, position: 0, created: t0).insert(db)
            try mission.record.insert(db)
            for step in steps { try step.record.insert(db) }
            try db.execute(sql: "INSERT INTO mission_link (step_id, waits_for) VALUES ('M-review', 'M-webhooks')")
        }
        return db
    }

    private func apply(_ db: TerminalDatabase, _ d: MissionEdit.Draft, hasWork: Set<String> = [],
                       answers: [String: MissionEdit.Keep] = [:]) throws -> MissionEdit.Plan {
        let state = try db.missionToolState()
        let plan = MissionEdit.plan(original: state.steps, draft: d, hasWork: hasWork, answers: answers)
        try db.writeMissionEdit(d, plan: plan, seen: MissionEdit.seen(state.steps, mission: "M"), at: t0.addingTimeInterval(60))
        return plan
    }

    func testApplyRewritesOnlyWhatChangedAndKeepsTheOthersRunning() throws {
        let db = try store()
        var d = draft()
        d.steps[0].title = "Checkout with taxes"
        d.steps.append(.init(id: "new-1", key: "emails", isNew: true, title: "Emails", folders: "mail/", agent: "codex",
                             waitsFor: "M-checkout"))
        let plan = try apply(db, d)
        XCTAssertEqual(plan.acts, [.brief(step: "M-checkout", tab: "W1")])
        let after = try db.missionToolState()
        let steps = after.steps.sorted { $0.record.position < $1.record.position }
        XCTAssertEqual(steps.map(\.id), ["M-checkout", "M-webhooks", "M-review", "M-emails"])
        XCTAssertEqual(steps.map(\.state), [.running, .running, .queued, .queued])
        XCTAssertEqual(steps.map(\.record.tabID), ["W1", "W2", nil, nil])
        XCTAssertEqual(steps[0].record.title, "Checkout with taxes")
        XCTAssertEqual(steps[3].waitsFor, "M-checkout")
        XCTAssertEqual(steps[2].waitsFor, "M-webhooks")
        XCTAssertEqual(after.missions.first?.record.planVersion, 2)
        XCTAssertEqual(steps.map(\.record.planVersion), [2, 1, 1, 2])
        XCTAssertEqual(try db.missionActivity("M").last?.kind, .missionEdit)
    }

    func testANewAgentOrACleanStartHoldsTheStepWithNoTab() throws {
        let db = try store()
        var d = draft()
        d.steps[0].title = "Checkout with taxes"
        d.steps[1].agent = "claude"
        let plan = try apply(db, d, hasWork: ["M-checkout"], answers: ["M-checkout": .clean])
        XCTAssertEqual(plan.acts, [.fresh(step: "M-checkout", tab: "W1"),
                                   .newAgent(step: "M-webhooks", tab: "W2", folder: "/wt/webhooks")])
        let steps = try db.missionToolState().steps.sorted { $0.record.position < $1.record.position }
        XCTAssertEqual(steps.map(\.state), [.running, .running, .queued])
        XCTAssertEqual(steps.map(\.record.tabID), [nil, nil, nil])
        XCTAssertNil(steps[0].record.worktree, "a clean start gets a fresh worktree")
        XCTAssertEqual(steps[1].record.worktree, "/wt/webhooks", "a new agent keeps the step's work")
    }

    func testADroppedStepGoesWithItsLinks() throws {
        let db = try store()
        var d = draft()
        d.steps.remove(at: 1)
        d.steps[1].waitsFor = "M-checkout"
        let plan = try apply(db, d)
        XCTAssertEqual(plan.acts, [.stop(step: "M-webhooks", tab: "W2")])
        let steps = try db.missionToolState().steps
        XCTAssertEqual(Set(steps.map(\.id)), ["M-checkout", "M-review"])
        XCTAssertEqual(steps.first { $0.id == "M-review" }?.waitsFor, "M-checkout")
        let links = try db.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM mission_link") }
        XCTAssertEqual(links, 1)
    }

    func testApplyIsRefusedWhenThePlanOrAStepMovedMeanwhile() throws {
        let db = try store()
        var d = draft()
        d.steps[2].title = "Review both"
        let state = try db.missionToolState()
        let plan = MissionEdit.plan(original: state.steps, draft: d, hasWork: [], answers: [:])
        let seen = MissionEdit.seen(state.steps, mission: "M")
        // The lead starts the queued step while the form is open.
        try db.writer.write { try $0.execute(sql: "UPDATE mission_step SET state = 'running', tab_id = 'W3' WHERE id = 'M-review'") }
        XCTAssertThrowsError(try db.writeMissionEdit(d, plan: plan, seen: seen, at: t0)) {
            XCTAssertEqual($0 as? MissionEditError, .stepsMoved)
        }
        var old = d
        old.planVersion = 0
        XCTAssertThrowsError(try db.writeMissionEdit(old, plan: plan, seen: seen, at: t0)) {
            XCTAssertEqual($0 as? MissionEditError, .planChanged)
        }
    }

    func testApplyRefusesWhatTheFormRefusesAndAHeldMission() throws {
        let db = try store()
        var d = draft()
        d.steps[1].folders = "web"
        XCTAssertThrowsError(try apply(db, d)) {
            XCTAssertEqual($0 as? MissionEditError, .refused("Steps 1 and 2 both change web/: make them one step"))
        }
        var asked = draft()
        asked.steps[0].title = "Changed"
        XCTAssertThrowsError(try apply(db, asked, hasWork: ["M-checkout"])) {
            XCTAssertEqual($0 as? MissionEditError, .refused("A changed step still needs your answer"))
        }
        try db.writer.write { try $0.execute(sql: "UPDATE mission SET state = 'stopped'") }
        XCTAssertThrowsError(try apply(db, draft())) { XCTAssertEqual($0 as? MissionEditError, .notEditable("stopped")) }
        XCTAssertEqual(try db.missionToolState().missions.first?.record.planVersion, 1, "nothing written")
    }

    /// The MS3 audit: a failed step the plan changes starts again through start_step (agents at once, budget), not as
    /// a restart.
    func testAChangedFailedStepIsNotRestarted() {
        let all = [step("checkout", .failed, 0, ["web"], tab: "W1", worktree: "/wt/checkout"),
                   step("webhooks", .running, 1, ["api/"], agent: "codex", tab: "W2", worktree: "/wt/webhooks")]
        var d = MissionEdit.draft(mission: mission, steps: all)
        d.steps[0].title = "Checkout again"
        XCTAssertEqual(MissionEdit.plan(original: all, draft: d, hasWork: [], answers: [:]), MissionEdit.Plan())
    }
}
#endif
