import XCTest
@testable import CoralTerminal

/// docs/42 item 2: Undo turn in a temp repo, with the user's git config ignored.
final class TurnCheckpointsTests: XCTestCase {
    private var root: URL!
    private var repo: URL!

    override func setUp() async throws {
        try await super.setUp()
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/git"), await GitChanges.available.value else {
            throw XCTSkip("git isn't usable here")
        }
        root = FileManager.default.temporaryDirectory.appendingPathComponent("TurnCheckpointsTests-\(UUID().uuidString)")
        repo = root.appendingPathComponent("app", isDirectory: true)
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("src"), withIntermediateDirectories: true)
        try write(".gitignore", ".env\n")
        try write("src/a.ts", "a1\n")
        try write("src/b.ts", "b1\n")
        try write("keep.md", "k\n")
        try git(["init", "-q", "-b", "main"])
        try git(["add", "."])
        try git(["commit", "-qm", "init"])
        try write(".env", "SECRET=1\n")
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
        try await super.tearDown()
    }

    private func write(_ path: String, _ text: String) throws {
        let url = repo.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ path: String) -> String? {
        try? String(contentsOf: repo.appendingPathComponent(path), encoding: .utf8)
    }

    @discardableResult
    private func git(_ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-c", "user.email=t@t", "-c", "user.name=t", "-c", "commit.gpgsign=false", "-C", repo.path] + args
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": root.path, "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, "git \(args.joined(separator: " "))")
        return String(decoding: data, as: UTF8.self)
    }

    func testPinKeepsTheNewestAndUnpinAllClears() async throws {
        let snapshot = try await XCTUnwrapAsync(await GitChanges.snapshot(folder: repo.path))
        for i in 0..<(TurnCheckpoints.kept + 2) {
            let commit = await TurnCheckpoints.pin(tree: snapshot.tree, root: snapshot.root, tab: "tab-1",
                                                   now: Date(timeIntervalSince1970: 1_000 + Double(i)))
            XCTAssertNotNil(commit)
        }
        let refs = await TurnCheckpoints.list(root: snapshot.root, tab: "tab-1")
        XCTAssertEqual(refs.count, TurnCheckpoints.kept)
        XCTAssertTrue(refs.first?.hasSuffix("/1011000") ?? false, refs.first ?? "")
        XCTAssertTrue(refs.allSatisfy { $0.hasPrefix("refs/coral/checkpoints/" + TurnCheckpoints.tabKey("tab-1") + "/") })
        // Not a branch, not the stash.
        XCTAssertEqual(try git(["branch", "--list"]).trimmingCharacters(in: .whitespacesAndNewlines), "* main")
        await TurnCheckpoints.unpinAll(root: snapshot.root, tab: "tab-1")
        let left = await TurnCheckpoints.list(root: snapshot.root, tab: "tab-1")
        XCTAssertEqual(left, [])
    }

    func testUndoPutsTheTurnBackAndRedoBringsItAgain() async throws {
        try write("src/a.ts", "a0\n")  // the person's own edit before the turn: kept
        let start = try await XCTUnwrapAsync(await GitChanges.snapshot(folder: repo.path))
        try git(["add", "src/a.ts"])  // staged before the turn: the index stays as it is
        // The turn: edits a, deletes b, adds c and a new folder, touches .env (ignored).
        try write("src/a.ts", "a2\n")
        try FileManager.default.removeItem(at: repo.appendingPathComponent("src/b.ts"))
        try write("src/c.ts", "c\n")
        try write("new/deep/d.ts", "d\n")
        try write(".env", "SECRET=2\n")

        let done = try await XCTUnwrapAsync(await TurnCheckpoints.restore(folder: repo.path, to: start.tree, tab: "t", since: start.at))
        XCTAssertEqual(Set(done.restored), ["src/a.ts", "src/b.ts"])
        XCTAssertEqual(Set(done.removed), ["src/c.ts", "new/deep/d.ts"])
        XCTAssertEqual(done.left, [])
        XCTAssertEqual(read("src/a.ts"), "a0\n")
        XCTAssertEqual(read("src/b.ts"), "b1\n")
        XCTAssertNil(read("src/c.ts"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: repo.appendingPathComponent("new").path))
        XCTAssertEqual(read(".env"), "SECRET=2\n")
        XCTAssertEqual(try git(["diff", "--cached", "--name-only"]).trimmingCharacters(in: .whitespacesAndNewlines), "src/a.ts")

        let back = try await XCTUnwrapAsync(await TurnCheckpoints.restore(folder: repo.path, to: done.before, tab: "t", since: Date().addingTimeInterval(-5)))
        XCTAssertEqual(back.count, 4)
        XCTAssertEqual(read("src/a.ts"), "a2\n")
        XCTAssertNil(read("src/b.ts"))
        XCTAssertEqual(read("src/c.ts"), "c\n")
        XCTAssertEqual(read("new/deep/d.ts"), "d\n")
    }

    func testAFileTooBigForTheTreeIsLeftAsItIs() async throws {
        let start = try await XCTUnwrapAsync(await GitChanges.snapshot(folder: repo.path))
        // A new file too big for a tree is in neither tree, so nothing touches it.
        try write("big.bin", String(repeating: "x", count: GitChanges.untrackedMaxBytes + 1))
        try write("src/a.ts", "a2\n")
        let done = try await XCTUnwrapAsync(await TurnCheckpoints.restore(folder: repo.path, to: start.tree, tab: "t", since: start.at))
        XCTAssertEqual(done.restored, ["src/a.ts"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: repo.appendingPathComponent("big.bin").path))
    }

    /// A file older than the turn that the start's tree left out (past a cap) is never taken for one the turn added.
    func testAFileOlderThanTheTurnIsNeverRemoved() async throws {
        try write("old.ts", "old\n")
        // As if old.ts had been past the cap when the turn started: restore to a tree without it.
        try FileManager.default.moveItem(at: repo.appendingPathComponent("old.ts"), to: root.appendingPathComponent("old.ts"))
        let without = try await XCTUnwrapAsync(await GitChanges.snapshot(folder: repo.path))
        try FileManager.default.moveItem(at: root.appendingPathComponent("old.ts"), to: repo.appendingPathComponent("old.ts"))
        let done = try await XCTUnwrapAsync(await TurnCheckpoints.restore(folder: repo.path, to: without.tree, tab: "t",
                                                                          since: Date().addingTimeInterval(60)))
        XCTAssertEqual(done.removed, [])
        XCTAssertEqual(done.left, ["old.ts"])
        XCTAssertEqual(read("old.ts"), "old\n")
    }

    func testRemovingNeverFollowsALink() async throws {
        let start = try await XCTUnwrapAsync(await GitChanges.snapshot(folder: repo.path))
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("mine\n".utf8).write(to: outside.appendingPathComponent("x.ts"))
        try FileManager.default.createSymbolicLink(atPath: repo.appendingPathComponent("linked").path, withDestinationPath: outside.path)
        let done = try await XCTUnwrapAsync(await TurnCheckpoints.restore(folder: repo.path, to: start.tree, tab: "t", since: start.at))
        // The link itself was new this turn: it goes, and what it pointed at stays.
        XCTAssertEqual(done.removed, ["linked"])
        XCTAssertEqual(try String(contentsOf: outside.appendingPathComponent("x.ts"), encoding: .utf8), "mine\n")
    }

    func testUndoNeverRemovesWhatTheRestoredRulesIgnore() async throws {
        let start = try await XCTUnwrapAsync(await GitChanges.snapshot(folder: repo.path))
        // The turn un-ignores .env and rewrites it (a new file): the restored .gitignore ignores it again.
        try write(".gitignore", "")
        try FileManager.default.removeItem(at: repo.appendingPathComponent(".env"))
        try write(".env", "SECRET=3\n")
        let done = try await XCTUnwrapAsync(await TurnCheckpoints.restore(folder: repo.path, to: start.tree, tab: "t", since: start.at))
        XCTAssertEqual(done.restored, [".gitignore"])
        XCTAssertEqual(done.removed, [])
        XCTAssertEqual(read(".env"), "SECRET=3\n")
    }

    func testACaseOnlyRenameKeepsTheFile() async throws {
        let start = try await XCTUnwrapAsync(await GitChanges.snapshot(folder: repo.path))
        try FileManager.default.moveItem(at: repo.appendingPathComponent("keep.md"), to: repo.appendingPathComponent("KEEP.md.tmp"))
        try FileManager.default.moveItem(at: repo.appendingPathComponent("KEEP.md.tmp"), to: repo.appendingPathComponent("KEEP.md"))
        let done = try await XCTUnwrapAsync(await TurnCheckpoints.restore(folder: repo.path, to: start.tree, tab: "t", since: start.at))
        XCTAssertEqual(done.removed, [])
        XCTAssertEqual(read("KEEP.md"), "k\n")
    }

    func testOnlyTheTabsOwnFolderIsPutBack() async throws {
        try write("web/x.ts", "x1\n")
        try write("api/y.ts", "y1\n")
        let start = try await XCTUnwrapAsync(await GitChanges.snapshot(folder: repo.path))
        try write("web/x.ts", "x2\n")
        try write("api/y.ts", "y2\n")
        let done = try await XCTUnwrapAsync(await TurnCheckpoints.restore(folder: repo.appendingPathComponent("web").path,
                                                                          to: start.tree, tab: "t", since: start.at))
        XCTAssertEqual(done.restored, ["web/x.ts"])
        XCTAssertEqual(read("web/x.ts"), "x1\n")
        XCTAssertEqual(read("api/y.ts"), "y2\n")
    }

    func testAnEmptyFolderFromBeforeTheTurnStays() async throws {
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("uploads"), withIntermediateDirectories: true)
        let start = try await XCTUnwrapAsync(await GitChanges.snapshot(folder: repo.path))
        // What was made up to a second before the turn counts as the turn's: the folder has to be older than that.
        try await Task.sleep(for: .milliseconds(1100))
        let turn = Date()
        try write("uploads/tmp.txt", "t\n")
        let done = try await XCTUnwrapAsync(await TurnCheckpoints.restore(folder: repo.path, to: start.tree, tab: "t", since: turn))
        XCTAssertEqual(done.removed, ["uploads/tmp.txt"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: repo.appendingPathComponent("uploads").path))
    }

    func testPairs() {
        let pairs = TurnCheckpoints.pairs("M\0a b.ts\0A\0c\0D\0d\0")
        XCTAssertEqual(pairs.map(\.0), ["M", "A", "D"])
        XCTAssertEqual(pairs.map(\.1), ["a b.ts", "c", "d"])
    }

    func testToastAndNoteWords() {
        let one = TurnCheckpoints.Restore(restored: ["a"], removed: [], left: [], before: "")
        XCTAssertEqual(WorkspaceUI.undoTurnToast(one), "Undid the turn: 1 file put back")
        XCTAssertEqual(WorkspaceUI.undoTurnNote(one), "I undid your last turn: the file you changed is back to how it was before it.")
        let many = TurnCheckpoints.Restore(restored: ["a", "b"], removed: ["c"], left: ["d"], before: "")
        XCTAssertEqual(WorkspaceUI.undoTurnToast(many), "Undid the turn: 3 files put back, 1 left as it was")
        XCTAssertEqual(WorkspaceUI.undoTurnNote(many), "I undid your last turn: the 3 files you changed are back to how they were before it.")
    }

    @MainActor
    func testMessageNotesCarryCommentsAndNotes() {
        let state = ChangesState(sets: [:], agentName: "Claude")
        XCTAssertEqual(state.messageNotes, "")
        state.addNote("I undid your last turn.")
        XCTAssertEqual(state.messageNotes, "I undid your last turn.")
        state.clearMessageNotes()
        XCTAssertEqual(state.notes, [])
    }
}

private func XCTUnwrapAsync<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) async throws -> T {
    try XCTUnwrap(value, file: file, line: line)
}
