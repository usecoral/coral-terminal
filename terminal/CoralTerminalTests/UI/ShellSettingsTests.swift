import XCTest
@testable import CoralTerminal

/// The terminal settings model, on a temp home, a temp backups folder and a temp check folder only: which lines
/// become entries, the masked text, the exact bytes each edit writes (read back by the shell itself), the text
/// view's save with its syntax check, and putting the last version back.
final class ShellSettingsTests: XCTestCase {
    private var root: URL!
    private var home: URL!
    private var backups: URL!
    private var tmp: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ShellSettingsTests-\(UUID().uuidString)")
        home = root.appendingPathComponent("home", isDirectory: true)
        backups = root.appendingPathComponent("support/backups", isDirectory: true)
        tmp = root.appendingPathComponent("support/tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root {
            let leftovers = FileManager.default.enumerator(atPath: root.path)?.compactMap { $0 as? String }
                .filter { $0.contains(".coral-") || $0.hasSuffix(".tmp") || $0.contains("check-") } ?? []
            XCTAssertEqual(leftovers, [], "a temp file remained")
            try? FileManager.default.removeItem(at: root)
        }
        try super.tearDownWithError()
    }

    private func settings(_ shell: String? = "/bin/zsh") -> ShellSettings {
        ShellSettings(home: home, backups: backups, tmp: tmp, shellPath: shell)
    }

    private var bullets: String { ShellSettings.bullets }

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

    private func mode(_ url: URL) throws -> Int {
        try (FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private func assertThrows(_ expected: ShellSettingsError, file: StaticString = #filePath, line: UInt = #line,
                              _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("no error", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? ShellSettingsError, expected, file: file, line: line)
        }
    }

    private func entry(_ snapshot: ShellSettingsSnapshot, _ name: String,
                       file: StaticString = #filePath, line: UInt = #line) throws -> ShellSettingEntry {
        guard let found = snapshot.entries.first(where: { $0.name == name }) else {
            XCTFail("no entry \(name)", file: file, line: line)
            throw XCTSkip("no entry")
        }
        return found
    }

    /// `script` run by `zsh -f` after sourcing the settings file, with the temp home; its output without the
    /// final line break.
    private func zsh(_ script: String, file: String = ".zshrc") throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-f", "-c", #"source "$1"; "# + script, "zsh", home.appendingPathComponent(file).path]
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": home.path]
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        var text = String(decoding: data, as: UTF8.self)
        if text.hasSuffix("\n") { text.removeLast() }
        return text
    }

    private func backupCount() -> Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: backups.path)) ?? []).filter { $0.hasSuffix(".bak") }.count
    }

    // MARK: Which file

    func testWhichFileFollowsTheLoginShell() async throws {
        XCTAssertEqual(settings("/bin/zsh").target?.file, home.appendingPathComponent(".zshrc"))
        XCTAssertEqual(settings("/bin/zsh").target?.kind, .zsh)
        // bash runs as a login shell: the first of ~/.bash_profile, ~/.bash_login, ~/.profile; else a new
        // ~/.bash_profile. Never ~/.bashrc.
        try write("", to: ".bashrc")
        XCTAssertEqual(settings("/opt/homebrew/bin/bash").target?.file, home.appendingPathComponent(".bash_profile"))
        XCTAssertEqual(settings("/bin/bash").target?.kind, .bash)
        try write("", to: ".profile")
        XCTAssertEqual(settings("/bin/bash").target?.file, home.appendingPathComponent(".profile"))
        try write("", to: ".bash_login")
        XCTAssertEqual(settings("/bin/bash").target?.file, home.appendingPathComponent(".bash_login"))
        try write("", to: ".bash_profile")
        XCTAssertEqual(settings("/bin/bash").target?.file, home.appendingPathComponent(".bash_profile"))
        XCTAssertEqual(settings("/opt/homebrew/bin/fish").target?.file,
                       home.appendingPathComponent(".config/fish/config.fish"))
        XCTAssertEqual(settings("/opt/homebrew/bin/fish").target?.kind, .fish)

        for shell in ["/bin/tcsh", "/usr/bin/nu", nil] {
            XCTAssertNil(settings(shell).target)
            await assertThrows(.unsupportedShell) { _ = try await settings(shell).read() }
        }
        XCTAssertEqual(ShellSettingsError.unsupportedShell.message, "Coral can't edit this terminal's settings yet.")
    }

    // MARK: Parse

    func testParsesEveryShForm() async throws {
        try write("""
            # top
            export OPENAI_API_KEY='sk-live-123456789'
            export EDITOR=vim  # editor
            export NODE_ENV="development"
            export PATH="$HOME/.local/bin:$PATH"
            export PATH="/opt/homebrew/bin:$PATH"
            export PATH=$PATH:/usr/local/go/bin
            path+=("$HOME/go/bin")
            path=(/opt/tools $path)

            alias gs='git status'
            alias ll="ls -la"
            alias k=kubectl
            alias bad='a'; echo
            export A_KEY=$(security find-generic-password -w)
            eval "$(brew shellenv)"
            export PATH="$HOME/a:$HOME/b:$PATH"
            """)
        let snapshot = try await settings().read()
        XCTAssertTrue(snapshot.exists)
        XCTAssertEqual(snapshot.display, "~/.zshrc")
        XCTAssertEqual(snapshot.syntax, .sh)
        XCTAssertEqual(snapshot.fileHash, DotfileWriter.sha256(try Data(contentsOf: home.appendingPathComponent(".zshrc"))))
        XCTAssertEqual(snapshot.secrets, [ShellSettingEntry(kind: .secret, name: "OPENAI_API_KEY", value: nil, index: 1,
                                                            editable: true)])
        XCTAssertEqual(snapshot.settings.map { "\($0.name)=\($0.value ?? "")" }, ["EDITOR=vim", "NODE_ENV=development"])
        XCTAssertEqual(snapshot.folders.map(\.name),
                       ["~/.local/bin", "/opt/homebrew/bin", "/usr/local/go/bin", "~/go/bin", "/opt/tools"])
        XCTAssertEqual(snapshot.folders.map(\.value), snapshot.folders.map(\.name))
        XCTAssertEqual(snapshot.shortcuts.map { "\($0.name)=\($0.value ?? "")" },
                       ["gs=git status", "ll=ls -la", "k=kubectl"])
        // alias bad, export A_KEY, eval and the two-folder PATH line.
        XCTAssertEqual(snapshot.otherLines, 4)
    }

    func testPathArraysAreZshOnly() async throws {
        try write("path+=(/opt/x)\nexport PATH=\"/opt/y:$PATH\"\n", to: ".bash_profile")
        let snapshot = try await settings("/bin/bash").read()
        XCTAssertEqual(snapshot.folders.map(\.name), ["/opt/y"])
        XCTAssertEqual(snapshot.otherLines, 1)
    }

    func testParsesEveryFishForm() async throws {
        try write("""
            set -gx OPENAI_API_KEY 'sk-fish-123456789'
            set -gx EDITOR nvim
            set -gx PATH $PATH /x
            alias gs 'git status'
            alias ll='ls -la'
            abbr -a gco git checkout
            abbr --add gp 'git push' # push
            fish_add_path ~/.local/bin
            fish_add_path /opt/homebrew/bin
            fish_add_path -m "$HOME/my tools"
            if status is-interactive
                set -gx GH_TOKEN (gh auth token)
            end
            """, to: ".config/fish/config.fish")
        let snapshot = try await settings("/opt/homebrew/bin/fish").read()
        XCTAssertEqual(snapshot.display, "~/.config/fish/config.fish")
        XCTAssertEqual(snapshot.syntax, .fish)
        XCTAssertEqual(snapshot.secrets.map(\.name), ["OPENAI_API_KEY"])
        XCTAssertEqual(snapshot.secrets.map(\.value), [nil])
        XCTAssertEqual(snapshot.settings.map { "\($0.name)=\($0.value ?? "")" }, ["EDITOR=nvim"])
        XCTAssertEqual(snapshot.shortcuts.map { "\($0.name)=\($0.value ?? "")" },
                       ["gs=git status", "ll=ls -la", "gco=git checkout", "gp=git push"])
        XCTAssertEqual(snapshot.folders.map(\.name), ["~/.local/bin", "/opt/homebrew/bin", "~/my tools"])
        // set PATH, if, set GH_TOKEN, end.
        XCTAssertEqual(snapshot.otherLines, 4)
        XCTAssertFalse(snapshot.maskedText.contains("sk-fish-123456789"))
    }

    func testLinesInsideQuotesOrHereDocumentsAreNeverEntries() async throws {
        try write("""
            cat <<EOF > /dev/null
            export IN_HEREDOC=1
            EOF
            echo 'multi
            export IN_QUOTE=1
            '
            echo start \\
            export CONTINUED=1

            # a comment
            export AFTER=1
            """)
        let snapshot = try await settings().read()
        XCTAssertEqual(snapshot.settings.map(\.name), ["AFTER"])
        XCTAssertEqual(snapshot.otherLines, 8)
    }

    func testOtherLinesSkipBlanksAndComments() async throws {
        try write("# one\n\n   # two\n\t\nsetopt AUTO_CD\nexport EDITOR=vim\n")
        let snapshot = try await settings().read()
        XCTAssertEqual(snapshot.otherLines, 1)
        XCTAssertEqual(snapshot.settings.count, 1)
    }

    func testTheSameNameTwiceIsNotEditable() async throws {
        try write("export EDITOR=vim\nexport EDITOR=code\nalias gs='git status'\nexport A_KEY=1\nexport A_KEY=$(x)\n")
        let snapshot = try await settings().read()
        XCTAssertEqual(snapshot.settings.map(\.editable), [false, false])
        XCTAssertEqual(snapshot.shortcuts.map(\.editable), [true])
        XCTAssertEqual(snapshot.secrets.map(\.editable), [false])
        await assertThrows(.setTwice) { try await settings().setValue(snapshot.settings[0], to: "x", in: snapshot) }
        // Removing one of them is fine.
        try await settings().remove(snapshot.settings[0], in: snapshot)
        XCTAssertEqual(try text(), "export EDITOR=code\nalias gs='git status'\nexport A_KEY=1\nexport A_KEY=$(x)\n")
    }

    func testMissingFileReadsEmpty() async throws {
        let snapshot = try await settings().read()
        XCTAssertFalse(snapshot.exists)
        XCTAssertEqual(snapshot.fileHash, "")
        XCTAssertEqual(snapshot.entries, [])
        XCTAssertEqual(snapshot.maskedText, "")
        XCTAssertNil(snapshot.realFile)
    }

    func testUnsafeFilesAreRefused() async throws {
        let url = try write("export EDITOR=vim\n")
        XCTAssertEqual(link(url.path, root.appendingPathComponent("other").path), 0)
        await assertThrows(.unsafeFile("~/.zshrc")) { _ = try await settings().read() }
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: home.appendingPathComponent("nowhere"))
        await assertThrows(.unsafeFile("~/.zshrc")) { _ = try await settings().read() }
        try FileManager.default.removeItem(at: url)
        try Data([0x65, 0xff, 0x0a]).write(to: url)
        await assertThrows(.unsafeFile("~/.zshrc")) { _ = try await settings().read() }
    }

    // MARK: Masking

    func testMaskedTextNeverHoldsAValue() async throws {
        let values = ["sk-live-123456789", "a b'c d long one", "hf_plain_9876543", "inline-token-555", "shrt5"]
        try write("""
            export OPENAI_API_KEY='sk-live-123456789'
            export B_SECRET='a b'\\''c d long one'
            export HF_TOKEN=hf_plain_9876543 # hf_plain_9876543 again
            export S_KEY=shrt5
            echo sk-live-123456789 | pbcopy
            export A_KEY=$(cat ~/.key)
            export C_TOKEN=inline-token-555; echo hi
            GH_TOKEN="inline-token-555"
            export EDITOR=vim
            """)
        let snapshot = try await settings().read()
        XCTAssertEqual(snapshot.secrets.map(\.name), ["OPENAI_API_KEY", "B_SECRET", "HF_TOKEN", "S_KEY"])
        XCTAssertTrue(snapshot.secrets.allSatisfy { $0.value == nil })
        for value in values {
            XCTAssertFalse(snapshot.maskedText.contains(value), value)
            XCTAssertFalse(String(describing: snapshot).contains(value), value)
        }
        XCTAssertEqual(snapshot.maskedText, """
            export OPENAI_API_KEY=\(bullets)
            export B_SECRET=\(bullets)
            export HF_TOKEN=\(bullets) # \(bullets) again
            export S_KEY=\(bullets)
            echo \(bullets) | pbcopy
            export A_KEY=$(cat ~/.key)
            export C_TOKEN=\(bullets); echo hi
            GH_TOKEN=\(bullets)
            export EDITOR=vim
            """)
        XCTAssertEqual("••••••••", bullets)
        XCTAssertEqual(bullets.unicodeScalars.map(\.value), Array(repeating: 0x2022, count: 8))
    }

    func testMaskedTextKeepsLineEndings() async throws {
        try write("export A_KEY=1\r\nexport EDITOR=vim\r\n# x")
        let snapshot = try await settings().read()
        XCTAssertEqual(snapshot.maskedText, "export A_KEY=\(bullets)\r\nexport EDITOR=vim\r\n# x")
    }

    // MARK: Set a value

    func testSetValueRoundTripsThroughZsh() async throws {
        try write("""
            export API_KEY=old # mine
            export EDITOR=vim
            alias gs='git status'
            export PATH="$HOME/.local/bin:$PATH"
            path+=(/opt/old)

            """)
        let secret = #"it's "quoted" $HOME `id` \n \ end  "#
        let setting = "a b'c"
        let command = #"echo "it's" $HOME | tr a b; ls 'x y'"#
        let folder = #"~/my "odd" $dir `x` \ end"#
        var snapshot = try await settings().read()
        try await settings().setValue(try entry(snapshot, "API_KEY"), to: secret, in: snapshot)
        snapshot = try await settings().read()
        try await settings().setValue(try entry(snapshot, "EDITOR"), to: setting, in: snapshot)
        snapshot = try await settings().read()
        try await settings().setValue(try entry(snapshot, "gs"), to: command, in: snapshot)
        snapshot = try await settings().read()
        try await settings().setValue(try entry(snapshot, "~/.local/bin"), to: folder, in: snapshot)
        snapshot = try await settings().read()
        try await settings().setValue(try entry(snapshot, "/opt/old"), to: "/opt/new tools", in: snapshot)

        XCTAssertEqual(try zsh(#"print -r -- "$API_KEY""#), secret)
        XCTAssertEqual(try zsh(#"print -r -- "$EDITOR""#), setting)
        XCTAssertEqual(try zsh(#"print -r -- "${aliases[gs]}""#), command)
        XCTAssertEqual(try zsh("alias gs"), "gs=" + #"'echo "it'\''s" $HOME | tr a b; ls '\''x y'\'"#)
        XCTAssertEqual(try zsh(#"print -r -- "${path[1]}""#), home.path + #"/my "odd" $dir `x` \ end"#)
        XCTAssertEqual(try zsh(#"print -r -- "${path[-1]}""#), "/opt/new tools")
        XCTAssertTrue(try text().hasPrefix("export API_KEY='"))
        XCTAssertTrue(try text().contains("' # mine\n"))
        XCTAssertTrue(try text().contains(#"export PATH="$HOME/my \"odd\" \$dir \`x\` \\ end:$PATH""#))

        // Each reads back as the same entry, the secret still without a value.
        snapshot = try await settings().read()
        XCTAssertEqual(snapshot.secrets.map(\.name), ["API_KEY"])
        XCTAssertEqual(snapshot.settings.first?.value, setting)
        XCTAssertEqual(snapshot.shortcuts.first?.value, command)
        XCTAssertEqual(snapshot.folders.map(\.name), [#"~/my "odd" $dir `x` \ end"#, "/opt/new tools"])
        XCTAssertFalse(snapshot.maskedText.contains("quoted"))
    }

    func testSetValueInFish() async throws {
        try write("set -gx A_TOKEN old\nalias gs 'git status'\nfish_add_path /opt/x\nabbr -a gco git checkout\n",
                  to: ".config/fish/config.fish")
        let fish = settings("/opt/homebrew/bin/fish")
        var snapshot = try await fish.read()
        try await fish.setValue(try entry(snapshot, "A_TOKEN"), to: #"it's \"#, in: snapshot)
        snapshot = try await fish.read()
        try await fish.setValue(try entry(snapshot, "gs"), to: "git status -s", in: snapshot)
        snapshot = try await fish.read()
        try await fish.setValue(try entry(snapshot, "/opt/x"), to: home.path + "/bin", in: snapshot)
        snapshot = try await fish.read()
        try await fish.setValue(try entry(snapshot, "gco"), to: "git switch", in: snapshot)
        XCTAssertEqual(try text(".config/fish/config.fish"), """
            set -gx A_TOKEN 'it\\'s \\\\'
            alias gs 'git status -s'
            fish_add_path ~/bin
            abbr -a gco 'git switch'

            """)
        snapshot = try await fish.read()
        try await fish.setValue(try entry(snapshot, "~/bin"), to: "~/a b", in: snapshot)
        XCTAssertTrue(try text(".config/fish/config.fish").contains("fish_add_path \"$HOME/a b\"\n"))
    }

    func testInvalidValuesAndNames() async throws {
        try write("export EDITOR=vim\nexport PATH=\"/opt/x:$PATH\"\n")
        let snapshot = try await settings().read()
        let editor = try entry(snapshot, "EDITOR")
        for value in ["", "a\nb", "a\rb", String(repeating: "x", count: 4097)] {
            await assertThrows(.invalidValue) { try await settings().setValue(editor, to: value, in: snapshot) }
        }
        let folder = try entry(snapshot, "/opt/x")
        for value in ["relative/bin", "/a:/b", "~user/bin", "$HOME/bin", ""] {
            await assertThrows(.invalidValue) { try await settings().setValue(folder, to: value, in: snapshot) }
        }
        for (kind, name) in [(ShellSettingEntry.Kind.secret, "1A"), (.setting, "A-B"), (.setting, "PATH"),
                             (.shortcut, "-x"), (.shortcut, "a b"), (.shortcut, ""), (.folder, "bin"),
                             (.folder, "/a\nb")] {
            await assertThrows(.invalidName) { try await settings().add(kind, name: name, value: "v", in: snapshot) }
        }
        XCTAssertEqual(try text(), "export EDITOR=vim\nexport PATH=\"/opt/x:$PATH\"\n")
        XCTAssertEqual(backupCount(), 0)
    }

    // MARK: Add and remove

    func testAddMakesCoralsBlockOnceThenReusesIt() async throws {
        try write("setopt AUTO_CD")
        var snapshot = try await settings().read()
        let line = try await settings().add(.secret, name: "OPENAI_API_KEY", value: "sk-1234567890", in: snapshot)
        XCTAssertEqual(line, "export OPENAI_API_KEY=\(bullets)")
        XCTAssertEqual(try text(), "setopt AUTO_CD\n\n# Added by Coral Terminal\nexport OPENAI_API_KEY='sk-1234567890'\n")

        try write(try text() + "\nexport LATER=1\n")
        snapshot = try await settings().read()
        let shortcut = try await settings().add(.shortcut, name: "gs", value: "git status", in: snapshot)
        XCTAssertEqual(shortcut, "alias gs='git status'")
        snapshot = try await settings().read()
        let folder = try await settings().add(.folder, name: "~/.local/bin", value: "", in: snapshot)
        XCTAssertEqual(folder, #"export PATH="$HOME/.local/bin:$PATH""#)
        snapshot = try await settings().read()
        try await settings().add(.setting, name: "EDITOR", value: "code", in: snapshot)
        XCTAssertEqual(try text(), """
            setopt AUTO_CD

            # Added by Coral Terminal
            export OPENAI_API_KEY='sk-1234567890'
            alias gs='git status'
            export PATH="$HOME/.local/bin:$PATH"
            export EDITOR='code'

            export LATER=1

            """)
        XCTAssertEqual(try zsh(#"print -r -- "${path[1]}""#), home.path + "/.local/bin")

        snapshot = try await settings().read()
        await assertThrows(.exists("OPENAI_API_KEY")) {
            try await settings().add(.secret, name: "OPENAI_API_KEY", value: "x", in: snapshot)
        }
        await assertThrows(.exists("EDITOR")) { try await settings().add(.secret, name: "EDITOR", value: "x", in: snapshot) }
        await assertThrows(.exists("gs")) { try await settings().add(.shortcut, name: "gs", value: "x", in: snapshot) }
        await assertThrows(.exists("~/.local/bin")) {
            try await settings().add(.folder, name: self.home.path + "/.local/bin/", value: "", in: snapshot)
        }
        XCTAssertEqual(ShellSettingsError.exists("gs").message, "gs is already there. Edit it instead.")
    }

    func testAddKeepsCRLFAndAddsNoSecondBlankLine() async throws {
        try write("a\r\n\r\n")
        let snapshot = try await settings().read()
        try await settings().add(.setting, name: "EDITOR", value: "vim", in: snapshot)
        XCTAssertEqual(try text(), "a\r\n\r\n# Added by Coral Terminal\r\nexport EDITOR='vim'\r\n")
    }

    func testAddCreatesAMissingFile() async throws {
        let snapshot = try await settings().read()
        try await settings().add(.setting, name: "EDITOR", value: "vim", in: snapshot)
        let url = home.appendingPathComponent(".zshrc")
        XCTAssertEqual(try text(), "# Added by Coral Terminal\nexport EDITOR='vim'\n")
        XCTAssertEqual(try mode(url), 0o600)
        XCTAssertEqual(backupCount(), 0)
        // The old snapshot (no file) is stale now.
        await assertThrows(.changedSinceRead) {
            try await settings().add(.setting, name: "PAGER", value: "less", in: snapshot)
        }

        let fish = settings("/opt/homebrew/bin/fish")
        try await fish.add(.folder, name: "/opt/homebrew/bin", value: "", in: try await fish.read())
        let config = home.appendingPathComponent(".config/fish/config.fish")
        XCTAssertEqual(try text(".config/fish/config.fish"), "# Added by Coral Terminal\nfish_add_path /opt/homebrew/bin\n")
        XCTAssertEqual(try mode(config), 0o600)
        XCTAssertEqual(try mode(config.deletingLastPathComponent()), 0o700)
        XCTAssertEqual(try mode(home.appendingPathComponent(".config")), 0o700)
    }

    func testFishAddLines() async throws {
        let fish = settings("/opt/homebrew/bin/fish")
        var snapshot = try await fish.read()
        try await fish.add(.secret, name: "A_TOKEN", value: "it's", in: snapshot)
        snapshot = try await fish.read()
        try await fish.add(.shortcut, name: "gs", value: "git status", in: snapshot)
        snapshot = try await fish.read()
        try await fish.add(.folder, name: "~/.local/bin", value: "", in: snapshot)
        XCTAssertEqual(try text(".config/fish/config.fish"), """
            # Added by Coral Terminal
            set -gx A_TOKEN 'it\\'s'
            alias gs 'git status'
            fish_add_path ~/.local/bin

            """)
        snapshot = try await fish.read()
        XCTAssertEqual(snapshot.secrets.map(\.name), ["A_TOKEN"])
        XCTAssertEqual(snapshot.shortcuts.map(\.name), ["gs"])
        XCTAssertEqual(snapshot.folders.map(\.name), ["~/.local/bin"])
        XCTAssertEqual(snapshot.maskedText, "# Added by Coral Terminal\nset -gx A_TOKEN \(bullets)\n"
                       + "alias gs 'git status'\nfish_add_path ~/.local/bin\n")
    }

    func testPreviewLine() {
        let home = URL(fileURLWithPath: "/Users/me")
        func preview(_ kind: ShellSettingEntry.Kind, _ name: String, _ value: String,
                     _ syntax: ShellSecretLine.Syntax = .sh) -> String {
            ShellSettings.previewLine(kind: kind, name: name, value: value, syntax: syntax, home: home)
        }
        XCTAssertEqual(preview(.secret, "OPENAI_API_KEY", "sk-123"), "export OPENAI_API_KEY=\(bullets)")
        XCTAssertEqual(preview(.secret, "OPENAI_API_KEY", ""), "export OPENAI_API_KEY=\(bullets)")
        XCTAssertEqual(preview(.secret, "A_KEY", "a b", .fish), "set -gx A_KEY \(bullets)")
        XCTAssertEqual(preview(.setting, "EDITOR", "it's"), #"export EDITOR='it'\''s'"#)
        XCTAssertEqual(preview(.shortcut, "gs", "git status"), "alias gs='git status'")
        XCTAssertEqual(preview(.shortcut, "gs", "git status", .fish), "alias gs 'git status'")
        XCTAssertEqual(preview(.folder, "/Users/me/bin", ""), #"export PATH="$HOME/bin:$PATH""#)
        XCTAssertEqual(preview(.folder, "/opt/x y", "", .fish), #"fish_add_path "/opt/x y""#)
        XCTAssertFalse(preview(.secret, "A_KEY", "sk-12345678").contains("sk-"))
    }

    func testRemove() async throws {
        try write("a\nalias gs='git status'\nexport A_TOKEN=1")
        var snapshot = try await settings().read()
        try await settings().remove(try entry(snapshot, "gs"), in: snapshot)
        XCTAssertEqual(try text(), "a\nexport A_TOKEN=1")
        snapshot = try await settings().read()
        try await settings().remove(try entry(snapshot, "A_TOKEN"), in: snapshot)
        XCTAssertEqual(try text(), "a")
        XCTAssertEqual(backupCount(), 2)
    }

    // MARK: Text

    func testSaveTextRestoresHiddenLinesExactly() async throws {
        let original = "export A_KEY='sk-123456789'\r\necho sk-123456789\r\nexport B_TOKEN=one\r\nexport B_TOKEN=two\r\n"
        try write(original)
        var snapshot = try await settings().read()
        // Unchanged: nothing written.
        try await settings().saveText(snapshot.maskedText, basedOn: snapshot)
        XCTAssertEqual(try text(), original)
        XCTAssertEqual(backupCount(), 0)

        // A new line; every hidden line back as it was, the two B_TOKEN lines in their order.
        try await settings().saveText(snapshot.maskedText + "export EDITOR=vim\r\n", basedOn: snapshot)
        XCTAssertEqual(try text(), original + "export EDITOR=vim\r\n")
        XCTAssertEqual(backupCount(), 1)

        // A hidden line moved and one deleted.
        snapshot = try await settings().read()
        let lines = snapshot.maskedText.components(separatedBy: "\r\n")
        try await settings().saveText([lines[4], lines[0], ""].joined(separator: "\r\n"), basedOn: snapshot)
        XCTAssertEqual(try text(), "export EDITOR=vim\r\nexport A_KEY='sk-123456789'\r\n")
    }

    func testSaveTextRefusesAChangedHiddenLine() async throws {
        let original = "export A_KEY='sk-123456789'\nexport EDITOR=vim\n"
        try write(original)
        let snapshot = try await settings().read()
        for edited in ["export A_KEY=\(bullets)x\nexport EDITOR=vim\n",
                       "export B_KEY=\(bullets)\nexport EDITOR=vim\n",
                       "export A_KEY=\(bullets)\nexport EDITOR=\(bullets)\n",
                       snapshot.maskedText + snapshot.maskedText.replacingOccurrences(of: "A_KEY", with: "C_KEY")] {
            await assertThrows(.hiddenValueChanged) { try await settings().saveText(edited, basedOn: snapshot) }
        }
        XCTAssertEqual(try text(), original)
        XCTAssertEqual(ShellSettingsError.hiddenValueChanged.message, "A hidden value was changed. Use Edit for secrets.")
        // Duplicating a hidden line keeps its real value.
        try await settings().saveText(snapshot.maskedText + "export A_KEY=\(bullets)\n", basedOn: snapshot)
        XCTAssertEqual(try text(), original + "export A_KEY='sk-123456789'\n")
    }

    func testTwoLinesThatHideTheSameWayStayApart() async throws {
        let original = "export OPENAI_API_KEY=first-value-1\necho x\nexport OPENAI_API_KEY=second-value-2\n"
        func masked() async throws -> (ShellSettingsSnapshot, [String]) {
            try write(original)
            let snapshot = try await settings().read()
            return (snapshot, snapshot.maskedText.components(separatedBy: "\n"))
        }
        var (snapshot, lines) = try await masked()
        XCTAssertEqual(lines[0], "export OPENAI_API_KEY=\(bullets)")
        XCTAssertEqual(lines[2], "export OPENAI_API_KEY=\(bullets)\u{2022}", "one more bullet: never the same text")

        // Delete the first: the second keeps its own value.
        try await settings().saveText([lines[1], lines[2], ""].joined(separator: "\n"), basedOn: snapshot)
        XCTAssertEqual(try text(), "echo x\nexport OPENAI_API_KEY=second-value-2\n")

        // Swap the two.
        (snapshot, lines) = try await masked()
        try await settings().saveText([lines[2], lines[1], lines[0], ""].joined(separator: "\n"), basedOn: snapshot)
        XCTAssertEqual(try text(), "export OPENAI_API_KEY=second-value-2\necho x\nexport OPENAI_API_KEY=first-value-1\n")

        // Delete both.
        (snapshot, lines) = try await masked()
        try await settings().saveText(lines[1] + "\n", basedOn: snapshot)
        XCTAssertEqual(try text(), "echo x\n")

        // Edit a masked line: refused, and the file stays.
        (snapshot, lines) = try await masked()
        for edited in [lines[0] + "x", "export OPENAI_API_KEY=\(bullets)\u{2022}\u{2022}", "# \(lines[2])"] {
            let text = [edited, lines[1], lines[2], ""].joined(separator: "\n")
            await assertThrows(.hiddenValueChanged) { try await settings().saveText(text, basedOn: snapshot) }
        }
        XCTAssertEqual(try text(), original)
    }

    /// Each form a secret's value can take on a line: none of the values shows in the text view, and saving the
    /// text unchanged writes the file byte for byte.
    func testEverySecretFormIsHiddenAndSavesBackExactly() async throws {
        let sh: [(line: String, value: String)] = [
            ("export OPENAI_API_KEY=sv-plain-0001", "sv-plain-0001"),
            ("# export OPENAI_API_KEY=sv-comment-0002", "sv-comment-0002"),
            ("#OPENAI_API_KEY=sv-hash-0003", "sv-hash-0003"),
            ("export A=1 GH_TOKEN=sv-second-0004", "sv-second-0004"),
            ("typeset -x STRIPE_SECRET_KEY=sv-typeset-0005", "sv-typeset-0005"),
            ("declare -x ANTHROPIC_API_KEY='sv-declare-0006'", "sv-declare-0006"),
            ("local -x NPM_TOKEN=\"sv-local-0007\"", "sv-local-0007"),
            ("readonly SLACK_WEBHOOK=sv-readonly-0008", "sv-readonly-0008"),
            ("echo ${SENTRY_DSN:-sv-default-0009}", "sv-default-0009"),
            ("echo \"${COHERE_API_KEY:-sv-quoted-default-0010}\"", "sv-quoted-default-0010"),
            ("launchctl setenv GROQ_API_KEY sv-launchctl-0011", "sv-launchctl-0011"),
            ("export SESSION_COOKIE=sv-cookie-0012; echo hi", "sv-cookie-0012"),
            ("export SIGNING_SALT=sv-salt-0013", "sv-salt-0013"),
            ("export OPENAI=sv-provider-0014", "sv-provider-0014"),
            ("GH_TOKEN=sv-inline-0015 gh pr list", "sv-inline-0015"),
            ("echo sv-plain-0001 again", "sv-plain-0001"),
            ("export PRIVATE_PEM=\"sv-multi-0016", "sv-multi-0016"),
            ("line two of it\"", "line two"),
        ]
        let original = sh.map(\.line).joined(separator: "\n") + "\nexport EDITOR=vim\n"
        try write(original)
        let snapshot = try await settings().read()
        for (line, value) in sh where value != "line two" {
            XCTAssertFalse(snapshot.maskedText.contains(value), "\(line) shows its value")
        }
        XCTAssertTrue(snapshot.maskedText.contains("line two of it\""), "only the first line of a quote is hidden")
        XCTAssertTrue(snapshot.maskedText.contains("export EDITOR=vim"))
        XCTAssertTrue(snapshot.maskedText.contains("export A=1 GH_TOKEN=\(bullets)"))
        try await settings().saveText(snapshot.maskedText, basedOn: snapshot)
        XCTAssertEqual(try text(), original)
        try await settings().saveText(snapshot.maskedText + "echo done\n", basedOn: snapshot)
        XCTAssertEqual(try text(), original + "echo done\n")

        let fish: [(line: String, value: String)] = [
            ("set -gx OPENAI_API_KEY sv-fish-0101", "sv-fish-0101"),
            ("set -x GH_TOKEN sv-list-0102 sv-list-0103 'sv-list-0104'", "sv-list-0102"),
            ("set -U HF_TOKEN sv-universal-0105", "sv-universal-0105"),
            ("export ANTHROPIC_API_KEY=sv-export-0106", "sv-export-0106"),
            ("# set -gx MISTRAL_API_KEY sv-comment-0107", "sv-comment-0107"),
        ]
        let fishText = fish.map(\.line).joined(separator: "\n") + "\n"
        try write(fishText, to: ".config/fish/config.fish")
        let fishSettings = settings("/opt/homebrew/bin/fish")
        let fishSnapshot = try await fishSettings.read()
        for value in fish.map(\.value) + ["sv-list-0103", "sv-list-0104"] {
            XCTAssertFalse(fishSnapshot.maskedText.contains(value), value)
        }
        XCTAssertEqual(fishSnapshot.maskedText.components(separatedBy: "\n")[1],
                       "set -x GH_TOKEN \(bullets) \(bullets) \(bullets)")
        try await fishSettings.saveText(fishSnapshot.maskedText, basedOn: fishSnapshot)
        XCTAssertEqual(try text(".config/fish/config.fish"), fishText)
        // fish isn't here to check a changed file: the restore itself, then.
        let parsed = ShellSettingsText(Data(fishText.utf8), kind: .fish, home: home.path)
        XCTAssertEqual(try parsed.restored(edited: fishSnapshot.maskedText + "set -gx EDITOR vim\n"),
                       Array((fishText + "set -gx EDITOR vim\n").utf8))
    }

    func testSaveTextRefusesASyntaxErrorWithItsLine() async throws {
        let original = "export A_KEY='sk-123456789'\nexport EDITOR=vim\n"
        try write(original)
        let snapshot = try await settings().read()
        let edited = snapshot.maskedText.replacingOccurrences(of: "export EDITOR=vim\n",
                                                              with: "export EDITOR=vim\nfi\necho ok\n")
        await assertThrows(.syntax(line: 3)) { try await settings().saveText(edited, basedOn: snapshot) }
        XCTAssertEqual(try text(), original)
        XCTAssertEqual(backupCount(), 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tmp.path), [])
        XCTAssertEqual(try mode(tmp), 0o700)
        XCTAssertEqual(ShellSettingsError.syntax(line: 3).message, "Line 3 has a mistake. Nothing was saved.")
        XCTAssertEqual(ShellSettingsError.syntax(line: nil).message, "It has a mistake. Nothing was saved.")

        // An open quote: zsh blames a line too, and nothing runs.
        let marker = root.appendingPathComponent("ran")
        let open = snapshot.maskedText + "touch \(marker.path)\necho \"open\n"
        do {
            try await settings().saveText(open, basedOn: snapshot)
            XCTFail("saved")
        } catch let error as ShellSettingsError {
            guard case .syntax = error else { return XCTFail("\(error)") }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertEqual(try text(), original)
    }

    func testSaveTextChecksBashSyntax() async throws {
        try write("export EDITOR=vim\n", to: ".bash_profile")
        let bash = settings("/bin/bash")
        let snapshot = try await bash.read()
        // A check file left by a quit app goes at the next check; a fresh one (another check) stays.
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let stale = tmp.appendingPathComponent("check-stale")
        try Data("export A_KEY=1".utf8).write(to: stale)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)],
                                              ofItemAtPath: stale.path)
        let fresh = tmp.appendingPathComponent("check-fresh")
        try Data().write(to: fresh)
        await assertThrows(.syntax(line: 2)) { try await bash.saveText("export EDITOR=vim\nfi\n", basedOn: snapshot) }
        try await bash.saveText("export EDITOR=vim\nif true; then echo; fi\n", basedOn: snapshot)
        XCTAssertEqual(try text(".bash_profile"), "export EDITOR=vim\nif true; then echo; fi\n")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tmp.path), ["check-fresh"])
        try FileManager.default.removeItem(at: fresh)
    }

    func testErrorLineParsing() {
        let name = "check-1"
        XCTAssertEqual(ShellSettings.errorLine(in: "/x/check-1:3: parse error near `fi'", file: name, lineCount: 9), 3)
        XCTAssertEqual(ShellSettings.errorLine(in: "/x/check-1: line 4: syntax error", file: name, lineCount: 9), 4)
        XCTAssertEqual(ShellSettings.errorLine(in: "/x/check-1 (line 5): Missing end", file: name, lineCount: 9), 5)
        XCTAssertEqual(ShellSettings.errorLine(in: "/x/check-1: line 12: unexpected end", file: name, lineCount: 9), 9)
        XCTAssertNil(ShellSettings.errorLine(in: "zsh: something", file: name, lineCount: 9))
    }

    // MARK: Put back

    func testPutBackLastVersion() async throws {
        let original = "export EDITOR=vim\n"
        try write(original)
        let settings = settings()
        let none = await settings.lastVersion()
        XCTAssertNil(none)
        var snapshot = try await settings.read()
        try await settings.setValue(try entry(snapshot, "EDITOR"), to: "code", in: snapshot)
        XCTAssertEqual(try text(), "export EDITOR='code'\n")
        let last = await settings.lastVersion()
        XCTAssertEqual(last?.kind, "settings-save")
        XCTAssertEqual(last?.display, "~/.zshrc")
        XCTAssertEqual(last?.hash, DotfileWriter.sha256(Data(original.utf8)))

        try await settings.putBackLastVersion()
        XCTAssertEqual(try text(), original)
        // The copy put back is gone; the one of what was there puts that back.
        XCTAssertEqual(backupCount(), 1)
        let newer = await settings.lastVersion()
        XCTAssertNotEqual(newer?.id, last?.id)
        // Undone the same way.
        try await settings.putBackLastVersion()
        XCTAssertEqual(try text(), "export EDITOR='code'\n")
        XCTAssertEqual(backupCount(), 1)

        XCTAssertEqual(try mode(backups), 0o700)
        for name in try FileManager.default.contentsOfDirectory(atPath: backups.path) {
            XCTAssertTrue(name.hasSuffix(".json") || name.hasSuffix(".bak"), name)
            XCTAssertEqual(try mode(backups.appendingPathComponent(name)), 0o600)
        }
        // Shell secrets' removed lines don't see these copies.
        XCTAssertEqual(ShellSecrets(home: home, backups: backups).removed(), [])

        snapshot = try await settings.read()
        XCTAssertEqual(snapshot.settings.first?.value, "code")
    }

    func testOldVersionsArePruned() async throws {
        try write("export EDITOR=v0\n")
        let settings = settings()
        for n in 1...(DotfileWriter.Backups.perFile + 3) {
            let snapshot = try await settings.read()
            try await settings.setValue(try entry(snapshot, "EDITOR"), to: "v\(n)", in: snapshot)
        }
        XCTAssertEqual(backupCount(), DotfileWriter.Backups.perFile)
        XCTAssertEqual(DotfileWriter.Backups.perFile, 20)
    }

    func testCopiesOlderThanSevenDaysGo() async throws {
        try write("export EDITOR=v0\n")
        let settings = settings()
        let snapshot = try await settings.read()
        try await settings.setValue(try entry(snapshot, "EDITOR"), to: "v1", in: snapshot)
        XCTAssertEqual(backupCount(), 1)
        let store = DotfileWriter.Backups(folder: backups)
        store.sweep(now: Date().addingTimeInterval(6 * 86_400))
        XCTAssertEqual(backupCount(), 1, "6 days: still kept")
        store.sweep(now: Date().addingTimeInterval(7 * 86_400 + 1))
        XCTAssertEqual(backupCount(), 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backups.path), [])
        let none = await settings.lastVersion()
        XCTAssertNil(none)
    }

    func testFishSyntaxCheckReadsNoConfigAndFallsBack() {
        XCTAssertEqual(ShellSettings.syntaxArguments(.fish), ["--no-config", "--no-execute"])
        XCTAssertEqual(ShellSettings.fishFallbackArguments, ["--no-execute"])
        XCTAssertEqual(ShellSettings.syntaxArguments(.zsh), ["-f", "-n"])
        XCTAssertEqual(ShellSettings.syntaxArguments(.bash), ["--norc", "--noprofile", "-n"])
        // An old fish refuses the option, naming no line of the file: then the check runs without it.
        XCTAssertTrue(ShellSettings.isUnknownOption("fish: --no-config: unknown option", file: "check-1"))
        XCTAssertTrue(ShellSettings.isUnknownOption("fish: Invalid option -- 'N'", file: "check-1"))
        XCTAssertFalse(ShellSettings.isUnknownOption("/x/check-1 (line 2): Missing end", file: "check-1"))
        XCTAssertFalse(ShellSettings.isUnknownOption("/x/check-1 (line 2): unknown option --foo", file: "check-1"))
    }

    // MARK: Safety

    func testChangedSinceReadLeavesTheFileAlone() async throws {
        try write("export EDITOR=vim\n")
        let snapshot = try await settings().read()
        try write("export EDITOR=vim\nexport OTHER=2\n")
        let editor = try entry(snapshot, "EDITOR")
        await assertThrows(.changedSinceRead) { try await settings().setValue(editor, to: "x", in: snapshot) }
        await assertThrows(.changedSinceRead) { try await settings().remove(editor, in: snapshot) }
        await assertThrows(.changedSinceRead) { try await settings().add(.setting, name: "A", value: "1", in: snapshot) }
        await assertThrows(.changedSinceRead) { try await settings().saveText("", basedOn: snapshot) }
        XCTAssertEqual(try text(), "export EDITOR=vim\nexport OTHER=2\n")
        XCTAssertEqual(backupCount(), 0)

        // An entry made up by hand.
        let fresh = try await settings().read()
        var fake = try entry(fresh, "EDITOR")
        fake.name = "OTHER_THING"
        await assertThrows(.changedSinceRead) { try await settings().setValue(fake, to: "x", in: fresh) }
        fake = ShellSettingEntry(kind: .setting, name: "EDITOR", value: nil, index: 7, editable: true)
        await assertThrows(.changedSinceRead) { try await settings().remove(fake, in: fresh) }
        XCTAssertEqual(ShellSettingsError.changedSinceRead.message, "It changed since you looked. Check it again.")
    }

    func testSymlinkedFileStaysASymlink() async throws {
        let target = try write("export EDITOR=vim\n", to: "dotfiles/zshrc")
        let link = home.appendingPathComponent(".zshrc")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertEqual(chmod(target.path, 0o640), 0)
        var snapshot = try await settings().read()
        XCTAssertEqual(snapshot.file, link)
        XCTAssertEqual(snapshot.realFile?.lastPathComponent, "zshrc")
        try await settings().setValue(try entry(snapshot, "EDITOR"), to: "code", in: snapshot)
        snapshot = try await settings().read()
        try await settings().saveText(snapshot.maskedText + "setopt AUTO_CD\n", basedOn: snapshot)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), target.path)
        XCTAssertEqual(try text("dotfiles/zshrc"), "export EDITOR='code'\nsetopt AUTO_CD\n")
        XCTAssertEqual(try mode(target), 0o640)
        try await settings().putBackLastVersion()
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), target.path)
        XCTAssertEqual(try text("dotfiles/zshrc"), "export EDITOR='code'\n")
    }

    // MARK: Sample

    func testSampleMatchesFigmaAndWorksInMemory() async throws {
        let sample = SampleShellSettings()
        var snapshot = try await sample.read()
        XCTAssertEqual(snapshot.display, "~/.zshrc")
        XCTAssertEqual(snapshot.secrets.map(\.name), ["GEMINI_API_KEY", "STRIPE_SECRET_KEY"])
        XCTAssertEqual(snapshot.shortcuts.map { "\($0.name)=\($0.value ?? "")" }, ["gs=git status", "dev=npm run dev", "ll=ls -la"])
        XCTAssertEqual(snapshot.folders.map(\.name), ["~/.local/bin", "/opt/homebrew/bin"])
        XCTAssertEqual(snapshot.settings.map { "\($0.name)=\($0.value ?? "")" }, ["EDITOR=code", "NODE_ENV=development"])
        XCTAssertEqual(snapshot.otherLines, 14)
        XCTAssertFalse(snapshot.maskedText.contains("sample"))
        XCTAssertTrue(snapshot.maskedText.contains("export GEMINI_API_KEY=\(bullets)\n"))

        try await sample.setValue(try entry(snapshot, "EDITOR"), to: "vim", in: snapshot)
        await assertThrows(.changedSinceRead) { try await sample.setValue(try self.entry(snapshot, "EDITOR"), to: "x", in: snapshot) }
        snapshot = try await sample.read()
        XCTAssertEqual(snapshot.settings.first?.value, "vim")
        let line = try await sample.add(.secret, name: "OPENAI_API_KEY", value: "sk-123", in: snapshot)
        XCTAssertEqual(line, "export OPENAI_API_KEY=\(bullets)")
        snapshot = try await sample.read()
        await assertThrows(.exists("gs")) { try await sample.add(.shortcut, name: "gs", value: "x", in: snapshot) }
        await assertThrows(.syntax(line: snapshot.maskedText.components(separatedBy: "\n").count)) {
            try await sample.saveText(snapshot.maskedText + "echo 'open", basedOn: snapshot)
        }
        await assertThrows(.hiddenValueChanged) {
            try await sample.saveText(snapshot.maskedText.replacingOccurrences(of: "GEMINI", with: "OTHER"), basedOn: snapshot)
        }
        try await sample.saveText(snapshot.maskedText + "setopt NO_BEEP\n", basedOn: snapshot)
        snapshot = try await sample.read()
        XCTAssertEqual(snapshot.otherLines, 15)
        try await sample.remove(try entry(snapshot, "dev"), in: snapshot)
        snapshot = try await sample.read()
        XCTAssertEqual(snapshot.shortcuts.map(\.name), ["gs", "ll"])
        let last = await sample.lastVersion()
        XCTAssertNotNil(last)
        try await sample.putBackLastVersion()
        snapshot = try await sample.read()
        XCTAssertEqual(snapshot.shortcuts.map(\.name), ["gs", "dev", "ll"])
    }
}
