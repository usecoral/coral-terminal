import Foundation
import os
import TerminalKit

/// One coding agent CLI found on this Mac.
struct InstalledAgent: Hashable, Sendable {
    /// Never `.shell`.
    var kind: AgentKind
    /// Absolute.
    var executable: URL
    /// "2.1.311", "0.162.0"; nil when `--version` didn't answer in 5 s.
    var version: String?
}

/// Finds the agents Coral can start and their versions. Never runs an agent beyond `--version`.
enum InstalledAgents {
    /// Agent kinds Coral can start, in menu order.
    static let kinds: [AgentKind] = [.claudeCode, .codex, .openCode, .copilot, .antigravity, .pi]

    /// How long `--version` may take.
    static let versionTimeout: Duration = .seconds(5)

    /// Executable names: claude, codex, opencode, copilot. Empty for a Terminal tab, which starts no agent.
    static func executableName(_ kind: AgentKind) -> String {
        switch kind {
        case .claudeCode: "claude"
        case .codex: "codex"
        case .openCode: "opencode"
        case .copilot: "copilot"
        case .antigravity: "agy"
        case .pi: "pi"
        case .shell: ""
        }
    }

    /// Install page for the "isn't on this Mac · How to install" line. A Terminal tab needs nothing installed:
    /// it gets a blank page.
    static func installURL(_ kind: AgentKind) -> URL {
        let page = switch kind {
        case .claudeCode: "https://docs.anthropic.com/en/docs/claude-code/setup"
        case .codex: "https://github.com/openai/codex"
        case .openCode: "https://opencode.ai/docs"
        case .copilot: "https://github.com/github/copilot-cli"
        case .antigravity: "https://antigravity.google/docs/cli"
        case .pi: "https://pi.dev"
        case .shell: "about:blank"
        }
        return URL(string: page)!
    }

    /// Finds each kind: Claude via `ToolListRefresh.findClaude(home:)`, Codex via `ToolListRefresh.findCodex(home:)`,
    /// OpenCode in the usual folders then `~/.opencode/bin`, Copilot in the usual folders. A kind not found there
    /// is looked up on the login shell's PATH, so asdf and mise shims and custom folders count. Versions are read
    /// concurrently, 5 s each.
    static func find(home: URL, loginPATH: [String]?) async -> [InstalledAgent] {
        let reader = ConnectionsReader(home: home)
        var found: [(AgentKind, URL)] = []
        for kind in kinds {
            var url: URL?
            switch kind {
            case .claudeCode: url = ToolListRefresh.findClaude(home: home)
            case .codex: url = await ToolListRefresh.findCodex(home: home)
            case .openCode:
                url = reader.findBinary("opencode")
                    ?? locate("opencode", in: [home.appendingPathComponent(".opencode/bin").path])
            case .copilot: url = reader.findBinary("copilot")
            case .antigravity:
                // Its installer puts it in ~/.local/bin.
                url = reader.findBinary("agy") ?? locate("agy", in: [home.appendingPathComponent(".local/bin").path])
            case .pi: url = reader.findBinary("pi")
            case .shell: break
            }
            if url == nil, let loginPATH { url = locate(executableName(kind), in: loginPATH) }
            if let url { found.append((kind, url)) }
        }
        let versions = await withTaskGroup(of: (AgentKind, String?).self) { group in
            for (kind, url) in found {
                group.addTask { (kind, await version(of: url)) }
            }
            var out: [AgentKind: String] = [:]
            for await (kind, version) in group { out[kind] = version }
            return out
        }
        return found.map { InstalledAgent(kind: $0.0, executable: $0.1, version: versions[$0.0]) }
    }

    /// The first executable regular file called `name` in `dirs` (absolute folders only).
    static func locate(_ name: String, in dirs: [String]) -> URL? {
        guard !name.isEmpty, !name.contains("/") else { return nil }
        let fm = FileManager.default
        for dir in dirs where dir.hasPrefix("/") {
            let url = URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent(name)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue,
               fm.isExecutableFile(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    /// What `executable --version` names, or nil when it fails or takes longer than 5 s.
    static func version(of executable: URL) async -> String? {
        guard let run = await ConnectionsReader.runCLI(executable, ["--version"], versionTimeout), run.status == 0
        else { return nil }
        return version(fromOutput: run.out) ?? version(fromOutput: run.err)
    }

    /// First token of `--version` output that starts with a digit and is digits and dots, trailing dots and
    /// punctuation trimmed: "2.1.311 (Claude Code)" gives "2.1.311", "codex-cli 0.162.0" gives "0.162.0",
    /// "opencode 1.2.4\n" gives "1.2.4". Else nil.
    static func version(fromOutput output: String) -> String? {
        for raw in output.split(whereSeparator: \.isWhitespace) {
            var token = Substring(raw)
            while let last = token.last, last.isPunctuation || last.isSymbol { token.removeLast() }
            guard let first = token.first, first.isASCII, first.isNumber,
                  token.allSatisfy({ $0 == "." || ($0.isASCII && $0.isNumber) }) else { continue }
            return String(token)
        }
        return nil
    }

    // MARK: Login PATH

    /// Wraps PATH in the shell's output, so rc file noise before or after it doesn't count.
    static let marker = "__CORAL_PATH__"
    /// How long the login shell may take; a slow rc file leaves Coral with the usual folders.
    static let shellTimeout: TimeInterval = 3

    /// The one shell run for the app's life, shared by every caller: its whole output.
    private static let loginRun = OSAllocatedUnfairLock<Task<String?, Never>?>(initialState: nil)

    /// The variables of the login shell Coral reads besides PATH: where pi keeps its files (`PiFolders`).
    static let loginVariables = ["PI_CODING_AGENT_DIR", "PI_CODING_AGENT_SESSION_DIR"]
    /// After PATH, the shell runs this to list them: `env` and `grep` read the same in zsh, bash and fish (a
    /// shell's own `${VAR-}` doesn't), and only the variables named here leave the shell.
    static let variablesCommand = "/usr/bin/env | /usr/bin/grep -E '^PI_CODING_AGENT_(DIR|SESSION_DIR)='"

    /// The user's login shell PATH: `$SHELL -l -i -c 'printf "__CORAL_PATH__%s__CORAL_PATH__" "$PATH"'`, no input,
    /// stderr dropped, 3 s at most, then killed. `-i` too: many people set PATH in .zshrc or .bashrc, which a
    /// login shell alone skips. Nil on failure. An answer is kept for the app run and concurrent callers share
    /// one shell; a failure isn't kept, so the next look (Try again, a refresh) asks the shell again.
    static func loginPATH() async -> [String]? {
        await loginOutput().flatMap(parsePATH)
    }

    /// `loginVariables` as the login shell has them (the same one run as `loginPATH`): only those set to an
    /// absolute path.
    static func loginEnvironment() async -> [String: String] {
        guard let output = await loginOutput() else { return [:] }
        return parseVariables(output)
    }

    /// The login shell's output, from its one run.
    private static func loginOutput() async -> String? {
        let task = loginRun.withLock { task -> Task<String?, Never> in
            if let task { return task }
            let new = Task.detached(priority: .userInitiated) { () -> String? in
                let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil }
                    ?? "/bin/zsh"
                let script = #"printf "\#(marker)%s\#(marker)" "$PATH"; "# + variablesCommand
                return runShell(shell, ["-l", "-i", "-c", script]).flatMap { parsePATH($0) == nil ? nil : $0 }
            }
            task = new
            return new
        }
        let output = await task.value
        if output == nil { loginRun.withLock { if $0 == task { $0 = nil } } }
        return output
    }

    /// The lines "NAME=value" after PATH's closing marker for each of `loginVariables` (`variablesCommand`): the
    /// last one of each name, only absolute paths.
    static func parseVariables(_ output: String) -> [String: String] {
        guard let close = output.range(of: marker, options: .backwards) else { return [:] }
        var found: [String: String] = [:]
        for line in output[close.upperBound...].split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let name = String(line[..<eq]), value = String(line[line.index(after: eq)...])
            guard loginVariables.contains(name), value.hasPrefix("/") else { continue }
            found[name] = value
        }
        return found
    }

    /// The text between the last two markers, split: absolute folders only, in order, each once. Nil when the
    /// markers are missing or nothing is left.
    static func parsePATH(_ output: String) -> [String]? {
        guard let close = output.range(of: marker, options: .backwards),
              let open = output.range(of: marker, options: .backwards, range: output.startIndex..<close.lowerBound)
        else { return nil }
        let path = output[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        var seen = Set<String>()
        let dirs = path.split(separator: ":").map(String.init).filter { $0.hasPrefix("/") && seen.insert($0).inserted }
        return dirs.isEmpty ? nil : dirs
    }

    /// Runs the shell with no input and stderr dropped; its stdout, or nil when it can't start or runs past
    /// `shellTimeout` (then SIGTERM, and SIGKILL a second later). Blocks: call it off the main actor.
    private static func runShell(_ shell: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = arguments
        process.environment = Shell.withoutStartupVariables(ProcessInfo.processInfo.environment)
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        let buffer = ShellOutput()
        let eof = DispatchSemaphore(value: 0)
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                eof.signal()
            } else {
                buffer.append(data)
            }
        }
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return nil
        }
        if done.wait(timeout: .now() + shellTimeout) == .timedOut {
            process.terminate()
            if done.wait(timeout: .now() + 1) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            pipe.fileHandleForReading.readabilityHandler = nil
            return nil
        }
        // A background job the rc files started can hold the pipe open; don't wait on it for long.
        _ = eof.wait(timeout: .now() + 1)
        pipe.fileHandleForReading.readabilityHandler = nil
        return String(decoding: buffer.data, as: UTF8.self)
    }
}

/// The login shell's stdout, appended from the pipe's thread and read once it is done. Capped like a CLI's.
private final class ShellOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()

    func append(_ data: Data) {
        lock.withLock {
            guard storage.count < ConnectionsReader.outputCap else { return }
            storage.append(data.prefix(ConnectionsReader.outputCap - storage.count))
        }
    }

    var data: Data { lock.withLock { storage } }
}
