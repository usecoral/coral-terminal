import Darwin
import Foundation

/// AS1: which tab's main agent runs a `coral-terminal` act (docs/41 §2.1). The proof is the kernel's, as a hook's is
/// (`HookListener`): the face's pid, from its socket's audit token, must run on exactly one of this host's session
/// terminals, the leader of that terminal's foreground group (the agent) must be at most `maxHops` parents up, with
/// only the agent's own tool shell between it and the face (`isToolShellChain`), and that foreground program must be
/// an agent. Stricter than a hook's `PeerTTY.isMainAgent`: a hook may come from any of the agent's children, but a
/// program the agent runs (`node build.js`, an MCP server) must not speak for it here.
/// `$CORAL_TERMINAL_TAB` is a hint only: when sent, it must name the tab proven, never the other way round.
///
/// Pure: every look at the kernel comes in as a closure, so the tests fake the process tree.
enum FaceCaller {
    enum Refusal: Error, Equatable {
        /// The face runs on no session's terminal, on more than one, or names another tab.
        case notFromTab
        /// It runs in a tab, but not as that tab's agent (a script, a nested agent, a shell).
        case notMainAgent

        var words: String {
            switch self {
            case .notFromTab: "Not from a Coral tab"
            case .notMainAgent: "Only the agent in a Coral tab can do this"
            }
        }
    }

    /// - Parameters:
    ///   - peer: the face's pid.
    ///   - sessions: every live session with its terminal (`Session.ttyName`).
    ///   - runsOn: whether a pid (or an ancestor) has the terminal as its controlling terminal (`PeerTTY.runs`).
    ///   - leader: the leader of a session's foreground process group (`Describe.foreground`).
    ///   - parent: a pid's parent (`PeerPolicy.parentPID`).
    ///   - path: a pid's executable, real path (`PeerPolicy.processPath`).
    ///   - isAgent: whether a session's foreground program is a known agent (not a shell, not unknown).
    ///   - claimedTab: the act's `tab` hint, if it sent one.
    static func prove(peer: pid_t, sessions: [(id: UUID, tty: String)], runsOn: (pid_t, String) -> Bool,
                      leader: (UUID) -> pid_t?, parent: (pid_t) -> pid_t?, path: (pid_t) -> String?,
                      isAgent: (UUID) -> Bool, claimedTab: String?) -> Result<UUID, Refusal> {
        let found = sessions.filter { runsOn(peer, $0.tty) }
        // A process descends from one session's shell only; two would be a terminal this host can't tell apart.
        guard found.count == 1, let session = found.first?.id else { return .failure(.notFromTab) }
        if let claimedTab, claimedTab != session.uuidString { return .failure(.notFromTab) }
        guard let leader = leader(session), isToolShellChain(peer: peer, leader: leader, parent: parent, path: path),
              isAgent(session) else { return .failure(.notMainAgent) }
        return .success(session)
    }

    /// The most parents from the face up to the agent: its tool shell, a login shell inside it, Codex's sandbox.
    static let maxHops = 3

    /// True when `leader` is at most `maxHops` parents above `peer` and only the agent's own way of running a command
    /// stands between them:
    /// - nothing: the agent, or a tool shell it started that ran the face in its place (`zsh -lc 'coral-terminal …'`
    ///   execs a lone command, and so does `sandbox-exec`, so Codex's commands come straight from Codex);
    /// - known shells, or Codex's `sandbox-exec` with a shell: what an agent's Bash tool runs a command in;
    /// - next to the leader, the agent's own native binary when the leader is its launcher (`node codex.js` on a Node
    ///   with no `execve` keeps running and spawns the binary), with any of the above below it.
    /// Anything else between (node, python, an MCP server, make) is a program the agent runs, which may be running
    /// what a repo says.
    static func isToolShellChain(peer: pid_t, leader: pid_t, parent: (pid_t) -> pid_t?, path: (pid_t) -> String?) -> Bool {
        var between: [String] = []
        var current = peer
        for _ in 0..<maxHops {
            guard let up = parent(current), up > 1 else { return false }
            if up == leader {
                if let nearest = between.last, isNativeAgent(nearest), path(leader).map(isLauncher) == true {
                    between.removeLast()
                }
                guard !between.isEmpty else { return true }
                return between.contains(where: isShell) && between.allSatisfy { isShell($0) || $0 == sandbox }
            }
            guard let upPath = path(up) else { return false }
            between.append(upPath)
            current = up
        }
        return false
    }

    /// An agent's native binary that its npm package runs: Codex's, under `node_modules/@openai/codex`, in either
    /// layout (`…/@openai/codex/vendor/<triple>/codex/codex`, or the platform package
    /// `…/@openai/codex/node_modules/@openai/codex-darwin-arm64/vendor/<triple>/bin/codex`). Its helpers
    /// (`codex-code-mode-host`) are not the agent.
    static func isNativeAgent(_ path: String) -> Bool {
        guard !path.contains("/../"), let package = path.range(of: "/node_modules/@openai/codex/", options: .backwards) else {
            return false
        }
        let rest = path[package.upperBound...].split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        // vendor/<triple>/codex/codex
        if rest.count == 4, rest[0] == "vendor", rest[2] == "codex", rest[3] == "codex" { return true }
        // node_modules/@openai/codex-<platform>/vendor/<triple>/bin/codex
        return rest.count == 7 && rest[0] == "node_modules" && rest[1] == "@openai" && rest[2].hasPrefix("codex-")
            && rest[3] == "vendor" && rest[5] == "bin" && rest[6] == "codex"
    }

    /// The runtime an npm agent's launcher script runs in.
    static func isLauncher(_ path: String) -> Bool {
        ["node", "bun", "deno"].contains((path as NSString).lastPathComponent)
    }

    /// Codex's macOS sandbox wrapper.
    static let sandbox = "/usr/bin/sandbox-exec"
    static let shellNames: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "tcsh", "csh", "fish"]

    /// A shell by its real executable path: the system's (`/bin`, `/usr/bin`), or Homebrew's, whose `bin` links
    /// resolve into its Cellar (`/opt/homebrew/Cellar/bash/5.2.37/bin/bash`).
    static func isShell(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        guard shellNames.contains(name) else { return false }
        let folder = (path as NSString).deletingLastPathComponent
        if ["/bin", "/usr/bin", "/opt/homebrew/bin", "/usr/local/bin"].contains(folder) { return true }
        for cellar in ["/opt/homebrew/Cellar/", "/usr/local/Cellar/"] where path.hasPrefix(cellar) {
            // <cellar>/<formula>/<version>/bin/<name>, the formula being the shell itself.
            let parts = path.dropFirst(cellar.count).split(separator: "/")
            return parts.count == 4 && parts[0] == name && parts[2] == "bin" && !parts[1].contains("..")
        }
        return false
    }
}
