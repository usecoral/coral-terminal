import AppKit
import CoralParts
import SwiftUI
import XCTest
@testable import CoralTerminal

/// P8.2 step 3 (docs/36 §17.3): the push on the person's yes. `gh` is a stand-in that answers as
/// GitHub would and keeps what it was asked; `git` is the real one, pushing to a bare repo in a temp folder.
@MainActor
final class SharePushTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!
    private var drafts: [ShareDraft.Draft] = []
    private let git = "/usr/bin/git"

    /// What the stand-in `gh` was asked, in order, and what `git` was asked.
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        func add(_ call: String) { lock.withLock { list.append(call) } }
        var all: [String] { lock.withLock { list } }
    }

    override func setUp() async throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: git), "no git")
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SharePush-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        folder = ConfigFolder(url: root.appendingPathComponent("Config", isDirectory: true), mirrorsToDatabase: false)
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        drafts.forEach { $0.staged.discard() }
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    // MARK: Fixtures

    private func write(_ path: String, _ text: String, in base: URL? = nil) throws {
        let url = (base ?? folder.url).appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func draft() throws -> ShareDraft.Draft {
        try write("mods/quiet/mod.json", #"{ "id": "quiet", "name": "Quiet", "kind": "mod", "version": "1.0.0", "api": 1 }"#)
        try write("mods/quiet/view.js", PartGuide.exampleView)
        try write("mods/quiet/RECIPE.md", "# Quiet\n\nA plain view of the open tabs.\n")
        var draft = try XCTUnwrap(ShareDraft.prepare(.mod("quiet"), from: folder))
        drafts.append(draft)
        ShareDraft.scan(&draft)
        XCTAssertEqual(draft.findings, [])
        return draft
    }

    @discardableResult
    private func shell(_ arguments: [String], in dir: URL? = nil) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: git)
        process.arguments = ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "init.defaultBranch=main"] + arguments
        process.currentDirectoryURL = dir ?? root
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()
        try process.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, arguments.joined(separator: " "))
        return text
    }

    /// A bare repo for `mira/coral-quiet`, empty or holding `files` on main.
    private func remote(_ files: [String: String] = [:]) throws -> URL {
        let bare = root.appendingPathComponent("remote.git")
        try shell(["init", "-q", "--bare", "-b", "main", bare.path])
        guard !files.isEmpty else { return bare }
        let seed = root.appendingPathComponent("seed")
        try FileManager.default.createDirectory(at: seed, withIntermediateDirectories: true)
        try shell(["init", "-q", "-b", "main"], in: seed)
        for (path, text) in files { try write(path, text, in: seed) }
        try shell(["add", "-A"], in: seed)
        try shell(["commit", "-q", "-m", "seed"], in: seed)
        try shell(["push", "-q", bare.path, "HEAD:refs/heads/main"], in: seed)
        return bare
    }

    /// The tools, with a stand-in gh that answers `answers` by its first two words and records every call.
    private func tools(_ calls: Calls, remote: URL, answers: [String: SharePush.Ran] = [:]) -> SharePush.Tools {
        let git = git
        let real = SharePush.process(environment: SharePush.gitEnvironment(["PATH": "/usr/bin:/bin", "HOME": root.path]))
        let run: SharePush.Run = { program, arguments, folder in
            if program == git {
                calls.add("git " + arguments.filter { !$0.hasPrefix("core.") && !$0.hasPrefix("commit.") && $0 != "-c" }.prefix(1).joined())
                return await real(program, arguments, folder)
            }
            calls.add("gh " + arguments.joined(separator: " "))
            let key = arguments.prefix(2).joined(separator: " ")
            return answers[key] ?? SharePush.Ran(code: 0, out: "", err: "")
        }
        return SharePush.Tools(gh: "/stand-in/gh", git: git, run: run, remote: { _ in remote.path })
    }

    private let who = SharePush.Who(login: "mira", id: 42)

    // MARK: Tests

    func testWhoIsTheSignedInLoginAndItsPrivateAddress() async throws {
        let calls = Calls()
        let bare = try remote()
        var tools = tools(calls, remote: bare, answers: ["api user": .init(code: 0, out: "mira 42\n", err: "")])
        let found = try await SharePush.who(tools)
        XCTAssertEqual(found, who)
        XCTAssertEqual(found.email, "42+mira@users.noreply.github.com")
        for out in ["", "mira\n", "-x 4\n", "a b c\n"] {
            tools = self.tools(calls, remote: bare, answers: ["api user": .init(code: 0, out: out, err: "")])
            do throws(SharePush.Failure) { _ = try await SharePush.who(tools); XCTFail(out) } catch { XCTAssertEqual(error, .notSignedIn) }
        }
        tools = self.tools(calls, remote: bare, answers: ["api user": .init(code: 1, out: "", err: "gh auth login")])
        do throws(SharePush.Failure) { _ = try await SharePush.who(tools); XCTFail() } catch { XCTAssertEqual(error, .notSignedIn) }
    }

    func testARepoOfThatNameIsUpdatedOnlyWhenItIsACoralShare() async throws {
        let bare = try remote()
        func place(_ ran: SharePush.Ran) async throws(SharePush.Failure) -> SharePush.Place {
            try await SharePush.place(of: "mira/coral-quiet", topic: "coral-mod", tools(Calls(), remote: bare, answers: ["api repos/mira/coral-quiet": ran]))
        }
        let new = try await place(.init(code: 1, out: "", err: "gh: Not Found (HTTP 404)"))
        XCTAssertEqual(new, .new)
        let share = try await place(.init(code: 0, out: "cli,coral-mod main\n", err: ""))
        XCTAssertEqual(share, .share(branch: "main"))
        do throws(SharePush.Failure) { _ = try await place(.init(code: 0, out: " main\n", err: "")); XCTFail() } catch {
            XCTAssertEqual(error, .notAShare("mira/coral-quiet"))
        }
        // A theme's share is never a mod's of the same name.
        do throws(SharePush.Failure) { _ = try await place(.init(code: 0, out: "coral-theme main\n", err: "")); XCTFail() } catch {
            XCTAssertEqual(error, .notAShare("mira/coral-quiet"))
        }
        do throws(SharePush.Failure) { _ = try await place(.init(code: 0, out: "coral-mod --upload-pack=x\n", err: "")); XCTFail() } catch {
            XCTAssertTrue(error.words.contains("branch"), error.words)
        }
        do throws(SharePush.Failure) { _ = try await place(.init(code: 1, out: "", err: "timeout")); XCTFail() } catch {
            XCTAssertTrue(error.words.contains("didn't answer"), error.words)
        }
    }

    func testANewShareMakesARepoTagsItFirstAndPushesOnlyTheCheckedCopy() async throws {
        let draft = try draft()
        let bare = try remote()
        let calls = Calls()
        let url = try await SharePush.push(draft, as: "mira/coral-quiet", place: .new, who: who,
                                           description: "A plain view of the open tabs.", tools(calls, remote: bare))
        XCTAssertEqual(url, "https://github.com/mira/coral-quiet")
        let said = calls.all
        let made = try XCTUnwrap(said.firstIndex(of: "gh repo create mira/coral-quiet --public --description A plain view of the open tabs."))
        let tagged = try XCTUnwrap(said.firstIndex(of: "gh repo edit mira/coral-quiet --add-topic coral-mod"))
        let pushed = try XCTUnwrap(said.lastIndex { $0.hasPrefix("git ") && $0.contains("credential") })
        XCTAssertLessThan(made, tagged)
        XCTAssertLessThan(tagged, pushed)
        XCTAssertEqual(said.filter { $0.contains("--add-topic") }.count, 1)

        let files = try shell(["--git-dir", bare.path, "ls-tree", "-r", "--name-only", "main"])
        XCTAssertEqual(files.split(separator: "\n").map(String.init), draft.files)
        let author = try shell(["--git-dir", bare.path, "log", "-1", "--format=%an <%ae> %cn <%ce> %ai", "main"])
        XCTAssertTrue(author.hasPrefix("mira <42+mira@users.noreply.github.com> mira <42+mira@users.noreply.github.com> "), author)
        XCTAssertTrue(author.hasSuffix(" +0000\n"), author)
    }

    func testThePersonsOwnGitConfigNeverReachesTheCommit() async throws {
        // An author address and an excludes file in their own config: neither is read.
        try "[author]\n\temail = real@example.com\n[core]\n\texcludesFile = \(root.path)/ignore\n".write(
            to: root.appendingPathComponent(".gitconfig"), atomically: true, encoding: .utf8)
        try "*.js\n".write(to: root.appendingPathComponent("ignore"), atomically: true, encoding: .utf8)
        let draft = try draft()
        let bare = try remote()
        _ = try await SharePush.push(draft, as: "mira/coral-quiet", place: .new, who: who, description: nil, tools(Calls(), remote: bare))
        XCTAssertEqual(try shell(["--git-dir", bare.path, "log", "-1", "--format=%ae", "main"]), "42+mira@users.noreply.github.com\n")
        XCTAssertTrue(try shell(["--git-dir", bare.path, "ls-tree", "-r", "--name-only", "main"]).contains("mods/quiet/view.js"))
    }

    func testAShareWhoseFirstPushNeverLandedStartsAfresh() async throws {
        let draft = try draft()
        let bare = try remote()
        _ = try await SharePush.push(draft, as: "mira/coral-quiet", place: .share(branch: "main"), who: who, description: nil,
                                     tools(Calls(), remote: bare))
        XCTAssertEqual(try shell(["--git-dir", bare.path, "ls-tree", "-r", "--name-only", "main"]).split(separator: "\n").map(String.init), draft.files)
    }

    func testARepoWhoseAttributesWouldChangeTheFilesIsLeftAlone() async throws {
        let draft = try draft()
        let bare = try remote(["README.md": "Mine.", ".gitattributes": "*.js eol=crlf\n"])
        do throws(SharePush.Failure) {
            _ = try await SharePush.push(draft, as: "mira/coral-quiet", place: .share(branch: "main"), who: who, description: nil,
                                         tools(Calls(), remote: bare))
            XCTFail("pushed")
        } catch {
            XCTAssertTrue(error.words.contains(".gitattributes"), error.words)
        }
        XCTAssertEqual(try shell(["--git-dir", bare.path, "rev-list", "--count", "main"]), "1\n")
    }

    func testShareArmsOnlyOnceItCanBePressedAndAgainAfterAKey() {
        let ask = ShareAsk(thing: .mod("quiet"), name: "Quiet")
        ask.shown = true
        ask.rearm()
        XCTAssertNil(ask.armedAt, "nothing to arm while checking")
        ask.phase = .checked(ShareSummary(checkPassed: true))
        ask.rearm()
        XCTAssertNil(ask.armedAt, "no repo yet")
        ask.repo = "mira/coral-quiet"
        ask.rearm()
        XCTAssertNotNil(ask.armedAt)
        XCTAssertFalse(ask.canShare, "not before the wait")
        ask.armedAt = Date().addingTimeInterval(-5)
        XCTAssertTrue(ask.canShare)
        ask.rearm()
        XCTAssertFalse(ask.canShare, "a key starts the wait again")
    }

    func testAnUpdateReplacesOnlyTheSharesPathsAndKeepsTheRest() async throws {
        let draft = try draft()
        let bare = try remote(["README.md": "Mine.", "LICENSE": "MIT", "mods/old/view.js": "old", "RECIPE.md": "old"])
        let url = try await SharePush.push(draft, as: "mira/coral-quiet", place: .share(branch: "main"), who: who,
                                           description: nil, tools(Calls(), remote: bare))
        XCTAssertEqual(url, "https://github.com/mira/coral-quiet")
        let files = try shell(["--git-dir", bare.path, "ls-tree", "-r", "--name-only", "main"]).split(separator: "\n").map(String.init)
        XCTAssertEqual(files, ["LICENSE", "README.md"] + draft.files.filter { $0 != "LICENSE" }.sorted())
        XCTAssertFalse(files.contains("mods/old/view.js"))
        XCTAssertEqual(try shell(["--git-dir", bare.path, "rev-list", "--count", "main"]), "2\n")

        // The same again: nothing new is pushed.
        _ = try await SharePush.push(draft, as: "mira/coral-quiet", place: .share(branch: "main"), who: who,
                                     description: nil, tools(Calls(), remote: bare))
        XCTAssertEqual(try shell(["--git-dir", bare.path, "rev-list", "--count", "main"]), "2\n")
    }

    func testAFileChangedAfterTheCheckStopsThePushBeforeAnythingIsMade() async throws {
        let draft = try draft()
        let bare = try remote()
        let token = "ghp_" + "Zx81Qm4vT7cR2pLk9WnB5yHs3dFj6Ag03f9a"
        try "// \(token)".write(to: draft.url.appendingPathComponent("mods/quiet/view.js"), atomically: true, encoding: .utf8)
        let calls = Calls()
        do throws(SharePush.Failure) {
            _ = try await SharePush.push(draft, as: "mira/coral-quiet", place: .new, who: who, description: nil, tools(calls, remote: bare))
            XCTFail("pushed")
        } catch {
            XCTAssertTrue(error.words.contains("changed after Coral checked"), error.words)
        }
        XCTAssertEqual(calls.all, [])
        // The same names, other bytes that look like no key: still refused.
        var fresh = try XCTUnwrap(ShareDraft.prepare(.mod("quiet"), from: folder))
        drafts.append(fresh)
        ShareDraft.scan(&fresh)
        try "export const x = 2;".write(to: fresh.url.appendingPathComponent("mods/quiet/view.js"), atomically: true, encoding: .utf8)
        do throws(SharePush.Failure) {
            _ = try await SharePush.push(fresh, as: "mira/coral-quiet", place: .new, who: who, description: nil, tools(calls, remote: bare))
            XCTFail("pushed")
        } catch {
            XCTAssertTrue(error.words.contains("changed after Coral checked"), error.words)
        }
        XCTAssertEqual(calls.all, [])
        try "x".write(to: draft.url.appendingPathComponent("mods/quiet/extra.js"), atomically: true, encoding: .utf8)
        do throws(SharePush.Failure) {
            _ = try await SharePush.push(draft, as: "mira/coral-quiet", place: .new, who: who, description: nil, tools(calls, remote: bare))
            XCTFail("pushed")
        } catch {
            XCTAssertTrue(error.words.contains("changed after Coral checked"), error.words)
        }
        XCTAssertEqual(calls.all, [])
    }

    func testTheGallerysLineIsTheRecipesFirstPlainLine() {
        XCTAssertEqual(SharePush.description(recipe: Data("# Quiet\n\n  A plain view.  \nMore.".utf8)), "A plain view.")
        XCTAssertNil(SharePush.description(recipe: Data("# Only a heading\n".utf8)))
        XCTAssertNil(SharePush.description(recipe: nil))
    }

    func testTheSheetSaysWhatGoesPublicInD16sOrder() {
        let pieces = ShareSummary.pieces(files: ["RECIPE.md", "mods/pr-board/mod.json", "mods/pr-board/view.js", "mods/pr-board/sample/a.json",
                                                 "preview.png", "themes/dusk.json"], previewDrawn: true, picture: nil)
        XCTAssertEqual(pieces.map(\.text), ["preview.png", "RECIPE.md", "mods/pr-board/", "themes/dusk.json"])
        XCTAssertEqual(pieces.map(\.detail), ["drawn by Coral", "your agent's brief", "3 files", ""])
    }

    func testAskToFixSaysWhereWithoutTheKey() {
        let ask = ShareAsk(thing: .mod("quiet"), name: "Quiet")
        ask.phase = .checked(ShareSummary(secrets: [ShareDraft.Secret(path: "mods/quiet/view.js", line: 3, kind: "GitHub token", shown: "ghp_•••3f9a")],
                                          fixes: ["preview.png: is 200×120"], checkPassed: true))
        XCTAssertEqual(ask.fixRequest, """
        Coral can't share this yet. Fix these, then I'll share it again:
        mods/quiet/view.js:3: a GitHub token (ghp_•••3f9a): take it out
        - preview.png: is 200×120
        """)
        XCTAssertFalse(ask.canShare)
    }
}

/// The share sheet drawn offscreen in both looks, for a look beside Figma D16.1 (no window shown, no app launched).
/// Written only when `CORAL_SHARE_SHOTS` names a folder.
@MainActor
final class ShareSheetShots: XCTestCase {
    func testDrawTheSheets() async throws {
        guard let out = ProcessInfo.processInfo.environment["CORAL_SHARE_SHOTS"], out.hasPrefix("/") else {
            throw XCTSkip("set CORAL_SHARE_SHOTS to a folder to draw the sheets")
        }
        for kind in ["ready", "blocked", "noGh", "checking", "shared", "asked"] {
            for dark in [false, true] {
                // "asked": an agent outside Coral asked (Figma D16.5), who on top.
                let ask = try XCTUnwrap(ShareSample.ask(kind == "asked" ? "ready" : kind))
                if kind == "asked" { ask.asker = "Claude Code in Ghostty" }
                let view = ShareSheet(ask: ask).padding(30).background(Theme.canvas).environment(\.colorScheme, dark ? .dark : .light)
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 540, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let hosting = NSHostingView(rootView: view)
                hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
                window.contentView = hosting
                hosting.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(200))
                hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
                hosting.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
                hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: out).appendingPathComponent("\(kind)-\(dark ? "dark" : "light").png"))
                window.contentView = nil
            }
        }
    }
}
