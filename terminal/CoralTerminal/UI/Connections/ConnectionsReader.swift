import Foundation

/// Reads this Mac's connections (T6.5): CLI logins, MCP servers in each agent's config, and secrets exported in
/// shell dotfiles. Only names, booleans and checked usernames leave a parser: never a token, env or header value,
/// URL path or query, or raw CLI output.
struct ConnectionsReader: ConnectionsSource {
    let home: URL
    /// Runs a CLI with a timeout; nil when it can't start or times out. Tests pass a fake.
    let run: @Sendable (_ executable: URL, _ arguments: [String], _ timeout: Duration) async -> CLIResult?
    /// Where CLIs are looked for, in order.
    let binDirs: [URL]
    /// The names the user added as secrets in the terminal settings: secrets whatever they are called. Nil: none.
    let secretNames: SecretNames?

    /// `secretNames` nil: the app's for this user's own home, none for another (a test's).
    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         run: @escaping @Sendable (URL, [String], Duration) async -> CLIResult? = ConnectionsReader.runCLI,
         binDirs: [URL]? = nil, secretNames: SecretNames? = nil) {
        self.home = home
        self.run = run
        self.binDirs = binDirs ?? ConnectionsReader.defaultBinDirs(home: home)
        let ownHome = home.standardizedFileURL.path == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        self.secretNames = secretNames ?? (ownHome ? .app : nil)
    }

    func check(projectPath: String) async -> [ConnectionItem] {
        async let logins = logins()
        let servers = mcpServers(projectPath: projectPath)
        let tools = Self.tools(servers)
        let secrets = Self.secrets(shellSecrets())
        return await logins + tools + secrets
    }

    // MARK: Files

    /// Files bigger than this are skipped (a large `~/.claude.json` still fits).
    static let maxConfigSize = 64 * 1024 * 1024
    static let maxDotfileSize = 1024 * 1024

    /// A regular file's bytes, or nil when it's missing, not a file, or over `max`. Symlinks are followed (dotfile
    /// managers link `.zshrc` and friends); the file they reach must still be regular and small enough.
    static func readFile(_ url: URL, max: Int) -> Data? {
        let url = url.resolvingSymlinksInPath()
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.intValue <= max
        else { return nil }
        return try? Data(contentsOf: url, options: .mappedIfSafe)
    }

    /// "~/.claude.json" for a path under `home`, else the path as is.
    static func displayPath(_ path: String, home: URL) -> String {
        // `/private/tmp` and `/tmp` name the same folder; try the home as given and in its short form.
        var bases: [String] = []
        for base in [home.path, home.standardizedFileURL.path] where !bases.contains(base) { bases.append(base) }
        for base in bases where !base.isEmpty && base != "/" {
            for candidate in [path, URL(fileURLWithPath: path).standardizedFileURL.path] {
                if candidate == base { return "~" }
                if candidate.hasPrefix(base + "/") { return "~" + candidate.dropFirst(base.count) }
            }
        }
        return path
    }

    private func display(_ url: URL) -> String { Self.displayPath(url.path, home: home) }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    // MARK: MCP servers

    struct MCPServer: Hashable, Sendable {
        var name: String
        var agent: AgentKind
        var thisProjectOnly: Bool
        /// Shown: an http(s) URL's host only, or a scoped npm package ("@playwright/mcp"), or the command's basename. Never args otherwise.
        var transport: String
        /// Lowercased "name command args url-host" used ONLY for matching the known-tools table. Never shown, never in foundIn.
        var matchText: String
        var readOnly: Bool        // url query read_only=true, or arg "--read-only"
        var oneProject: Bool      // url query has project_ref, or an arg starting "--project-ref"
        var foundIn: String       // display path, "~/.claude.json"
        var note: String?         // e.g. "Waits for your OK in Claude Code"
    }

    /// Every agent's servers for `projectPath`: Claude Code, Codex, OpenCode, Copilot.
    func mcpServers(projectPath: String) -> [MCPServer] {
        let project = URL(fileURLWithPath: projectPath)
        var servers: [MCPServer] = []

        let claudeJSON = Self.readFile(home.appendingPathComponent(".claude.json"), max: Self.maxConfigSize)
        let mcpJSON = Self.readFile(project.appendingPathComponent(".mcp.json"), max: Self.maxConfigSize)
        // Where Claude Code keeps the yes or no to a project's `.mcp.json` servers today.
        let settings = [home.appendingPathComponent(".claude/settings.json"),
                        project.appendingPathComponent(".claude/settings.json"),
                        project.appendingPathComponent(".claude/settings.local.json")]
            .compactMap { Self.readFile($0, max: Self.maxConfigSize) }
        servers += Self.claudeServers(claudeJSON: claudeJSON, mcpJSON: mcpJSON, settings: settings,
                                      projectPath: projectPath, home: home)

        for (url, local) in [(home.appendingPathComponent(".codex/config.toml"), false),
                             (project.appendingPathComponent(".codex/config.toml"), true)] {
            guard let data = Self.readFile(url, max: Self.maxConfigSize) else { continue }
            servers += Self.codexServers(toml: String(decoding: data, as: UTF8.self), foundIn: display(url),
                                         thisProjectOnly: local)
        }

        let openCodeHome = home.appendingPathComponent(".config/opencode")
        for (dir, local) in [(openCodeHome, false), (project, true)] {
            for file in ["opencode.json", "opencode.jsonc"] {
                let url = dir.appendingPathComponent(file)
                guard let data = Self.readFile(url, max: Self.maxConfigSize) else { continue }
                servers += Self.openCodeServers(json: data, foundIn: display(url), thisProjectOnly: local)
            }
        }

        let copilot = home.appendingPathComponent(".copilot/mcp-config.json")
        if let data = Self.readFile(copilot, max: Self.maxConfigSize) {
            servers += Self.copilotServers(json: data, foundIn: display(copilot))
        }
        return servers
    }

    /// `home` only shortens the `.mcp.json` display path. `settings`: Claude Code's settings files (user, project,
    /// local), which hold the yes or no to `.mcp.json` servers alongside the older `~/.claude.json` entry.
    static func claudeServers(claudeJSON: Data?, mcpJSON: Data?, settings: [Data] = [], projectPath: String,
                              home: URL) -> [MCPServer] {
        var servers: [MCPServer] = []
        var projectEntry: [String: Any] = [:]

        if let claudeJSON, let root = jsonObject(claudeJSON, json5: false) {
            if let global = root["mcpServers"] as? [String: Any] {
                servers += parseServers(global, agent: .claudeCode, thisProjectOnly: false, foundIn: "~/.claude.json")
            }
            if let projects = root["projects"] as? [String: Any] {
                let trimmed = projectPath.count > 1 && projectPath.hasSuffix("/")
                    ? String(projectPath.dropLast()) : projectPath
                for key in [projectPath, trimmed, trimmed + "/"] {
                    if let entry = projects[key] as? [String: Any] { projectEntry = entry; break }
                }
                if let local = projectEntry["mcpServers"] as? [String: Any] {
                    servers += parseServers(local, agent: .claudeCode, thisProjectOnly: true, foundIn: "~/.claude.json")
                }
            }
        }

        if let mcpJSON, let root = jsonObject(mcpJSON, json5: false),
           let list = root["mcpServers"] as? [String: Any] {
            let sources = [projectEntry] + settings.compactMap { jsonObject($0, json5: false) }
            let disabled = Set(sources.flatMap { $0["disabledMcpjsonServers"] as? [String] ?? [] })
            let enabled = Set(sources.flatMap { $0["enabledMcpjsonServers"] as? [String] ?? [] })
            let enableAll = sources.contains { $0["enableAllProjectMcpServers"] as? Bool == true }
            let path = URL(fileURLWithPath: projectPath).appendingPathComponent(".mcp.json").path
            let shown = displayPath(path, home: home)
            for var server in parseServers(list, agent: .claudeCode, thisProjectOnly: true, foundIn: shown)
            where !disabled.contains(server.name) {
                if !enableAll && !enabled.contains(server.name) {
                    server.note = "Waits for your OK in Claude Code"
                }
                servers.append(server)
            }
        }
        return servers
    }

    static func copilotServers(json: Data, foundIn: String) -> [MCPServer] {
        guard let root = jsonObject(json, json5: false), let list = root["mcpServers"] as? [String: Any] else { return [] }
        return parseServers(list, agent: .copilot, thisProjectOnly: false, foundIn: foundIn)
    }

    static func openCodeServers(json: Data, foundIn: String, thisProjectOnly: Bool) -> [MCPServer] {
        guard let root = jsonObject(json, json5: true), let list = root["mcp"] as? [String: Any] else { return [] }
        var servers: [MCPServer] = []
        for name in list.keys.sorted() {
            guard let entry = list[name] as? [String: Any] else { continue }
            if entry["enabled"] as? Bool == false { continue }
            let commandLine = (entry["command"] as? [Any])?.compactMap { $0 as? String } ?? []
            let url = entry["url"] as? String
            guard url != nil || !commandLine.isEmpty else { continue }
            servers.append(makeServer(name: name, agent: .openCode, thisProjectOnly: thisProjectOnly,
                                      command: commandLine.first, args: Array(commandLine.dropFirst()), url: url,
                                      foundIn: foundIn))
        }
        return servers
    }

    /// Claude Code and Copilot shape: name → {url} or {command, args}. Every other key (env, headers) is never read.
    private static func parseServers(_ list: [String: Any], agent: AgentKind, thisProjectOnly: Bool,
                                     foundIn: String) -> [MCPServer] {
        var servers: [MCPServer] = []
        for name in list.keys.sorted() {
            guard let entry = list[name] as? [String: Any] else { continue }
            let command = entry["command"] as? String
            let args = (entry["args"] as? [Any])?.compactMap { $0 as? String } ?? []
            let url = entry["url"] as? String
            guard url != nil || command != nil else { continue }
            servers.append(makeServer(name: name, agent: agent, thisProjectOnly: thisProjectOnly,
                                      command: command, args: args, url: url, foundIn: foundIn))
        }
        return servers
    }

    private static func jsonObject(_ data: Data, json5: Bool) -> [String: Any]? {
        guard !data.isEmpty else { return nil }
        let options: JSONSerialization.ReadingOptions = json5 ? [.json5Allowed] : []
        return (try? JSONSerialization.jsonObject(with: data, options: options)) as? [String: Any]
    }

    // MARK: Codex TOML

    /// A line scanner for Codex's MCP servers, in each form TOML allows: `[mcp_servers.NAME]` tables, `NAME = {...}`
    /// inline tables under `[mcp_servers]`, and dotted keys (`mcp_servers.NAME.command = ...`) before any table.
    /// Sub tables (env, headers, tools) and every other table are skipped without looking at their values; for a
    /// server only command, args, url and enabled are read.
    static func codexServers(toml: String, foundIn: String, thisProjectOnly: Bool) -> [MCPServer] {
        codexEntries(toml: toml, envOf: nil).compactMap { server in
            guard server.enabled, server.url != nil || server.command != nil else { return nil }
            return makeServer(name: server.name, agent: .codex, thisProjectOnly: thisProjectOnly,
                              command: server.command, args: server.args, url: server.url, foundIn: foundIn)
        }
    }

    /// One server's config with its env, for a List actions the user is asked about (C2c): the exact name, else
    /// the only one that matches it ignoring case. `.refused` when it has a key outside `codexKeys` (a bearer token
    /// variable, headers, a working folder, a sub table), both a command and a url, a value of the wrong shape, or
    /// an env name `ToolListRefresh.codexPassesEnv` refuses. Nil when it is missing, off, or has neither command
    /// nor url. Never logged; only the launch's shown text is shown.
    static func codexServerConfig(toml: String, name: String) -> (name: String, server: ProjectServer)? {
        let names = codexEntries(toml: toml, envOf: nil).map(\.name)
        let folded = names.filter { $0.lowercased() == name.lowercased() }
        guard let found = names.contains(name) ? name : folded.count == 1 ? folded[0] : nil,
              let server = codexEntries(toml: toml, envOf: found).first(where: { $0.name == found }),
              server.enabled, server.command != nil || server.url != nil else { return nil }
        let launch = ProjectServerLaunch(command: server.command, args: server.args, env: server.env, url: server.url)
        guard !server.unknown, launch.isOneStart,
              launch.env.keys.allSatisfy({ ProjectServerLaunch.isEnvName($0) && ToolListRefresh.codexPassesEnv($0) })
        else { return (found, .refused) }
        return (found, .launch(launch))
    }

    /// The keys a Codex server may have for an ask. The tool filters only narrow what it lists.
    static let codexKeys: Set<String> = ["command", "args", "env", "url", "enabled", "enabled_tools", "disabled_tools"]

    private struct CodexEntry {
        var name: String
        var command: String?
        var args: [String] = []
        var url: String?
        var enabled = true
        /// Read only for the server named `envOf`.
        var env: [String: String] = [:]
        /// For `envOf` only: something Coral can't pass on as written (a key outside `codexKeys`, a sub table,
        /// a value of the wrong shape).
        var unknown = false
    }

    /// The scanner behind both: every server in file order. `envOf`: the one server whose env is read too
    /// (`env = {...}`, `env.KEY = ...`, `[mcp_servers.NAME.env]`); every other server's env is never looked at.
    private static func codexEntries(toml: String, envOf: String?) -> [CodexEntry] {
        /// Where the scanner is: before any table, in `[mcp_servers]`, in one server's table, in `envOf`'s env
        /// table, or anywhere else.
        enum Place { case root, serversTable, server, serverEnv, other }
        var order: [String] = []
        var pending: [String: CodexEntry] = [:]
        var place = Place.root
        var current: String?       // the server whose table we're in
        var argsBuffer: String?    // an `args = [` that hasn't closed yet

        func touch(_ name: String) {
            if pending[name] == nil { order.append(name); pending[name] = CodexEntry(name: name) }
        }
        /// For `envOf`: marks what Coral can't pass on as written. Every other server is never looked at.
        func odd(_ name: String) {
            guard name == envOf else { return }
            touch(name)
            pending[name]?.unknown = true
        }
        /// One plain one line string, else nil (and `odd` for `envOf`).
        func string(_ value: String, of name: String) -> String? {
            guard !value.hasPrefix("\"\"\""), !value.hasPrefix("'''"), value.hasPrefix("\"") || value.hasPrefix("'"),
                  let text = quotedStrings(value).first else {
                odd(name)
                return nil
            }
            return text
        }
        /// One of the four keys a server may have, and env for `envOf`; every other key's value is never read.
        func apply(_ key: String, _ value: String, to name: String) {
            touch(name)
            switch key {
            // Read before writing: `string` may mark the entry itself.
            case "command":
                let command = string(value, of: name)
                pending[name]?.command = command
            case "url":
                let url = string(value, of: name)
                pending[name]?.url = url
            case "enabled": if value == "false" { pending[name]?.enabled = false }
            case "args":
                if value.hasPrefix("["), arrayClosed(value) { pending[name]?.args = quotedStrings(value) } else { odd(name) }
            case "env":
                guard name == envOf else { break }
                guard let entries = inlineEntries(value) else { odd(name); break }
                for (key, entry) in entries { setEnv(key, entry, of: name) }
            default:
                // Bearer tokens and the rest: never read. The tool filters only narrow the list.
                if !Self.codexKeys.contains(key) { odd(name) }
            }
        }
        func setEnv(_ key: String, _ value: String, of name: String) {
            guard name == envOf, let text = string(value, of: name) else { return }
            touch(name)
            pending[name]?.env[key] = text
        }

        for rawLine in toml.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = stripComment(String(rawLine)).trimmingCharacters(in: .whitespaces)

            if let buffer = argsBuffer {
                let joined = buffer + " " + line
                if arrayClosed(joined) {
                    if let current { pending[current]?.args = quotedStrings(joined) }
                    argsBuffer = nil
                } else {
                    argsBuffer = joined
                }
                continue
            }
            if line.isEmpty { continue }

            if line.hasPrefix("[") {
                current = nil
                // An array of tables under `envOf` (`[[mcp_servers.NAME.x]]`) is something Coral can't pass on.
                if line.hasPrefix("[["), line.hasSuffix("]]"),
                   let segments = headerSegments(String(line.dropFirst().dropLast())),
                   segments.count >= 2, segments[0] == "mcp_servers" {
                    odd(segments[1])
                }
                let segments = headerSegments(line)
                if let segments, segments.count >= 3, segments[0] == "mcp_servers",
                   !(segments.count == 3 && segments[2] == "env") {
                    odd(segments[1])
                }
                if let segments, segments.count == 2, segments[0] == "mcp_servers" {
                    place = .server
                    current = segments[1]
                    touch(segments[1])
                } else if let segments, segments.count == 3, segments[0] == "mcp_servers", segments[2] == "env",
                          segments[1] == envOf {
                    place = .serverEnv
                    current = segments[1]
                } else if segments == ["mcp_servers"] {
                    place = .serversTable
                } else {
                    place = .other
                }
                continue
            }
            guard place != .other, let eq = indexOutsideQuotes(of: "=", in: line),
                  let keys = headerSegments("[" + line[..<eq].trimmingCharacters(in: .whitespaces) + "]")
            else { continue }
            let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)

            // The key's path below `mcp_servers`: [NAME] (inline table), [NAME, KEY] or [NAME, "env", KEY].
            var path: [String]
            switch place {
            case .server:
                guard let current else { continue }
                guard keys.count == 1 || (keys.count == 2 && keys[0] == "env") else {
                    odd(current)
                    continue
                }
                if keys == ["args"], value.hasPrefix("["), !arrayClosed(value) {
                    argsBuffer = value
                    continue
                }
                path = [current] + keys
            case .serverEnv:
                guard let current else { continue }
                guard keys.count == 1 else {
                    odd(current)
                    continue
                }
                path = [current, "env", keys[0]]
            case .serversTable:
                path = keys
            case .root:
                guard keys.first == "mcp_servers" else { continue }
                path = Array(keys.dropFirst())
            case .other:
                continue
            }
            if path.count == 1, let entries = inlineEntries(value) {
                touch(path[0])
                for (key, entry) in entries { apply(key, entry, to: path[0]) }
            } else if path.count == 2 {
                apply(path[1], value, to: path[0])
            } else if path.count == 3, path[1] == "env" {
                setEnv(path[2], value, of: path[0])
            } else if let first = path.first {
                odd(first)
            }
        }
        return order.compactMap { pending[$0] }
    }

    /// `{ a = "x", b = [1, 2], env = { K = "v" } }` → [("a", "\"x\""), ("b", "[1, 2]"), ("env", "{ K = \"v\" }")]:
    /// the top level's keys with their raw values. A part that isn't one plain key and a value comes back under
    /// the key "", so a reader can tell. Nil when `text` isn't an inline table.
    private static func inlineEntries(_ text: String) -> [(String, String)]? {
        guard text.hasPrefix("{"), text.hasSuffix("}") else { return nil }
        let inner = String(text.dropFirst().dropLast())
        var parts: [String] = []
        var part = ""
        var depth = 0
        var quote: Character?
        var escaped = false
        for c in inner {
            if let q = quote {
                if escaped { escaped = false } else if q == "\"" && c == "\\" { escaped = true } else if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == "[" || c == "{" {
                depth += 1
            } else if c == "]" || c == "}" {
                depth -= 1
            } else if c == ",", depth == 0 {
                parts.append(part)
                part = ""
                continue
            }
            part.append(c)
        }
        parts.append(part)
        return parts.compactMap { part in
            if part.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
            guard let eq = indexOutsideQuotes(of: "=", in: part) else { return ("", part) }
            let key = part[..<eq].trimmingCharacters(in: .whitespaces)
            let value = part[part.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            guard let segments = headerSegments("[" + key + "]"), segments.count == 1 else { return ("", value) }
            return (segments[0], value)
        }
    }

    /// `[a.b."c.d"]` → ["a", "b", "c.d"]; nil when the header isn't a plain table header.
    private static func headerSegments(_ line: String) -> [String]? {
        guard line.hasPrefix("["), !line.hasPrefix("[["), line.hasSuffix("]") else { return nil }
        let body = Array(line.dropFirst().dropLast())
        var segments: [String] = []
        var i = 0
        func skipSpaces() { while i < body.count, body[i] == " " || body[i] == "\t" { i += 1 } }
        while true {
            skipSpaces()
            guard i < body.count else { return nil }
            var segment = ""
            if body[i] == "\"" || body[i] == "'" {
                let quote = body[i]
                i += 1
                while i < body.count, body[i] != quote {
                    if quote == "\"", body[i] == "\\", i + 1 < body.count { i += 1 }
                    segment.append(body[i])
                    i += 1
                }
                guard i < body.count else { return nil }
                i += 1
            } else {
                while i < body.count, body[i].isLetter || body[i].isNumber || body[i] == "_" || body[i] == "-" {
                    segment.append(body[i])
                    i += 1
                }
                guard !segment.isEmpty else { return nil }
            }
            segments.append(segment)
            skipSpaces()
            if i == body.count { return segments }
            guard body[i] == "." else { return nil }
            i += 1
        }
    }

    /// Drops a `# comment` that sits outside quotes.
    private static func stripComment(_ line: String) -> String {
        guard let hash = indexOutsideQuotes(of: "#", in: line) else { return line }
        return String(line[..<hash])
    }

    private static func indexOutsideQuotes(of target: Character, in line: String) -> String.Index? {
        var quote: Character?
        var escaped = false
        var i = line.startIndex
        while i < line.endIndex {
            let c = line[i]
            if let q = quote {
                if escaped { escaped = false } else if q == "\"" && c == "\\" { escaped = true } else if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == target {
                return i
            }
            i = line.index(after: i)
        }
        return nil
    }

    /// Whether a `[` array has its closing `]` outside quotes.
    private static func arrayClosed(_ text: String) -> Bool {
        var depth = 0
        var quote: Character?
        var escaped = false
        for c in text {
            if let q = quote {
                if escaped { escaped = false } else if q == "\"" && c == "\\" { escaped = true } else if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == "[" {
                depth += 1
            } else if c == "]" {
                depth -= 1
                if depth <= 0 { return true }
            }
        }
        return false
    }

    /// Every "basic" or 'literal' string in `text`, in order.
    private static func quotedStrings(_ text: String) -> [String] {
        var strings: [String] = []
        var quote: Character?
        var escaped = false
        var current = ""
        for c in text {
            if let q = quote {
                if escaped {
                    switch c {
                    case "n": current.append("\n")
                    case "t": current.append("\t")
                    default: current.append(c)
                    }
                    escaped = false
                } else if q == "\"" && c == "\\" {
                    escaped = true
                } else if c == q {
                    strings.append(current)
                    current = ""
                    quote = nil
                } else {
                    current.append(c)
                }
            } else if c == "\"" || c == "'" {
                quote = c
            }
        }
        return strings
    }

    // MARK: Server shape

    private static func makeServer(name: String, agent: AgentKind, thisProjectOnly: Bool, command: String?,
                                   args: [String], url: String?, foundIn: String) -> MCPServer {
        var readOnly = args.contains("--read-only")
        var oneProject = args.contains { $0.hasPrefix("--project-ref") }
        var host = ""
        if let url, let parsed = URLComponents(string: url) {
            host = parsed.host ?? ""
            for item in parsed.queryItems ?? [] {
                if item.name == "read_only", item.value?.lowercased() == "true" { readOnly = true }
                if item.name == "project_ref" { oneProject = true }
            }
        }
        let transport = url != nil ? (host.isEmpty ? "a remote server" : host) : stdioTransport(command: command, args: args)
        let matchText = ([name, command ?? ""] + args + [host]).joined(separator: " ").lowercased()
        return MCPServer(name: name, agent: agent, thisProjectOnly: thisProjectOnly, transport: transport,
                         matchText: matchText, readOnly: readOnly, oneProject: oneProject, foundIn: foundIn, note: nil)
    }

    /// A scoped npm package, else an arg that looks like an MCP package name, else the command's basename. Nothing
    /// else from args, since tokens often sit there.
    static func stdioTransport(command: String?, args: [String]) -> String {
        for arg in args where arg.hasPrefix("@") && arg.contains("/") {
            var package = arg
            if let at = package.lastIndex(of: "@"), at != package.startIndex { package = String(package[..<at]) }
            if isPackageName(package.lowercased(), scoped: true) { return package.lowercased() }
        }
        for arg in args {
            let lower = arg.lowercased()
            if lower.count <= 60, lower.contains("mcp"), isPackageName(lower, scoped: false) { return lower }
        }
        let base = URL(fileURLWithPath: command ?? "").lastPathComponent
        let allowed = base.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._+-".contains($0)) }
        return !base.isEmpty && base.count <= 60 && allowed ? base : "a local command"
    }

    /// `@scope/name` or `name`, lowercase letters, digits and dashes (plus dots and underscores in scoped names).
    private static func isPackageName(_ text: String, scoped: Bool) -> Bool {
        if scoped {
            let parts = text.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
            guard text.hasPrefix("@"), parts.count == 2, text.count <= 100 else { return false }
            return parts.allSatisfy { part in
                !part.isEmpty && part.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || "-._".contains($0)) }
            }
        }
        return !text.isEmpty && text.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") }
    }

    // MARK: Tools

    static func tools(_ servers: [MCPServer]) -> [ConnectionItem] {
        var order: [String] = []
        var groups: [String: [MCPServer]] = [:]
        for server in servers {
            let key = server.name.lowercased()
            if groups[key] == nil { order.append(key); groups[key] = [] }
            groups[key]!.append(server)
        }
        let items = order.map { key -> ConnectionItem in
            let group = groups[key]!
            let agents = Set(group.map(\.agent))
            let scope = group.allSatisfy(\.thisProjectOnly) ? " · this project" : " · all projects"
            var foundIn: [String] = []
            for path in group.map(\.foundIn) where !foundIn.contains(path) { foundIn.append(path) }
            var notes: [String] = []
            for note in group.compactMap(\.note) where !notes.contains(note) { notes.append(note) }
            foundIn += notes
            foundIn.append("Runs \(group[0].transport)")
            let words = toolWords(matchText: group.map(\.matchText).joined(separator: " "),
                                  readOnly: group.allSatisfy(\.readOnly),
                                  oneProject: group.allSatisfy { $0.oneProject || $0.readOnly })
            // Any config (a cloned repo's too) can call a server "github": say where the words come from.
            if words.flag == nil, words.can != unknownTool.can {
                foundIn.append("What it can do is read from its name; Coral doesn't run it to check")
            }
            return ConnectionItem(id: "tool:\(key)", kind: .tool, name: group[0].name,
                                  source: ConnectionWords.kindNames(agents) + scope, can: words.can,
                                  short: words.short, flag: words.flag, agents: agents, foundIn: foundIn)
        }
        return items.sorted { a, b in
            if (a.flag != nil) != (b.flag != nil) { return a.flag != nil }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    private static func toolWords(matchText: String, readOnly: Bool,
                                  oneProject: Bool) -> (can: String, short: String, flag: ConnectionItem.Flag?) {
        func has(_ words: String...) -> Bool { words.contains { matchText.contains($0) } }
        if has("supabase") {
            if readOnly { return ("Reads your Supabase projects", "read only", nil) }
            if oneProject { return ("Runs SQL on one Supabase project", "SQL, one project", nil) }
            return ("Runs SQL and manages every Supabase project", "SQL, projects", .fullAccount)
        }
        if has("chrome-devtools", "playwright", "puppeteer", "browser") {
            return ("Controls a browser on this Mac", "a browser", nil)
        }
        if has("github") { return ("Reads and writes code, issues and pull requests", "code, issues", nil) }
        if has("linear") { return ("Reads and edits issues", "issues", nil) }
        if has("vercel") { return ("Deploys and manages your Vercel projects", "deploys", .fullAccount) }
        if has("stripe") { return ("Reaches your Stripe account", "payments", .fullAccount) }
        if has("postgres", "mysql", "sqlite", "neon") { return ("Runs SQL on a database", "SQL", nil) }
        if has("filesystem") { return ("Reads and writes files on this Mac", "files", nil) }
        if has("sentry") { return ("Reads errors and issues", "errors", nil) }
        if has("slack") { return ("Reads and sends Slack messages", "messages", nil) }
        if has("notion") { return ("Reads and edits Notion pages", "pages", nil) }
        if has("figma") { return ("Reads and edits Figma files", "designs", nil) }
        if has("context7") { return ("Reads library docs", "docs", nil) }
        return unknownTool
    }

    private static let unknownTool: (can: String, short: String, flag: ConnectionItem.Flag?) =
        ("Tools Coral can't list yet", "its tools", nil)

    // MARK: Logins

    /// A login on this Mac works from every agent and every shell.
    static let loginAgents = ConnectionItem.everyAgent.union([.shell])

    /// GitHub, Supabase, Vercel, AWS, Google Cloud, in that order. The three CLIs run at once.
    func logins() async -> [ConnectionItem] {
        let gh = findBinary("gh")
        let supabase = findBinary("supabase")
        let vercel = findBinary("vercel")
        let vercelAuth = [home.appendingPathComponent("Library/Application Support/com.vercel.cli/auth.json"),
                          home.appendingPathComponent(".local/share/com.vercel.cli/auth.json")]
            .first { exists($0) }
        let run = self.run

        async let ghItem: ConnectionItem? = {
            guard let gh, let result = await run(gh, ["auth", "status", "--hostname", "github.com"], .seconds(6))
            else { return nil }
            return Self.ghLogin(result)
        }()
        async let supabaseItem: ConnectionItem? = {
            guard let supabase, let result = await run(supabase, ["projects", "list", "-o", "json"], .seconds(10))
            else { return nil }
            return Self.supabaseLogin(result)
        }()
        let vercelShown = vercelAuth.map(display)
        async let vercelItem: ConnectionItem? = {
            guard let vercelShown else { return nil }
            var whoami: CLIResult?
            if let vercel { whoami = await run(vercel, ["whoami"], .seconds(8)) }
            guard var item = Self.vercelLogin(signedIn: true, whoami: whoami) else { return nil }
            item.foundIn = [vercelShown]
            return item
        }()

        var items: [ConnectionItem] = []
        if let item = await ghItem { items.append(item) }
        if let item = await supabaseItem { items.append(item) }
        if let item = await vercelItem { items.append(item) }

        let aws = [(home.appendingPathComponent(".aws/credentials"), "credentials file"),
                   (home.appendingPathComponent(".aws/config"), "config file")].first { exists($0.0) }
        if let (url, what) = aws {
            items.append(ConnectionItem(id: "login:aws", kind: .login, name: "AWS", source: "aws · \(what)",
                                        can: "Whatever its keys allow; Coral can't tell yet", short: "can't tell",
                                        flag: nil, agents: Self.loginAgents, foundIn: [display(url)]))
        }
        let gcloud = [home.appendingPathComponent(".config/gcloud/credentials.db"),
                      home.appendingPathComponent(".config/gcloud/application_default_credentials.json")]
            .first { exists($0) }
        if let gcloud {
            items.append(ConnectionItem(id: "login:gcloud", kind: .login, name: "Google Cloud",
                                        source: "gcloud · signed in",
                                        can: "Whatever its keys allow; Coral can't tell yet", short: "can't tell",
                                        flag: nil, agents: Self.loginAgents, foundIn: [display(gcloud)]))
        }
        return items
    }

    static func ghLogin(_ result: CLIResult) -> ConnectionItem? {
        let lines = (result.out + "\n" + result.err).split(whereSeparator: \.isNewline).map(String.init)
        guard let loggedIn = lines.firstIndex(where: { $0.contains("Logged in to github.com") }) else { return nil }

        let line = lines[loggedIn]
        let tail = line[line.range(of: "Logged in to github.com")!.upperBound...]
        let words = tail.split(whereSeparator: \.isWhitespace).map(String.init)
        var user: String?
        if let i = words.firstIndex(where: { $0 == "account" || $0 == "as" }), i + 1 < words.count {
            let candidate = words[i + 1].trimmingCharacters(in: CharacterSet(charactersIn: "()'\"`,."))
            if isGitHubName(candidate) { user = candidate }
        }

        var scopes: [String]?
        for later in lines[loggedIn...].dropFirst() {
            if later.contains("Logged in to") { break }
            if later.contains("Token scopes:") {
                scopes = quotedScopes(later)
                break
            }
        }

        var item = ConnectionItem(id: "login:gh", kind: .login, name: "GitHub",
                                  source: user.map { "gh · signed in as \($0)" } ?? "gh · signed in",
                                  can: "Everything your GitHub account can do", short: "full account",
                                  flag: .fullAccount, agents: Self.loginAgents, foundIn: ["gh auth status"])
        guard let scopes else { return item }

        let has = Set(scopes)
        var phrases: [(String, String)] = []
        if has.contains("repo") { phrases.append(("read and write code", "code")) }
        else if has.contains("public_repo") { phrases.append(("write public code", "public code")) }
        if has.contains("workflow") { phrases.append(("run workflows", "workflows")) }
        if has.contains("write:packages") { phrases.append(("publish packages", "packages")) }
        if has.contains("delete_repo") { phrases.append(("delete repos", "delete repos")) }
        if has.contains("admin:org") || has.contains("write:org") { phrases.append(("manage your org", "org")) }
        if has.contains("gist") { phrases.append(("gists", "gists")) }

        if phrases.isEmpty {
            item.can = "Reads public data"
            item.short = "read only"
        } else {
            let can = phrases.map(\.0).joined(separator: ", ")
            item.can = can.prefix(1).uppercased() + can.dropFirst()
            item.short = phrases.map(\.1).joined(separator: ", ")
        }
        item.flag = has.contains("delete_repo") || scopes.contains { $0.hasPrefix("admin:") } ? .fullAccount : nil
        if !scopes.isEmpty { item.foundIn.append("Scopes: " + scopes.joined(separator: ", ")) }
        return item
    }

    /// `'repo', 'workflow'` → ["repo", "workflow"]; only scope-shaped names.
    private static func quotedScopes(_ line: String) -> [String] {
        let parts = line.split(separator: "'", omittingEmptySubsequences: false)
        var scopes: [String] = []
        for (i, part) in parts.enumerated() where i % 2 == 1 {
            let scope = String(part)
            let ok = !scope.isEmpty && scope.count <= 40
                && scope.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || "_:-".contains($0)) }
            if ok, !scopes.contains(scope) { scopes.append(scope) }
        }
        return scopes
    }

    private static func isGitHubName(_ name: String) -> Bool {
        guard let first = name.first, name.count <= 39, first.isASCII, first.isLetter || first.isNumber else { return false }
        return name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    static func supabaseLogin(_ result: CLIResult) -> ConnectionItem? {
        guard result.status == 0,
              let array = (try? JSONSerialization.jsonObject(with: Data(result.out.utf8))) as? [Any]
        else { return nil }
        let count = array.count
        return ConnectionItem(id: "login:supabase", kind: .login, name: "Supabase",
                              source: "supabase · full-access token",
                              can: "Every project in your account" + (count > 0 ? " (\(count))" : ""),
                              short: "every project", flag: .fullAccount, agents: Self.loginAgents,
                              foundIn: ["supabase projects list"])
    }

    /// `foundIn` is left empty; `logins()` fills in the auth file's path.
    static func vercelLogin(signedIn: Bool, whoami: CLIResult?) -> ConnectionItem? {
        guard signedIn else { return nil }
        var user: String?
        if let whoami {
            // `vercel logout` leaves auth.json behind: a whoami that fails means no login.
            guard whoami.status == 0 else { return nil }
            let last = whoami.out.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .last { !$0.isEmpty }
            if let last, isVercelName(last) { user = last }
        }
        return ConnectionItem(id: "login:vercel", kind: .login, name: "Vercel",
                              source: user.map { "vercel · signed in as \($0)" } ?? "vercel · signed in",
                              can: "Deploys previews and production", short: "deploys", flag: .fullAccount,
                              agents: Self.loginAgents, foundIn: [])
    }

    private static func isVercelName(_ name: String) -> Bool {
        guard let first = name.first, name.count <= 64, first.isASCII, first.isLetter || first.isNumber else { return false }
        return name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
    }

    // MARK: Secrets

    static let dotfiles = [".zshenv", ".zprofile", ".zshrc", ".zlogin", ".bash_profile", ".bashrc", ".profile",
                           ".config/fish/config.fish"]

    /// Secret names exported in the shell dotfiles, with the display path of each file that exports them.
    func shellSecrets() -> [(name: String, file: String)] {
        var found: [(name: String, file: String)] = []
        let marked = secretNames?.load() ?? []
        for file in Self.dotfiles {
            let url = home.appendingPathComponent(file)
            guard let data = Self.readFile(url, max: Self.maxDotfileSize),
                  let text = String(data: data, encoding: .utf8) else { continue }
            for name in Self.exportedSecretNames(in: text, marked: marked) { found.append((name, display(url))) }
        }
        return found
    }

    /// Names from `export NAME=` (sh) and `set -x NAME` (fish) lines that look like secrets, or that the user
    /// added as secrets (`marked`). The value is never kept.
    static func exportedSecretNames(in text: String, marked: Set<String> = []) -> [String] {
        var names: [String] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") { continue }
            guard let name = shExport(line) ?? fishExport(line), marked.contains(name) || isSecretName(name),
                  !names.contains(name) else { continue }
            names.append(name)
        }
        return names
    }

    /// `export NAME=...` → NAME.
    static func shExport(_ line: String) -> String? {
        guard line.hasPrefix("export"), let next = line.dropFirst(6).first, next == " " || next == "\t" else { return nil }
        let rest = line.dropFirst(6).drop { $0 == " " || $0 == "\t" }
        let name = identifierPrefix(rest)
        guard !name.isEmpty, rest.dropFirst(name.count).first == "=" else { return nil }
        return name
    }

    /// `set -gx NAME ...` → NAME, when a flag holds an x.
    static func fishExport(_ line: String) -> String? {
        let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard words.first == "set" else { return nil }
        var exported = false
        var i = 1
        while i < words.count, words[i].hasPrefix("-") {
            let flag = words[i].dropFirst()
            guard !flag.isEmpty, flag.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
            if flag.contains("x") { exported = true }
            i += 1
        }
        guard exported, i < words.count else { return nil }
        let word = words[i]
        let name = identifierPrefix(word)
        guard !name.isEmpty else { return nil }
        if let after = word.dropFirst(name.count).first, after.isLetter || after.isNumber || after == "_" { return nil }
        return name
    }

    /// The leading `[A-Za-z_][A-Za-z0-9_]*` run.
    static func identifierPrefix(_ text: Substring) -> String {
        var name = ""
        for c in text {
            let isWord = c.isASCII && (c.isLetter || c == "_" || (c.isNumber && !name.isEmpty))
            guard isWord else { break }
            name.append(c)
        }
        return name
    }

    /// A name that looks like it holds a secret: a part like KEY, TOKEN or WEBHOOK, a database URL, or a bare
    /// provider name (`OPENAI`). Not when it ends in a part that names a place (PATH, DIR, URL ...).
    static func isSecretName(_ name: String) -> Bool {
        let upper = name.uppercased()
        let urls: Set<String> = ["DATABASE_URL", "POSTGRES_URL", "REDIS_URL", "MONGODB_URI"]
        if urls.contains(upper) { return true }
        let providers: Set<String> = ["OPENAI", "ANTHROPIC", "GEMINI", "GROQ", "MISTRAL", "COHERE", "HF"]
        if providers.contains(upper) { return true }
        let parts = upper.split(separator: "_").map(String.init)
        let plain: Set<String> = ["PATH", "DIR", "HOME", "FILE", "SOCK", "ID", "URL"]
        if let last = parts.last, plain.contains(last) { return false }
        let secret: Set<String> = ["KEY", "TOKEN", "SECRET", "PASSWORD", "PASSWD", "PASS", "PAT", "CREDENTIAL",
                                   "CREDENTIALS", "AUTH", "APIKEY", "WEBHOOK", "DSN", "COOKIE", "PRIVATE", "SIGNING",
                                   "SALT"]
        return parts.contains { secret.contains($0) }
    }

    static func secrets(_ found: [(name: String, file: String)]) -> [ConnectionItem] {
        var order: [String] = []
        var files: [String: [String]] = [:]
        for (name, file) in found {
            if files[name] == nil { order.append(name); files[name] = [] }
            if !files[name]!.contains(file) { files[name]!.append(file) }
        }
        return order.sorted().map { name in
            let paths = files[name]!
            return ConnectionItem(id: "secret:\(name)", kind: .secret, name: name,
                                  source: "set in your terminal settings", can: "\(secretLabel(name)), readable by every agent",
                                  short: "readable", flag: .secret,
                                  agents: ConnectionItem.everyAgent.union([.shell]), foundIn: paths)
        }
    }

    private static func secretLabel(_ name: String) -> String {
        let n = name.uppercased()
        if n.contains("STRIPE") { return "Stripe key" }
        if n.contains("OPENAI") { return "OpenAI key" }
        if n.contains("ANTHROPIC") { return "Anthropic key" }
        if n.contains("GEMINI") || n.contains("GOOGLE_GENERATIVE_AI") { return "Gemini key" }
        if n.contains("GITHUB") || n.hasPrefix("GH_") { return "GitHub token" }
        if n.contains("AWS") { return "AWS key" }
        if n.contains("SUPABASE") { return "Supabase key" }
        if n.contains("VERCEL") { return "Vercel token" }
        if n.hasPrefix("HF_") || n.contains("HUGGINGFACE") { return "Hugging Face token" }
        if n.contains("NPM") { return "npm token" }
        if ["DATABASE", "POSTGRES", "REDIS", "MONGODB"].contains(where: n.contains) { return "Database login" }
        return "A secret"
    }
}
