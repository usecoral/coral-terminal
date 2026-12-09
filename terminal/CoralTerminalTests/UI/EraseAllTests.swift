import XCTest
@testable import CoralTerminal

/// Erase all Coral Terminal data (Privacy): what it deletes, what it keeps, links it never follows, defaults.
final class EraseAllTests: XCTestCase {
    private var root: URL!
    private var folder: URL!
    private var locked: URL?
    private var suite: String!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("EraseAllTests-\(UUID().uuidString)")
        folder = root.appendingPathComponent("Coral Terminal", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        suite = "EraseAllTests-\(UUID().uuidString)"
    }

    override func tearDownWithError() throws {
        if let locked { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        try? FileManager.default.removeItem(at: root)
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try super.tearDownWithError()
    }

    private func write(_ name: String, in dir: URL? = nil) throws -> URL {
        let url = (dir ?? folder).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
        return url
    }

    private func erase() -> [URL] {
        EraseAll.erase(folder: folder, defaults: UserDefaults(suiteName: suite)!, domain: suite)
    }

    func testDeletesEverythingInsideAndKeepsTheFolder() throws {
        _ = try write("terminal.sqlite")
        _ = try write("terminal.sqlite-wal")
        _ = try write(".hidden")
        _ = try write("guard/rules.json")
        _ = try write("snapshots/terminal-2026-10-28.sqlite")
        XCTAssertEqual(erase(), [])
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir) && isDir.boolValue)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    /// Shell-file copies can hold secrets, so they go too (user 2026-11-10).
    func testDeletesShellFileCopies() throws {
        _ = try write("backups/\(UUID().uuidString).bak")
        _ = try write("guard/backups/x")
        XCTAssertEqual(try EraseAll.items(in: folder).map(\.lastPathComponent).sorted(), ["backups", "guard"])
        XCTAssertEqual(erase(), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    func testSymlinkIsUnlinkedNotFollowed() throws {
        let outside = try write("precious.txt", in: root)
        let outsideDir = root.appendingPathComponent("outsideDir", isDirectory: true)
        let inner = try write("keep.txt", in: outsideDir)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("dirlink"),
                                                   withDestinationURL: outsideDir)
        XCTAssertEqual(erase(), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: inner.path))
    }

    func testRemovesTheDefaultsDomain() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set("x", forKey: "lastStarts")
        XCTAssertEqual(defaults.string(forKey: "lastStarts"), "x")
        _ = erase()
        XCTAssertNil(UserDefaults(suiteName: suite)?.string(forKey: "lastStarts"))
        XCTAssertNil(UserDefaults.standard.persistentDomain(forName: suite)?["lastStarts"])
    }

    func testReportsWhatItCouldNotDelete() throws {
        let dir = folder.appendingPathComponent("stuck", isDirectory: true)
        _ = try write("inside.txt", in: dir)
        _ = try write("free.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
        locked = dir
        let failed = erase()
        XCTAssertEqual(failed.map(\.lastPathComponent), ["stuck"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("free.txt").path))
    }

    func testMissingFolderHasNothingToDelete() {
        XCTAssertEqual(EraseAll.erase(folder: root.appendingPathComponent("nope"),
                                      defaults: UserDefaults(suiteName: suite)!, domain: suite), [])
    }
}
