#if MISSIONS
import GRDB
import XCTest
@testable import CoralTerminal

/// MS1.4: the app is killed right after each mission transition; the next launch recovers to the right state.
final class MissionRecoveryTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_797_000_000)
    private let lock = LockKey(repo: "/work/P", target: "main")

    private func tempFile() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mission-recovery-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder.appendingPathComponent("terminal.sqlite")
    }

    /// The app's last act before it died: the mission moved `from` → `to`, with its step at work in tab W under lead
    /// tab L, and a landing record when it was landing. Written to a file, then the process "dies": nothing is tidied.
    private func killedAfter(_ from: MissionState, _ to: MissionState, file: URL) throws {
        let db = try TerminalDatabase(fileURL: file)
        try db.writer.write { db in
            try ProjectRecord(id: "P", folder: "/work/P", name: "P", color: 0, pinned: false, position: 0, created: t0).insert(db)
            try MissionRecord(id: "M", projectID: "P", title: "Stripe billing", state: from.rawValue, shape: "split",
                              leadTab: "L", created: t0, updated: t0).insert(db)
            try MissionStepRecord(id: "S", missionID: "M", position: 0, title: "Checkout",
                                  state: to == .landed ? "done" : "running", tabID: "W", created: t0, updated: t0).insert(db)
        }
        try db.moveMission("M", to: to, at: t0.addingTimeInterval(1))
        if to == .landing {
            try db.writer.write { db in
                try MissionLockRecord(repo: lock.repo, target: lock.target, missionID: "M", stepID: "S", phase: "check",
                                      taken: t0).insert(db)
            }
        }
    }

    /// Where a mission must be after the next launch, by the state it was killed in.
    private func expected(_ state: MissionState, agentsLive: Bool) -> (state: MissionState, resume: MissionState?) {
        switch state {
        case .shaping, .running, .reviewing: agentsLive ? (state, nil) : (.interrupted, state)
        case .landing: (.interrupted, .ready)
        case .paused, .ready, .landed, .stopped, .interrupted: (state, nil)
        }
    }

    func testAKillAfterEveryTransitionRecoversToTheRightState() throws {
        var cases = 0
        for from in MissionState.allCases {
            for to in MissionState.moves[from] ?? [] {
                for agentsLive in [false, true] {
                    cases += 1
                    let label = "\(from) → \(to), agents \(agentsLive ? "live" : "gone")"
                    let file = tempFile()
                    try killedAfter(from, to, file: file)

                    let next = try TerminalDatabase(fileURL: file)  // the next launch
                    let plan = try next.recoverMissions(liveTabs: agentsLive ? ["L", "W"] : [], at: t0.addingTimeInterval(9))
                    let mission = try XCTUnwrap(next.missionSummaries().first?.mission, label)
                    let want = expected(to, agentsLive: agentsLive)
                    XCTAssertEqual(mission.state, want.state.rawValue, label)
                    XCTAssertEqual(mission.resumeState, want.resume?.rawValue, label)

                    let step = try XCTUnwrap(next.missionSteps("M").first, label)
                    let stepWant = to == .landed ? "done" : (agentsLive ? "running" : "queued")
                    XCTAssertEqual(step.state, stepWant, label)

                    let acts = try next.missionActivity("M").map(\.kind)
                    XCTAssertEqual(acts.filter { $0 == .missionInterrupt }.count, want.state == .interrupted && to != .interrupted ? 1 : 0, label)
                    XCTAssertEqual(acts.filter { $0 == .missionLock }.count, to == .landing ? 1 : 0, "\(label): the lock is logged")
                    XCTAssertEqual(try next.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM mission_lock") }, 0,
                                   "\(label): no landing record outlives its owner")

                    // A second launch finds nothing left to do.
                    XCTAssertTrue(try next.recoverMissions(liveTabs: agentsLive ? ["L", "W"] : []).isEmpty, label)
                    try next.close()
                }
            }
        }
        XCTAssertEqual(cases, MissionState.moves.values.map(\.count).reduce(0, +) * 2)
    }

    func testALandingThatStillHoldsItsLockIsLeftAlone() throws {
        let file = tempFile()
        try killedAfter(.ready, .landing, file: file)
        let next = try TerminalDatabase(fileURL: file)
        XCTAssertTrue(try next.recoverMissions(liveTabs: ["L", "W"], heldLocks: [lock]).isEmpty)
        XCTAssertEqual(try next.missionSummaries().first?.mission.state, "landing")
        try next.close()
    }

    func testResumeGoesBackToWhereItWasAndOnlyFromInterrupted() throws {
        let file = tempFile()
        try killedAfter(.running, .reviewing, file: file)
        let next = try TerminalDatabase(fileURL: file)
        try next.recoverMissions(liveTabs: [])
        XCTAssertEqual(try next.resumeMission("M").state, .reviewing)
        XCTAssertNil(try next.missionSummaries().first?.mission.resumeState)
        XCTAssertThrowsError(try next.resumeMission("M"), "only an Interrupted mission resumes")
        try next.close()
    }

    func testAMissionWithNoLeadIsntInterruptedForLackingOne() throws {
        let db = try TerminalDatabase.inMemory()
        try db.writer.write { db in
            try ProjectRecord(id: "P", folder: "/work/P", name: "P", color: 0, pinned: false, position: 0, created: t0).insert(db)
            try MissionRecord(id: "M", projectID: "P", title: "Run the plan", state: "running", shape: "plan",
                              created: t0, updated: t0).insert(db)
            try MissionStepRecord(id: "S", missionID: "M", position: 0, title: "Chunk 1", state: "running", tabID: "W",
                                  created: t0, updated: t0).insert(db)
        }
        for _ in 0..<3 { XCTAssertTrue(try db.recoverMissions(liveTabs: ["W"]).isEmpty, "every launch: nothing to do") }
        XCTAssertEqual(try db.missionSummaries().first?.mission.state, "running")
    }

    func testRequeuedStepsMoveTheirMissionUpAndEachRepoLockIsLogged() throws {
        let db = try TerminalDatabase.inMemory()
        let later = t0.addingTimeInterval(500)
        try db.writer.write { db in
            try ProjectRecord(id: "P", folder: "/work/P", name: "P", color: 0, pinned: false, position: 0, created: t0).insert(db)
            try MissionRecord(id: "M", projectID: "P", title: "Billing", state: "paused", shape: "split", leadTab: "L",
                              created: t0, updated: t0).insert(db)
            try MissionStepRecord(id: "S", missionID: "M", position: 0, title: "Checkout", state: "running", tabID: "W",
                                  created: t0, updated: t0).insert(db)
            for repo in ["/work/A", "/work/B"] {
                try MissionLockRecord(repo: repo, target: "main", missionID: "M", phase: "check", taken: t0).insert(db)
            }
        }
        let plan = try db.recoverMissions(liveTabs: ["L"], at: later)
        XCTAssertEqual(plan.requeue, ["S"])
        XCTAssertTrue(plan.interrupt.isEmpty, "a paused mission stays paused")
        let mission = try XCTUnwrap(db.missionSummaries().first?.mission)
        XCTAssertEqual(mission.state, "paused")
        XCTAssertEqual(mission.updated, later, "the sidebar sees it changed")
        let locks = try db.missionActivity("M").filter { $0.kind == .missionLock }.map(\.detail)
        XCTAssertEqual(locks, [#"{"event":"recovered","repo":"/work/A","target":"main"}"#,
                               #"{"event":"recovered","repo":"/work/B","target":"main"}"#])
    }

    func testResumeIsJournaledAndNeverLeadsIntoALanding() throws {
        let file = tempFile()
        try killedAfter(.ready, .landing, file: file)
        let next = try TerminalDatabase(fileURL: file)
        try next.recoverMissions(liveTabs: [])
        XCTAssertEqual(try next.resumeMission("M").state, .ready, "the person lands again")
        XCTAssertEqual(try next.missionActivity("M").last?.detail, #"{"to":"ready"}"#)
        // A row that says otherwise (tampered, or a bug) can't take Resume into Landing or Landed.
        for bad in ["landing", "landed"] {
            try next.writer.write { try $0.execute(sql: "UPDATE mission SET state = 'interrupted', resume_state = ? WHERE id = 'M'", arguments: [bad]) }
            XCTAssertThrowsError(try next.resumeMission("M"), bad)
            XCTAssertEqual(try next.missionSummaries().first?.mission.state, "interrupted", bad)
        }
        try next.close()
    }

    func testThePlanIsPure() {
        func mission(_ id: String, _ state: MissionState, lead: String?) -> Mission {
            try! Mission(MissionRecord(id: id, projectID: "P", title: "", state: state.rawValue, shape: "split",
                                       leadTab: lead, created: t0, updated: t0))
        }
        func step(_ id: String, _ mission: String, _ state: StepState, tab: String?) -> MissionStep {
            try! MissionStep(MissionStepRecord(id: id, missionID: mission, position: 0, title: "", state: state.rawValue,
                                               tabID: tab, created: t0, updated: t0))
        }
        let plan = MissionRecovery.plan(
            missions: [mission("A", .running, lead: "LA"), mission("B", .paused, lead: "LB"), mission("C", .running, lead: "LC")],
            steps: [step("A1", "A", .needsYou, tab: "gone"), step("A2", "A", .running, tab: "here"),
                    step("B1", "B", .running, tab: nil), step("C1", "C", .running, tab: "here")],
            locks: [], liveTabs: ["LA", "LB", "LC", "here"], heldLocks: [])
        XCTAssertEqual(plan.requeue, ["A1", "B1"], "an ask whose agent is gone waits again; a step with no tab too")
        XCTAssertEqual(plan.interrupt, [.init(mission: "A", from: .running, resume: .running, stepsRequeued: 1)],
                       "a paused mission stays paused; one with every agent alive is left alone")
    }
}
#endif
