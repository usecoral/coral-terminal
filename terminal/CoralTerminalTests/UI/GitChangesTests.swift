import XCTest
@testable import CoralTerminal

/// R.3: real changes read with git in a throwaway repository: every scope, counts that match `git diff`, a turn's
/// start that holds across the agent's commits, folds, nothing the repository names ever run, and the session keeping
/// your place when a read comes back.
final class GitChangesTests: XCTestCase {
    private var repo: URL!

    override func setUp() async throws {
        let available = await GitChanges.available.value
        try XCTSkipUnless(available, "git needs the developer tools")
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("coral-r3-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        repo = made
        let root = repo!
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try git("init", "-q", "-b", "main")
    }

    // MARK: Helpers

    /// Runs git in the repository with a fixed name, no global or system config, and no hooks.
    @discardableResult
    private func git(_ args: String...) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-c", "user.name=Test", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false",
                       "-c", "core.hooksPath=/dev/null", "-C", repo.path] + args
        p.environment = ["HOME": repo.path, "GIT_CONFIG_NOSYSTEM": "1", "PATH": "/usr/bin:/bin"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw NSError(domain: "git \(args)", code: Int(p.terminationStatus)) }
        return String(decoding: data, as: UTF8.self)
    }

    private func write(_ path: String, _ text: String) throws {
        let url = repo.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func numbered(_ n: Int, _ tag: String = "line") -> String {
        (1...n).map { "\(tag) \($0)" }.joined(separator: "\n") + "\n"
    }

    private func commitAll(_ message: String = "c") throws {
        try git("add", "-A")
        try git("commit", "-q", "-m", message)
    }

    /// `git diff --numstat HEAD` with new files counted as git counts them once added (`git add -N`), in a copy of
    /// the index so the repository stays as it is: what the person compares the chip against.
    private func gitDiffTotals() throws -> (added: Int, removed: Int) {
        let index = repo.appendingPathComponent(".git/index")
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("idx-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: index, to: copy)
        defer { try? FileManager.default.removeItem(at: copy) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "git -C \"$R\" add -N . && git -C \"$R\" diff --numstat HEAD"]
        p.environment = ["R": repo.path, "GIT_INDEX_FILE": copy.path, "HOME": repo.path, "GIT_CONFIG_NOSYSTEM": "1",
                         "PATH": "/usr/bin:/bin"]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        var added = 0, removed = 0
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let cols = line.split(separator: "\t")
            added += Int(cols[0]) ?? 0
            removed += Int(cols[1]) ?? 0
        }
        return (added, removed)
    }

    private func read(turn: GitChanges.Snapshot? = nil, looked: GitChanges.Snapshot? = nil) async throws
        -> GitChanges.Read {
        let read = await GitChanges.read(folder: repo.path, turn: turn, looked: looked)
        return try XCTUnwrap(read)
    }

    // MARK: Reading

    func testNotARepository() async throws {
        let plain = FileManager.default.temporaryDirectory.appendingPathComponent("coral-r3-plain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: plain) }
        let read = await GitChanges.read(folder: plain.path, turn: nil, looked: nil)
        XCTAssertNil(read)
    }

    func testUncommittedMatchesGitDiff() async throws {
        try write("src/a.ts", numbered(40))
        try write("README.md", "# Hi\n")
        try commitAll()
        var lines = numbered(40).split(separator: "\n").map(String.init)
        lines[4] = "line 5 changed"
        lines.insert("inserted", at: 30)
        lines.remove(at: 36)
        try write("src/a.ts", lines.joined(separator: "\n") + "\n")
        try write("src/new.ts", numbered(7, "new"))
        try FileManager.default.removeItem(at: repo.appendingPathComponent("README.md"))

        let read = try await read()
        let set = try XCTUnwrap(read.sets[.uncommitted])
        let totals = try gitDiffTotals()
        XCTAssertEqual(set.added, totals.added)
        XCTAssertEqual(set.removed, totals.removed)
        XCTAssertEqual(Set(set.files.map(\.path)), ["src/a.ts", "src/new.ts", "README.md"])
        XCTAssertEqual(set.files.first { $0.path == "src/new.ts" }?.status, .added)
        XCTAssertEqual(set.files.first { $0.path == "README.md" }?.status, .deleted)
        // The hunks hold what git counted, and real gaps between them.
        let a = try XCTUnwrap(set.files.first { $0.path == "src/a.ts" })
        XCTAssertEqual(a.hunks.reduce(0) { $0 + $1.added + $1.removed }, a.added + a.removed)
        XCTAssertTrue(a.segments.contains { if case .gap(let g) = $0 { !g.isEmpty } else { false } })
        XCTAssertEqual(a.hunks.first?.header.hasPrefix("Line 2"), true)
        XCTAssertNil(read.sets[.thisTurn])
        XCTAssertNil(read.sets[.sinceLastLooked])
        XCTAssertNil(read.sets[.branch], "on the default branch there is no branch to compare")
        // The repository is as it was.
        XCTAssertTrue(try git("status", "--porcelain").contains("?? src/new.ts"))
    }

    func testThisTurnHoldsAcrossTheAgentsCommit() async throws {
        try write("a.txt", numbered(5))
        try commitAll()
        try write("old.txt", "work from before the turn\n")
        let snapshot = await GitChanges.snapshot(folder: repo.path)
        let start = try XCTUnwrap(snapshot)
        XCTAssertEqual(start.root, try git("rev-parse", "--show-toplevel").trimmingCharacters(in: .newlines))

        try write("a.txt", numbered(5) + "turn line\n")
        try write("b.txt", "b\n")
        try commitAll("agent commits")
        try write("c.txt", "c\n")

        let read = try await read(turn: start)
        let turn = try XCTUnwrap(read.sets[.thisTurn])
        XCTAssertEqual(Set(turn.files.map(\.path)), ["a.txt", "b.txt", "c.txt"], "the turn's own files, committed or not")
        XCTAssertEqual(turn.added, 3)
        let uncommitted = try XCTUnwrap(read.sets[.uncommitted])
        XCTAssertEqual(uncommitted.files.map(\.path), ["c.txt"])
        // A snapshot from another repository counts for nothing here.
        var elsewhere = start
        elsewhere.root = "/somewhere/else"
        let other = try await self.read(turn: elsewhere)
        XCTAssertNil(other.sets[.thisTurn])
    }

    func testSinceYouLastLooked() async throws {
        try write("a.txt", "one\n")
        try commitAll()
        try write("a.txt", "one\ntwo\n")
        let first = try await read()
        let looked = GitChanges.Snapshot(root: first.root, tree: first.tree, at: Date())
        try write("a.txt", "one\ntwo\nthree\n")
        let second = try await read(looked: looked)
        XCTAssertEqual(second.sets[.sinceLastLooked]?.added, 1)
        XCTAssertEqual(second.sets[.uncommitted]?.added, 2)
    }

    func testBranchAgainstMain() async throws {
        try write("a.txt", "a\n")
        try commitAll()
        try git("checkout", "-q", "-b", "feature")
        try write("f.txt", "f\nf\n")
        try commitAll("feature work")
        let read = try await read()
        XCTAssertEqual(read.sets[.branch]?.files.map(\.path), ["f.txt"])
        XCTAssertEqual(read.sets[.uncommitted]?.files, [])
    }

    func testFoldsAndBinary() async throws {
        try write("big.txt", numbered(10))
        try write("package-lock.json", "{}\n")
        try Data([0, 1, 2, 3, 0, 255]).write(to: repo.appendingPathComponent("logo.png"))
        try commitAll()
        try write("big.txt", numbered(10) + numbered(ChangedFile.largeLines + 5, "more"))
        try write("package-lock.json", "{\n  \"lockfileVersion\": 3\n}\n")
        try Data([0, 1, 2, 3, 0, 255, 9, 9]).write(to: repo.appendingPathComponent("logo.png"))
        let all = try await read()
        let set = try XCTUnwrap(all.sets[.uncommitted])
        XCTAssertEqual(set.files.first { $0.path == "big.txt" }?.fold, .large)
        XCTAssertEqual(set.files.first { $0.path == "package-lock.json" }?.fold, .lockfile)
        let logo = try XCTUnwrap(set.files.first { $0.path == "logo.png" })
        guard case .binary(let sizes) = logo.fold else { return XCTFail("logo.png should be binary") }
        XCTAssertTrue(sizes.contains("\u{2192}"), sizes)
        XCTAssertEqual(logo.added + logo.removed, 0)
    }

    func testRename() async throws {
        try write("old/name.txt", numbered(20))
        try commitAll()
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("new"), withIntermediateDirectories: true)
        try git("mv", "old/name.txt", "new/name.txt")
        let all = try await read()
        let set = try XCTUnwrap(all.sets[.uncommitted])
        XCTAssertEqual(set.files.map(\.path), ["new/name.txt"])
        XCTAssertEqual(set.files.first?.status, .moved(from: "old/name.txt"))
    }

    /// A filter driver the repository names never runs: an agent can write `.git/config`.
    func testNothingTheRepositoryNamesRuns() async throws {
        let marker = repo.appendingPathComponent("ran")
        try write(".gitattributes", "*.txt filter=evil diff=evil\n")
        try write("a.txt", "a\n")
        try commitAll()
        try git("config", "filter.evil.clean", "touch '\(marker.path)'; cat")
        try git("config", "diff.evil.textconv", "touch '\(marker.path)'; cat")
        try git("config", "core.fsmonitor", "touch '\(marker.path)'")
        try write("a.txt", "a\nb\n")
        _ = try await read()
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testCleanRepositoryHasNothing() async throws {
        try write("a.txt", "a\n")
        try commitAll()
        let read = try await read()
        XCTAssertEqual(read.sets[.uncommitted]?.files, [])
    }

    // MARK: Parsing

    func testSplitFiles() {
        let out = "diff --git a/x b/x\n@@ -1 +1 @@\n-diff --git a/y b/y\n+z\ndiff --git a/q b/q\nBinary files differ"
        let chunks = GitChanges.splitFiles(out)
        XCTAssertEqual(chunks.count, 2)
        XCTAssertTrue(chunks[0].contains("-diff --git a/y b/y"))
        XCTAssertTrue(chunks[1].hasSuffix("Binary files differ"))
        XCTAssertEqual(GitChanges.splitFiles(""), [])
    }

    func testCRLFFilesSplitAndLineUp() async throws {
        try write("a.bat", "one\r\ntwo\r\n")
        try write("b.txt", "b\n")
        try commitAll()
        try write("a.bat", "one\r\ntwo\r\nthree\r\n")
        try write("b.txt", "b\nc\n")
        let all = try await read()
        let set = try XCTUnwrap(all.sets[.uncommitted])
        XCTAssertEqual(set.files.map(\.fold), [.none, .none])
        XCTAssertEqual(set.files.first { $0.path == "a.bat" }?.hunks.flatMap(\.lines).last?.text, "three")
        XCTAssertEqual(set.files.first { $0.path == "b.txt" }?.hunks.flatMap(\.lines).last?.text, "c")
    }

    func testIgnoredWritesReadNothing() async throws {
        try write(".gitignore", "dist/\n")
        try write("a.txt", "a\n")
        try commitAll()
        let root = try git("rev-parse", "--show-toplevel").trimmingCharacters(in: .newlines)
        let ignored = await GitChanges.unignored([root + "/dist/x.js"], root: root)
        XCTAssertEqual(ignored, [])
        let mixed = await GitChanges.unignored([root + "/dist/x.js", root + "/a.txt", root + "/.git/HEAD"], root: root)
        XCTAssertEqual(Set(mixed ?? []), [root + "/a.txt", root + "/.git/HEAD"])
    }

    func testALinkedWorktreeWatchesItsGitFolders() async throws {
        try write("a.txt", "a\n")
        try commitAll()
        let wt = FileManager.default.temporaryDirectory.appendingPathComponent("coral-r3-wt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: wt) }
        try git("worktree", "add", "-q", "-b", "side", wt.path)
        try "a\nb\n".write(to: wt.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let read = await GitChanges.read(folder: wt.path, turn: nil, looked: nil)
        let found = try XCTUnwrap(read)
        XCTAssertEqual(found.sets[.uncommitted]?.added, 1)
        XCTAssertEqual(found.gitDirs.count, 2, "the worktree's own git folder and the common one")
        let own = try XCTUnwrap(found.gitDirs.first)
        XCTAssertTrue(GitChanges.matters(own + "/HEAD", root: found.root, gitDirs: found.gitDirs))
        XCTAssertFalse(GitChanges.matters(own + "/objects/ab/cd", root: found.root, gitDirs: found.gitDirs))
        XCTAssertTrue(GitChanges.matters(found.root + "/a.txt", root: found.root, gitDirs: found.gitDirs))
    }

    func testAMovedHunkIsNotNew() {
        func line(_ kind: DiffLine.Kind, _ n: Int, _ text: String) -> DiffLine {
            DiffLine(kind: kind, old: kind == .added ? nil : n, new: kind == .removed ? nil : n, text: text)
        }
        let low = Hunk(header: "Line 40", lines: [line(.added, 40, "x")])
        let moved = Hunk(header: "Line 41", lines: [line(.added, 41, "x")])
        let top = Hunk(header: "Line 1", lines: [line(.added, 1, "top")])
        let a = ChangedFile(path: "a", status: .modified, segments: [.hunk(low)])
        var s = ChangesSession(sets: [.uncommitted: ChangeSet(scope: .uncommitted, files: [a])])
        var a2 = a
        a2.segments = [.hunk(top), .gap([]), .hunk(moved)]
        let new = ChangedFile(path: "n", status: .added, segments: [.hunk(top)])
        let arrived = s.update([.uncommitted: ChangeSet(scope: .uncommitted, files: [a2, new])])
        XCTAssertEqual(arrived, [top, top], "the top line in a, and the new file's")
        XCTAssertEqual(s.newHunks["a"], 1)
        XCTAssertEqual(s.newHunks["n"], 1)
    }

    func testWhatMattersInTheFolder() {
        let root = "/r"
        XCTAssertTrue(GitChanges.matters("/r/src/a.ts", root: root))
        XCTAssertTrue(GitChanges.matters("/r/.git/HEAD", root: root))
        XCTAssertTrue(GitChanges.matters("/r/.git/index", root: root))
        XCTAssertTrue(GitChanges.matters("/r/.git/refs/heads/main", root: root))
        XCTAssertFalse(GitChanges.matters("/r/.git/objects/ab/cdef", root: root))
        XCTAssertFalse(GitChanges.matters("/r/.git/index.lock", root: root))
        XCTAssertFalse(GitChanges.matters("/r/.git/logs/HEAD", root: root))
        XCTAssertTrue(GitChanges.matters("/r/.github/workflows/ci.yml", root: root))
    }

    func testFilterOverrides() {
        let config = "filter.lfs.clean git-lfs clean -- %f\nfilter.lfs.smudge x\n"
        XCTAssertEqual(GitChanges.filterOverrides(config: config), [
            "-c", "filter.lfs.clean=", "-c", "filter.lfs.smudge=", "-c", "filter.lfs.process=",
            "-c", "filter.lfs.required=false",
        ])
        // "-c" can't empty a driver whose name holds "=": nothing is read.
        XCTAssertNil(GitChanges.filterOverrides(config: config + "filter.a=b.clean y\n"))
    }

    /// A driver named so `-c` can't empty it would run on `git add`: the repository isn't read at all.
    func testADriverThatCantBeEmptiedStopsTheRead() async throws {
        let marker = repo.appendingPathComponent("ran")
        try write(".gitattributes", "* filter=a=b\n")
        try write("a.txt", "a\n")
        try commitAll()
        try git("config", "filter.a=b.clean", "touch '\(marker.path)'; cat")
        try write("a.txt", "a\nb\n")
        let read = await GitChanges.read(folder: repo.path, turn: nil, looked: nil)
        XCTAssertNil(read)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    /// The working tree is read with the terminal's own git folder: the repository's config, where an agent could add
    /// a driver at any moment, isn't read then, while its ignore list and line-ending choice still are.
    func testTheReadNeverSeesTheRepositorysConfig() async throws {
        try write("a.txt", "a\n")
        try commitAll()
        try git("config", "filter.evil.clean", "cat")
        try git("config", "core.autocrlf", "input")
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git/info"),
                                                withIntermediateDirectories: true)
        try write(".git/info/exclude", "secret.txt\n")
        let found = await GitChanges.repo(repo.path)
        let r = try XCTUnwrap(found)
        let tmp = repo.path + "-idx"
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        let made = await GitChanges.ReadFolder.make(r, index: tmp)
        let folder = try XCTUnwrap(made)
        defer { try? FileManager.default.removeItem(atPath: folder.path) }
        let filter = await folder.run(["config", "--get", "filter.evil.clean"])
        XCTAssertEqual(filter?.out, "")
        let crlf = await folder.run(["config", "--get", "core.autocrlf"])
        XCTAssertEqual(crlf?.out, "input\n")

        try write("secret.txt", "x\n")
        try write("new.txt", "n\n")
        let tree = await GitChanges.worktreeTree(r)
        let listed = try git("ls-tree", "--name-only", XCTUnwrap(tree))
        XCTAssertEqual(listed.split(separator: "\n").map(String.init), ["a.txt", "new.txt"])
    }

    /// One above the folder (`/`) is refused too: it holds the folder, but it isn't the repository's own work tree.
    func testAWorkTreeAboveIsNotRead() async throws {
        try write("a.txt", "a\n")
        try commitAll()
        try git("config", "core.worktree", "/")
        let found = await GitChanges.repo(repo.path)
        XCTAssertNil(found)
    }

    /// A work tree the repository moves elsewhere (`core.worktree`) isn't read: its files would land in the objects.
    func testAWorkTreeElsewhereIsNotRead() async throws {
        let elsewhere = FileManager.default.temporaryDirectory.appendingPathComponent("coral-r3-else-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: elsewhere) }
        try "secret\n".write(to: elsewhere.appendingPathComponent("key"), atomically: true, encoding: .utf8)
        try write("a.txt", "a\n")
        try commitAll()
        try git("config", "core.worktree", elsewhere.path)
        let read = await GitChanges.read(folder: repo.path, turn: nil, looked: nil)
        XCTAssertNil(read)
        XCTAssertTrue(GitChanges.contains("/r", "/r/sub"))
        XCTAssertFalse(GitChanges.contains("/r", "/rx"))
    }

    // MARK: The session keeps your place

    func testUpdateKeepsYourPlace() {
        func line(_ kind: DiffLine.Kind, _ n: Int) -> DiffLine {
            DiffLine(kind: kind, old: kind == .added ? nil : n, new: kind == .removed ? nil : n, text: "\(n)")
        }
        let h1 = Hunk(header: "Line 1", lines: [line(.added, 1)])
        let h2 = Hunk(header: "Line 9", lines: [line(.added, 9)])
        let a = ChangedFile(path: "a", status: .modified, segments: [.hunk(h1)])
        let b = ChangedFile(path: "b", status: .modified, segments: [.hunk(h1)])
        var s = ChangesSession(sets: [.uncommitted: ChangeSet(scope: .uncommitted, files: [a, b])])
        XCTAssertEqual(s.scope, .uncommitted, "no turn yet: the first scope there is")
        s.select("b")
        s.toggleViewed("a")
        s.toggleViewed("b")

        var a2 = a
        a2.segments = [.hunk(h1), .gap([]), .hunk(h2)]
        let arrived = s.update([
            .thisTurn: ChangeSet(scope: .thisTurn, files: [a2]),
            .uncommitted: ChangeSet(scope: .uncommitted, files: [a2, b]),
        ])
        XCTAssertEqual(arrived, [h2])
        XCTAssertEqual(s.scope, .uncommitted, "the scope you picked stays")
        XCTAssertEqual(s.selectedPath, "b")
        XCTAssertEqual(s.viewed, ["b"])
        XCTAssertEqual(s.changedSinceViewed, ["a"])
        XCTAssertEqual(s.newHunks["a"], 1)

        // b went away (committed): the selection moves to what is left.
        s.update([.uncommitted: ChangeSet(scope: .uncommitted, files: [a2])])
        XCTAssertEqual(s.selectedPath, "a")
        XCTAssertTrue(s.viewed.isEmpty)
    }

    @MainActor
    func testRealChangesHaveNoUndo() {
        let h = Hunk(header: "Line 1", lines: [DiffLine(kind: .added, old: nil, new: 1, text: "x")])
        let file = ChangedFile(path: "a", status: .added, segments: [.hunk(h)])
        let state = ChangesState(sets: [.thisTurn: ChangeSet(scope: .thisTurn, files: [file])], agentName: "Claude 1",
                                 canUndo: false)
        XCTAssertFalse(state.undoFocused())
        XCTAssertEqual(state.session.current.files.first?.hunks, [h])
    }

    @MainActor
    func testCountsComeFromGit() {
        var file = ChangedFile(path: "a", status: .modified, segments: [])
        file.counted = ChangedFile.Counts(added: 12, removed: 3)
        file.fold = .unshown
        XCTAssertEqual(file.counts, "+12 \u{2212}3")
    }

    @MainActor
    func testSnapshotsKeptAndForgotten() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("snap-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let tree = String(repeating: "a", count: 40)
        let snapshots = ChangesSnapshots(fileURL: url)
        snapshots.lookedAt("tab", root: "/r", tree: tree)
        snapshots.lookedAt("tab2", root: "/r", tree: "not-a-sha")
        XCTAssertEqual(ChangesSnapshots(fileURL: url).looked("tab")?.tree, tree)
        XCTAssertNil(ChangesSnapshots(fileURL: url).looked("tab2"))
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        snapshots.forget("tab")
        XCTAssertNil(ChangesSnapshots(fileURL: url).looked("tab"))
    }
}
