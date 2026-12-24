@testable import CoralTerminal
import CryptoKit
import Darwin
import Foundation
import XCTest

/// Coral's shell integration (T1.3). The plan on its own, then zsh and bash for real: each runs in a coral-pty-host
/// this test started, with the command and variables the plan gives, a scratch HOME holding small fake dotfiles
/// (never the user's own), and input typed through the session. fish isn't installed here, so only its plan is
/// tested. Only pids the test started are killed.
final class ShellIntegrationTests: XCTestCase {
    private var dir = ""
    private var socketPath = ""
    private var hostPID: pid_t = 0

    private static let hostPath = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/coral-pty-host").path

    override func setUpWithError() throws {
        // A short folder: Unix socket paths are limited to 103 bytes. Real, as the shell's PWD will be.
        var template = Array((NSTemporaryDirectory() + "ct.XXXXXX").utf8CString)
        let made = try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) })
        dir = try XCTUnwrap(realpath(made, nil).map { pointer in
            defer { free(pointer) }
            return String(cString: pointer)
        })
        socketPath = dir + "/run/h.sock"
    }

    override func tearDown() {
        if hostPID > 0 { stop(hostPID) }
        hostPID = 0
        try? FileManager.default.removeItem(atPath: dir)
    }

    // MARK: Plan

    private let folder = "/Applications/Coral Terminal.app/Contents/Resources/shell-integration"

    private func plain(_ shell: String) -> ShellIntegration.Plan {
        ShellIntegration.Plan(exec: "exec -l \(Shell.quote(shell))", environment: [:])
    }

    func testZshGetsOurZDOTDIRAndRemovesAStaleSavedOne() {
        let plan = ShellIntegration.plan(shell: "/bin/zsh", folder: folder, environment: [ShellIntegration.savedZDOTDIRKey: "/tmp/x"])
        XCTAssertEqual(plan.exec, "exec -l '/bin/zsh'")
        XCTAssertEqual(plan.environment, ["ZDOTDIR": folder + "/zsh", ShellIntegration.savedZDOTDIRKey: nil])
        let env = ShellIntegration.apply(plan.environment, to: [ShellIntegration.savedZDOTDIRKey: "/tmp/x", "HOME": "/h"])
        XCTAssertEqual(env, ["ZDOTDIR": folder + "/zsh", "HOME": "/h"])
    }

    func testZshKeepsTheUsersZDOTDIR() {
        let plan = ShellIntegration.plan(shell: "/opt/homebrew/bin/zsh", folder: folder, environment: ["ZDOTDIR": "/Users/me/.config/zsh"])
        XCTAssertEqual(plan.environment, ["ZDOTDIR": folder + "/zsh", ShellIntegration.savedZDOTDIRKey: "/Users/me/.config/zsh"])
        // Ours already there (a host started from inside one of these shells, before .zshenv put it back) isn't the user's.
        let again = ShellIntegration.plan(shell: "/bin/zsh", folder: folder, environment: ["ZDOTDIR": folder + "/zsh"])
        XCTAssertEqual(again.environment, ["ZDOTDIR": folder + "/zsh", ShellIntegration.savedZDOTDIRKey: nil])
    }

    func testBashRunsInteractiveWithOurInitFile() {
        let plan = ShellIntegration.plan(shell: "/bin/bash", folder: folder, environment: [:])
        XCTAssertEqual(plan.exec, "exec -a bash '/bin/bash' --init-file '\(folder)/bash/coral.bash'")
        XCTAssertEqual(plan.environment, [:])
    }

    func testFishGetsOurEntryFirstInXDGDataDirs() {
        func dirs(_ env: [String: String]) -> String?? {
            ShellIntegration.plan(shell: "/opt/homebrew/bin/fish", folder: folder, environment: env).environment["XDG_DATA_DIRS"]
        }
        XCTAssertEqual(ShellIntegration.plan(shell: "/opt/homebrew/bin/fish", folder: folder, environment: [:]).exec,
                       "exec -l '/opt/homebrew/bin/fish'")
        // fish's own default when unset or empty.
        XCTAssertEqual(dirs([:]), folder + ":/usr/local/share:/usr/share")
        XCTAssertEqual(dirs(["XDG_DATA_DIRS": ""]), folder + ":/usr/local/share:/usr/share")
        XCTAssertEqual(dirs(["XDG_DATA_DIRS": "/opt/share:/usr/share"]), folder + ":/opt/share:/usr/share")
        // Never twice.
        XCTAssertEqual(dirs(["XDG_DATA_DIRS": "/opt/share:\(folder)"]), folder + ":/opt/share")
        // A colon in the folder would split it into two entries: no integration rather than a wrong one.
        XCTAssertEqual(ShellIntegration.plan(shell: "/usr/local/bin/fish", folder: "/Volumes/a:b/shell-integration",
                                             environment: [:]), plain("/usr/local/bin/fish"))
    }

    func testTheSwitchAtZeroKeepsTodaysCommand() {
        for shell in ["/bin/zsh", "/bin/bash", "/opt/homebrew/bin/fish"] {
            let off = [ShellIntegration.switchKey: "0", "ZDOTDIR": "/z", "XDG_DATA_DIRS": "/x"]
            XCTAssertEqual(ShellIntegration.plan(shell: shell, folder: folder, environment: off), plain(shell), shell)
            // Anything else leaves it on.
            let on = ShellIntegration.plan(shell: shell, folder: folder, environment: [ShellIntegration.switchKey: "1"])
            XCTAssertNotEqual(on, plain(shell), shell)
        }
    }

    func testOtherShellsAndNoFolderKeepTodaysCommand() {
        for shell in ["/bin/sh", "/bin/tcsh", "/bin/ksh", "/opt/homebrew/bin/nu", "/usr/local/bin/zsh5", "/bin/dash"] {
            XCTAssertEqual(ShellIntegration.plan(shell: shell, folder: folder, environment: [:]), plain(shell), shell)
        }
        XCTAssertEqual(ShellIntegration.plan(shell: "/bin/zsh", folder: nil, environment: [:]), plain("/bin/zsh"))
    }

    func testQuotingMatchesTerminalKit() {
        let odd = "/Users/o'brien/my shell/zsh"
        XCTAssertEqual(ShellIntegration.quote(odd), Shell.quote(odd))
        XCTAssertEqual(ShellIntegration.plan(shell: odd, folder: nil, environment: [:]).exec, "exec -l \(Shell.quote(odd))")
    }

    /// The built app carries the scripts where the host looks for them.
    func testTheBuiltAppHasTheScriptsNextToTheHost() throws {
        let found = try XCTUnwrap(ShellIntegration.folder(hostExecutable: Self.hostPath))
        XCTAssertEqual(found, Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/shell-integration").path)
        for file in ["zsh/.zshenv", "zsh/coral.zsh", "bash/coral.bash", "fish/vendor_conf.d/coral-terminal.fish"] {
            XCTAssertTrue(FileManager.default.isReadableFile(atPath: found + "/" + file), file)
        }
        // A bundle missing a file gets no integration (zsh would otherwise lose the user's own .zshenv).
        try FileManager.default.createDirectory(atPath: dir + "/X.app/Contents/Resources/shell-integration/zsh",
                                                withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: dir + "/X.app/Contents/Resources/shell-integration/zsh/.zshenv", contents: nil)
        XCTAssertNil(ShellIntegration.folder(hostExecutable: dir + "/X.app/Contents/Helpers/coral-pty-host"))
    }

    // MARK: zsh, live

    func testZshMarksEveryPromptAndCommandAndLoadsTheUsersConfig() throws {
        try write(".zshenv", "export ZENV_MARK=1\n")
        try write(".zprofile", "ZPROFILE_MARK=1\n")
        try write(".zshrc", """
            ZRC_MARK=1
            if [[ -n ${CORAL_CHILD-} ]]; then PROMPT='child> '; else PROMPT='coral-test> '; fi
            """)
        try write(".zlogin", "ZLOGIN_MARK=1\n")
        let shell = try start("/bin/zsh")
        let first = try shell.nextPrompt()
        XCTAssertEqual(first.marks, [folderMark(dir), "133;A", "133;B"])
        XCTAssertTrue(first.text.contains("\u{1b}]133;A\u{1b}\\coral-test> \u{1b}]133;B\u{1b}\\"), first.text.debugDescription)

        let marker = try shell.run("echo m=$ZENV_MARK-$ZPROFILE_MARK-$ZRC_MARK-$ZLOGIN_MARK z=${ZDOTDIR-unset} c=${CORAL_TERMINAL_ZDOTDIR-unset}")
        XCTAssertTrue(marker.text.contains("m=1-1-1-1 z=unset c=unset"), marker.text.debugDescription)
        XCTAssertEqual(marker.marks, ["133;C", "133;D;0", folderMark(dir), "133;A", "133;B"])
        try checkCommonCases(shell, cdMarks: { ["133;C", self.folderMark($0), "133;D;0", self.folderMark($0), "133;A", "133;B"] })

        // A zsh started from this one reads the user's files only: no marks until it exits.
        let nested = try shell.run("CORAL_CHILD=1 zsh", until: "child> ")
        XCTAssertEqual(nested.marks, ["133;C"])
        let inside = try shell.run("echo in-$((6*7)) z=${ZDOTDIR-unset} m=$ZRC_MARK", until: "child> ")
        XCTAssertTrue(inside.text.contains("in-42 z=unset m=1"), inside.text.debugDescription)
        XCTAssertEqual(inside.marks, [])
        let back = try shell.run("exit")
        XCTAssertEqual(back.marks, ["133;D;0", folderMark(dir), "133;A", "133;B"])
    }

    func testZshKeepsTheUsersOwnZDOTDIR() throws {
        try write(".zshrc", "HOME_RC=1\n")
        try write("zconf/.zshenv", "export ZENV_MARK=2\n")
        try write("zconf/.zshrc", "ZRC_MARK=2\nPROMPT='zconf> '\n")
        let shell = try start("/bin/zsh", environment: ["ZDOTDIR": dir + "/zconf"])
        let first = try shell.nextPrompt()
        XCTAssertTrue(first.text.contains("\u{1b}]133;A\u{1b}\\zconf> \u{1b}]133;B\u{1b}\\"), first.text.debugDescription)
        let marker = try shell.run("echo m=$ZENV_MARK-$ZRC_MARK-${HOME_RC-none} z=$ZDOTDIR c=${CORAL_TERMINAL_ZDOTDIR-unset}")
        XCTAssertTrue(marker.text.contains("m=2-2-none z=\(dir)/zconf c=unset"), marker.text.debugDescription)
        XCTAssertEqual(marker.marks, ["133;C", "133;D;0", folderMark(dir), "133;A", "133;B"])
    }

    /// No .zshenv; the .zshrc empties precmd_functions (our install hook with it), turns on prompt_subst and sets its
    /// prompt late, from a precmd hook of its own, as themes do. The marks still go around that prompt.
    func testZshWithoutZshenvWhoseZshrcResetsTheHooksStillMarks() throws {
        try write(".zshrc", """
            precmd_functions=()
            setopt prompt_subst
            theme_precmd() { PROMPT='late-$((1+1))> ' }
            precmd_functions+=(theme_precmd)
            """)
        let shell = try start("/bin/zsh")
        let first = try shell.nextPrompt()
        XCTAssertTrue(first.text.contains("\u{1b}]133;A\u{1b}\\late-2> \u{1b}]133;B\u{1b}\\"), first.text.debugDescription)
        let next = try shell.run("false")
        XCTAssertEqual(next.marks, ["133;C", "133;D;1", folderMark(dir), "133;A", "133;B"])
        XCTAssertTrue(next.text.contains("\u{1b}]133;A\u{1b}\\late-2> \u{1b}]133;B\u{1b}\\"), next.text.debugDescription)
        let hooks = try shell.run("echo $precmd_functions")
        XCTAssertTrue(hooks.text.contains("_coral_ti_precmd_first theme_precmd _coral_ti_precmd_last"), hooks.text.debugDescription)
    }

    // MARK: bash, live

    func testBashMarksEveryPromptAndCommandAndLoadsTheUsersConfig() throws {
        try write(".bash_profile", "export PROFILE_MARK=1\n. ~/.bashrc\n")
        // A prompt showing $?, a PROMPT_COMMAND and a DEBUG trap of the user's own: all keep working.
        try write(".bashrc", """
            RC_MARK=1
            if [ -n "${CORAL_CHILD-}" ]; then PS1='child$ '; else PS1='[$?] coral-bash\\$ '; fi
            PROMPT_COMMAND='USER_PC=$((${USER_PC:-0}+1))'
            trap 'USER_TRAP=$((${USER_TRAP:-0}+1))' DEBUG
            """)
        let shell = try start("/bin/bash")
        let first = try shell.nextPrompt()
        XCTAssertEqual(first.marks, [folderMark(dir), "133;A", "133;B"])
        XCTAssertTrue(first.text.contains("\u{1b}]133;A\u{1b}\\[0] coral-bash$ \u{1b}]133;B\u{1b}\\"), first.text.debugDescription)

        let marker = try shell.run("echo m=$PROFILE_MARK-$RC_MARK; shopt -q login_shell; echo login=$?")
        XCTAssertTrue(marker.text.contains("m=1-1\r\nlogin=1"), marker.text.debugDescription)
        XCTAssertEqual(marker.marks, ["133;C", "133;D;0", folderMark(dir), "133;A", "133;B"])
        try checkCommonCases(shell, cdMarks: { ["133;C", "133;D;0", self.folderMark($0), "133;A", "133;B"] })

        // PS1 still sees the command's $?.
        let failed = try shell.run("false")
        XCTAssertTrue(failed.text.contains("[1] coral-bash$ "), failed.text.debugDescription)
        // The user's prompt command ran at every prompt (10 so far) and their trap before commands.
        let counts = try shell.run("echo pc=$USER_PC trap=$((USER_TRAP > 0))")
        XCTAssertTrue(counts.text.contains("pc=10 trap=1"), counts.text.debugDescription)

        let nested = try shell.run("CORAL_CHILD=1 bash", until: "child$ ")
        XCTAssertEqual(nested.marks, ["133;C"])
        let inside = try shell.run("echo in-$((6*7)) m=$RC_MARK", until: "child$ ")
        XCTAssertTrue(inside.text.contains("in-42 m=1"), inside.text.debugDescription)
        XCTAssertEqual(inside.marks, [])
        let back = try shell.run("exit")
        XCTAssertEqual(back.marks, ["133;D;0", folderMark(dir), "133;A", "133;B"])
    }

    // MARK: Agent launchers (T3.5), live

    private var launchers: String {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/shell-integration/bin").path
    }

    /// The launchers come first on PATH only while `hooks-on` is there, ahead of a folder the user's own prompt hook
    /// puts first at every prompt (as mise and asdf do), and go again once it's gone.
    private func checkAgentPath(_ shell: LiveShell, hooks: String, first: String) throws {
        XCTAssertFalse(try shell.run(first).text.contains("=" + launchers), "off")
        FileManager.default.createFile(atPath: hooks + "/hooks-on", contents: nil)
        _ = try shell.run("true")
        let on = try shell.run(first)
        XCTAssertTrue(on.text.contains("first=" + launchers + "\r\n"), on.text.debugDescription)
        let found = try shell.run("command -v claude")
        XCTAssertTrue(found.text.contains(launchers + "/claude"), found.text.debugDescription)
        try FileManager.default.removeItem(atPath: hooks + "/hooks-on")
        _ = try shell.run("true")
        let off = try shell.run(first + "; echo n=$(printf %s \"$PATH\" | tr : '\\n' | grep -c shell-integration)")
        XCTAssertTrue(off.text.contains("n=0"), off.text.debugDescription)
    }

    func testZshPutsTheAgentLaunchersFirstOnlyWhileTheHooksAreOn() throws {
        let hooks = dir + "/hooks"
        try FileManager.default.createDirectory(atPath: hooks, withIntermediateDirectories: true)
        try write(".zshrc", "PROMPT='coral-test> '\n_mine() { path=(/mine ${path:#/mine}) }\nprecmd_functions+=(_mine)\n")
        let shell = try start("/bin/zsh", environment: [ShellIntegration.hooksKey: hooks])
        _ = try shell.nextPrompt()
        try checkAgentPath(shell, hooks: hooks, first: "echo first=${path[1]}")
    }

    func testBashPutsTheAgentLaunchersFirstOnlyWhileTheHooksAreOn() throws {
        let hooks = dir + "/hooks"
        try FileManager.default.createDirectory(atPath: hooks, withIntermediateDirectories: true)
        try write(".bash_profile", "PS1='coral-bash$ '\nPROMPT_COMMAND='PATH=/mine:$PATH'\n")
        let shell = try start("/bin/bash", environment: [ShellIntegration.hooksKey: hooks])
        _ = try shell.nextPrompt()
        try checkAgentPath(shell, hooks: hooks, first: "echo first=${PATH%%:*}")
    }

    // MARK: Saved commands' aliases (T2.14)

    /// The aliases the app writes into the guard folder, as the shell finds them at its next prompt: globals with the
    /// words after them passed on, project ones only inside that project's folder (the deepest project winning, a
    /// project's own over a global of the same name), never over a name the shell has, and gone with the file. The
    /// shell's own function `taken` comes from the user's config.
    private func checkAliases(_ shell: LiveShell, hooks: String) throws {
        let project = dir + "/my 'proj'"
        for folder in [project + "/sub", project + "/inner"] {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        }
        typealias Alias = CommandAliases.Alias
        try CommandAliases.write([
            Alias(name: "greet", command: #"printf '<%s>' "it's""#),
            Alias(name: "taken", command: "echo coral-taken"),
            Alias(name: "ls", command: "echo coral-ls"),
            Alias(name: "pwhere", command: "pwd", projectFolder: project),
            Alias(name: "greet", command: "printf '[%s]' proj", projectFolder: project),
            Alias(name: "pfail", command: "exit 4", projectFolder: project),
            Alias(name: "deep", command: "echo deep-ran", projectFolder: project + "/inner"),
        ], to: URL(fileURLWithPath: hooks))
        _ = try shell.run("true")
        func has(_ command: String, _ needle: String, _ line: UInt = #line) throws {
            let out = try shell.run(command)
            XCTAssertTrue(out.text.contains(needle), "\(command): \(out.text.debugDescription)", line: line)
        }
        func missing(_ command: String, _ line: UInt = #line) throws {
            try has(command, "command not found", line)
        }
        try has("greet a 'b c'", "<it's><a><b c>")
        try has("taken", "user-taken")
        let ls = try shell.run("ls -d .")
        XCTAssertFalse(ls.text.contains("coral-ls"), ls.text.debugDescription)
        try missing("pwhere")

        _ = try shell.run(#"cd "my 'proj'/sub""#)
        // In the project's folder, then back where the shell was.
        try has("pwhere; pwd", "\(project)\r\n\(project)/sub\r\n")
        try has("greet x", "[proj][x]")
        try has("pfail; echo s=$?", "s=4")
        _ = try shell.run("cd ../inner")
        try has("deep", "deep-ran")
        try has("greet", "<it's>")
        try missing("pwhere")
        _ = try shell.run("cd ~")
        try missing("deep")
        try has("greet", "<it's>")

        // A change reaches the shell at its next prompt, and the command's $? stays the user's.
        try CommandAliases.write([Alias(name: "hello", command: "echo hello-ran")], to: URL(fileURLWithPath: hooks))
        _ = try shell.run("false")
        try has("echo s=$?", "s=1")
        try missing("greet")
        try has("hello", "hello-ran")
        try has("taken", "user-taken")
        try CommandAliases.write([], to: URL(fileURLWithPath: hooks))
        _ = try shell.run("true")
        try missing("hello")
    }

    func testZshDefinesTheSavedCommandsAliasesByFolder() throws {
        let hooks = dir + "/hooks"
        try FileManager.default.createDirectory(atPath: hooks, withIntermediateDirectories: true)
        try write(".zshrc", "PROMPT='coral-test> '\ntaken() { echo user-taken }\n")
        let shell = try start("/bin/zsh", environment: [ShellIntegration.hooksKey: hooks])
        _ = try shell.nextPrompt()
        try checkAliases(shell, hooks: hooks)
        // zsh: a cd typed on the same line brings the folder's aliases at once.
        try CommandAliases.write([CommandAliases.Alias(name: "pwhere", command: "pwd", projectFolder: dir + "/my 'proj'")],
                                 to: URL(fileURLWithPath: hooks))
        _ = try shell.run("true")
        let out = try shell.run(#"cd "my 'proj'/sub" && pwhere"#)
        XCTAssertTrue(out.text.contains("\(dir)/my 'proj'\r\n"), out.text.debugDescription)
    }

    /// An alias saved while a prompt is up works at that same prompt (zsh's not-found handler reads the file again),
    /// with its words and exit status; a name that is no alias still goes to the user's own handler.
    func testZshRunsAnAliasSavedWhileThePromptIsUp() throws {
        let hooks = dir + "/hooks"
        try FileManager.default.createDirectory(atPath: hooks, withIntermediateDirectories: true)
        try write(".zshrc", "PROMPT='coral-test> '\ncommand_not_found_handler() { echo \"user-cnf:$1\"; return 9 }\n")
        let shell = try start("/bin/zsh", environment: [ShellIntegration.hooksKey: hooks])
        _ = try shell.nextPrompt()
        try CommandAliases.write([
            CommandAliases.Alias(name: "fresh", command: #"printf '<%s>' ran"#),
            CommandAliases.Alias(name: "five", command: "sh -c 'exit 5'"),
        ], to: URL(fileURLWithPath: hooks))
        let ran = try shell.run("fresh 'a b'")
        XCTAssertTrue(ran.text.contains("<ran><a b>"), ran.text.debugDescription)
        try CommandAliases.write([CommandAliases.Alias(name: "five", command: "sh -c 'exit 5'")],
                                 to: URL(fileURLWithPath: hooks))
        let status = try shell.run("five; echo s=$?")
        XCTAssertTrue(status.text.contains("s=5"), status.text.debugDescription)
        let other = try shell.run("nosuch; echo s=$?")
        XCTAssertTrue(other.text.contains("user-cnf:nosuch\r\ns=9"), other.text.debugDescription)
    }

    func testBashDefinesTheSavedCommandsAliasesByFolder() throws {
        let hooks = dir + "/hooks"
        try FileManager.default.createDirectory(atPath: hooks, withIntermediateDirectories: true)
        try write(".bash_profile", "PS1='coral-bash$ '\ntaken() { echo user-taken; }\n")
        let shell = try start("/bin/bash", environment: [ShellIntegration.hooksKey: hooks])
        _ = try shell.nextPrompt()
        try checkAliases(shell, hooks: hooks)
    }

    // MARK: Coral's editor (T5.18 FE5)

    /// edit-on as the app writes it: a link to the script in a folder whose path has no space (the app's own has one).
    private func editOn(_ hooks: String) throws {
        let folder = try XCTUnwrap(ShellIntegration.folder(hostExecutable: Self.hostPath))
        let link = dir + "/coral-edit"
        if !FileManager.default.fileExists(atPath: link) {
            try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: folder + "/edit/coral-edit")
        }
        FileManager.default.createFile(atPath: hooks + "/edit-on", contents: Data(link.utf8))
    }

    func testZshSetsCoralsEditorOnlyWhenTheUserSetNoneAndItIsOn() throws {
        let hooks = dir + "/hooks"
        try FileManager.default.createDirectory(atPath: hooks, withIntermediateDirectories: true)
        try editOn(hooks)
        try write(".zshrc", "PROMPT='coral-test> '\n")
        var shell = try start("/bin/zsh", environment: [ShellIntegration.hooksKey: hooks])
        _ = try shell.nextPrompt()
        var out = try shell.run("echo ed=$EDITOR")
        XCTAssertTrue(out.text.contains("/coral-edit\r\n"), out.text.debugDescription)
        stop(hostPID)
        hostPID = 0

        try write(".zshrc", "PROMPT='coral-test> '\nexport VISUAL=nano\n")
        shell = try start("/bin/zsh", environment: [ShellIntegration.hooksKey: hooks])
        _ = try shell.nextPrompt()
        out = try shell.run("echo ed=[$EDITOR]")
        XCTAssertTrue(out.text.contains("ed=[]"), "the user's VISUAL wins: \(out.text.debugDescription)")
    }

    func testBashLeavesTheUsersEditorAndNeedsTheSwitch() throws {
        let hooks = dir + "/hooks"
        try FileManager.default.createDirectory(atPath: hooks, withIntermediateDirectories: true)
        try write(".bash_profile", "PS1='coral-bash$ '\n")
        var shell = try start("/bin/bash", environment: [ShellIntegration.hooksKey: hooks])
        _ = try shell.nextPrompt()
        var out = try shell.run("echo ed=[$EDITOR]")
        XCTAssertTrue(out.text.contains("ed=[]"), "off without edit-on: \(out.text.debugDescription)")
        stop(hostPID)
        hostPID = 0

        try editOn(hooks)
        try write(".bash_profile", "PS1='coral-bash$ '\nexport EDITOR=vim\n")
        shell = try start("/bin/bash", environment: [ShellIntegration.hooksKey: hooks])
        _ = try shell.nextPrompt()
        out = try shell.run("echo ed=[$EDITOR]")
        XCTAssertTrue(out.text.contains("ed=[vim]"), out.text.debugDescription)
        stop(hostPID)
        hostPID = 0

        try write(".bash_profile", "PS1='coral-bash$ '\n")
        shell = try start("/bin/bash", environment: [ShellIntegration.hooksKey: hooks])
        _ = try shell.nextPrompt()
        out = try shell.run("echo ed=[$EDITOR]")
        XCTAssertTrue(out.text.contains("/coral-edit]"), out.text.debugDescription)
        stop(hostPID)
        hostPID = 0

        // A path with a space would break git (it splits EDITOR at spaces): never set.
        FileManager.default.createFile(atPath: hooks + "/edit-on", contents: Data("/Applications/Coral Terminal.app/x".utf8))
        shell = try start("/bin/bash", environment: [ShellIntegration.hooksKey: hooks])
        _ = try shell.nextPrompt()
        out = try shell.run("echo ed=[$EDITOR]")
        XCTAssertTrue(out.text.contains("ed=[]"), out.text.debugDescription)
    }

    /// `set -u` and `set -e` in the user's files, and a prompt rebuilt by a prompt command at every prompt (as
    /// starship does): the shell survives our hooks and the marks go around the rebuilt prompt.
    func testBashUnderSetUAndSetEWithAPromptCommandTheme() throws {
        try write(".profile", """
            set -u
            set -e
            PROFILE_MARK=1
            theme() { PS1="theme-$((1+1))\\$ "; }
            PROMPT_COMMAND=theme
            """)
        let shell = try start("/bin/bash")
        let first = try shell.nextPrompt()
        XCTAssertTrue(first.text.contains("\u{1b}]133;A\u{1b}\\theme-2$ \u{1b}]133;B\u{1b}\\"), first.text.debugDescription)
        let marker = try shell.run("echo m=$PROFILE_MARK; [[ $- == *e* && $- == *u* ]] && echo both-on")
        XCTAssertTrue(marker.text.contains("m=1\r\nboth-on"), marker.text.debugDescription)
        XCTAssertEqual(marker.marks, ["133;C", "133;D;0", folderMark(dir), "133;A", "133;B"])
        XCTAssertEqual(try shell.run("").marks, [folderMark(dir), "133;A", "133;B"])
        let last = try shell.run("true")
        XCTAssertEqual(last.marks, ["133;C", "133;D;0", folderMark(dir), "133;A", "133;B"])
        XCTAssertTrue(last.text.contains("theme-2$ "), last.text.debugDescription)
    }

    // MARK: Shared

    /// Exit codes, an empty Enter, Ctrl-C, and OSC 7 for a folder with a space, %, é and Hebrew.
    private func checkCommonCases(_ shell: LiveShell, cdMarks: (String) -> [String]) throws {
        XCTAssertEqual(try shell.run("false").marks, ["133;C", "133;D;1", folderMark(dir), "133;A", "133;B"])
        XCTAssertEqual(try shell.run("true").marks, ["133;C", "133;D;0", folderMark(dir), "133;A", "133;B"])
        // Nothing ran: a new prompt and nothing else.
        XCTAssertEqual(try shell.run("").marks, [folderMark(dir), "133;A", "133;B"])
        XCTAssertEqual(try shell.run("").marks, [folderMark(dir), "133;A", "133;B"])

        shell.type("sleep 5\n")
        try shell.waitFor(mark: "133;C")
        // Let sleep take the terminal's foreground first.
        // lint: allow sleep-then-assert: lets sleep take the foreground; the shell gives no signal for it
        usleep(300_000)
        shell.type("\u{03}")
        XCTAssertEqual(try shell.nextPrompt().marks, ["133;D;130", folderMark(dir), "133;A", "133;B"])

        let odd = dir + "/a b%c/é/שלום"
        try FileManager.default.createDirectory(atPath: odd, withIntermediateDirectories: true)
        let cd = try shell.run("cd 'a b%c/é/שלום'")
        XCTAssertEqual(cd.marks, cdMarks(odd))
        XCTAssertTrue(folderMark(odd).hasSuffix("/a%20b%25c/%C3%A9/%D7%A9%D7%9C%D7%95%D7%9D"), folderMark(odd))
        _ = try shell.run("cd ~")
    }

    /// The OSC 7 the shells should send for `path`.
    private func folderMark(_ path: String) -> String {
        var allowed = CharacterSet()
        allowed.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")
        var name = [CChar](repeating: 0, count: 256)
        gethostname(&name, name.count)
        return "7;file://\(String(cString: name))\(path.addingPercentEncoding(withAllowedCharacters: allowed)!)"
    }

    // MARK: Suggestions (T1.9), live

    /// Writes the host's secret first (as `ShellKey.load` would), so the test knows `session`'s key.
    private func shellKey(for session: UUID) throws -> String {
        let folder = dir + "/guard"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let secret = Data((0..<32).map { UInt8($0 * 7 % 251) })
        FileManager.default.createFile(atPath: folder + "/shell-key", contents: secret, attributes: [.posixPermissions: 0o600])
        let mac = HMAC<SHA256>.authenticationCode(for: Data(session.uuidString.utf8), using: SymmetricKey(data: secret))
        return mac.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private func reports(_ chunk: LiveShell.Chunk, key: String) -> [ShellReportScanner.Report] {
        var scanner = ShellReportScanner()
        return Array(chunk.text.utf8).withUnsafeBufferPointer { scanner.feed($0) }.filter { $0.key == key }
    }

    /// An app subscribed to the host's events at version 10.
    private func subscribe() throws -> HostConnection {
        let connection = try HostConnection.open(path: socketPath, expectedListener: Self.hostPath,
                                                 version: FrameType.shellEvent.sinceVersion)
        try connection.send(.askSync(lastSeq: 0))
        let deadline = Date().addingTimeInterval(5)
        while let message = try connection.receive(timeout: max(0.01, deadline.timeIntervalSinceNow)) {
            if case .askSynced = message { return connection }
        }
        throw LiveShell.Failure("no askSynced")
    }

    /// The host's shell events for `session` until `done` says stop; fails after 10 s.
    @discardableResult
    private func events(_ app: HostConnection, _ session: UUID,
                        until done: (ShellEvent.Kind) -> Bool) throws -> [ShellEvent.Kind] {
        var seen: [ShellEvent.Kind] = []
        let deadline = Date().addingTimeInterval(10)
        while true {
            let message: Message?
            do { message = try app.receive(timeout: max(0.01, deadline.timeIntervalSinceNow)) } catch HostConnectionError.timedOut {
                throw LiveShell.Failure("no matching shell event in 10 s; saw \(seen)")
            }
            guard let message else { break }
            guard case .shellEvent(let event) = message, event.session == session else { continue }
            seen.append(event.kind)
            if done(event.kind) { return seen }
        }
        throw LiveShell.Failure("no matching shell event; saw \(seen)")
    }

    func testZshSendsSignedReportsAndTheHostTheTypedLine() throws {
        try write(".zshrc", "PROMPT='coral-test> '\nHISTFILE=$HOME/.zhist\n")
        let session = UUID()
        let key = try shellKey(for: session)
        let shell = try start("/bin/zsh", environment: [ShellKeyName.variable: key], session: session)
        let first = try shell.nextPrompt()
        XCTAssertEqual(reports(first, key: key).map(\.kind), ["r"])
        XCTAssertEqual(reports(first, key: key).first?.fields,
                       ["shell": "zsh", "d": dir, "hist": dir + "/.zhist", "as": "", "km": "main"])
        let app = try subscribe()

        // The key is out of the environment: no program the shell runs sees it.
        let probe = "echo k=${CORAL_TERMINAL_SHELL_KEY-unset} n=$(env | grep -c SHELL_KEY)"
        let ran = try shell.run(probe)
        XCTAssertTrue(ran.text.contains("k=unset n=0"), ran.text.debugDescription)
        XCTAssertEqual(reports(ran, key: key).map(\.kind), ["c", "f", "r"])
        XCTAssertEqual(reports(ran, key: key).first?.fields, ["d": dir, "t": probe])
        XCTAssertEqual(reports(ran, key: key)[1].fields, ["x": "0"])
        let heard = try events(app, session) { if case .finished = $0 { true } else { false } }
        XCTAssertTrue(heard.contains(.command(folder: dir, text: probe)), "\(heard)")
        XCTAssertEqual(heard.last, .finished(exit: 0))

        // A leading space keeps a command out; a failure's code comes through.
        let hidden = try shell.run(" echo hidden; false")
        XCTAssertEqual(reports(hidden, key: key).map(\.kind), ["f", "r"])
        XCTAssertEqual(reports(hidden, key: key).first?.fields, ["x": "1"])

        // A report a program prints, without the key, is no command.
        let forged = try shell.run(#"printf '\e]6973;0000;c;d=/forged;t=evil\e\\'"#)
        XCTAssertEqual(reports(forged, key: "0000").count, 1)
        let after = try events(app, session) { if case .finished = $0 { true } else { false } }
        XCTAssertFalse(after.contains { if case .command(let folder, _) = $0 { folder == "/forged" } else { false } }, "\(after)")

        // What is typed, read from the host's screen, with the cursor at its end; then away once it runs.
        shell.type("git sta")
        let typed = try events(app, session) { if case .line(let line) = $0 { line.text == "git sta" && line.atEnd } else { false } }
        // The cursor is the host's: "coral-test> " and the 7 letters, on the prompt's row.
        if case .line(let line) = typed.last { XCTAssertEqual(line.column, 19) }
        shell.type("\u{1b}[D")
        try events(app, session) { if case .line(let line) = $0 { line.text == "git sta" && !line.atEnd } else { false } }
        shell.type("\u{15}true\n")
        try events(app, session) { $0 == .away }
    }

    func testBashSendsSignedCommandsFromItsHistory() throws {
        try write(".bash_profile", "PS1='coral-bash$ '\nHISTCONTROL=ignorespace\nHISTFILE=$HOME/.bhist\n")
        let session = UUID()
        let key = try shellKey(for: session)
        let shell = try start("/bin/bash", environment: [ShellKeyName.variable: key], session: session)
        let first = try shell.nextPrompt()
        XCTAssertEqual(reports(first, key: key).first?.fields["shell"], "bash")
        let ran = try shell.run("echo k=${CORAL_TERMINAL_SHELL_KEY-unset} n=$(env | grep -c SHELL_KEY)")
        XCTAssertTrue(ran.text.contains("k=unset n=0"), ran.text.debugDescription)
        XCTAssertEqual(reports(ran, key: key).first?.fields["t"], "echo k=${CORAL_TERMINAL_SHELL_KEY-unset} n=$(env | grep -c SHELL_KEY)")
        // Kept out of bash's history (HISTCONTROL=ignorespace), so out of Coral's too.
        let hidden = try shell.run(" echo hidden")
        XCTAssertFalse(reports(hidden, key: key).contains { $0.kind == "c" }, "\(reports(hidden, key: key))")
        let failed = try shell.run("false")
        XCTAssertEqual(reports(failed, key: key).map(\.kind), ["c", "f", "r"])
        XCTAssertEqual(reports(failed, key: key)[1].fields, ["x": "1"])
    }

    /// AC3: Tab runs zsh's own completion and sends its choices; the host types a pick only for the open list, and
    /// zsh puts it in with its own quoting and ending.
    func testZshTabSendsItsOwnChoicesAndPutsInThePick() throws {
        try write(".zshrc", """
            autoload -Uz compinit && compinit -u -d $HOME/.zcompdump
            _coral_fake() { local -a cmds=('push:send local migrations' 'pull:copy the schema'); _describe command cmds }
            compdef _coral_fake fakedb
            PROMPT='coral-test> '
            """)
        for folder in ["Lab", "Library", "my dir"] {
            try FileManager.default.createDirectory(atPath: dir + "/" + folder, withIntermediateDirectories: true)
        }
        let session = UUID()
        let key = try shellKey(for: session)
        let shell = try start("/bin/zsh", environment: [ShellKeyName.variable: key], session: session)
        _ = try shell.nextPrompt()
        // No app listening: the host gives zsh its own Tab back, which lists them itself ("/" marks a folder there).
        shell.type("cd L\t")
        _ = try shell.waitFor(text: "Library/")
        shell.type("\u{15}")
        let app = try subscribe()
        func line(_ text: String) throws {
            try events(app, session) { if case .line(let line) = $0 { line.text == text } else { false } }
        }
        func choices() throws -> ShellChoices {
            let seen = try events(app, session) { if case .choices = $0 { true } else { false } }
            guard case .choices(let choices) = seen.last else { throw LiveShell.Failure("no choices") }
            return choices
        }

        shell.type("cd L\t")
        let folders = try choices()
        XCTAssertEqual(folders.items, [ShellChoice(word: "Lab", line: "", kind: .folder),
                                       ShellChoice(word: "Library", line: "", kind: .folder)])
        try app.send(.shellPick(ShellPickRequest(session: session, list: folders.list, index: 2)))
        try line("cd Library/")
        // The list is spent: a second pick types nothing.
        try app.send(.shellPick(ShellPickRequest(session: session, list: folders.list, index: 1)))
        shell.type("x")
        try line("cd Library/x")

        // One choice goes in at once, quoted by zsh.
        shell.type("\u{15}cd my\t")
        try line(#"cd my\ dir/"#)

        // zsh's own lines come with the words.
        shell.type("\u{15}fakedb \t")
        let commands = try choices()
        XCTAssertEqual(commands.items.map(\.word).sorted(), ["pull", "push"])
        XCTAssertTrue(commands.items.allSatisfy { $0.line.contains(" -- ") && $0.kind == .other }, "\(commands.items)")
        // The line is drawn, with what both choices start with, before its list goes out: one that changed after its
        // list, in a later read of a busy Mac, made the host drop the pick.
        let sent = try shell.waitFor(text: ";t;n=\(commands.list);")
        XCTAssertTrue(sent.text.contains("fakedb pu"), sent.text.debugDescription)
        // A pick for an older list, or past the end, does nothing; the right one goes in with its space.
        try app.send(.shellPick(ShellPickRequest(session: session, list: folders.list, index: 1)))
        try app.send(.shellPick(ShellPickRequest(session: session, list: commands.list, index: 3)))
        let push = try XCTUnwrap(commands.items.firstIndex { $0.word == "push" })
        try app.send(.shellPick(ShellPickRequest(session: session, list: commands.list, index: push + 1)))
        try line("fakedb push ")
        shell.type("\u{15}")
    }

    /// AC3: a Tab the user already rebound stays theirs, and `choices-off` gives zsh its own Tab back.
    func testZshLeavesAReboundTabAloneAndChoicesOffGivesTabBack() throws {
        try write(".zshrc", """
            autoload -Uz compinit && compinit -u -d $HOME/.zcompdump
            mine() { LBUFFER+=MINE }
            zle -N mine
            PROMPT='coral-test> '
            """)
        let session = UUID()
        let key = try shellKey(for: session)
        let shell = try start("/bin/zsh", environment: [ShellKeyName.variable: key], session: session)
        _ = try shell.nextPrompt()
        // The shell reads the scratch folder's files, never the build's own guard folder.
        try FileManager.default.createDirectory(atPath: dir + "/guard", withIntermediateDirectories: true)
        _ = try shell.run("CORAL_TERMINAL_HOOKS=$HOME/guard")
        let probe = try shell.run("bindkey '^I'")
        XCTAssertTrue(probe.text.contains("_coral_ti_tab"), probe.text.debugDescription)
        try FileManager.default.createFile(atPath: dir + "/guard/choices-off", contents: Data())
        // The script hears it at the next prompt.
        _ = try shell.run("true")
        let back = try shell.run("bindkey '^I'")
        XCTAssertTrue(back.text.contains("expand-or-complete"), back.text.debugDescription)
        try FileManager.default.removeItem(atPath: dir + "/guard/choices-off")
        _ = try shell.run("bindkey '^I' mine")
        let again = try shell.run("bindkey '^I'")
        XCTAssertTrue(again.text.contains(" mine"), again.text.debugDescription)
    }

    private func write(_ name: String, _ text: String) throws {
        let path = dir + "/" + name
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    /// `shell` as the host's default command starts it (minus login(1), which would bring back the real HOME), with
    /// the plan's variables, HOME at the scratch folder and `environment` as the variables the host already had.
    private func start(_ shell: String, environment: [String: String] = [:], session: UUID = UUID()) throws -> LiveShell {
        let folder = try XCTUnwrap(ShellIntegration.folder(hostExecutable: Self.hostPath))
        let plan = ShellIntegration.plan(shell: shell, folder: folder, environment: environment)
        var env = environment.merging(plan.environment.compactMapValues { $0 }) { _, new in new }
        env["HOME"] = dir
        env["LANG"] = "en_US.UTF-8"
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        env["BASH_SILENCE_DEPRECATION_WARNING"] = "1"
        hostPID = try spawnHost()
        let connection = try openHost()
        try connection.send(.open(OpenRequest(session: session, create: .init(
            cwd: dir, cols: 200, rows: 50, termProgramVersion: "0.1.0",
            argv: ["/bin/bash", "--noprofile", "--norc", "-c", plan.exec], env: env))))
        XCTAssertEqual(try connection.receive(timeout: 5), .attached(AttachedReply(session: session, created: true, outputStart: 0)))
        return LiveShell(connection)
    }

    private func openHost() throws -> HostConnection {
        let deadline = Date().addingTimeInterval(5)
        while true {
            if let connection = try? HostConnection.open(path: socketPath, expectedListener: Self.hostPath) { return connection }
            guard Date() < deadline else { throw LiveShell.Failure("coral-pty-host didn't start") }
            usleep(20_000)
        }
    }

    private func spawnHost() throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        let words = [Self.hostPath, "--socket", socketPath, "--idle-exit", "0"]
        let argv: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        // T1.9: the host keeps its shell key in the scratch folder (`ShellKey.testFolderKey`).
        var hostEnvironment = ProcessInfo.processInfo.environment
        hostEnvironment["CORAL_TERMINAL_TEST_SHELL_KEY_FOLDER"] = dir + "/guard"
        let envp: [UnsafeMutablePointer<CChar>?] = hostEnvironment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { envp.forEach { free($0) } }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, Self.hostPath, &actions, nil, argv, envp)
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EIO) }
        return pid
    }

    private func stop(_ pid: pid_t) {
        kill(pid, SIGTERM)
        for _ in 0..<100 {
            if waitpid(pid, nil, WNOHANG) == pid { return }
            usleep(20_000)
        }
        kill(pid, SIGKILL)
        waitpid(pid, nil, 0)
    }
    /// Agents start agents: `coral-terminal` is found by name in Coral's tabs (the bin folder is first on PATH while
    /// the hooks are on) and runs the app's own bundled CLI, so `coral-terminal help` works in any shell there.
    func testCoralTerminalRunsByNameFromTheBinFolder() throws {
        let bin = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/shell-integration/bin")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: bin.appendingPathComponent("coral-terminal").path))
        let run = Process()
        run.executableURL = URL(fileURLWithPath: "/bin/sh")
        run.arguments = ["-c", "command -v coral-terminal && coral-terminal help"]
        run.environment = ["PATH": bin.path + ":/usr/bin:/bin", "HOME": NSTemporaryDirectory()]
        let out = Pipe()
        run.standardOutput = out
        run.standardError = Pipe()
        try run.run()
        run.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(run.terminationStatus, 0, text)
        XCTAssertTrue(text.hasPrefix(bin.appendingPathComponent("coral-terminal").path), text)
        XCTAssertTrue(text.contains("coral-terminal start"), text)
    }
}

/// A session in the host, typed into and read through the host connection.
private final class LiveShell {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    /// One stretch of output: its OSC 133 and OSC 7 marks in order (without ESC ] and ST), and all of it as text.
    struct Chunk {
        var marks: [String]
        var text: String
    }

    private let connection: HostConnection
    private var output: [UInt8] = []
    /// Where the next chunk starts.
    private var cursor = 0

    init(_ connection: HostConnection) {
        self.connection = connection
    }

    deinit { connection.close() }

    func type(_ text: String) {
        try? connection.send(.input(Array(text.utf8)))
    }

    /// Types `command` and Enter, and returns the output up to the end of the next prompt (or `until`, for a shell
    /// that marks nothing).
    func run(_ command: String, until needle: String? = nil) throws -> Chunk {
        type(command + "\n")
        if let needle { return try waitFor(text: needle) }
        return try nextPrompt()
    }

    /// The output up to the next B mark: the end of a prompt.
    func nextPrompt() throws -> Chunk {
        try waitFor(mark: "133;B")
    }

    @discardableResult
    func waitFor(mark: String) throws -> Chunk {
        try waitFor(Array("\u{1b}]\(mark)\u{1b}\\".utf8))
    }

    func waitFor(text: String) throws -> Chunk {
        try waitFor(Array(text.utf8))
    }

    private func waitFor(_ needle: [UInt8], timeout: TimeInterval = 15) throws -> Chunk {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let end = find(needle) {
                let bytes = Array(output[cursor..<end])
                cursor = end
                return Chunk(marks: Self.marks(in: bytes), text: String(decoding: bytes, as: UTF8.self))
            }
            guard Date() < deadline else {
                throw Failure("Timed out waiting for \(String(decoding: needle, as: UTF8.self).debugDescription); got "
                              + String(decoding: output[cursor...], as: UTF8.self).debugDescription)
            }
            switch try connection.receive(timeout: max(0.05, deadline.timeIntervalSinceNow)) {
            case .output(let bytes): output += bytes
            case .exit(let code): throw Failure("The shell exited (\(code)); got " + String(decoding: output[cursor...], as: UTF8.self).debugDescription)
            default: break
            }
        }
    }

    /// The end of the first `needle` after the cursor.
    private func find(_ needle: [UInt8]) -> Int? {
        guard output.count - cursor >= needle.count else { return nil }
        for start in cursor...(output.count - needle.count) where output[start..<(start + needle.count)].elementsEqual(needle) {
            return start + needle.count
        }
        return nil
    }

    /// Every `ESC ] 133;…` and `ESC ] 7;…` up to its ST (ESC \ or BEL).
    static func marks(in bytes: [UInt8]) -> [String] {
        var marks: [String] = []
        var i = 0
        while i + 1 < bytes.count {
            guard bytes[i] == 0x1b, bytes[i + 1] == UInt8(ascii: "]") else {
                i += 1
                continue
            }
            var j = i + 2
            while j < bytes.count, bytes[j] != 0x07, !(bytes[j] == 0x1b && j + 1 < bytes.count && bytes[j + 1] == UInt8(ascii: "\\")) {
                j += 1
            }
            let body = String(decoding: bytes[(i + 2)..<min(j, bytes.count)], as: UTF8.self)
            if body.hasPrefix("133;") || body.hasPrefix("7;") { marks.append(body) }
            i = j + 1
        }
        return marks
    }
}

/// The variable a shell reads its key from (`ShellKey.environmentKey` in coral-pty-host, not compiled in here).
private enum ShellKeyName {
    static let variable = "CORAL_TERMINAL_SHELL_KEY"
}
