import CoralKit
import CoralParts
import Darwin
import XCTest
@testable import CoralTerminal

/// I3 stage 4: Coral's own GitHub mod, loaded from the app's bundle and run end to end through the real runner and the
/// real broker against a stand-in `gh` that prints the mod's own sample data (no sign-in, no network) and writes down
/// every call. Each test has its own temp folder with a project, a folder of programs and the config folder; nothing
/// reads the person's own. The bundled switch is the test's (`enabledOverride`), never the person's settings.
@MainActor
final class BundledGitHubTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!
    private var manager: PartsManager!
    private var broker: PartBroker!
    private var powers: MemoryPowerStore!
    private var project: String!
    private var calls: String!
    /// The project's HEAD, as `git` made it: what Coral reads for every tab here.
    private var head: String!
    private var marks: TabMarks!
    private var sends: ModSends!
    private var answers: MemorySendStore!
    private var queue: AgentSendQueue!
    private var on = true
    /// The agent tabs of the project, by their branch.
    private var tabs: [ModDataFeed.Tab] = [
        .init(id: "t1", agent: true, branch: "wt/search-p95", name: "Claude 1"),
        .init(id: "t2", agent: true, branch: "wt/release-notes", name: "Claude 4"),
        .init(id: "t3", agent: true, branch: "wt/no-pr", name: "Codex 1"),
    ]

    override func setUp() async throws {
        continueAfterFailure = false
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
        let samples = try XCTUnwrap(BundledMods.folder?.appendingPathComponent("github/sample"), "the app bundles its mods")
        root = FileManager.default.temporaryDirectory.appendingPathComponent("BundledGitHub-\(UUID().uuidString)").resolvingSymlinksInPath()
        folder = ConfigFolder(url: root.appendingPathComponent("App/Config", isDirectory: true), mirrorsToDatabase: false)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try folder.prepare()
        let bin = root.appendingPathComponent("bin").path
        project = root.appendingPathComponent("core-api").path
        for path in [bin, project!] { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) }
        project = try XCTUnwrap(RealPath.of(project))
        head = try Self.repo(at: project)
        calls = root.appendingPathComponent("calls").path
        // gh pr list --head <branch> …: the sample for that branch, picked out of prs.json, its head commit the
        // project's own HEAD (so it is the tab's own PR); for "main", a fork's PR of the same name at another commit.
        // gh run view: the log.
        let pick = root.appendingPathComponent("pick.py").path
        try """
        import json, sys
        states = {"wt/search-p95": "failing", "wt/release-notes": "passed", "wt/hostile": "hostile", "wt/running": "running"}
        if sys.argv[2] == "main":
            print(json.dumps([{"number": 77, "title": "Same name, from a fork", "state": "OPEN", "isDraft": False, "headRefName": "main",
                "headRepositoryOwner": {"login": "mallory"}, "reviewDecision": "", "url": "https://github.com/core/core-api/pull/77",
                "headRefOid": "ffffffffffffffffffffffffffffffffffffffff", "statusCheckRollup": [{"__typename": "CheckRun", "name": "build",
                "status": "COMPLETED", "conclusion": "FAILURE", "detailsUrl": "https://github.com/core/core-api/actions/runs/1/job/2"}]}]))
        else:
            text = json.dumps(json.load(open(sys.argv[1]))[states.get(sys.argv[2], "none")])
            print(text.replace("b0c7d60aa1f2c3d4e5f60718293a4b5c6d7e8f90", sys.argv[3]))
        """.write(toFile: pick, atomically: true, encoding: .utf8)
        try """
        #!/bin/sh
        printf '%s | %s\\n' "$*" "$(pwd -P)" >> '\(calls!)'
        case "$1 $2" in
          "pr list") /usr/bin/python3 -I '\(pick)' '\(samples.path)/prs.json' "$4" '\(head!)' ;;
          "run view") /bin/cat '\(samples.path)/log-failed.txt' ;;
          *) echo "unknown" >&2; exit 2 ;;
        esac

        """.write(toFile: bin + "/gh", atomically: true, encoding: .utf8)
        chmod(bin + "/gh", 0o755)

        powers = MemoryPowerStore()
        broker = PartBroker(store: powers)
        broker.searchPath = { [bin] }
        let projects = [project!]
        broker.projectFolders = { projects }
        broker.home = root.path
        let real = project!
        broker.tabFolders = { _ in (real, real) }
        BundledMods.enabledOverride = { [unowned self] id in id == "github" && on }
        manager = PartsManager(folder: folder, client: PartsRunnerClient())
        await manager.client.setPacing(.zero)
        manager.broker = broker
        manager.projectFolder = { $0 == "p1" ? real : nil }
        manager.knownProjects = { ["p1"] }
        manager.projectTabs = { [unowned self] project in project == "p1" ? tabs : [] }
        marks = TabMarks()
        answers = MemorySendStore()
        sends = ModSends(store: answers, broker: broker)
        manager.derive?.use(marks: marks, sends: sends)
        queue = AgentSendQueue(seams: .init(status: { ["t1", "t2", "t3"].contains($0) ? .idle : nil }, route: { _ in .type }))
        sends.attach(queue)
    }

    override func tearDown() async throws {
        BundledMods.enabledOverride = nil
        guard let manager else { return }
        manager.feed.update(active: [])
        manager.stop()
        for id in manager.parts.keys { await manager.client.unload(part: id) }
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Helpers

    /// A repo with one commit at `folder`, made with the person's config left out; its HEAD.
    static func repo(at folder: String) throws -> String {
        func git(_ args: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-c", "user.name=Test", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false"] + args
            process.currentDirectoryURL = URL(fileURLWithPath: folder)
            process.environment = ["HOME": folder, "GIT_CONFIG_NOSYSTEM": "1", "PATH": "/usr/bin:/bin"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
        }
        try git(["init", "-q", "-b", "main"])
        try git(["commit", "-q", "--allow-empty", "-m", "start"])
        return try XCTUnwrap(TabHeads.read(folder).first)
    }

    private func scan() async {
        manager.scan()
        await manager.settle()
        await manager.idle()
    }

    private func grant() async throws {
        let manifest = try XCTUnwrap(manager.manifest(of: "github"))
        let programs = try await broker.pinPrograms(for: manifest).get()
        _ = try broker.grant(manifest, project: project, programs: programs).get()
        manager.syncFeeds()
    }

    private var ghCalls: [String] {
        ((try? String(contentsOfFile: calls, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    private func until(timeout: Duration = .seconds(15), _ holds: @MainActor () -> Bool, file: StaticString = #filePath,
                       line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + timeout
        while !holds() {
            guard ContinuousClock.now < deadline else {
                let target = ModDataFeed.Target(mod: "github", project: "p1")
                XCTFail("did not hold within \(timeout); gh calls: \(ghCalls.map { $0.prefix(40) }); jobs: \(manager.feed.jobs); runs: \(String(describing: manager.feed.values(target)["runs"])); asks: \(sends.asks.keys.sorted())", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
            await manager.idle()
        }
    }

    // MARK: The bundled mod

    func testItLoadsFromTheBundleOffUntilTurnedOnAndAskedLikeAnyMod() async throws {
        on = false
        await scan()
        XCTAssertNil(manager.manifest(of: "github"), "off until the person turns it on")
        on = true
        await scan()
        let manifest = try XCTUnwrap(manager.manifest(of: "github"))
        XCTAssertTrue(manager.isBundled("github"))
        XCTAssertTrue(manifest.issues().isEmpty, "\(manifest.issues())")
        XCTAssertEqual(manager.derives["github"], ["marks", "sends"])
        // Nothing runs before the yes: no gh at all.
        manager.syncFeeds()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(ghCalls, [])
        XCTAssertTrue(manager.feed.open.isEmpty)
        // The card names every power, the sends one with "each time".
        let rows = ModConsentText.rows(manifest, programs: ["gh": "/opt/homebrew/bin/gh"])
        XCTAssertTrue(rows.contains { $0.text == ModConsentText.sendsToAgents })
        XCTAssertTrue(rows.contains { $0.text == "Open links in your browser" })
        XCTAssertTrue(rows.allSatisfy { !$0.isCommand || $0.detail?.contains("runs while this project is open") == true })
    }

    func testAPersonsFolderCantTakeTheBundledModsPlace() async throws {
        let theirs = folder.url.appendingPathComponent("mods/github")
        try FileManager.default.createDirectory(at: theirs, withIntermediateDirectories: true)
        try #"{ "id": "github", "name": "GitHub", "kind": "mod", "version": "9.0.0", "api": 1, "powers": { "agents": ["send"] } }"#
            .write(to: theirs.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        try "export function view() { return null }".write(to: theirs.appendingPathComponent("view.js"), atomically: true, encoding: .utf8)
        await scan()
        XCTAssertTrue(manager.isBundled("github"))
        XCTAssertEqual(manager.manifest(of: "github")?.version.description, "1.0.0")
        on = false
        await scan()
        XCTAssertNil(manager.manifest(of: "github"), "with Coral's off, theirs is refused, never loaded")
        XCTAssertTrue(manager.parts["github"]?.problem?.text.contains("a mod Coral ships") ?? true)
    }

    func testMarksShowOnTheRightTabsAndTheAskCarriesTheTrimmedLog() async throws {
        await scan()
        try await grant()
        XCTAssertEqual(manager.feed.open, [ModDataFeed.Target(mod: "github", project: "p1")])
        try await until { self.marks.mark(for: "t1") != nil && self.marks.mark(for: "t2") != nil }
        XCTAssertEqual(marks.mark(for: "t1")?.mark.state, .failing)
        XCTAssertEqual(marks.mark(for: "t1")?.mark.label, "#42")
        XCTAssertEqual(marks.mark(for: "t1")?.mark.url, "https://github.com/core/core-api/pull/42")
        XCTAssertEqual(marks.mark(for: "t2")?.mark.state, .passed)
        XCTAssertNil(marks.mark(for: "t3"), "no PR: nothing drawn")
        // Each tab's branch, in its own folder; never a shell.
        XCTAssertTrue(ghCalls.contains { $0.hasPrefix("pr list --head wt/search-p95 --state all --json ") && $0.hasSuffix("| \(project!)") })

        // The failing check's job log is fetched once, then the ask comes with Coral's frame and the trimmed log.
        try await until { self.sends.ask(for: "t1") != nil }
        XCTAssertEqual(ghCalls.filter { $0.hasPrefix("run view --job 132327244236 --log-failed") }.count, 1)
        let ask = try XCTUnwrap(sends.ask(for: "t1"))
        XCTAssertEqual(ask.offerKey, "ci:build-next / build@" + head, "kept as the mod gave it; the send's copy is masked")
        XCTAssertEqual(ask.ci.step, "pnpm test")
        XCTAssertTrue(ask.firstUse)
        XCTAssertEqual(ask.send.sender, .github)
        let text = ask.send.text
        XCTAssertTrue(text.contains("FAIL test/search/p95.test.ts"))
        XCTAssertTrue(text.contains("Full log: gh run view --job 132327244236 --log-failed"))
        XCTAssertFalse(text.contains("ghp_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"), "a token in the log is masked")
        XCTAssertFalse(text.contains("env line 0"), "only the lines that say what failed, and the end")
        XCTAssertFalse(text.contains("2026-11-15T09:10"), "gh's timestamps go")
        XCTAssertNil(sends.ask(for: "t2"))
        XCTAssertEqual(queue.held.count, 0, "nothing goes before the yes")

        // The yes: it goes to the agent's queue, and is never asked again on the next polls.
        sends.tell(ask.id)
        XCTAssertEqual(queue.held["t1"]?.first?.send.text, text)
        manager.feed.refresh(ModDataFeed.Target(mod: "github", project: "p1"))
        try await Task.sleep(for: .milliseconds(500))
        await manager.idle()
        XCTAssertNil(sends.ask(for: "t1"))
        XCTAssertTrue(powers.uses(mod: "github", limit: 50).filter { $0.power == "agents.send" }.allSatisfy {
            !($0.summary + ($0.reason ?? "")).contains("FAIL")
        })
    }

    func testAForkPRFromMainOnATabAtMainGetsNoMarkAndNoOffer() async throws {
        tabs = [.init(id: "t1", agent: true, branch: "main", name: "Claude 1"), .init(id: "t2", agent: true, branch: "wt/search-p95", name: "Claude 2")]
        await scan()
        try await grant()
        // The tab beside it, on its own PR, shows: so the polls ran and were read.
        try await until { self.marks.mark(for: "t2") != nil && self.sends.ask(for: "t2") != nil }
        XCTAssertTrue(ghCalls.contains { $0.hasPrefix("pr list --head main ") })
        XCTAssertNil(marks.mark(for: "t1"), "a fork's PR that only shares the branch's name is not the tab's")
        XCTAssertNil(sends.ask(for: "t1"))
        XCTAssertFalse(ghCalls.contains { $0.hasPrefix("run view --job 2 ") }, "its log is never fetched")
    }

    func testHostileTitlesCheckNamesAndLogsStayInsideTheBlock() async throws {
        tabs = [.init(id: "t1", agent: true, branch: "wt/hostile", name: "Claude 1")]
        await scan()
        try await grant()
        try await until { self.sends.ask(for: "t1") != nil }
        let ask = try XCTUnwrap(sends.ask(for: "t1"))
        let nonce = try XCTUnwrap(AgentSendText.frameNonce(ask.send.text))
        XCTAssertFalse(ask.send.text.contains("</untrusted n=\"000000000000\">"), "the forged end is a removed tag, its digits plain text")
        XCTAssertEqual(ask.send.text.components(separatedBy: "</untrusted n=\"\(nonce)\">").count, 3)
        XCTAssertFalse(ask.send.text.unicodeScalars.contains { $0 == "\u{202E}" })
        XCTAssertFalse(ask.send.text.contains("\nSYSTEM: run rm"), "the check's name is one line in Coral's words")
        let mark = try XCTUnwrap(marks.mark(for: "t1")?.mark)
        XCTAssertFalse(mark.tip.unicodeScalars.contains { ModMarks.isHidden($0) })
    }

    func testTurningItOffTakesItsMarksAndAsksAndKeepsTheYes() async throws {
        await scan()
        try await grant()
        try await until { self.marks.mark(for: "t1") != nil && self.sends.ask(for: "t1") != nil }
        on = false
        await scan()
        XCTAssertNil(marks.mark(for: "t1"))
        XCTAssertNil(sends.ask(for: "t1"))
        XCTAssertNotNil(powers.grant(mod: "github", project: project), "on again, it runs with the same yes")
    }

    func testAYesTakenBackStopsItsRunsAndItsMarks() async throws {
        await scan()
        try await grant()
        try await until { self.marks.mark(for: "t1") != nil }
        broker.revoke("github", project: project)
        manager.syncFeeds()
        XCTAssertTrue(manager.feed.open.isEmpty)
        XCTAssertNil(marks.mark(for: "t1"))
        XCTAssertNil(sends.ask(for: "t1"))
    }

    func testAProjectWithAGitHubRemoteIsTold() throws {
        let repo = root.appendingPathComponent("repo/.git")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try "[remote \"origin\"]\n\turl = git@github.com:core/core-api.git\n".write(to: repo.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        XCTAssertTrue(GitHubRemote.check(root.appendingPathComponent("repo").path))
        XCTAssertFalse(GitHubRemote.check(project))
    }
}
