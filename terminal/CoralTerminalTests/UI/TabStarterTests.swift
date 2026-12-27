import CoralParts
import TerminalKit
import XCTest
@testable import CoralTerminal

/// The start card's real start (T2.4) with fake seams over temp folders: the tab it opens, the permissions and
/// script it writes, the status it reads, Try again, and closing a tab in its own worktree (S6). Nothing runs:
/// no CLI, no git, no shell, and the real home folder is never touched.
@MainActor
final class TabStarterTests: XCTestCase {
    /// What the fake seams were asked, and what they answer.
    private final class Fake: @unchecked Sendable {
        private let lock = NSLock()
        private var _calls: [String] = []
        private var _repoTop: String?
        private var _worktree: Worktree?
        private var _worktreeError: WorktreeError?
        private var _branchKept = false
        private var _removeError: WorktreeError?

        private var _writtenSessions: Set<String> = ["0f6c1d2e-1111-4222-8333-444455556666"]
        var writtenSessions: Set<String> {
            get { lock.withLock { _writtenSessions } }
            set { lock.withLock { _writtenSessions = newValue } }
        }

        private var _roomServers: Set<String>? = ["docs"]
        var roomServers: Set<String>? {
            get { lock.withLock { _roomServers } }
            set { lock.withLock { _roomServers = newValue } }
        }

        var calls: [String] { lock.withLock { _calls } }
        func record(_ call: String) { lock.withLock { _calls.append(call) } }
        func count(_ prefix: String) -> Int { calls.count { $0.hasPrefix(prefix) } }

        var repoTop: String? {
            get { lock.withLock { _repoTop } }
            set { lock.withLock { _repoTop = newValue } }
        }
        var worktree: Worktree? {
            get { lock.withLock { _worktree } }
            set { lock.withLock { _worktree = newValue } }
        }
        var worktreeError: WorktreeError? {
            get { lock.withLock { _worktreeError } }
            set { lock.withLock { _worktreeError = newValue } }
        }
        var branchKept: Bool {
            get { lock.withLock { _branchKept } }
            set { lock.withLock { _branchKept = newValue } }
        }
        var removeError: WorktreeError? {
            get { lock.withLock { _removeError } }
            set { lock.withLock { _removeError = newValue } }
        }
    }

    /// A wait that holds until it is opened.
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var _open = false
        private var _waiting = false

        var waiting: Bool { lock.withLock { _waiting } }
        func open() { lock.withLock { _open = true } }
        func wait() async {
            lock.withLock { _waiting = true }
            while !lock.withLock({ _open }) { try? await Task.sleep(for: .milliseconds(5)) }
        }
    }

    private var root: URL!
    private var home: URL!
    private var folder: String!
    private var fake: Fake!
    private var model: WorkspaceModel!
    private var surfaces: SurfaceStore!
    private var permissionsFile: URL!
    /// Each test's own defaults suite for `LastStarts`, removed after.
    private var suite: String!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("TabStarterTests-\(UUID().uuidString)")
        home = root.appendingPathComponent("home", isDirectory: true)
        let project = root.appendingPathComponent("app", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        folder = Worktrees.canonical(project.path)
        permissionsFile = root.appendingPathComponent("permissions.json")
        fake = Fake()
        fake.repoTop = folder
        model = WorkspaceModel(source: SampleWorkspace(busy: false))
        surfaces = SurfaceStore()
        XCTAssertFalse(surfaces.hasEngine)
        suite = "TabStarterTests-\(UUID().uuidString)"
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        UserDefaults().removePersistentDomain(forName: suite)
    }

    /// Claude Code and Codex installed (paths that don't exist: nothing runs them), with the sample lists.
    private func catalog(_ agents: [InstalledAgent]? = nil) async -> AgentCatalog {
        let bin = root.appendingPathComponent("bin")
        let installed = agents ?? [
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

    private func starter(catalog: AgentCatalog? = nil, timeout: Duration = .seconds(20),
                         managed: ManagedRules? = nil,
                         shellsEnded: (@Sendable ([UUID]) async -> Void)? = nil,
                         guardFolder: URL? = nil,
                         configure: ((inout TabStarter.Seams) -> Void)? = nil) async -> TabStarter {
        let fake = fake!
        let catalog = if let catalog { catalog } else { await self.catalog() }
        var readManaged: (@Sendable () -> ManagedRules)?
        if let managed { readManaged = { managed } }
        var seams = TabStarter.Seams(
            home: home,
            catalog: catalog,
            permissions: PermissionsStore(fileURL: permissionsFile, guard: guardFolder.map { AgentGuard(folder: $0) }, managed: readManaged),
            servers: { path, kind in
                fake.record("servers \(path) \(kind.rawValue)")
                return ["supabase"]
            },
            codexTrust: { _ in
                fake.record("codexTrust")
                return nil
            },
            createWorktree: { repo, task in
                fake.record("createWorktree \(repo)")
                if let error = fake.worktreeError { throw error }
                return fake.worktree ?? Worktree(repo: repo, path: repo + "-wt", branch: "wt/task")
            },
            repoTop: { _ in
                fake.record("repoTop")
                return fake.repoTop
            },
            currentBranch: { _ in
                fake.record("currentBranch")
                return "dev"
            },
            uncommitted: { _ in
                fake.record("uncommitted")
                return 2
            },
            removeWorktree: { _ in
                fake.record("removeWorktree")
                if let error = fake.removeError { throw error }
                return fake.branchKept
            },
            lastStarts: LastStarts(defaults: UserDefaults(suiteName: suite)!))
        seams.createModWorktree = { repo, branch, from in
            fake.record("createModWorktree \(branch) \(from ?? "HEAD")")
            if let error = fake.worktreeError { throw error }
            return Worktree(repo: repo, path: repo + "-" + Worktrees.slug(branch), branch: branch)
        }
        // A build room's Codex (P8.8): never the real Codex.
        seams.roomCodexTrust = { _, overrides in
            fake.record("roomCodexTrust \(overrides.count)")
            return [CodexHookTrust.Entry(key: "session:/room", hash: "sha256:abc")]
        }
        // SW: the working words are set for each Claude start, never for another agent's.
        seams.claudeWords = { folder, _ in
            fake.record("claudeWords \(folder)")
            return nil
        }
        seams.roomCodexServers = { _ in
            fake.record("roomCodexServers")
            return fake.roomServers
        }
        seams.pollInterval = .milliseconds(10)
        seams.answerTimeout = timeout
        // Never the real ~/.claude.
        seams.claudeSessionWritten = { id, _ in fake.writtenSessions.contains(id) }
        if let shellsEnded { seams.shellsEnded = shellsEnded }
        configure?(&seams)
        return TabStarter(actions: model.actions, surfaces: surfaces, seams: seams)
    }

    private func project() throws -> Project {
        let id = model.addProject(folder: folder).id
        return try XCTUnwrap(model.projects.first { $0.id == id })
    }

    private func script(of tab: String) throws -> StartScript {
        let id = try XCTUnwrap(model.launches[tab]?.scriptID)
        return StartScript(id: id, folder: StartScript.folder(home: home))
    }

    private func writeStatus(_ status: String, for tab: String) throws {
        try Data((status + "\n").utf8).write(to: try script(of: tab).statusURL)
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 3, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !condition(), Date() < end { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "timed out waiting for \(what)")
    }

    private func tab(_ id: String) throws -> TabItem { try XCTUnwrap(model.tabs.first { $0.id == id }) }

    // MARK: Add project

    func testAddingAFolderTwiceOrThroughALinkGivesOneProject() throws {
        let before = model.projects.count
        let first = model.addProject(folder: folder)
        XCTAssertTrue(first.added)
        XCTAssertEqual(model.projects.count, before + 1)
        let project = try XCTUnwrap(model.projects.first { $0.id == first.id })
        XCTAssertEqual(project.name, "app")
        XCTAssertEqual(project.folder, folder)
        XCTAssertEqual(model.selectedProjectID, first.id)
        XCTAssertEqual(model.toast?.text, "Added app")

        model.selectProject("core-api")
        let again = model.addProject(folder: folder + "/")
        XCTAssertEqual(again.id, first.id)
        XCTAssertFalse(again.added)
        XCTAssertEqual(model.selectedProjectID, first.id)

        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: folder)
        model.selectProject("core-api")
        let linked = model.addProject(folder: link.path)
        XCTAssertEqual(linked.id, first.id)
        XCTAssertEqual(model.selectedProjectID, first.id)
        XCTAssertEqual(model.projects.count, before + 1)
    }

    func testShownPathUsesATilde() {
        XCTAssertEqual(Project.shownPath("/Users/x/code/app", home: "/Users/x"), "~/code/app")
        XCTAssertEqual(Project.shownPath("/Users/x", home: "/Users/x"), "~")
        XCTAssertEqual(Project.shownPath("/Users/xy/app", home: "/Users/x"), "/Users/xy/app")
    }

    // MARK: Start

    func testStartOpensTheTabAndWritesPermissionsAndScript() async throws {
        let starter = await starter()
        let project = try project()
        var opened: String?
        starter.onOpened = { opened = $0 }
        let name = model.nextAgentName(.claudeCode)
        let started = await starter.start(task: "fix the flaky search test please", kind: .claudeCode,
                                          model: "sonnet", newWorktree: false, in: project)
        XCTAssertTrue(started)
        let id = try XCTUnwrap(model.selectedTabID)
        XCTAssertEqual(opened, id)
        XCTAssertTrue(AgentGuard.isValidAgentID(id))
        let item = try tab(id)
        XCTAssertEqual(item.title, "Fix the flaky search test please")
        XCTAssertEqual(item.kind, .claudeCode)
        XCTAssertEqual(item.agentName, name)
        XCTAssertEqual(item.model, "Sonnet")
        XCTAssertEqual(item.branch, "dev")
        XCTAssertEqual(item.status, .working)
        XCTAssertEqual(item.last, "Starting…")
        XCTAssertEqual(item.projectID, project.id)
        XCTAssertEqual(model.toast?.text, "Started \(name) · not filed")

        let launch = try XCTUnwrap(model.launches[id])
        XCTAssertEqual(launch.state, .starting)
        XCTAssertEqual(launch.projectFolder, folder)
        XCTAssertEqual(launch.workingFolder, folder)
        let session = try XCTUnwrap(launch.sessionID)
        XCTAssertEqual(session, session.lowercased())
        XCTAssertNotNil(UUID(uuidString: session))

        // Permissions: this tab's id, under the project's folder, with the kind's servers.
        XCTAssertEqual(fake.calls.filter { $0.hasPrefix("servers") }, ["servers \(folder!) claudeCode"])
        XCTAssertEqual(fake.count("codexTrust"), 0)
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: permissionsFile))
            as? [String: Any])
        let projects = try XCTUnwrap(saved["projects"] as? [String: Any])
        let entry = try XCTUnwrap(projects[PermissionsStore.key(folder)] as? [String: Any])
        let agents = try XCTUnwrap(entry["agents"] as? [String: Any])
        XCTAssertNotNil(agents[id])

        // The script, under the temp home, starts the model asked for with the session id.
        let script = try script(of: id)
        XCTAssertTrue(script.scriptURL.path.hasPrefix(home.path))
        let text = try String(contentsOf: script.scriptURL, encoding: .utf8)
        XCTAssertTrue(text.contains("'--model' 'sonnet'"), text)
        XCTAssertTrue(text.contains(session))
        XCTAssertTrue(FileManager.default.fileExists(atPath: script.promptURL.path))

        // The tab's shell starts in the folder with the line waiting for it.
        XCTAssertEqual(surfaces.folder(for: id), folder)
        XCTAssertEqual(surfaces.pendingLine(for: id), script.typedLine)
        XCTAssertEqual(ui().face(for: item), .terminal)
    }

    /// SW (docs/36 §6.2): a Claude start sets the mods' working words for its project before its files are written;
    /// Codex and a Terminal never do.
    func testOnlyAClaudeStartSetsTheWorkingWords() async throws {
        let starter = await starter()
        let claude = await starter.start(task: "fix it", kind: .claudeCode, model: nil, newWorktree: false, in: try project())
        XCTAssertTrue(claude)
        XCTAssertEqual(fake.count("claudeWords"), 1)
        XCTAssertEqual(fake.count("claudeWords \(folder!)"), 1)
        let codex = await starter.start(task: "bump the sdk", kind: .codex, model: nil, newWorktree: false, in: try project())
        let shell = await starter.start(task: "logs", kind: .shell, model: nil, newWorktree: false, in: try project())
        XCTAssertTrue(codex && shell)
        XCTAssertEqual(fake.count("claudeWords"), 1)
    }

    /// SW (review round 2, 13): a real `ModSpinner.Draw` flows from the start to `startAgent(words:)`. Without a file of
    /// its own (no guard) nothing is marked seen and the words are free again; with one, the start's own file holds
    /// them and only then are they seen.
    func testAClaudeStartsWordsReachItsOwnFileAndAreSeenOnlyThen() async throws {
        let stock = SpinnerStock(folder: root.appendingPathComponent("spinner", isDirectory: true))
        stock.add("dad-jokes", words: ["Fresh joke one", "Fresh joke two"])
        let manifest = try PartManifest.read(Data(#"{ "id": "dad-jokes", "name": "Dad jokes", "kind": "mod", "version": "1.0.0", "api": \#(PartsAPI.current), "powers": { "agents": ["spinner"] }, "spinner": { "words": ["File joke"] } }"#.utf8))
        let spinner = ModSpinner(ModSpinner.Seams(
            mods: { [manifest] }, allowed: { _, _ in true }, allowedAnywhere: { _ in false }, carry: { _, _ in false },
            ask: { _, _, _, _ in .failure(WordsAskFailure("none here")) },
            probe: { _, _ in .accepted },
            binary: { url in SpinnerProbe.Binary(path: url.path, size: 1, mtime: 1) },
            typedBinaries: { [] }, writeTyped: { _, _ in }, logPower: { _, _, _, _, _ in }, logMod: { _, _ in }, stock: stock))
        await spinner.warm()
        // The mix is tried on the first draw, then taken.
        _ = await spinner.prepareStart(project: folder, executable: URL(fileURLWithPath: "/opt/claude"))
        for _ in 0..<2000 where spinner.probesRunning > 0 { await Task.yield() }
        let wire = { (seams: inout TabStarter.Seams) in
            seams.claudeWords = { folder, executable in await spinner.prepareStart(project: folder, executable: executable) }
            seams.claudeWordsUsed = { spinner.used($0) }
            seams.claudeWordsReleased = { spinner.release($0) }
        }
        // No guard, so no file of its own: nothing seen, the words free again.
        let bare = await starter(configure: wire)
        let first = await bare.start(task: "fix it", kind: .claudeCode, model: nil, newWorktree: false, in: try project())
        XCTAssertTrue(first)
        await spinner.flush()
        XCTAssertEqual(stock.read("dad-jokes").seen, [])
        // With the guard: the start's own file holds the very words, and they are seen.
        let guardFolder = root.appendingPathComponent("guard", isDirectory: true)
        let guarded = await starter(guardFolder: guardFolder, configure: wire)
        let second = await guarded.start(task: "fix it", kind: .claudeCode, model: nil, newWorktree: false, in: try project())
        XCTAssertTrue(second)
        let tab = try XCTUnwrap(model.selectedTabID)
        let own = AgentGuard(folder: guardFolder).agentSettingsURL(agentID: tab)
        let text = try String(contentsOf: own, encoding: .utf8)
        XCTAssertTrue(text.contains("Fresh joke one") && text.contains("Fresh joke two"), text)
        XCTAssertFalse(try String(contentsOf: AgentGuard(folder: guardFolder).claudeSettingsURL, encoding: .utf8).contains("spinnerVerbs"))
        XCTAssertTrue(try String(contentsOf: script(of: tab).scriptURL, encoding: .utf8).contains(own.path), "the start runs with its own file")
        await spinner.flush()
        XCTAssertEqual(Set(stock.read("dad-jokes").seen), ["Fresh joke one", "Fresh joke two"])
    }

    func testCodexAsksForTheHookTrust() async throws {
        let starter = await starter()
        let name = model.nextAgentName(.codex)
        let started = await starter.start(task: "bump the sdk", kind: .codex, model: nil, newWorktree: false,
                                          in: try project())
        XCTAssertTrue(started)
        XCTAssertEqual(fake.count("codexTrust"), 1)
        let item = try tab(try XCTUnwrap(model.selectedTabID))
        XCTAssertEqual(item.agentName, name)
        XCTAssertEqual(item.model, "GPT-6", "Default shows the agent's own default model")
    }

    func testTerminalStartsPlainInTheFolder() async throws {
        let starter = await starter()
        let started = await starter.start(task: "watch the logs", kind: .shell, model: nil, newWorktree: false,
                                          in: try project())
        XCTAssertTrue(started)
        let id = try XCTUnwrap(model.selectedTabID)
        let item = try tab(id)
        XCTAssertEqual(item.kind, .shell)
        XCTAssertEqual(item.status, .idle)
        XCTAssertNil(item.model)
        XCTAssertEqual(model.launches[id]?.state, .plain)
        XCTAssertNil(model.launches[id]?.scriptID)
        XCTAssertEqual(surfaces.folder(for: id), folder)
        XCTAssertNil(surfaces.pendingLine(for: id))
        XCTAssertEqual(fake.count("servers"), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: StartScript.folder(home: home).path))
    }

    // MARK: Status

    func testStartedStatus() async throws {
        let starter = await starter()
        _ = await starter.start(task: "speed up search", kind: .claudeCode, model: nil, newWorktree: false,
                                in: try project())
        let id = try XCTUnwrap(model.selectedTabID)
        let script = try script(of: id)
        try writeStatus("started", for: id)
        // Nothing is read until the line is typed.
        // lint: allow sleep-then-assert: proves nothing is read before the line is typed, which only waiting can show
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(model.launches[id]?.state, .starting)
        surfaces.typePending(id)
        XCTAssertNil(surfaces.pendingLine(for: id))
        await waitUntil("started") { model.launches[id]?.state == .started }
        XCTAssertEqual(try tab(id).last, "Started")
        XCTAssertEqual(try tab(id).kind, .claudeCode)
        XCTAssertNil(starter.actions.workspace.launches[id]?.failure)
        for url in [script.scriptURL, script.promptURL, script.statusURL] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), url.lastPathComponent)
        }
    }

    func testMissingStatusLeavesATerminalThatDidNotStart() async throws {
        let starter = await starter()
        _ = await starter.start(task: "speed up search", kind: .claudeCode, model: nil, newWorktree: false,
                                in: try project())
        let id = try XCTUnwrap(model.selectedTabID)
        try writeStatus("missing", for: id)
        surfaces.typePending(id)
        await waitUntil("failed") { model.launches[id]?.failure != nil }
        XCTAssertEqual(model.launches[id]?.state, .failed(.missing(executable: "claude")))
        XCTAssertEqual(model.launches[id]?.kind, .claudeCode, "the launch keeps what was asked for")
        let item = try tab(id)
        XCTAssertEqual(item.kind, .shell)
        XCTAssertEqual(item.status, .idle)
        XCTAssertEqual(item.subtitle, "Terminal · didn't start")
        XCTAssertEqual(StartFailure.missing(executable: "claude").line(folderShown: "~/app"),
                       "claude isn't on this Mac anymore. This tab stays a Terminal.")
    }

    /// F.8: company rules Coral can't read fail strict: no agent starts, and the tab says why.
    func testUnreadableCompanyRulesStartNoAgent() async throws {
        let starter = await starter(managed: .unreadable)
        _ = await starter.start(task: "speed up search", kind: .codex, model: nil, newWorktree: false,
                                in: try project())
        let id = try XCTUnwrap(model.selectedTabID)
        await waitUntil("failed") { model.launches[id]?.failure != nil }
        XCTAssertEqual(model.launches[id]?.state, .failed(.companyRules))
        XCTAssertNil(surfaces.pendingLine(for: id), "no start line is typed")
        XCTAssertEqual(StartFailure.companyRules.line(folderShown: "~/app"),
                       "Coral can't read your company's settings, so agents don't start until they're fixed. This tab stays a Terminal.")
    }

    func testNoFolderAndFailedStatuses() async throws {
        let starter = await starter()
        let project = try project()
        _ = await starter.start(task: "one", kind: .claudeCode, model: nil, newWorktree: false, in: project)
        let first = try XCTUnwrap(model.selectedTabID)
        try writeStatus("nofolder", for: first)
        surfaces.typePending(first)
        _ = await starter.start(task: "two", kind: .claudeCode, model: nil, newWorktree: false, in: project)
        let second = try XCTUnwrap(model.selectedTabID)
        try writeStatus("failed", for: second)
        surfaces.typePending(second)
        await waitUntil("both failed") {
            model.launches[first]?.failure != nil && model.launches[second]?.failure != nil
        }
        XCTAssertEqual(model.launches[first]?.failure, .noFolder)
        XCTAssertEqual(model.launches[second]?.failure, .failed)
        XCTAssertEqual(StartFailure.noFolder.line(folderShown: "~/app"), "~/app is gone. This tab stays a Terminal.")
    }

    func testNoAnswerInTime() async throws {
        let starter = await starter(timeout: .milliseconds(80))
        _ = await starter.start(task: "speed up search", kind: .claudeCode, model: nil, newWorktree: false,
                                in: try project())
        let id = try XCTUnwrap(model.selectedTabID)
        let script = try script(of: id)
        surfaces.typePending(id)
        await waitUntil("no answer") { model.launches[id]?.failure != nil }
        XCTAssertEqual(model.launches[id]?.failure, .noAnswer)
        XCTAssertEqual(try tab(id).subtitle, "Terminal · didn't start")
        // A line that reaches the shell late finds nothing to run.
        XCTAssertFalse(FileManager.default.fileExists(atPath: script.scriptURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: script.promptURL.path))
    }

    func testMissingExecutableFailsAtOnce() async throws {
        let only = [InstalledAgent(kind: .codex, executable: root.appendingPathComponent("bin/codex"), version: nil)]
        let starter = await starter(catalog: await catalog(only))
        let started = await starter.start(task: "speed up search", kind: .claudeCode, model: nil, newWorktree: false,
                                          in: try project())
        XCTAssertTrue(started, "the tab opens and shows the banner")
        let id = try XCTUnwrap(model.selectedTabID)
        XCTAssertEqual(model.launches[id]?.failure, .missing(executable: "claude"))
        XCTAssertEqual(try tab(id).subtitle, "Terminal · didn't start")
        XCTAssertEqual(surfaces.folder(for: id), folder)
        XCTAssertNil(surfaces.pendingLine(for: id))
        XCTAssertEqual(fake.count("servers"), 0)
    }

    func testAStaleModelIDPassesThroughAndAnUnsafeOneIsDropped() async throws {
        let starter = await starter()
        let project = try project()
        _ = await starter.start(task: "one", kind: .claudeCode, model: "opus-legacy", newWorktree: false, in: project)
        let stale = try XCTUnwrap(model.selectedTabID)
        XCTAssertEqual(try tab(stale).model, "opus-legacy")
        XCTAssertTrue(try String(contentsOf: script(of: stale).scriptURL, encoding: .utf8)
            .contains("'--model' 'opus-legacy'"))
        _ = await starter.start(task: "two", kind: .claudeCode, model: "x; rm -rf ~", newWorktree: false, in: project)
        let unsafe = try XCTUnwrap(model.selectedTabID)
        XCTAssertFalse(try String(contentsOf: script(of: unsafe).scriptURL, encoding: .utf8).contains("--model"))
    }

    func testClosingWhileStartingCleansUp() async throws {
        let starter = await starter()
        _ = await starter.start(task: "speed up search", kind: .claudeCode, model: nil, newWorktree: false,
                                in: try project())
        let id = try XCTUnwrap(model.selectedTabID)
        let script = try script(of: id)
        surfaces.typePending(id)
        starter.requestClose(id)
        XCTAssertNil(starter.closing)
        XCTAssertFalse(model.tabs.contains { $0.id == id })
        XCTAssertNil(model.launches[id])
        XCTAssertNil(surfaces.folder(for: id))
        for url in [script.scriptURL, script.promptURL] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), url.lastPathComponent)
        }
        // A status written now changes nothing.
        try? Data("started\n".utf8).write(to: script.statusURL)
        // lint: allow sleep-then-assert: proves a late status changes nothing, which only waiting can show
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertNil(model.launches[id])
    }

    // MARK: Worktrees

    func testAModelListNotReadKeepsTheRememberedModel() async throws {
        let bin = root.appendingPathComponent("bin")
        let installed = [InstalledAgent(kind: .claudeCode, executable: bin.appendingPathComponent("claude"),
                                        version: "2.1.311")]
        let catalog = AgentCatalog(readers: AgentCatalog.Readers(find: { installed }, models: { _ in [:] }))
        await catalog.refreshNow()
        XCTAssertNil(catalog.models[.claudeCode])
        let starter = await starter(catalog: catalog)
        let project = try project()
        starter.lastStarts.record(kind: .claudeCode, model: "sonnet", projectFolder: folder)

        // The card with no list: the remembered id goes through as it is.
        let picked = starter.defaultModel(for: .claudeCode, in: project)
        let passed = StartCard.startModel(picked: picked, list: catalog.models[.claudeCode])
        XCTAssertEqual(passed, "sonnet")
        _ = await starter.start(task: "speed up search", kind: .claudeCode, model: passed, newWorktree: false,
                                in: project)
        let id = try XCTUnwrap(model.selectedTabID)
        XCTAssertEqual(model.launches[id]?.model, "sonnet")
        XCTAssertEqual(try tab(id).model, "sonnet", "the header shows the id")
        XCTAssertEqual(starter.lastStarts.pick(kind: .claudeCode, projectFolder: folder)?.model, "sonnet",
                       "never recorded as Default")

        // With the list read, a pick it no longer has starts as Default; one it has goes through.
        let list = try XCTUnwrap(AgentCatalog.sampleModels[.claudeCode])
        let option = try XCTUnwrap(list.options.first)
        XCTAssertNil(StartCard.startModel(picked: "gone-model", list: list))
        XCTAssertEqual(StartCard.startModel(picked: option.id, list: list), option.id)
        XCTAssertNil(StartCard.startModel(picked: nil, list: list))
        XCTAssertNil(StartCard.startModel(picked: nil, list: nil))
    }

    func testWorktreeInAFolderThatIsNotGit() async throws {
        fake.repoTop = nil
        let starter = await starter()
        let project = try project()
        let before = model.tabs.count
        let started = await starter.start(task: "speed up search", kind: .claudeCode, model: nil, newWorktree: true,
                                          in: project)
        XCTAssertFalse(started)
        XCTAssertEqual(model.tabs.count, before)
        XCTAssertEqual(model.toast?.text, "Couldn't make a worktree: app isn't a git folder")
        XCTAssertEqual(starter.isGitFolder(project), false)
        XCTAssertEqual(fake.count("createWorktree"), 0)
    }

    // MARK: .env files in a new worktree (docs/42 item 1)

    private func envStarter(_ mode: TerminalSettings.WorktreeEnvFiles, noticed: Bool = false) async throws -> TabStarter {
        let fake = fake!
        let settings = TerminalSettings(database: try .inMemory())
        settings.worktreeEnvFiles = mode
        return await starter(configure: { seams in
            seams.settings = settings
            seams.envFiles = { repo in fake.record("envFiles \(repo)"); return [".env", "site/.env"] }
            seams.copyEnvFiles = { paths, _, worktree in fake.record("copyEnvFiles \(worktree)"); return paths }
            seams.envNoticed = { noticed }
        })
    }

    func testEnvFilesCopyAtOnceWithANoteTheFirstTime() async throws {
        let starter = try await envStarter(.copy)
        await starter.bringEnvFiles(repo: folder, into: Worktree(repo: folder, path: "/wt", branch: "wt/x"))
        XCTAssertEqual(fake.count("copyEnvFiles /wt"), 1)
        XCTAssertNil(starter.worktreeAsk)
        XCTAssertEqual(model.toast?.text, "Copied 2 .env files into the new worktree")
    }

    func testEnvFilesNoteShowsOnce() async throws {
        let starter = try await envStarter(.copy, noticed: true)
        await starter.bringEnvFiles(repo: folder, into: Worktree(repo: folder, path: "/wt", branch: "wt/x"))
        XCTAssertEqual(fake.count("copyEnvFiles /wt"), 1)
        XCTAssertNil(model.toast)
    }

    func testEnvFilesOffNeverLooks() async throws {
        let starter = try await envStarter(.off)
        await starter.bringEnvFiles(repo: folder, into: Worktree(repo: folder, path: "/wt", branch: "wt/x"))
        XCTAssertEqual(fake.count("envFiles"), 0)
        XCTAssertEqual(fake.count("copyEnvFiles"), 0)
    }

    func testEnvFilesAskWaitsForTheAnswer() async throws {
        let starter = try await envStarter(.ask)
        let worktree = Worktree(repo: folder, path: "/wt", branch: "wt/x")
        let first = Task { await starter.bringEnvFiles(repo: self.folder, into: worktree) }
        while starter.worktreeAsks.count < 1 { await Task.yield() }
        let second = Task { await starter.bringEnvFiles(repo: self.folder, into: Worktree(repo: self.folder, path: "/wt2", branch: "wt/y")) }
        while starter.worktreeAsks.count < 2 { await Task.yield() }
        XCTAssertEqual(starter.worktreeAsk?.branch, "wt/x")
        XCTAssertEqual(starter.worktreeAsk?.kind, .envFiles([".env", "site/.env"]))
        XCTAssertEqual(fake.count("copyEnvFiles"), 0)
        let firstID = try XCTUnwrap(starter.worktreeAsk?.id)
        starter.answerWorktreeAsk(firstID, yes: true)
        starter.answerWorktreeAsk(firstID, yes: false)  // a second click on the sheet on its way out: nothing
        XCTAssertEqual(starter.worktreeAsk?.branch, "wt/y")
        starter.answerWorktreeAsk(try XCTUnwrap(starter.worktreeAsk?.id), yes: false)
        await first.value
        await second.value
        XCTAssertEqual(fake.count("copyEnvFiles /wt"), 1)
        XCTAssertEqual(fake.count("copyEnvFiles /wt2"), 0)
        XCTAssertNil(starter.worktreeAsk)
        XCTAssertNil(model.toast)
    }

    func testEnvFilesAskFromAnAgentGivesUpAfterItsWait() async throws {
        let starter = try await envStarter(.ask)
        await starter.bringEnvFiles(repo: folder, into: Worktree(repo: folder, path: "/wt", branch: "wt/x"),
                                    waitAtMost: .milliseconds(50))
        XCTAssertEqual(fake.count("copyEnvFiles"), 0)
        XCTAssertNil(starter.worktreeAsk)
    }

    func testEnvFilesAskEndsWithTheWindow() async throws {
        let starter = try await envStarter(.ask)
        let waiting = Task { await starter.bringEnvFiles(repo: self.folder, into: Worktree(repo: self.folder, path: "/wt", branch: "wt/x")) }
        while starter.worktreeAsk == nil { await Task.yield() }
        starter.endAll()
        await waiting.value
        XCTAssertEqual(fake.count("copyEnvFiles"), 0)
        XCTAssertNil(starter.worktreeAsk)
    }

    private func setupStarter(allowed: Bool) async throws -> (TabStarter, TerminalSettings) {
        let fake = fake!
        let settings = TerminalSettings(database: try .inMemory())
        settings.worktreeEnvFiles = .off
        if allowed { settings.allowWorktreeSetup(try XCTUnwrap(WorktreeSetup.approval(repo: folder, worktree: folder, command: "pnpm i"))) }
        let starter = await starter(configure: { seams in
            seams.settings = settings
            seams.findSetup = { _ in .init(command: "pnpm i", source: .conductor) }
            seams.seedDependencies = { _, worktree in fake.record("seed \(worktree)"); return ["node_modules"] }
        })
        return (starter, settings)
    }

    func testAllowedSetupRunsInTheStartScriptBeforeTheAgent() async throws {
        let path = root.appendingPathComponent("wt/speed-up-search").path
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        fake.worktree = Worktree(repo: folder, path: path, branch: "wt/speed-up-search")
        let (starter, _) = try await setupStarter(allowed: true)
        _ = await starter.start(task: "speed up search", kind: .claudeCode, model: nil, newWorktree: true, in: try project())
        XCTAssertNil(starter.worktreeAsk)
        XCTAssertEqual(fake.count("seed \(path)"), 1)
        let id = try XCTUnwrap(model.selectedTabID)
        let text = try String(contentsOf: try script(of: id).scriptURL, encoding: .utf8)
        XCTAssertTrue(text.contains("-c 'pnpm i' )"), text)
        XCTAssertTrue(text.contains("export CONDUCTOR_ROOT_PATH="), text)
    }

    func testANewSetupAsksAndAYesIsKept() async throws {
        let (starter, settings) = try await setupStarter(allowed: false)
        let worktree = Worktree(repo: folder, path: folder, branch: "wt/x")
        let waiting = Task { await starter.prepareWorktree(repo: self.folder, into: worktree) }
        while starter.worktreeAsk == nil { await Task.yield() }
        XCTAssertEqual(starter.worktreeAsk?.kind, .setup(.init(command: "pnpm i", source: .conductor)))
        XCTAssertEqual(fake.count("seed"), 0)
        starter.answerWorktreeAsk(try XCTUnwrap(starter.worktreeAsk?.id), yes: true)
        await waiting.value
        XCTAssertEqual(fake.count("seed \(folder!)"), 1)
        XCTAssertEqual(settings.worktreeSetupsAllowed, [try XCTUnwrap(WorktreeSetup.approval(repo: folder, worktree: folder, command: "pnpm i"))])
    }

    func testASetupNobodyAnsweredNeverRuns() async throws {
        let (starter, settings) = try await setupStarter(allowed: false)
        await starter.prepareWorktree(repo: folder, into: Worktree(repo: folder, path: folder, branch: "wt/x"),
                                      waitAtMost: .milliseconds(50))
        XCTAssertEqual(fake.count("seed"), 0)
        XCTAssertEqual(settings.worktreeSetupsAllowed, [])
        XCTAssertNil(starter.worktreeAsk)
    }

    func testATerminalInANewWorktreeIsNeverAskedToSetUp() async throws {
        let (starter, _) = try await setupStarter(allowed: false)
        await starter.prepareWorktree(repo: folder, into: Worktree(repo: folder, path: folder, branch: "wt/x"), setup: false)
        XCTAssertNil(starter.worktreeAsk)
        XCTAssertEqual(fake.count("seed"), 0)
    }

    func testWorktreeThatCannotBeMade() async throws {
        fake.worktreeError = WorktreeError(message: "Git couldn't make the worktree: locked.")
        let starter = await starter()
        let before = model.tabs.count
        let started = await starter.start(task: "speed up search", kind: .claudeCode, model: nil, newWorktree: true,
                                          in: try project())
        XCTAssertFalse(started)
        XCTAssertEqual(model.tabs.count, before)
        XCTAssertEqual(model.toast?.text, "Couldn't make a worktree: Git couldn't make the worktree: locked")
        XCTAssertTrue(model.launches.isEmpty)
    }

    func testWorktreeStartRunsInTheWorktree() async throws {
        let path = root.appendingPathComponent("wt/speed-up-search").path
        fake.worktree = Worktree(repo: folder, path: path, branch: "wt/speed-up-search")
        let starter = await starter()
        _ = await starter.start(task: "speed up search", kind: .claudeCode, model: nil, newWorktree: true,
                                in: try project())
        let id = try XCTUnwrap(model.selectedTabID)
        XCTAssertEqual(fake.calls.first { $0.hasPrefix("createWorktree") }, "createWorktree \(folder!)")
        XCTAssertEqual(try tab(id).branch, "wt/speed-up-search")
        XCTAssertEqual(fake.count("currentBranch"), 0)
        XCTAssertEqual(model.launches[id]?.worktree?.path, path)
        XCTAssertEqual(model.launches[id]?.workingFolder, path)
        XCTAssertEqual(model.launches[id]?.projectFolder, folder)
        XCTAssertEqual(surfaces.folder(for: id), path)
    }

    // MARK: A mod's start (K10)

    /// A mod's start goes the card's way: the person's permissions for the new tab, the script, no flag from the mod.
    /// With no message the agent opens at its prompt and the toast names the mod; a worktree is on the branch it named.
    func testAModsStartUsesThePersonsPermissionsAndNamesTheMod() async throws {
        let starter = await starter()
        let project = try project()
        var quick: String?
        starter.onQuickAdded = { quick = $0 }
        let outcome = await starter.startForMod(ModStart(kind: .claudeCode, model: nil, task: "", place: .project, projectID: project.id,
                                                         announcedBy: "Kanban", announcedIn: "in web-app"))
        guard case .started(let id, _, nil) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(quick, id)
        XCTAssertEqual(try tab(id).title, "New session")
        XCTAssertEqual(model.toast?.text, "Mod “Kanban” started Claude in web-app · not filed")
        XCTAssertEqual(model.toast?.plain, false, "Coral's own: no layout's notices mod draws it")
        XCTAssertNil(starter.lastStarts.lastKind, "a mod's start leaves the person's last agent as it was")
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: permissionsFile)) as? [String: Any])
        let projects = try XCTUnwrap(saved["projects"] as? [String: Any])
        let entry = try XCTUnwrap(projects[PermissionsStore.key(folder)] as? [String: Any])
        XCTAssertNotNil((entry["agents"] as? [String: Any])?[id], "the person's own permissions for this tab")
        let text = try String(contentsOf: try script(of: id).scriptURL, encoding: .utf8)
        for flag in ["dangerously", "--yolo", "bypassPermissions"] { XCTAssertFalse(text.contains(flag), flag) }

        let branched = await starter.startForMod(ModStart(kind: .claudeCode, model: "sonnet", task: "fix the login loop",
                                                          place: .newWorktree(branch: "fix/login-412", from: "origin/main"),
                                                          projectID: project.id))
        guard case .started(let second, let branch, let worktree?) = branched else { return XCTFail("\(branched)") }
        XCTAssertEqual(fake.calls.first { $0.hasPrefix("createModWorktree") }, "createModWorktree fix/login-412 origin/main")
        XCTAssertEqual(branch, "fix/login-412")
        XCTAssertEqual(model.launches[second]?.worktree, worktree)
        XCTAssertEqual(model.launches[second]?.task, "fix the login loop")
        XCTAssertEqual(try tab(second).title, "Fix the login loop")
        // A worktree git couldn't make fails with fixed words: git's line may quote the branch or a path.
        fake.worktreeError = WorktreeError(message: "Git couldn't make the worktree: fatal: 'secret/branch' at /Users/x")
        let failed = await starter.startForMod(ModStart(kind: .claudeCode, model: nil, task: "x y",
                                                        place: .newWorktree(branch: "secret/branch", from: nil), projectID: project.id))
        XCTAssertEqual(failed, .failed("couldn't make the worktree"))
        // Never in Home.
        let home = model.homeProject()
        let inHome = await starter.startForMod(ModStart(kind: .claudeCode, model: nil, task: "", place: .project, projectID: home))
        XCTAssertEqual(inHome, .failed("agents never start in Home"))
    }

    // MARK: Try again

    func testTryAgainWritesANewScriptWithANewSession() async throws {
        let starter = await starter()
        _ = await starter.start(task: "speed up search", kind: .claudeCode, model: nil, newWorktree: false,
                                in: try project())
        let id = try XCTUnwrap(model.selectedTabID)
        let first = try XCTUnwrap(model.launches[id])
        try writeStatus("missing", for: id)
        surfaces.typePending(id)
        await waitUntil("failed") { model.launches[id]?.failure != nil }

        await starter.tryAgain(id)
        let again = try XCTUnwrap(model.launches[id])
        XCTAssertEqual(again.state, .starting)
        XCTAssertNotEqual(again.scriptID, first.scriptID)
        XCTAssertNotNil(again.sessionID)
        XCTAssertNotEqual(again.sessionID, first.sessionID)
        let item = try tab(id)
        XCTAssertEqual(item.kind, .claudeCode)
        XCTAssertEqual(item.agentName, first.agentName)
        XCTAssertEqual(item.status, .working)
        XCTAssertEqual(surfaces.pendingLine(for: id), try script(of: id).typedLine)

        try writeStatus("started", for: id)
        surfaces.typePending(id)
        await waitUntil("started") { model.launches[id]?.state == .started }
    }

    func testDismissKeepsATerminal() async throws {
        let only = [InstalledAgent(kind: .codex, executable: root.appendingPathComponent("bin/codex"), version: nil)]
        let starter = await starter(catalog: await catalog(only))
        _ = await starter.start(task: "speed up search", kind: .claudeCode, model: nil, newWorktree: false,
                                in: try project())
        let id = try XCTUnwrap(model.selectedTabID)
        starter.dismissFailure(id)
        XCTAssertEqual(model.launches[id]?.state, .plain)
        XCTAssertEqual(try tab(id).kind, .shell)
        // Nothing to try again once dismissed.
        await starter.tryAgain(id)
        XCTAssertEqual(model.launches[id]?.state, .plain)
    }

    // MARK: Closing

    func testClosingATabInItsWorktreeAsksFirst() async throws {
        let path = root.appendingPathComponent("wt/speed-up-search").path
        fake.worktree = Worktree(repo: folder, path: path, branch: "wt/speed-up-search")
        let starter = await starter()
        let project = try project()
        _ = await starter.start(task: "speed up search", kind: .claudeCode, model: nil, newWorktree: true,
                                in: project)
        let id = try XCTUnwrap(model.selectedTabID)

        starter.requestClose(id)
        XCTAssertEqual(starter.closing?.tab, id)
        XCTAssertEqual(starter.closing?.worktree.branch, "wt/speed-up-search")
        XCTAssertTrue(model.tabs.contains { $0.id == id })
        await waitUntil("counted") { starter.closing?.counted == true }
        XCTAssertEqual(starter.closing?.uncommitted, 2)
        XCTAssertEqual(CloseWorktreeSheet.body(try XCTUnwrap(starter.closing)),
                       "wt/speed-up-search has 2 changes not committed. Removing it deletes them.")

        starter.cancelClose()
        XCTAssertNil(starter.closing)
        XCTAssertTrue(model.tabs.contains { $0.id == id })
        XCTAssertNotNil(model.launches[id])

        starter.requestClose(id)
        starter.closeKeepingWorktree()
        XCTAssertNil(starter.closing)
        XCTAssertFalse(model.tabs.contains { $0.id == id })
        XCTAssertEqual(model.toast?.text, "Kept the worktree · \(Project.shownPath(path))")
        // lint: allow sleep-then-assert: proves the kept worktree isn't removed, which only waiting can show
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(fake.count("removeWorktree"), 0)
    }

    func testRemovingTheWorktree() async throws {
        let path = root.appendingPathComponent("wt/speed-up-search").path
        fake.worktree = Worktree(repo: folder, path: path, branch: "wt/speed-up-search")
        let starter = await starter()
        let project = try project()

        _ = await starter.start(task: "speed up search", kind: .claudeCode, model: nil, newWorktree: true,
                                in: project)
        let first = try XCTUnwrap(model.selectedTabID)
        starter.requestClose(first)
        starter.closeRemovingWorktree()
        XCTAssertNil(starter.closing)
        XCTAssertFalse(model.tabs.contains { $0.id == first })
        await waitUntil("removed") { model.toast?.text == "Removed the worktree" }
        XCTAssertEqual(fake.count("removeWorktree"), 1)

        fake.branchKept = true
        _ = await starter.start(task: "speed up search", kind: .claudeCode, model: nil, newWorktree: true,
                                in: project)
        let second = try XCTUnwrap(model.selectedTabID)
        starter.requestClose(second)
        starter.closeRemovingWorktree()
        await waitUntil("kept branch") {
            model.toast?.text == "Removed the worktree · kept branch wt/speed-up-search, it has commits"
        }
        XCTAssertEqual(fake.count("removeWorktree"), 2)

        fake.removeError = WorktreeError(message: "Git couldn't remove the worktree: busy.")
        _ = await starter.start(task: "speed up search", kind: .claudeCode, model: nil, newWorktree: true,
                                in: project)
        let third = try XCTUnwrap(model.selectedTabID)
        starter.requestClose(third)
        starter.closeRemovingWorktree()
        await waitUntil("error") { model.toast?.text.contains("Couldn't remove the worktree") == true }
        XCTAssertEqual(model.toast?.text,
                       "Tab closed. Couldn't remove the worktree: Git couldn't remove the worktree: busy")
        XCTAssertFalse(model.tabs.contains { $0.id == third })
    }

    func testTheWorktreeIsRemovedEvenWhenTheStarterGoesWhileShellsEnd() async throws {
        let path = root.appendingPathComponent("wt/speed-up-search").path
        fake.worktree = Worktree(repo: folder, path: path, branch: "wt/speed-up-search")
        let gate = Gate()
        var starter: TabStarter? = await starter(shellsEnded: { _ in await gate.wait() })
        let project = try project()
        _ = await starter?.start(task: "speed up search", kind: .claudeCode, model: nil, newWorktree: true,
                                 in: project)
        let id = try XCTUnwrap(model.selectedTabID)
        starter?.requestClose(id)
        starter?.closeRemovingWorktree()
        await waitUntil("the wait for the shells") { gate.waiting }

        // The window goes (and its starter with it) while the shells end.
        weak var gone = starter
        starter = nil
        XCTAssertNil(gone, "the starter is gone")
        XCTAssertEqual(fake.count("removeWorktree"), 0, "not before the shells ended")

        gate.open()
        await waitUntil("removed") { fake.count("removeWorktree") == 1 }
        await waitUntil("the toast") { model.toast?.text == "Removed the worktree" }
        // lint: allow sleep-then-assert: proves no second removal follows, which only waiting can show
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(fake.count("removeWorktree"), 1)
    }

    func testClosedSessionsAreWaitedForAtOnce() async {
        let fake = fake!
        let sessions = [UUID(), UUID(), UUID()]
        let clock = ContinuousClock()
        let start = clock.now
        await TabStarter.waitForAll(sessions) { session in
            try? await Task.sleep(for: .milliseconds(300))
            fake.record("ended \(session)")
        }
        XCTAssertEqual(fake.count("ended"), 3)
        XCTAssertLessThan(clock.now - start, .milliseconds(800), "one wait for all, not one per session")
        // None: no wait at all.
        await TabStarter.waitForAll([]) { _ in fake.record("ended") }
        XCTAssertEqual(fake.count("ended"), 3)
    }

    func testATabWithoutAWorktreeClosesAtOnce() async throws {
        let starter = await starter()
        _ = await starter.start(task: "speed up search", kind: .claudeCode, model: nil, newWorktree: false,
                                in: try project())
        let id = try XCTUnwrap(model.selectedTabID)
        starter.requestClose(id)
        XCTAssertNil(starter.closing)
        XCTAssertFalse(model.tabs.contains { $0.id == id })
        XCTAssertEqual(fake.count("uncommitted"), 0)

        // A sample tab too.
        starter.requestClose("claude-1")
        XCTAssertNil(starter.closing)
        XCTAssertFalse(model.tabs.contains { $0.id == "claude-1" })
    }

    func testCloseSheetBody() {
        let worktree = Worktree(repo: "/r", path: "/r-wt", branch: "wt/x")
        XCTAssertEqual(CloseWorktreeSheet.body(.init(tab: "t", worktree: worktree, uncommitted: nil)), "wt/x")
        XCTAssertEqual(CloseWorktreeSheet.body(.init(tab: "t", worktree: worktree, uncommitted: nil, counted: true)),
                       "wt/x may have changes not committed. Removing it deletes them.")
        XCTAssertEqual(CloseWorktreeSheet.body(.init(tab: "t", worktree: worktree, uncommitted: 0, counted: true)),
                       "wt/x has nothing left to commit.")
        XCTAssertEqual(CloseWorktreeSheet.body(.init(tab: "t", worktree: worktree, uncommitted: 1, counted: true)),
                       "wt/x has 1 change not committed. Removing it deletes them.")
    }

    // MARK: Sample projects

    func testSampleProjectsStartNothingReal() async throws {
        let starter = await starter()
        let sample = try XCTUnwrap(model.selectedProject)
        XCTAssertNil(sample.folder)
        XCTAssertNil(starter.isGitFolder(sample))
        let before = model.tabs.count
        let started = await starter.start(task: "speed up search", kind: .claudeCode, model: nil, newWorktree: true,
                                          in: sample)
        XCTAssertFalse(started)
        XCTAssertEqual(model.tabs.count, before)
        XCTAssertTrue(fake.calls.isEmpty)

        // The card's sample path: a sample tab, with no launch, on both faces: Terminal first, ⌘E to Chat.
        let id = try XCTUnwrap(model.startAgent(task: "speed up search", kind: .claudeCode, model: "Opus",
                                                newWorktree: false))
        XCTAssertNil(model.launches[id])
        let window = ui()
        XCTAssertEqual(window.face(for: try tab(id)), .terminal)
        window.toggleFace(try tab(id))
        XCTAssertEqual(window.face(for: try tab(id)), .chat)
        XCTAssertTrue(fake.calls.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".coral").path))
    }

    /// A window's UI on its own defaults, its faces following this model's launches as the window wires them.
    // MARK: Build rooms (P8.8)

    /// A room in this test's own temp folder, with a fake `coral-terminal` to copy as its guard.
    private func room(_ id: String = "clock") throws -> RoomTab {
        try room([id], title: "Clock")
    }

    private func room(_ ids: [String], title: String) throws -> RoomTab {
        let base = URL(fileURLWithPath: try XCTUnwrap(BuildGuard.realPath(root.path)))
        let tool = base.appendingPathComponent("Fake.app/Contents/Helpers/coral-terminal")
        try FileManager.default.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: tool.path, contents: Data("#!/bin/sh\nexit 2\n".utf8), attributes: [.posixPermissions: 0o755])
        let made = try XCTUnwrap(BuildRoom.make(modIDs: ids, recipe: "# Clock\n\nA clock.\n", credit: "mira/clock", tool: tool,
                                                parent: base.appendingPathComponent("coral-build", isDirectory: true)))
        // Its folders go with the test's root; it is discarded (its lock let go) only where the test closes it.
        return RoomTab(made, title: title, owner: "mira")
    }

    private func roomStarter() async throws -> (TabStarter, RoomTab) {
        let room = try room()
        let starter = await starter()
        _ = try project()
        return (starter, room)
    }

    func testARoomTabStartsClosedInAndNeverThroughThePersonsPermissions() async throws {
        let (starter, room) = try await roomStarter()
        let idOpened = await starter.startInRoom(room, kind: .claudeCode)
        let id = try XCTUnwrap(idOpened)
        XCTAssertEqual(model.selectedTabID, id)
        XCTAssertEqual(try tab(id).title, "Clock")
        let launch = try XCTUnwrap(model.launches[id])
        XCTAssertEqual(launch.room, room)
        XCTAssertEqual(launch.workingFolder, room.url.path)
        XCTAssertEqual(surfaces.folder(for: id), room.url.path)
        // Nothing of the person's: no permissions written, no servers or hooks asked for, no model.
        XCTAssertFalse(FileManager.default.fileExists(atPath: permissionsFile.path), "PermissionsStore never saw this tab")
        XCTAssertEqual(fake.count("servers"), 0)
        XCTAssertEqual(fake.count("codexTrust"), 0)
        let script = try script(of: id)
        let text = try String(contentsOf: script.scriptURL, encoding: .utf8)
        XCTAssertTrue(text.contains("'--settings' '\(room.buildRoom.claudeSettingsURL.path)'"), text)
        XCTAssertTrue(text.contains("'--setting-sources' ''"), text)
        XCTAssertTrue(text.contains("'--tools' '\(BuildRoom.claudeTools)'"), text)
        XCTAssertFalse(text.contains("--model"), text)
        XCTAssertTrue(text.contains(BuildRoom.environmentVariable), text)
        let prompt = try String(contentsOf: script.promptURL, encoding: .utf8)
        XCTAssertTrue(prompt.hasPrefix("Build a Coral mod in mods/clock/"), prompt)
        XCTAssertTrue(prompt.contains("mira/clock"), prompt)

        // Try again starts it closed in again, never plain.
        surfaces.typePending(id)
        try writeStatus("missing", for: id)
        await waitUntil("the failure") { model.launches[id]?.failure != nil }
        await starter.tryAgain(id)
        await waitUntil("a new script") { model.launches[id]?.scriptID != script.id && model.launches[id]?.scriptID != nil }
        let again = try String(contentsOf: try self.script(of: id).scriptURL, encoding: .utf8)
        XCTAssertTrue(again.contains("'--settings' '\(room.buildRoom.claudeSettingsURL.path)'"), again)
        XCTAssertFalse(FileManager.default.fileExists(atPath: permissionsFile.path))
    }

    func testASetsRoomTabStartsClosedInWithEveryModNamedAndGoesWithItsTab() async throws {
        let starter = await starter()
        _ = try project()
        let room = try room(["files", "port-map"], title: "Crew")
        let idOpened = await starter.startInRoom(room, kind: .claudeCode)
        let id = try XCTUnwrap(idOpened)
        XCTAssertEqual(try tab(id).title, "Crew")
        XCTAssertEqual(model.launches[id]?.room?.modIDs, ["files", "port-map"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: permissionsFile.path), "PermissionsStore never saw this tab")
        let prompt = try String(contentsOf: try script(of: id).promptURL, encoding: .utf8)
        XCTAssertTrue(prompt.hasPrefix("Build 2 Coral mods, one in each of mods/files/, mods/port-map/"), prompt)
        let settings = try String(contentsOf: room.buildRoom.claudeSettingsURL, encoding: .utf8)
        XCTAssertTrue(settings.contains("'--mod' 'files' '--mod' 'port-map'"), "the hook holds it to both, and only both")
        starter.requestClose(id)
        await waitUntil("the room to go") { !FileManager.default.fileExists(atPath: room.url.path) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: room.guardFolder.path))
    }

    func testACodexRoomTurnsOffWhatCodexListsAndWithNoListDoesNotStart() async throws {
        let (starter, room) = try await roomStarter()
        let idOpened = await starter.startInRoom(room, kind: .codex)
        let id = try XCTUnwrap(idOpened)
        XCTAssertEqual(fake.count("roomCodexTrust 1"), 1)
        XCTAssertEqual(fake.count("roomCodexServers"), 1)
        let text = try String(contentsOf: try script(of: id).scriptURL, encoding: .utf8)
        XCTAssertTrue(text.contains("mcp_servers.docs.enabled=false"), text)
        XCTAssertTrue(text.contains("'-C' '\(room.url.path)'"), text)
        XCTAssertFalse(FileManager.default.fileExists(atPath: permissionsFile.path))

        // Codex didn't list its servers: no start at all, and no plain one in its place.
        fake.roomServers = nil
        let pulse = try self.room("pulse")
        let otherOpened = await starter.startInRoom(pulse, kind: .codex)
        let other = try XCTUnwrap(otherOpened)
        XCTAssertEqual(model.launches[other]?.failure, .notClosedIn)
        XCTAssertNil(model.launches[other]?.scriptID)
        XCTAssertEqual(try tab(other).kind, .shell)
        XCTAssertTrue(StartFailure.notClosedIn.line(folderShown: "~").hasPrefix("Coral couldn't close it in"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: permissionsFile.path))
    }

    func testOnlyAgentsCoralClosesInTakeARoomAndNeverInHome() async throws {
        let (starter, room) = try await roomStarter()
        for kind in [AgentKind.openCode, .copilot, .shell] {
            let opened = await starter.startInRoom(room, kind: kind)
            XCTAssertNil(opened, kind.rawValue)
        }
        // From Home, the tab goes to the first real project, never Home.
        model.selectProject(model.homeProject())
        let place = try XCTUnwrap(starter.roomPlacement())
        XCTAssertFalse(model.isHome(place.projectID))
        XCTAssertNotNil(model.projects.first { $0.id == place.projectID }?.folder)
    }

    func testClosingARoomTabTakesItsRoomAway() async throws {
        let (starter, room) = try await roomStarter()
        let idOpened = await starter.startInRoom(room, kind: .claudeCode)
        let id = try XCTUnwrap(idOpened)
        XCTAssertTrue(FileManager.default.fileExists(atPath: room.url.path))
        // ⌘T beside it opens in the project's folder, never in the room.
        XCTAssertEqual(starter.placementForNewTab()?.folder, folder)
        starter.requestClose(id)
        XCTAssertNil(model.launches[id])
        // Only once its shell ended (here at once): never from under the agent.
        await waitUntil("the room to go") { !FileManager.default.fileExists(atPath: room.url.path) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: room.guardFolder.path))
    }

    func testARoomTabIsNeverSavedRestoredReopenedOrHandedOff() async throws {
        let (starter, room) = try await roomStarter()
        let idOpened = await starter.startInRoom(room, kind: .claudeCode)
        let id = try XCTUnwrap(idOpened)
        // Not saved: no Restore, no Recently closed.
        let live = WorkspaceStore.Live(projects: model.projects, groups: model.groups, tabs: model.tabs, launches: model.launches,
                                       folders: [:], sessions: [:])
        let rows = WorkspaceStore.rows(live, previous: WorkspaceRows())
        XCTAssertFalse(rows.tabs.contains { $0.id == id })
        // Hand off refuses it.
        let handed = await starter.startHandoff(kind: .claudeCode, from: try tab(id), prompt: "go on", readDirs: [])
        XCTAssertNil(handed)
        // A restored launch in a room says why and never starts.
        var waitingLaunch = try XCTUnwrap(model.launches[id])
        waitingLaunch.state = .awaitingRestore
        model.setLaunch(waitingLaunch, for: id)
        let name = try tab(id).agentName
        let resumed = await starter.resumeRestored(id, check: .free, run: false)
        XCTAssertFalse(resumed)
        XCTAssertEqual(try tab(id).last, "It was building a mod closed in its own folder, so \(name) didn't resume.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: room.url.path), "its room goes with it")
        XCTAssertNil(model.launches[id]?.room, "a Terminal now, not a room tab")
    }

    func testAClosedTabInARoomFolderIsNeverReopened() async throws {
        let starter = await starter()
        let project = try project()
        let parent = try XCTUnwrap(BuildRoom.parent)
        let record = closed(.claudeCode, session: "0f6c1d2e-1111-4222-8333-444455556666",
                            cwd: parent.appendingPathComponent("clock-0011aabb").path, in: project)
        XCTAssertTrue(RoomTab.isInRoom(record.cwd))
        XCTAssertFalse(RoomTab.isInRoom(folder))
        XCTAssertFalse(starter.reopen(record))
        XCTAssertFalse(model.tabs.contains { $0.id == record.id })
    }

    // MARK: Reopen (T4.3)

    private func closed(_ kind: AgentKind, session: String? = nil, cwd: String? = nil, in project: Project) -> ClosedTabRecord {
        ClosedTabRecord(id: UUID().uuidString, projectID: project.id, groupID: nil, title: "Fix the badge",
                        kind: kind == .shell ? "shell" : "agent", agentKind: kind == .shell ? nil : kind.rawValue,
                        sessionID: session, transcriptPath: nil, cwd: cwd ?? folder, branch: "main", worktree: nil,
                        closed: Date(), position: 0, agentName: kind == .shell ? nil : "Claude 7", model: "Opus",
                        modelID: "opus")
    }

    func testReopenResumesTheAgentsSessionInItsFolder() async throws {
        let starter = await starter()
        let project = try project()
        let session = "0f6c1d2e-1111-4222-8333-444455556666"
        let record = closed(.claudeCode, session: session, in: project)
        XCTAssertTrue(starter.reopen(record))
        let item = try tab(record.id)
        XCTAssertEqual(model.selectedTabID, record.id)
        XCTAssertEqual(item.kind, .claudeCode)
        XCTAssertEqual(item.agentName, "Claude 7")
        XCTAssertEqual(item.title, "Fix the badge")
        XCTAssertEqual(model.toast?.text, "Reopened Fix the badge")
        await waitUntil("the start script") { model.launches[record.id]?.scriptID != nil }
        let launch = try XCTUnwrap(model.launches[record.id])
        XCTAssertEqual(launch.resumes, session)
        XCTAssertEqual(launch.sessionID, session)
        XCTAssertEqual(launch.model, "opus")
        XCTAssertEqual(launch.workingFolder, folder)
        let text = try String(contentsOf: try script(of: record.id).scriptURL, encoding: .utf8)
        XCTAssertTrue(text.contains("'--resume' '\(session)'"), text)
        XCTAssertFalse(text.contains("--session-id"), text)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try script(of: record.id).promptURL.path), "no task")
        XCTAssertEqual(surfaces.folder(for: record.id), folder)
    }

    func testAClaudeSessionNeverWrittenStartsFresh() async throws {
        let starter = await starter()
        let record = closed(.claudeCode, session: "11111111-2222-4333-8444-555566667777", in: try project())
        XCTAssertTrue(starter.reopen(record))
        XCTAssertEqual(try tab(record.id).kind, .claudeCode)
        await waitUntil("the start script") { model.launches[record.id]?.scriptID != nil }
        XCTAssertNil(model.launches[record.id]?.resumes)
        let text = try String(contentsOf: try script(of: record.id).scriptURL, encoding: .utf8)
        XCTAssertTrue(text.contains("--session-id"), text)
        XCTAssertFalse(text.contains("--resume"), text)
    }

    func testReopenedCodexResumesItsThread() async throws {
        let starter = await starter()
        let record = closed(.codex, session: "thread-42", in: try project())
        XCTAssertTrue(starter.reopen(record))
        await waitUntil("the start script") { model.launches[record.id]?.scriptID != nil }
        let text = try String(contentsOf: try script(of: record.id).scriptURL, encoding: .utf8)
        XCTAssertTrue(text.contains("'resume' 'thread-42'"), text)
    }

    func testAnAgentWithNoSessionComesBackAsATerminalThatSaysWhy() async throws {
        let starter = await starter()
        let project = try project()
        for session in [nil, "-rf", "a;b"] as [String?] {
            let record = closed(.claudeCode, session: session, in: project)
            XCTAssertTrue(starter.reopen(record))
            let item = try tab(record.id)
            XCTAssertEqual(item.kind, .shell)
            XCTAssertEqual(item.last, "No session to resume.")
            XCTAssertEqual(model.toast?.text, "Reopened Fix the badge as a Terminal")
            XCTAssertEqual(model.launches[record.id]?.state, .plain)
            XCTAssertNil(model.launches[record.id]?.scriptID)
            XCTAssertEqual(surfaces.folder(for: record.id), folder)
        }
    }

    func testAGoneFolderReopensInTheProjects() async throws {
        let starter = await starter()
        let record = closed(.claudeCode, session: "s-1", cwd: folder + "/gone-worktree", in: try project())
        XCTAssertTrue(starter.reopen(record))
        XCTAssertEqual(try tab(record.id).kind, .shell)
        XCTAssertEqual(try tab(record.id).last, "Its folder is gone.")
        XCTAssertEqual(surfaces.folder(for: record.id), folder)
    }

    func testATerminalReopensInItsFolderAndAGoneProjectReopensNothing() async throws {
        let starter = await starter()
        let project = try project()
        let record = closed(.shell, in: project)
        XCTAssertTrue(starter.reopen(record))
        XCTAssertEqual(try tab(record.id).kind, .shell)
        XCTAssertEqual(try tab(record.id).last, "Reopened.")
        XCTAssertEqual(model.toast?.text, "Reopened Fix the badge")
        var orphan = closed(.shell, in: project)
        orphan.projectID = "gone"
        XCTAssertFalse(starter.reopen(orphan))
        XCTAssertFalse(model.tabs.contains { $0.id == orphan.id })
    }

    // MARK: Restore after restart (T4.2)

    /// An agent tab as a launch after a restart shows it: its agent's kind, a launch waiting on Restore agents?.
    private func waiting(_ kind: AgentKind, session: String?, cwd: String? = nil, in project: Project) throws -> String {
        let id = UUID().uuidString
        XCTAssertTrue(model.reopenTab(id: id, projectID: project.id, groupID: nil, position: 0, title: "Fix the badge",
                                      kind: kind, agentName: "Claude 7", modelName: "Opus", branch: "main"))
        model.setLaunch(TabLaunch(kind: kind, agentName: "Claude 7", projectFolder: folder, workingFolder: cwd ?? folder,
                                  task: "", model: "opus", sessionID: session, resumes: session,
                                  state: .awaitingRestore), for: id)
        return id
    }

    func testARestoredAgentResumesInItsPlace() async throws {
        let starter = await starter()
        let session = "0f6c1d2e-1111-4222-8333-444455556666"
        let id = try waiting(.claudeCode, session: session, in: try project())
        let started = await starter.resumeRestored(id, check: .free, run: false)
        XCTAssertTrue(started)
        XCTAssertEqual(try tab(id).kind, .claudeCode)
        XCTAssertEqual(try tab(id).last, "Resuming…")
        await waitUntil("the start script") { model.launches[id]?.scriptID != nil }
        let text = try String(contentsOf: try script(of: id).scriptURL, encoding: .utf8)
        XCTAssertTrue(text.contains("'--resume' '\(session)'"), text)
        XCTAssertTrue(text.contains("'--model' 'opus'"), text)
        // Only Coral's own words: nothing saved from an old command line comes back.
        XCTAssertFalse(text.contains("--dangerously"), text)
        XCTAssertEqual(surfaces.folder(for: id), folder)
        // Only once: a second call finds it started.
        let again = await starter.resumeRestored(id, check: .free, run: false)
        XCTAssertFalse(again)
    }

    func testARestoredAgentThatCantResumeSaysWhyInItsTab() async throws {
        let starter = await starter()
        let project = try project()
        let cases: [(String?, String?, ResumeGuard.Check, String)] = [
            ("s-1", nil, .running(4512), "Its session already runs in process 4512, so Claude 7 didn't resume here."),
            ("s-1", nil, .running(nil), "Its session is open in another Codex, so Claude 7 didn't resume here."),
            ("s-1", nil, .unknown, "Couldn't check whether its session already runs, so Claude 7 didn't resume."),
            (nil, nil, .free, "No session to resume, so Claude 7 didn't start."),
            ("s-1", folder + "/gone", .free, "Its folder is gone, so Claude 7 didn't resume."),
        ]
        for (session, cwd, check, why) in cases {
            let id = try waiting(.codex, session: session, cwd: cwd, in: project)
            let started = await starter.resumeRestored(id, check: check, run: false)
            XCTAssertFalse(started)
            let item = try tab(id)
            XCTAssertEqual(item.kind, .shell)
            XCTAssertEqual(item.last, why)
            XCTAssertEqual(model.launches[id]?.state, .plain)
            XCTAssertEqual(surfaces.folder(for: id), folder)
            // The tab's shell prints it first: a note script, never a start.
            let line = try XCTUnwrap(surfaces.pendingLine(for: id))
            let path = try XCTUnwrap(line.split(separator: "'").dropFirst().first.map(String.init))
            let note = try String(contentsOfFile: path, encoding: .utf8)
            XCTAssertTrue(note.contains("printf '%s\\n' " + Shell.quote("Coral: " + why)), note)
            XCTAssertFalse(note.contains("exec"), note)
        }
    }

    func testARestoredClaudeSessionNeverWrittenStartsFresh() async throws {
        let starter = await starter()
        let id = try waiting(.claudeCode, session: "11111111-2222-4333-8444-555566667777", in: try project())
        let started = await starter.resumeRestored(id, check: .free, run: false)
        XCTAssertTrue(started)
        await waitUntil("the start script") { model.launches[id]?.scriptID != nil }
        let text = try String(contentsOf: try script(of: id).scriptURL, encoding: .utf8)
        XCTAssertTrue(text.contains("--session-id"), text)
        XCTAssertFalse(text.contains("--resume"), text)
    }

    func testRestoreAgentsResumesTheCheckedOnesAndClosesTheRest() async throws {
        let starter = await starter()
        let project = try project()
        let one = try waiting(.claudeCode, session: "0f6c1d2e-1111-4222-8333-444455556666", in: project)
        let two = try waiting(.codex, session: "thread-2", in: project)
        let terminal = model.openLaunchedTab(title: "bench", kind: .shell, modelName: nil, branch: "main", in: project.id,
                                             group: nil, after: nil)!
        let defaults = UserDefaults(suiteName: suite)!
        var guardian = ResumeGuard(home: home)
        guardian.processes = { [] }
        let memory = RestoreMemory(defaults: defaults)
        let offer = RestoreOffer(restartAt: Date(), downAt: nil, tabs: [one, two, terminal])
        memory.setPending(offer)
        let restore = RestoreAgents(offer: offer, starter: starter, guardian: guardian, memory: memory)
        restore.gapAfterAgent = .milliseconds(10)
        XCTAssertEqual(restore.projects.map(\.tabs), [[one, two, terminal]])
        XCTAssertEqual(restore.checked, [one, two, terminal])
        XCTAssertEqual(restore.restoreTitle, "Restore 3 tabs")
        restore.toggle(two)
        XCTAssertEqual(restore.restoreTitle, "Restore 2 tabs")
        // Nothing checked: ↵ does nothing (the button is off).
        let all = restore.checked
        restore.checked = []
        restore.restore()
        XCTAssertFalse(restore.answered)
        restore.checked = all
        XCTAssertEqual(restore.countLabel(restore.projects[0]), "2 of 3")
        restore.restore()
        XCTAssertEqual(memory.pending?.tabs, [one], "answered: only the agents still waiting their turn stay offered")
        XCTAssertFalse(model.tabs.contains { $0.id == two }, "not checked: closed")
        XCTAssertTrue(model.tabs.contains { $0.id == terminal })
        await waitUntil("the resume") { model.launches[one]?.scriptID != nil }
        XCTAssertEqual(try tab(one).kind, .claudeCode)
        // Its claim is held: another start of the same session within a minute is refused.
        XCTAssertEqual(guardian.claim(kind: .claudeCode, id: "0f6c1d2e-1111-4222-8333-444455556666"), .heldElsewhere)
        await waitUntil("the queue to end") { memory.pending == nil }
    }

    func testNotNowClosesEveryTabIntoRecentlyClosed() async throws {
        let starter = await starter()
        let project = try project()
        let one = try waiting(.claudeCode, session: "s-1", in: project)
        let offer = RestoreOffer(restartAt: Date(), downAt: nil, tabs: [one])
        var guardian = ResumeGuard(home: home)
        guardian.processes = { [] }
        let restore = RestoreAgents(offer: offer, starter: starter, guardian: guardian, memory: nil)
        restore.notNow()
        XCTAssertFalse(model.tabs.contains { $0.id == one })
        XCTAssertEqual(model.toast?.text, "Kept in Recently closed · ⇧⌘T brings a tab back")
    }

    func testARestoredSessionFoundRunningIsLeftAlone() async throws {
        let starter = await starter()
        let project = try project()
        let one = try waiting(.claudeCode, session: "0f6c1d2e-1111-4222-8333-444455556666", in: project)
        var guardian = ResumeGuard(home: home)
        guardian.processes = { [777] }
        guardian.isAgent = { $0 == 777 }
        guardian.arguments = { _ in ["claude", "--resume", "0f6c1d2e-1111-4222-8333-444455556666"] }
        let restore = RestoreAgents(offer: RestoreOffer(restartAt: Date(), downAt: nil, tabs: [one]), starter: starter,
                                    guardian: guardian, memory: nil)
        restore.restore()
        await waitUntil("the skip") { model.launches[one]?.state == .plain }
        XCTAssertEqual(try tab(one).last, "Its session already runs in process 777, so Claude 7 didn't resume here.")
    }

    private func ui() -> WorkspaceUI {
        let suite = "TabStarterTests-\(UUID().uuidString)"
        let ui = WorkspaceUI(defaults: UserDefaults(suiteName: suite)!)
        let model = model!
        ui.isTerminalOnly = { model.launches[$0] != nil }
        return ui
    }
}
