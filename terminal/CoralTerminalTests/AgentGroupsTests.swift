import GRDB
import XCTest
@testable import CoralTerminal

/// Agents start agents (docs/41 §3 and §4, lane P2): the pure rules for where a started tab goes, what a group row
/// says, and the PR link; then the saved lineage on temp databases only.
@MainActor
final class AgentGroupsTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let api = Project(id: "folder:/work/api", name: "api", path: "/work/api", color: RGB(hex: 0xAF52DE),
                              folder: "/work/api")

    private func tab(_ id: String, kind: AgentKind = .claudeCode, group: String? = nil, by: String? = nil,
                     model: String? = "Opus", branch: String = "main", title: String? = nil) -> TabItem {
        var item = TabItem(id: id, projectID: api.id, groupID: group, title: title ?? "Tab \(id)", kind: kind,
                           agentName: "\(kind.displayName) \(id)", model: model, branch: branch, status: .working,
                           detail: "", last: "", next: nil, lastSeen: "now")
        item.startedBy = by
        return item
    }

    // MARK: placement

    func testLeadInAGroupWithNoChildrenGoesAfterTheLead() {
        let lead = tab("L", group: "g")
        XCTAssertEqual(AgentGroups.placement(lead: lead, tabs: [tab("x"), lead], keepLoose: false),
                       .intoGroup(groupID: "g", after: "L"))
    }

    func testChildThePersonMovedToAnotherGroupDoesntCount() {
        let lead = tab("L", group: "g")
        let tabs = [lead, tab("c1", group: "g", by: "L"), tab("c2", group: "other", by: "L"), tab("m", group: "g")]
        XCTAssertEqual(AgentGroups.placement(lead: lead, tabs: tabs, keepLoose: false),
                       .intoGroup(groupID: "g", after: "c1"))
        XCTAssertEqual(AgentGroups.started(by: "L", in: tabs).map(\.id), ["c1", "c2"])
    }

    func testLooseLeadMakesAGroupNamedFromItsTitle() {
        let lead = tab("L", title: "Fix the login bug")
        XCTAssertEqual(AgentGroups.placement(lead: lead, tabs: [lead], keepLoose: false),
                       .newGroup(name: "Fix the login bug", lead: "L"))
    }

    func testKeepLooseGoesAfterTheLastLooseChild() {
        let lead = tab("L")
        let tabs = [lead, tab("c1", by: "L"), tab("c2", by: "L")]
        XCTAssertEqual(AgentGroups.placement(lead: lead, tabs: tabs, keepLoose: true), .afterLead("c2"))
        XCTAssertEqual(AgentGroups.placement(lead: lead, tabs: [lead], keepLoose: true), .afterLead("L"))
    }

    // MARK: groupName

    func testGroupNameKeepsAShortTitle() {
        XCTAssertEqual(AgentGroups.groupName(fromTitle: "  Fix login  "), "Fix login")
    }

    func testGroupNameCutsALongTitleAtAWord() {
        let name = AgentGroups.groupName(fromTitle: "Refactor the payment service so retries never double charge anyone")
        XCTAssertLessThanOrEqual(name.count, 40)
        XCTAssertEqual(name, "Refactor the payment service so retries…")
        XCTAssertEqual(AgentGroups.groupName(fromTitle: String(repeating: "a", count: 80)),
                       String(repeating: "a", count: 39) + "…")
    }

    func testGroupNameIsOneLine() {
        XCTAssertEqual(AgentGroups.groupName(fromTitle: "\n  Fix login\nthen the footer"), "Fix login")
    }

    func testGroupNameCountsCharactersNotBytes() {
        let title = String(repeating: "🪸", count: 41)
        let name = AgentGroups.groupName(fromTitle: title)
        XCTAssertEqual(name, String(repeating: "🪸", count: 39) + "…")
        XCTAssertEqual(AgentGroups.groupName(fromTitle: String(repeating: "🪸", count: 40)),
                       String(repeating: "🪸", count: 40))
    }

    func testGroupNameFromNothingIsAgents() {
        XCTAssertEqual(AgentGroups.groupName(fromTitle: ""), "Agents")
        XCTAssertEqual(AgentGroups.groupName(fromTitle: " \n\t "), "Agents")
    }

    // MARK: GroupDiff

    private func fields(_ t: TabItem, _ members: [TabItem], machine: @escaping (TabItem) -> String? = { _ in nil },
                        project: @escaping (TabItem) -> String = { _ in "api" }) -> [DiffField]? {
        GroupDiff.fields(for: t, members: members, machine: machine, project: project)
    }

    func testGroupOfOneKeepsTodaysLine() {
        let a = tab("a")
        XCTAssertNil(fields(a, [a]))
    }

    func testIdenticalMembersShowNothing() {
        let a = tab("a"), b = tab("b")
        XCTAssertEqual(fields(a, [a, b]), [])
    }

    func testModelsDifferShowEachTabsOwn() {
        let a = tab("a", model: "Opus"), b = tab("b", model: "Sonnet"), c = tab("c", model: nil)
        XCTAssertEqual(fields(a, [a, b, c]), [.model("Opus")])
        XCTAssertEqual(fields(b, [a, b, c]), [.model("Sonnet")])
        XCTAssertEqual(fields(c, [a, b, c]), [])
    }

    func testOneMemberOnAMachineMakesTheOthersDiffer() {
        let a = tab("a"), b = tab("b")
        let machine: (TabItem) -> String? = { $0.id == "b" ? "devbox" : nil }
        XCTAssertEqual(fields(a, [a, b], machine: machine), [])
        XCTAssertEqual(fields(b, [a, b], machine: machine), [.machine("devbox")])
    }

    func testKindsDifferShowsTheAgentName() {
        let a = tab("a"), b = tab("b", kind: .codex)
        XCTAssertEqual(fields(a, [a, b]), [.agent(a.agentName)])
        XCTAssertEqual(fields(b, [a, b]), [.agent(b.agentName)])
    }

    func testEmptyBranchIsSkippedAndTheOrderIsFixed() {
        let a = tab("a", branch: ""), b = tab("b", branch: "wt/x")
        XCTAssertEqual(fields(a, [a, b]), [])
        let c = tab("c", kind: .codex, model: "GPT", branch: "wt/y")
        let project: (TabItem) -> String = { $0.id == "c" ? "web" : "api" }
        XCTAssertEqual(fields(c, [b, c], project: project),
                       [.agent(c.agentName), .model("GPT"), .branch("wt/y"), .project("web")])
    }

    // MARK: PRLink

    private func link(_ text: String) -> String? {
        PRLink.last(in: text).map { "\($0.owner)/\($0.repo)#\($0.number)" }
    }

    func testPRLinkNone() {
        XCTAssertNil(link("no links here, github.com/a/b/pull/4 has no scheme"))
    }

    func testPRLinkOne() {
        XCTAssertEqual(link("Created https://github.com/acme/web.app/pull/44437\n"), "acme/web.app#44437")
    }

    func testPRLinkLastWins() {
        XCTAssertEqual(link("https://github.com/a/b/pull/1 then https://github.com/c/d/pull/22"), "c/d#22")
    }

    func testPRLinkWithATail() {
        XCTAssertEqual(link("see https://github.com/a/b/pull/7/files"), "a/b#7")
        XCTAssertEqual(link("https://github.com/a/b/pull/7#discussion_r1"), "a/b#7")
    }

    func testPRLinkOtherHostOrTooLong() {
        XCTAssertNil(link("https://gitlab.com/a/b/pull/7"))
        XCTAssertNil(link("https://github.com.evil.com/a/b/pull/7"))
        XCTAssertNil(link("https://github.com/a/b/pull/1234567890"))
        XCTAssertEqual(link("https://github.com/a/b/pull/123456789"), "a/b#123456789")
        XCTAssertNil(link("https://github.com/a/b/issues/7"))
    }

    // MARK: prepareStartedPlacement on the model

    private func model(_ tabs: [TabItem], groups: [TabGroup] = []) -> WorkspaceModel {
        WorkspaceModel(source: WorkspaceStore.Snapshot(
            WorkspaceSnapshot(projects: [api], groups: groups, tabs: tabs, asks: [:], inspectors: [:])))
    }

    func testPrepareMakesAGroupForALooseLead() throws {
        let m = model([tab("L", title: "Ship the badge"), tab("x")])
        let made = m.prepareStartedPlacement(leadID: "L", keepLoose: false)
        XCTAssertTrue(made.madeGroup)
        XCTAssertEqual(made.after, "L")
        let group = try XCTUnwrap(m.groups.first { $0.id == made.groupID })
        XCTAssertEqual(group.name, "Ship the badge")
        XCTAssertEqual(m.tabs.first { $0.id == "L" }?.groupID, group.id)
        XCTAssertNil(m.tabs.first { $0.id == "x" }?.groupID)
        // A second start finds the group and makes no other.
        let again = m.prepareStartedPlacement(leadID: "L", keepLoose: false)
        XCTAssertEqual(again.groupID, group.id)
        XCTAssertFalse(again.madeGroup)
        XCTAssertEqual(m.groups.count, 1)
    }

    func testPrepareKeepLooseMakesNoGroup() {
        let m = model([tab("L"), tab("c", by: "L")])
        let r = m.prepareStartedPlacement(leadID: "L", keepLoose: true)
        XCTAssertNil(r.groupID)
        XCTAssertEqual(r.after, "c")
        XCTAssertFalse(r.madeGroup)
        XCTAssertTrue(m.groups.isEmpty)
        XCTAssertEqual(m.prepareStartedPlacement(leadID: "nope", keepLoose: false).madeGroup, false)
    }

    func testPrepareSavesTheNewGroup() throws {
        let db = try TerminalDatabase.inMemory()
        let m = model([tab("L", title: "Lead")])
        let surfaces = SurfaceStore()
        let saver = WorkspaceSaver(database: db, model: m, surfaces: surfaces, saved: WorkspaceRows(), sessions: [:])
        saver.start()
        _ = m.prepareStartedPlacement(leadID: "L", keepLoose: false)
        saver.saveNow()
        let rows = try db.workspaceRows()
        XCTAssertEqual(rows.groups.map(\.name), ["Lead"])
        XCTAssertEqual(rows.tabs.first?.groupID, rows.groups.first?.id)
        withExtendedLifetime((saver, surfaces)) {}
    }

    // MARK: Lineage on the model, the rows and the file

    private func live(_ tabs: [TabItem], putAway: [String: Date] = [:]) -> WorkspaceStore.Live {
        WorkspaceStore.Live(projects: [api], groups: [], tabs: tabs, launches: [:], folders: [:], sessions: [:],
                            putAway: putAway)
    }

    func testLineageAndPutAwaySurviveSaveAndRestore() throws {
        let db = try TerminalDatabase.inMemory()
        var child = tab("c", by: "L")
        child.startedRun = "run-1"
        child.startedTask = String(repeating: "x", count: 2_500)
        child.continuedFromTab = "old"
        let away = t0.addingTimeInterval(60)
        let rows = WorkspaceStore.rows(live([tab("L"), child], putAway: ["c": away]), previous: .init(), now: t0)
        XCTAssertEqual(rows.tabs[1].startedTask?.count, TabItem.startedTaskLimit)
        try db.apply(WorkspaceStore.change(from: .init(), to: rows), at: t0)
        let back = try db.workspaceRows()
        XCTAssertEqual(back, rows)
        // Reattached agents only keep their kind; the lineage rides on the tab either way.
        let restored = WorkspaceStore.restore(back, alive: [], now: t0)
        let c = try XCTUnwrap(restored.snapshot.tabs.first { $0.id == "c" })
        XCTAssertEqual(c.startedBy, "L")
        XCTAssertEqual(c.startedRun, "run-1")
        XCTAssertEqual(c.startedTask?.count, 2_000)
        XCTAssertEqual(c.continuedFromTab, "old")
        XCTAssertEqual(restored.putAway, ["c": away])
        XCTAssertNil(restored.snapshot.tabs.first { $0.id == "L" }?.startedBy)
    }

    func testPutAwayDoesntMoveLastSeenAndNeverRestoresForATabThatNeedsYou() throws {
        let t = tab("a")
        let first = WorkspaceStore.rows(live([t]), previous: .init(), now: t0)
        let later = WorkspaceStore.rows(live([t], putAway: ["a": t0]), previous: first, now: t0.addingTimeInterval(900))
        XCTAssertEqual(later.tabs.first?.lastSeen, first.tabs.first?.lastSeen)
        XCTAssertEqual(later.tabs.first?.putAwayAt, t0)
        var rows = later
        rows.tabs[0].state = AgentStatus.needsYou.rawValue
        // An agent that was waiting on the person comes back showing it, so it is not in the fold.
        XCTAssertEqual(WorkspaceStore.restore(rows, alive: [], offered: ["a"], now: t0).putAway, [:])
        rows.tabs[0].state = AgentStatus.working.rawValue
        XCTAssertEqual(WorkspaceStore.restore(rows, alive: [], offered: ["a"], now: t0).putAway, ["a": t0])
    }

    func testModelPutAwayComesBackFromTheSaver() throws {
        let db = try TerminalDatabase.inMemory()
        let m = model([tab("a"), tab("b")])
        let surfaces = SurfaceStore()
        let saver = WorkspaceSaver(database: db, model: m, surfaces: surfaces, saved: WorkspaceRows(), sessions: [:])
        saver.start()
        XCTAssertTrue(m.putAway("a"))
        saver.saveNow()
        XCTAssertNotNil(try db.workspaceRows().tabs.first { $0.id == "a" }?.putAwayAt)
        XCTAssertNil(try db.workspaceRows().tabs.first { $0.id == "b" }?.putAwayAt)
        let fresh = model([tab("a"), tab("b")])
        fresh.restorePutAway(WorkspaceStore.restore(try db.workspaceRows(), alive: [], now: t0).putAway)
        XCTAssertTrue(fresh.isPutAway("a"))
        XCTAssertFalse(fresh.isPutAway("b"))
        m.bringBack("a")
        saver.saveNow()
        XCTAssertNil(try db.workspaceRows().tabs.first { $0.id == "a" }?.putAwayAt)
        withExtendedLifetime((saver, surfaces)) {}
    }

    func testClosedThenReopenedKeepsWhoStartedIt() throws {
        let db = try TerminalDatabase.inMemory()
        var child = tab("c", by: "L")
        child.startedTask = "Write the tests"
        let first = WorkspaceStore.rows(live([tab("L"), child]), previous: .init(), now: t0)
        try db.apply(WorkspaceStore.change(from: .init(), to: first), at: t0)
        let second = WorkspaceStore.rows(live([tab("L")]), previous: first, now: t0)
        try db.apply(WorkspaceStore.change(from: first, to: second), at: t0)
        let closed = try XCTUnwrap(db.recentlyClosed(project: api.id, limit: 5).first)
        XCTAssertEqual(closed.startedBy, "L")
        XCTAssertEqual(closed.startedTask, "Write the tests")

        let m = model([tab("L")])
        XCTAssertTrue(m.reopenTab(id: closed.id, projectID: api.id, groupID: nil, position: 1, title: closed.title,
                                  kind: .claudeCode, agentName: closed.agentName, modelName: closed.model, branch: "main",
                                  startedBy: closed.startedBy, startedTask: closed.startedTask))
        XCTAssertEqual(m.tabs.first { $0.id == "c" }?.startedBy, "L")
        XCTAssertEqual(m.tabs.first { $0.id == "c" }?.startedTask, "Write the tests")
    }

    // MARK: Migration

    func testAnOldDatabaseMigratesWithItsDataAndASecondOpenIsANoOp() throws {
        let queue = try DatabaseQueue()
        try TerminalDatabase.migrator.migrate(queue, upTo: "saved_commands")
        try queue.write { db in
            try ProjectRecord(id: "P", folder: "/work/P", name: "P", color: 0xAF52DE, pinned: false, position: 0,
                              created: t0).insert(db)
            try db.execute(sql: """
                INSERT INTO tab (id, project_id, position, title, kind, cwd, pinned, created, last_seen)
                VALUES ('T1', 'P', 0, 'Old tab', 'shell', '/work/P', 0, ?, ?)
                """, arguments: [t0.timeIntervalSince1970, t0.timeIntervalSince1970])
            try db.execute(sql: """
                INSERT INTO closed_tab (id, project_id, title, kind, cwd, closed, position)
                VALUES ('C1', 'P', 'Old closed', 'shell', '/work/P', ?, 0)
                """, arguments: [Date().timeIntervalSince1970])
        }
        let db = try TerminalDatabase(writer: queue)
        let tab = try XCTUnwrap(db.tabs(project: "P").first)
        XCTAssertEqual(tab.title, "Old tab")
        XCTAssertNil(tab.startedBy)
        XCTAssertNil(tab.startedTask)
        XCTAssertNil(tab.continuedFrom)
        XCTAssertNil(tab.putAwayAt)
        let closed = try XCTUnwrap(db.recentlyClosed(project: "P", limit: 5).first)
        XCTAssertEqual(closed.title, "Old closed")
        XCTAssertNil(closed.startedBy)
        XCTAssertTrue(db.grants().isEmpty)
        XCTAssertNil(db.lastFaceMessage(to: "T1"))

        let again = try TerminalDatabase(writer: queue)
        try again.writer.read { db in
            XCTAssertEqual(try TerminalDatabase.migrator.completedMigrations(db).last, "face_message_created")
            XCTAssertTrue(try TerminalDatabase.migrator.hasCompletedMigrations(db))
        }
        XCTAssertEqual(try again.tabs(project: "P").count, 1)
    }

    // MARK: Grants and messages

    func testGrantsAreGivenOnceRevokedAndGoWithTheirProject() throws {
        let db = try TerminalDatabase.inMemory()
        try db.save(ProjectRecord(id: "P", folder: "/work/P", name: "P", color: 0, pinned: false, position: 0, created: t0))
        XCTAssertFalse(db.isGranted(project: "P", power: TerminalDatabase.agentStartsPower))
        db.grant(project: "P", power: "agents.start", at: t0)
        db.grant(project: "P", power: "agents.start", at: t0.addingTimeInterval(99))
        XCTAssertTrue(db.isGranted(project: "P", power: "agents.start"))
        XCTAssertFalse(db.isGranted(project: "P", power: "agents.other"))
        XCTAssertFalse(db.isGranted(project: "Q", power: "agents.start"))
        let all = db.grants()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all.first?.granted, t0)
        db.revoke(project: "P", power: "agents.start")
        XCTAssertFalse(db.isGranted(project: "P", power: "agents.start"))
        db.grant(project: "P", power: "agents.start", at: t0)
        try db.deleteProject(id: "P")
        XCTAssertTrue(db.grants().isEmpty)
    }

    func testFaceMessagesFindTheNewestAndPruneTheOld() throws {
        let db = try TerminalDatabase.inMemory()
        XCTAssertNil(db.lastFaceMessage(to: "T"))
        db.recordFaceMessage(id: "m1", from: "L", to: "T", session: "S1", typed: t0, state: "typed")
        db.recordFaceMessage(id: "m2", from: nil, to: "T", session: "S1", typed: t0.addingTimeInterval(10), state: "typed")
        db.recordFaceMessage(id: "m3", from: "L", to: "other", session: nil, typed: t0.addingTimeInterval(50), state: "typed")
        XCTAssertEqual(db.lastFaceMessage(to: "T")?.id, "m2")
        db.recordFaceMessage(id: "m4", from: "L", to: "T", session: "S2", typed: nil, state: "queued")
        XCTAssertEqual(db.lastFaceMessage(to: "T")?.id, "m4")
        db.updateFaceMessage(id: "m4", typed: t0.addingTimeInterval(20), state: "typed")
        let last = try XCTUnwrap(db.lastFaceMessage(to: "T"))
        XCTAssertEqual(last.id, "m4")
        XCTAssertEqual(last.session, "S2")
        XCTAssertEqual(last.typed, t0.addingTimeInterval(20))
        XCTAssertEqual(last.state, "typed")
        // 31 days on, all of them are old.
        XCTAssertEqual(try db.pruneFaceMessages(now: t0.addingTimeInterval(31 * 86_400)), 4)
        XCTAssertNil(db.lastFaceMessage(to: "T"))
    }
}
