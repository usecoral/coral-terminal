import Foundation

/// One MCP server as Claude Code's own `claude mcp list` tells it. Only its name and its state are kept: the line also
/// holds a URL or a command, which can carry a key, so neither ever leaves the parser.
struct MCPServerInfo: Identifiable, Equatable, Sendable {
    enum State: Equatable, Sendable {
        case connected, needsSignIn, failed
        /// In the project's `.mcp.json`, waiting for the person's yes in Claude Code's own screen.
        case needsYes
        /// Signed in on this Mac, but this chat hasn't connected to it.
        case signedIn
        /// Off, not checked, or words Coral doesn't know.
        case other
    }

    /// The name Claude Code calls it by: "plugin:posthog:posthog", "claude.ai Google Drive".
    let name: String
    var state: State
    /// Its sign-in may be kept on this Mac, so Claude Code can sign it out. A local command has none, and a claude.ai
    /// connector's is kept at claude.ai. One that turns out to use a key loses this (`MCPCard.change`).
    var signsOut = false

    var id: String { name }

    /// The servers in `output`, in its order, each name once. A line reads "name: where - ✔ Connected".
    static func parse(_ output: String) -> [MCPServerInfo] {
        var seen = Set<String>()
        return output.split(whereSeparator: \.isNewline).compactMap { line in
            guard let colon = line.range(of: ": "),
                  let dash = line.range(of: #" - (?=[✔✓✘✗!⏸◯-] )"#, options: .regularExpression, range: colon.upperBound..<line.endIndex)
            else { return nil }
            let name = line[..<colon.lowerBound].trimmingCharacters(in: .whitespaces)
            guard isName(name), let state = state(String(line[dash.upperBound...])), seen.insert(name).inserted
            else { return nil }
            let place = line[colon.upperBound..<dash.lowerBound]
            return MCPServerInfo(name: name, state: state, signsOut: place.hasSuffix("(HTTP)") || place.hasSuffix("(SSE)"))
        }
    }

    /// nil: not a status, so the line isn't a server's (a shell file's own output).
    static func state(_ words: String) -> State? {
        let words = words.trimmingCharacters(in: .whitespaces)
        let lower = words.lowercased()
        // The mark first: a failure's own message follows it ("✘ Failed to connect — ECONNREFUSED…") and can say anything.
        if words.hasPrefix("✗") || words.hasPrefix("✘") { return .failed }
        if lower.contains("needs auth") { return .needsSignIn }
        if lower.contains("pending approval") { return .needsYes }
        if lower.contains("failed") || lower.contains("error") { return .failed }
        if lower.contains("not checked") || lower.contains("disabled") || lower.contains("not connected") { return .other }
        if lower.hasSuffix("connected") { return .connected }
        return ["✔", "✓", "!", "⏸", "◯"].contains(where: words.hasPrefix) ? .other : nil
    }

    /// A name Coral passes on to Claude Code: one line with nothing invisible in it, and never read as an option.
    static func isName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 200 && !name.hasPrefix("-") && name.unicodeScalars.allSatisfy {
            ![.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
        }
    }

    /// The names to show: "posthog" for "plugin:posthog:posthog", "Google Drive" for "claude.ai Google Drive". Two that
    /// would read the same keep their whole names.
    static func shownNames(_ servers: [MCPServerInfo]) -> [String: String] {
        let short = servers.map { ($0.name, shortName($0.name)) }
        let count = Dictionary(short.map { ($0.1.lowercased(), 1) }, uniquingKeysWith: +)
        return Dictionary(short.map { ($0.0, count[$0.1.lowercased()] == 1 ? $0.1 : $0.0) }, uniquingKeysWith: { a, _ in a })
    }

    private static func shortName(_ name: String) -> String {
        if name.hasPrefix("plugin:"), let last = name.split(separator: ":").last { return String(last) }
        if name.hasPrefix("claude.ai "), name.count > 10 { return String(name.dropFirst(10)) }
        return name
    }

    /// What needs the person first, then the rest, each in Claude Code's order.
    static func ordered(_ servers: [MCPServerInfo]) -> [MCPServerInfo] {
        let rank: (State) -> Int = {
            switch $0 {
            case .needsSignIn: 0
            case .failed, .signedIn: 1
            case .needsYes: 2
            case .connected: 3
            case .other: 4
            }
        }
        return servers.enumerated().sorted { (rank($0.element.state), $0.offset) < (rank($1.element.state), $1.offset) }
            .map(\.element)
    }

    /// The header's words: "1 needs sign-in · 1 didn't start", or "9 connected" when none needs anything.
    static func summary(_ servers: [MCPServerInfo]) -> String {
        func count(_ state: State) -> Int { servers.filter { $0.state == state }.count }
        var parts: [String] = []
        let signIn = count(.needsSignIn), failed = count(.failed), yes = count(.needsYes)
        if signIn > 0 { parts.append(signIn == 1 ? "1 needs sign-in" : "\(signIn) need sign-in") }
        if failed > 0 { parts.append("\(failed) didn’t start") }
        if yes > 0 { parts.append(yes == 1 ? "1 needs your OK" : "\(yes) need your OK") }
        return parts.isEmpty ? "\(count(.connected)) connected" : parts.joined(separator: " · ")
    }
}

/// Claude Code's own `mcp` commands, run in the tab's folder through the person's login shell, as their agent was: a
/// server's config may name variables only their shell files set. Coral never sees a sign-in's token; what the commands
/// print is dropped once read.
struct MCPCommands: Sendable {
    let executable: URL
    let folder: URL

    /// Claude Code starts and asks every server, so this takes seconds. nil when it couldn't.
    func list() async -> [MCPServerInfo]? {
        guard let run = await run(["mcp", "list"], timeout: .seconds(90)), run.status == 0 else { return nil }
        return MCPServerInfo.parse(run.out)
    }

    /// One server's state; nil when Claude Code couldn't say.
    func state(_ name: String) async -> MCPServerInfo.State? {
        guard let run = await run(["mcp", "get", "--", name], timeout: .seconds(60)), run.status == 0 else { return nil }
        return Self.state(inDetails: run.out)
    }

    /// The "Status: ✔ Connected" line of `claude mcp get`.
    static func state(inDetails output: String) -> MCPServerInfo.State? {
        output.split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix("Status:") }.flatMap { MCPServerInfo.state(String($0.dropFirst(7))) }
    }

    /// True also for a server with no sign-in to clear, one that uses a key (Fact, 2.1.355, 2026-12-23): ask `state` after.
    func signOut(_ name: String) async -> Bool {
        await run(["mcp", "logout", "--", name], timeout: .seconds(30))?.status == 0
    }

    /// Opens the browser and waits for the person. Claude Code refuses to sign in without a terminal (Fact, 2.1.355,
    /// 2026-12-23), so it gets one nobody sees. Cancelling the task ends it.
    func signIn(_ name: String) async -> Bool {
        await HiddenTerminal.run(shell: Self.shell, arguments: ["-l", "-i", "-c", script(["mcp", "login", "--", name])],
                                 folder: folder, timeout: 600) == 0
    }

    private func run(_ arguments: [String], timeout: Duration) async -> CLIResult? {
        await ConnectionsReader.runCLI(Self.shell, ["-l", "-i", "-c", script(arguments)], timeout, environment: [:],
                                       cap: ConnectionsReader.outputCap, folder: folder, endsAtExit: true)
    }

    private func script(_ arguments: [String]) -> String {
        "exec " + ([executable.path] + arguments).map(Self.quoted).joined(separator: " ")
    }

    /// One word for zsh, bash and fish, whatever is in it: single quotes, with each `'` and `\` (which fish reads inside
    /// them) in double quotes of its own.
    static func quoted(_ word: String) -> String {
        "'" + word.map { character in
            switch character {
            case "'": #"'"'"'"#
            case "\\": #"'"\\"'"#
            default: String(character)
            }
        }.joined() + "'"
    }

    static var shell: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/zsh")
    }
}

/// A command run on a terminal of its own that nobody sees. What it prints is read and dropped.
enum HiddenTerminal {
    /// Its exit code; nil when it couldn't start, ran past `timeout`, or the task was cancelled.
    static func run(shell: URL, arguments: [String], folder: URL, timeout: TimeInterval) async -> Int32? {
        var master: Int32 = -1, slave: Int32 = -1
        var size = winsize(ws_row: 40, ws_col: 200, ws_xpixel: 0, ws_ypixel: 0)
        guard openpty(&master, &slave, nil, nil, &size) == 0 else { return nil }
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        let ends = FileHandle(fileDescriptor: slave, closeOnDealloc: false)
        let process = Process()
        process.executableURL = shell
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.environment = ConnectionsReader.cliEnvironment()
        process.standardInput = ends
        process.standardOutput = ends
        process.standardError = ends
        let end = End(process)
        let status: Int32? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                end.start(continuation)
                close(slave)
                drain(master)
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak end] in end?.stop() }
            }
        } onCancel: {
            end.stop()
        }
        return status
    }

    /// Reads the terminal to its end on a thread of its own, so the command never waits on a full one.
    private static func drain(_ fd: Int32) {
        Thread.detachNewThread {
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = read(fd, &buffer, buffer.count)
                if n > 0 || (n < 0 && errno == EINTR) { continue }
                break
            }
            close(fd)
        }
    }

    /// Resumes once: the process ended, never started, or was stopped.
    private final class End: @unchecked Sendable {
        private let lock = NSLock()
        private let process: Process
        private var continuation: CheckedContinuation<Int32?, Never>?
        private var stopped = false
        private var started = false

        init(_ process: Process) { self.process = process }

        func start(_ continuation: CheckedContinuation<Int32?, Never>) {
            lock.lock()
            guard !stopped else {
                lock.unlock()
                return continuation.resume(returning: nil)
            }
            self.continuation = continuation
            process.terminationHandler = { [self] in finish($0.terminationStatus) }
            do {
                try process.run()
                started = true
                lock.unlock()
            } catch {
                lock.unlock()
                finish(nil)
            }
        }

        func stop() {
            lock.lock()
            let live = started && !stopped && continuation != nil
            stopped = true
            let pid = process.processIdentifier
            lock.unlock()
            guard live else { return }
            process.terminate()
            // An interactive shell ignores the polite signal, and what it runs in its place may too.
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [self] in
                if process.isRunning { kill(pid, SIGKILL) }
            }
            finish(nil)
        }

        private func finish(_ status: Int32?) {
            lock.lock()
            let waiting = continuation
            continuation = nil
            lock.unlock()
            waiting?.resume(returning: status)
        }
    }
}
