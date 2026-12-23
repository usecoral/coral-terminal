import XCTest
@testable import CoralTerminal

/// T0.15: which Terminal tabs an agent typed in them turns into agent tabs, and back.
@MainActor
final class TypedAgentsTests: XCTestCase {
    private func tab(_ kind: AgentKind) -> TabItem {
        TabItem(id: "t", projectID: "p", groupID: nil, title: "Terminal", kind: kind,
                agentName: kind == .shell ? "Terminal" : "Claude 1", model: nil, branch: "main", status: .idle,
                detail: "main", last: "", next: nil, lastSeen: "now")
    }

    private func launch(_ kind: AgentKind, _ state: TabLaunch.State = .started, typed: Bool = false) -> TabLaunch {
        TabLaunch(kind: kind, agentName: "x", projectFolder: "/p", workingFolder: "/p", task: "", state: state,
                  typed: typed)
    }

    @MainActor
    func testTheHostsWordOnWhoIsInFrontIsKeptPerTab() {
        // Chat's image send asks this before it pastes a path or presses Return (T5.7).
        let typed = TypedAgents(actions: CoralActions(model: WorkspaceModel(source: SampleWorkspace())))
        let session = UUID()
        XCTAssertNil(typed.inFront["claude-1"], "nothing heard yet: not in front, as far as Coral knows")
        XCTAssertTrue(typed.mayBeInFront(.claudeCode, tab: "claude-1"))
        typed.foreground(.init(session: session, agent: .claudeCode), tab: "claude-1")
        XCTAssertEqual(typed.inFront["claude-1"], .claudeCode)
        XCTAssertNil(typed.inFront["codex-1"])
        // The agent quit: a shell has the terminal.
        typed.foreground(.init(session: session, agent: nil), tab: "claude-1")
        XCTAssertNil(typed.inFront["claude-1"])
        XCTAssertFalse(typed.mayBeInFront(.claudeCode, tab: "claude-1"), "a picker's keys would go to the shell")
        typed.foreground(.init(session: session, agent: .codex), tab: "claude-1")
        XCTAssertEqual(typed.inFront["claude-1"], .codex, "another agent in front is not the one a message is for")
        typed.forget("claude-1")
        XCTAssertNil(typed.inFront["claude-1"])
    }

    /// P8.8: a build room's tab is "Closed in" only while the agent the room started runs; once it leaves the tab is a
    /// Terminal, and an agent typed there after carries the room only as not closed in (Add to Coral gone).
    func testARoomTabIsClosedInOnlyWhileItsOwnAgentRuns() throws {
        let model = WorkspaceModel(source: SampleWorkspace())
        let actions = model.actions
        let project = try XCTUnwrap(model.projects.first)
        let id = try XCTUnwrap(actions.openLaunchedTab(title: "Files", kind: .claudeCode, modelName: nil, branch: "",
                                                       in: project.id, group: nil, after: nil))
        let room = RoomTab(modID: "files", credit: "mira/t3", url: URL(fileURLWithPath: "/tmp/none-room"),
                           guardFolder: URL(fileURLWithPath: "/tmp/none-room.guard"), lockFD: -1, title: "Files", owner: "mira")
        var launch = TabLaunch(kind: .claudeCode, agentName: "Claude 9", projectFolder: "/p", workingFolder: room.url.path,
                               task: "", state: .starting, room: room)
        XCTAssertTrue(launch.isClosedIn)
        launch.state = .started
        actions.setLaunch(launch, for: id)
        XCTAssertTrue(try XCTUnwrap(model.launches[id]).isClosedIn)
        let typed = TypedAgents(actions: actions)
        let session = UUID()
        typed.foreground(.init(session: session, agent: .claudeCode), tab: id)
        XCTAssertTrue(try XCTUnwrap(model.launches[id]).isClosedIn)
        // Its own agent left: a Terminal in the room, not closed in.
        typed.foreground(.init(session: session, agent: nil), tab: id)
        let ended = try XCTUnwrap(model.launches[id])
        XCTAssertEqual(ended.state, .plain)
        XCTAssertFalse(ended.isClosedIn)
        XCTAssertNotNil(ended.room, "the room still goes with the tab")
        XCTAssertEqual(model.tabs.first { $0.id == id }?.kind, .shell)
        // An agent typed there: never closed in, and the room is marked as left open, after it leaves too.
        typed.foreground(.init(session: session, agent: .codex), tab: id)
        let open = try XCTUnwrap(model.launches[id])
        XCTAssertTrue(open.typed)
        XCTAssertFalse(open.isClosedIn)
        XCTAssertEqual(open.room?.leftOpen, true)
        typed.foreground(.init(session: session, agent: nil), tab: id)
        XCTAssertEqual(model.launches[id]?.room?.leftOpen, true)
        XCTAssertFalse(try XCTUnwrap(model.launches[id]).isClosedIn)
        XCTAssertEqual(RoomBanner.notTitle(try XCTUnwrap(model.launches[id]?.room)), "Not closed in: an agent here isn't held to this folder.")
        XCTAssertEqual(RoomBanner.notTitle(room), "Not closed in: the agent here ended.")
    }

    func testATerminalTabBecomesTheAgentsAndBack() {
        XCTAssertEqual(TypedAgents.change(tab: tab(.shell), launch: nil, agent: .codex), .promote(.codex))
        XCTAssertEqual(TypedAgents.change(tab: tab(.shell), launch: nil, agent: nil), .none)
        let typed = launch(.codex, typed: true)
        XCTAssertEqual(TypedAgents.change(tab: tab(.codex), launch: typed, agent: .codex), .none)
        XCTAssertEqual(TypedAgents.change(tab: tab(.codex), launch: typed, agent: nil), .demote)
        XCTAssertEqual(TypedAgents.change(tab: tab(.codex), launch: typed, agent: .claudeCode), .promote(.claudeCode),
                       "another agent in its place")
    }

    func testATerminalTheStartCardOpenedFollowsToo() {
        let plain = launch(.shell, .plain)
        XCTAssertEqual(TypedAgents.change(tab: tab(.shell), launch: plain, agent: .copilot), .promote(.copilot))
        XCTAssertEqual(TypedAgents.change(tab: tab(.shell), launch: plain, agent: nil), .none)
    }

    func testAStartCardAgentKeepsItsLaunch() {
        let started = launch(.claudeCode)
        XCTAssertEqual(TypedAgents.change(tab: tab(.claudeCode), launch: started, agent: nil), .none,
                       "its exit is its own banner's business")
        XCTAssertEqual(TypedAgents.change(tab: tab(.claudeCode), launch: started, agent: .codex), .none)
        XCTAssertEqual(TypedAgents.change(tab: tab(.shell), launch: launch(.claudeCode, .failed(.noAnswer)),
                                          agent: .claudeCode), .none, "a failed start keeps its Try again")
    }

    // MARK: Copy resume command (S.3)

    func testTheResumeCommandUsesTheAgentsSessionInItsFolder() {
        let id = "0b9f2c1e-5d1a-4c3e-9b7a-2f6d8e4c1a90"
        XCTAssertEqual(TabMenus.resumeCommand(tab(.claudeCode), folder: "/p", session: (id, "/p/wt one")),
                       "cd '/p/wt one' && claude --resume '\(id)'")
        XCTAssertEqual(TabMenus.resumeCommand(tab(.codex), folder: "/p", session: (id, "/p")),
                       "cd '/p' && codex resume '\(id)'")
        XCTAssertEqual(TabMenus.resumeCommand(tab(.shell), folder: "/p", session: nil), "cd '/p'")
    }

    func testNoResumeCommandWithoutARealSessionID() {
        XCTAssertNil(TabMenus.resumeCommand(tab(.claudeCode), folder: "/p", session: nil), "not the tab's id")
        XCTAssertNil(TabMenus.resumeCommand(tab(.codex), folder: "/p", session: ("x; rm -rf ~", "/p")),
                     "an id that isn't one")
        XCTAssertNil(TabMenus.resumeCommand(tab(.claudeCode), folder: "/p",
                                            session: ("--dangerously-skip-permissions", "/p")), "an option, not an id")
        XCTAssertNil(TabMenus.resumeCommand(tab(.copilot), folder: "/p", session: ("abc", "/p")))
        XCTAssertFalse(TabMenus.resumes(.copilot), "no item: their resume isn't checked")
        XCTAssertFalse(TabMenus.resumes(.openCode))
        XCTAssertTrue(TabMenus.resumes(.codex))
    }
}
