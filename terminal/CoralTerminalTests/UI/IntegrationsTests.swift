import CoralParts
import Darwin
import XCTest
@testable import CoralTerminal

/// I3.5: Settings › Integrations and the sidebar's hint. gh is a stand-in in the test's own folder; the settings are an
/// in-memory database; the switch goes to the test, never to the person's settings or the app's manager.
@MainActor
final class IntegrationsTests: XCTestCase {
    private var root: String!
    private var bin: String!
    private var setup: GitHubSetup!
    private var db: TerminalDatabase!
    private var applied: [Bool] = []
    private var tookBack: [String] = []
    private var asked = 0
    private var on = false

    override func setUp() async throws {
        continueAfterFailure = false
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("Integrations-\(UUID().uuidString)").path
        root = RealPath.of(base) ?? base
        bin = root + "/bin"
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        root = RealPath.of(base)!
        bin = root + "/bin"
        db = try TerminalDatabase.inMemory()
        setup = GitHubSetup()
        setup.settings = { [unowned self] in db }
        setup.apply = { [unowned self] in applied.append($0); on = $0 }
        setup.takeBack = { [unowned self] in tookBack.append($0) }
        setup.askHere = { [unowned self] in asked += 1 }
        BundledMods.enabledOverride = { [unowned self] _ in on }
    }

    override func tearDown() async throws {
        BundledMods.enabledOverride = nil
        try? FileManager.default.removeItem(atPath: root)
    }

    private func gh(_ body: String) throws {
        try ("#!/bin/sh\n" + body + "\n").write(toFile: bin + "/gh", atomically: true, encoding: .utf8)
        chmod(bin + "/gh", 0o755)
    }

    private func githubProject() throws -> String {
        let folder = root + "/core-api"
        try FileManager.default.createDirectory(atPath: folder + "/.git", withIntermediateDirectories: true)
        try "[remote \"origin\"]\n\turl = https://github.com/core/core-api.git\n".write(toFile: folder + "/.git/config", atomically: true, encoding: .utf8)
        return folder
    }

    // MARK: gh

    func testGhSignedInSignedOutAndMissing() throws {
        try gh(#"[ "$1 $2" = "auth status" ] && { echo "github.com"; echo "  ✓ Logged in to github.com account maya-dev (keyring)"; exit 0; }; exit 2"#)
        XCTAssertEqual(GitHubSetup.check(searchPath: [bin], projects: []), .signedIn("maya-dev"))
        try gh(#"echo "You are not logged into any GitHub hosts. To log in, run: gh auth login" >&2; exit 1"#)
        XCTAssertEqual(GitHubSetup.check(searchPath: [bin], projects: []), .signedOut)
        XCTAssertEqual(GitHubSetup.check(searchPath: [root + "/nowhere"], projects: []), .missing)
        // A gh inside a project is never the one used.
        try gh("exit 0")
        XCTAssertEqual(GitHubSetup.check(searchPath: [bin], projects: [root]), .missing)
    }

    func testTheLoginIsReadOnlyWhenItLooksLikeOne() {
        XCTAssertEqual(GitHubSetup.loginName(in: "  ✓ Logged in to github.com as octo-cat (oauth_token)"), "octo-cat")
        XCTAssertNil(GitHubSetup.loginName(in: "  ✓ Logged in to github.com account \u{202E}evil (keyring)"))
        XCTAssertNil(GitHubSetup.loginName(in: "nothing here"))
    }

    // MARK: The hint

    /// Until the folders' remotes were read, off the main actor.
    private func remotesRead(_ folders: [String]) async throws {
        setup.lookAt(all: folders)
        for _ in 0..<300 where !folders.allSatisfy({ setup.remotes[$0] != nil }) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(folders.allSatisfy { setup.remotes[$0] != nil })
    }

    func testTheHintShowsOnlyWhenEverythingHoldsAndOnlyOnce() async throws {
        let project = try githubProject()
        let plain = root + "/plain"
        try FileManager.default.createDirectory(atPath: plain, withIntermediateDirectories: true)
        XCTAssertFalse(setup.showsHint(projectFolder: project), "nothing read yet: nothing shows")
        try await remotesRead([project, plain])
        setup.login = .signedIn("maya-dev")
        XCTAssertTrue(setup.showsHint(projectFolder: project))
        XCTAssertFalse(setup.showsHint(projectFolder: plain), "no GitHub remote")
        XCTAssertFalse(setup.showsHint(projectFolder: nil))
        setup.login = .signedOut
        XCTAssertFalse(setup.showsHint(projectFolder: project), "gh not signed in")
        setup.login = .missing
        XCTAssertFalse(setup.showsHint(projectFolder: project), "gh not installed")
        setup.login = .signedIn(nil)
        on = true
        XCTAssertFalse(setup.showsHint(projectFolder: project), "already on")
        on = false
        setup.answerHint(show: false)
        XCTAssertFalse(setup.showsHint(projectFolder: project), "Not now: never again")
        XCTAssertEqual(applied, [], "Not now turns nothing on")
        // Kept on this Mac: another launch reads it.
        let again = GitHubSetup()
        again.settings = { [unowned self] in db }
        again.login = .signedIn(nil)
        again.lookAt(all: [project])
        XCTAssertTrue(again.hintAnswered)
        XCTAssertFalse(again.showsHint(projectFolder: project))
    }

    func testShowTurnsItOnAndAsksOnlyForTheProjectYoureIn() async throws {
        let project = try githubProject()
        try await remotesRead([project])
        setup.login = .signedIn(nil)
        setup.answerHint(show: true)
        XCTAssertEqual(applied, [true])
        XCTAssertEqual(asked, 1, "the card asks here, once; other projects turn on from their own switch")
        XCTAssertTrue(setup.hintAnswered)
        XCTAssertFalse(setup.showsHint(projectFolder: project))
    }

    func testTurnOffEverywhereTakesBackEachProjectsYesWithNoConfirm() throws {
        for (i, name) in ["core-api", "web-app"].enumerated() {
            try db.save(ProjectRecord(id: name, folder: root + "/" + name, name: name, color: 0, pinned: false, position: i, created: Date()))
        }
        // A grant for a project no longer listed (removed from Coral) is taken back too.
        let broker = PartBroker(store: MemoryPowerStore())
        broker.store.save(ModGrant(mod: "github", project: "/old/removed", version: "1.0.0", powersHash: "x", programs: [:], grantedAt: Date()))
        on = true
        setup.turnOffEverywhere(broker: broker)
        XCTAssertEqual(Set(tookBack), [root + "/core-api", root + "/web-app", "/old/removed"], "one project at a time, so Don't allow is kept")
        XCTAssertEqual(applied, [false])
        XCTAssertFalse(setup.isOn)
    }

    func testSignedInIsReadFromGhsOwnFileWithNoNetwork() throws {
        try gh("exit 9")
        let config = root + "/gh-config"
        try FileManager.default.createDirectory(atPath: config, withIntermediateDirectories: true)
        XCTAssertEqual(GitHubSetup.localCheck(searchPath: [bin], projects: [], config: config), .signedOut)
        try "github.com:\n    oauth_token: gho_secret\n    git_protocol: https\n    user: maya-dev\n".write(toFile: config + "/hosts.yml", atomically: true, encoding: .utf8)
        XCTAssertEqual(GitHubSetup.localCheck(searchPath: [bin], projects: [], config: config), .signedIn("maya-dev"))
        try "ghe.example.com:\n    user: someone\n".write(toFile: config + "/hosts.yml", atomically: true, encoding: .utf8)
        XCTAssertEqual(GitHubSetup.localCheck(searchPath: [bin], projects: [], config: config), .signedOut)
        XCTAssertEqual(GitHubSetup.localCheck(searchPath: [root + "/nowhere"], projects: [], config: config), .missing)
    }

    func testALinkedHostsFileIsFollowedOnceToAFileOfYours() throws {
        try gh("exit 9")
        let config = root + "/gh-linked"
        let dotfiles = root + "/dotfiles"
        try FileManager.default.createDirectory(atPath: config, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: dotfiles, withIntermediateDirectories: true)
        try "github.com:\n    user: maya-dev\n".write(toFile: dotfiles + "/hosts.yml", atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: config + "/hosts.yml", withDestinationPath: dotfiles + "/hosts.yml")
        XCTAssertEqual(GitHubSetup.localCheck(searchPath: [bin], projects: [], config: config), .signedIn("maya-dev"))
        // A link to a link: not followed twice.
        try FileManager.default.createSymbolicLink(atPath: dotfiles + "/hop.yml", withDestinationPath: dotfiles + "/hosts.yml")
        try FileManager.default.removeItem(atPath: config + "/hosts.yml")
        try FileManager.default.createSymbolicLink(atPath: config + "/hosts.yml", withDestinationPath: dotfiles + "/hop.yml")
        XCTAssertEqual(GitHubSetup.localCheck(searchPath: [bin], projects: [], config: config), .signedOut)
        // A link to a fifo never blocks.
        XCTAssertEqual(mkfifo(dotfiles + "/pipe", 0o600), 0)
        try FileManager.default.removeItem(atPath: config + "/hosts.yml")
        try FileManager.default.createSymbolicLink(atPath: config + "/hosts.yml", withDestinationPath: dotfiles + "/pipe")
        XCTAssertEqual(GitHubSetup.localCheck(searchPath: [bin], projects: [], config: config), .signedOut)
    }

    func testARemoteIsGitHubOnlyByItsHost() throws {
        let repo = root + "/r"
        try FileManager.default.createDirectory(atPath: repo + "/.git", withIntermediateDirectories: true)
        func config(_ text: String) throws -> Bool {
            try text.write(toFile: repo + "/.git/config", atomically: true, encoding: .utf8)
            return GitHubRemote.check(repo)
        }
        XCTAssertTrue(try config("[remote \"origin\"]\n\turl = git@github.com:core/api.git\n"))
        XCTAssertTrue(try config("[remote \"up\"]\n\turl = ssh://git@github.com/core/api\n"))
        XCTAssertTrue(try config("[remote \"o\"]\n\turl = https://github.com/core/api.git\n"))
        XCTAssertFalse(try config("[remote \"o\"]\n\turl = https://gitlab.com/github.com/api.git\n"))
        XCTAssertFalse(try config("[branch \"main\"]\n\tdescription = mirror of github.com\n[remote \"o\"]\n\turl = https://example.com/x\n"))
        XCTAssertFalse(try config("[remote \"o\"]\n\turl = https://github.com.evil.example/x\n"))
        // A worktree: its .git file names the gitdir, whose commondir has the config.
        let worktree = root + "/wt"
        try FileManager.default.createDirectory(atPath: worktree, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: repo + "/.git/worktrees/wt", withIntermediateDirectories: true)
        try "../..\n".write(toFile: repo + "/.git/worktrees/wt/commondir", atomically: true, encoding: .utf8)
        try "gitdir: \(repo)/.git/worktrees/wt\n".write(toFile: worktree + "/.git", atomically: true, encoding: .utf8)
        _ = try config("[remote \"origin\"]\n\turl = git@github.com:core/api.git\n")
        XCTAssertTrue(GitHubRemote.check(worktree))
        // A fifo where the config should be never blocks, and isn't read.
        let fifoRepo = root + "/fifo"
        try FileManager.default.createDirectory(atPath: fifoRepo + "/.git", withIntermediateDirectories: true)
        XCTAssertEqual(mkfifo(fifoRepo + "/.git/config", 0o600), 0)
        XCTAssertFalse(GitHubRemote.check(fifoRepo))
    }

    // MARK: This week

    func testThisWeekCountsRunsSendsAndRefusalsWithTheHeldBackOnes() {
        let now = Date()
        let uses = [
            PowerUse(mod: "github", power: "runs", summary: "gh pr list --head wt/a", outcome: .ran, reason: nil, bytes: 10, exitCode: 0, time: now.addingTimeInterval(-60)),
            PowerUse(mod: "github", power: "runs", summary: "gh pr list --head wt/a", outcome: .ran,
                     reason: "on its schedule in core-api, 179 more like it", bytes: 0, exitCode: nil, time: now.addingTimeInterval(-3600)),
            PowerUse(mod: "github", power: "runs", summary: "gh run view --job 1 --log-failed", outcome: .ran, reason: nil, bytes: 9, exitCode: 0, time: now),
            PowerUse(mod: "github", power: "agents.send", summary: "send to an agent", outcome: .sent, reason: nil, bytes: 6100, exitCode: nil, time: now.addingTimeInterval(-30)),
            PowerUse(mod: "github", power: "agents.send", summary: "ask", outcome: .refused, reason: "more than 4 asks", bytes: 0, exitCode: nil, time: now),
            PowerUse(mod: "github", power: "runs", summary: "gh pr list --head wt/a", outcome: .ran, reason: nil, bytes: 10, exitCode: 0, time: now.addingTimeInterval(-8 * 24 * 3600)),
        ]
        let week = GitHubSetup.week(uses, now: now)
        XCTAssertEqual(week.runs, 181)
        XCTAssertEqual(week.sends, 1)
        XCTAssertEqual(week.refused, 1)
        XCTAssertEqual(week.lastRun, now.addingTimeInterval(-60))
    }

    // MARK: Settings

    func testSettingsHasIntegrationsAfterAppearanceAndSearchFindsGitHub() {
        // After Appearance, and after Mods where Parts run (V1.2).
        let pages = SettingsPage.shown.filter { $0 != .mods }
        XCTAssertEqual(pages.firstIndex(of: .integrations), pages.firstIndex(of: .appearance).map { $0 + 1 })
        XCTAssertEqual(SettingsPage.integrations.subtitle, "Coral's own. Off until you turn one on.")
        for query in ["github", "mods github", "integrations", "pr checks", "gh"] {
            XCTAssertTrue(SettingsIndex.matches(query).contains { $0.id == "integrations.github" }, query)
        }
        // Appearance's "Import from GitHub or herdr…" matches too, and pages come in sidebar order.
        XCTAssertTrue(SettingsIndex.pages(matching: "github").contains(.integrations))
    }

    func testTheRowSaysGhsStateInWords() {
        XCTAssertTrue(GitHubLoginWords.words(.signedIn("maya-dev")).contains("signed in as maya-dev"))
        XCTAssertTrue(GitHubLoginWords.words(.signedOut).contains("gh not signed in"))
        XCTAssertTrue(GitHubLoginWords.words(.missing).contains("isn't installed"))
    }
}
