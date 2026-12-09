import XCTest
@testable import CoralTerminal

/// T2.14: the files the app writes for the shells' aliases. The names it takes, what each file carries (read back by
/// a real bash for zsh and bash, whose files are the same below the header; fish isn't installed here, so its file
/// is checked as text), and how the files are written and removed. The live shells are in `ShellIntegrationTests`.
final class CommandAliasesTests: XCTestCase {
    typealias Alias = CommandAliases.Alias
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("CommandAliasesTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    // MARK: Names

    func testNames() {
        for good in ["freeport", "_x", "a1", "dev-up", "db.reset", "A_b-c.d", String(repeating: "a", count: 40)] {
            XCTAssertTrue(CommandAliases.isValidName(good), good)
        }
        for bad in ["", "1up", "-x", ".x", "a b", "a/b", "a$b", "a'b", "a;b", "é", "ünï", "a\nb",
                    String(repeating: "a", count: 41), "cd", "if", "fi", "exit", "source", "alias", "test", "[", ".",
                    "builtin", "command", "type", "kill", "local", "time", "select", "done"] {
            XCTAssertFalse(CommandAliases.isValidName(bad), bad.debugDescription)
        }
    }

    // MARK: Render

    /// The three lists as bash reads them from the file, one NUL-separated line each.
    private func readBack(_ text: String) throws -> [[String]] {
        let file = root.appendingPathComponent("aliases.bash")
        try text.write(to: file, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["--noprofile", "--norc", "-c", """
            IFS= read -r -d '' t < "$1"; eval "$t"
            for a in names dirs bodies; do
              eval 'set -- "${_coral_ti_al_'$a'[@]}"'
              for x in "$@"; do printf '%s\\0' "$x"; done
              printf '\\n'
            done
            """, "bash", file.path]
        process.environment = ["PATH": "/usr/bin:/bin"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).dropLast()
            .map { line in line.split(separator: "\0", omittingEmptySubsequences: false).dropLast().map(String.init) }
    }

    func testZshAndBashCarryTheBodiesQuotedRight() throws {
        let aliases = [
            Alias(name: "greet", command: #"printf '<%s>' "it's" \ "$HOME"  "# + "\n\n"),
            Alias(name: "dev", command: "npm run dev", projectFolder: "/Users/o'brien/my app/"),
            Alias(name: "root", command: "ls", projectFolder: "/"),
        ]
        let zsh = CommandAliases.render(aliases, shell: .zsh)
        let bash = CommandAliases.render(aliases, shell: .bash)
        XCTAssertEqual(zsh, bash)
        XCTAssertEqual(zsh, CommandAliases.render(aliases, shell: .zsh), "deterministic")
        let lists = try readBack(bash)
        XCTAssertEqual(lists.count, 3)
        XCTAssertEqual(lists[0], ["greet", "dev", "root"])
        // A trailing slash goes; "/" is everywhere.
        XCTAssertEqual(lists[1], ["", "/Users/o'brien/my app", ""])
        XCTAssertEqual(lists[2], [
            #"\builtin eval 'printf '\''<%s>'\'' "it'\''s" \ "$HOME" "$@"'"#,
            #"( \builtin cd -- '/Users/o'\''brien/my app' || \builtin exit; \builtin eval 'npm run dev "$@"' )"#,
            #"\builtin eval 'ls "$@"'"#,
        ])
    }

    func testRenderLeavesOutWhatCantRun() throws {
        let aliases = [
            Alias(name: "cd", command: "echo"),
            Alias(name: "bad name", command: "echo"),
            Alias(name: "nul", command: "echo a\0b"),
            Alias(name: "blank", command: "  \n "),
            Alias(name: "rel", command: "make", projectFolder: "projects/x"),
            Alias(name: "nulfolder", command: "make", projectFolder: "/a\0b"),
            Alias(name: "twice", command: "first"),
            Alias(name: "twice", command: "second"),
            Alias(name: "twice", command: "in project", projectFolder: "/p"),
        ]
        let lists = try readBack(CommandAliases.render(aliases, shell: .bash))
        XCTAssertEqual(lists[0], ["twice", "twice"])
        XCTAssertEqual(lists[1], ["", "/p"])
        XCTAssertTrue(lists[2][0].contains("first"))
        // Nothing to carry: empty lists, which clear what an open shell had.
        XCTAssertEqual(try readBack(CommandAliases.render([], shell: .bash)), [[], [], []])
    }

    func testFish() {
        XCTAssertEqual(CommandAliases.fishQuote(#"a'b\c"#), #"'a\'b\\c'"#)
        let text = CommandAliases.render([
            Alias(name: "greet", command: #"echo "it's""#),
            Alias(name: "dev", command: "npm run dev", projectFolder: "/Users/o'brien/my app"),
        ], shell: .fish)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        XCTAssertTrue(lines[0].hasPrefix("# "))
        XCTAssertEqual(lines[1], "set -g __coral_terminal_al_names 'greet' 'dev'")
        XCTAssertEqual(lines[2], #"set -g __coral_terminal_al_dirs '' '/Users/o\'brien/my app'"#)
        XCTAssertTrue(lines[3].hasPrefix(#"set -g __coral_terminal_al_bodies 'eval \'echo "it\\\'s"\' (string escape -- $argv)' "#),
                      String(lines[3]))
        XCTAssertTrue(text.contains(#"if not builtin cd -- \'/Users/o\\\'brien/my app\'"#), text)
        XCTAssertTrue(text.contains("return $__coral_status'\n"), text)
        XCTAssertEqual(CommandAliases.render([], shell: .fish).split(separator: "\n").dropFirst(),
                       ["set -g __coral_terminal_al_names", "set -g __coral_terminal_al_dirs",
                        "set -g __coral_terminal_al_bodies"])
    }

    // MARK: Write

    private func mode(_ url: URL) throws -> Int {
        try (FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    func testWritesPrivateFilesAndRemovesThemWhenNoneAreLeft() throws {
        let folder = root.appendingPathComponent("new/guard")
        let aliases = [Alias(name: "up", command: "docker compose up")]
        try CommandAliases.write(aliases, to: folder)
        XCTAssertEqual(try mode(folder), 0o700)
        for shell in CommandAliases.Shell.allCases {
            let url = folder.appendingPathComponent(shell.fileName)
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), CommandAliases.render(aliases, shell: shell))
            XCTAssertEqual(try mode(url), 0o600)
        }
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)),
                       ["aliases.zsh", "aliases.bash", "aliases.fish"])
        // The same text again leaves the file as it is (its inode would change with a rewrite).
        let zsh = folder.appendingPathComponent("aliases.zsh")
        let before = try FileManager.default.attributesOfItem(atPath: zsh.path)[.systemFileNumber] as? NSNumber
        try CommandAliases.write(aliases, to: folder)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: zsh.path)[.systemFileNumber] as? NSNumber, before)
        // Only invalid ones left counts as none.
        try CommandAliases.write([Alias(name: "cd", command: "x")], to: folder)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        // No folder and nothing to write: no folder made.
        let none = root.appendingPathComponent("none")
        try CommandAliases.write([], to: none)
        XCTAssertFalse(FileManager.default.fileExists(atPath: none.path))
    }

    func testRefusesAFileThatIsASymlink() throws {
        let folder = root.appendingPathComponent("guard")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = root.appendingPathComponent("elsewhere")
        try Data("keep".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("aliases.zsh"), withDestinationURL: target)
        XCTAssertThrowsError(try CommandAliases.write([Alias(name: "up", command: "x")], to: folder))
        XCTAssertThrowsError(try CommandAliases.write([], to: folder))
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "keep")
    }
}
