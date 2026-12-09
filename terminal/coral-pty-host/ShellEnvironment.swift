import Foundation
// The tests compile this file in next to TerminalKit's sources, which they then have without an import.
#if !TERMINALKIT_COMPILED_IN
import TerminalKit
#endif

/// The environment every shell starts from (report answer 5): an allowlist, whoever started the host. launchd gives
/// an agent only a few variables, but `launchctl setenv` adds to them, and a host started by a window (Debug,
/// tests, the gate, or before the agent is registered) inherits whatever started the app: an agent's `GH_TOKEN`, a
/// Claude Code session's `CLAUDE_CODE_MESSAGING_TOKEN`, `DYLD_*`, `BASH_ENV`. None of that may reach a shell.
/// `login -p` keeps what it is given, so this is what the login shell's own files build on.
///
/// Pure.
enum ShellEnvironment {
    /// Kept from the host's environment. `CORAL_TERMINAL_SHELL_INTEGRATION=0` still turns the integration off.
    static let keptFromHost: Set<String> = [
        "HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "PATH", "SSH_AUTH_SOCK", "__CF_USER_TEXT_ENCODING",
        ShellIntegration.switchKey,
    ]

    /// `host` cut down to `keptFromHost`, then this terminal's own variables, then `locale`: only what passes
    /// `OpenRequest.Create.isLocaleKey` and `isLocaleValue` (the caller's `checkedLocale.kept` already does), so neither
    /// `LC_TERMINAL` nor a lowercase `LC_x` nor an odd value gets through whoever calls this. The shell integration and
    /// a Debug `create.env` come after this, in `Session.launch`.
    static func make(host: [String: String], session: UUID, termProgramVersion: String,
                     locale: [String: String]) -> [String: String] {
        var env = host.filter { keptFromHost.contains($0.key) }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "CoralTerminal"
        env["TERM_PROGRAM_VERSION"] = termProgramVersion
        env["CORAL_TERMINAL_TAB"] = session.uuidString
        for (key, value) in locale
        where OpenRequest.Create.isLocaleKey(key) && OpenRequest.Create.isLocaleValue(value) { env[key] = value }
        return env
    }
}
