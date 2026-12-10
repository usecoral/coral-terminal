import XCTest
@testable import CoralTerminal

/// The shared dotfile file work, in a temp folder only: exact line round trips, what a read refuses, and writes
/// that keep the mode and leave a file alone once it changed.
final class DotfileWriterTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("DotfileWriterTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root {
            let leftovers = FileManager.default.enumerator(atPath: root.path)?.compactMap { $0 as? String }
                .filter { $0.contains(".coral-") } ?? []
            XCTAssertEqual(leftovers, [], "a temp file remained")
            try? FileManager.default.removeItem(at: root)
        }
        try super.tearDownWithError()
    }

    @discardableResult
    private func write(_ text: String, to name: String = "rc") throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func snapshot(_ url: URL) throws -> DotfileWriter.Snapshot {
        guard case .file(let snapshot) = DotfileWriter.snapshot(of: url) else {
            XCTFail("not a file")
            throw XCTSkip("not a file")
        }
        return snapshot
    }

    private func mode(_ url: URL) throws -> Int {
        try (FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private func assertThrows(_ expected: DotfileWriter.Failure, file: StaticString = #filePath, line: UInt = #line,
                              _ body: () throws -> Void) {
        XCTAssertThrowsError(try body(), file: file, line: line) { error in
            XCTAssertEqual(error as? DotfileWriter.Failure, expected, file: file, line: line)
        }
    }

    func testLinesJoinBackToTheExactBytes() {
        for text in ["", "a", "a\n", "a\r\nb\nc", "\n\n", "a\r\n\r\n", "é\u{2022}\n#x", "a\rb\n"] {
            let lines = DotfileWriter.lines(Data(text.utf8))
            XCTAssertEqual(DotfileWriter.join(lines), Array(text.utf8), text)
        }
        let lines = DotfileWriter.lines(Data("a\r\nb\nc".utf8))
        XCTAssertEqual(lines.map(\.text), ["a", "b", "c"])
        XCTAssertEqual(lines.map(\.ending), [Array("\r\n".utf8), Array("\n".utf8), []])
        XCTAssertEqual(DotfileWriter.lineEnding(lines), Array("\r\n".utf8))
        XCTAssertEqual(DotfileWriter.lineEnding(DotfileWriter.lines(Data("x".utf8))), Array("\n".utf8))
    }

    func testSnapshotRefusesWhatIsntAPlainFile() throws {
        let url = try write("export A=1\n")
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        guard case .unsafe = DotfileWriter.snapshot(of: link) else { return XCTFail("followed a symlink") }
        guard case .missing = DotfileWriter.snapshot(of: root.appendingPathComponent("none")) else { return XCTFail() }
        guard case .unsafe = DotfileWriter.snapshot(of: root) else { return XCTFail("read a folder") }
        // A FIFO must not hang the read.
        let fifo = root.appendingPathComponent("fifo")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        guard case .unsafe = DotfileWriter.snapshot(of: fifo) else { return XCTFail("read a FIFO") }
        let big = try write(String(repeating: "x", count: ConnectionsReader.maxDotfileSize + 1), to: "big")
        guard case .unsafe = DotfileWriter.snapshot(of: big) else { return XCTFail("read a big file") }

        XCTAssertTrue(DotfileWriter.isSafe(try snapshot(url).info))
        XCTAssertEqual(Darwin.link(url.path, root.appendingPathComponent("hard").path), 0)
        XCTAssertFalse(DotfileWriter.isSafe(try snapshot(url).info))
        assertThrows(.unsafeFile) { _ = try DotfileWriter.current(url) }
        assertThrows(.changedSinceRead) { _ = try DotfileWriter.current(self.root.appendingPathComponent("none")) }
    }

    func testCommitKeepsTheModeAndRefusesAChangedFile() throws {
        let url = try write("one\n")
        XCTAssertEqual(chmod(url.path, 0o640), 0)
        let first = try snapshot(url)
        try DotfileWriter.commit(Array("two\n".utf8), to: url, like: first.info,
                                 expecting: DotfileWriter.sha256(first.data))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "two\n")
        XCTAssertEqual(try mode(url), 0o640)

        // The read was "one": the file is "two" now, so nothing is written.
        assertThrows(.changedSinceRead) {
            try DotfileWriter.commit(Array("three\n".utf8), to: url, like: first.info,
                                     expecting: DotfileWriter.sha256(first.data))
        }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "two\n")
    }

    func testCommitWritesThroughTheRealPathOnly() throws {
        let target = try write("a\n", to: "target")
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let real = try XCTUnwrap(DotfileWriter.realPath(link))
        XCTAssertEqual(real.lastPathComponent, "target")
        let before = try snapshot(real)
        try DotfileWriter.commit(Array("b\n".utf8), to: real, like: before.info,
                                 expecting: DotfileWriter.sha256(before.data))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), target.path)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "b\n")
        XCTAssertNil(DotfileWriter.realPath(root.appendingPathComponent("none")))
    }

    func testCreateMakesANewFileOnly() throws {
        let url = root.appendingPathComponent("new")
        try DotfileWriter.create(Array("x\n".utf8), at: url, mode: 0o600)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "x\n")
        XCTAssertEqual(try mode(url), 0o600)
        assertThrows(.changedSinceRead) { try DotfileWriter.create(Array("y\n".utf8), at: url, mode: 0o600) }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "x\n")

        // Not even through a dangling symlink.
        let link = root.appendingPathComponent("dangling")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("elsewhere"))
        assertThrows(.changedSinceRead) { try DotfileWriter.create(Array("y\n".utf8), at: link, mode: 0o600) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("elsewhere").path))
    }

    func testPlainParts() {
        func parts(_ line: String, _ name: String, _ syntax: ShellSecretLine.Syntax = .sh) -> [String]? {
            let lines = DotfileWriter.lines(Data(line.utf8))
            return DotfileWriter.plainParts(lines, at: 0, name: name, syntax: syntax).map { [$0.before, $0.after] }
        }
        XCTAssertEqual(parts("export A='x' # c", "A"), ["export A=", " # c"])
        XCTAssertEqual(parts("  set -gx A x", "A", .fish), ["  set -gx A ", ""])
        XCTAssertNil(parts("export A=$(x)", "A"))
        XCTAssertNil(parts("export A=1", "B"))
    }

    func testCanonicalIDs() {
        let id = UUID().uuidString
        XCTAssertEqual(DotfileWriter.canonicalID(id), id)
        XCTAssertNil(DotfileWriter.canonicalID(id.lowercased()))
        XCTAssertNil(DotfileWriter.canonicalID("../x"))
    }

    // MARK: Backups

    private func keep(_ store: DotfileWriter.Backups, path: String, at: Date, kind: String = "settings-save") throws
        -> String {
        let id = UUID().uuidString
        let record = SettingsBackup(id: id, kind: kind, display: "~/rc", realPath: path, at: at, hash: "h")
        try store.keep(Data("secret=1".utf8), record: record, id: id)
        return id
    }

    func testBackupsKeepTwentyPerFileForSevenDays() throws {
        let store = DotfileWriter.Backups(folder: root.appendingPathComponent("backups"))
        let now = Date()
        var ids: [String] = []
        for n in 0..<23 { ids.append(try keep(store, path: "/a", at: now.addingTimeInterval(Double(n)))) }
        let other = try keep(store, path: "/b", at: now, kind: "secret-remove")
        XCTAssertEqual(try mode(store.folder), 0o700)
        XCTAssertEqual(try mode(store.copyURL(other)), 0o600)
        XCTAssertEqual(try mode(store.recordURL(other)), 0o600)

        store.sweep(now: now)
        let kept = store.list(kind: "settings-save", realPath: "/a")
        XCTAssertEqual(kept.count, 20)
        XCTAssertEqual(kept.first?.id, ids.last, "newest first")
        XCTAssertFalse(kept.contains { ids.prefix(3).contains($0.id) }, "the oldest go")
        XCTAssertEqual(store.list(kind: "secret-remove").map(\.id), [other], "counted per file")

        store.sweep(now: now.addingTimeInterval(7 * 24 * 3600 + 30))
        XCTAssertEqual(store.list(kind: "settings-save").count, 0)
        XCTAssertEqual(store.list(kind: "secret-remove").count, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.folder.path), [])
    }

    func testSweepDropsWhatIsNoCopyButLeavesOneBeingKept() throws {
        let folder = root.appendingPathComponent("backups")
        let store = DotfileWriter.Backups(folder: folder)
        let kept = try keep(store, path: "/a", at: Date())
        let fresh = UUID().uuidString + ".bak"
        let stale = UUID().uuidString + ".bak"
        let legacy = "settings-" + UUID().uuidString + ".bak"
        for name in [fresh, stale, legacy, "notes.txt"] { try write("x", to: "backups/" + name) }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)],
                                              ofItemAtPath: folder.appendingPathComponent(stale).path)
        store.sweep()
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)),
                       ["\(kept).json", "\(kept).bak", fresh, "notes.txt"])
        XCTAssertEqual(store.copy(kept, hash: DotfileWriter.sha256(Data("secret=1".utf8))), Data("secret=1".utf8))
        XCTAssertNil(store.copy(kept, hash: "other"), "a copy that doesn't hash right is never read back")
        store.delete(kept)
        XCTAssertFalse(store.hasRecord(kept))
    }
}
