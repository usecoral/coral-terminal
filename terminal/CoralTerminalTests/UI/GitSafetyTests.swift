import CryptoKit
import XCTest
@testable import CoralTerminal

/// Git reads Coral makes on its own run nothing a repository names: not in a submodule, whose own config the parent's
/// overrides don't reach, and not to fetch an object a partial clone lacks. What moved in a submodule still shows.
final class GitSafetyTests: XCTestCase {
    private var root: URL!
    /// `top` has `sub` as a submodule.
    private var top: String { root.path + "/top" }
    private var sub: String { top + "/sub" }
    private var ran: String { root.path + "/ran" }

    override func setUp() async throws {
        let available = await GitChanges.available.value
        try XCTSkipUnless(available, "git needs the developer tools")
        let temp = try XCTUnwrap(RealPath.of(FileManager.default.temporaryDirectory.path))
        let made = URL(fileURLWithPath: temp).appendingPathComponent("coral-git-safety-\(UUID().uuidString)")
        root = made
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: made) }
        let origin = made.path + "/origin"
        try git("init", "-q", "-b", "main", origin)
        try write(origin + "/f.txt", "a\n")
        try write(origin + "/.gitattributes", "*.txt filter=x diff=x\n")
        try commit(origin)
        try git("init", "-q", "-b", "main", top)
        try write(top + "/z.txt", "z\n")
        try git("-C", top, "submodule", "-q", "add", origin, "sub")
        try commit(top)
    }

    // MARK: Helpers

    @discardableResult
    private func git(_ args: String...) throws -> String {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-c", "user.name=T", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false",
                       "-c", "protocol.file.allow=always"] + args
        p.environment = ["HOME": root.path, "GIT_CONFIG_NOSYSTEM": "1", "PATH": "/usr/bin:/bin"]
        (p.standardOutput, p.standardError) = (out, FileHandle.nullDevice)
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw NSError(domain: "git \(args)", code: Int(p.terminationStatus)) }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
    }

    private func write(_ path: String, _ text: String) throws {
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
    }

    private func commit(_ folder: String) throws {
        try git("-C", folder, "add", "-A")
        try git("-C", folder, "commit", "-qm", "c")
    }

    /// The submodule's own config names a filter, and a file of the same size as before makes git run it.
    private func plantFilter() throws {
        try git("-C", sub, "config", "filter.x.clean", "touch '\(ran)'; cat")
        try write(sub + "/f.txt", "b\n")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: sub + "/f.txt")
        try git("-C", top, "status", "--porcelain")
        XCTAssertTrue(FileManager.default.fileExists(atPath: ran), "a plain status runs it, or these tests prove nothing")
        try FileManager.default.removeItem(atPath: ran)
    }

    private func assertNothingRan(_ what: String, line: UInt = #line) {
        XCTAssertFalse(FileManager.default.fileExists(atPath: ran), what, line: line)
        try? FileManager.default.removeItem(atPath: ran)
    }

    private func uncommitted() async throws -> [String: ChangedFile.Status] {
        let read = await GitChanges.read(folder: top, turn: nil, looked: nil)
        let files = try XCTUnwrap(read?.sets[.uncommitted]).files
        return Dictionary(files.map { ($0.path, $0.status) }, uniquingKeysWith: { a, _ in a })
    }

    private var worktree: Worktree { Worktree(repo: top, path: top, branch: "main") }

    // MARK: A submodule's own config

    func testChangesAndUndoRunNothingInASubmodule() async throws {
        let start = await GitChanges.snapshot(folder: top)
        try plantFilter()
        try write(top + "/z.txt", "changed\n")
        let seen = try await uncommitted()
        XCTAssertEqual(seen, ["z.txt": .modified], "what is edited inside a submodule isn't read")
        assertNothingRan("changes")
        let undone = await TurnCheckpoints.restore(folder: top, to: try XCTUnwrap(start).tree, tab: "t", since: Date())
        XCTAssertEqual(undone?.restored, ["z.txt"])
        assertNothingRan("undo")
        XCTAssertEqual(try String(contentsOfFile: sub + "/f.txt", encoding: .utf8), "b\n")
    }

    /// The parent's config can ask for a submodule's own diff, which git makes inside it.
    func testADiffOfAMovedSubmoduleRunsNothingInIt() async throws {
        try write(sub + "/f.txt", "two\n")
        try commit(sub)
        try git("-C", top, "config", "diff.submodule", "diff")
        try git("-C", sub, "config", "diff.x.textconv", "touch '\(ran)'; cat")
        try git("-C", top, "diff", "HEAD")
        XCTAssertTrue(FileManager.default.fileExists(atPath: ran))
        try FileManager.default.removeItem(atPath: ran)
        let read = await GitChanges.read(folder: top, turn: nil, looked: nil)
        let file = try XCTUnwrap(read?.sets[.uncommitted]?.files.first)
        XCTAssertEqual(file.path, "sub")
        XCTAssertEqual([file.added, file.removed], [1, 1])
        XCTAssertFalse(file.segments.isEmpty, "the two commits show")
        assertNothingRan("diff")
    }

    func testCountingAWorktreeRunsNothingInASubmodule() async throws {
        let clean = await Worktrees.uncommittedCount(worktree)
        XCTAssertNil(clean, "files in a submodule can't be vouched for")
        try plantFilter()
        let count = await Worktrees.uncommittedCount(worktree)
        XCTAssertNil(count)
        assertNothingRan("count")
    }

    /// Coral's worktrees leave submodules empty: there is nothing in them to lose.
    func testAWorktreeWithAnEmptySubmoduleIsCounted() async throws {
        let path = root.path + "/tree"
        try git("-C", top, "worktree", "add", "-q", "-b", "wt/x", path)
        let made = Worktree(repo: top, path: path, branch: "wt/x")
        let none = await Worktrees.uncommittedCount(made)
        XCTAssertEqual(none, 0)
        try write(path + "/sub/mine", "x")
        let count = await Worktrees.uncommittedCount(made)
        XCTAssertNotEqual(count, 0, "a file in the empty submodule's folder")
    }

    /// A mod's quiet `status` and `diff`, as the broker hands them to git.
    func testAModsQuietReadsRunNothingInASubmodule() async throws {
        try plantFilter()
        for words in [["status", "--short"], ["diff"], ["diff", "HEAD"], ["diff", "--stat"]] {
            let hardened = CommandRisk.hardened(["git"] + words)
            let run = await ConnectionsReader.runCLI(Worktrees.git, ["-C", top] + hardened.dropFirst(), .seconds(10),
                                                     environment: CommandRisk.quietGitEnvironment, cap: 1 << 20)
            XCTAssertEqual(run?.status, 0)
            assertNothingRan(words.joined(separator: " "))
        }
    }

    /// Names that read as a pattern or an option, hold a line break, or that git's own path handling would respell (the
    /// first: git reads its folder as another, new one, so only what ran counts for it).
    func testASubmodulesNameIsTakenLiterally() async throws {
        let respelled = "e\u{301}t\u{e9}", names = [respelled, ":(glob)*", "-u", "a b\nc", "deep/er"]
        for name in names {
            try git("clone", "-q", root.path + "/origin", top + "/" + name)
            let sha = try git("-C", top + "/" + name, "rev-parse", "HEAD")
            try git("-C", top, "-c", "core.precomposeunicode=false", "update-index", "--add", "--cacheinfo", "160000,\(sha),\(name)")
        }
        try git("-C", top, "commit", "-qm", "more")
        for name in names {
            try git("-C", top + "/" + name, "config", "filter.x.clean", "touch '\(ran)'; cat")
            try write(top + "/" + name + "/f.txt", "b\n")
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)],
                                                  ofItemAtPath: top + "/" + name + "/f.txt")
        }
        var seen = try await uncommitted()
        seen[respelled] = nil
        XCTAssertEqual(seen, [:])
        assertNothingRan("odd names")
        for name in names {
            try git("-C", top + "/" + name, "config", "--unset", "filter.x.clean")
            try commit(top + "/" + name)
        }
        var moved = try await uncommitted()
        moved[respelled] = nil
        XCTAssertEqual(moved.count, names.count - 1, "\(moved)")
        XCTAssertTrue(moved.values.allSatisfy { $0 == .modified }, "\(moved)")
    }

    /// Both sides of a merge moved it: the read shows the commit that is there.
    func testASubmoduleInConflictStillReads() async throws {
        let base = try git("-C", sub, "rev-parse", "HEAD")
        for (branch, text) in [("one", "1\n"), ("two", "2\n")] {
            try git("-C", top, "checkout", "-q", "-b", branch, "main")
            try git("-C", sub, "checkout", "-q", "--detach", base)
            try write(sub + "/f.txt", text)
            try commit(sub)
            try commit(top)
        }
        XCTAssertThrowsError(try git("-C", top, "merge", "-q", "one"))
        XCTAssertTrue(try git("-C", top, "ls-files", "-u").contains("160000"))
        try plantFilter()
        let seen = try await uncommitted()
        XCTAssertEqual(seen, [:], "the submodule stands at this branch's commit")
        assertNothingRan("a conflict")
    }

    /// A submodule whose HEAD never opens stops the look for all of them, soon; the rest still reads.
    func testASubmoduleThatNeverOpensDoesNotHoldTheRead() async throws {
        for name in ["a", "b", "c"] {
            try git("clone", "-q", root.path + "/origin", top + "/" + name)
            let sha = try git("-C", top + "/" + name, "rev-parse", "HEAD")
            try git("-C", top, "update-index", "--add", "--cacheinfo", "160000,\(sha),\(name)")
        }
        try git("-C", top, "commit", "-qm", "more")
        for name in ["a", "b", "c"] {
            let head = top + "/" + name + "/.git/HEAD"
            try FileManager.default.removeItem(atPath: head)
            XCTAssertEqual(mkfifo(head, 0o600), 0)
        }
        try write(top + "/z.txt", "changed\n")
        let started = Date()
        let seen = try await uncommitted()
        XCTAssertEqual(seen, ["z.txt": .modified])
        XCTAssertLessThan(Date().timeIntervalSince(started), 15)
    }

    // MARK: Nothing hides work

    /// A repository with no submodule and a worktree of it, one more for each `name`.
    private func plainWorktree(_ name: String) throws -> Worktree {
        let repo = root.path + "/plain-" + name, path = root.path + "/tree-" + name
        try git("init", "-q", "-b", "main", repo)
        for folder in ["in", "out"] {
            try FileManager.default.createDirectory(atPath: repo + "/" + folder, withIntermediateDirectories: true)
            try write(repo + "/" + folder + "/f.txt", "a\n")
        }
        try commit(repo)
        try git("-C", repo, "worktree", "add", "-q", "-b", "wt/x", path)
        return Worktree(repo: repo, path: path, branch: "wt/x")
    }

    /// What decides whether a worktree may go: a count, or nil when it can't tell, for one that holds something.
    private func assertHeld(_ held: Bool, _ tree: Worktree, _ what: String, line: UInt = #line) async throws {
        let count = await Worktrees.uncommittedCount(tree)
        XCTAssertEqual(count != 0, held, what, line: line)
    }

    func testAnEditOutsideASparseCheckoutIsSeen() async throws {
        for (name, options) in [("cone", ["--cone", "in"]), ("patterns", ["--no-cone", "/in/"]), ("index", ["--cone", "--sparse-index", "in"])] {
            let tree = try plainWorktree(name)
            // Kept in the worktree's own config (`extensions.worktreeConfig`).
            for word in [["sparse-checkout", "set"] + options] {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
                p.arguments = ["-C", tree.path] + word
                p.environment = ["HOME": root.path, "GIT_CONFIG_NOSYSTEM": "1", "PATH": "/usr/bin:/bin"]
                p.standardError = FileHandle.nullDevice
                try p.run()
                p.waitUntilExit()
                XCTAssertEqual(p.terminationStatus, 0)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: tree.path + "/out/f.txt"))
            try await assertHeld(false, tree, name + ", clean")
            try FileManager.default.createDirectory(atPath: tree.path + "/out", withIntermediateDirectories: true)
            try write(tree.path + "/out/f.txt", "mine\n")
            try await assertHeld(true, tree, name)
        }
    }

    func testAMarkedFileThatWasEditedIsSeen() async throws {
        for mark in ["--skip-worktree", "--assume-unchanged"] {
            let tree = try plainWorktree(mark)
            try git("-C", tree.path, "update-index", mark, "in/f.txt")
            try write(tree.path + "/in/f.txt", "mine\n")
            try await assertHeld(true, tree, mark)
        }
    }

    /// The repository's settings and lists can keep a change out of `git status`; not out of what decides a removal.
    func testNoSettingOfTheReposHidesWork() async throws {
        func tree(_ name: String, _ change: (Worktree) throws -> Void) async throws {
            let tree = try plainWorktree(name)
            try await assertHeld(false, tree, name + ", clean")
            try change(tree)
            try await assertHeld(true, tree, name)
        }
        try await tree("fileMode") {
            try git("-C", $0.path, "config", "core.fileMode", "false")
            XCTAssertEqual(chmod($0.path + "/in/f.txt", 0o755), 0)
        }
        try await tree("excludesFile") {
            try write($0.repo + "/.git/hide", "new.txt\n")
            try git("-C", $0.path, "config", "core.excludesFile", $0.repo + "/.git/hide")
            try write($0.path + "/new.txt", "mine\n")
        }
        try await tree("exclude") {
            try FileManager.default.createDirectory(atPath: $0.repo + "/.git/info", withIntermediateDirectories: true)
            try write($0.repo + "/.git/info/exclude", "new.txt\n")
            try write($0.path + "/new.txt", "mine\n")
        }
        try await tree("showUntrackedFiles") {
            try git("-C", $0.path, "config", "status.showUntrackedFiles", "no")
            try write($0.path + "/new.txt", "mine\n")
        }
        try await tree("attributes") {
            try FileManager.default.createDirectory(atPath: $0.repo + "/.git/info", withIntermediateDirectories: true)
            try write($0.repo + "/.git/info/attributes", "*.txt text eol=lf\n")
            try write($0.path + "/in/f.txt", "a\r\n")
        }
        try await tree("autocrlf") {
            try git("-C", $0.path, "config", "core.autocrlf", "input")
            try write($0.path + "/in/f.txt", "a\r\n")
        }
        try await tree("stat") {
            // The same size and time as before, within the same second.
            let file = $0.path + "/in/f.txt"
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: file)
            try git("-C", $0.path, "update-index", "--refresh")
            for (key, value) in [("core.trustctime", "false"), ("core.checkStat", "minimal")] {
                try git("-C", $0.path, "config", key, value)
            }
            var was = stat()
            XCTAssertEqual(stat(file, &was), 0)
            let handle = try XCTUnwrap(FileHandle(forWritingAtPath: file))
            try handle.write(contentsOf: Data("b\n".utf8))
            try handle.close()
            XCTAssertEqual(utimensat(AT_FDCWD, file, [was.st_atimespec, was.st_mtimespec], 0), 0)
        }
        try await tree("untrackedCache") {
            try git("-C", $0.path, "config", "core.untrackedCache", "true")
            try git("-C", $0.path, "status")
            try write($0.path + "/new.txt", "mine\n")
        }
        try await tree("splitIndex") {
            try git("-C", $0.path, "update-index", "--split-index")
            try write($0.path + "/in/f.txt", "mine\n")
        }
    }

    /// What git-lfs commits for a file: its hash and its size.
    private func pointer(_ text: String) -> String {
        let hash = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        return "version https://git-lfs.github.com/spec/v1\noid sha256:\(hash)\nsize \(text.utf8.count)\n"
    }

    /// Files as git-lfs checks them out are no change, with its filter set in the repository's config or only in the
    /// person's; the filter never runs. Anything else in one is a change.
    func testAnUntouchedLFSFileIsNoChange() async throws {
        for isLocal in [false, true] {
            let tree = try plainWorktree("lfs-\(isLocal)")
            let big = String(repeating: "asset ", count: 20_000)
            try write(tree.path + "/.gitattributes", "*.bin filter=lfs diff=lfs merge=lfs -text\n")
            try write(tree.path + "/in/a.bin", pointer(big))
            try commit(tree.path)
            if isLocal { try git("-C", tree.repo, "config", "filter.lfs.clean", "touch '\(ran)'; cat") }
            try write(tree.path + "/in/a.bin", big)
            try await assertHeld(false, tree, "as checked out")
            try write(tree.path + "/in/a.bin", big + "x")
            try await assertHeld(true, tree, "edited")
            try write(tree.path + "/in/a.bin", big)
            XCTAssertEqual(chmod(tree.path + "/in/a.bin", 0o755), 0)
            try await assertHeld(true, tree, "made executable")
            XCTAssertEqual(chmod(tree.path + "/in/a.bin", 0o644), 0)
                assertNothingRan("the LFS filter")
        }
    }

    func testAFileWithTheReposLineEndingsIsNoChange() async throws {
        let tree = try plainWorktree("crlf")
        try write(tree.path + "/in/f.txt", "one\ntwo\n")
        try commit(tree.path)
        try git("-C", tree.repo, "config", "core.autocrlf", "true")
        for file in ["in", "out"] { try FileManager.default.removeItem(atPath: tree.path + "/\(file)/f.txt") }
        try git("-C", tree.path, "checkout", "--", ".")
        XCTAssertEqual(try String(contentsOfFile: tree.path + "/in/f.txt", encoding: .utf8), "one\r\ntwo\r\n")
        try await assertHeld(false, tree, "as checked out")
        for (what, text) in [("edited", "one\r\n2\r\n"), ("mixed", "one\r\ntwo\n"), ("a lone CR", "one\r\r\ntwo\r\n")] {
            try write(tree.path + "/in/f.txt", text)
            try await assertHeld(true, tree, what)
        }
    }

    /// Its files are the outer repository's too, so `status` says nothing, and its history would go with the worktree.
    func testARepoInsideATrackedFolderIsHeld() async throws {
        let tree = try plainWorktree("inner")
        try git("init", "-q", tree.path + "/in")
        try commit(tree.path + "/in")
        try await assertHeld(true, tree, "a repo inside")
    }

    func testAFolderThatCantBeReadIsHeld() async throws {
        let tree = try plainWorktree("closed")
        let folder = tree.path + "/shut"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try write(folder + "/mine", "x")
        XCTAssertEqual(chmod(folder, 0), 0)
        defer { chmod(folder, 0o700) }
        try await assertHeld(true, tree, "a closed folder")
    }

    // MARK: A partial clone

    /// HEAD's commit missing in a repository that says it can be fetched, through a program its config names.
    func testReadsFetchNothing() async throws {
        let lazy = root.path + "/lazy"
        try git("init", "-q", "-b", "main", lazy)
        try write(lazy + "/a.txt", "1\n")
        try commit(lazy)
        try git("-C", lazy, "tag", "v1")
        let head = try git("-C", lazy, "rev-parse", "HEAD")
        for (key, value) in [("core.repositoryformatversion", "1"), ("extensions.partialClone", "origin"),
                             ("remote.origin.url", root.path + "/origin"), ("remote.origin.promisor", "true"),
                             ("protocol.file.allow", "always"),
                             ("remote.origin.uploadpack", "touch '\(ran)'; git-upload-pack")] {
            try git("-C", lazy, "config", key, value)
        }
        try FileManager.default.removeItem(atPath: "\(lazy)/.git/objects/\(head.prefix(2))/\(head.dropFirst(2))")
        XCTAssertThrowsError(try git("-C", lazy, "log", "-1"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: ran), "a plain log fetches, or this proves nothing")
        try FileManager.default.removeItem(atPath: ran)

        _ = await GitChanges.read(folder: lazy, turn: nil, looked: nil)
        assertNothingRan("changes")
        _ = await GitChanges.snapshot(folder: lazy)
        assertNothingRan("snapshot")
        _ = await TurnCheckpoints.pin(tree: head, root: lazy, tab: "t")
        assertNothingRan("pin")
        _ = await TurnCheckpoints.restore(folder: lazy, to: head, tab: "t", since: Date())
        assertNothingRan("restore")
        for blank in ["branch", "tag", "test"] {
            _ = await PromptPicks.picks(for: blank, folder: lazy, branch: "", changed: [])
            assertNothingRan("picks for \(blank)")
        }
        _ = await ChangeDisk.live(folder: lazy).isCommitted(lazy + "/a.txt", lazy)
        assertNothingRan("a held change")
        _ = await EnvWrites.gitState(lazy + "/.env")
        assertNothingRan("a .env")
        let tree = Worktree(repo: lazy, path: lazy, branch: "main")
        _ = await Worktrees.uncommittedCount(tree)
        assertNothingRan("count")
        _ = TabHeads.read(lazy)
        assertNothingRan("heads")
        // Git before 2.44 doesn't know GIT_NO_LAZY_FETCH: the options must do it alone.
        _ = await ConnectionsReader.runCLI(Worktrees.git, Worktrees.readArguments(["-C", lazy, "log", "-1"]), .seconds(10))
        assertNothingRan("the options alone")
    }
}
