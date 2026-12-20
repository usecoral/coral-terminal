import GRDB
import XCTest
@testable import CoralTerminal

/// MS1.1: the `mission_v1` migration on a copy of the schema before it, its rules, and the store's load time.
final class MissionStoreTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_797_000_000)

    /// A database as the last release left it (up to `face_message_created`), with a project and a tab in it.
    private func previousSchema() throws -> DatabaseQueue {
        let queue = try DatabaseQueue()
        try TerminalDatabase.migrator.migrate(queue, upTo: "face_message_created")
        try queue.write { db in
            try ProjectRecord(id: "P", folder: "/work/P", name: "P", color: 0xAF52DE, pinned: false, position: 0,
                              created: t0).insert(db)
            try db.execute(sql: """
                INSERT INTO tab (id, project_id, position, title, kind, cwd, pinned, created, last_seen)
                VALUES ('T1', 'P', 0, 'Old tab', 'shell', '/work/P', 0, ?, ?)
                """, arguments: [t0.timeIntervalSince1970, t0.timeIntervalSince1970])
        }
        return queue
    }

    private func insertMission(_ db: Database, id: String, project: String = "P", state: String = "running",
                               updated: Double = 1_797_000_000) throws {
        try db.execute(sql: """
            INSERT INTO mission (id, project_id, title, state, shape, created, updated)
            VALUES (?, ?, 'Stripe billing', ?, 'split', ?, ?)
            """, arguments: [id, project, state, updated, updated])
    }

    private func insertStep(_ db: Database, id: String, mission: String, position: Int, state: String = "queued") throws {
        try db.execute(sql: """
            INSERT INTO mission_step (id, mission_id, position, title, state, created, updated)
            VALUES (?, ?, ?, 'Checkout', ?, 0, 0)
            """, arguments: [id, mission, position, state])
    }

    /// The MS3 review: a mission from before the shaper keeps running as many at once as its limit allowed.
    func testMissionsFromBeforeTheShaperKeepTheirAgentsAtOnce() throws {
        let queue = try DatabaseQueue()
        try TerminalDatabase.migrator.migrate(queue, upTo: "mission_resume")
        try queue.write { db in
            try ProjectRecord(id: "P", folder: "/work/P", name: "P", color: 0, pinned: false, position: 0, created: t0).insert(db)
            try insertMission(db, id: "M")
            try db.execute(sql: "UPDATE mission SET max_agents = 3 WHERE id = 'M'")
        }
        _ = try TerminalDatabase(writer: queue)
        try queue.read { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT at_once FROM mission WHERE id = 'M'"), 3)
        }
    }

    func testTheMigrationRunsOnThePreviousSchemaAndKeepsItsData() throws {
        let queue = try previousSchema()
        let db = try TerminalDatabase(writer: queue)
        XCTAssertEqual(try db.tabs(project: "P").first?.title, "Old tab")
        try queue.read { db in
            XCTAssertEqual(try TerminalDatabase.migrator.completedMigrations(db).last, "tab_away_reason")
            for table in ["mission", "mission_step", "mission_link", "mission_decision", "mission_lock",
                          "mission_source", "mission_card"] {
                XCTAssertTrue(try db.tableExists(table), table)
                XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)"), 0, "\(table) starts empty")
            }
            let indexes = try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'mission'")
            XCTAssertTrue(indexes.contains("mission_project_updated"))
            XCTAssertTrue(indexes.contains("mission_state_updated"))
            XCTAssertTrue(indexes.contains("mission_updated"))
        }
        // A second open has nothing to do.
        let again = try TerminalDatabase(writer: queue)
        try again.writer.read { db in XCTAssertTrue(try TerminalDatabase.migrator.hasCompletedMigrations(db)) }
    }

    func testTheQueriesUseTheIndexes() throws {
        let queue = try previousSchema()
        _ = try TerminalDatabase(writer: queue)
        try queue.read { db in
            func plan(_ sql: String) throws -> String {
                try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql).map { $0["detail"] as String? ?? "" }.joined(separator: " ")
            }
            XCTAssertTrue(try plan("SELECT * FROM mission WHERE project_id = 'P' ORDER BY updated DESC")
                .contains("mission_project_updated"))
            XCTAssertTrue(try plan("SELECT * FROM mission WHERE state = 'running' ORDER BY updated DESC")
                .contains("mission_state_updated"))
            XCTAssertTrue(try plan("SELECT * FROM mission ORDER BY updated DESC").contains("mission_updated"))
        }
    }

    func testRemovingAProjectRemovesItsMissionsAndEverythingUnderThem() throws {
        let db = try TerminalDatabase(writer: try previousSchema())
        try db.writer.write { db in
            try insertMission(db, id: "M")
            try insertStep(db, id: "S1", mission: "M", position: 0)
            try insertStep(db, id: "S2", mission: "M", position: 1)
            try db.execute(sql: "INSERT INTO mission_link (step_id, waits_for) VALUES ('S2', 'S1')")
            try db.execute(sql: """
                INSERT INTO mission_card (id, project_id, mission_id, lane, position, title, origin, created, updated)
                VALUES ('C', 'P', 'M', 'now', 0, 'Checkout', 'person', 0, 0)
                """)
            try db.execute(sql: "DELETE FROM project WHERE id = 'P'")
            for table in ["mission", "mission_step", "mission_link", "mission_card"] {
                XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)"), 0, table)
            }
        }
    }

    func testAStepWaitsForAtMostOneOtherStepAndNeverItself() throws {
        let db = try TerminalDatabase(writer: try previousSchema())
        try db.writer.write { db in
            try insertMission(db, id: "M")
            try insertStep(db, id: "S1", mission: "M", position: 0)
            try insertStep(db, id: "S2", mission: "M", position: 1)
            try insertStep(db, id: "S3", mission: "M", position: 2)
            try db.execute(sql: "INSERT INTO mission_link (step_id, waits_for) VALUES ('S2', 'S1')")
            XCTAssertThrowsError(try db.execute(sql: "INSERT INTO mission_link (step_id, waits_for) VALUES ('S2', 'S3')"),
                                 "a second waits-for")
            XCTAssertThrowsError(try db.execute(sql: "INSERT INTO mission_link (step_id, waits_for) VALUES ('S3', 'S3')"),
                                 "waits for itself")
            XCTAssertThrowsError(try db.execute(sql: "INSERT INTO mission_link (step_id, waits_for) VALUES ('S3', 'nope')"),
                                 "a step that doesn't exist")
            // The step it waits for goes: the link goes with it.
            try db.execute(sql: "DELETE FROM mission_step WHERE id = 'S1'")
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM mission_link"), 0)
        }
    }

    func testAnIssueIsKeptOncePerProjectAndADecisionOutlivesItsStep() throws {
        let db = try TerminalDatabase(writer: try previousSchema())
        try db.writer.write { db in
            let issue = """
                INSERT INTO mission_source (id, project_id, kind, provider, external_id, created, updated)
                VALUES (?, 'P', 'issue', 'github', 'acme/app#12', 0, 0)
                """
            try db.execute(sql: issue, arguments: ["I1"])
            XCTAssertThrowsError(try db.execute(sql: issue, arguments: ["I2"]), "the same issue twice")
            // Plan files have no external id: any number of them.
            for id in ["F1", "F2"] {
                try db.execute(sql: """
                    INSERT INTO mission_source (id, project_id, kind, path, created, updated)
                    VALUES (?, 'P', 'planFile', '/work/P/plan.md', 0, 0)
                    """, arguments: [id])
            }
            XCTAssertEqual(try Bool.fetchOne(db, sql: "SELECT from_collaborator FROM mission_source WHERE id = 'I1'"), false,
                           "an issue isn't a collaborator's until Coral checks")

            try insertMission(db, id: "M")
            try insertStep(db, id: "S", mission: "M", position: 0)
            try db.execute(sql: """
                INSERT INTO mission_decision (id, mission_id, step_id, kind, title, options, state, created)
                VALUES ('D', 'M', 'S', 'question', 'Which plans ship first?', '["Pro","Free","Team"]', 'open', 0)
                """)
            try db.execute(sql: "DELETE FROM mission_step WHERE id = 'S'")
            XCTAssertEqual(try Row.fetchOne(db, sql: "SELECT step_id FROM mission_decision WHERE id = 'D'")?[0] as String?, nil)
        }
    }

    #if MISSIONS
    func testRecordsRoundTripAndSummariesCountStepsByState() throws {
        let db = try TerminalDatabase(writer: try previousSchema())
        try db.writer.write { db in
            try ProjectRecord(id: "Q", folder: "/work/Q", name: "Q", color: 0, pinned: false, position: 1, created: t0).insert(db)
            try MissionRecord(id: "M1", projectID: "P", title: "Stripe billing", state: "running", shape: "split",
                              leadTab: "T1", leadAgent: "claudeCode", spendLimit: 20, maxAgents: 3,
                              created: t0, updated: t0).insert(db)
            try MissionRecord(id: "M2", projectID: "Q", title: "Docs", state: "landed", shape: "plan",
                              created: t0, updated: t0.addingTimeInterval(60)).insert(db)
            try MissionStepRecord(id: "S1", missionID: "M1", position: 1, title: "Webhooks", state: "queued",
                                  scope: ["api/webhooks"], created: t0, updated: t0).insert(db)
            try MissionStepRecord(id: "S0", missionID: "M1", position: 0, title: "Checkout", state: "running",
                                  scope: ["web/checkout", "api/billing"], agent: "codex", model: "gpt",
                                  created: t0, updated: t0).insert(db)
            try MissionStepRecord(id: "S2", missionID: "M1", position: 2, title: "Plans page", state: "running",
                                  created: t0, updated: t0).insert(db)
        }
        let steps = try db.missionSteps("M1")
        XCTAssertEqual(steps.map(\.id), ["S0", "S1", "S2"])
        XCTAssertEqual(steps[0].scope, ["web/checkout", "api/billing"])
        XCTAssertEqual(try db.writer.read { try String.fetchOne($0, sql: "SELECT scope FROM mission_step WHERE id = 'S1'") },
                       #"["api\/webhooks"]"#)

        let all = try db.missionSummaries()
        XCTAssertEqual(all.map(\.mission.id), ["M2", "M1"], "newest change first")
        XCTAssertEqual(all[1].steps, ["running": 2, "queued": 1])
        XCTAssertEqual(all[1].mission.spendLimit, 20)
        XCTAssertEqual(all[0].steps, [:])
        XCTAssertEqual(try db.missionSummaries(project: "P").map(\.mission.id), ["M1"])
    }

    /// Done when: a 1,000-mission store loads in under 50 ms (here 5 steps each, from a file as the app opens it).
    func testAThousandMissionStoreLoadsInUnder50ms() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mission-load-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try TerminalDatabase(fileURL: folder.appendingPathComponent("terminal.sqlite"))
        try db.writer.write { db in
            for p in 0..<10 {
                try ProjectRecord(id: "P\(p)", folder: "/work/P\(p)", name: "P\(p)", color: 0, pinned: false,
                                  position: p, created: t0).insert(db)
            }
            let states = ["queued", "running", "needsYou", "review", "done"]
            for m in 0..<1_000 {
                let mission = MissionRecord(id: "M\(m)", projectID: "P\(m % 10)", title: "Mission \(m)",
                                            state: m % 7 == 0 ? "landed" : "running", shape: "split",
                                            created: t0, updated: t0.addingTimeInterval(Double(m)))
                try mission.insert(db)
                for s in 0..<5 {
                    try MissionStepRecord(id: "M\(m)S\(s)", missionID: mission.id, position: s, title: "Step \(s)",
                                          state: states[s], scope: ["folder\(s)"], created: t0, updated: t0).insert(db)
                }
            }
        }
        _ = try db.missionSummaries()  // warm the connection, as the app's first read would
        var best = Double.infinity
        for _ in 0..<5 {
            let start = DispatchTime.now().uptimeNanoseconds
            let summaries = try db.missionSummaries()
            best = min(best, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            XCTAssertEqual(summaries.count, 1_000)
            XCTAssertEqual(summaries.first?.steps.values.reduce(0, +), 5)
        }
        XCTAssertLessThan(best, 50, "loaded in \(best) ms")
        try db.close()
    }
    #endif
}
