import Foundation
import TerminalKit

/// One model an agent offers in its own `/model` picker.
struct ModelOption: Hashable, Sendable {
    /// What the agent's model flag takes ("opus", "gpt-6-mini", "google/gemini-2.5-flash").
    var id: String
    var name: String
    var detail: String
    /// Shown under More, not on top.
    var more: Bool
    /// The effort levels it runs at, least first ("low", "xhigh"); none when the agent names none.
    var efforts: [String]

    init(id: String, name: String, detail: String = "", more: Bool = false, efforts: [String] = []) {
        self.id = id
        self.name = name
        self.detail = detail
        self.more = more
        self.efforts = efforts
    }
}

/// The models one agent offers on this Mac.
struct ModelList: Hashable, Sendable {
    var kind: AgentKind
    /// What Default means ("Opus 5.5"), nil when unknown.
    var defaultName: String?
    /// Never holds a "default" entry.
    var options: [ModelOption]
}

/// The models each agent offers, read from the agent itself: Claude Code's own list from a short headless probe,
/// Codex's `models_cache.json`, OpenCode's `opencode models`. Copilot has no list: only Default. The parsers match
/// the Mac app's AgentModelCatalog.
enum AgentModelLists {
    // MARK: Parsers

    /// Claude Code's list from the probe's `control_response`. The "default" entry isn't a model; it names what
    /// Default means. Aliases ("opus") go on top, pinned full ids under More, minus pinned ones an alias already
    /// stands for.
    static func claude(probe: Data) -> ModelList? {
        var entries: [[String: Any]]?
        for line in probe.split(separator: UInt8(ascii: "\n")) {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  object["type"] as? String == "control_response",
                  let outer = object["response"] as? [String: Any],
                  let inner = outer["response"] as? [String: Any],
                  let models = inner["models"] as? [[String: Any]] else { continue }
            entries = models
            break
        }
        guard let entries else { return nil }
        struct Entry { var value: String; var resolved: String?; var name: String?; var detail: String?; var efforts: [String] }
        let all = entries.compactMap { e -> Entry? in
            guard let value = e["value"] as? String else { return nil }
            return Entry(value: value, resolved: e["resolvedModel"] as? String, name: e["displayName"] as? String,
                         detail: e["description"] as? String, efforts: Effort.levels(e["supportedEffortLevels"] as? [String] ?? []))
        }
        let fallback = all.first { $0.value == "default" }
        let others = all.filter { $0.value != "default" }
        let aliases = others.filter { $0.resolved != nil && $0.value != $0.resolved }
        var defaultName: String?
        if let fallback {
            if let alias = aliases.first(where: { fallback.resolved != nil && $0.resolved == fallback.resolved }) {
                defaultName = alias.name ?? alias.value
            } else if let detail = fallback.detail, let range = detail.range(of: " · ") {
                defaultName = String(detail[..<range.lowerBound])
            }
        }
        let aliased = Set(aliases.compactMap(\.resolved))
        var seen = Set<String>()
        var options: [ModelOption] = []
        for e in others {
            let pinned = e.value == e.resolved
            if pinned, aliased.contains(e.value) { continue }
            guard isSafeID(e.value), seen.insert(e.value).inserted else { continue }
            options.append(ModelOption(id: e.value, name: e.name ?? e.value, detail: e.detail ?? "", more: pinned,
                                       efforts: e.efforts))
        }
        return options.isEmpty ? nil : ModelList(kind: .claudeCode, defaultName: defaultName, options: options)
    }

    /// Codex's list from its `models_cache.json` (the ones it shows, `visibility` "list"); Default is the
    /// top-level `model` in `config.toml`.
    static func codex(cache: Data, config: String?) -> ModelList? {
        guard let object = try? JSONSerialization.jsonObject(with: cache) as? [String: Any],
              let entries = object["models"] as? [[String: Any]] else { return nil }
        var names: [String: String] = [:]
        var seen = Set<String>()
        var options: [ModelOption] = []
        for e in entries {
            guard let slug = e["slug"] as? String else { continue }
            let name = e["display_name"] as? String ?? slug
            if names[slug] == nil { names[slug] = name }
            let visibility = e["visibility"] as? String
            guard visibility == nil || visibility == "list", isSafeID(slug), seen.insert(slug).inserted else { continue }
            options.append(ModelOption(id: slug, name: name, detail: e["description"] as? String ?? "", more: false,
                                       efforts: Effort.levels((e["supported_reasoning_levels"] as? [[String: Any]] ?? [])
                                           .compactMap { $0["effort"] as? String })))
        }
        guard !options.isEmpty else { return nil }
        let defaultName = config.flatMap(codexDefaultModel).map { names[$0] ?? $0 }
        return ModelList(kind: .codex, defaultName: defaultName, options: options)
    }

    /// The top-level `model = "…"` in `config.toml`; one under a `[table]` doesn't count.
    static func codexDefaultModel(_ config: String) -> String? {
        for raw in config.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { return nil }
            guard !line.hasPrefix("#"), let eq = line.firstIndex(of: "=") else { continue }
            guard line[..<eq].trimmingCharacters(in: .whitespaces) == "model" else { continue }
            let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            guard let quote = value.first, quote == "\"" || quote == "'" else { return nil }
            let rest = value.dropFirst()
            guard let close = rest.firstIndex(of: quote) else { return nil }
            let slug = String(rest[..<close])
            return slug.isEmpty ? nil : slug
        }
        return nil
    }

    /// OpenCode's list from `opencode models` ("provider/model" lines). Favorites, then recent ones, on top;
    /// the rest under More.
    static func openCode(list: String, state: Data?) -> ModelList? {
        var ids: [String] = []
        var seen = Set<String>()
        for raw in list.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let slash = line.firstIndex(of: "/"), slash != line.startIndex,
                  line.index(after: slash) != line.endIndex,
                  !line.contains(where: \.isWhitespace),
                  isSafeID(line), seen.insert(line).inserted else { continue }
            ids.append(line)
        }
        guard !ids.isEmpty else { return nil }
        var top: [String] = []
        if let state, let object = try? JSONSerialization.jsonObject(with: state) as? [String: Any] {
            for key in ["favorite", "recent"] {
                for e in object[key] as? [[String: Any]] ?? [] {
                    guard let provider = e["providerID"] as? String, let model = e["modelID"] as? String else { continue }
                    let id = provider + "/" + model
                    if seen.contains(id), !top.contains(id) { top.append(id) }
                }
            }
        }
        func option(_ id: String, more: Bool) -> ModelOption {
            let slash = id.firstIndex(of: "/")!
            return ModelOption(id: id, name: String(id[id.index(after: slash)...]), detail: String(id[..<slash]),
                               more: more)
        }
        let topSet = Set(top)
        let options = top.map { option($0, more: false) }
            + ids.filter { !topSet.contains($0) }.map { option($0, more: true) }
        return ModelList(kind: .openCode, defaultName: nil, options: options)
    }

    /// 1 to 120 of `A-Z a-z 0-9 . _ : / @ # + [ ] -`, not starting with "-" (an agent's CLI would read it as a
    /// flag): safe to pass to an agent, and still quoted when it is.
    static func isSafeID(_ id: String) -> Bool {
        let scalars = id.unicodeScalars
        guard (1...120).contains(scalars.count), scalars.first != "-" else { return false }
        return scalars.allSatisfy { s in
            switch s {
            case "A"..."Z", "a"..."z", "0"..."9", ".", "_", ":", "/", "@", "#", "+", "[", "]", "-": true
            default: false
            }
        }
    }

    // MARK: Readers

    /// How long the Claude Code probe may take.
    static let probeTimeout: TimeInterval = 15
    /// How long `opencode models` may take.
    static let openCodeTimeout: Duration = .seconds(20)

    /// Claude Code's list, from a probe of `executable`. Nil when the probe fails.
    static func readClaude(executable: URL, loginPATH: [String]?) async -> ModelList? {
        await probeClaude(executable: executable, loginPATH: loginPATH).flatMap { claude(probe: $0) }
    }

    /// Codex's list from `models_cache.json` and `config.toml` in its home. Nil when the cache is missing or holds
    /// nothing Codex shows.
    static func readCodex(home: URL, environment: [String: String]) -> ModelList? {
        let folder = codexHome(home: home, environment: environment)
        guard let cache = FileManager.default.contents(atPath: folder.appendingPathComponent("models_cache.json").path)
        else { return nil }
        let config = try? String(contentsOf: folder.appendingPathComponent("config.toml"), encoding: .utf8)
        return codex(cache: cache, config: config)
    }

    /// `agy models`: one `<id>\t<name>` line per model ("gemini-4-carbon-medium\tGemini 4 Carbon (Medium)"), after a
    /// "Fetching available models..." line. `defaultLabel`: the `model` agy's settings saved, by its name.
    static func antigravity(list: String, defaultLabel: String?) -> ModelList? {
        var options: [ModelOption] = []
        var seen = Set<String>()
        for raw in list.split(whereSeparator: \.isNewline) {
            let parts = raw.split(separator: "\t", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, !parts[1].isEmpty, isSafeID(parts[0]), seen.insert(parts[0]).inserted else { continue }
            options.append(ModelOption(id: parts[0], name: parts[1]))
        }
        guard !options.isEmpty else { return nil }
        let defaultName = defaultLabel.flatMap { label in options.first { $0.name == label }?.name }
        return ModelList(kind: .antigravity, defaultName: defaultName, options: options)
    }

    /// Asks agy for its models (it fetches them from Google; no model runs) and reads its saved default.
    static func readAntigravity(executable: URL, home: URL) async -> ModelList? {
        guard let run = await ConnectionsReader.runCLI(executable, ["models"], openCodeTimeout), run.status == 0
        else { return nil }
        let settings = home.appendingPathComponent(".gemini/antigravity-cli/settings.json")
        let saved = FileManager.default.contents(atPath: settings.path)
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }?["model"] as? String
        return antigravity(list: run.out, defaultLabel: saved)
    }

    /// `pi --list-models`: a header row, then one model a row, "provider  model  context  max-out  thinking  images",
    /// only for providers pi can use (signed in or with a key). Ids are pi's "provider/model". `settings`: pi's
    /// settings.json, whose `defaultProvider` and `defaultModel` name the one it starts on.
    static func pi(list: String, settings: Data?) -> ModelList? {
        var options: [ModelOption] = []
        var seen = Set<String>()
        var header = false
        // Only rows under pi's own header: with no provider signed in pi prints "No models available. Use /login …".
        for raw in list.split(whereSeparator: \.isNewline) {
            let words = raw.split(whereSeparator: \.isWhitespace).map(String.init)
            if words.starts(with: ["provider", "model", "context"]) { header = true; continue }
            guard header, words.count >= 6 else { continue }
            let id = words[0] + "/" + words[1]
            guard isSafeID(id), seen.insert(id).inserted else { continue }
            options.append(ModelOption(id: id, name: "\(words[1]) (\(words[0]))"))
        }
        guard !options.isEmpty else { return nil }
        let saved = settings.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        var defaultName: String?
        if let provider = saved?["defaultProvider"] as? String, let model = saved?["defaultModel"] as? String {
            defaultName = options.first { $0.id == provider + "/" + model }?.name
        }
        return ModelList(kind: .pi, defaultName: defaultName, options: options)
    }

    /// Asks pi for its models, offline (no model runs, no catalog download), with the login shell's PATH so pi's
    /// node is found, and reads its saved default from its own folder. Providers pi knows only by a key in the login
    /// shell's environment aren't listed (Coral doesn't read keys); with none listed, the chip says Default.
    static func readPi(executable: URL, loginPATH: [String]?, environment: [String: String]) async -> ModelList? {
        var env = environment.filter { PiFolders.variables.contains($0.key) }
        if let loginPATH { env["PATH"] = loginPATH.joined(separator: ":") }
        // Nothing of the person's skills, themes, templates or context files is needed for the list.
        let arguments = ["--offline", "--no-skills", "--no-prompt-templates", "--no-themes", "--no-context-files",
                         "--list-models"]
        guard let run = await ConnectionsReader.runCLI(executable, arguments, openCodeTimeout,
                                                       environment: env, cap: ConnectionsReader.outputCap),
              run.status == 0 else { return nil }
        let settings = FileManager.default.contents(atPath: PiFolders.agentDirectory(environment: environment)
            .appendingPathComponent("settings.json").path)
        return pi(list: run.out, settings: settings)
    }

    /// OpenCode's list: `opencode models`, ordered by its saved favorites and recent models.
    static func readOpenCode(executable: URL, home: URL, environment: [String: String]) async -> ModelList? {
        guard let run = await ConnectionsReader.runCLI(executable, ["models"], openCodeTimeout), run.status == 0
        else { return nil }
        let state = FileManager.default.contents(atPath: openCodeStateURL(home: home, environment: environment).path)
        return openCode(list: run.out, state: state)
    }

    /// `CODEX_HOME` when set, else `~/.codex`.
    static func codexHome(home: URL, environment: [String: String]) -> URL {
        if let value = environment["CODEX_HOME"], value.hasPrefix("/") {
            return URL(fileURLWithPath: value, isDirectory: true)
        }
        return home.appendingPathComponent(".codex", isDirectory: true)
    }

    /// OpenCode's `model.json` (recent and favorite models): `$XDG_STATE_HOME` or `~/.local/state`, then
    /// `opencode/model.json`.
    static func openCodeStateURL(home: URL, environment: [String: String]) -> URL {
        let state: URL
        if let value = environment["XDG_STATE_HOME"], value.hasPrefix("/") {
            state = URL(fileURLWithPath: value, isDirectory: true)
        } else {
            state = home.appendingPathComponent(".local/state", isDirectory: true)
        }
        return state.appendingPathComponent("opencode/model.json")
    }

    // MARK: Claude Code probe

    /// The probe's arguments: headless, hooks off (the user's and Coral's own), no MCP server, nothing saved as
    /// a session.
    static let probeArguments = [
        "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
        "--no-session-persistence", "--settings", #"{"disableAllHooks":true}"#,
        "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#,
    ]

    /// Asks a headless Claude Code (`executable`) for its `initialize` answer, which carries the `/model` list:
    /// raw stdout lines up to the `control_response`. PATH is the executable's folder and the login PATH (or the
    /// usual folders when there is none); the variables a parent Claude leaves behind are removed. Nil on
    /// failure or after 15 s.
    static func probeClaude(executable: URL, loginPATH: [String]?) async -> Data? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var dirs = [executable.deletingLastPathComponent().path]
        dirs += loginPATH ?? (ConnectionsReader.defaultBinDirs(home: home).map(\.path)
            + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"])
        var seen = Set<String>()
        let path = dirs.filter { seen.insert($0).inserted }.joined(separator: ":")
        var environment = Shell.withoutStartupVariables(ProcessInfo.processInfo.environment)
        environment["PATH"] = path
        for key in StartScript.inheritedClaudeVariables { environment[key] = nil }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: runProbe(executable: executable, environment: environment, home: home))
            }
        }
    }

    private static func runProbe(executable: URL, environment: [String: String], home: URL) -> Data? {
        let process = Process()
        process.executableURL = executable
        process.arguments = probeArguments
        process.environment = environment
        process.currentDirectoryURL = home
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let lines = ProbeLines()
        let finished = DispatchSemaphore(value: 0)
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                finished.signal()
            } else if lines.append(data) {
                finished.signal()
            }
        }
        do { try process.run() } catch {
            output.fileHandleForReading.readabilityHandler = nil
            return nil
        }
        // A probe that exits before reading must not kill Coral with SIGPIPE.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let request = #"{"type":"control_request","request_id":"coral-models","request":{"subtype":"initialize"}}"#
            + "\n"
        try? input.fileHandleForWriting.write(contentsOf: Data(request.utf8))
        let timedOut = finished.wait(timeout: .now() + probeTimeout) == .timedOut
        output.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        guard !timedOut, lines.answered else { return nil }
        return lines.data
    }

    fileprivate static func isControlResponse(_ line: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return false }
        return object["type"] as? String == "control_response"
    }
}

/// Probe stdout, and whether a `control_response` line arrived. Appended from the pipe's thread.
private final class ProbeLines: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()
    private var scanned = 0
    private var found = false
    /// The `initialize` answer carries every command and agent too; more than this is not a probe answer.
    private static let cap = 8 * 1024 * 1024

    /// Appends `chunk`; true the first time a complete `control_response` line is in.
    func append(_ chunk: Data) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !found, storage.count < Self.cap else { return false }
        storage.append(chunk)
        while let end = storage[scanned...].firstIndex(of: UInt8(ascii: "\n")) {
            let line = storage[scanned..<end]
            scanned = end + 1
            if AgentModelLists.isControlResponse(Data(line)) {
                found = true
                return true
            }
        }
        return false
    }

    var answered: Bool { lock.lock(); defer { lock.unlock() }; return found }
    var data: Data { lock.lock(); defer { lock.unlock() }; return storage }
}
