import XCTest
@testable import CoralTerminal

/// One project laid out for Overview: a tab that asks, one working, one done with changes, one done without,
/// a worktree tab, a Terminal with a server running, and an idle Terminal; and a second project with only an
/// idle Terminal, which Overview has nothing to list for.
private struct BoardSource: WorkspaceSource {
    func snapshot() -> WorkspaceSnapshot {
        let project = Project(id: "p", name: "core-api", path: "~/code/core-api", color: RGB(hex: 0xE5584A))
        let quiet = Project(id: "q", name: "quiet", path: "~/code/quiet", color: RGB(hex: 0x2F6FD6))
        func tab(_ id: String, _ project: String = "p", group: String? = "g", kind: AgentKind = .claudeCode,
                 name: String, status: AgentStatus, last: String = "") -> TabItem {
            TabItem(id: id, projectID: project, groupID: group, title: "Title \(id)", kind: kind, agentName: name,
                    model: kind == .shell ? nil : "Opus", branch: "main", status: status,
                    detail: kind == .shell ? "main" : "4m", last: last, next: nil, lastSeen: "now")
        }
        let tabs = [
            tab("asks", name: "Claude 1", status: .working),
            tab("busy", kind: .codex, name: "Codex 1", status: .working, last: "running the tests."),
            tab("finished", name: "Claude 2", status: .done, last: "ranked the results."),
            tab("plain-done", name: "Claude 3", status: .done, last: "wrote the notes."),
            tab("wt", name: "Claude 4", status: .idle),
            tab("server", group: nil, kind: .shell, name: "Terminal", status: .idle),
            tab("idle", group: nil, kind: .shell, name: "Terminal", status: .idle),
            tab("lonely", "q", group: nil, kind: .shell, name: "Terminal", status: .idle),
        ]
        let server = TabInspector(thisTurn: [], changes: [], contextUsed: 0, handOffAt: 0.8,
                                  running: [TabInspector.Row(label: ":3000", value: "api dev server")])
        return WorkspaceSnapshot(projects: [project, quiet],
                                 groups: [TabGroup(id: "g", projectID: "p", name: "Search speed", tint: .purple)],
                                 tabs: tabs, asks: [:], inspectors: ["server": server])
    }
}

/// All's Overview (AO1): Home with an idle Terminal, core-api with a working agent, a worktree tab and a server,
/// web-app with an agent that will ask, and a project with no tabs, which gets no card.
private struct AllBoardSource: WorkspaceSource {
    static let home = "/tmp/coral-all-board-home"

    func snapshot() -> WorkspaceSnapshot {
        let home = Project(id: "h", name: Project.homeName, path: "~", color: RGB(hex: 0x5C5E69), folder: Self.home)
        let core = Project(id: "c", name: "core-api", path: "~/code/core-api", color: RGB(hex: 0xE5584A))
        let web = Project(id: "w", name: "web-app", path: "~/code/web-app", color: RGB(hex: 0x2F6FD6))
        let empty = Project(id: "e", name: "support-tools", path: "~/code/support-tools", color: RGB(hex: 0x8E8E93))
        func tab(_ id: String, _ project: String, kind: AgentKind = .claudeCode, name: String,
                 status: AgentStatus, last: String = "") -> TabItem {
            TabItem(id: id, projectID: project, groupID: nil, title: "Title \(id)", kind: kind, agentName: name,
                    model: kind == .shell ? nil : "Opus", branch: "main", status: status,
                    detail: kind == .shell ? "main" : "4m", last: last, next: nil, lastSeen: "now")
        }
        let tabs = [
            tab("home-term", "h", kind: .shell, name: "Terminal", status: .idle),
            tab("cache", "c", kind: .codex, name: "Codex 2", status: .working, last: "running the tests"),
            tab("wt", "c", name: "Claude 4", status: .idle),
            tab("api", "c", kind: .shell, name: "Terminal", status: .idle),
            tab("dark", "w", name: "Claude 1", status: .working),
        ]
        let server = TabInspector(thisTurn: [], changes: [], contextUsed: 0, handOffAt: 0.8,
                                  running: [TabInspector.Row(label: ":3000", value: "api dev server")])
        return WorkspaceSnapshot(projects: [home, core, web, empty], groups: [], tabs: tabs, asks: [:],
                                 inspectors: ["api": server])
    }
}

/// A sample project with two groups, A and B, holding only idle Terminals: Overview has nothing to list, so it
/// shows its own start card.
private struct TwoQuietGroupsSource: WorkspaceSource {
    func snapshot() -> WorkspaceSnapshot {
        let project = Project(id: "p", name: "core-api", path: "~/code/core-api", color: RGB(hex: 0xE5584A))
        func terminal(_ id: String, group: String) -> TabItem {
            TabItem(id: id, projectID: "p", groupID: group, title: "Terminal", kind: .shell, agentName: "Terminal",
                    model: nil, branch: "main", status: .idle, detail: "main", last: "", next: nil, lastSeen: "now")
        }
        return WorkspaceSnapshot(projects: [project],
                                 groups: [TabGroup(id: "a", projectID: "p", name: "A", tint: .purple),
                                          TabGroup(id: "b", projectID: "p", name: "B", tint: .none)],
                                 tabs: [terminal("t-a", group: "a"), terminal("t-b", group: "b")],
                                 asks: [:], inspectors: [:])
    }
}

/// The ⌘N floating composer, Overview's sections, Terminal as the agent tabs' first face, and S6 closing the
/// other tabs open in a removed worktree. Fake seams over temp folders: nothing runs, no CLI, no git, and the
/// real home folder and defaults are never touched.
@MainActor
final class ComposerOverviewTests: XCTestCase {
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
    private var suites: [String] = []
    private var lastStarts: LastStarts!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ComposerOverviewTests-\(UUID().uuidString)")
        home = root.appendingPathComponent("home", isDirectory: true)
        let project = root.appendingPathComponent("app", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        folder = Worktrees.canonical(project.path)
        fake = Fake()
        model = WorkspaceModel(source: SampleWorkspace(busy: false))
        surfaces = SurfaceStore()
        XCTAssertFalse(surfaces.hasEngine)
        lastStarts = LastStarts(defaults: try defaults())
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        for suite in suites { UserDefaults().removePersistentDomain(forName: suite) }
    }

    /// A fresh defaults suite of this test's own, removed after.
    private func defaults() throws -> UserDefaults {
        let suite = "ComposerOverviewTests-\(UUID().uuidString)"
        suites.append(suite)
        return try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    /// A window's UI on its own defaults, its faces following the model's launches as the window wires them.
    private func makeUI(_ model: WorkspaceModel? = nil) throws -> WorkspaceUI {
        let ui = WorkspaceUI(defaults: try defaults())
        let model = model ?? self.model!
        ui.isTerminalOnly = { model.launches[$0] != nil }
        return ui
    }

    /// Claude Code and Codex installed (paths that don't exist: nothing runs them), the sample model lists.
    private func catalog() async -> AgentCatalog {
        let bin = root.appendingPathComponent("bin")
        let installed = [
            InstalledAgent(kind: .claudeCode, executable: bin.appendingPathComponent("claude"), version: "2.1.311"),
            InstalledAgent(kind: .codex, executable: bin.appendingPathComponent("codex"), version: "0.162.0"),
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

    private func starter(_ model: WorkspaceModel? = nil) async -> TabStarter {
        let fake = fake!
        var seams = TabStarter.Seams(
            home: home,
            catalog: await catalog(),
            permissions: PermissionsStore(fileURL: root.appendingPathComponent("permissions.json"), guard: nil),
            servers: { _, _ in [] },
            codexTrust: { _ in nil },
            createWorktree: { repo, _ in
                fake.record("createWorktree")
                return Worktree(repo: repo, path: repo + "-wt", branch: "wt/task")
            },
            repoTop: { folder in folder },
            currentBranch: { _ in "dev" },
            uncommitted: { _ in
                fake.record("uncommitted")
                return 2
            },
            removeWorktree: { worktree in
                fake.record("removeWorktree \(worktree.path)")
                return false
            },
            lastStarts: lastStarts)
        seams.pollInterval = .milliseconds(10)
        return TabStarter(actions: (model ?? self.model).actions, surfaces: surfaces, seams: seams)
    }

    private func project() throws -> Project {
        let id = model.addProject(folder: folder).id
        return try XCTUnwrap(model.projects.first { $0.id == id })
    }

    private func tab(_ id: String, in model: WorkspaceModel? = nil) throws -> TabItem {
        try XCTUnwrap((model ?? self.model).tabs.first { $0.id == id })
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 3, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !condition(), Date() < end { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "timed out waiting for \(what)")
    }

    // MARK: Opening the composer (edge case 1)

    func testNewAgentOpensTheComposerOnNoGroup() throws {
        let ui = try makeUI()
        let open = try XCTUnwrap(model.selectedTab)
        XCTAssertNotNil(open.groupID)
        // ⌘N and New agent land the tab loose, whatever group the open tab is in.
        ui.toggleComposer(model: model)
        XCTAssertTrue(ui.composerShown)
        XCTAssertNil(ui.composerGroup, "No group")
        XCTAssertFalse(ui.composerNewGroup)
        XCTAssertEqual(model.selectedTabID, open.id, "you stay on your tab")
        XCTAssertFalse(ui.homeShown)

        // While it shows, the keyboard goes to its task box, never the terminal under it.
        let terminal = ui.terminalFocusRequest
        let card = ui.composerCardFocusRequest
        ui.focusTerminal()
        XCTAssertEqual(ui.terminalFocusRequest, terminal)
        XCTAssertEqual(ui.composerCardFocusRequest, card + 1)

        // ⌘N again (the toggle) closes it, and the open tab takes the keyboard back.
        ui.toggleComposer(model: model)
        XCTAssertFalse(ui.composerShown)
        XCTAssertEqual(ui.terminalFocusRequest, terminal + 1)
    }

    func testComposerOnOverviewStartsOnNoGroup() throws {
        let ui = try makeUI()
        let project = try XCTUnwrap(model.selectedProject)
        let other = try XCTUnwrap(model.groups(in: project.id).dropFirst().first)
        let tabThere = try XCTUnwrap(model.tabs(inGroup: other.id).first)
        model.selectTab(tabThere.id)
        ui.showHome()
        ui.showComposer(model: model)
        XCTAssertTrue(ui.composerShown)
        XCTAssertNil(ui.composerGroup, "No group")
        XCTAssertTrue(ui.homeShown, "Overview stays under it")

        // ⌘1 (Overview) with it open closes it.
        ui.showHome()
        XCTAssertFalse(ui.composerShown)
    }

    func testALooseOpenTabStartsOnNoGroupAndAGroupsNewAgentPresetsIt() throws {
        let ui = try makeUI()
        let open = try XCTUnwrap(model.selectedTab)
        XCTAssertTrue(model.moveTab(open.id, toGroup: nil))
        ui.showComposer(model: model)
        XCTAssertNil(ui.composerGroup, "No group")
        ui.hideComposer()

        // A group's "⌄ › New agent…" presets that group.
        let release = try XCTUnwrap(model.group("release-2"))
        ui.showComposer(model: model, group: release.id)
        XCTAssertEqual(ui.composerGroup, release.id)
        ui.setComposerGroup(nil)
        XCTAssertNil(ui.composerGroup)
        ui.pickComposerNewGroup()
        XCTAssertTrue(ui.composerNewGroup)
        ui.setComposerGroup(release.id)
        XCTAssertFalse(ui.composerNewGroup)
        XCTAssertEqual(ui.composerGroup, release.id)
    }

    func testNewAgentOnAnEmptyOverviewFocusesItsOwnCard() throws {
        let ui = try makeUI()
        _ = try project()
        XCTAssertNil(model.selectedTab)
        XCTAssertTrue(WorkspaceUI.overviewShowsCard(model: model, ui: ui))
        ui.showComposer(model: model)
        XCTAssertFalse(ui.composerShown, "no second card over the empty state's own")
        XCTAssertTrue(ui.homeShown)
    }

    func testAGroupsNewAgentFloatsOverAnEmptyOverviewOnThatGroup() throws {
        let model = WorkspaceModel(source: TwoQuietGroupsSource())
        let ui = try makeUI(model)
        ui.showHome()
        XCTAssertTrue(WorkspaceUI.overviewShowsCard(model: model, ui: ui))

        // ⌘N there focuses Overview's own card, which starts loose.
        ui.showComposer(model: model)
        XCTAssertFalse(ui.composerShown)

        // B's "⌄ › New agent…" floats the composer on B.
        ui.showComposer(model: model, group: "b")
        XCTAssertTrue(ui.composerShown)
        XCTAssertEqual(ui.composerGroup, "b")
        XCTAssertFalse(ui.composerNewGroup)
        let id = try XCTUnwrap(model.startAgent(task: "fix the flaky test", kind: .codex, model: "GPT-5",
                                                newWorktree: false, group: ui.composerGroup,
                                                newGroup: ui.composerNewGroup))
        XCTAssertEqual(try tab(id, in: model).groupID, "b")
        XCTAssertEqual(model.tabs(inGroup: "b").map(\.id), ["t-b", id])
        XCTAssertEqual(model.toast?.text, "Started \(try tab(id, in: model).agentName) · filed under B")
    }

    func testShowingTheComposerWhileAStartIsInFlightDoesNothing() throws {
        let ui = try makeUI()
        ui.showComposer(model: model)
        let group = ui.composerGroup
        ui.liftComposer()
        // The first show's own focus ask lands next turn.
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let card = ui.composerCardFocusRequest
        ui.showComposer(model: model, group: "release-2")
        XCTAssertTrue(ui.composerLifted, "the start in flight goes on")
        XCTAssertTrue(ui.composerShown)
        XCTAssertEqual(ui.composerGroup, group)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(ui.composerCardFocusRequest, card, "the hidden box isn't focused")
    }

    func testLiftingTheComposerReleasesTheKeyboard() throws {
        let ui = try makeUI()
        var released = 0
        ui.releaseKeyboard = { released += 1 }
        ui.showComposer(model: model)
        XCTAssertEqual(released, 0)
        ui.liftComposer()
        XCTAssertEqual(released, 1)
    }

    func testWhileLiftedEveryKeyWithoutCommandIsTaken() {
        // Typing, digits, Esc, ↵, Tab, arrows and ⌃ keys never reach the hidden box or the open tab's card.
        XCTAssertTrue(WorkspaceWindowController.liftedComposerTakes(mods: [], key: "a"))
        XCTAssertTrue(WorkspaceWindowController.liftedComposerTakes(mods: [], key: "1"))
        XCTAssertTrue(WorkspaceWindowController.liftedComposerTakes(mods: [], key: "\u{1b}"))
        XCTAssertTrue(WorkspaceWindowController.liftedComposerTakes(mods: [], key: "\r"))
        XCTAssertTrue(WorkspaceWindowController.liftedComposerTakes(mods: .shift, key: "a"))
        XCTAssertTrue(WorkspaceWindowController.liftedComposerTakes(mods: .option, key: "d"))
        XCTAssertTrue(WorkspaceWindowController.liftedComposerTakes(mods: .control, key: "1"))
        // A second ⌘N is dropped too; other ⌘ shortcuts go on.
        XCTAssertTrue(WorkspaceWindowController.liftedComposerTakes(mods: .command, key: "n"))
        XCTAssertFalse(WorkspaceWindowController.liftedComposerTakes(mods: .command, key: "k"))
        XCTAssertFalse(WorkspaceWindowController.liftedComposerTakes(mods: .command, key: "q"))
        XCTAssertFalse(WorkspaceWindowController.liftedComposerTakes(mods: [.command, .shift], key: "n"))
    }

    func testRightClicksOnRowsAreDroppedWhileTheCloseSheetShows() {
        XCTAssertEqual(WorkspaceWindowController.secondaryClick(onRow: true, sheetOpen: false), .rowMenu)
        XCTAssertEqual(WorkspaceWindowController.secondaryClick(onRow: true, sheetOpen: true), .swallow)
        XCTAssertEqual(WorkspaceWindowController.secondaryClick(onRow: false, sheetOpen: true), .passOn)
        XCTAssertEqual(WorkspaceWindowController.secondaryClick(onRow: false, sheetOpen: false), .passOn)
    }

    func testASampleStartLandsAsARealStartDoes() async throws {
        let ui = try makeUI()
        ui.showComposer(model: model)
        ui.liftComposer()
        let id = try XCTUnwrap(model.startAgent(task: "fix the flaky test", kind: .codex, model: "GPT-5",
                                                newWorktree: false, group: ui.composerGroup,
                                                newGroup: ui.composerNewGroup))
        ui.showHome()
        let terminal = ui.terminalFocusRequest
        // No flight (as with Reduce Motion): the landing runs at once.
        ui.landStartedTab(id, model: model)
        XCTAssertFalse(ui.homeShown)
        XCTAssertFalse(ui.composerShown, "the faded composer goes")
        await waitUntil("the terminal's focus") { ui.terminalFocusRequest == terminal + 1 }

        // Into a new group: its name is being typed, so the terminal doesn't take the keyboard.
        ui.showComposer(model: model)
        ui.pickComposerNewGroup()
        ui.liftComposer()
        let renamed = try XCTUnwrap(model.startAgent(task: "write the migration", kind: .claudeCode, model: nil,
                                                     newWorktree: false, group: ui.composerGroup,
                                                     newGroup: ui.composerNewGroup))
        XCTAssertNotNil(model.renamingGroupID)
        let before = ui.terminalFocusRequest
        ui.landStartedTab(renamed, model: model)
        XCTAssertFalse(ui.composerShown)
        // lint: allow sleep-then-assert: proves no focus request follows, which only waiting can show
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(ui.terminalFocusRequest, before)
    }

    func testLiftHidesTheLayerAndDropBringsItBack() throws {
        let ui = try makeUI()
        ui.showComposer(model: model)
        ui.liftComposer()
        XCTAssertTrue(ui.composerLifted)
        // While the copy flies, the keyboard asks go where they always do.
        let terminal = ui.terminalFocusRequest
        ui.focusTerminal()
        XCTAssertEqual(ui.terminalFocusRequest, terminal + 1)
        ui.dropComposer()
        XCTAssertFalse(ui.composerLifted)
        XCTAssertTrue(ui.composerShown, "nothing started: it comes back")
        ui.liftComposer()
        ui.endComposerStart()
        XCTAssertFalse(ui.composerShown)
    }

    // MARK: Composer keys (edge case 7)

    func testKeysTheComposerPassesOn() {
        // ⌘K, ⇧⌘F, ⇧⌘O close it and go on; the ⌘0 keys go on with it open; anything else types in its box.
        XCTAssertEqual(WorkspaceWindowController.composerKeyGoesOn(keyCode: 40, mods: .command, key: "k"), true)
        XCTAssertEqual(WorkspaceWindowController.composerKeyGoesOn(keyCode: 3, mods: [.command, .shift], key: "f"),
                       true)
        XCTAssertEqual(WorkspaceWindowController.composerKeyGoesOn(keyCode: 31, mods: [.command, .shift], key: "o"),
                       true)
        XCTAssertEqual(WorkspaceWindowController.composerKeyGoesOn(keyCode: 29, mods: .command, key: "0"), false)
        XCTAssertEqual(WorkspaceWindowController.composerKeyGoesOn(keyCode: 29, mods: [.command, .option], key: "0"),
                       false)
        XCTAssertNil(WorkspaceWindowController.composerKeyGoesOn(keyCode: 18, mods: [], key: "1"))
        XCTAssertNil(WorkspaceWindowController.composerKeyGoesOn(keyCode: 36, mods: .command, key: "\r"))
        XCTAssertNil(WorkspaceWindowController.composerKeyGoesOn(keyCode: 14, mods: .command, key: "e"))
    }

    // MARK: Sample starts (edge case 2)

    func testASampleStartFromTheComposerFilesIntoTheChosenGroup() throws {
        let ui = try makeUI()
        ui.showComposer(model: model, group: "release-2")
        let id = try XCTUnwrap(model.startAgent(task: "fix the flaky test", kind: .codex, model: "GPT-5",
                                                newWorktree: false, group: ui.composerGroup,
                                                newGroup: ui.composerNewGroup))
        XCTAssertEqual(try tab(id).groupID, "release-2")
        XCTAssertEqual(model.tabs(inGroup: "release-2").last?.id, id, "last in its group")
        XCTAssertEqual(model.selectedTabID, id)
        XCTAssertEqual(model.toast?.text, "Started \(try tab(id).agentName) · filed under Release 2.0")

        ui.setComposerGroup(nil)
        let loose = try XCTUnwrap(model.startAgent(task: "tidy the readme", kind: .claudeCode, model: nil,
                                                   newWorktree: false, group: ui.composerGroup,
                                                   newGroup: ui.composerNewGroup))
        XCTAssertNil(try tab(loose).groupID)
        XCTAssertEqual(model.visibleTabOrder().first, loose, "right under Overview")
    }

    func testANewAgentSampleStartLandsLooseAtTheTop() throws {
        let ui = try makeUI()
        let project = try XCTUnwrap(model.selectedProject)
        let older = try XCTUnwrap(model.startAgent(task: "older one", kind: .claudeCode, model: nil,
                                                   newWorktree: false, group: nil))
        ui.toggleComposer(model: model)
        XCTAssertNil(ui.composerGroup)
        ui.liftComposer()
        let id = try XCTUnwrap(model.startAgent(task: "fix the flaky test", kind: .codex, model: "GPT-5",
                                                newWorktree: false, group: ui.composerGroup,
                                                newGroup: ui.composerNewGroup))
        XCTAssertNil(try tab(id).groupID)
        XCTAssertEqual(model.looseTabs(in: project.id).map(\.id), [id, older], "newest first")
        XCTAssertEqual(model.visibleTabOrder().prefix(2), [id, older])
        XCTAssertEqual(model.selectedTabID, id)
        XCTAssertEqual(model.toast?.text, "Started \(try tab(id).agentName) · not filed")
        XCTAssertEqual(model.toast?.action, "Move")
        XCTAssertEqual(model.toast?.key, "⌘M")
        ui.landStartedTab(id, model: model)
        XCTAssertFalse(ui.composerShown)
    }

    func testASampleStartIntoANewGroupMakesItAndRenamesItInPlace() throws {
        let ui = try makeUI()
        let project = try XCTUnwrap(model.selectedProject)
        let before = model.groups(in: project.id).map(\.id)
        ui.showComposer(model: model)
        ui.pickComposerNewGroup()
        let id = try XCTUnwrap(model.startAgent(task: "write the migration", kind: .claudeCode, model: nil,
                                                newWorktree: false, group: ui.composerGroup,
                                                newGroup: ui.composerNewGroup))
        let groups = model.groups(in: project.id)
        XCTAssertEqual(groups.count, before.count + 1)
        let made = try XCTUnwrap(groups.last)
        XCTAssertFalse(before.contains(made.id))
        XCTAssertEqual(made.name, "New group")
        XCTAssertNotEqual(made.tint, .none)
        XCTAssertEqual(model.tabs(inGroup: made.id).map(\.id), [id])
        XCTAssertEqual(model.renamingGroupID, made.id, "its name is edited in place")
        // The inline card's start lands loose, at the top.
        let inline = try XCTUnwrap(model.startAgent(task: "another one", kind: .claudeCode, model: nil,
                                                    newWorktree: false))
        XCTAssertNil(try tab(inline).groupID)
        XCTAssertEqual(model.visibleTabOrder().first, inline)
    }

    // MARK: Real starts (edge case 3)

    func testARealStartPassesTheGroupThroughTheStarter() async throws {
        let starter = await starter()
        let project = try project()
        starter.openTerminal(at: try XCTUnwrap(starter.placementForNewTab()))
        let first = try XCTUnwrap(model.selectedTabID)
        let work = try XCTUnwrap(model.newGroup(with: first, name: "Work"))
        model.cancelGroupRename()

        let ui = try makeUI()
        model.selectTab(first)
        // The group's "⌄ › New agent…" presets it.
        ui.showComposer(model: model, group: work)
        XCTAssertEqual(ui.composerGroup, work)
        let started = await starter.start(task: "speed up search", kind: .claudeCode, model: nil, newWorktree: false,
                                          in: project, groupID: ui.composerGroup, newGroup: ui.composerNewGroup)
        XCTAssertTrue(started)
        let id = try XCTUnwrap(model.selectedTabID)
        XCTAssertNotEqual(id, first)
        XCTAssertEqual(try tab(id).groupID, work)
        XCTAssertEqual(model.tabs(inGroup: work).map(\.id), [first, id])
        XCTAssertNotNil(model.launches[id])

        // No group (⌘N, New agent): loose, at the top of the loose tabs, right under Overview.
        let older = await starter.start(task: "tail the logs", kind: .shell, model: nil, newWorktree: false,
                                        in: project, groupID: nil)
        XCTAssertTrue(older)
        let olderID = try XCTUnwrap(model.selectedTabID)
        XCTAssertEqual(model.toast?.text, "Opened Terminal · not filed")
        ui.hideComposer()
        ui.toggleComposer(model: model)
        XCTAssertNil(ui.composerGroup)
        let loose = await starter.start(task: "tidy the readme", kind: .claudeCode, model: nil, newWorktree: false,
                                        in: project, groupID: ui.composerGroup, newGroup: ui.composerNewGroup)
        XCTAssertTrue(loose)
        let looseID = try XCTUnwrap(model.selectedTabID)
        XCTAssertNil(try tab(looseID).groupID)
        XCTAssertEqual(model.looseTabs(in: project.id).map(\.id), [looseID, olderID])
        XCTAssertEqual(model.visibleTabOrder().first, looseID)
        XCTAssertEqual(model.toast?.text, "Started \(try tab(looseID).agentName) · not filed")
        XCTAssertNotNil(model.launches[looseID])

        // New group…: made with the tab in it, renamed in place.
        let made = await starter.start(task: "write the migration", kind: .claudeCode, model: nil,
                                       newWorktree: false, in: project, groupID: work, newGroup: true)
        XCTAssertTrue(made)
        let newest = try tab(try XCTUnwrap(model.selectedTabID))
        let group = try XCTUnwrap(model.group(newest.groupID))
        XCTAssertNotEqual(group.id, work)
        XCTAssertEqual(group.name, "New group")
        XCTAssertEqual(model.renamingGroupID, group.id)
        XCTAssertEqual(fake.count("createWorktree"), 0)
    }

    func testANothingStartedRealStartMakesNoGroup() async throws {
        let starter = await starter()
        let project = try project()
        let before = model.groups.count
        let started = await starter.start(task: "   ", kind: .claudeCode, model: nil, newWorktree: false,
                                          in: project, groupID: nil, newGroup: true)
        XCTAssertFalse(started)
        XCTAssertEqual(model.groups.count, before)
        XCTAssertNil(model.renamingGroupID)
    }

    // MARK: Faces (edge case 4)

    func testAgentTabsOpenOnTerminalAndCommandEStillFlipsToChat() throws {
        let ui = try makeUI()
        let agent = try XCTUnwrap(model.tabs.first { $0.isAgent })
        XCTAssertEqual(ui.face(for: agent), .terminal)
        ui.toggleFace(agent)
        XCTAssertEqual(ui.face(for: agent), .chat)
        ui.toggleFace(agent)
        XCTAssertEqual(ui.face(for: agent), .terminal)

        // A sample start's new tab opens on Terminal too.
        let id = try XCTUnwrap(model.startAgent(task: "speed up search", kind: .claudeCode, model: "Opus",
                                                newWorktree: false))
        XCTAssertEqual(ui.face(for: try tab(id)), .terminal)
    }

    // MARK: Overview (edge case 5)

    func testOverviewListsEachTabInItsSection() throws {
        let model = WorkspaceModel(source: BoardSource())
        let ui = try makeUI(model)
        model.putAsk(try XCTUnwrap(AskFixtures.fixture("Q1")).request, on: "asks")
        let finished = try tab("finished", in: model)
        ui.setChangesState(ChangesState(sets: ChangesIntegrationTests.sets(), agentName: finished.agentName),
                           for: finished.id)
        let worktree = Worktree(repo: "/tmp/core-api", path: "/tmp/wt/core-api/search", branch: "wt/search")
        model.setLaunch(TabLaunch(kind: .claudeCode, agentName: "Claude 4", projectFolder: "/tmp/core-api",
                                  workingFolder: worktree.path, task: "search", worktree: worktree,
                                  state: .started), for: "wt")
        let project = try XCTUnwrap(model.projects.first { $0.id == "p" })

        let sections = OverviewSections(model: model, ui: ui, project: project)
        XCTAssertEqual(sections.needsYou.map(\.id), ["asks"])
        XCTAssertTrue(sections.needsYou[0].line.hasPrefix("Claude 1 asks: "), sections.needsYou[0].line)
        XCTAssertEqual(sections.working.map(\.id), ["busy"], "a tab that asks is under Needs you only")
        XCTAssertEqual(sections.working[0].line, "Codex 1 · Running the tests.")
        XCTAssertEqual(sections.done.map(\.id), ["finished", "plain-done"])
        let set = try XCTUnwrap(ChangesIntegrationTests.sets()[.thisTurn])
        XCTAssertEqual(sections.done[0].added, set.added)
        XCTAssertEqual(sections.done[0].removed, set.removed)
        XCTAssertNil(sections.done[1].added, "no changes: no counts, no Review")
        XCTAssertEqual(sections.worktrees.map(\.id), ["wt"])
        XCTAssertEqual(sections.worktrees[0].worktree, worktree)
        XCTAssertEqual(sections.running.map(\.server.port), [":3000"])
        XCTAssertEqual(ServerRow.line(sections.running[0].server), "api dev server · started by Terminal")
        XCTAssertFalse(sections.isEmpty)
        XCTAssertFalse(sections.ids.contains("idle"), "an idle Terminal with nothing running is nowhere")

        // The ask answered: it moves to Working; the done one's changes and the server stay.
        model.answerAsk(for: "asks")
        let after = OverviewSections(model: model, ui: ui, project: project)
        XCTAssertTrue(after.needsYou.isEmpty)
        XCTAssertEqual(after.working.map(\.id), ["asks", "busy"])
    }

    func testOverviewWithNothingToListIsTheEmptyState() throws {
        let model = WorkspaceModel(source: BoardSource())
        let ui = try makeUI(model)
        model.selectProject("q")
        let quiet = try XCTUnwrap(model.selectedProject)
        let sections = OverviewSections(model: model, ui: ui, project: quiet)
        XCTAssertTrue(sections.isEmpty)
        XCTAssertTrue(sections.needsYou.isEmpty && sections.working.isEmpty && sections.done.isEmpty
                      && sections.worktrees.isEmpty && sections.running.isEmpty)
        ui.showHome()
        XCTAssertTrue(WorkspaceUI.overviewShowsCard(model: model, ui: ui))
        model.selectProject("p")
        XCTAssertFalse(WorkspaceUI.overviewShowsCard(model: model, ui: ui))
    }

    // MARK: All's Overview (AO1, AO3, AO5)

    func testAllOverviewReadsEveryProjectAndTagsEachRow() throws {
        let model = WorkspaceModel(source: AllBoardSource(), homeFolder: AllBoardSource.home)
        let ui = try makeUI(model)
        model.putAsk(try XCTUnwrap(AskFixtures.fixture("Q1")).request, on: "dark")
        let worktree = Worktree(repo: "/tmp/core-api", path: "/tmp/wt/core-api/search", branch: "wt/search")
        model.setLaunch(TabLaunch(kind: .claudeCode, agentName: "Claude 4", projectFolder: "/tmp/core-api",
                                  workingFolder: worktree.path, task: "search", worktree: worktree,
                                  state: .started), for: "wt")

        let all = OverviewSections.all(model: model, ui: ui)
        XCTAssertEqual(all.needsYou.map(\.id), ["dark"])
        XCTAssertEqual(all.needsYou[0].project?.name, "web-app")
        XCTAssertEqual(all.working.map(\.id), ["cache"])
        XCTAssertEqual(all.working[0].project?.name, "core-api")
        XCTAssertEqual(all.running.map(\.server.port), [":3000"])
        XCTAssertEqual(all.running[0].project?.id, "c")
        XCTAssertTrue(all.worktrees.isEmpty, "worktrees stay on each project's own Overview")

        // Projects' order (their ⌃ keys), Home last with no key; a project with no tabs has no card.
        XCTAssertEqual(all.projects.map(\.id), ["c", "w", "h"])
        // The keys are the sidebar's own: A→Z puts support-tools (no card) between them, so web-app is ⌃3.
        XCTAssertEqual(all.projects.map(\.key), ["⌃1", "⌃3", nil])
        XCTAssertEqual(all.projects.map(\.line), ["1 working · :3000", "1 needs you", "1 Terminal"])
        XCTAssertEqual(all.projects.map(\.needsYou), [false, true, false])
        XCTAssertTrue(all.projects[2].isHome)

        // A project's own Overview is unchanged: no tags, no cards, its worktree listed.
        let core = try XCTUnwrap(model.projects.first { $0.id == "c" })
        let one = OverviewSections(model: model, ui: ui, project: core)
        XCTAssertNil(one.working[0].project)
        XCTAssertTrue(one.projects.isEmpty)
        XCTAssertEqual(one.worktrees.map(\.id), ["wt"])
    }

    func testAllOverviewWithNoTabsIsEmptyAndFloatsTheComposer() throws {
        struct NoTabs: WorkspaceSource {
            func snapshot() -> WorkspaceSnapshot {
                let core = Project(id: "c", name: "core-api", path: "~/code/core-api", color: RGB(hex: 0xE5584A))
                return WorkspaceSnapshot(projects: [core], groups: [], tabs: [], asks: [:], inspectors: [:])
            }
        }
        let model = WorkspaceModel(source: NoTabs(), homeFolder: AllBoardSource.home)
        let ui = try makeUI(model)
        XCTAssertTrue(OverviewSections.all(model: model, ui: ui).isEmpty)

        let busy = WorkspaceModel(source: AllBoardSource(), homeFolder: AllBoardSource.home)
        let busyUI = try makeUI(busy)
        busy.showAll()
        busyUI.showHome()
        XCTAssertTrue(busy.allShown)
        XCTAssertFalse(WorkspaceUI.overviewShowsCard(model: busy, ui: busyUI),
                       "All's Overview has no start card of its own")
    }

    func testOverviewCountsAWorktreesChangesThroughTheStarter() async throws {
        let starter = await starter()
        let worktree = Worktree(repo: folder, path: folder + "-wt", branch: "wt/task")
        let counted = await starter.uncommitted(in: worktree, sample: false)
        XCTAssertEqual(counted, 2)
        XCTAssertEqual(fake.count("uncommitted"), 1)
        let sample = await starter.uncommitted(in: worktree, sample: true)
        XCTAssertNil(sample, "a sample launch never asks git")
        XCTAssertEqual(fake.count("uncommitted"), 1)
    }

    // MARK: Last picks (edge case 6)

    func testComposerOpensOnTheLastAgentAndItsModel() async throws {
        let starter = await starter()
        let project = try project()
        XCTAssertNil(lastStarts.lastKind)
        XCTAssertEqual(starter.defaultKind(), .claudeCode, "never started: the first one on this Mac")
        XCTAssertNil(starter.defaultModel(for: .claudeCode, in: project), "Default")

        lastStarts.record(kind: .codex, model: "gpt-5", projectFolder: nil)
        XCTAssertEqual(starter.defaultKind(), .codex)
        XCTAssertEqual(starter.defaultModel(for: .codex, in: project), "gpt-5", "its last anywhere")
        lastStarts.record(kind: .codex, model: "gpt-5-mini", projectFolder: folder)
        XCTAssertEqual(starter.defaultModel(for: .codex, in: project), "gpt-5-mini", "its last here wins")
        XCTAssertNil(starter.defaultModel(for: .shell, in: project))

        // A Terminal never counts as the last agent.
        lastStarts.record(kind: .shell, model: nil, projectFolder: folder)
        XCTAssertEqual(lastStarts.lastKind, .codex)

        // An agent no longer on this Mac gives way to the first one that is.
        lastStarts.record(kind: .openCode, model: nil, projectFolder: nil)
        XCTAssertEqual(lastStarts.lastKind, .openCode)
        XCTAssertEqual(starter.defaultKind(), .claudeCode)
    }

    func testTheLastAgentIsKeptAcrossRuns() throws {
        let defaults = try defaults()
        let first = LastStarts(defaults: defaults)
        first.record(kind: .claudeCode, model: "opus", projectFolder: "/tmp/a")
        first.record(kind: .codex, model: nil, projectFolder: "/tmp/b")
        let again = LastStarts(defaults: defaults)
        XCTAssertEqual(again.lastKind, .codex)
        XCTAssertEqual(again.pick(kind: .claudeCode, projectFolder: "/tmp/a")?.model, "opus")
    }

    // MARK: S6 with other tabs inside the worktree

    /// A real project, a tab started in its own worktree, and a ⌘T Terminal opened right after it (inside it).
    private func worktreeTabWithATerminal() async throws -> (TabStarter, worktreeTab: String, terminal: String) {
        let starter = await starter()
        let project = try project()
        let started = await starter.start(task: "speed up search", kind: .claudeCode, model: nil, newWorktree: true,
                                          in: project)
        XCTAssertTrue(started)
        let worktreeTab = try XCTUnwrap(model.selectedTabID)
        let placement = try XCTUnwrap(starter.placementForNewTab())
        XCTAssertEqual(placement.folder, folder + "-wt")
        starter.openTerminal(at: placement)
        let terminal = try XCTUnwrap(model.selectedTabID)
        XCTAssertNotEqual(terminal, worktreeTab)
        return (starter, worktreeTab, terminal)
    }

    func testTheSheetListsATerminalOpenInTheWorktree() async throws {
        let (starter, worktreeTab, terminal) = try await worktreeTabWithATerminal()
        // A Terminal in the project's own folder isn't inside the worktree.
        starter.openTerminal(at: TabStarter.Placement(projectID: try project().id, groupID: nil, afterTab: nil,
                                                      folder: folder))
        let outside = try XCTUnwrap(model.selectedTabID)
        starter.requestClose(worktreeTab)
        let ask = try XCTUnwrap(starter.closing)
        XCTAssertEqual(ask.others, [terminal])
        XCTAssertFalse(ask.others.contains(outside))
        XCTAssertEqual(ask.otherTitles, ["Terminal"])
        XCTAssertEqual(CloseWorktreeSheet.othersLine(ask), "Terminal is open in it too, and closes with it.")
        await waitUntil("the count") { starter.closing?.counted == true }
        XCTAssertEqual(CloseWorktreeSheet.body(try XCTUnwrap(starter.closing)),
                       "wt/task has 2 changes not committed. Removing it deletes them. "
                           + "Terminal is open in it too, and closes with it.")
    }

    func testSeveralOtherTabsReadAsAreOpen() {
        var ask = TabStarter.CloseAsk(tab: "a", worktree: Worktree(repo: "/r", path: "/r-wt", branch: "wt/x"))
        XCTAssertNil(CloseWorktreeSheet.othersLine(ask))
        ask.others = ["b", "c"]
        ask.otherTitles = ["Terminal", "Docs"]
        XCTAssertEqual(CloseWorktreeSheet.othersLine(ask), "Terminal, Docs are open in it too, and close with it.")
    }

    func testRemoveClosesBothTabsAndRemovesOnce() async throws {
        let (starter, worktreeTab, terminal) = try await worktreeTabWithATerminal()
        starter.requestClose(worktreeTab)
        XCTAssertNotNil(starter.closing)
        starter.closeRemovingWorktree()
        XCTAssertNil(starter.closing)
        XCTAssertFalse(model.tabs.contains { $0.id == worktreeTab })
        XCTAssertFalse(model.tabs.contains { $0.id == terminal })
        XCTAssertNil(model.launches[terminal])
        await waitUntil("the removal") { fake.count("removeWorktree") == 1 }
        // lint: allow sleep-then-assert: proves no second removal follows, which only waiting can show
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(fake.count("removeWorktree"), 1)
        XCTAssertEqual(fake.calls.filter { $0.hasPrefix("removeWorktree") }, ["removeWorktree \(folder!)-wt"])
    }

    func testKeepClosesOnlyTheWorktreeTab() async throws {
        let (starter, worktreeTab, terminal) = try await worktreeTabWithATerminal()
        starter.requestClose(worktreeTab)
        starter.closeKeepingWorktree()
        XCTAssertFalse(model.tabs.contains { $0.id == worktreeTab })
        XCTAssertTrue(model.tabs.contains { $0.id == terminal })
        XCTAssertNotNil(model.launches[terminal])
        // lint: allow sleep-then-assert: proves nothing is removed, which only waiting can show
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(fake.count("removeWorktree"), 0)
    }
}
