import CoralParts
import Darwin
import Foundation
import TerminalKit

// coral-terminal: the agent face of Coral Terminal (T0.12 step 3). An agent runs it to learn every session's state in
// a few tokens, and `wait` blocks until something changes, so it never polls. It answers no ask. AS1: the agent in a
// tab may also start, message, wait for, read and stop other agent tabs; the host proves which tab calls. In Release
// all of it is off until the person turns on Settings › Agents › Agents can start agents.

let baseHelp = """
    coral-terminal: every Coral Terminal session's state, one line each, and other agent tabs to work with.

      coral-terminal state [--json] [--ids]
      coral-terminal wait --since SEQ [--timeout SECONDS] [--json]
      coral-terminal start KIND [--model M] [--task TEXT|-] [--worktree [BRANCH]] [--from REF] [--project NAME] [--on MACHINE] [--name TITLE]
      coral-terminal send ALIAS (TEXT|-)
      coral-terminal wait ALIAS... [--until done|stop|ask|any] [--timeout S] [--after SEQ]
      coral-terminal read ALIAS [--last|--turn N] [--max BYTES]
      coral-terminal stop ALIAS...
      coral-terminal list --mine
      coral-terminal group rename TEXT | group add ALIAS | group remove ALIAS | group new NAME ALIAS...
      coral-terminal preview open URL | look [--from ID] | click ID | click --text TEXT | type ID TEXT [--enter]
                     | scroll ID | scroll --by PX | size fit|100|tablet|phone | log | shot
                                         this tab's Coral preview, for its agent (asked once per project)
      coral-terminal mcp                     the same as an MCP server on stdio (Claude Code and Codex get it from Coral)
      coral-terminal do ACTION [ARGS...]    reserved for window actions; exits 6 until it is ready
      coral-terminal mods ... | blocks      reserved for changing the window by writing files; exit 6 until ready

    Line fields, in this order:
      SEQ ALIAS AGENT STATE [KIND TOOL "SUBJECT" OPTIONS]
    SEQ: when the line last changed. The last line, @SEQ, is the newest: pass it to `wait --since`.
    ALIAS: c1, c2, ... (`state --ids` maps them to session ids).
    AGENT: cc Claude Code, cx Codex, oc OpenCode, cp Copilot, gk Grok, sh shell.
    STATE: run, idle, ask, done, err, gone.
    For ask: KIND perm, q, plan, form, net or secret; the TOOL; the SUBJECT (JSON string, at most 80 characters, none
    for secret); how many OPTIONS the agent offers.
    --json: one object per line, keys q t a s k n c o (the same fields).
    wait prints only lines that changed after SEQ, then @SEQ; it exits 1 with no output when the timeout (default 30)
    passes first.

    Acting on other tabs (only the agent in a Coral tab may):
    KIND: claude, codex, copilot, opencode, antigravity or default. - reads TEXT from stdin (at most 32 KB).
    wait ALIAS... prints "ALIAS done", "ALIAS ask" or "ALIAS gone" as each gets there (--until, default done; --timeout,
    default 600), then @SEQ; on timeout "timeout ALIAS..." and exit 1. --after SEQ: only a turn that began after SEQ.
    stop sends Ctrl-C and prints "stopped ALIAS" once the agent left its tab, or "interrupted ALIAS" when it is still
    open after 2 s (its turn ended; stop it again to end it). list --mine says "ended" for an agent that left.
    send reaches the tabs this one started, and once each one the person mentioned to it (@c7 in their message).
    Exit codes: 0 ok, 1 no or timeout, 2 usage, 3 no window, 4 a limit, 5 not from a Coral tab, 6 off.
    """
#if MISSIONS
let missionHelp = """

    Missions (in builds with them; the lead of a mission and its steps' agents):
      coral-terminal mission propose --title TEXT --steps JSON|- [--body TEXT|-]
      coral-terminal mission start-step STEP | step-done | decide --questions JSON|- | land [--judge TEXT] | status | usage
    """
#else
let missionHelp = ""
#endif
#if MAKE_IT_YOURS
// What is ready of `mods`: the same list the guide and the skill print.
let help = baseHelp + missionHelp + "\n\nChanging the window by writing files:\n"
    + PartGuide.commands.map { "  coral-terminal mods \($0.usage)" }.joined(separator: "\n")
    + "\n  coral-terminal guard --room PATH --mod ID [--mod ID …] --tool PATH [--log FILE]   Coral's hook for an agent building from a recipe"
#else
let help = baseHelp + missionHelp
#endif

func fail(_ message: String, code: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data("coral-terminal: \(message)\n".utf8))
    exit(code)
}

/// This bundle, from the real path of this executable (`<bundle>/Contents/Helpers/coral-terminal`).
func bundlePath() -> String {
    var size: UInt32 = 0
    _ = _NSGetExecutablePath(nil, &size)
    var buf = [CChar](repeating: 0, count: Int(size) + 1)
    guard _NSGetExecutablePath(&buf, &size) == 0, let real = realpath(buf, nil) else { fail("can't find its own folder") }
    defer { free(real) }
    return (0..<3).reduce(String(cString: real)) { path, _ in (path as NSString).deletingLastPathComponent }
}

/// The host's socket: this bundle's, or (Debug, for tests) the one `--socket` names.
var socketOverride: String?

/// Connects to this bundle's session host, wherever it listens for the face (P8.12). The launchd agent's host (which
/// serves the app over XPC, so it is the one the window uses when it runs) on its face socket first, then a socket host
/// on its session socket. Each with a file is tried, and the next on any failure: an older socket host left beside the
/// agent's, say, refuses the face. The most telling error is thrown: one from a host that answered over "nothing listens".
@MainActor
func openHost(version: Int) throws -> HostConnection {
    try openHost(at: hostPlace(), version: version)
}

/// `openHost`, and once more half a second later when something listens but the connection failed: a host can be
/// mid hand-over (T0.13) or busy for a moment. An older host's version refusal isn't retried.
func openHostOnceMore(at place: HostPlace, version: Int) throws -> HostConnection {
    do {
        return try openHost(at: place, version: version)
    } catch HostConnectionError.host(let text) where text.contains("session host is version") {
        throw HostConnectionError.host(text)
    } catch where !nothingListens(error) {
        usleep(500_000)
        return try openHost(at: place, version: version)
    }
}

/// True when no socket of this bundle's host exists or none accepts: Coral Terminal isn't running.
func nothingListens(_ error: Error) -> Bool {
    if case .system(let call, let code)? = error as? SocketError { return call == "connect" && (code == ENOENT || code == ECONNREFUSED) }
    return false
}

/// Where this bundle's host may listen for the face, worked out once per call (the MCP server's calls run off the main
/// thread, so the server works it out on the main thread before each one).
struct HostPlace: Sendable {
    let paths: [String]
    let listener: String
    /// Debug, for the tests: only this socket.
    let override: String?
}

@MainActor
func hostPlace() -> HostPlace {
    let bundle = bundlePath()
    let session = HostSocket.buildPath(bundlePath: bundle)
    return HostPlace(paths: [HostSocket.faceAgentPath(hostSocket: session), session],
                     listener: bundle + "/Contents/Helpers/coral-pty-host", override: socketOverride)
}

func openHost(at place: HostPlace, version: Int) throws -> HostConnection {
    let listener = place.listener
    if let override = place.override { return try HostConnection.open(path: override, expectedListener: listener, version: version) }
    var noHost: Error = SocketError.system(call: "connect", errno: ENOENT)
    var answered: Error?
    for path in place.paths where access(path, F_OK) == 0 {
        do {
            return try HostConnection.open(path: path, expectedListener: listener, version: version)
        } catch where HostSocket.isNoHost(error) {
            noHost = error
        } catch {
            answered = answered ?? error
        }
    }
    throw answered ?? noHost
}

@MainActor
func ask(_ request: FaceRequest) -> (seq: UInt64, text: String) {
    let connection: HostConnection
    do {
        connection = try openHost(version: FrameType.faceRequest.sinceVersion)
    } catch {
        fail("Coral Terminal isn't running, or its session host refused this (\(error))")
    }
    defer { connection.close() }
    do {
        try connection.send(.faceRequest(request))
        let limit = TimeInterval(request.timeoutMs) / 1000 + 5
        switch try connection.receive(timeout: limit) {
        case .face(let seq, let text)?: return (seq, text)
        case .error(let text)?: fail(text)
        default: fail("the session host closed the connection")
        }
    } catch {
        fail("\(error)")
    }
}

/// AS1: an act on other agent tabs. Prints each reply's lines as they come and exits with the last one's code.
@MainActor
func runAct(_ argv: [String]) -> Never {
    var argv = argv
    #if DEBUG
    // Debug, for the tests: the host's socket.
    if let i = argv.firstIndex(of: "--socket"), i + 1 < argv.count {
        socketOverride = argv[i + 1]
        argv.removeSubrange(i...(i + 1))
    }
    #endif
    let act: FaceAct
    let parsed = FaceActParse.parse(argv, tab: ProcessInfo.processInfo.environment["CORAL_TERMINAL_TAB"]) {
        // One byte past the cap, so the parser can tell "too long" from "just fits".
        try? FileHandle.standardInput.read(upToCount: FaceActCaps.valueBytes + 1).map { Array($0) } ?? []
    }
    switch parsed {
    case .success(let a): act = a
    case .failure(let failure): fail(failure.message, code: FaceExit.usage.rawValue)
    }
    switch performAct(act, at: hostPlace(), lines: { lines in
        FileHandle.standardOutput.write(Data(lines.map { plain($0) + "\n" }.joined().utf8))
    }) {
    case .done(let code): exit(code.rawValue)
    case .failed(let code, let words): fail(words, code: code)
    }
}

/// How an act ended: the host's final code, or it never got one (the words say why, with the exit code).
enum ActEnd: Sendable {
    case done(FaceExit)
    case failed(Int32, String)
}

/// Sends `act` to the host on a connection of its own and hands each reply's lines to `lines` as they come. Safe off
/// the main thread.
func performAct(_ act: FaceAct, at place: HostPlace, lines: ([String]) -> Void) -> ActEnd {
    let connection: HostConnection
    do {
        connection = try openHostOnceMore(at: place, version: FrameType.faceAct.sinceVersion)
    } catch HostConnectionError.host(let text) where text.contains("session host is version") {
        return .failed(1, "Coral Terminal's session host is older than this command: quit Coral Terminal and open it again")
    } catch where nothingListens(error) {
        return .failed(FaceExit.noWindow.rawValue, "Coral Terminal isn't running: open it, then ask again")
    } catch {
        // Something listens but the connection failed. Saying "isn't running" here sent people looking in the wrong
        // place (2026-12-11: a long-lived MCP server failed every call while Coral ran); the real reason helps.
        return .failed(FaceExit.noWindow.rawValue,
                       "Coral Terminal's session host didn't take this (\(error)). Ask again; if it keeps failing, "
                       + "restart Coral's tools for this agent (in Claude Code: /mcp, then reconnect coral-terminal)")
    }
    defer { connection.close() }
    // The host answers in its own time (a wait, the person's consent card for a start); this is only a backstop.
    let limit: TimeInterval = switch act.verb {
    case .wait: TimeInterval(min(max(Int(act.args["timeout"] ?? "") ?? 600, 1), 3600)) + 30
    case .start: 180
    default: 60
    }
    do {
        try connection.send(.faceAct(act))
        while true {
            switch try connection.receive(timeout: limit) {
            case .faceActReply(let reply)? where reply.id == act.id:
                lines(reply.lines)
                if reply.final { return .done(reply.code) }
            case .error(let text)?:
                return .failed(1, text)
            case nil:
                return .failed(1, "the session host closed the connection")
            default:
                continue
            }
        }
    } catch HostConnectionError.timedOut {
        return .failed(1, "No answer from Coral")
    } catch {
        return .failed(1, "\(error)")
    }
}

/// AS1: `coral-terminal mcp`, the face as a stdio MCP server (`FaceMCP`), which Claude Code and Codex start from
/// their launch flags (`AgentHooks`). Stdout carries JSON-RPC and nothing else; words for people go to stderr. Each
/// tool call runs on its own thread and connection, so a long wait doesn't hold the others. At the end of stdin, the
/// calls still running finish first.
@MainActor
func runMCP(_ args: [String]) -> Never {
    var args = args
    #if DEBUG
    if args.count == 2, args[0] == "--socket" {
        socketOverride = args[1]
        args.removeAll()
    }
    #endif
    // `--preview-only`: "Agents can start agents" is off, so only the preview's tools (T5.21) are offered.
    let previewOnly = args.first == "--preview-only"
    if previewOnly { args.removeFirst() }
    guard args.isEmpty else { fail("mcp takes nothing more: an agent starts it as its MCP server") }
    let info = NSDictionary(contentsOfFile: bundlePath() + "/Contents/Info.plist") as? [String: Any]
    let version = info?["CFBundleShortVersionString"] as? String ?? "0"
    let tab = ProcessInfo.processInfo.environment["CORAL_TERMINAL_TAB"]
    let out = MCPOutput()
    let running = DispatchGroup()
    // At most this many tool calls at once, each holding a host connection (a wait up to 15 minutes); one more is
    // answered at once.
    let calls = MCPCalls(limit: 8)
    while let line = readLine(strippingNewline: true) {
        switch FaceMCP.handle(line, version: version, tab: tab, previewOnly: previewOnly) {
        case .none:
            continue
        case .reply(let reply):
            out.write(reply)
        case .act(let id, let tool, let act):
            guard calls.take() else {
                out.write(FaceMCP.failed(id: id, "Too many at once"))
                continue
            }
            // Worked out again for every call, not once at start: an MCP server lives as long as its agent (days), and
            // the host's sockets can move under it (an app update, a host hand-over).
            let place = hostPlace()
            running.enter()
            Thread.detachNewThread {
                defer {
                    calls.give()
                    running.leave()
                }
                var collected: [String] = []
                let reply = switch performAct(act, at: place, lines: { collected += $0.map(plain) }) {
                case .done(let code): FaceMCP.result(id: id, tool: tool, code: code, lines: collected)
                case .failed(_, let words): FaceMCP.failed(id: id, words)
                }
                out.write(reply)
            }
        }
    }
    running.wait()
    exit(0)
}

/// The MCP server's tool calls running now, at most `limit`.
final class MCPCalls: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var running = 0

    init(limit: Int) {
        self.limit = limit
    }

    /// Takes a place, or false when all are taken.
    func take() -> Bool {
        lock.withLock {
            guard running < limit else { return false }
            running += 1
            return true
        }
    }

    func give() {
        lock.withLock { running -= 1 }
    }
}

/// Stdout for the MCP server: one whole line per message, never two at once.
final class MCPOutput: @unchecked Sendable {
    private let lock = NSLock()

    func write(_ line: String) {
        lock.withLock { FileHandle.standardOutput.write(Data((line + "\n").utf8)) }
    }
}

/// A line as an agent's terminal may show it: tabs and new lines stay, every other control goes.
func plain(_ line: String) -> String {
    String(String.UnicodeScalarView(line.unicodeScalars.filter {
        $0 == "\n" || $0 == "\t" || !($0.value < 0x20 || (0x7F...0x9F).contains($0.value))
    }))
}

#if DEBUG
/// `format`, Debug only: stdin is one hook payload (or a fixture holding one under "payload", with its "agent"); prints
/// the line it would make, in form B, then form A. For measuring what a line costs in tokens.
func format() -> Never {
    let data = FileHandle.standardInput.readDataToEndOfFile()
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { fail("stdin isn't JSON") }
    let payload = object["payload"] as? [String: Any] ?? object
    let agent = FaceAgent(name: object["agent"] as? String ?? "claude")
    let ask = FaceAskSummary.from(payload: payload)
    let line = FaceLine(seq: 41, alias: "c2", agent: agent, state: ask == nil ? .run : .ask, ask: ask)
    print(line.positional)
    print(line.json)
    exit(0)
}
#endif

#if MAKE_IT_YOURS
/// `mods share NAME` (P8.2): asks Coral's window to show the person what would go public, then prints their answer.
/// Exit 0 shared, 1 not shared (declined, can't share yet, failed, no answer, already asking), 3 no window to ask in.
@MainActor
func share(_ thing: String) -> Never {
    let request = ShareRequest(thing: thing)
    guard request.isWellFormed else { fail("\(thing) isn't a name Coral shares: a mod's id, layouts/<name> or themes/<name>") }
    let connection: HostConnection
    do {
        connection = try openHost(version: FrameType.shareAsk.sinceVersion)
    } catch HostConnectionError.host(let text) where text.contains("session host is version") {
        fail("Coral Terminal's session host is older than this command: quit Coral Terminal and open it again", code: 1)
    } catch {
        fail("Coral Terminal isn't running (\(error))", code: 3)
    }
    defer { connection.close() }
    FileHandle.standardError.write(Data("Coral is showing the person what goes public. Waiting for their answer.\n".utf8))
    let reply: ShareReply
    do {
        try connection.send(.shareAsk(request))
        switch try connection.receive(timeout: ShareRequest.wait + 30) {
        case .shareReply(let r)?: reply = r
        case .error(let text)?: fail(text, code: 1)
        case nil: fail("no answer: the person didn't answer", code: 1)
        default: fail("can't ask: the session host closed the connection", code: 3)
        }
    } catch HostConnectionError.timedOut {
        fail("no answer: the person didn't answer", code: 1)
    } catch {
        fail("can't ask: \(error)", code: 3)
    }
    // What the window said, without controls an agent's terminal would act on.
    let detail = reply.detail.map { text in
        String(String.UnicodeScalarView(text.unicodeScalars.filter { $0 == "\n" || !CharacterSet.controlCharacters.contains($0) }))
    }
    switch reply.outcome {
    case .shared:
        print("shared \(detail ?? "")")
        exit(0)
    case .declined: print("declined: the person closed the sheet; nothing was pushed")
    case .cantShare: print("can't share\n" + (detail ?? ""))
    case .failed: print("not shared: " + (detail ?? "it went wrong on the way"))
    case .noAnswer: print("no answer: " + (detail ?? "the person didn't answer"))
    case .busy: print("not now: " + (detail ?? "Coral is already asking about another share"))
    case .noWindow, .withdrawn:
        print("can't ask: " + (detail ?? "no Coral Terminal window is open"))
        exit(3)
    }
    exit(1)
}
#endif

var args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { print(help); exit(0) }
args.removeFirst()
// `do` runs a window action by name (`CoralAction.Name`, plan F.2); `mods` and `blocks` will list and manage mods
// and Coral's blocks (docs/36, P0.7). Reserved: they run nothing until the CLI can ask the window, with
// the user's consent, so they answer "not yet" (exit 6) before any other argument is read.
#if MAKE_IT_YOURS
// P8.8: the hook that keeps an agent building a mod from someone else's recipe in its room. One hook
// payload on stdin, the answer on stdout (`BuildGuard`). Anything it can't make sense of is a refusal (exit 2), never
// exit 1, which Claude Code and Codex take as "let it run".
if command == "guard" {
    func refuse(_ reason: String) -> Never {
        let answer = BuildGuard.answer(Data(), room: "", mod: "", tool: "")
        FileHandle.standardOutput.write(Data(answer.out.utf8))
        FileHandle.standardError.write(Data("coral-terminal guard: \(reason)\n".utf8))
        exit(2)
    }
    var options: [String: String] = [:]
    // `--mod` once per mod the room builds (a layout's missing ones, from one recipe); every other flag once.
    var mods: [String] = []
    var words = args
    while let flag = words.first {
        words.removeFirst()
        guard ["--room", "--mod", "--tool", "--log"].contains(flag), options[flag] == nil, let value = words.first,
              value.hasPrefix("/") || flag == "--mod" else {
            refuse("usage: coral-terminal guard --room PATH --mod ID [--mod ID …] --tool PATH [--log FILE], each path a full one")
        }
        words.removeFirst()
        if flag == "--mod" { mods.append(value) } else { options[flag] = value }
    }
    guard let room = options["--room"], !mods.isEmpty, let tool = options["--tool"] else { refuse("--room, --mod and --tool are needed") }
    guard BuildGuard.modList(mods) != nil else { refuse("--mod takes a mod's id, at most \(BuildGuard.modLimit) of them") }
    let answer = BuildGuard.answer(FileHandle.standardInput.readDataToEndOfFile(), room: room, mods: mods, tool: tool, log: options["--log"])
    FileHandle.standardOutput.write(Data(answer.out.utf8))
    FileHandle.standardError.write(Data(answer.err.utf8))
    exit(answer.code)
}
// P3.1, P3.2: the `parts` commands that are ready are `PartGuide.commands`, the list the guide and the
// skill print too, so a command can't be added here and missed there. None asks the window anything.
// `parts` is what the command was before M1, still taken.
if command == "mods" || command == "parts" {
    var words = args
    // Debug: a config folder other than this build's own (an app started with -SampleConfigFolder, a test).
    var folder: String?
    #if DEBUG
    if words.first == PartGuide.folderFlag {
        guard words.count >= 2, words[1].hasPrefix("/") else { fail("\(PartGuide.folderFlag) needs a full path") }
        folder = words[1]
        words.removeFirst(2)
    }
    #endif
    // P8.2: share asks the running window through the session host, never the tool: only the person's Share pushes.
    if words.first == "share" {
        // A named folder is the open window's own (a sample run): the window shares from the folder it shows.
        // Debug, for the tests: the host's socket after the name.
        #if DEBUG
        if words.count == 4, words[2] == "--socket" { socketOverride = words[3] }
        #endif
        guard words.count == 2 || socketOverride != nil else { fail("mods share takes one name: a mod's id, layouts/<name> or themes/<name>") }
        share(words[1])
    }
    if let first = words.first, PartGuide.commands.contains(where: { $0.word == first }) {
        let bundle = bundlePath()
        if first == "--skill" {
            guard words.count == 1 else { fail("mods \(first) takes nothing after it") }
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.path
                ?? NSHomeDirectory() + "/Library/Application Support"
            print(PartGuide.skill(folder: folder ?? DevBuild.configFolder(support: support, tag: DevBuild.tag(bundlePath: bundle)),
                                  command: bundle + "/Contents/Helpers/coral-terminal", namesFolder: folder != nil), terminator: "")
            exit(0)
        }
        // The rest need the runner and the renderer, which are the app's: its own executable answers and ends
        // (`PartsTool`). It becomes this process, so its output and its exit code are this command's.
        let info = NSDictionary(contentsOfFile: bundle + "/Contents/Info.plist") as? [String: Any]
        guard let name = info?["CFBundleExecutable"] as? String, !name.contains("/") else { fail("can't find the app this command belongs to") }
        let app = bundle + "/Contents/MacOS/" + name
        let forwarded = [app, PartGuide.toolFlag] + (folder.map { [PartGuide.folderFlag, $0] } ?? []) + words
        // Started from a test, the app would otherwise take itself for the one under test.
        for key in ProcessInfo.processInfo.environment.keys where key.hasPrefix("XCTest") || key.hasPrefix("XCInject") || key == "DYLD_INSERT_LIBRARIES" {
            unsetenv(key)
        }
        var argv = forwarded.map { strdup($0) } + [nil]
        execv(app, &argv)
        fail("can't start \(app): \(String(cString: strerror(errno)))")
    }
}
#endif
if ["do", "mods", "parts", "blocks"].contains(command) { fail("\(command): not yet", code: 6) }
// AS1: start, send, read, stop, list, group, and wait with aliases (`wait --since` is the read-only wait).
if FaceActParse.isAct(command: command, args: args) { runAct([command] + args) }
if command == "mcp" { runMCP(args) }
var json = false, ids = false
var since: UInt64?
var timeout: Double = 30
while let arg = args.first {
    args.removeFirst()
    switch arg {
    case "--json": json = true
    #if DEBUG
    case "--socket":
        guard let v = args.first else { fail("--socket needs a path") }
        args.removeFirst()
        socketOverride = v
    #endif
    case "--ids": ids = true
    case "--since":
        guard let v = args.first.flatMap(UInt64.init) else { fail("--since needs a number") }
        args.removeFirst()
        since = v
    case "--timeout":
        guard let v = args.first.flatMap(Double.init), v >= 0, v <= 3600 else { fail("--timeout needs seconds, 0 to 3600") }
        args.removeFirst()
        timeout = v
    default: fail("unknown argument \(arg); see coral-terminal help")
    }
}

switch command {
case "help", "--help", "-h":
    print(help)
case "state":
    let reply = ask(FaceRequest(since: 0, timeoutMs: 0, json: json, ids: ids))
    FileHandle.standardOutput.write(Data((reply.text + (ids ? "" : "@\(reply.seq)\n")).utf8))
case "wait":
    guard let since, since > 0 else { fail("wait needs --since SEQ (the @SEQ line of state)") }
    let reply = ask(FaceRequest(since: since, timeoutMs: UInt32(timeout * 1000), json: json))
    guard !reply.text.isEmpty else { exit(1) }
    FileHandle.standardOutput.write(Data((reply.text + "@\(reply.seq)\n").utf8))
#if DEBUG
case "format":
    format()
case "_answer":
    // Debug, for the tests: sends an answer, which the host must refuse from the face (it is read only).
    let bundle = bundlePath()
    do {
        let connection = try HostConnection.open(path: socketOverride ?? HostSocket.buildPath(bundlePath: bundle),
                                                 expectedListener: bundle + "/Contents/Helpers/coral-pty-host",
                                                 version: FrameType.askAnswer.sinceVersion)
        try connection.send(.askAnswer(HeldAskAnswer(answerID: UUID(), askID: UUID(), reply: [])))
        if case .error(let text)? = try connection.receive(timeout: 5) { fail(text, code: 3) }
        fail("the host took an answer from the face", code: 4)
    } catch {
        fail("\(error)", code: 5)
    }
#endif
default:
    fail("unknown command \(command); see coral-terminal help")
}
