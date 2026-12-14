#if MISSIONS
import GRDB
import XCTest
@testable import CoralTerminal

/// MS1.2: every pair of states, for missions, steps and board cards, against a table written out here on its own
/// (not read from the code), and the store refusing what the model refuses.
final class MissionStatesTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_797_000_000)

    /// Rows are from, columns are to, in `allCases` order; `x` is allowed, `.` refused.
    private func grid(_ text: String) -> [[Bool]] {
        text.split(separator: "\n").map { line in
            line.split(separator: "|")[1].filter { $0 == "x" || $0 == "." }.map { $0 == "x" }
        }
    }

    func testEveryPairOfMissionStates() throws {
        //                to: shaping running paused reviewing ready landing landed stopped interrupted
        let expected = grid("""
            shaping     | .  x  .  .  .  .  .  x  x
            running     | .  .  x  x  x  .  .  x  x
            paused      | .  x  .  .  .  .  .  x  x
            reviewing   | .  x  x  .  x  .  .  x  x
            ready       | .  x  .  .  .  x  .  x  .
            landing     | .  .  .  .  .  .  x  x  x
            landed      | .  .  .  .  .  .  .  .  .
            stopped     | .  x  .  .  x  .  .  .  .
            interrupted | x  x  x  x  x  .  .  x  .
            """)
        let states = MissionState.allCases
        XCTAssertEqual(states.map(\.rawValue), ["shaping", "running", "paused", "reviewing", "ready", "landing",
                                                "landed", "stopped", "interrupted"])
        XCTAssertEqual(expected.count, states.count)
        for (i, from) in states.enumerated() {
            XCTAssertEqual(expected[i].count, states.count)
            for (j, to) in states.enumerated() {
                XCTAssertEqual(from.canMove(to: to), expected[i][j], "\(from) → \(to)")
                if expected[i][j] {
                    XCTAssertEqual(try from.moved(to: to), to)
                } else {
                    XCTAssertThrowsError(try from.moved(to: to)) { error in
                        XCTAssertEqual(error as? MissionError, .illegalMove(from: from.rawValue, to: to.rawValue))
                    }
                }
            }
        }
        XCTAssertEqual(states.filter(\.isFinal), [.landed], "only Landed is final")
    }

    func testEveryPairOfStepStates() throws {
        //             to: queued running needsYou review done failed
        let expected = grid("""
            queued   | .  x  .  .  .  x
            running  | x  .  x  x  x  x
            needsYou | x  x  .  .  .  x
            review   | x  x  x  .  x  x
            done     | x  x  .  .  .  .
            failed   | x  x  .  .  .  .
            """)
        let states = StepState.allCases
        XCTAssertEqual(states.map(\.rawValue), ["queued", "running", "needsYou", "review", "done", "failed"])
        for (i, from) in states.enumerated() {
            for (j, to) in states.enumerated() {
                XCTAssertEqual(from.canMove(to: to), expected[i][j], "\(from) → \(to)")
                XCTAssertEqual((try? from.moved(to: to)) != nil, expected[i][j], "\(from) → \(to)")
            }
        }
    }

    func testEveryPairOfLanesForThePersonAndForCoral() throws {
        //            to: backlog todo now review done
        let person = grid("""
            backlog | .  x  .  .  .
            todo    | x  .  .  .  .
            now     | x  .  .  .  .
            review  | x  .  .  .  .
            done    | .  .  .  .  .
            """)
        let coral = grid("""
            backlog | .  .  .  .  .
            todo    | .  .  x  .  .
            now     | .  x  .  x  x
            review  | .  .  x  .  x
            done    | .  .  .  .  .
            """)
        let lanes = CardLane.allCases
        XCTAssertEqual(lanes.map(\.rawValue), ["backlog", "todo", "now", "review", "done"])
        for (mover, expected) in [(CardLane.Mover.person, person), (.coral, coral)] {
            for (i, from) in lanes.enumerated() {
                for (j, to) in lanes.enumerated() {
                    XCTAssertEqual(from.canMove(to: to, by: mover), expected[i][j], "\(mover): \(from) → \(to)")
                    XCTAssertEqual((try? from.moved(to: to, by: mover)) != nil, expected[i][j], "\(mover): \(from) → \(to)")
                }
            }
        }
    }

    // MARK: The store

    private func store() throws -> TerminalDatabase {
        let db = try TerminalDatabase.inMemory()
        try db.writer.write { db in
            try ProjectRecord(id: "P", folder: "/work/P", name: "P", color: 0, pinned: false, position: 0, created: t0).insert(db)
            try MissionRecord(id: "M", projectID: "P", title: "Stripe billing", state: "shaping", shape: "split",
                              created: t0, updated: t0).insert(db)
            try MissionStepRecord(id: "S", missionID: "M", position: 0, title: "Checkout", state: "queued",
                                  created: t0, updated: t0).insert(db)
            try MissionCardRecord(id: "C", projectID: "P", missionID: "M", lane: "backlog", position: 0,
                                  title: "Checkout", origin: "github", created: t0, updated: t0).insert(db)
        }
        return db
    }

    func testTheStoreWritesLegalMovesAndRefusesTheRest() throws {
        let db = try store()
        let t1 = t0.addingTimeInterval(10)
        XCTAssertEqual(try db.moveMission("M", to: .running, at: t1).state, .running)
        XCTAssertThrowsError(try db.moveMission("M", to: .landed)) {
            XCTAssertEqual($0 as? MissionError, .illegalMove(from: "running", to: "landed"))
        }
        XCTAssertEqual(try db.missionSummaries().first?.mission.state, "running", "a refused move writes nothing")
        XCTAssertEqual(try db.missionSummaries().first?.mission.updated, t1)

        let t2 = t0.addingTimeInterval(20)
        let running = try db.moveStep("S", to: .running, at: t2)
        XCTAssertEqual(running.record.started, t2)
        XCTAssertNil(running.record.ended)
        XCTAssertEqual(try db.missionSummaries().first?.mission.updated, t2, "a step's move moves its mission's time")
        XCTAssertThrowsError(try db.moveStep("S", to: .running))
        let t3 = t0.addingTimeInterval(30)
        XCTAssertEqual(try db.moveStep("S", to: .done, at: t3).record.ended, t3)
        XCTAssertNil(try db.moveStep("S", to: .running, at: t3.addingTimeInterval(1)).record.ended, "a send-back reopens it")
        XCTAssertEqual(try db.missionSteps("M").first?.started, t2, "started stays the first start")

        for state in [MissionState.ready, .landing, .landed] { try db.moveMission("M", to: state) }
        XCTAssertNotNil(try db.missionSummaries().first?.mission.ended, "Landed is final and ends the mission")
        for state in MissionState.allCases {
            XCTAssertThrowsError(try db.moveMission("M", to: state), "nothing leaves Landed")
        }
        XCTAssertThrowsError(try db.moveMission("nope", to: .running)) {
            XCTAssertEqual($0 as? MissionError, .notFound("nope"))
        }
    }

    func testOnlyThePersonTakesACardOutOfBacklogAndOnlyCoralPutsOneInDone() throws {
        let db = try store()
        XCTAssertThrowsError(try db.moveCard("C", to: .todo, by: .coral, position: 0), "Coral never picks from Backlog")
        XCTAssertEqual(try db.moveCard("C", to: .todo, by: .person, position: 1).lane, .todo)
        XCTAssertThrowsError(try db.moveCard("C", to: .now, by: .person, position: 0))
        XCTAssertEqual(try db.moveCard("C", to: .now, by: .coral, position: 0).lane, .now)
        XCTAssertThrowsError(try db.moveCard("C", to: .done, by: .person, position: 0), "only a landing is Done")
        XCTAssertEqual(try db.moveCard("C", to: .done, by: .coral, position: 0).lane, .done)
    }

    func testAWordThisVersionDoesntKnowIsRefusedNotGuessed() throws {
        let db = try store()
        try db.writer.write { try $0.execute(sql: "UPDATE mission SET state = 'teleporting' WHERE id = 'M'") }
        XCTAssertThrowsError(try db.moveMission("M", to: .running)) {
            XCTAssertEqual($0 as? MissionError, .unknown(field: "mission.state", value: "teleporting"))
        }
        let record = try XCTUnwrap(db.missionSummaries().first?.mission)
        XCTAssertEqual(record.state, "teleporting", "the row is left as it is")
        XCTAssertThrowsError(try Mission(MissionRecord(id: "X", projectID: "P", title: "", state: "running",
                                                       shape: "tree", created: t0, updated: t0)))
    }
}
#endif
