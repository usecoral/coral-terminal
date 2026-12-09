import XCTest
@testable import CoralTerminal

/// The dotfile secret editor, on a temp home and a temp backups folder only: which lines it will touch, the exact
/// bytes it writes, the shell reading the new value back, and remove and put back.
final class ShellSecretsTests: XCTestCase {
    private var root: URL!
    private var home: URL!
    private var backups: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ShellSecretsTests-\(UUID().uuidString)")
        home = root.appendingPathComponent("home", isDirectory: true)
        backups = root.appendingPathComponent("support/backups", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root {
            let leftovers = FileManager.default.enumerator(atPath: root.path)?.compactMap { $0 as? String }
                .filter { $0.contains(".coral-") || $0.hasSuffix(".tmp") } ?? []
            XCTAssertEqual(leftovers, [], "a temp file remained")
            try? FileManager.default.removeItem(at: root)
        }
        try super.tearDownWithError()
    }

    private var secrets: ShellSecrets { ShellSecrets(home: home, backups: backups) }

    @discardableResult
    private func write(_ text: String, to path: String = ".zshrc") throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func text(_ path: String = ".zshrc") throws -> String {
        try String(decoding: Data(contentsOf: home.appendingPathComponent(path)), as: UTF8.self)
    }

    private func editable(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> ShellSecretLine {
        let state = secrets.locate(name)
        guard case .editable(let found) = state else {
            XCTFail("not editable: \(state)", file: file, line: line)
            throw XCTSkip("not editable")
        }
        return found
    }

    private func realPath(_ url: URL) -> String? {
        guard let resolved = realpath(url.path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private func mode(_ url: URL) throws -> Int {
        try (FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private func assertThrows(_ expected: ShellSecretsError, file: StaticString = #filePath, line: UInt = #line,
                              _ body: () throws -> Void) {
        XCTAssertThrowsError(try body(), file: file, line: line) { error in
            XCTAssertEqual(error as? ShellSecretsError, expected, file: file, line: line)
        }
    }

    private func run(_ executable: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": home.path]
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Locate

    func testPlainShLinesAreEditableAndReplaceOnlyTheValue() throws {
        let cases: [(String, String)] = [
            ("export API_KEY='abc'\n", "export API_KEY='new'\n"),
            ("export API_KEY=\"abc\"\n", "export API_KEY='new'\n"),
            ("export API_KEY=sk-1.2/x:y@z+=,%_\n", "export API_KEY='new'\n"),
            ("export API_KEY=abc  # my key\n", "export API_KEY='new'  # my key\n"),
            ("export API_KEY='a b'\\''c'\n", "export API_KEY='new'\n"),
            ("\t  export\tAPI_KEY=abc\r\n", "\t  export\tAPI_KEY='new'\r\n"),
        ]
        for (before, after) in cases {
            let url = try write("# keys\n" + before + "alias ll='ls -l'")
            let line = try editable("API_KEY")
            XCTAssertEqual(line.name, "API_KEY")
            XCTAssertEqual(line.file, url)
            XCTAssertEqual(line.realFile.path, realPath(url))
            XCTAssertEqual(line.display, "~/.zshrc")
            XCTAssertEqual(line.index, 1)
            XCTAssertEqual(line.syntax, .sh)
            XCTAssertEqual(line.fileHash, ShellSecrets.sha256(try Data(contentsOf: url)))
            try secrets.replace(line, with: "new")
            XCTAssertEqual(try text(), "# keys\n" + after + "alias ll='ls -l'", before)
        }
    }

    func testFishLineIsEditable() throws {
        try write("if status is-interactive\n    set -gx OPENAI_API_KEY sk-1 # work\nend\n", to: ".config/fish/config.fish")
        let line = try editable("OPENAI_API_KEY")
        XCTAssertEqual(line.syntax, .fish)
        XCTAssertEqual(line.display, "~/.config/fish/config.fish")
        try secrets.replace(line, with: #"it's a\b"#)
        XCTAssertEqual(try text(".config/fish/config.fish"),
                       "if status is-interactive\n    set -gx OPENAI_API_KEY 'it\\'s a\\\\b' # work\nend\n")
        // Its own output reads back as plain.
        try secrets.replace(try editable("OPENAI_API_KEY"), with: "x")
        XCTAssertEqual(try text(".config/fish/config.fish"),
                       "if status is-interactive\n    set -gx OPENAI_API_KEY 'x' # work\nend\n")
        // Universal keeps its flags.
        try write("set -Ux HF_TOKEN \"hf\"", to: ".config/fish/config.fish")
        try secrets.replace(try editable("HF_TOKEN"), with: "new")
        XCTAssertEqual(try text(".config/fish/config.fish"), "set -Ux HF_TOKEN 'new'")
    }

    func testLinesInsideHereDocumentsQuotesAndContinuationsAreNotExports() throws {
        let original = """
            cat <<EOF
            export API_KEY=in-a-here-document
            EOF
            echo "a quote
            export API_KEY=in-a-quote
            "
            echo one \\
            export API_KEY=continued
            export API_KEY=real

            """
        try write(original)
        let line = try editable("API_KEY")
        XCTAssertEqual(line.index, 8)
        try secrets.replace(line, with: "new")
        XCTAssertEqual(try text(), original.replacingOccurrences(of: "API_KEY=real", with: "API_KEY='new'"))

        let removed = try secrets.remove(try editable("API_KEY"))
        XCTAssertEqual(secrets.locate("API_KEY"), .missing, "the lines left are text, not commands")
        // Put back after another change: the text lines don't count as the secret being back.
        try write(try text() + "echo later\n")
        try secrets.putBack(removed)
        XCTAssertEqual(try editable("API_KEY").index, 8)
    }

    func testMissingName() throws {
        try write("export OTHER_KEY=1\n# export API_KEY=1\nexport API_KEYS=2\n")
        XCTAssertEqual(secrets.locate("API_KEY"), .missing)
    }

    func testTwoLinesAreNotEditable() throws {
        try write("export API_KEY=1\nexport API_KEY=2\n")
        XCTAssertEqual(secrets.locate("API_KEY"),
                       .notEditable(reason: "It's set on more than one line. Change it in ~/.zshrc yourself."))
        try write("export API_KEY=1\n")
        try write("export API_KEY=0\n", to: ".zshenv")
        XCTAssertEqual(secrets.locate("API_KEY"),
                       .notEditable(reason: "It's set on more than one line. Change it in ~/.zshenv yourself."))
    }

    func testOneFileUnderTwoNamesCountsOnce() throws {
        try write("export API_KEY=1\n")
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".bashrc"),
                                                   withDestinationURL: home.appendingPathComponent(".zshrc"))
        XCTAssertEqual(try editable("API_KEY").display, "~/.zshrc")
    }

    func testComplexLinesAreNotEditable() throws {
        let plain = ShellSecretState.notEditable(reason: "It's not a plain export line. Change it in ~/.zshrc yourself.")
        let lines = [
            "export API_KEY=$(security find-generic-password -s api -w)",
            "export API_KEY=1; export B=2",
            "export API_KEY=1 && echo hi",
            "export API_KEY=abc \\\n  def",
            "export API_KEY=\"a$B\"",
            "export API_KEY=\"a\\\"b\"",
            "export API_KEY=\"a`id`\"",
            "export API_KEY='unbalanced",
            "export API_KEY=a b",
            "export API_KEY='a'b",
            "export API_KEY=",
            "export API_KEY=~/key",
            "export API_KEY=1#x",
            "export API_KEY=1 # comment \\",
            "set -gx API_KEY 1",
        ]
        for line in lines {
            try write(line + "\n")
            XCTAssertEqual(secrets.locate("API_KEY"), plain, line)
        }
        // A line a `\` continues is part of the line before: no export of its own.
        try write("echo start \\\nexport API_KEY=1\n")
        XCTAssertEqual(secrets.locate("API_KEY"), .missing)
        let fishPlain = ShellSecretState.notEditable(
            reason: "It's not a plain export line. Change it in ~/.config/fish/config.fish yourself.")
        for line in ["set -gx API_KEY (cat ~/.key)", "set -gx API_KEY a b", "set -x API_KEY $OTHER",
                     "set -gxe API_KEY a", "set -gx API_KEY 'a\\b'", "export API_KEY=1", "set -gx API_KEY \"a\\nb\""] {
            try FileManager.default.removeItem(at: home.appendingPathComponent(".zshrc"))
            try write(line + "\n", to: ".config/fish/config.fish")
            XCTAssertEqual(secrets.locate("API_KEY"), fishPlain, line)
            try write("\n")
        }
    }

    func testHardLinkedFileIsNotEditable() throws {
        let url = try write("export API_KEY=1\n")
        XCTAssertEqual(link(url.path, root.appendingPathComponent("other").path), 0)
        XCTAssertEqual(secrets.locate("API_KEY"), .notEditable(reason: "Coral can't safely write ~/.zshrc."))
    }

    // MARK: Replace

    func testReplacedValueRoundTripsThroughZsh() throws {
        let url = try write("export ZSH=1\nexport API_KEY=old # mine\n")
        let value = #"it's "quoted" $HOME `id` \n \ end  "#
        try secrets.replace(try editable("API_KEY"), with: value)
        let read = try run("/bin/zsh", ["-f", "-c", #"source "$1"; printf %s "$API_KEY""#, "zsh", url.path])
        XCTAssertEqual(read, value)
        let bash = try run("/bin/bash", ["--norc", "-c", #"source "$1"; printf %s "$API_KEY""#, "bash", url.path])
        XCTAssertEqual(bash, value)
        // Its own output reads back as plain, and replaces again.
        try secrets.replace(try editable("API_KEY"), with: "plain")
        XCTAssertEqual(try text(), "export ZSH=1\nexport API_KEY='plain' # mine\n")
    }

    func testReplacedValueRoundTripsThroughFish() throws {
        let fish = "/opt/homebrew/bin/fish"
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: fish), "fish isn't installed")
        let url = try write("set -gx API_KEY old\n", to: ".config/fish/config.fish")
        let value = #"it's "quoted" $HOME (id) \n \ end\\  "#
        try secrets.replace(try editable("API_KEY"), with: value)
        let read = try run(fish, ["--no-config", "-c", #"source $argv[1]; printf %s "$API_KEY""#, url.path])
        XCTAssertEqual(read, value)
    }

    func testSymlinkedDotfileStaysASymlink() throws {
        let target = try write("export API_KEY=1\n", to: "dotfiles/zshrc")
        let link = home.appendingPathComponent(".zshrc")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let line = try editable("API_KEY")
        XCTAssertEqual(line.file, link)
        XCTAssertEqual(line.realFile.lastPathComponent, "zshrc")
        try secrets.replace(line, with: "2")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), target.path)
        XCTAssertEqual(try text("dotfiles/zshrc"), "export API_KEY='2'\n")

        _ = try secrets.remove(try editable("API_KEY"))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), target.path)
        XCTAssertEqual(try text("dotfiles/zshrc"), "")
    }

    func testModeIsKept() throws {
        let url = try write("export API_KEY=1\nexport B=2\n")
        XCTAssertEqual(chmod(url.path, 0o640), 0)
        try secrets.replace(try editable("API_KEY"), with: "2")
        XCTAssertEqual(try mode(url), 0o640)
        XCTAssertEqual(chmod(url.path, 0o664), 0)
        _ = try secrets.remove(try editable("API_KEY"))
        XCTAssertEqual(try mode(url), 0o664)
    }

    func testChangedSinceLocateLeavesTheFileAlone() throws {
        try write("export API_KEY=1\n")
        let line = try editable("API_KEY")
        try write("export API_KEY=1\nexport OTHER=2\n")
        assertThrows(.changedSinceRead) { try secrets.replace(line, with: "x") }
        assertThrows(.changedSinceRead) { _ = try secrets.remove(line) }
        XCTAssertEqual(try text(), "export API_KEY=1\nexport OTHER=2\n")
        XCTAssertEqual(secrets.removed(), [])

        // Same bytes, but `.zshrc` now leads somewhere else.
        try write("export API_KEY=1\n")
        let again = try editable("API_KEY")
        let target = try write("export API_KEY=1\n", to: "elsewhere")
        try FileManager.default.removeItem(at: home.appendingPathComponent(".zshrc"))
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".zshrc"), withDestinationURL: target)
        assertThrows(.changedSinceRead) { try secrets.replace(again, with: "x") }
        XCTAssertEqual(try text("elsewhere"), "export API_KEY=1\n")

        // Gone.
        try FileManager.default.removeItem(at: home.appendingPathComponent(".zshrc"))
        try FileManager.default.removeItem(at: target)
        assertThrows(.changedSinceRead) { try secrets.replace(again, with: "x") }
    }

    func testALineMadeUpByHandIsRefused() throws {
        try write("export API_KEY=$(cat key)\nexport OTHER_KEY=1\n")
        guard case .editable(var line) = secrets.locate("OTHER_KEY") else { return XCTFail() }
        line.name = "API_KEY"
        line.index = 0
        assertThrows(.notEditable("It's not a plain export line. Change it in ~/.zshrc yourself.")) {
            try secrets.replace(line, with: "x")
        }
        line.syntax = .fish
        assertThrows(.changedSinceRead) { try secrets.replace(line, with: "x") }
        XCTAssertEqual(try text(), "export API_KEY=$(cat key)\nexport OTHER_KEY=1\n")
    }

    func testInvalidValues() throws {
        try write("export API_KEY=1\n")
        let line = try editable("API_KEY")
        for value in ["", "a\nb", "a\rb", "a\u{0}b", String(repeating: "x", count: 4097),
                      String(repeating: "é", count: 2049)] {
            assertThrows(.invalidValue) { try secrets.replace(line, with: value) }
        }
        XCTAssertEqual(try text(), "export API_KEY=1\n")
        try secrets.replace(line, with: String(repeating: "x", count: 4096))
        XCTAssertEqual(try text(), "export API_KEY='\(String(repeating: "x", count: 4096))'\n")
    }

    // MARK: Remove and put back

    func testRemoveThenPutBackRestoresExactBytes() throws {
        let original = "# top\r\nexport A_TOKEN='one'\r\nexport B=2"
        try write(original)
        let removed = try secrets.remove(try editable("A_TOKEN"))
        XCTAssertEqual(removed.name, "A_TOKEN")
        XCTAssertEqual(removed.display, "~/.zshrc")
        XCTAssertEqual(removed.lineIndex, 1)
        XCTAssertEqual(try text(), "# top\r\nexport B=2")
        XCTAssertEqual(secrets.locate("A_TOKEN"), .missing)
        XCTAssertEqual(secrets.removed(), [removed])

        try secrets.putBack(removed)
        XCTAssertEqual(try text(), original)
        XCTAssertEqual(secrets.removed(), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backups.path), [])
    }

    func testRemovingTheLastLineKeepsTheFinalLineBreakAsItWas() throws {
        try write("a\nexport A_TOKEN=1")
        let removed = try secrets.remove(try editable("A_TOKEN"))
        XCTAssertEqual(try text(), "a")
        try secrets.putBack(removed)
        XCTAssertEqual(try text(), "a\nexport A_TOKEN=1")

        try write("export A_TOKEN=1\n")
        _ = try secrets.remove(try editable("A_TOKEN"))
        XCTAssertEqual(try text(), "")
    }

    func testPutBackAfterOtherChangesInsertsTheLineAtItsPlace() throws {
        try write("a\nexport A_TOKEN=1 # mine\nb\n")
        let removed = try secrets.remove(try editable("A_TOKEN"))
        try write("a\nb\nc\n")
        try secrets.putBack(removed)
        XCTAssertEqual(try text(), "a\nexport A_TOKEN=1 # mine\nb\nc\n")
        XCTAssertEqual(secrets.removed(), [])

        // Shorter now: at the end, the file still without a final line break.
        try write("a\r\nb\r\nexport A_TOKEN=1")
        let last = try secrets.remove(try editable("A_TOKEN"))
        try write("a")
        try secrets.putBack(last)
        XCTAssertEqual(try text(), "a\nexport A_TOKEN=1")

        try write("a\r\nexport A_TOKEN=1\r\nb\r\n")
        let crlf = try secrets.remove(try editable("A_TOKEN"))
        try write("a\r\nb\r\nc\r\n")
        try secrets.putBack(crlf)
        XCTAssertEqual(try text(), "a\r\nexport A_TOKEN=1\r\nb\r\nc\r\n")
    }

    func testPutBackWhenItIsAlreadyThere() throws {
        try write("export A_TOKEN=1\n")
        let removed = try secrets.remove(try editable("A_TOKEN"))
        try write("export A_TOKEN=2\n")
        assertThrows(.alreadyBack("~/.zshrc")) { try secrets.putBack(removed) }
        XCTAssertEqual(try text(), "export A_TOKEN=2\n")
        XCTAssertEqual(secrets.removed(), [removed])

        secrets.forget(removed)
        XCTAssertEqual(secrets.removed(), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backups.path), [])
        assertThrows(.changedSinceRead) { try secrets.putBack(removed) }
    }

    func testBackupsArePrivate() throws {
        let original = "export A_TOKEN=secret\n"
        try write(original)
        let removed = try secrets.remove(try editable("A_TOKEN"))
        XCTAssertEqual(try mode(backups), 0o700)
        let record = backups.appendingPathComponent("\(removed.id).json")
        let backup = backups.appendingPathComponent("\(removed.id).bak")
        XCTAssertEqual(try mode(record), 0o600)
        XCTAssertEqual(try mode(backup), 0o600)
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), original)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: backups.path)),
                       ["\(removed.id).json", "\(removed.id).bak"])
    }

    func testRemovedIsNewestFirst() throws {
        try write("export A_TOKEN=1\nexport B_TOKEN=2\n")
        let first = try secrets.remove(try editable("A_TOKEN"))
        let second = try secrets.remove(try editable("B_TOKEN"))
        XCTAssertEqual(secrets.removed(), [second, first])
        try secrets.putBack(second)
        try secrets.putBack(first)
        XCTAssertEqual(try text(), "export A_TOKEN=1\nexport B_TOKEN=2\n")
    }

    func testReplaceKeepsACopyTheTerminalSettingsPutBack() async throws {
        let original = "export API_KEY=old-value\n"
        try write(original)
        try secrets.replace(try editable("API_KEY"), with: "new")
        XCTAssertEqual(try text(), "export API_KEY='new'\n")
        XCTAssertEqual(secrets.removed(), [], "a copy, not a removal")
        let settings = ShellSettings(home: home, backups: backups, tmp: root.appendingPathComponent("support/tmp"),
                                     shellPath: "/bin/zsh")
        let last = await settings.lastVersion()
        XCTAssertEqual(last?.kind, "settings-save")
        XCTAssertEqual(last?.hash, ShellSecrets.sha256(Data(original.utf8)))
        try await settings.putBackLastVersion()
        XCTAssertEqual(try text(), original)
    }

    func testRemovedCopiesGoAfterSevenDays() throws {
        try write("export A_TOKEN=1\n")
        let removed = try secrets.remove(try editable("A_TOKEN"))
        let store = DotfileWriter.Backups(folder: backups)
        store.sweep(now: Date().addingTimeInterval(6 * 86_400))
        XCTAssertEqual(secrets.removed(), [removed])
        store.sweep(now: Date().addingTimeInterval(8 * 86_400))
        XCTAssertEqual(secrets.removed(), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backups.path), [])
        assertThrows(.changedSinceRead) { try secrets.putBack(removed) }
    }

    func testIdsThatAreNotOursAreRefused() throws {
        let file = try write("keep")
        var fake = RemovedSecret(id: "../home/.zshrc", name: "A", display: "~/.zshrc", realPath: file.path,
                                 lineIndex: 0, removedAt: Date())
        secrets.forget(fake)
        assertThrows(.changedSinceRead) { try secrets.putBack(fake) }
        fake.id = UUID().uuidString.lowercased()
        assertThrows(.changedSinceRead) { try secrets.putBack(fake) }
        XCTAssertEqual(try text(), "keep")
    }

    func testMessages() {
        XCTAssertEqual(ShellSecretsError.changedSinceRead.message, "It changed since you looked. Check it again.")
        XCTAssertEqual(ShellSecretsError.notEditable("Why.").message, "Why.")
        XCTAssertEqual(ShellSecretsError.unsafeFile("~/.zshrc").message, "Coral can't safely write ~/.zshrc.")
        XCTAssertEqual(ShellSecretsError.invalidValue.message, "One line, up to 4 KB.")
        XCTAssertEqual(ShellSecretsError.alreadyBack("~/.zshrc").message, "It's already back in ~/.zshrc.")
        XCTAssertEqual(ShellSecretsError.failed("the backup").message, "Couldn't save the backup.")
    }
}
