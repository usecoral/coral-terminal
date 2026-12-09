import XCTest
@testable import CoralTerminal

/// Coral's editor (T5.18, Figma FE5): the request `coral-edit` leaves, and the script itself run for real against a
/// stand-in for the app, in a scratch folder with a fake `vi`.
final class CoralEditTests: XCTestCase {
    private var dir: URL!
    private var edit: URL { dir.appendingPathComponent("guard/edit") }
    private static let script = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/shell-integration/edit/coral-edit").path

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ce-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: edit, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: edit.path)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("bin"), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: dir.appendingPathComponent("guard/edit-on").path, contents: Data(Self.script.utf8))
        // vi as the fallback: says so and exits 42.
        let vi = dir.appendingPathComponent("bin/vi")
        try "#!/bin/sh\necho fake-vi \"$@\"\nexit 42\n".write(to: vi, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: vi.path)
        try "Add Stripe checkout\n".write(to: dir.appendingPathComponent("COMMIT_EDITMSG"), atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testARequestReads() {
        let session = UUID()
        XCTAssertEqual(EditRequests.parse(Data("1\n\(session.uuidString)\n/x/.git/COMMIT_EDITMSG\n".utf8)),
                       EditRequests.Request(session: session, path: "/x/.git/COMMIT_EDITMSG"))
        XCTAssertNil(EditRequests.parse(Data("2\n\(session.uuidString)\n/x\n".utf8)), "another version")
        XCTAssertNil(EditRequests.parse(Data("1\n\(session.uuidString)\nrelative\n".utf8)))
        XCTAssertNil(EditRequests.parse(Data("1\nnot-a-session\n/x\n".utf8)))
        XCTAssertNil(EditRequests.parse(Data("1\n\(session.uuidString)\n/x\n/y\n".utf8)), "one file only")
        XCTAssertTrue(EditRequests.isID("0123456789abcdef"))
        XCTAssertFalse(EditRequests.isID("../../etc/passwd"))
    }

    /// Runs the script on COMMIT_EDITMSG; `answer` plays the app: it gets the request and returns the word to answer.
    private func run(alive: Bool, answer: ((String) -> String?)?) throws -> (status: Int32, output: String) {
        if alive { FileManager.default.createFile(atPath: edit.appendingPathComponent("alive").path, contents: nil) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [Self.script, "COMMIT_EDITMSG"]
        process.currentDirectoryURL = dir
        process.environment = ["PATH": dir.appendingPathComponent("bin").path + ":/usr/bin:/bin",
                               "HOME": dir.path, "CORAL_TERMINAL_HOOKS": dir.appendingPathComponent("guard").path,
                               "CORAL_TERMINAL_TAB": UUID().uuidString, "TERM_PROGRAM": "CoralTerminal"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        if let answer {
            let deadline = Date().addingTimeInterval(4)
            while Date() < deadline {
                let names = (try? FileManager.default.contentsOfDirectory(atPath: edit.path)) ?? []
                if let name = names.first(where: { $0.hasSuffix(".req") }) {
                    // Taken as the app takes it: a rename.
                    let id = String(name.dropLast(4))
                    let taken = edit.appendingPathComponent(id + ".taken")
                    try FileManager.default.moveItem(at: edit.appendingPathComponent(name), to: taken)
                    let request = try String(contentsOf: taken, encoding: .utf8)
                    FileManager.default.createFile(atPath: edit.appendingPathComponent(id + ".wait").path, contents: nil)
                    if let word = answer(request) {
                        try word.write(to: edit.appendingPathComponent(id + ".done"), atomically: true, encoding: .utf8)
                    }
                    break
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }

    func testDoneHandsBackZeroAndCancelOne() throws {
        var asked = ""
        let done = try run(alive: true) { request in
            asked = request
            return "ok"
        }
        XCTAssertEqual(done.status, 0)
        XCTAssertTrue(asked.hasPrefix("1\n"), asked)
        XCTAssertTrue(asked.hasSuffix("/COMMIT_EDITMSG\n"), "the full path: \(asked)")
        XCTAssertEqual(try run(alive: true) { _ in "cancel" }.status, 1)
    }

    func testNoTabToShowItInRunsVi() throws {
        let result = try run(alive: true) { _ in "fallback" }
        XCTAssertEqual(result.status, 42)
        XCTAssertTrue(result.output.contains("fake-vi COMMIT_EDITMSG"), result.output)
    }

    func testARequestNobodyTakesIsWithdrawnAndRunsVi() throws {
        let result = try run(alive: true, answer: nil)
        XCTAssertEqual(result.status, 42)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: edit.path))?.filter { $0.contains(".req") || $0.contains("withdrawn") }, [])
    }

    func testOutsideACoralTabOrWithTheSettingOffRunsVi() throws {
        try FileManager.default.removeItem(at: dir.appendingPathComponent("guard/edit-on"))
        XCTAssertEqual(try run(alive: true, answer: nil).status, 42)
    }

    func testARequestOpensOnlyTheTabsFilesTempFilesAndGitsOwn() {
        let temps = ["/private/var/folders/ab/T", "/private/tmp"]
        XCTAssertEqual(EditRequests.root(for: "/Users/me/app/notes.md", tabFolder: "/Users/me/app", temps: temps), "/Users/me/app")
        XCTAssertEqual(EditRequests.root(for: "/private/var/folders/ab/T/claude-prompt.md", tabFolder: "/Users/me/app", temps: temps),
                       "/private/var/folders/ab/T")
        XCTAssertEqual(EditRequests.root(for: "/Users/me/main/.git/worktrees/x/COMMIT_EDITMSG", tabFolder: "/Users/me/wt", temps: temps),
                       "/Users/me/main/.git", "a worktree's message is in the main repository")
        XCTAssertNil(EditRequests.root(for: "/Users/me/.ssh/config", tabFolder: "/Users/me/app", temps: temps))
        XCTAssertNil(EditRequests.root(for: "/Users/me/app2/x", tabFolder: "/Users/me/app", temps: temps), "a sibling folder")
    }

    func testCoralNotRunningRunsVi() throws {
        let result = try run(alive: false, answer: nil)
        XCTAssertEqual(result.status, 42)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: edit.path))?.filter { $0.hasSuffix(".req") }, [],
                       "no request left behind")
    }
}
