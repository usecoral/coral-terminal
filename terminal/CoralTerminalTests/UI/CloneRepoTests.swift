import CoralKit
import XCTest
@testable import CoralTerminal

/// T2.11 (Figma K1 to K6): a Terminal in Home starts where the projects are, a repo a plain Terminal clones or sits in
/// is offered as a project once, and ⌥⌘T opens a Home Terminal from anywhere.
@MainActor
final class CloneRepoTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("clone-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func folder(_ path: String) throws -> String {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.path
    }

    // MARK: The disk

    func testRepoRootIsTheNearestFolderWithAGitFolder() throws {
        let repo = try folder("code/web-app")
        _ = try folder("code/web-app/.git")
        let deep = try folder("code/web-app/src/app")
        XCTAssertEqual(RepoProbe.root(of: deep), repo)
        XCTAssertEqual(RepoProbe.root(of: repo), repo)
        XCTAssertNil(RepoProbe.root(of: try folder("code")))
    }

    func testAWorktreesGitFileIsNoRepo() throws {
        let worktree = try folder("code/wt")
        try "gitdir: /elsewhere/.git/worktrees/wt\n".write(toFile: worktree + "/.git", atomically: true, encoding: .utf8)
        XCTAssertFalse(RepoProbe.isRepo(worktree), "a worktree or submodule is never offered")
        XCTAssertNil(RepoProbe.root(of: worktree))
    }

    func testChildReposAreTheFoldersWithAGitFolderAndNotHidden() throws {
        let code = try folder("code")
        _ = try folder("code/a/.git")
        _ = try folder("code/b")
        _ = try folder("code/.hidden/.git")
        XCTAssertEqual(RepoProbe.childRepos(in: code), ["a"])
        XCTAssertNil(RepoProbe.childRepos(in: code, limit: 1), "a folder with more entries than the limit is skipped")
        XCTAssertNil(RepoProbe.childRepos(in: code + "/nowhere"))
        XCTAssertEqual(RepoProbe.childRepos(in: code) { !$0.hasSuffix("/a") }, [], "a child refused is never looked into")
        try FileManager.default.createSymbolicLink(atPath: code + "/link", withDestinationPath: code + "/a")
        XCTAssertEqual(RepoProbe.childRepos(in: code), ["a"], "a link is left out")
    }

    // MARK: What a prompt offers

    func testCandidatesAreTheRepoItIsInThenWhatAppearedSinceTheLastPrompt() {
        XCTAssertTrue(RepoProbe.candidates(folder: "/h/code", root: nil, repos: ["a"], before: nil).isEmpty,
                      "the first prompt in a folder only looks")
        let cloned = RepoProbe.candidates(folder: "/h/code", root: nil, repos: ["a", "new"],
                                          before: ("/h/code", ["a"]))
        XCTAssertEqual(cloned.map(\.folder), ["/h/code/new"])
        XCTAssertEqual(cloned.map(\.cloned), [true])
        XCTAssertTrue(RepoProbe.candidates(folder: "/h/code", root: nil, repos: ["a", "new"],
                                           before: ("/h/other", ["a"])).isEmpty, "a new folder isn't a clone")
        let inside = RepoProbe.candidates(folder: "/h/code/a/src", root: "/h/code/a", repos: [], before: nil)
        XCTAssertEqual(inside.map(\.folder), ["/h/code/a"])
        XCTAssertEqual(inside.map(\.cloned), [false])
    }

    func testOnlyReposUnderHomeWithNoHiddenFolderAreOffered() {
        XCTAssertTrue(RepoOffer.plausible("/Users/x/code/app", home: "/Users/x"))
        XCTAssertFalse(RepoOffer.plausible("/Users/x", home: "/Users/x"))
        XCTAssertFalse(RepoOffer.plausible("/opt/homebrew/Library/Taps/x", home: "/Users/x"))
        XCTAssertFalse(RepoOffer.plausible("/Users/x/.oh-my-zsh", home: "/Users/x"))
        XCTAssertFalse(RepoOffer.plausible("/Users/x/.config/nvim", home: "/Users/x"))
        XCTAssertFalse(RepoOffer.plausible("/Users/xy/code", home: "/Users/x"))
        XCTAssertFalse(RepoOffer.plausible("/Users/x/Documents/GitHub/app", home: "/Users/x"),
                       "macOS guards Documents: never read unasked")
        XCTAssertFalse(RepoOffer.plausible("/Users/x/Downloads/app", home: "/Users/x"))
        XCTAssertTrue(RepoOffer.watched("/Users/x", home: "/Users/x"))
        XCTAssertFalse(RepoOffer.watched("/Volumes/USB", home: "/Users/x"))
    }

    func testTheQuestionSaysHowItCame() {
        XCTAssertEqual(RepoOffer(tabID: "t", folder: "/h/code/web-app", cloned: true).question,
                       "You cloned web-app. Open it as a project?")
        XCTAssertEqual(RepoOffer(tabID: "t", folder: "/h/code/web-app", cloned: false).question,
                       "This Terminal is in web-app. Open it as a project?")
    }

    // MARK: The watch

    private final class Box { var offer: RepoOffer? }

    private final class Probed: @unchecked Sendable {
        private let lock = NSLock()
        private var folders: [String] = []
        func add(_ folder: String) { lock.withLock { folders.append(folder) } }
        var all: [String] { lock.withLock { folders } }
    }

    private func watch(_ box: Box, offerable: @escaping (String) -> Bool = { _ in true }) -> RepoWatch {
        let watch = RepoWatch()
        watch.watches = { _ in true }
        watch.offerable = offerable
        watch.current = { box.offer }
        watch.show = { box.offer = $0 }
        return watch
    }

    func testACloneIsOfferedAtTheNextPromptAndStaysWhileTheTerminalStaysThere() {
        let box = Box()
        let watch = watch(box)
        watch.decide(tab: "t", folder: "/h/code", root: nil, repos: ["core-api"])
        XCTAssertNil(box.offer)
        watch.decide(tab: "t", folder: "/h/code", root: nil, repos: ["core-api", "web-app"])
        XCTAssertEqual(box.offer, RepoOffer(tabID: "t", folder: "/h/code/web-app", cloned: true))
        watch.decide(tab: "t", folder: "/h/code", root: nil, repos: ["core-api", "web-app"])
        XCTAssertNotNil(box.offer, "a prompt more in the same folder keeps it")
        watch.decide(tab: "t", folder: "/h/code/web-app", root: "/h/code/web-app", repos: [])
        XCTAssertEqual(box.offer?.cloned, true, "cd into the clone keeps the same card")
        watch.decide(tab: "t", folder: "/h", root: nil, repos: ["code"])
        XCTAssertNil(box.offer, "it goes once the Terminal is somewhere else")
    }

    func testARepoTheTerminalIsInIsOfferedAndGoesWhenItLeaves() {
        let box = Box()
        let watch = watch(box)
        watch.decide(tab: "t", folder: "/h/code/app/src", root: "/h/code/app", repos: [])
        XCTAssertEqual(box.offer, RepoOffer(tabID: "t", folder: "/h/code/app", cloned: false))
        watch.decide(tab: "t", folder: "/h/code", root: nil, repos: ["app"])
        XCTAssertNil(box.offer)
    }

    func testWhatIsntOfferableIsSkippedForTheNextCandidate() {
        let box = Box()
        // ~ is a dotfiles repo: the clone under it is still offered.
        let watch = watch(box) { $0 != "/h" }
        watch.decide(tab: "t", folder: "/h", root: "/h", repos: [])
        XCTAssertNil(box.offer)
        watch.decide(tab: "t", folder: "/h", root: "/h", repos: ["new"])
        XCTAssertEqual(box.offer?.folder, "/h/new")
    }

    func testAnotherTabsCardIsLeftAloneAndForgetTakesTheTabsOwn() {
        let box = Box()
        let watch = watch(box)
        watch.decide(tab: "a", folder: "/h/code/app", root: "/h/code/app", repos: [])
        watch.decide(tab: "b", folder: "/h", root: nil, repos: [])
        XCTAssertEqual(box.offer?.tabID, "a")
        watch.forget("b")
        XCTAssertEqual(box.offer?.tabID, "a")
        watch.forget("a")
        XCTAssertNil(box.offer)
    }

    func testOnlyWatchedTabsAreProbed() async throws {
        let box = Box()
        let watch = watch(box)
        watch.home = "/h"
        watch.watches = { $0 == "shell" }
        let probed = Probed()
        watch.probe = { folder, _ in
            probed.add(folder)
            return (folder, folder, [])
        }
        watch.reported(tab: "agent", folder: "/h/code/app")
        watch.reported(tab: "shell", folder: "relative")
        watch.reported(tab: "shell", folder: "/h/Documents/app")
        watch.reported(tab: "shell", folder: "/opt/app")
        watch.reported(tab: "shell", folder: "/h/code/app")
        let offered = try await eventually { box.offer != nil }
        XCTAssertTrue(offered)
        XCTAssertEqual(probed.all, ["/h/code/app"])
    }

    // MARK: The model

    // MARK: Home agents

    private func line(_ json: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
    }

    func testAnAgentsWritesAreReadFromItsToolCallsOnly() throws {
        let lines = try [
            line(#"{"type":"user","cwd":"/Users/me","message":{"content":"write /Users/me/x/a.md"}}"#),
            line(#"{"type":"assistant","cwd":"/Users/me","message":{"content":[{"type":"text","text":"/Users/me/y/b.md"},{"type":"tool_use","name":"Write","input":{"file_path":"/Users/me/ramcap/docs/PLAN.md"}},{"type":"tool_use","name":"Read","input":{"file_path":"/Users/me/other/c.md"}}]}}"#),
            line(#"{"type":"assistant","cwd":"/Users/me/web","message":{"content":[{"type":"tool_use","name":"Edit","input":{"file_path":"src/../app.ts"}},{"type":"tool_use","name":"NotebookEdit","input":{"notebook_path":"/Users/me/nb/n.ipynb"}}]}}"#),
        ]
        let work = AgentWrites.folders(lines)
        XCTAssertEqual(work.written, ["/Users/me/ramcap/docs", "/Users/me/web", "/Users/me/nb"])
        XCTAssertEqual(work.cwd, "/Users/me/web")
    }

    func testTheRepoIsTheNewestWriteInOneThenTheFolderItIsIn() {
        let repos = ["/Users/me/ramcap", "/Users/me/web"]
        let plausible = { (folder: String) in RepoOffer.plausible(folder, home: "/Users/me") }
        var read: [String] = []
        let root = { (folder: String) -> String? in
            read.append(folder)
            return repos.first { folder == $0 || folder.hasPrefix($0 + "/") }
        }
        XCTAssertEqual(AgentWrites.repo(written: ["/Users/me/web", "/Users/me/ramcap/docs", "/Users/me/notes"],
                                        cwd: "/Users/me", home: "/Users/me", plausible: plausible, root: root),
                       "/Users/me/ramcap")
        XCTAssertEqual(AgentWrites.repo(written: ["/Users/me/.claude/memory", "/Users/me/Documents/x"],
                                        cwd: "/Users/me/web", home: "/Users/me", plausible: plausible, root: root),
                       "/Users/me/web")
        XCTAssertEqual(AgentWrites.repo(written: ["/Users/me/web", "/Users/me/ramcap/.github/workflows"], cwd: nil,
                                        home: "/Users/me", plausible: plausible, root: root), "/Users/me/ramcap",
                       "a hidden folder inside a repo still names it")
        XCTAssertNil(AgentWrites.repo(written: [], cwd: "/Users/me", home: "/Users/me", plausible: plausible, root: root))
        XCTAssertFalse(read.contains { $0.contains("/.") || $0.contains("Documents") || $0 == "/Users/me" },
                       "hidden, guarded and home folders are never read")
    }

    func testAnAgentsCardSaysItWorksThere() {
        XCTAssertEqual(RepoOffer(tabID: "t", folder: "/Users/me/ramcap", cloned: false, agent: true).question,
                       "This agent works in ramcap. Open it as a project?")
    }

    func testAProjectsFolderAndWhatIsInsideItAreKnownButHomeIsnt() {
        let model = WorkspaceModel(source: SampleWorkspace())
        let added = model.addProject(folder: "/tmp", toast: false)
        let folder = model.projects.first { $0.id == added.id }?.folder ?? ""
        XCTAssertTrue(model.isProjectFolder(orInside: folder))
        XCTAssertTrue(model.isProjectFolder(orInside: folder + "/sub"))
        XCTAssertFalse(model.isProjectFolder(orInside: folder + "x"))
        model.homeProject()
        XCTAssertFalse(model.isProjectFolder(orInside: model.homeFolder + "/code/new"))
    }

    func testAddingTheOfferedFolderTakesTheCardAway() {
        let model = WorkspaceModel(source: SampleWorkspace())
        let path = Worktrees.canonical("/tmp")
        model.setRepoOffer(RepoOffer(tabID: "t", folder: path, cloned: true))
        XCTAssertNotNil(model.repoOffer)
        model.addProject(folder: path, toast: false)
        XCTAssertNil(model.repoOffer)
    }

    // MARK: Where Home starts

    func testHomeStartsWhereMostProjectsSit() {
        let home = "/Users/x"
        XCTAssertEqual(HomeStart.automatic(projectFolders: ["/Users/x/code/a", "/Users/x/code/b", "/Users/x/work/c"],
                                           home: home), "/Users/x/code")
        XCTAssertEqual(HomeStart.automatic(projectFolders: ["/Users/x/code/a", "/Users/x/work/c"], home: home), home,
                       "no folder shared by two")
        XCTAssertEqual(HomeStart.automatic(projectFolders: [], home: home), home)
        XCTAssertEqual(HomeStart.automatic(projectFolders: ["/a", "/b"], home: home), home, "never /")
        XCTAssertEqual(HomeStart.automatic(projectFolders: ["/Users/x/a/p", "/Users/x/a/q", "/Users/x/bb/p",
                                                            "/Users/x/bb/q"], home: home), "/Users/x/a",
                       "a tie goes to the shorter")
    }

    func testAPickedFolderWinsWhileItIsThere() {
        let home = "/Users/x"
        let projects = ["/Users/x/code/a", "/Users/x/code/b"]
        XCTAssertEqual(HomeStart.folder(chosen: "/Users/x/src", projectFolders: projects, home: home) { _ in true },
                       "/Users/x/src")
        XCTAssertEqual(HomeStart.folder(chosen: "/Users/x/gone", projectFolders: projects, home: home) {
            $0 != "/Users/x/gone"
        }, "/Users/x/code")
        XCTAssertEqual(HomeStart.folder(chosen: nil, projectFolders: projects, home: home) { $0 == home }, home,
                       "an automatic folder that's gone falls back to home")
    }

    func testNotNowIsKeptNewestLastAndCapped() throws {
        let settings = TerminalSettings(database: try .inMemory())
        settings.putOffRepoOffer("/h/a")
        settings.putOffRepoOffer("/h/b")
        settings.putOffRepoOffer("/h/a")
        XCTAssertEqual(settings.repoOffersOff, ["/h/b", "/h/a"])
        for i in 0..<(TerminalSettings.repoOffersOffLimit + 5) { settings.putOffRepoOffer("/h/\(i)") }
        XCTAssertEqual(settings.repoOffersOff.count, TerminalSettings.repoOffersOffLimit)
        XCTAssertEqual(settings.repoOffersOff.last, "/h/\(TerminalSettings.repoOffersOffLimit + 4)")
    }

    // MARK: ⌥⌘T

    func testTerminalHomeIsANamedActionOnOptionCommandT() throws {
        XCTAssertEqual(try CoralAction(name: "terminal.home"), .terminalHome)
        XCTAssertEqual(ShortcutCommand.newTerminalInHome.defaultCombo, .cmd("t", option: true))
        XCTAssertEqual(ShortcutCommand.newTerminalInHome.action, .terminalHome)
        XCTAssertEqual(ShortcutCommand.newTerminalInHome.section, "Tabs")
        XCTAssertEqual(CoralAction.Name.terminalHome.fromViews, .free)
    }
}
