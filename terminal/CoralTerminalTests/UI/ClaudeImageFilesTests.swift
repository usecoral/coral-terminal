import XCTest
@testable import CoralTerminal

/// Claude Code's own image files (T5.7), looked for in a temp folder laid out as its temp folder is; never the real
/// one.
final class ClaudeImageFilesTests: XCTestCase {
    func testWhetherASessionsImageFolderIsWhereCoralLooks() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "ClaudeImageFilesTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let session = "0e1673a1-c404-46fe-9252-e135a5c76bbb", other = "509fafdb-8514-456b-99e3-897f78f0b562"
        let files = ClaudeImageFiles(base: base)
        XCTAssertFalse(files.hasFolder(session: session), "no base folder at all")
        try FileManager.default.createDirectory(at: base.appending(path: "-Users-me-app/\(session)/images"),
                                                withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: base.appending(path: "-Users-me-app/\(other)"),
                                                withIntermediateDirectories: true)
        XCTAssertTrue(files.hasFolder(session: session))
        XCTAssertFalse(files.hasFolder(session: other), "the session is there, its images folder isn't")
        XCTAssertFalse(files.hasFolder(session: "../\(session)"))
        XCTAssertEqual(files.numbers(session: session), [])
    }

    private var root: URL!
    private var base: URL!
    private let session = "0e1673a1-c404-46fe-9252-e135a5c76bbb"
    private let other = "509fafdb-8514-456b-99e3-897f78f0b562"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "ClaudeImageFilesTests-\(UUID().uuidString)")
        base = root.appending(path: "claude-501")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func write(_ path: String, in folder: URL? = nil) throws -> URL {
        let url = (folder ?? base).appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
        return url
    }

    func testFindsASessionsImagesUnderAnyProjectKey() throws {
        try write("-Users-me-app/\(session)/images/2.png")
        try write("-Users-me-app/\(session)/images/10.png")
        try write("-Users-me-app/\(session)/images/1.jpg")
        try write("-Users-me-app/\(other)/images/1.png")
        try write("-Users-me-web/\(other)/images/3.png")
        let files = ClaudeImageFiles(base: base)
        XCTAssertEqual(files.files(session: session).map(\.number), [1, 2, 10])
        XCTAssertEqual(files.files(session: session).map(\.file.lastPathComponent), ["1.jpg", "2.png", "10.png"])
        XCTAssertEqual(files.file(session: session, number: 10)?.path,
                       base.appending(path: "-Users-me-app/\(session)/images/10.png").path)
        XCTAssertNil(files.file(session: session, number: 3), "another session's number")
        XCTAssertEqual(files.files(session: other).map(\.number), [1, 3], "one session under two keys")
        XCTAssertEqual(files.files(session: "9a68a7c0-3faf-4bc8-b6c5-b8858bddb87f").count, 0)
    }

    func testSkipsWhatIsNotANumberedImageFile() throws {
        let images = "-p/\(session)/images"
        try write("\(images)/1.png")
        try write("\(images)/notes.png")
        try write("\(images)/2.txt")
        try write("\(images)/3")
        try write("\(images)/-4.png")
        try write("\(images)/5.png.tmp")
        try write("\(images)/1234567890.png")
        try FileManager.default.createDirectory(at: base.appending(path: "\(images)/6.png"), withIntermediateDirectories: true)
        let outside = try write("elsewhere.png", in: root)
        try FileManager.default.createSymbolicLink(at: base.appending(path: "\(images)/7.png"), withDestinationURL: outside)
        // Images directly in the session's folder aren't the pasted ones.
        try write("-p/\(session)/8.png")
        XCTAssertEqual(ClaudeImageFiles(base: base).files(session: session).map(\.number), [1])
    }

    func testRefusesSessionIDsThatAreNoUUID() throws {
        try write("-p/\(session)/images/1.png")
        try write("-p/images/1.png")
        let files = ClaudeImageFiles(base: base)
        for id in ["", ".", "..", "../-p", "-p", "\(session)/", "/\(session)", "0e1673a1-c404-46fe-9252-e135a5c76bb",
                   "0e1673a1-c404-46fe-9252-e135a5c76bbbb", "0e1673a1/c404-46fe-9252-e135a5c76bbb",
                   "0e1673a1-c404-46fe-9252-e135a5c76bbg", "0e1673a1c404-46fe-9252-e135a5c76bbb-", "sample"] {
            XCTAssertFalse(ClaudeImageFiles.isSessionID(id), id)
            XCTAssertEqual(files.files(session: id).count, 0, id)
            XCTAssertNil(files.file(session: id, number: 1), id)
        }
        XCTAssertTrue(ClaudeImageFiles.isSessionID(session))
        XCTAssertTrue(ClaudeImageFiles.isSessionID(session.uppercased()))
    }

    func testNothingFromAMissingOrLinkedBaseFolder() throws {
        XCTAssertEqual(ClaudeImageFiles(base: root.appending(path: "none")).files(session: session).count, 0)
        // `/tmp` is anyone's to write in: a link standing where Claude Code's folder should be isn't followed.
        try write("-p/\(session)/images/1.png")
        let link = root.appending(path: "claude-502")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: base)
        XCTAssertEqual(ClaudeImageFiles(base: link).files(session: session).count, 0)
        XCTAssertEqual(ClaudeImageFiles(base: base).files(session: session).count, 1)
    }

    func testTheDefaultFolderIsClaudeCodesOwn() {
        XCTAssertEqual(ClaudeImageFiles.defaultBase(environment: [:], uid: 501).path, "/private/tmp/claude-501")
        XCTAssertEqual(ClaudeImageFiles.defaultBase(environment: ["CLAUDE_CODE_TMPDIR": "/Volumes/fast/tmp"], uid: 502).path,
                       "/Volumes/fast/tmp/claude-502")
        XCTAssertEqual(ClaudeImageFiles.defaultBase(environment: ["CLAUDE_CODE_TMPDIR": ""], uid: 0).path,
                       "/private/tmp/claude-0")
        XCTAssertEqual(ClaudeImageFiles.defaultBase(environment: ["CLAUDE_CODE_TMPDIR": "relative"], uid: 501).path,
                       "/private/tmp/claude-501")
    }
}
