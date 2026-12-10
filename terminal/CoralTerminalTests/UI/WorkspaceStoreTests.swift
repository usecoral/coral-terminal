import XCTest
@testable import CoralTerminal

/// The saved workspace (T0.5, with T2.1 to T2.3's real tabs): rows from the live state, the change each save
/// writes, what a launch brings back with the sessions a host still runs, and the saver on a real model.
@MainActor
final class WorkspaceStoreTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let api = Project(id: "folder:/work/api", name: "api", path: "/work/api", color: RGB(hex: 0xAF52DE),
                              folder: "/work/api")
    private let sample = Project(id: "core-api", name: "core-api", path: "~/code/core-api", color: RGB(hex: 0x30D158))

    private func tab(_ id: String, kind: AgentKind = .shell, group: String? = nil, project: String = "folder:/work/api",
                     name: String? = nil) -> TabItem {
        TabItem(id: id, projectID: project, groupID: group, title: "Tab \(id)", kind: kind,
                agentName: name ?? kind.displayName, model: kind == .shell ? nil : "Opus", branch: "main",
                status: .working, detail: "2m", last: "Working.", next: nil, lastSeen: "now")
    }

    private func launch(_ kind: AgentKind = .claudeCode, session: String = "claude-session") -> TabLaunch {
        TabLaunch(kind: kind, agentName: "Claude 2", projectFolder: "/work/api", workingFolder: "/work/api/wt",
                  task: "Fix it", model: "claude-opus", sessionID: session,
                  worktree: Worktree(repo: "/work/api", path: "/work/api/wt", branch: "wt/fix"), scriptID: "s1",
                  state: .started)
    }

    private func live(tabs: [TabItem], groups: [TabGroup] = [], launches: [String: TabLaunch] = [:],
                      sessions: [String: UUID] = [:], projects: [Project]? = nil) -> WorkspaceStore.Live {
        WorkspaceStore.Live(projects: projects ?? [api, sample], groups: groups, tabs: tabs, launches: launches,
                            folders: [:], sessions: sessions)
    }

    // MARK: Rows

    func testOnlyProjectsOnThisMacAreSaved() {
        let rows = WorkspaceStore.rows(live(tabs: [tab("a"), tab("s", project: "core-api")]), previous: .init(), now: t0)
        XCTAssertEqual(rows.projects.map(\.id), ["folder:/work/api"])
        XCTAssertEqual(rows.projects.first?.color, 0xAF52DE)
        XCTAssertEqual(rows.tabs.map(\.id), ["a"])
        XCTAssertEqual(rows.tabs.first?.cwd, "/work/api")
    }

    func testAnAgentTabSavesItsLaunchAndItsSession() throws {
        let session = UUID()
        let rows = WorkspaceStore.rows(live(tabs: [tab("c", kind: .claudeCode, name: "Claude 2")],
                                            launches: ["c": launch()], sessions: ["c": session]),
                                       previous: .init(), now: t0)
        let record = try XCTUnwrap(rows.tabs.first)
        XCTAssertEqual(record.kind, .agent)
        XCTAssertEqual(record.agentKind, "claudeCode")
        XCTAssertEqual(record.agentName, "Claude 2")
        XCTAssertEqual(record.sessionID, "claude-session")
        XCTAssertEqual(record.model, "Opus")
        XCTAssertEqual(record.modelID, "claude-opus")
        XCTAssertEqual(record.cwd, "/work/api/wt")
        XCTAssertEqual(record.worktree, "/work/api/wt")
        XCTAssertEqual(record.worktreeRepo, "/work/api")
        XCTAssertEqual(rows.panes, [PaneRecord(id: "c", tabID: "c", position: 0, cwd: "/work/api/wt",
                                               hostSession: session.uuidString)])
    }

    func testPositionsCountWithinTheProjectAndTimesCarryOver() {
        let groups = [TabGroup(id: "g1", projectID: api.id, name: "One", tint: .blue),
                      TabGroup(id: "g2", projectID: api.id, name: "Two", tint: .none)]
        let first = WorkspaceStore.rows(live(tabs: [tab("a"), tab("b", group: "g1")], groups: groups),
                                        previous: .init(), now: t0)
        XCTAssertEqual(first.groups.map(\.position), [0, 1])
        XCTAssertEqual(first.tabs.map(\.position), [0, 1])
        let later = t0.addingTimeInterval(3600)
        var renamed = tab("b", group: "g1")
        renamed.title = "Renamed"
        let second = WorkspaceStore.rows(live(tabs: [tab("a"), renamed], groups: groups), previous: first, now: later)
        XCTAssertEqual(second.tabs.map(\.created), [t0, t0])
        // Only the row that changed is seen again; status and detail aren't saved, so they never count.
        XCTAssertEqual(second.tabs.map(\.lastSeen), [t0, later])
        XCTAssertEqual(second.projects.first?.created, t0)
    }

    func testATerminalTabKeepsTheAgentItsRowHad() throws {
        let agent = WorkspaceStore.rows(live(tabs: [tab("c", kind: .claudeCode)], launches: ["c": launch()]),
                                        previous: .init(), now: t0)
        let shell = WorkspaceStore.rows(live(tabs: [tab("c")]), previous: agent, now: t0)
        let record = try XCTUnwrap(shell.tabs.first)
        XCTAssertEqual(record.kind, .shell)
        XCTAssertEqual(record.agentKind, "claudeCode")
        XCTAssertEqual(record.sessionID, "claude-session")
        XCTAssertNil(record.model)
    }

    // MARK: Change

    func testChangeWritesOnlyWhatChangedAndClosesTabsThatWent() {
        let groups = [TabGroup(id: "g1", projectID: api.id, name: "One", tint: .blue)]
        let session = UUID()
        let old = WorkspaceStore.rows(live(tabs: [tab("a"), tab("b", group: "g1")], groups: groups,
                                           sessions: ["a": session, "b": UUID()]), previous: .init(), now: t0)
        XCTAssertTrue(WorkspaceStore.change(from: old, to: old).isEmpty)
        let new = WorkspaceStore.rows(live(tabs: [tab("a")], sessions: ["a": session]), previous: old, now: t0)
        let change = WorkspaceStore.change(from: old, to: new)
        XCTAssertEqual(change.closedTabs, ["b"])
        XCTAssertEqual(change.deletedGroups, ["g1"])
        // The closed tab's pane goes with it; only a pane whose tab stays is deleted by itself.
        XCTAssertEqual(change.deletedPanes, [])
        XCTAssertEqual(change.tabs, [])
        XCTAssertEqual(change.projects, [])
    }

    func testAProjectThatWentTakesItsTabsWithIt() {
        let old = WorkspaceStore.rows(live(tabs: [tab("a")]), previous: .init(), now: t0)
        let new = WorkspaceStore.rows(live(tabs: [], projects: [sample]), previous: old, now: t0)
        let change = WorkspaceStore.change(from: old, to: new)
        XCTAssertEqual(change.deletedProjects, [api.id])
        XCTAssertEqual(change.closedTabs, [])
    }

    func testApplyRoundTripsAndKeepsAClosedCopy() throws {
        let db = try TerminalDatabase.inMemory()
        let groups = [TabGroup(id: "g1", projectID: api.id, name: "One", tint: .blue)]
        let first = WorkspaceStore.rows(live(tabs: [tab("a"), tab("b", group: "g1")], groups: groups,
                                             sessions: ["a": UUID()]), previous: .init(), now: t0)
        try db.apply(WorkspaceStore.change(from: .init(), to: first), at: t0)
        XCTAssertEqual(try db.workspaceRows(), first)
        let second = WorkspaceStore.rows(live(tabs: [tab("a")], groups: groups, sessions: [:]), previous: first, now: t0)
        try db.apply(WorkspaceStore.change(from: first, to: second), at: t0)
        XCTAssertEqual(try db.workspaceRows(), second)
        XCTAssertEqual(try db.recentlyClosed(project: api.id, limit: 5).map(\.id), ["b"])
    }

    func testAFolderRemovedAndAddedAgainInOneChangeSaves() throws {
        let db = try TerminalDatabase.inMemory()
        let first = WorkspaceStore.rows(live(tabs: []), previous: .init(), now: t0)
        try db.apply(WorkspaceStore.change(from: .init(), to: first), at: t0)
        let again = Project(id: "folder:/work/api#2", name: "api", path: "/work/api", color: RGB(hex: 0x30D158),
                            folder: "/work/api")
        let second = WorkspaceStore.rows(live(tabs: [], projects: [again]), previous: first, now: t0)
        try db.apply(WorkspaceStore.change(from: first, to: second), at: t0)
        XCTAssertEqual(try db.workspaceRows().projects.map(\.id), ["folder:/work/api#2"])
    }

    // MARK: Restore

    func testAliveSessionsReattachAndGoneAgentsComeBackAsTerminals() throws {
        let running = UUID(), gone = UUID()
        let rows = WorkspaceStore.rows(
            live(tabs: [tab("c", kind: .claudeCode, name: "Claude 2"), tab("d", kind: .codex, name: "Codex 1"), tab("s")],
                 launches: ["c": launch(), "d": launch(.codex, session: "codex-session")],
                 sessions: ["c": running, "d": gone]),
            previous: .init(), now: t0)
        let restored = WorkspaceStore.restore(rows, alive: [running], now: t0)
        let tabs = restored.snapshot.tabs
        XCTAssertEqual(tabs.map(\.id), ["c", "d", "s"])
        XCTAssertEqual(tabs.map(\.kind), [.claudeCode, .shell, .shell])
        XCTAssertEqual(tabs.map(\.agentName), ["Claude 2", "Terminal", "Terminal"])
        // The reattached agent keeps the state it was saved with; the gone one and the shell rest.
        XCTAssertEqual(tabs.map(\.status), [.working, .idle, .idle])
        XCTAssertEqual(tabs.first?.model, "Opus")
        XCTAssertEqual(restored.sessions, ["c": running])
        XCTAssertEqual(restored.folders, ["c": "/work/api/wt", "d": "/work/api/wt", "s": "/work/api"])
        let back = try XCTUnwrap(restored.launches["c"])
        XCTAssertEqual(back.sessionID, "claude-session")
        XCTAssertEqual(back.model, "claude-opus")
        XCTAssertEqual(back.worktree, Worktree(repo: "/work/api", path: "/work/api/wt", branch: "main"))
        XCTAssertEqual(back.state, .started)
        // When the agent exits, the tab turns back into a Terminal (T0.15).
        XCTAssertTrue(back.typed)
        // The gone agent's tab keeps its worktree, so closing it still offers to remove it.
        let plain = try XCTUnwrap(restored.launches["d"])
        XCTAssertEqual(plain.state, .plain)
        XCTAssertEqual(plain.kind, .shell)
        XCTAssertEqual(plain.worktree?.path, "/work/api/wt")
        XCTAssertNil(restored.launches["s"])
        XCTAssertEqual(restored.snapshot.projects.map(\.folder), ["/work/api"])
        XCTAssertEqual(restored.snapshot.projects.first?.color, RGB(hex: 0xAF52DE))
    }

    func testShownTime() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(WorkspaceStore.shownTime(now.addingTimeInterval(-10), now: now, calendar: calendar), "now")
        XCTAssertTrue(WorkspaceStore.shownTime(now.addingTimeInterval(-86_400), now: now, calendar: calendar)
            .hasPrefix("yesterday "))
    }

    // MARK: Saver

    func testTheSaverWritesChangesAndStopsOnReload() async throws {
        let db = try TerminalDatabase.inMemory()
        let session = UUID()
        let snapshot = WorkspaceSnapshot(projects: [api], groups: [], tabs: [tab("a")], asks: [:], inspectors: [:])
        let model = WorkspaceModel(source: WorkspaceStore.Snapshot(snapshot))
        let surfaces = SurfaceStore()
        let saver = WorkspaceSaver(database: db, model: model, surfaces: surfaces, saved: WorkspaceRows(),
                                   sessions: ["a": session])
        saver.start()
        XCTAssertEqual(try db.workspaceRows().tabs.map(\.id), ["a"])
        // A tab not shown yet keeps the session it was saved with.
        XCTAssertEqual(try db.workspaceRows().panes.map(\.hostSession), [session.uuidString])
        model.renameTab("a", to: "Renamed")
        let saved = try await eventually { try db.workspaceRows().tabs.map(\.title) == ["Renamed"] }
        XCTAssertTrue(saved)
        model.reload(from: SampleWorkspace())
        // lint: allow sleep-then-assert: proves a reload writes nothing, which only waiting can show
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(try db.workspaceRows().tabs.map(\.title), ["Renamed"])
        withExtendedLifetime((saver, surfaces)) {}
    }

    func testDebugSampleSwitches() {
        XCTAssertFalse(WorkspaceStore.usesSample(arguments: [], sampleWorkspace: nil))
        XCTAssertFalse(WorkspaceStore.usesSample(arguments: ["SampleDatabase", "SampleAppearance"], sampleWorkspace: nil))
        XCTAssertTrue(WorkspaceStore.usesSample(arguments: ["SampleSearch"], sampleWorkspace: nil))
        XCTAssertFalse(WorkspaceStore.usesSample(arguments: ["SampleSearch"], sampleWorkspace: "NO"))
        XCTAssertTrue(WorkspaceStore.usesSample(arguments: [], sampleWorkspace: "YES"))
    }
}
