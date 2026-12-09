import CoralKit
import XCTest
@testable import CoralTerminal

/// The file-change card's diffs (Figma "A2 cases", 739:2230): a line diff with real numbers, held edits and patches
/// worked out against a disk the test supplies, and the rows the card draws.
final class ProposedChangeTests: XCTestCase {
    private static func disk(_ files: [String: DiskText], committed: Bool? = nil) -> ChangeDisk {
        ChangeDisk(read: { files[$0] ?? .missing }, isCommitted: { _, _ in committed })
    }

    private func build(_ tool: String, _ input: [String: Any], files: [String: DiskText] = [:],
                       committed: Bool? = nil, always: String? = "Allow edits this session") async throws -> FileChangeAsk {
        let json = try JSONDecoder().decode(JSONValue.self, from: JSONSerialization.data(withJSONObject: input))
        let card = await ProposedChange.build(tool: tool, input: json, cwd: "/w", alwaysTitle: always,
                                              agent: "Claude", disk: Self.disk(files, committed: committed))
        return try XCTUnwrap(card)
    }

    private static let twenty = (1...20).map { "line \($0)" }.joined(separator: "\n") + "\n"

    // MARK: Line diff

    func testOneChangedLineHasItsNumbersAndThreeLinesAround() throws {
        let old = (1...20).map { "line \($0)" }
        var new = old
        new[9] = "line ten"
        let segments = try XCTUnwrap(LineDiff.segments(old: old, new: new))
        XCTAssertEqual(segments.count, 1)
        guard case .hunk(let hunk) = segments[0] else { return XCTFail() }
        XCTAssertEqual(hunk.lines.map(\.kind), [.context, .context, .context, .removed, .added, .context, .context, .context])
        XCTAssertEqual(hunk.lines.first?.new, 7)
        XCTAssertEqual(hunk.lines[3].old, 10)
        XCTAssertEqual(hunk.lines[4].new, 10)
        XCTAssertEqual(hunk.header, "Line 7 \u{00B7} line 6", "the nearest line above that starts a declaration")
        XCTAssertEqual(hunk.lines[4].changed, [5..<8], "only \"ten\" changed")
    }

    func testFarApartChangesAreTwoPlacesWithAFoldedGap() throws {
        let old = (1...40).map { "  x\($0)" }
        var new = old
        new[2] = "  y3"
        new[35] = "  y36"
        let segments = try XCTUnwrap(LineDiff.segments(old: old, new: new))
        XCTAssertEqual(segments.count, 3)
        guard case .gap(let gap) = segments[1] else { return XCTFail("no gap") }
        XCTAssertEqual(gap.count, 26, "lines 7 to 32, between the two places' context")
        XCTAssertEqual(gap.first?.old, 7)
    }

    func testCloseChangesJoinIntoOnePlace() throws {
        let old = (1...20).map { "x\($0)" }
        var new = old
        new[4] = "a"
        new[9] = "b"
        XCTAssertEqual(LineDiff.segments(old: old, new: new)?.count, 1)
    }

    func testTheHeaderNamesTheEnclosingFunction() {
        let old = ["import x", "", "export async function search(q: string) {", "  const a = 1", "  return a", "}"]
        XCTAssertEqual(LineDiff.enclosing(before: 5, in: old), "function search()")
        XCTAssertEqual(LineDiff.enclosing(before: 1, in: old), nil)
    }

    func testSameTextHasNoPlaces() {
        XCTAssertEqual(LineDiff.segments(old: ["a"], new: ["a"]), [])
    }

    func testTooManyLinesIsNotWorkedOut() {
        XCTAssertNil(LineDiff.segments(old: Array(repeating: "a", count: LineDiff.maxLines + 1), new: []))
    }

    // MARK: Claude Code

    func testAnEditGetsTheFilesOwnLineNumbers() async throws {
        let card = try await build("Edit", ["file_path": "/w/a.txt", "old_string": "line 12", "new_string": "line twelve"],
                                   files: ["/w/a.txt": .text(Self.twenty)])
        XCTAssertEqual(card.action, .edit)
        XCTAssertTrue(card.placed)
        XCTAssertEqual(card.file, "a.txt")
        let changed = card.files[0].hunks[0].lines.filter { $0.kind != .context }
        XCTAssertEqual(changed.map(\.old), [12, nil])
        XCTAssertEqual(changed.map(\.new), [nil, 12])
        XCTAssertNil(card.note)
    }

    func testAnEditThatNoLongerFitsSaysSoAndShowsWhatWasSent() async throws {
        let card = try await build("Edit", ["file_path": "/w/a.txt", "old_string": "gone", "new_string": "new"],
                                   files: ["/w/a.txt": .text(Self.twenty)])
        XCTAssertFalse(card.placed)
        XCTAssertEqual(card.note, "Couldn\u{2019}t find this text in the file now. Showing what Claude sent.")
        XCTAssertEqual(card.diff, "-gone\n+new")
    }

    func testReplaceAllCountsItsMatches() async throws {
        let card = try await build("Edit", ["file_path": "/w/a.txt", "old_string": "line", "new_string": "row",
                                            "replace_all": true], files: ["/w/a.txt": .text(Self.twenty)])
        XCTAssertEqual(card.note, "Replaces all 20 matches.")
        XCTAssertEqual(card.added, 20)
    }

    func testMultiEditAppliesInOrder() async throws {
        let card = try await build("MultiEdit", ["file_path": "/w/a.txt", "edits": [
            ["old_string": "line 2\n", "new_string": "two\n"], ["old_string": "two", "new_string": "TWO"],
        ]], files: ["/w/a.txt": .text(Self.twenty)])
        XCTAssertEqual(card.files[0].hunks[0].lines.filter { $0.kind == .added }.map(\.text), ["TWO"])
    }

    func testWritingANewFileIsACreateWithItsLength() async throws {
        let card = try await build("Write", ["file_path": "/w/src/cache.ts", "content": "a\nb\nc\n"])
        XCTAssertEqual(card.action, .create)
        XCTAssertEqual(card.files[0].status, .added)
        XCTAssertEqual(card.added, 3)
        XCTAssertEqual(card.files[0].hunks[0].lines.map(\.new), [1, 2, 3])
    }

    func testRewritingAFileSaysWhatReallyChanges() async throws {
        var lines = (1...20).map { "line \($0)" }
        lines[4] = "five"
        let card = try await build("Write", ["file_path": "/w/a.txt", "content": lines.joined(separator: "\n") + "\n"],
                                   files: ["/w/a.txt": .text(Self.twenty)])
        XCTAssertEqual(card.action, .rewrite)
        XCTAssertEqual(card.note, "Replaces all 20 lines. Only 1 line really changes.")
        XCTAssertEqual(card.added, 1)
    }

    func testOnlySpacesSaysSo() async throws {
        let card = try await build("Write", ["file_path": "/w/a.txt", "content": "a  b\nc\n"],
                                   files: ["/w/a.txt": .text("a b\nc\n")])
        XCTAssertEqual(card.note, "Only spaces and line endings change.")
    }

    func testABinaryFileShowsItsSizeOnly() async throws {
        let card = try await build("Write", ["file_path": "/w/logo.png", "content": "x"],
                                   files: ["/w/logo.png": .binary(bytes: 48_000)])
        guard case .binary(let size) = card.files[0].fold else { return XCTFail("not binary") }
        XCTAssertEqual(size, ProposedChange.size(48_000))
    }

    func testAFileThatCantBeReadShowsWhatWasSent() async throws {
        let card = try await build("Write", ["file_path": "/elsewhere/a.txt", "content": "a\n"],
                                   files: ["/elsewhere/a.txt": .notRead])
        XCTAssertEqual(card.action, .write)
        XCTAssertFalse(card.placed)
        XCTAssertEqual(card.diff, "+a")
    }

    func testLinesAreShownSafely() async throws {
        let card = try await build("Write", ["file_path": "/w/new.txt", "content": "if admin \u{202E}// }\n"])
        XCTAssertEqual(card.files[0].hunks[0].lines[0].text, "if admin \\u{202E}// }")
    }

    // MARK: Codex

    func testAPatchAddsUpdatesDeletesAndMoves() async throws {
        let patch = """
        *** Begin Patch
        *** Add File: src/cache.ts
        +export const cache = 1
        *** Update File: src/server.ts
        @@
         line 1
        -line 2
        +line two
        *** Delete File: src/old.ts
        *** Update File: src/a.ts
        *** Move to: src/lib/a.ts
        @@
         line 5
        *** End Patch
        """
        let card = try await build("apply_patch", ["command": patch], files: [
            "/w/src/server.ts": .text(Self.twenty), "/w/src/old.ts": .text("x\ny\n"), "/w/src/a.ts": .text(Self.twenty),
        ])
        XCTAssertEqual(card.action, .several)
        XCTAssertEqual(card.file, "4 files")
        XCTAssertEqual(card.files.map(\.path), ["src/cache.ts", "src/server.ts", "src/old.ts", "src/lib/a.ts"])
        XCTAssertEqual(card.files[0].status, .added)
        XCTAssertEqual(card.files[1].hunks[0].lines.first { $0.kind == .removed }?.old, 2)
        XCTAssertEqual(card.files[2].status, .deleted)
        XCTAssertEqual(card.files[2].removed, 2)
        XCTAssertEqual(card.files[3].status, .moved(from: "src/a.ts"))
        XCTAssertTrue(card.placed)
        XCTAssertEqual(card.alwaysTitle, "Allow edits this session")
    }

    func testDeletingOneFileSaysWhetherGitCanBringItBack() async throws {
        let patch = "*** Begin Patch\n*** Delete File: old.ts\n*** End Patch"
        let lost = try await build("apply_patch", ["command": patch], files: ["/w/old.ts": .text("a\n")], committed: false)
        XCTAssertEqual(lost.action, .delete)
        XCTAssertEqual(lost.note, "The file goes away. It isn\u{2019}t committed yet, so git can\u{2019}t bring it back.")
        XCTAssertNil(lost.alwaysTitle, "a delete is one at a time")
        let kept = try await build("apply_patch", ["command": patch], files: ["/w/old.ts": .text("a\n")], committed: true)
        XCTAssertEqual(kept.note, "The file goes away. Git can bring it back.")
    }

    func testAPatchThatNoLongerFitsShowsItsOwnLines() async throws {
        let patch = "*** Begin Patch\n*** Update File: a.txt\n@@\n-nowhere\n+here\n*** End Patch"
        let card = try await build("apply_patch", ["command": patch], files: ["/w/a.txt": .text(Self.twenty)])
        XCTAssertFalse(card.placed)
        XCTAssertEqual(card.note, "Couldn\u{2019}t find this text in the file now. Showing what Claude sent.")
        XCTAssertEqual(card.diff, "-nowhere\n+here")
    }

    func testChunksFollowTheirAnchorAndForgiveTrailingSpaces() {
        let text = ["def a():", "  x = 1", "def b():", "  x = 1  "]
        let applied = ProposedChange.apply([("def b():", ["-  x = 1", "+  x = 2"])], to: text)
        XCTAssertEqual(applied, ["def a():", "  x = 1", "def b():", "  x = 2"])
    }

    func testLockfilesFoldAndBigChangesOnlyList() async throws {
        let many = (1...6).map { "*** Add File: f\($0).ts\n+a" }.joined(separator: "\n")
        let card = try await build("apply_patch", ["command": "*** Begin Patch\n" + many
            + "\n*** Add File: package-lock.json\n+{}\n*** End Patch"])
        XCTAssertTrue(card.tooBig, "more than 5 files")
        guard case .lockfile = card.files.last?.fold else { return XCTFail("lockfile not folded") }
        let small = try await build("apply_patch", ["command": "*** Begin Patch\n*** Add File: a.ts\n+a\n*** End Patch"])
        XCTAssertFalse(small.tooBig)
    }

    // MARK: The disk

    func testTheDiskIsReadOnlyInsideTheAgentsFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "hello\n".write(to: root.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try Data([0x89, 0x50, 0x00, 0x01]).write(to: root.appendingPathComponent("b.png"))
        let fifo = root.appendingPathComponent("pipe").path
        XCTAssertEqual(mkfifo(fifo, 0o600), 0)
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("pc-out-\(UUID().uuidString).txt")
        try "secret".write(to: outside, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.txt"), withDestinationURL: outside)

        let disk = ChangeDisk.live(folder: root.path)
        XCTAssertEqual(disk.read(root.appendingPathComponent("a.txt").path), .text("hello\n"))
        XCTAssertEqual(disk.read(root.appendingPathComponent("b.png").path), .binary(bytes: 4))
        XCTAssertEqual(disk.read(root.appendingPathComponent("none.txt").path), .missing)
        XCTAssertEqual(disk.read(fifo), .notRead, "never blocks on a pipe")
        XCTAssertEqual(disk.read(outside.path), .notRead)
        XCTAssertEqual(disk.read(root.appendingPathComponent("link.txt").path), .notRead, "a link out stays out")
        XCTAssertEqual(disk.read(root.appendingPathComponent("x/../../\(outside.lastPathComponent)").path), .notRead)
        XCTAssertEqual(ChangeDisk.live(folder: nil).read(root.appendingPathComponent("a.txt").path), .notRead)
    }

    // MARK: The card's rows

    func testAFoldedDiffSaysHowMuchIsLeftAndWhere() throws {
        let old = (1...60).map { "x\($0)" }
        var new = old
        new[2] = "y"
        new[30] = "z"
        new[55] = "w"
        let file = ChangedFile(path: "a.ts", status: .modified, segments: try XCTUnwrap(LineDiff.segments(old: old, new: new)))
        let rows = FileChangeCard.rows(file, folded: true, openGaps: [])
        let lines = rows.filter { if case .line = $0.kind { true } else { false } }
        XCTAssertEqual(lines.count, FileChangeCard.foldedLines)
        guard case .more(let text) = rows.last?.kind else { return XCTFail("no count") }
        let total = file.hunks.reduce(0) { $0 + $1.lines.count }
        XCTAssertEqual(text, "\u{22EF} \(total - 5) more lines in 3 places")
        let open = FileChangeCard.rows(file, folded: false, openGaps: [])
        XCTAssertEqual(open.filter { if case .gap = $0.kind { true } else { false } }.count, 2)
        XCTAssertEqual(open.filter { if case .header = $0.kind { true } else { false } }.count, 3)
        let opened = FileChangeCard.rows(file, folded: false, openGaps: ["g1"])
        XCTAssertEqual(opened.filter { if case .gap = $0.kind { true } else { false } }.count, 1)
    }

    // MARK: Review fixes

    /// A change far along a long line still shows: the diff runs on the text as written.
    func testAChangePastTheShownPartOfALongLineCounts() async throws {
        let long = String(repeating: "a", count: 3_000)
        let card = try await build("Write", ["file_path": "/w/min.js", "content": long + "b\n"],
                                   files: ["/w/min.js": .text(long + "c\n")])
        XCTAssertEqual(card.removed, 1)
        XCTAssertEqual(card.added, 1)
        XCTAssertNotEqual(card.note, "Only spaces and line endings change.")
        XCTAssertNotEqual(card.note, "Writes the text the file already has.")
    }

    func testAWholeFileRewrittenIsNotWorkedOut() {
        let old = (0..<(LineDiff.maxMiddle + 1)).map { "a\($0)" }
        let new = (0..<(LineDiff.maxMiddle + 1)).map { "b\($0)" }
        XCTAssertNil(LineDiff.segments(old: old, new: new))
        // Shared lines around a small change don't count against it.
        let big = (0..<10_000).map { "x\($0)" }
        var changed = big
        changed[5_000] = "y"
        XCTAssertNotNil(LineDiff.segments(old: big, new: changed))
    }

    func testABigTextFileIsNotReadAsBinary() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("big.sql")
        try Data(repeating: 0x61, count: ChangeDisk.maxBytes + 1).write(to: file)
        XCTAssertEqual(ChangeDisk.live(folder: root.path).read(file.path), .notRead)
    }

    func testLockfilesNeverDrawTheirLines() {
        let lock = ChangedFile(path: "package-lock.json", status: .modified,
                               segments: LineDiff.added((1...8_000).map { "l\($0)" }), fold: .lockfile)
        XCTAssertEqual(FileChangeCard.foldNote(lock), "Lockfile, folded \u{00B7} +8000")
        XCTAssertNil(FileChangeCard.foldNote(ChangedFile(path: "a.ts", status: .modified, segments: [])))
    }

    func testADeleteHasNoAlwaysFromTheFirstFrame() throws {
        let payload: [String: Any] = ["agent": "codex", "payload": [
            "hook_event_name": "PermissionRequest", "tool_name": "apply_patch", "cwd": "/w",
            "tool_input": ["command": "*** Begin Patch\n*** Delete File: old.ts\n*** End Patch"],
            "permission_suggestions": [["type": "setMode", "mode": "acceptEdits", "destination": "session"]],
        ]]
        let content = HeldAskCard.request(payload: Array(try JSONSerialization.data(withJSONObject: payload)))
        guard case .fileChange(let f) = content else { return XCTFail("not a change") }
        XCTAssertEqual(f.action, .delete)
        XCTAssertNil(f.alwaysTitle)
    }

    func testTheTooBigListSaysWhatIsFolded() {
        let lock = ChangedFile(path: "package-lock.json", status: .modified, segments: [], fold: .lockfile)
        let plain = ChangedFile(path: "a.ts", status: .modified, segments: [])
        XCTAssertEqual(FileChangeCard.moreLine([plain, lock]), "and 2 more \u{00B7} package-lock.json folded (lockfile)")
    }
}
