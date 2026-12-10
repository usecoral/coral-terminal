import Darwin
import Foundation

/// Coral's own shell integration (`ShellIntegration/` in the repo, `Contents/Resources/shell-integration` in the
/// app): scripts for zsh, bash and fish that mark each prompt and command with OSC 133 and report the folder with
/// OSC 7. They load without touching the user's dotfiles: zsh through ZDOTDIR, bash through `--init-file`, fish
/// through XDG_DATA_DIRS. Each script removes itself from what children inherit.
///
/// `plan` is pure, so the tests check it on its own; the host passes its own bundle's folder, never a path a
/// client sent. Kept free of TerminalKit so the tests can compile it in on its own.
enum ShellIntegration {
    /// `CORAL_TERMINAL_SHELL_INTEGRATION=0` in the host's environment turns it off (until a setting does).
    static let switchKey = "CORAL_TERMINAL_SHELL_INTEGRATION"
    /// The user's own ZDOTDIR while ours is in place; our .zshenv puts it back first thing.
    static let savedZDOTDIRKey = "CORAL_TERMINAL_ZDOTDIR"
    /// Set when XDG_DATA_DIRS wasn't, so the fish script unsets it again.
    static let xdgUnsetKey = "CORAL_TERMINAL_XDG_UNSET"
    /// What fish uses when XDG_DATA_DIRS is unset.
    static let fishDefaultDataDirs = "/usr/local/share:/usr/share"
    /// The app's guard folder (T3.5): each shell's agent launchers (`bin/`) read the app's hook files there.
    static let hooksKey = "CORAL_TERMINAL_HOOKS"
    /// The files each shell needs, relative to the folder.
    static let zshEnv = "zsh/.zshenv"
    static let bashInit = "bash/coral.bash"
    static let fishConf = "fish/vendor_conf.d/coral-terminal.fish"

    enum Kind: Equatable {
        case zsh, bash, fish
    }

    struct Plan: Equatable {
        /// What the login command's `bash -c` runs.
        var exec: String
        /// Variables to set (a value) or remove (nil) in the shell's environment.
        var environment: [String: String?]
    }

    static func kind(ofShell shell: String) -> Kind? {
        switch (shell as NSString).lastPathComponent {
        case "zsh": return .zsh
        case "bash": return .bash
        case "fish": return .fish
        default: return nil
        }
    }

    /// How to start `shell` with the integration in `folder` (nil: none), given the environment the shell would
    /// otherwise get. Unknown shells, no folder or the switch set to 0 give today's plain `exec -l <shell>`.
    static func plan(shell: String, folder: String?, environment: [String: String]) -> Plan {
        let plain = Plan(exec: "exec -l \(quote(shell))", environment: [:])
        guard environment[switchKey] != "0", let folder, let kind = kind(ofShell: shell) else { return plain }
        switch kind {
        case .zsh:
            let ours = folder + "/zsh"
            let theirs = environment["ZDOTDIR"].flatMap { $0 == ours ? nil : $0 }
            // Removed when there's none: a value already there would be taken for the user's own.
            return Plan(exec: plain.exec, environment: ["ZDOTDIR": ours, savedZDOTDIRKey: theirs])
        case .bash:
            // Interactive, not login: a login bash ignores --init-file, so coral.bash reads the login files itself.
            return Plan(exec: "exec -a bash \(quote(shell)) --init-file \(quote(folder + "/" + bashInit))",
                        environment: [:])
        case .fish:
            // fish reads <entry>/fish/vendor_conf.d for each XDG_DATA_DIRS entry. A colon would split the entry.
            guard !folder.contains(":") else { return plain }
            let given = environment["XDG_DATA_DIRS"].flatMap { $0.isEmpty ? nil : $0 }
            let others = (given ?? fishDefaultDataDirs).split(separator: ":", omittingEmptySubsequences: false)
                .filter { $0 != folder }
            // With none set before, the script unsets it again, so children don't inherit fish's defaults.
            return Plan(exec: plain.exec,
                        environment: ["XDG_DATA_DIRS": ([folder] + others.map(String.init)).joined(separator: ":"),
                                      xdgUnsetKey: given == nil ? "1" : nil])
        }
    }

    static func apply(_ changes: [String: String?], to environment: [String: String]) -> [String: String] {
        var environment = environment
        for (key, value) in changes { environment[key] = value }
        return environment
    }

    /// `<bundle>/Contents/Resources/shell-integration` for a host at `<bundle>/Contents/Helpers/<name>`, if it has
    /// every shell's file.
    static func folder(hostExecutable: String) -> String? {
        let contents = ((hostExecutable as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        let folder = contents + "/Resources/shell-integration"
        let files = [zshEnv, bashInit, fishConf]
        return files.allSatisfy({ FileManager.default.isReadableFile(atPath: folder + "/" + $0) }) ? folder : nil
    }

    /// This host's folder: from its real path, like `PeerPolicy.forThisHost`. Checked again for every shell, so
    /// an app moved while its host runs gives new shells no integration instead of a folder that is gone.
    static var bundledFolder: String? { PeerPolicy.processPath(getpid()).flatMap(folder(hostExecutable:)) }

    /// The user's login shell, /bin/zsh if the account names none.
    static func loginShell() -> String {
        guard let pw = getpwuid(getuid()), let shell = pw.pointee.pw_shell else { return "/bin/zsh" }
        let path = String(cString: shell)
        return path.isEmpty ? "/bin/zsh" : path
    }

    /// The plan for the user's own shell, as the host starts it by default.
    static func forLoginShell(environment: [String: String]) -> Plan {
        plan(shell: loginShell(), folder: bundledFolder, environment: environment)
    }

    /// Single-quotes `s` for a POSIX shell, the same as `TerminalKit.Shell.quote`.
    static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
