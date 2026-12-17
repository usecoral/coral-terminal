#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

// coral-hook: forwards a Claude Code (or, with `--agent codex`, Codex; with `--agent copilot --event
// <name>`, a Copilot CLI terminal session; with `--agent openCode`, an event from Coral's OpenCode plugin,
// already in the Claude Code shape) hook event to Coral.app over a Unix socket and prints Coral's
// reply (if any). It first tries the newest live link socket in ~/.coral/run, which Coral.app forwards
// to a server over its own ssh connection (the static Linux build runs there); sent that way, the process
// facts move into a `remote` block. Copilot payloads don't name their event, hence `--event`; Copilot runs
// started without a terminal (`-p`, VS Code, the Copilot app) send only their sessionStart, preCompact and
// userPromptSubmitted, for memory (given again on the first prompt after compaction). xAI's Grok CLI runs
// Claude Code's hooks too: it is told apart by `GROK_HOOK_EVENT` in the environment and tagged
// `"agent":"grok"`, so Claude's inherited env (its socket, its pid) never lands on a Grok session. Google's
// Antigravity CLI (`agy`) runs `coral-hook --agent antigravity` from ~/.gemini/config/hooks.json; its camelCase
// payload names its own event (`hookEventName`). Must never block or break the agent: every failure exits 0 silently.

// The stdio bridge's modes (Bridge.swift), ahead of the hook path: a link must not die to CORAL_HOOK_SKIP.
switch CommandLine.arguments.dropFirst().first {
case "--version":
    // Coral checks this before linking: a hook without the bridge gets reinstalled rather than failing quietly.
    _ = writeAll(1, Data("coral-hook \(hookProtocolVersion)\n".utf8))
    exit(0)
case "--bridge", "--bridge-client", "--relay-unix":
    signal(SIGPIPE, SIG_IGN)
    var args = Array(CommandLine.arguments.dropFirst())
    if args[0] == "--bridge-client" { runBridgeClient(Array(args.dropFirst())) }
    // Claude Code's inbox never answers, so a relay for it stops once the message is out.
    let sendOnly = args[0] == "--relay-unix" && args.last == "--send-only"
    if sendOnly { args.removeLast() }
    guard args.count == 2 else {
        _ = writeAll(2, Data("usage: coral-hook \(args[0]) <\(args[0] == "--bridge" ? "id" : "path")>\n".utf8))
        exit(1)
    }
    if args[0] == "--bridge" { runBridge(args[1]) }
    runRelayUnix(args[1], sendOnly: sendOnly)
default:
    break
}

// Coral's own background `claude -p` calls set CORAL_HOOK_SKIP so they never reach the app.
if let skip = ProcessInfo.processInfo.environment["CORAL_HOOK_SKIP"], !skip.isEmpty { exit(0) }

/// The final path component, as NSString's lastPathComponent (NSString isn't in FoundationEssentials).
func baseName(_ path: String) -> String {
    path.split(separator: "/").last.map(String.init) ?? path
}

/// True for the Claude Code process. `comm` is "claude" for some installs, but the native
/// installer runs a versioned binary (".../claude/versions/2.1.292"), so also check the exe path.
func isClaude(_ pid: pid_t, _ facts: ProcessFacts) -> Bool {
    if facts.comm == "claude" { return true }
    guard let path = exePath(pid) else { return false }
    return path.hasSuffix("/claude") || path.contains("/claude/versions/")
}

func findClaude() -> (pid: Int32?, tty: String?) {
    var pid = getppid()
    for _ in 0..<8 {
        guard pid > 1, let facts = processFacts(pid) else { break }
        if isClaude(pid, facts) { return (pid, facts.tty) }
        pid = facts.ppid
    }
    return (nil, processFacts(getppid())?.tty)
}

/// The nearest ancestor running a `codex` binary (Codex may run hooks through a shell), else the parent.
func findCodex() -> pid_t {
    var pid = getppid()
    for _ in 0..<8 {
        guard pid > 1, let facts = processFacts(pid) else { break }
        if let path = exePath(pid), path.hasSuffix("/codex") { return pid }
        pid = facts.ppid
    }
    return getppid()
}

/// Where a Codex hook runs: the TUI itself (it has the terminal), the CLI's shared daemon, or the
/// Desktop app-server.
func codexHost() -> (host: String, pid: Int32, tty: String?) {
    let pid = findCodex()
    if let tty = processFacts(pid)?.tty { return ("tui", pid, tty) }
    let path = exePath(pid) ?? ""
    if path.contains("/app-server-daemon/") { return ("daemon", pid, nil) }
    if path.contains(".app/Contents/") { return ("desktop", pid, nil) }
    return ("daemon", pid, nil)
}

/// The nearest ancestor running a `copilot` binary (the native session process; npm installs run it
/// under a node loader), with its TTY.
func findCopilot() -> (pid: pid_t, tty: String?)? {
    var pid = getppid()
    for _ in 0..<8 {
        guard pid > 1, let facts = processFacts(pid) else { break }
        if let path = exePath(pid), baseName(path) == "copilot" { return (pid, facts.tty) }
        pid = facts.ppid
    }
    return nil
}

/// The nearest ancestor running an `opencode` binary (the plugin runs inside it; the desktop app's
/// sidecar may be named `opencode-cli`), with its executable path and TTY.
func findOpenCode() -> (pid: pid_t, path: String, tty: String?)? {
    var pid = getppid()
    for _ in 0..<8 {
        guard pid > 1, let facts = processFacts(pid) else { break }
        if let path = exePath(pid), baseName(path).hasPrefix("opencode") {
            return (pid, path, facts.tty)
        }
        pid = facts.ppid
    }
    return nil
}

/// The nearest ancestor running a `grok` binary (`~/.grok/bin/grok` links to a versioned
/// `grok-<version>-<platform>` download), with its executable path and TTY.
func findGrok() -> (pid: pid_t, path: String, tty: String?)? {
    var pid = getppid()
    for _ in 0..<8 {
        guard pid > 1, let facts = processFacts(pid) else { break }
        if let path = exePath(pid) {
            let name = baseName(path)
            if name == "grok" || name.hasPrefix("grok-") { return (pid, path, facts.tty) }
        }
        pid = facts.ppid
    }
    return nil
}

/// The nearest ancestor running an `agy` binary (Antigravity CLI runs hooks as its own children), with its TTY.
/// agy updates itself while it runs: it renames the running binary to `agy.<n>.old` and puts the new one at `agy`,
/// so a long-running agy's path no longer ends in `agy`. Its `comm` keeps the name it started with.
func findAntigravity() -> (pid: pid_t, tty: String?)? {
    var pid = getppid()
    for _ in 0..<8 {
        guard pid > 1, let facts = processFacts(pid) else { break }
        if facts.comm == "agy" || exePath(pid).map({ baseName($0) == "agy" }) == true { return (pid, facts.tty) }
        pid = facts.ppid
    }
    return nil
}

/// The value of `--<name> <value>`, nil when absent or empty.
func argument(_ name: String) -> String? {
    let args = CommandLine.arguments
    guard let i = args.firstIndex(of: name), i + 1 < args.count, !args[i + 1].isEmpty else { return nil }
    return args[i + 1]
}

/// The value of `--agent <name>`, nil for Claude Code.
func agentArgument() -> String? { argument("--agent") }

/// All of stdin, nil on a read error.
func readStandardInput() -> Data? {
    var input = Data()
    var buffer = [UInt8](repeating: 0, count: 65536)
    while true {
        let n = read(0, &buffer, buffer.count)
        if n < 0 {
            if errno == EINTR { continue }
            return nil
        }
        if n == 0 { return input }
        input.append(contentsOf: buffer[0..<n])
    }
}

func run() {
    #if canImport(Darwin)
    // When the agent started this hook, on a clock every process on this Mac shares: hooks from one session may
    // arrive out of order, and Coral Terminal keeps only the newest (T3.1). `ts` is wall clock, in milliseconds.
    let started = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
    #endif
    // A closed socket must fail the write, not kill the hook (SO_NOSIGPIPE is Darwin-only).
    signal(SIGPIPE, SIG_IGN)
    guard let input = readStandardInput(),
          let payload = try? JSONDecoder().decode([String: JSONValue].self, from: input) else { return }

    // Grok runs Claude Code's hooks with no `--agent`; its own env names it. An explicit `--agent` still wins.
    let isGrokHook = !(ProcessInfo.processInfo.environment["GROK_HOOK_EVENT"] ?? "").isEmpty
    let agent = agentArgument() ?? (isGrokHook ? "grok" : nil)
    let hookEvent = argument("--event")
    var envelope: [String: JSONValue] = [
        "v": .int(1),
        "ts": .double(Date().timeIntervalSince1970 * 1000),
        "payload": .object(payload),
    ]
    #if canImport(Darwin)
    envelope["mono"] = .int(Int64(clamping: started))
    #endif
    if let agent {
        envelope["agent"] = .string(agent)
        if agent == "codex" {
            let (host, pid, tty) = codexHost()
            envelope["host"] = .string(host)
            envelope["pid"] = .int(Int64(pid))
            if let tty { envelope["tty"] = .string(tty) }
        } else if agent == "copilot" {
            if let hookEvent { envelope["event"] = .string(hookEvent) }
            if let home = ProcessInfo.processInfo.environment["COPILOT_HOME"], !home.isEmpty {
                envelope["copilotHome"] = .string(home)
            }
            // Only terminal sessions are tracked: VS Code (`--headless --stdio`), the Copilot app
            // (`--server`) and `copilot -p` have no one at a terminal to answer. They still get memory, at
            // the start and again on the first prompt after a compaction.
            let session = findCopilot().flatMap { s in s.tty.map { (s.pid, $0, Set(processArguments(s.pid))) } }
            if let (pid, tty, argv) = session,
               argv.isDisjoint(with: ["-p", "--prompt", "--server", "--headless", "--stdio", "--acp"]) {
                envelope["host"] = .string("tui")
                envelope["pid"] = .int(Int64(pid))
                envelope["tty"] = .string(tty)
                if !argv.isDisjoint(with: ["--allow-all-tools", "--allow-all", "--yolo"]) { envelope["allowAll"] = .bool(true) }
            } else {
                guard let hookEvent, ["sessionStart", "preCompact", "userPromptSubmitted"].contains(hookEvent)
                else { return }
                envelope["memoryOnly"] = .bool(true)
            }
        } else if agent == "openCode" {
            // The plugin's own listener, where Coral sends prompts for its sessions.
            if let sock = payload["coral_sock"]?.string, !sock.isEmpty { envelope["sock"] = .string(sock) }
            guard var oc = findOpenCode() else { return }
            var argv = processArguments(oc.pid)
            // OpenCode 2 runs plugins in a server: the shared background service (`serve --service`), or for a
            // `--standalone` terminal a `serve --stdio` child of it. That child's terminal is the session's.
            if argv.contains("--stdio"), let parent = processFacts(oc.pid)?.ppid, parent > 1,
               let facts = processFacts(parent), let path = exePath(parent),
               baseName(path).hasPrefix("opencode"), let tty = facts.tty {
                oc = (parent, path, tty)
                argv = processArguments(parent)
            }
            // The subcommand, if any: the first argument after the executable that isn't a flag.
            let command = argv.dropFirst().first { !$0.hasPrefix("-") }
            if ["run", "acp"].contains(command ?? "") {
                // `opencode run` rejects every permission itself and ACP clients (Zed, JetBrains) show their
                // own prompts: no one to answer from Coral, so memory only, like Copilot's headless runs.
                guard payload["hook_event_name"]?.string == "SessionStart" else { return }
                envelope["memoryOnly"] = .bool(true)
            } else {
                envelope["pid"] = .int(Int64(oc.pid))
                if oc.path.contains(".app/Contents/") {
                    envelope["host"] = .string("desktop")
                } else if let tty = oc.tty, !["serve", "web"].contains(command ?? "") {
                    envelope["host"] = .string("tui")
                    envelope["tty"] = .string(tty)
                } else {
                    // `opencode serve` / `web`: sessions answered from Coral, with no terminal to show.
                    envelope["host"] = .string("daemon")
                }
                if argv.contains("--auto") { envelope["allowAll"] = .bool(true) }
            }
        } else if agent == "grok" {
            // Never `sock`: a Grok started from a Claude Code terminal inherits CLAUDE_CODE_MESSAGING_SOCKET,
            // and that inbox is Claude's, not this session's.
            if let grok = findGrok() {
                envelope["pid"] = .int(Int64(grok.pid))
                if grok.path.contains(".app/Contents/") {
                    envelope["host"] = .string("desktop")
                } else if let tty = grok.tty {
                    envelope["host"] = .string("tui")
                    envelope["tty"] = .string(tty)
                } else {
                    envelope["host"] = .string("daemon")
                }
            } else {
                envelope["pid"] = .int(Int64(getppid()))
            }
        } else if agent == "antigravity" {
            // Never `sock`: an agy started from a Claude Code terminal inherits CLAUDE_CODE_MESSAGING_SOCKET.
            // Only interactive terminal sessions are tracked: `agy -p` soft-denies anything that would ask, and an
            // ACP client (`agy acp`) shows its own prompts. They still get memory at the start.
            let session = findAntigravity().flatMap { s in s.tty.map { (s.pid, $0, processArguments(s.pid)) } }
            if let (pid, tty, argv) = session, argv.dropFirst().first != "acp",
               Set(argv).isDisjoint(with: ["-p", "--print", "--prompt"]) {
                envelope["host"] = .string("tui")
                envelope["pid"] = .int(Int64(pid))
                envelope["tty"] = .string(tty)
                if argv.contains("--dangerously-skip-permissions") { envelope["allowAll"] = .bool(true) }
            } else {
                guard payload["hookEventName"]?.string == "SessionStart" else { return }
                envelope["memoryOnly"] = .bool(true)
            }
        } else if agent == "pi" {
            // Coral Terminal's pi extension runs this from inside pi: its parent is pi, and pi's terminal is the
            // tab's. A host keeps a hook only when it names its terminal (and runs in it), so without it every pi ask
            // and session report would be dropped.
            let pid = getppid()
            envelope["pid"] = .int(Int64(pid))
            if let tty = processFacts(pid)?.tty {
                envelope["host"] = .string("tui")
                envelope["tty"] = .string(tty)
            }
        } else {
            envelope["pid"] = .int(Int64(getppid()))
        }
    } else {
        let (pid, tty) = findClaude()
        if let pid { envelope["pid"] = .int(Int64(pid)) }
        if let tty { envelope["tty"] = .string(tty) }
        // Claude Code's cross-session inbox socket; /status shows it as "uds:<path>".
        if var sock = ProcessInfo.processInfo.environment["CLAUDE_CODE_MESSAGING_SOCKET"], !sock.isEmpty {
            if sock.hasPrefix("uds:") { sock.removeFirst(4) }
            if !sock.isEmpty { envelope["sock"] = .string(sock) }
        }
    }

    // The envelope depends on the route, so connect first: a live link, else this server's relay daemon (started
    // here when relay mode is on and it isn't running), else on a Mac, Coral itself and every Coral Terminal session
    // host: each shows the ask (a host keeps only hooks from its own sessions' terminals and closes the rest at once),
    // and the first answer wins (`readFirstReply`).
    // pi's asks (Coral Terminal's pi extension) go only to Coral Terminal, which shows them in Coral Island and on the
    // phone itself: Coral.app doesn't know pi and would take it for Claude Code, and pi over a link isn't supported.
    let terminalOnly = agent == "pi"
    var connected: (fd: Int32, via: Route)? = terminalOnly ? nil
        : connectFirst(socketCandidates()) ?? startRelay().map { ($0, Route.relay) }
    var terminalFDs: [Int32] = []
    if connected == nil {
        if !terminalOnly { connected = connectFirst(coralAppCandidates()) }
        terminalFDs = connectAll(terminalCandidates())
    }
    guard connected != nil || !terminalFDs.isEmpty else { return }
    let via = connected?.via ?? .local
    defer {
        if let connected { close(connected.fd) }
        terminalFDs.forEach { close($0) }
    }
    if via == .link {
        // Coral.app checks a top-level pid with kill(pid, 0) and connects to `sock` on the Mac: a server's
        // values must never land there.
        let env = ProcessInfo.processInfo.environment
        var remote: [String: JSONValue] = [:]
        let host = hostName()
        if !host.isEmpty { remote["hostname"] = .string(host) }
        if let boot = bootID() { remote["bootId"] = .string(boot) }
        for key in ["pid", "tty", "sock"] {
            if let value = envelope.removeValue(forKey: key) { remote[key] = value }
        }
        if let ssh = env["SSH_CONNECTION"], !ssh.isEmpty { remote["sshConnection"] = .string(ssh) }
        if let tmux = env["TMUX"], !tmux.isEmpty { remote["tmux"] = .string(tmux) }
        envelope["remote"] = .object(remote)
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    guard var line = try? encoder.encode(envelope) else { return }
    line.append(0x0A)
    // A Coral that stopped reading (hung, or a link nobody drains) must not hold the agent: fail open.
    if let connected {
        guard writeAll(connected.fd, line, timeout: connectTimeout) else { return }
        shutdown(connected.fd, Int32(SHUT_WR))
    }
    // Coral Terminal's hosts, all alike: one that doesn't take the envelope at once just isn't asked, so a stuck one
    // never slows an agent down or keeps the hook from the host that runs it.
    terminalFDs = terminalFDs.filter { host in
        if writeAll(host, line, timeout: secondListenerTimeout) {
            shutdown(host, Int32(SHUT_WR))
            return true
        }
        close(host)
        return false
    }
    // Coral Terminal is one of the listeners: only it answers an MCP form.
    let terminalListens = !terminalFDs.isEmpty
    guard connected != nil || terminalListens else { return }

    let event = payload["hook_event_name"]?.string
    // PermissionRequest, Claude Code's PermissionDenied (an auto mode block the user may allow), its MCP form, and a
    // Codex or Copilot question on PreToolUse, wait for an answer from the island; Coral closes the
    // connection once the prompt is answered or dropped. The installer's hook timeout bounds the wait.
    let codexQuestion = agent == "codex" && event == "PreToolUse"
        && payload["tool_name"]?.string == "request_user_input"
    let copilotWaits = agent == "copilot" && (hookEvent == "permissionRequest"
        || (hookEvent == "preToolUse" && payload["toolName"]?.string == "ask_user"))
    let antigravityQuestion = agent == "antigravity" && payload["hookEventName"]?.string == "PreToolUse"
        && payload["toolCall"]?["name"]?.string == "ask_question"
    let autoModeBlock = agent == nil && event == "PermissionDenied"
    // Claude Code's MCP form waits for this hook before it draws its own, so it is held only where a card can answer
    // it: Coral Terminal (Coral.app closes it unanswered, and Claude then draws the form). A URL form isn't held.
    let form = agent == nil && event == "Elicitation" && terminalListens
        && (payload["mode"]?.string ?? "form") == "form"
    // Anything else gets a short wait, for the context or note Coral may add to it (Coral Terminal's host closes a
    // routine hook at once, so only Coral.app's replies use it).
    let waits = event == "PermissionRequest" || autoModeBlock || codexQuestion || copilotWaits || antigravityQuestion
        || form
    let timeout: Double = waits ? 86_400 : 3
    // Over a link, Coral sends keepalives every 15 s (the relay daemon too); silence means the Mac or the network is gone.
    // Coral Terminal answers only asks: for anything else its reply isn't waited for.
    if !waits {
        // A host reads a hook only once it has checked the sender runs in one of its sessions' terminals, which needs
        // this process alive: stay until every host has closed its end (at once, it never answers a routine hook).
        if !terminalFDs.isEmpty { _ = readFirstReply(terminalFDs, timeout: routineCloseWait) }
        terminalFDs.forEach { close($0) }
        terminalFDs = []
    }
    let listeners = (connected.map { [$0.fd] } ?? []) + terminalFDs
    let reply: Data?
    if listeners.count > 1 {
        reply = readFirstReply(listeners, timeout: timeout)?.reply
    } else if let only = listeners.first {
        reply = readReply(only, timeout: timeout, idle: via == .local ? nil : 45)
    } else {
        // A routine hook with only Coral Terminal listening: its hosts never reply to one.
        return
    }
    guard let reply, var text = String(data: reply, encoding: .utf8),
          !text.allSatisfy(\.isWhitespace) else { return }
    if !text.hasSuffix("\n") { text += "\n" }
    _ = writeAll(1, Data(text.utf8))
}

run()
exit(0)
