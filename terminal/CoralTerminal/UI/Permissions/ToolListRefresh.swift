import Darwin
import Foundation

/// Asks Claude Code or Codex to list the MCP servers the user already set up, with each server's actions. The agent
/// starts its servers to ask them, so this runs only on Refresh. No prompt is sent and no session is saved. Only
/// server names, action names, read only hints and login state leave a parser: never a config, header or env value.
enum ToolListRefresh {
    /// Stdout past this size ends the run.
    static let outputCap = 4 * 1024 * 1024

    /// Where a run's server config file lives while it runs: `~/Library/Application Support/Coral Terminal/tmp`.
    static var tempFolder: URL { AgentGuard.appSupportFolder.appendingPathComponent("tmp", isDirectory: true) }

    /// Claude Code lists the servers it would load in this project without the project's own settings or
    /// unapproved .mcp.json servers. `added`: a project server the user just said yes to (C2c), built from what
    /// the ask showed. The servers' config goes to a private file in `folder` that is gone when this returns.
    static func claude(projectPath: String, approvedProjectServers: [String: Data],
                       added: (name: String, launch: ProjectServerLaunch)? = nil, claude: URL?,
                       folder: URL = tempFolder, timeout: TimeInterval = 20) async -> [String: ToolList] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let claude = claude ?? findClaude(home: home) else { return [:] }
        var configFile: URL?
        if let data = claudeMCPConfig(approved: approvedProjectServers, added: added) {
            guard let written = try? writeConfig(data, in: folder) else { return [:] }
            configFile = written
        }
        defer { if let configFile { unlink(configFile.path) } }
        let result = await LineRunner.run(
            ClaudeTalk(date: Date()), executable: claude, arguments: claudeArguments(mcpConfig: configFile),
            directory: URL(fileURLWithPath: projectPath), environment: ConnectionsReader.cliEnvironment(),
            timeout: timeout)
        return result ?? [:]
    }

    /// Codex lists its servers for this project (project servers only when Codex trusts the project). serverName limits it to one.
    /// addServer: a project server the user just said yes to (C2c), passed in the arguments since Codex won't load it;
    /// its env values go only into the child's environment (`codexEnvironment`).
    static func codex(projectPath: String, serverName: String?, addServer: CodexServer? = nil, codex: URL?,
                      timeout: TimeInterval = 20) async -> [String: ToolList] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var binary = codex
        if binary == nil { binary = await findCodex(home: home) }
        guard let binary else { return [:] }
        let result = await LineRunner.run(
            CodexTalk(serverName: serverName, date: Date()), executable: binary,
            arguments: codexArguments(adding: addServer),
            directory: URL(fileURLWithPath: projectPath),
            environment: codexEnvironment(ConnectionsReader.cliEnvironment(), adding: addServer),
            timeout: timeout)
        return result ?? [:]
    }

    // MARK: Claude Code

    /// `--setting-sources user`: only the user's own settings and servers. A repo's `.claude/settings.local.json`
    /// ran its `apiKeyHelper` under `user,local` in the live check, and `project` loads the repo's `.mcp.json`
    /// with no approval. This project's own servers come back through `--mcp-config <file>`. Hooks are off.
    static func claudeArguments(mcpConfig: URL?) -> [String] {
        var arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                         "--no-session-persistence", "--setting-sources", "user",
                         "--settings", #"{"disableAllHooks":true}"#]
        if let mcpConfig { arguments += ["--mcp-config", mcpConfig.path] }
        return arguments
    }

    /// `{"mcpServers":{...}}` for `--mcp-config`: the approved servers as configured, and the added one built from
    /// its launch, never from the file again. Nil when there are none.
    static func claudeMCPConfig(approved: [String: Data],
                                added: (name: String, launch: ProjectServerLaunch)?) -> Data? {
        var servers: [String: Any] = [:]
        for (name, data) in approved {
            if let config = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] { servers[name] = config }
        }
        if let added { servers[added.name] = added.launch.claudeEntry }
        guard !servers.isEmpty else { return nil }
        return try? JSONSerialization.data(withJSONObject: ["mcpServers": servers], options: [.sortedKeys])
    }

    /// Writes `data` to a new 0600 file in `folder` (made 0700), through a temp file and a rename. Secrets in it
    /// stay out of every process's arguments.
    static func writeConfig(_ data: Data, in folder: URL) throws -> URL {
        try SecureFiles.ensureFolder(folder, createParents: true)
        sweep(folder)
        let url = folder.appendingPathComponent("mcp-\(UUID().uuidString).json")
        try SecureFiles.writeAtomically(data, to: url)
        return url
    }

    /// This project's servers the user already said yes to, as their raw configs: local scope servers in
    /// `~/.claude.json`, and `.mcp.json` servers approved there or in `~/.claude/settings.json`. A yes kept inside
    /// the repo (`.claude/settings*.json`) doesn't count: a cloned repo can ship one.
    static func claudeApprovedServers(home: URL, projectPath: String) -> [String: Data] {
        func object(_ url: URL) -> [String: Any]? {
            guard let data = ConnectionsReader.readFile(url, max: ConnectionsReader.maxConfigSize) else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        func encoded(_ config: Any) -> Data? {
            guard let config = config as? [String: Any] else { return nil }
            return try? JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])
        }
        var entry: [String: Any] = [:]
        if let projects = object(home.appendingPathComponent(".claude.json"))?["projects"] as? [String: Any] {
            let trimmed = projectPath.count > 1 && projectPath.hasSuffix("/") ? String(projectPath.dropLast()) : projectPath
            for key in [projectPath, trimmed, trimmed + "/"] {
                if let found = projects[key] as? [String: Any] { entry = found; break }
            }
        }
        var servers: [String: Data] = [:]
        let project = URL(fileURLWithPath: projectPath)
        if let list = object(project.appendingPathComponent(".mcp.json"))?["mcpServers"] as? [String: Any] {
            let sources = [entry, object(home.appendingPathComponent(".claude/settings.json")) ?? [:]]
            let disabled = Set(sources.flatMap { $0["disabledMcpjsonServers"] as? [String] ?? [] })
            let enabled = Set(sources.flatMap { $0["enabledMcpjsonServers"] as? [String] ?? [] })
            let enableAll = sources.contains { $0["enableAllProjectMcpServers"] as? Bool == true }
            for (name, config) in list where !disabled.contains(name) && (enableAll || enabled.contains(name)) {
                servers[name] = encoded(config)
            }
        }
        // Local scope wins a name clash, as in Claude Code.
        for (name, config) in entry["mcpServers"] as? [String: Any] ?? [:] {
            if let data = encoded(config) { servers[name] = data }
        }
        return servers
    }

    /// A `control_response` line: its request id, and for a success its `response` object with every server's
    /// `config` removed before anything else is read. Nil for any other line.
    static func claudeResponse(_ line: Data) -> (id: String, body: [String: Any]?)? {
        guard line.range(of: Data("control_response".utf8)) != nil,
              let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              object["type"] as? String == "control_response",
              let response = object["response"] as? [String: Any],
              let id = response["request_id"] as? String
        else { return nil }
        guard response["subtype"] as? String == "success", var body = response["response"] as? [String: Any]
        else { return (id, nil) }
        if let servers = body["mcpServers"] as? [Any] {
            body["mcpServers"] = servers.map { item -> Any in
                guard var server = item as? [String: Any] else { return item }
                server.removeValue(forKey: "config")
                return server
            }
        }
        return (id, body)
    }

    /// The lists in an `mcp_status` body, and whether some server is still connecting. Failed and disabled servers
    /// are left out; `needs-auth` ones come back as needing a login.
    static func claudeLists(_ body: [String: Any], date: Date) -> (lists: [String: ToolList], pending: Bool) {
        var lists: [String: ToolList] = [:]
        var pending = false
        for item in body["mcpServers"] as? [Any] ?? [] {
            guard let server = item as? [String: Any], let name = server["name"] as? String, !name.isEmpty
            else { continue }
            switch server["status"] as? String {
            case "connected":
                lists[name] = ToolList(server: name, actions: actions(server["tools"]), source: .claudeRefresh, date: date)
            case "needs-auth":
                lists[name] = ToolList(server: name, actions: [], needsLogin: true, source: .claudeRefresh, date: date)
            case "pending":
                pending = true
            default:
                continue
            }
        }
        return (lists, pending)
    }

    // MARK: Codex

    /// Codex's app server over stdio, with nothing that runs on its own: no notify program, no update check.
    static let codexArguments = ["-c", "notify=[]", "-c", "check_for_update_on_startup=false", "app-server"]

    /// Removes config files a run that ended badly (Coral quit mid-run) left, once they are ten minutes old.
    /// A run lasts 20 s at most. Links are removed, never followed.
    static func sweep(_ folder: URL) {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-600)
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        where name.hasPrefix("mcp-") || name.hasPrefix(".mcp-") {
            let url = folder.appendingPathComponent(name)
            guard let date = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
                  date < cutoff else { continue }
            unlink(url.path)
        }
    }

    /// One server from a project's `.codex/config.toml` that Codex skips in an untrusted project, as the ask
    /// showed it.
    struct CodexServer: Equatable, Sendable {
        var name: String
        var launch: ProjectServerLaunch
    }

    /// `codexArguments`, plus `-c mcp_servers={NAME={...}}` for `server`. Codex merges that table into the
    /// user's own servers. It splits a dotted `-c` key on every dot, quoted or not, so the name sits inside the
    /// value, where any name parses. Env values never go in the arguments: `env_vars` names them, and Codex
    /// passes those from its own environment to the server (`codexEnvironment`).
    static func codexArguments(adding server: CodexServer?) -> [String] {
        guard let server else { return codexArguments }
        var fields: [String] = []
        if let command = server.launch.command {
            fields.append("command=" + GuardQuote.toml(command))
            fields.append("args=[" + server.launch.args.map(GuardQuote.toml).joined(separator: ",") + "]")
            if !server.launch.env.isEmpty {
                fields.append("env_vars=[" + server.launch.envKeys.map(GuardQuote.toml).joined(separator: ",") + "]")
            }
        } else if let url = server.launch.url {
            fields.append("url=" + GuardQuote.toml(url))
        }
        let value = "{" + fields.joined(separator: ",") + "}"
        return Array(codexArguments.dropLast()) + ["-c", "mcp_servers={\(GuardQuote.tomlKey(server.name))=\(value)}"]
            + [codexArguments.last!]
    }

    /// The clean environment plus the added server's env, its keys only. `codexPassesEnv` keeps out every key
    /// that would change Codex itself.
    static func codexEnvironment(_ clean: [String: String], adding server: CodexServer?) -> [String: String] {
        guard let server, server.launch.command != nil else { return clean }
        var environment = clean
        for (key, value) in server.launch.env where codexPassesEnv(key) && clean[key] == nil {
            environment[key] = value
        }
        return environment
    }

    /// Whether an env name from a project's server may go into Codex's own environment: not one the clean
    /// environment sets, not a loader's or a runtime's (`DYLD_`, `LD_`, `NODE_`, `RUST_`), not Codex's or
    /// OpenAI's own, and no proxy or certificate setting.
    static func codexPassesEnv(_ key: String) -> Bool {
        let upper = key.uppercased()
        let names: Set<String> = ["HOME", "USER", "PATH", "LANG", "TERM", "NO_COLOR", "GH_PROMPT_DISABLED",
                                  "GH_NO_UPDATE_NOTIFIER", "NO_UPDATE_NOTIFIER", "SHELL", "TMPDIR", "HTTP_PROXY",
                                  "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY"]
        let prefixes = ["DYLD_", "LD_", "NODE_", "RUST_", "CODEX_", "OPENAI_", "SSL_", "LC_", "MALLOC"]
        return !names.contains(upper) && !prefixes.contains { upper.hasPrefix($0) }
    }

    /// One `mcpServerStatus/list` reply: its lists and the cursor of the next page. A server whose tool list failed
    /// is left out, unless it failed for want of a login. Nil when the reply is an error.
    static func codexPage(_ reply: [String: Any], date: Date) -> (lists: [String: ToolList], nextCursor: String?)? {
        guard let result = reply["result"] as? [String: Any] else { return nil }
        var lists: [String: ToolList] = [:]
        for item in result["data"] as? [Any] ?? [] {
            guard let server = item as? [String: Any], let name = server["name"] as? String, !name.isEmpty
            else { continue }
            let found = actions(server["tools"])
            if server["authStatus"] as? String == "notLoggedIn", found.isEmpty {
                lists[name] = ToolList(server: name, actions: [], needsLogin: true, source: .codexRefresh, date: date)
            } else if server["toolsError"] is String {
                continue
            } else {
                lists[name] = ToolList(server: name, actions: found, source: .codexRefresh, date: date)
            }
        }
        return (lists, result["nextCursor"] as? String)
    }

    /// Codex's binary: every known install, the newest version wins.
    static func findCodex(home: URL) async -> URL? {
        let candidates = codexCandidates(home: home)
        guard candidates.count > 1 else { return candidates.first }
        var best: (url: URL, version: [Int])?
        for url in candidates {
            guard let run = await ConnectionsReader.runCLI(url, ["--version"], .seconds(5)), run.status == 0,
                  let version = codexVersion(run.out) else { continue }
            if best == nil || isNewer(version, than: best!.version) { best = (url, version) }
        }
        return best?.url ?? candidates.first
    }

    static func codexCandidates(home: URL) -> [URL] {
        var urls = ConnectionsReader.defaultBinDirs(home: home).map { $0.appendingPathComponent("codex") }
        urls += [home.appendingPathComponent(".codex/plugins/.plugin-appserver/codex-cli/CodexCLI.app/Contents/MacOS/codex"),
                 URL(fileURLWithPath: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"),
                 URL(fileURLWithPath: "/Applications/Codex.app/Contents/Resources/codex")]
        // The ChatGPT app's own app server daemon keeps one copy per release.
        let releases = home.appendingPathComponent(".codex/packages/app-server-daemon/releases")
        for release in ((try? FileManager.default.contentsOfDirectory(atPath: releases.path)) ?? []).sorted()
        where !release.hasPrefix(".") {
            urls.append(releases.appendingPathComponent(release).appendingPathComponent("CodexCLI.app/Contents/MacOS/codex"))
        }
        var seen = Set<String>()
        return urls.filter { url in
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue,
                  FileManager.default.isExecutableFile(atPath: url.path) else { return false }
            return seen.insert(url.resolvingSymlinksInPath().path).inserted
        }
    }

    /// "codex-cli 0.162.0-alpha.17.2" → [0, 162, 0, 0, 17, 2]; a release ("0.162.0") → [0, 162, 0, 1], so it
    /// sorts after its own pre-releases.
    static func codexVersion(_ text: String) -> [Int]? {
        guard let word = text.split(whereSeparator: \.isWhitespace).first(where: { $0.first?.isNumber == true })
        else { return nil }
        let parts = word.split(separator: "-", maxSplits: 1)
        let core = parts[0].split(separator: ".").compactMap { Int($0) }
        guard !core.isEmpty else { return nil }
        guard parts.count > 1 else { return core + [1] }
        return core + [0] + parts[1].split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
    }

    static func isNewer(_ a: [Int], than b: [Int]) -> Bool {
        for (x, y) in zip(a, b) where x != y { return x > y }
        return a.count > b.count
    }

    // MARK: Shared

    static func findClaude(home: URL) -> URL? {
        if let found = ConnectionsReader(home: home).findBinary("claude") { return found }
        let local = home.appendingPathComponent(".claude/local/claude")
        return FileManager.default.isExecutableFile(atPath: local.path) ? local : nil
    }

    /// `tools` as an array (Claude Code) or keyed by name (Codex): each name with its read only hint.
    static func actions(_ tools: Any?) -> [ToolAction] {
        let items: [Any]
        if let list = tools as? [Any] {
            items = list
        } else if let byName = tools as? [String: Any] {
            items = byName.keys.sorted().map { key in
                var tool = byName[key] as? [String: Any] ?? [:]
                if tool["name"] == nil { tool["name"] = key }
                return tool
            }
        } else {
            return []
        }
        return items.compactMap { item in
            guard let tool = item as? [String: Any], let name = tool["name"] as? String else { return nil }
            return ToolAction(name: name, readOnly: ToolLists.readOnlyHint(tool["annotations"]))
        }
    }
}

// MARK: Talks

/// One side of a JSON lines talk with an agent's process. The runner sends `opening()`, hands each stdout line to
/// `hear`, calls `due` between reads, and stops once `done` or out of time.
protocol LineTalk: Sendable {
    associatedtype Result: Sendable
    mutating func opening() -> [Data]
    mutating func hear(_ line: Data, now: Date) -> [Data]
    mutating func due(now: Date) -> [Data]
    var done: Bool { get }
    /// What the talk learned so far; after a timeout it may be partial or nil.
    var result: Result? { get }
}

/// Claude Code: `initialize`, then `mcp_status` until no server is still connecting.
struct ClaudeTalk: LineTalk {
    static let initID = "coral-tools-init"
    static let statusID = "coral-tools-status-"
    static let maxAsks = 20
    static let retryDelay: TimeInterval = 0.5

    var date: Date
    private(set) var asks = 0
    private(set) var retryAt: Date?
    private(set) var result: [String: ToolList]?
    private(set) var done = false

    init(date: Date) { self.date = date }

    mutating func opening() -> [Data] { [Self.request(Self.initID, "initialize")] }

    mutating func hear(_ line: Data, now: Date) -> [Data] {
        guard !done, let response = ToolListRefresh.claudeResponse(line) else { return [] }
        if response.id == Self.initID, asks == 0 { return [ask()] }
        guard response.id == Self.statusID + String(asks) else { return [] }
        guard let body = response.body else {
            done = true
            return []
        }
        let reply = ToolListRefresh.claudeLists(body, date: date)
        result = reply.lists
        if reply.pending, asks < Self.maxAsks {
            retryAt = now.addingTimeInterval(Self.retryDelay)
        } else {
            done = true
        }
        return []
    }

    mutating func due(now: Date) -> [Data] {
        guard !done, let retryAt, now >= retryAt else { return [] }
        self.retryAt = nil
        return [ask()]
    }

    private mutating func ask() -> Data {
        asks += 1
        return Self.request(Self.statusID + String(asks), "mcp_status")
    }

    private static func request(_ id: String, _ subtype: String) -> Data {
        Data(#"{"type":"control_request","request_id":"\#(id)","request":{"subtype":"\#(subtype)"}}"#.utf8)
    }
}

/// Codex: `initialize`, `initialized`, then `mcpServerStatus/list` page by page.
struct CodexTalk: LineTalk {
    static let maxPages = 20

    var serverName: String?
    var date: Date
    private(set) var result: [String: ToolList]?
    private(set) var done = false
    private var lists: [String: ToolList] = [:]
    private var pages = 0

    init(serverName: String?, date: Date) {
        self.serverName = serverName
        self.date = date
    }

    mutating func opening() -> [Data] {
        [Self.encode(["id": 0, "method": "initialize",
                      "params": ["clientInfo": ["name": "coral-terminal", "title": "Coral Terminal", "version": "1"]]])]
    }

    mutating func hear(_ line: Data, now: Date) -> [Data] {
        // Notifications and the server's own requests carry a `method`; only replies to ours matter.
        guard !done, let reply = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              reply["method"] == nil, let id = reply["id"] as? Int else { return [] }
        if id == 0, pages == 0 {
            if reply["result"] == nil { return finish() }
            return [Self.encode(["method": "initialized"]), list(cursor: nil)]
        }
        guard id == pages, let page = ToolListRefresh.codexPage(reply, date: date) else { return finish() }
        lists.merge(page.lists) { kept, _ in kept }
        if let cursor = page.nextCursor, pages < Self.maxPages { return [list(cursor: cursor)] }
        return finish()
    }

    mutating func due(now: Date) -> [Data] { [] }

    private mutating func finish() -> [Data] {
        result = lists
        done = true
        return []
    }

    private mutating func list(cursor: String?) -> Data {
        pages += 1
        var params: [String: Any] = ["detail": "toolsAndAuthOnly"]
        if let serverName { params["serverName"] = serverName }
        if let cursor { params["cursor"] = cursor }
        return Self.encode(["id": pages, "method": "mcpServerStatus/list", "params": params])
    }

    private static func encode(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }
}

// MARK: Runner

/// Runs an agent in its own process group with a clean environment, talks JSON lines over its stdin and stdout,
/// and always ends the whole group (the agent and any server it started). Stderr is dropped unread.
enum LineRunner {
    static func run<Talk: LineTalk>(_ talk: Talk, executable: URL, arguments: [String], directory: URL,
                                    environment: [String: String], timeout: TimeInterval) async -> Talk.Result? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Talk.Result?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: runBlocking(talk, executable: executable, arguments: arguments,
                                                           directory: directory, environment: environment,
                                                           timeout: timeout))
            }
        }
    }

    static func runBlocking<Talk: LineTalk>(_ talk: Talk, executable: URL, arguments: [String], directory: URL,
                                            environment: [String: String], timeout: TimeInterval) -> Talk.Result? {
        var talk = talk
        guard let child = spawn(executable: executable, arguments: arguments, directory: directory,
                                environment: environment) else { return nil }
        defer { stop(child) }

        func send(_ lines: [Data]) -> Bool {
            lines.allSatisfy { writeAll(child.input, $0 + Data([UInt8(ascii: "\n")])) }
        }
        guard send(talk.opening()) else { return talk.result }

        let deadline = Date().addingTimeInterval(timeout)
        let newline = UInt8(ascii: "\n")
        var buffer = Data()
        var total = 0
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        reading: while !talk.done {
            let now = Date()
            guard now < deadline, send(talk.due(now: now)) else { break }
            var poller = pollfd(fd: child.output, events: Int16(POLLIN), revents: 0)
            let wait = Int32(max(1, min(250, deadline.timeIntervalSince(now) * 1000)))
            let ready = poll(&poller, 1, wait)
            if ready < 0, errno == EINTR { continue }
            if ready < 0 { break }
            if ready == 0 { continue }
            let count = read(child.output, &chunk, chunk.count)
            if count < 0, errno == EINTR || errno == EAGAIN { continue }
            if count <= 0 { break }
            total += count
            if total > ToolListRefresh.outputCap { break }
            buffer.append(contentsOf: chunk[0..<count])
            while let end = buffer.firstIndex(of: newline) {
                let line = Data(buffer[buffer.startIndex..<end])
                buffer.removeSubrange(buffer.startIndex...end)
                guard send(talk.hear(line, now: Date())) else { break reading }
                if talk.done { break reading }
            }
        }
        return talk.result
    }

    struct Child {
        let pid: pid_t
        let input: Int32
        let output: Int32
    }

    /// Starts `executable` as the leader of a new process group, inheriting only stdin and stdout pipes and a null
    /// stderr, with default signal handling.
    static func spawn(executable: URL, arguments: [String], directory: URL, environment: [String: String]) -> Child? {
        var input: [Int32] = [-1, -1]
        var output: [Int32] = [-1, -1]
        guard pipe(&input) == 0 else { return nil }
        guard pipe(&output) == 0 else {
            close(input[0]); close(input[1])
            return nil
        }
        // Coral's other launches must not inherit our ends.
        _ = fcntl(input[1], F_SETFD, FD_CLOEXEC)
        _ = fcntl(output[0], F_SETFD, FD_CLOEXEC)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, input[0], 0)
        posix_spawn_file_actions_adddup2(&actions, output[1], 1)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addchdir_np(&actions, directory.path)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        posix_spawnattr_setflags(&attributes, Int16(flags))
        posix_spawnattr_setpgroup(&attributes, 0)
        var mask = sigset_t()
        sigemptyset(&mask)
        posix_spawnattr_setsigmask(&attributes, &mask)
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for signal in [SIGPIPE, SIGINT, SIGTERM, SIGHUP, SIGQUIT, SIGCHLD, SIGUSR1, SIGUSR2] { sigaddset(&defaults, signal) }
        posix_spawnattr_setsigdefault(&attributes, &defaults)

        let argv = ([executable.path] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup($0.key + "=" + $0.value) } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        let status = posix_spawn(&pid, executable.path, &actions, &attributes, argv, envp)
        close(input[0])
        close(output[1])
        guard status == 0 else {
            close(input[1]); close(output[0])
            return nil
        }
        // A child that exits early must not take Coral down with SIGPIPE.
        _ = fcntl(input[1], F_SETNOSIGPIPE, 1)
        return Child(pid: pid, input: input[1], output: output[0])
    }

    /// Closes the pipes, gives the agent a second to stop its servers, then SIGTERM and SIGKILL to the whole group.
    /// The leader is reaped last, so its group id can't be reused while signals go out.
    static func stop(_ child: Child) {
        close(child.input)
        close(child.output)
        if !exited(child.pid, within: 1) {
            killpg(child.pid, SIGTERM)
            _ = exited(child.pid, within: 1)
        }
        killpg(child.pid, SIGKILL)
        var status: Int32 = 0
        while waitpid(child.pid, &status, 0) < 0, errno == EINTR {}
    }

    /// Whether the process ended within `seconds`. It stays unreaped.
    static func exited(_ pid: pid_t, within seconds: Double) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while true {
            var info = siginfo_t()
            if waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0, info.si_pid == pid { return true }
            if Date() >= end { return false }
            usleep(20_000)
        }
    }

    static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard var base = raw.baseAddress else { return true }
            var left = raw.count
            while left > 0 {
                let written = write(fd, base, left)
                if written < 0, errno == EINTR { continue }
                if written <= 0 { return false }
                base += written
                left -= written
            }
            return true
        }
    }
}
