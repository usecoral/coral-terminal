import XCTest
@testable import CoralTerminal

/// Recently closed (T4.3): what a closed tab keeps, the session id it saves, how each agent resumes, the menus' words,
/// the action by name, and a tab put back where it was.
@MainActor
final class RecentlyClosedTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let claude = URL(fileURLWithPath: "/bin/claude")

    private func launch(_ arguments: [String] = []) -> PermissionLaunch {
        PermissionLaunch(arguments: arguments, environment: [:], liveGuard: false, unsetVariables: [])
    }

    // MARK: Resume, per agent

    func testEachAgentResumesItsOwnWay() {
        let id = "0f6c1d2e-1111-4222-8333-444455556666"
        let claude = StartCommand.make(kind: .claudeCode, executable: claude, launch: launch(), model: "opus",
                                       readDirs: ["/tmp/history"], resume: id)
        XCTAssertEqual(claude.words, ["/bin/claude", "--add-dir", "/tmp/history", "--resume", id, "--model", "opus"])
        XCTAssertEqual(claude.sessionID, id)

        // Codex: the options first, then the subcommand, so they still hold for the resumed run.
        let codex = StartCommand.make(kind: .codex, executable: URL(fileURLWithPath: "/bin/codex"),
                                      launch: launch(["-c", "hooks=1"]), model: "gpt-6", resume: id)
        XCTAssertEqual(codex.words, ["/bin/codex", "-c", "hooks=1", "-m", "gpt-6", "resume", id])
        XCTAssertEqual(codex.sessionID, id)

        let copilot = StartCommand.make(kind: .copilot, executable: URL(fileURLWithPath: "/bin/copilot"),
                                        launch: launch(), model: nil, resume: "abc_123")
        XCTAssertEqual(copilot.words, ["/bin/copilot", "--resume=abc_123"])

        let openCode = StartCommand.make(kind: .openCode, executable: URL(fileURLWithPath: "/bin/opencode"),
                                         launch: launch(), model: nil, resume: "ses_42")
        XCTAssertEqual(openCode.words, ["/bin/opencode", "--session", "ses_42", StartCommand.openCodeStandalone])
        XCTAssertEqual(openCode.sessionID, "ses_42")

        // pi: a "provider/id" model, the session by id, the task as the last word (no prompt flag).
        let pi = StartCommand.make(kind: .pi, executable: URL(fileURLWithPath: "/bin/pi"),
                                   launch: launch(), model: "anthropic/claude-opus-5-5", resume: "0193a2b4")
        XCTAssertEqual(pi.words, ["/bin/pi", "--model", "anthropic/claude-opus-5-5", "--session-id", "0193a2b4"])
        XCTAssertNil(pi.promptFlag)
        XCTAssertEqual(pi.sessionID, "0193a2b4")
        let piBad = StartCommand.make(kind: .pi, executable: URL(fileURLWithPath: "/bin/pi"), launch: launch(),
                                      model: "x; rm -rf ~", resume: "-rf")
        XCTAssertEqual(piBad.words.prefix(2), ["/bin/pi", "--session-id"], "an unsafe model or id is dropped; a fresh session")
        // A fresh pi: Coral picks its session id (a lowercased UUID), so Chat finds its file from the start.
        let fresh = StartCommand.make(kind: .pi, executable: URL(fileURLWithPath: "/bin/pi"), launch: launch(), model: nil,
                                      sessionID: "0193A2B4-C0DE-7000-8000-000000000001")
        XCTAssertEqual(fresh.words, ["/bin/pi", "--session-id", "0193a2b4-c0de-7000-8000-000000000001"])
        XCTAssertEqual(fresh.sessionID, "0193a2b4-c0de-7000-8000-000000000001")
    }

    func testAnIDHooksWouldNotReportStartsFresh() {
        for bad in ["-rf", "a b", "x;rm -rf ~", "$(id)", "", String(repeating: "a", count: 65)] {
            let claude = StartCommand.make(kind: .claudeCode, executable: claude, launch: launch(), model: nil, resume: bad)
            XCTAssertFalse(claude.words.contains("--resume"), bad)
            XCTAssertTrue(claude.words.contains("--session-id"), bad)
            XCTAssertNotEqual(claude.sessionID, bad)
            let codex = StartCommand.make(kind: .codex, executable: URL(fileURLWithPath: "/bin/codex"), launch: launch(),
                                          model: nil, resume: bad)
            XCTAssertEqual(codex.words, ["/bin/codex"], bad)
            XCTAssertNil(codex.sessionID, bad)
        }
    }

    // MARK: Saving the session

    func testTheFollowedSessionIsSavedOverTheStartedOne() throws {
        let api = Project(id: "folder:/work/api", name: "api", path: "/work/api", color: RGB(hex: 0xAF52DE), folder: "/work/api")
        let tab = TabItem(id: "c", projectID: api.id, groupID: nil, title: "Fix it", kind: .codex, agentName: "Codex 1",
                          model: nil, branch: "main", status: .working, detail: "", last: "", next: nil, lastSeen: "now")
        let started = TabLaunch(kind: .codex, agentName: "Codex 1", projectFolder: "/work/api", workingFolder: "/work/api",
                                task: "Fix it", state: .started)
        func row(_ followed: [String: String]) throws -> TabRecord {
            let live = WorkspaceStore.Live(projects: [api], groups: [], tabs: [tab], launches: ["c": started], folders: [:],
                                           sessions: [:], agentSessions: followed)
            return try XCTUnwrap(WorkspaceStore.rows(live, previous: .init(), now: t0).tabs.first)
        }
        XCTAssertNil(try row([:]).sessionID, "Codex reports its id through hooks only")
        XCTAssertEqual(try row(["c": "codex-thread-1"]).sessionID, "codex-thread-1")
    }

    func testAClosedTabKeepsItsPlaceNameAndModel() throws {
        let db = try TerminalDatabase.inMemory()
        try db.save(ProjectRecord(id: "P", folder: "/work/P", name: "P", color: 0, pinned: false, position: 0, created: t0))
        try db.save(GroupRecord(id: "G", projectID: "P", name: "Fixes", tint: "none", position: 0))
        let tab = TabRecord(id: "T", projectID: "P", groupID: "G", position: 3, title: "Fix it", kind: .agent,
                            agentKind: "claudeCode", sessionID: "S", transcriptPath: nil, cwd: "/work/P/wt", branch: "wt/fix",
                            worktree: "/work/P/wt", pinned: false, created: t0, lastSeen: t0, agentName: "Claude 4",
                            model: "Opus", modelID: "opus", worktreeRepo: "/work/P")
        try db.save(tab)
        try db.closeTab(id: "T", at: Date())
        let closed = try XCTUnwrap(db.recentlyClosed(limit: 5).first)
        XCTAssertEqual(closed.position, 3)
        XCTAssertEqual(closed.agentName, "Claude 4")
        XCTAssertEqual(closed.model, "Opus")
        XCTAssertEqual(closed.modelID, "opus")
        XCTAssertEqual(closed.worktreeRepo, "/work/P")
        XCTAssertEqual(try db.reopen(closedID: "T"), closed)
        XCTAssertTrue(try db.recentlyClosed(limit: 5).isEmpty)
    }

    func testEachProjectKeepsItsNewestEvenWhenAnotherClosedMore() throws {
        let db = try TerminalDatabase.inMemory()
        for p in ["A", "B"] {
            try db.save(ProjectRecord(id: p, folder: "/work/\(p)", name: p, color: 0, pinned: false, position: 0, created: t0))
        }
        let now = Date()
        func close(_ id: String, _ project: String, _ ago: TimeInterval) throws {
            try db.save(TabRecord(id: id, projectID: project, groupID: nil, position: 0, title: id, kind: .shell,
                                  agentKind: nil, sessionID: nil, transcriptPath: nil, cwd: "/w", branch: nil, worktree: nil,
                                  pinned: false, created: t0, lastSeen: t0))
            try db.closeTab(id: id, at: now.addingTimeInterval(-ago))
        }
        try close("B1", "B", 3600)
        for i in 0..<15 { try close("A\(i)", "A", Double(i)) }
        let read = try db.recentlyClosed(perProject: 10)
        XCTAssertEqual(read.count, 11)
        XCTAssertEqual(read.first?.id, "A0")
        XCTAssertEqual(read.last?.id, "B1")
        XCTAssertEqual(read.filter { $0.projectID == "A" }.count, 10)
    }

    // MARK: Words

    func testRowWords() {
        let now = t0
        let item = RecentlyClosed.Item(id: "T", projectID: "P", title: "Search p95 under 200 ms", kind: .claudeCode,
                                       name: "Claude 1", closed: now.addingTimeInterval(-120))
        XCTAssertEqual(RecentlyClosed.line(item, now: now), "Claude 1 · closed 2m ago")
        XCTAssertEqual(RecentlyClosed.spoken(item, now: now), "Search p95 under 200 ms, Claude 1, closed 2 minutes ago")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(RecentlyClosed.ago(now.addingTimeInterval(-20), now: now, calendar: calendar), "just now")
        XCTAssertEqual(RecentlyClosed.ago(now.addingTimeInterval(-60), now: now, calendar: calendar, spoken: true),
                       "1 minute ago")
        // 1_800_000_000 is 15 Jan 2027, 08:00 UTC.
        XCTAssertEqual(RecentlyClosed.ago(now.addingTimeInterval(-3 * 3600), now: now, calendar: calendar), "3h ago")
        XCTAssertEqual(RecentlyClosed.ago(now.addingTimeInterval(-12 * 3600), now: now, calendar: calendar), "yesterday")
        XCTAssertEqual(RecentlyClosed.ago(now.addingTimeInterval(-3 * 86_400), now: now, calendar: calendar), "Tuesday")
        XCTAssertTrue(RecentlyClosed.ago(now.addingTimeInterval(-20 * 86_400), now: now, calendar: calendar).contains("26"))
    }

    func testARowFromARecord() {
        var record = ClosedTabRecord(id: "T", projectID: "P", groupID: nil, title: "bench --watch", kind: "shell",
                                     agentKind: nil, sessionID: nil, transcriptPath: nil, cwd: "/w", branch: nil,
                                     worktree: nil, closed: t0)
        XCTAssertEqual(RecentlyClosed.item(record).kind, .shell)
        XCTAssertEqual(RecentlyClosed.item(record).name, "Terminal")
        record.kind = "agent"
        record.agentKind = "codex"
        XCTAssertEqual(RecentlyClosed.item(record).name, "Codex", "a row from before names were kept")
        record.agentName = "Codex 2"
        XCTAssertEqual(RecentlyClosed.item(record).name, "Codex 2")
        record.agentKind = "someNewAgent"
        XCTAssertEqual(RecentlyClosed.item(record).kind, .shell)
    }

    func testNoDatabaseListsNothing() {
        let list = RecentlyClosed()
        list.refresh()
        XCTAssertTrue(list.items.isEmpty)
    }

    // MARK: The action

    func testReopenByName() throws {
        XCTAssertEqual(try CoralAction(name: "tab.reopen"), .tabReopen(nil))
        XCTAssertEqual(try CoralAction(name: "tab.reopen", arguments: ["T1"]), .tabReopen("T1"))
        XCTAssertEqual(CommandList.keys(.tabReopen), "⇧⌘T")
        XCTAssertNotNil(CommandList.entry(for: .tabReopen))
    }

    // MARK: Back where it was

    func testReopenPutsATabBackInItsGroupAtItsPlace() throws {
        let model = WorkspaceModel(source: SampleWorkspace(busy: false))
        let project = try XCTUnwrap(model.selectedProjectID)
        let before = model.tabs.filter { $0.projectID == project }
        let at = try XCTUnwrap(before.indices.first { before[$0].groupID != nil && $0 > 0 })
        let gone = before[at]
        model.closeTab(gone.id)
        XCTAssertTrue(model.reopenTab(id: gone.id, projectID: project, groupID: gone.groupID, position: at, title: gone.title,
                                      kind: gone.kind, agentName: gone.agentName, modelName: gone.model, branch: gone.branch))
        XCTAssertEqual(model.tabs.filter { $0.projectID == project }.map(\.id), before.map(\.id))
        let back = try XCTUnwrap(model.tabs.first { $0.id == gone.id })
        XCTAssertEqual(back.groupID, gone.groupID)
        XCTAssertEqual(back.agentName, gone.agentName)
        XCTAssertEqual(model.selectedTabID, gone.id)
        XCTAssertEqual(model.toast?.text, "Reopened \(gone.title)")
        // Open already: not twice.
        XCTAssertFalse(model.reopenTab(id: gone.id, projectID: project, groupID: nil, position: 0, title: "x", kind: .shell,
                                       agentName: nil, modelName: nil, branch: ""))
        XCTAssertFalse(model.reopenTab(id: "new", projectID: "gone", groupID: nil, position: 0, title: "x", kind: .shell,
                                       agentName: nil, modelName: nil, branch: ""))
    }

    func testAPairMadeWhileClosedStaysWhole() throws {
        let model = WorkspaceModel(source: SampleWorkspace(busy: false))
        let project = try XCTUnwrap(model.selectedProjectID)
        let group = try XCTUnwrap(model.groups.first { g in
            g.projectID == project && model.tabs.filter { $0.groupID == g.id }.count >= 3 })
        let three = Array(model.tabs.filter { $0.groupID == group.id }.prefix(3))
        let position = try XCTUnwrap(model.tabs.filter { $0.projectID == project }.firstIndex { $0.id == three[1].id })
        model.closeTab(three[1].id)
        XCTAssertTrue(CoralActions(model: model).perform(.splitWith(three[0].id, three[2].id)))
        let pair = try XCTUnwrap(model.split(of: three[0].id))
        XCTAssertTrue(model.reopenTab(id: three[1].id, projectID: project, groupID: group.id, position: position,
                                      title: three[1].title, kind: three[1].kind, agentName: three[1].agentName,
                                      modelName: three[1].model, branch: three[1].branch))
        XCTAssertEqual(model.split(of: three[0].id), pair, "the pair is kept")
        let order = model.tabs.filter { $0.groupID == group.id }.map(\.id)
        let left = try XCTUnwrap(order.firstIndex(of: pair.left))
        XCTAssertEqual(order[left + 1], pair.right)
        XCTAssertTrue(order.contains(three[1].id))
    }

    func testAGroupThatWentLeavesItLooseAndATakenNameGetsANewOne() throws {
        let model = WorkspaceModel(source: SampleWorkspace(busy: false))
        let project = try XCTUnwrap(model.selectedProjectID)
        let taken = try XCTUnwrap(model.tabs.first { $0.projectID == project && $0.kind == .claudeCode })
        XCTAssertTrue(model.reopenTab(id: "back", projectID: project, groupID: "no-such-group", position: 999,
                                      title: "Fix it", kind: .claudeCode, agentName: taken.agentName, modelName: "Opus",
                                      branch: "main", why: nil))
        let back = try XCTUnwrap(model.tabs.first { $0.id == "back" })
        XCTAssertNil(back.groupID)
        XCTAssertNotEqual(back.agentName, taken.agentName)
        XCTAssertEqual(model.tabs.last { $0.projectID == project }?.id, "back", "past the end: last")
        XCTAssertTrue(model.reopenTab(id: "plain", projectID: project, groupID: nil, position: 0, title: "Fix it",
                                      kind: .shell, agentName: nil, modelName: nil, branch: "main",
                                      why: "No session to resume."))
        XCTAssertEqual(model.tabs.first { $0.id == "plain" }?.last, "No session to resume.")
        XCTAssertEqual(model.toast?.text, "Reopened Fix it as a Terminal")
    }
}
