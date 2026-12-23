import XCTest
@testable import CoralTerminal

/// Quick add (⌘T, a group's "+ ⌄") with fake seams over temp folders: where each new tab goes, a plain Terminal,
/// an agent started with its last model and no task, the "⌄" rows' second lines, and what `LastStarts` keeps.
/// Nothing runs: no CLI, no git, no shell, and the real home folder and defaults are never touched.
@MainActor
final class QuickAddTests: XCTestCase {
    /// What the fake seams were asked.
    private final class Fake: @unchecked Sendable {
        private let lock = NSLock()
        private var _calls: [String] = []

        var calls: [String] { lock.withLock { _calls } }
        func record(_ call: String) { lock.withLock { _calls.append(call) } }
        func count(_ prefix: String) -> Int { calls.count { $0.hasPrefix(prefix) } }
    }

    private var root: URL!
    private var home: URL!
    private var folder: String!
    private var fake: Fake!
    private var model: WorkspaceModel!
    private var surfaces: SurfaceStore!
    private var permissionsFile: URL!
    private var suite: String!
    private var lastStarts: LastStarts!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("QuickAddTests-\(UUID().uuidString)")
        home = root.appendingPathComponent("home", isDirectory: true)
        let project = root.appendingPathComponent("app", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        folder = Worktrees.canonical(project.path)
        permissionsFile = root.appendingPathComponent("permissions.json")
        fake = Fake()
        model = WorkspaceModel(source: SampleWorkspace(busy: false))
        surfaces = SurfaceStore()
        XCTAssertFalse(surfaces.hasEngine)
        suite = "QuickAddTests-\(UUID().uuidString)"
        lastStarts = LastStarts(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        UserDefaults().removePersistentDomain(forName: suite)
    }

    /// Claude Code, Codex and OpenCode installed (paths that don't exist: nothing runs them), the sample lists.
    private func catalog() async -> AgentCatalog {
        let bin = root.appendingPathComponent("bin")
        let installed = [
            InstalledAgent(kind: .claudeCode, executable: bin.appendingPathComponent("claude"), version: "2.1.311"),
            InstalledAgent(kind: .codex, executable: bin.appendingPathComponent("codex"), version: "0.162.0"),
            InstalledAgent(kind: .openCode, executable: bin.appendingPathComponent("opencode"), version: "1.2.4"),
        ]
        let catalog = AgentCatalog(readers: AgentCatalog.Readers(
            find: { installed },
            models: { found in
                let kinds = Set(found.map(\.kind))
                return AgentCatalog.sampleModels.filter { kinds.contains($0.key) }
            }))
        await catalog.refreshNow()
        return catalog
    }

    private func starter() async -> TabStarter {
        let fake = fake!
        var seams = TabStarter.Seams(
            home: home,
            catalog: await catalog(),
            permissions: PermissionsStore(fileURL: permissionsFile, guard: nil),
            servers: { path, kind in
                fake.record("servers \(path) \(kind.rawValue)")
                return []
            },
            codexTrust: { _ in
                fake.record("codexTrust")
                return nil
            },
            createWorktree: { repo, _ in
                fake.record("createWorktree")
                return Worktree(repo: repo, path: repo + "-wt", branch: "wt/task")
            },
            repoTop: { folder in
                fake.record("repoTop")
                return folder
            },
            currentBranch: { _ in
                fake.record("currentBranch")
                return "dev"
            },
            uncommitted: { _ in
                fake.record("uncommitted")
                return 0
            },
            removeWorktree: { _ in
                fake.record("removeWorktree")
                return false
            },
            lastStarts: lastStarts)
        seams.pollInterval = .milliseconds(10)
        return TabStarter(actions: model.actions, surfaces: surfaces, seams: seams)
    }

    private func project() throws -> Project {
        let id = model.addProject(folder: folder).id
        return try XCTUnwrap(model.projects.first { $0.id == id })
    }

    private func tab(_ id: String) throws -> TabItem { try XCTUnwrap(model.tabs.first { $0.id == id }) }

    private func waitUntil(_ what: String, timeout: TimeInterval = 3, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !condition(), Date() < end { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "timed out waiting for \(what)")
    }

    /// A real project with a group "Work" holding two Terminals, the first one open.
    private func projectWithGroup(_ starter: TabStarter) throws -> (Project, TabGroup, first: String, second: String) {
        let project = try project()
        starter.openTerminal(at: try XCTUnwrap(starter.placementForNewTab()))
        let first = try XCTUnwrap(model.selectedTabID)
        let groupID = try XCTUnwrap(model.newGroup(with: first, name: "Work"))
        starter.openTerminal(at: starter.placement(forGroup: try XCTUnwrap(model.group(groupID))))
        let second = try XCTUnwrap(model.selectedTabID)
        model.selectTab(first)
        XCTAssertEqual(model.tabs(inGroup: groupID).map(\.id), [first, second])
        return (project, try XCTUnwrap(model.group(groupID)), first, second)
    }

    // MARK: Placement

    func testNewTabGoesRightAfterTheOpenTabInItsWorktree() async throws {
        let starter = await starter()
        let project = try project()
        let started = await starter.start(task: "speed up search", kind: .claudeCode, model: nil, newWorktree: true,
                                          in: project)
        XCTAssertTrue(started)
        let open = try XCTUnwrap(model.selectedTabID)
        let groupID = try XCTUnwrap(model.newGroup(with: open, name: "Search"))
        model.cancelGroupRename()

        let placement = try XCTUnwrap(starter.placementForNewTab())
        XCTAssertEqual(placement, TabStarter.Placement(projectID: project.id, groupID: groupID, afterTab: open,
                                                       folder: folder + "-wt"))
    }

    func testNewTabAfterATabThatWasNotLaunchedUsesTheProjectFolder() async throws {
        let starter = await starter()
        let sample = try XCTUnwrap(model.selectedProject)
        let open = try XCTUnwrap(model.selectedTab)
        XCTAssertNil(model.launches[open.id])
        XCTAssertEqual(starter.placementForNewTab(),
                       TabStarter.Placement(projectID: sample.id, groupID: open.groupID, afterTab: open.id,
                                            folder: sample.folder))
    }

    func testNewTabOnTheHomeOrWithNoTabGoesLoose() async throws {
        let starter = await starter()
        let project = try project()
        XCTAssertNil(model.selectedTab)
        let expected = TabStarter.Placement(projectID: project.id, groupID: nil, afterTab: nil, folder: folder)
        XCTAssertEqual(starter.placementForNewTab(), expected)

        let (_, _, _, _) = try projectWithGroup(starter)
        starter.isHomeShown = { true }
        XCTAssertEqual(starter.placementForNewTab(), expected)
    }

    /// In All ⌘T is a Terminal with no project: loose on top of Home, in the home folder. ⌘D stays by the open tab.
    func testNewTabInAllGoesHome() async throws {
        model = WorkspaceModel(source: SampleWorkspace(busy: false), homeFolder: Worktrees.canonical(home.path))
        let starter = await starter()
        let open = try XCTUnwrap(model.selectedTab)
        model.showAll()
        let placement = try XCTUnwrap(starter.placementForNewTab())
        let homeID = try XCTUnwrap(model.homeProjectID)
        XCTAssertEqual(placement, TabStarter.Placement(projectID: homeID, groupID: nil, afterTab: nil,
                                                       folder: model.homeFolder))
        XCTAssertEqual(starter.placementForNewTab(beside: true)?.afterTab, open.id)

        let tab = try XCTUnwrap(starter.openTerminal(at: placement))
        XCTAssertEqual(model.selectedTabID, tab)
        XCTAssertTrue(model.allShown)
        XCTAssertEqual(model.allSections().first?.project.id, homeID, "Home leads All")
        XCTAssertEqual(model.launches[tab]?.workingFolder, model.homeFolder)
        XCTAssertFalse(model.listedProjects.contains { $0.id == homeID }, "Home has no row in Projects")
    }

    /// All by project: a Home Terminal dragged onto a project joins it at the spot, stays open, and says so with no Undo.
    /// The window's hook hears it (to take the shell along). Agents, worktree Terminals and sample projects don't move.
    func testATerminalMovesToAnotherProjectButAnAgentDoesNot() async throws {
        model = WorkspaceModel(source: SampleWorkspace(busy: false), homeFolder: Worktrees.canonical(home.path))
        let starter = await starter()
        let project = try project()
        let first = try XCTUnwrap(starter.openTerminal(at: try XCTUnwrap(starter.placementForNewTab())))
        model.showAll()
        let terminal = try XCTUnwrap(starter.openTerminal(at: try XCTUnwrap(starter.placementForNewTab())))
        let homeID = try XCTUnwrap(model.homeProjectID)
        var heard: [String] = []
        model.tabChangedProject = { heard.append($0) }

        XCTAssertTrue(model.canMoveTab(terminal, toProject: project.id))
        XCTAssertTrue(model.moveTab(terminal, toProject: project.id, group: nil, at: 1, announce: .sidebar))
        XCTAssertEqual(try tab(terminal).projectID, project.id)
        XCTAssertEqual(model.tabs(in: project.id).map(\.id), [first, terminal])
        XCTAssertTrue(model.tabs(in: homeID).isEmpty)
        XCTAssertEqual(model.selectedTabID, terminal, "the open tab stays open")
        XCTAssertEqual(model.toast?.text, "Moved to \(project.name)")
        XCTAssertNil(model.toast?.action)
        XCTAssertEqual(heard, [terminal])
        XCTAssertFalse(model.moveTab(terminal, toProject: project.id, group: nil, at: 0), "already there")

        model.updateTab(first) { $0.kind = .claudeCode }
        XCTAssertFalse(model.canMoveTab(first, toProject: homeID), "an agent stays in its folder")
        let sample = try XCTUnwrap(model.projects.first { $0.folder == nil })
        XCTAssertFalse(model.canMoveTab(terminal, toProject: sample.id), "a sample project has no folder")
    }

    /// Figma AG1 to AG3: a Home agent working inside a project's folder is offered that project and moves there as a
    /// Terminal does, with nothing typed into it. One working elsewhere, or in a worktree, doesn't move.
    func testAnAgentMovesOnlyToTheProjectThatHoldsItsFolder() async throws {
        model = WorkspaceModel(source: SampleWorkspace(busy: false), homeFolder: Worktrees.canonical(home.path))
        let starter = await starter()
        let project = try project()
        model.showAll()
        let agent = try XCTUnwrap(starter.openTerminal(at: try XCTUnwrap(starter.placementForNewTab())))
        let homeID = try XCTUnwrap(model.homeProjectID)
        XCTAssertEqual(try tab(agent).projectID, homeID)
        let inside = (folder as NSString).appendingPathComponent("src")
        model.updateTab(agent) { $0.kind = .claudeCode }
        model.setLaunch(TabLaunch(kind: .claudeCode, agentName: "Claude 1", projectFolder: model.homeFolder,
                                  workingFolder: inside, task: "", state: .started, typed: true), for: agent)
        var heard: [String] = []
        model.tabChangedProject = { heard.append($0) }

        XCTAssertEqual(model.suggestedProject(for: agent)?.id, project.id)
        XCTAssertTrue(model.canMoveTab(agent, toProject: project.id))
        XCTAssertTrue(model.moveTab(agent, toProject: project.id, group: nil, at: 0, announce: .sidebar))
        XCTAssertEqual(try tab(agent).projectID, project.id)
        XCTAssertEqual(try tab(agent).kind, .claudeCode)
        XCTAssertEqual(model.launches[agent]?.workingFolder, inside, "the agent goes on where it was")
        XCTAssertEqual(model.launches[agent]?.projectFolder, folder, "it starts again under the project's rules")
        XCTAssertEqual(model.toast?.text, "Moved to \(project.name)")
        XCTAssertNil(model.suggestedProject(for: agent), "only Home agents get the chip")

        model.setLaunch(TabLaunch(kind: .claudeCode, agentName: "Claude 1", projectFolder: folder,
                                  workingFolder: home.path, task: "", state: .started, typed: true), for: agent)
        XCTAssertTrue(model.moveTab(agent, toProject: homeID, group: nil, at: 0), "back to Home: it holds every folder")
        XCTAssertEqual(model.launches[agent]?.projectFolder, folder, "Home's rules never become an agent's")
        XCTAssertNil(model.suggestedProject(for: agent))
        XCTAssertFalse(model.canMoveTab(agent, toProject: project.id), "it works outside the project's folder")
        XCTAssertFalse(model.canMoveTab(agent, toProject: try XCTUnwrap(model.projects.first { $0.folder == nil }).id))
        XCTAssertFalse(WorkspaceModel.folder("/a/app", holds: "/a/apple"))
        XCTAssertTrue(WorkspaceModel.folder("/a/app/", holds: "/a/app/x/../y"))
        XCTAssertTrue(heard.allSatisfy { $0 == agent })
    }

    /// A Home agent that never cds but writes its files in a project's folder (`agentRepos`) is offered it and moves
    /// there, going on from its own folder.
    func testAHomeAgentThatWritesInAProjectMovesThere() async throws {
        model = WorkspaceModel(source: SampleWorkspace(busy: false), homeFolder: Worktrees.canonical(home.path))
        let starter = await starter()
        let project = try project()
        model.showAll()
        let agent = try XCTUnwrap(starter.openTerminal(at: try XCTUnwrap(starter.placementForNewTab())))
        model.updateTab(agent) { $0.kind = .claudeCode }
        model.setLaunch(TabLaunch(kind: .claudeCode, agentName: "Claude 1", projectFolder: model.homeFolder,
                                  workingFolder: model.homeFolder, task: "", state: .started, typed: true), for: agent)
        XCTAssertNil(model.suggestedProject(for: agent))
        XCTAssertFalse(model.canMoveTab(agent, toProject: project.id))

        model.setAgentRepo(folder + "x", for: agent)
        XCTAssertFalse(model.canMoveTab(agent, toProject: project.id), "a folder that only starts the same isn't it")
        model.setAgentRepo(folder, for: agent)
        XCTAssertEqual(model.suggestedProject(for: agent)?.id, project.id)
        XCTAssertTrue(model.moveTab(agent, toProject: project.id, group: nil, at: 0, announce: .sidebar))
        XCTAssertEqual(try tab(agent).projectID, project.id)
        XCTAssertEqual(model.launches[agent]?.workingFolder, model.homeFolder, "it resumes where it started")
        XCTAssertEqual(model.launches[agent]?.projectFolder, folder, "under the project's rules")
    }

    /// An older move's ⌘Z leaves a Terminal that changed project since where it is now.
    func testUndoLeavesATerminalThatChangedProject() async throws {
        model = WorkspaceModel(source: SampleWorkspace(busy: false), homeFolder: Worktrees.canonical(home.path))
        let starter = await starter()
        let (project, group, first, _) = try projectWithGroup(starter)
        XCTAssertTrue(model.moveTab(first, toGroup: nil))
        model.showAll()
        let homeTab = try XCTUnwrap(starter.openTerminal(at: try XCTUnwrap(starter.placementForNewTab())))
        XCTAssertTrue(model.moveTab(first, toProject: try XCTUnwrap(model.homeProjectID), group: nil, at: 0))
        XCTAssertTrue(model.undoMove())
        XCTAssertEqual(try tab(first).projectID, model.homeProjectID)
        XCTAssertNil(try tab(first).groupID)
        XCTAssertEqual(model.tabs(in: try XCTUnwrap(model.homeProjectID)).map(\.id).sorted(), [first, homeTab].sorted())
        XCTAssertNil(model.group(group.id).flatMap { g in model.tabs(inGroup: g.id).first { $0.id == first } })
        _ = project
    }

    /// Before any project there is still a Terminal: ⌘T opens one in the home folder and All shows it.
    func testNewTabWithNoProjectGoesHome() async throws {
        struct Empty: WorkspaceSource {
            func snapshot() -> WorkspaceSnapshot {
                WorkspaceSnapshot(projects: [], groups: [], tabs: [], asks: [:], inspectors: [:])
            }
        }
        model = WorkspaceModel(source: Empty(), homeFolder: Worktrees.canonical(home.path))
        let starter = await starter()
        let tab = try XCTUnwrap(starter.openTerminal(at: try XCTUnwrap(starter.placementForNewTab())))
        XCTAssertEqual(model.selectedTabID, tab)
        XCTAssertTrue(model.allShown)
        XCTAssertTrue(model.listedProjects.isEmpty)
    }

    /// An agent in the home folder could read all of it: every start there asks for a project's folder instead.
    func testNoAgentStartsInHome() async throws {
        model = WorkspaceModel(source: SampleWorkspace(busy: false), homeFolder: Worktrees.canonical(home.path))
        let starter = await starter()
        var asked = 0
        starter.pickProjectForAgent = { asked += 1 }
        model.showAll()
        let placement = try XCTUnwrap(starter.placementForNewTab())
        let homeProject = try XCTUnwrap(model.projects.first { $0.id == placement.projectID })

        await starter.startAgent(.claudeCode, at: placement)
        let started = await starter.start(task: "tidy up", kind: .claudeCode, model: nil, newWorktree: false,
                                          in: homeProject)
        XCTAssertFalse(started)
        XCTAssertEqual(asked, 2)
        XCTAssertTrue(model.tabs(in: homeProject.id).isEmpty)
        XCTAssertFalse(fake.calls.contains { $0.hasPrefix("servers") }, "nothing was set up for an agent")
    }

    func testPlacementForAGroupIsLastInIt() async throws {
        let starter = await starter()
        let (project, group, _, _) = try projectWithGroup(starter)
        XCTAssertEqual(starter.placement(forGroup: group),
                       TabStarter.Placement(projectID: project.id, groupID: group.id, afterTab: nil, folder: folder))
    }

    // MARK: Terminal

    func testOpenTerminalInARealProject() async throws {
        let starter = await starter()
        let (project, group, first, second) = try projectWithGroup(starter)
        var added: String?
        starter.onQuickAdded = { added = $0 }

        starter.openTerminal(at: try XCTUnwrap(starter.placementForNewTab()))
        let id = try XCTUnwrap(model.selectedTabID)
        XCTAssertEqual(added, id)
        XCTAssertEqual(model.tabs(inGroup: group.id).map(\.id), [first, id, second], "right after the open tab")
        let item = try tab(id)
        XCTAssertEqual(item.kind, .shell)
        XCTAssertEqual(item.title, "Terminal")
        XCTAssertEqual(item.projectID, project.id)
        XCTAssertEqual(item.status, .idle)
        XCTAssertNil(item.model)
        XCTAssertEqual(model.toast?.text, "Opened Terminal · filed under Work")
        XCTAssertEqual(model.toast?.action, "Move")

        let launch = try XCTUnwrap(model.launches[id])
        XCTAssertEqual(launch.state, .plain)
        XCTAssertEqual(launch.kind, .shell)
        XCTAssertEqual(launch.workingFolder, folder)
        XCTAssertEqual(launch.projectFolder, folder)
        XCTAssertNil(launch.worktree)
        XCTAssertNil(launch.scriptID)
        XCTAssertEqual(surfaces.folder(for: id), folder)
        XCTAssertNil(surfaces.pendingLine(for: id))

        // Nothing written, no agent's permissions.
        XCTAssertFalse(FileManager.default.fileExists(atPath: StartScript.folder(home: home).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: permissionsFile.path))
        XCTAssertEqual(fake.count("servers"), 0)

        // The branch follows from git, as the row's detail too.
        await waitUntil("branch") { (try? tab(id).branch) == "dev" }
        XCTAssertEqual(try tab(id).subtitle, "Terminal · dev")
    }

    func testAddingIntoAFoldedGroupOpensIt() async throws {
        let starter = await starter()
        let (_, group, first, second) = try projectWithGroup(starter)
        model.toggleGroup(group.id)
        XCTAssertTrue(model.isCollapsed(group.id))
        starter.openTerminal(at: starter.placement(forGroup: group))
        let id = try XCTUnwrap(model.selectedTabID)
        XCTAssertFalse(model.isCollapsed(group.id))
        XCTAssertEqual(model.tabs(inGroup: group.id).map(\.id), [first, second, id], "last in the group")
    }

    func testATerminalWithNoBranchShowsNoDot() {
        var item = TabItem(id: "t", projectID: "p", groupID: nil, title: "Terminal", kind: .shell,
                           agentName: "Terminal", model: nil, branch: "", status: .idle, detail: "", last: "",
                           next: nil, lastSeen: "now")
        XCTAssertEqual(item.subtitle, "Terminal")
        item.detail = "main"
        XCTAssertEqual(item.subtitle, "Terminal · main")
    }

    // MARK: Agent

    func testStartAgentReusesTheLastModelWithNoTask() async throws {
        let starter = await starter()
        let project = try project()
        lastStarts.record(kind: .claudeCode, model: "opus", projectFolder: folder)
        lastStarts.record(kind: .claudeCode, model: "sonnet", projectFolder: nil)
        XCTAssertEqual(lastStarts.pick(kind: .claudeCode, projectFolder: nil)?.model, "sonnet")
        var added: String?
        starter.onQuickAdded = { added = $0 }
        let name = model.nextAgentName(.claudeCode)

        await starter.startAgent(.claudeCode, at: try XCTUnwrap(starter.placementForNewTab()))
        let id = try XCTUnwrap(model.selectedTabID)
        XCTAssertEqual(added, id)
        let item = try tab(id)
        XCTAssertEqual(item.title, "New session")
        XCTAssertEqual(item.kind, .claudeCode)
        XCTAssertEqual(item.agentName, name)
        XCTAssertEqual(item.model, "Opus")
        XCTAssertEqual(item.status, .working)
        XCTAssertNil(item.groupID)
        XCTAssertEqual(model.toast?.text, "Started \(name) · not filed")

        let launch = try XCTUnwrap(model.launches[id])
        XCTAssertEqual(launch.state, .starting)
        XCTAssertEqual(launch.model, "opus")
        XCTAssertEqual(launch.task, "")
        XCTAssertEqual(fake.calls.filter { $0.hasPrefix("servers") }, ["servers \(folder!) claudeCode"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: permissionsFile.path))

        // The script starts the last model and no task: no task file, nothing after the words.
        let script = StartScript(id: try XCTUnwrap(launch.scriptID), folder: StartScript.folder(home: home))
        let text = try String(contentsOf: script.scriptURL, encoding: .utf8)
        XCTAssertTrue(text.contains("'--model' 'opus'"), text)
        XCTAssertFalse(text.contains("prompt"), text)
        XCTAssertFalse(FileManager.default.fileExists(atPath: script.promptURL.path))
        XCTAssertEqual(surfaces.folder(for: id), folder)
        XCTAssertEqual(surfaces.pendingLine(for: id), script.typedLine)

        // Recorded again: the overall pick is this start's.
        XCTAssertEqual(lastStarts.pick(kind: .claudeCode, projectFolder: nil)?.model, "opus")
        XCTAssertEqual(lastStarts.pick(kind: .claudeCode, projectFolder: folder)?.model, "opus")

        try Data("started\n".utf8).write(to: script.statusURL)
        surfaces.typePending(id)
        await waitUntil("started") { model.launches[id]?.state == .started }
    }

    func testStartAgentNeverStartedUsesDefault() async throws {
        let starter = await starter()
        let (_, group, first, second) = try projectWithGroup(starter)
        await starter.startAgent(.codex, at: starter.placement(forGroup: group))
        let id = try XCTUnwrap(model.selectedTabID)
        XCTAssertEqual(model.tabs(inGroup: group.id).map(\.id), [first, second, id])
        XCTAssertNil(model.launches[id]?.model)
        XCTAssertEqual(try tab(id).model, "GPT-6", "Default shows the agent's own default model")
        XCTAssertEqual(fake.count("codexTrust"), 1)
        let pick = try XCTUnwrap(lastStarts.pick(kind: .codex, projectFolder: folder))
        XCTAssertNil(pick.model)
        XCTAssertTrue(pick.here)
    }

    func testCardStartsAreRemembered() async throws {
        let starter = await starter()
        let project = try project()
        _ = await starter.start(task: "fix the flaky test", kind: .claudeCode, model: "sonnet", newWorktree: false,
                                in: project)
        XCTAssertEqual(lastStarts.pick(kind: .claudeCode, projectFolder: folder)?.model, "sonnet")
        _ = await starter.start(task: "tail the logs", kind: .shell, model: nil, newWorktree: false, in: project)
        XCTAssertNil(lastStarts.pick(kind: .shell, projectFolder: folder))
    }

    // MARK: Reuse line

    func testReuseLine() async throws {
        let starter = await starter()
        let project = try project()
        let sample = try XCTUnwrap(model.projects.first { $0.folder == nil })

        // Never started: what Default means, else "Default".
        XCTAssertEqual(starter.reuseLine(for: .claudeCode, project: project), "Opus")
        XCTAssertEqual(starter.reuseLine(for: .openCode, project: project), "Default")
        XCTAssertEqual(starter.reuseLine(for: .copilot, project: project), "Default")

        lastStarts.record(kind: .claudeCode, model: "sonnet", projectFolder: folder)
        XCTAssertEqual(starter.reuseLine(for: .claudeCode, project: project), "Sonnet · last used here")
        XCTAssertEqual(starter.reuseLine(for: .claudeCode, project: sample), "Sonnet · last used")

        lastStarts.record(kind: .claudeCode, model: "opus-legacy", projectFolder: folder)
        XCTAssertEqual(starter.reuseLine(for: .claudeCode, project: project), "opus-legacy · last used here")

        lastStarts.record(kind: .codex, model: nil, projectFolder: folder)
        XCTAssertEqual(starter.reuseLine(for: .codex, project: project), "GPT-6 · last used here")
        lastStarts.record(kind: .openCode, model: nil, projectFolder: nil)
        XCTAssertEqual(starter.reuseLine(for: .openCode, project: project), "Default · last used")
        lastStarts.record(kind: .openCode, model: "anthropic/claude-sonnet-5", projectFolder: folder)
        XCTAssertEqual(starter.reuseLine(for: .openCode, project: project), "claude-sonnet-5 · last used here")
    }

    // MARK: LastStarts

    func testLastStartsRoundTrip() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let first = LastStarts(defaults: defaults)
        XCTAssertNil(first.pick(kind: .claudeCode, projectFolder: "/a"))
        first.record(kind: .claudeCode, model: "opus", projectFolder: "/a")
        first.record(kind: .codex, model: nil, projectFolder: "/a")
        first.record(kind: .claudeCode, model: "haiku", projectFolder: nil)
        first.record(kind: .shell, model: nil, projectFolder: "/a")
        XCTAssertNotNil(defaults.data(forKey: LastStarts.key))

        let again = LastStarts(defaults: defaults)
        XCTAssertEqual(again.saved, first.saved)
        let here = try XCTUnwrap(again.pick(kind: .claudeCode, projectFolder: "/a"))
        XCTAssertEqual(here.model, "opus")
        XCTAssertTrue(here.here)
        let elsewhere = try XCTUnwrap(again.pick(kind: .claudeCode, projectFolder: "/b"))
        XCTAssertEqual(elsewhere.model, "haiku")
        XCTAssertFalse(elsewhere.here)
        // Default is remembered as Default, not as never started.
        let codex = try XCTUnwrap(again.pick(kind: .codex, projectFolder: "/a"))
        XCTAssertNil(codex.model)
        XCTAssertTrue(codex.here)
        XCTAssertNil(again.pick(kind: .shell, projectFolder: "/a"))
        XCTAssertNil(again.pick(kind: .openCode, projectFolder: "/a"))
    }

    func testLastStartsKeepsTheNewestProjects() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let starts = LastStarts(defaults: defaults)
        for i in 0...LastStarts.projectLimit { starts.record(kind: .codex, model: "m\(i)", projectFolder: "/p\(i)") }
        starts.record(kind: .codex, model: "again", projectFolder: "/p1")
        starts.record(kind: .codex, model: "new", projectFolder: "/new")
        XCTAssertEqual(starts.saved.projects.count, LastStarts.projectLimit)
        XCTAssertNil(starts.saved.projects["/p0"])
        XCTAssertNil(starts.saved.projects["/p2"])
        XCTAssertNotNil(starts.saved.projects["/p1"])
        XCTAssertEqual(LastStarts(defaults: defaults).pick(kind: .codex, projectFolder: "/p1")?.model, "again")
    }

    // MARK: Sample projects

    func testSampleProjectQuickAddsAreSampleTabs() async throws {
        let starter = await starter()
        let sample = try XCTUnwrap(model.selectedProject)
        XCTAssertNil(sample.folder)
        let group = try XCTUnwrap(model.groups(in: sample.id).first)
        var added: [String] = []
        starter.onQuickAdded = { added.append($0) }

        starter.openTerminal(at: starter.placement(forGroup: group))
        let terminal = try XCTUnwrap(model.selectedTabID)
        XCTAssertEqual(try tab(terminal).kind, .shell)
        XCTAssertEqual(try tab(terminal).title, "Terminal")
        XCTAssertEqual(model.tabs(inGroup: group.id).last?.id, terminal)

        lastStarts.record(kind: .claudeCode, model: "haiku", projectFolder: nil)
        await starter.startAgent(.claudeCode, at: try XCTUnwrap(starter.placementForNewTab()))
        let agent = try XCTUnwrap(model.selectedTabID)
        let item = try tab(agent)
        XCTAssertEqual(item.title, "New session")
        XCTAssertEqual(item.kind, .claudeCode)
        XCTAssertEqual(item.model, "Haiku")
        let order = model.tabs(inGroup: group.id).map(\.id)
        XCTAssertEqual(order.firstIndex(of: agent), order.firstIndex(of: terminal).map { $0 + 1 })

        XCTAssertEqual(added, [terminal, agent])
        XCTAssertNil(model.launches[terminal])
        XCTAssertNil(model.launches[agent])
        XCTAssertNil(surfaces.folder(for: terminal))
        XCTAssertTrue(fake.calls.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".coral").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: permissionsFile.path))
    }

    /// A model picked in a chat "for new chats too" is the next start's; the composer still opens on the last agent.
    func testAModelForNewChatsIsNotAStart() {
        lastStarts.record(kind: .codex, model: nil, projectFolder: folder)
        lastStarts.record(kind: .claudeCode, model: "opus", started: false, projectFolder: folder)
        XCTAssertEqual(lastStarts.pick(kind: .claudeCode, projectFolder: folder)?.model, "opus")
        XCTAssertEqual(lastStarts.lastKind, .codex)
        XCTAssertEqual(LastStarts(defaults: UserDefaults(suiteName: suite)!).lastKind, .codex)
    }
}
