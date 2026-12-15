import CryptoKit
import Foundation

/// Whether the user already said yes to each MCP server of a project (I2, Figma C2c). A server is approved when
/// the agent that would list it (Claude Code, else Codex) has it approved in its own config: Claude Code's
/// `~/.claude.json` (top level or this project's local scope), or a `.mcp.json` server its user settings enable;
/// Codex's `~/.codex/config.toml`, or a project server when Codex trusts the project. Anything else is not
/// approved: a cloned repo can ship one, so Coral asks before it starts it to list its actions, showing exactly
/// what it will start (`ProjectServerLaunch`). Only names, flags and a command with every value that could be a
/// secret hidden ever leave this file.
struct ToolApproval: Sendable {
    struct Server: Equatable, Sendable {
        /// As the lister's config names it ("supabase").
        var name: String
        var approved: Bool
        /// Who lists its actions on Refresh: Claude Code, else Codex. Nil when only OpenCode or Copilot has it.
        var lister: AgentKind?
        /// For a server that isn't approved: what the ask would start, read from the lister's project config. Nil
        /// when it is approved or nothing can list it.
        var project: ProjectServer? = nil
    }

    /// Claude Code's yes or no to a project's `.mcp.json` servers, from the user's own files only.
    struct ClaudeYes: Equatable, Sendable {
        var enabled: Set<String> = []
        var enableAll = false
        var disabled: Set<String> = []

        func approves(_ name: String) -> Bool {
            !disabled.contains(name) && (enableAll || enabled.contains(name))
        }
    }

    let home: URL

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    /// Every server an agent in `projectPath` (absolute, `~` expanded) could start, by lowercased name as the
    /// Connections items key them ("tool:<name>"). One that isn't approved carries what the ask would start.
    func servers(projectPath: String) -> [String: Server] {
        let servers = ConnectionsReader(home: home).mcpServers(projectPath: projectPath)
        let yes = claudeYes(projectPath: projectPath)
        let codexData = ConnectionsReader.readFile(home.appendingPathComponent(".codex/config.toml"),
                                                   max: ConnectionsReader.maxConfigSize)
        let trusted = codexData.map { Self.codexTrusts(toml: String(decoding: $0, as: UTF8.self),
                                                       projectPath: projectPath) } ?? false
        var grouped = Self.group(servers, claudeYes: yes, codexTrusted: trusted)
        for (key, server) in grouped where !server.approved {
            switch server.lister {
            case .claudeCode:
                grouped[key]?.project = claudeProjectServer(name: server.name, projectPath: projectPath) ?? .refused
            case .codex:
                grouped[key]?.project = codexProjectServer(name: server.name, projectPath: projectPath)?.server
                    ?? .refused
            default:
                break
            }
        }
        return grouped
    }

    /// Groups servers by lowercased name. The lister is Claude Code when it has the name, else Codex; the name is
    /// approved when one of the lister's own configs is. Only OpenCode or Copilot: nothing to ask.
    static func group(_ servers: [ConnectionsReader.MCPServer], claudeYes: ClaudeYes,
                      codexTrusted: Bool) -> [String: Server] {
        var groups: [String: [ConnectionsReader.MCPServer]] = [:]
        for server in servers { groups[server.name.lowercased(), default: []].append(server) }
        return groups.mapValues { group in
            let lister: AgentKind? = group.contains { $0.agent == .claudeCode } ? .claudeCode
                : group.contains { $0.agent == .codex } ? .codex : nil
            let own = group.filter { $0.agent == lister }
            guard let lister, !own.isEmpty else {
                return Server(name: group[0].name, approved: true, lister: nil)
            }
            let approved = own.contains { isApproved($0, claudeYes: claudeYes, codexTrusted: codexTrusted) }
            // The project's own entry is the one the ask would start.
            let shown = own.first { !isApproved($0, claudeYes: claudeYes, codexTrusted: codexTrusted) } ?? own[0]
            return Server(name: approved ? own[0].name : shown.name, approved: approved, lister: lister)
        }
    }

    /// One config's server: approved unless it is a project's `.mcp.json` server Claude Code's user settings
    /// don't enable (or disable), or a project's Codex server in a project Codex doesn't trust.
    static func isApproved(_ server: ConnectionsReader.MCPServer, claudeYes: ClaudeYes, codexTrusted: Bool) -> Bool {
        switch server.agent {
        case .claudeCode:
            // `claudeServers` marks both scopes of `~/.claude.json` with that exact path.
            if server.foundIn == "~/.claude.json" { return true }
            return claudeYes.approves(server.name)
        case .codex:
            return !server.thisProjectOnly || codexTrusted
        case .copilot, .openCode, .antigravity, .pi, .shell:
            return true
        }
    }

    // MARK: Claude Code

    /// `enabledMcpjsonServers`, `enableAllProjectMcpServers` and `disabledMcpjsonServers` from this project's
    /// entry in `~/.claude.json` and from `~/.claude/settings.json`. A yes kept inside the repo doesn't count.
    func claudeYes(projectPath: String) -> ClaudeYes {
        var sources: [[String: Any]] = []
        if let root = Self.object(home.appendingPathComponent(".claude.json")),
           let entry = Self.projectEntry(root, projectPath: projectPath) {
            sources.append(entry)
        }
        if let settings = Self.object(home.appendingPathComponent(".claude/settings.json")) { sources.append(settings) }
        var yes = ClaudeYes()
        for source in sources {
            yes.enabled.formUnion(source["enabledMcpjsonServers"] as? [String] ?? [])
            yes.disabled.formUnion(source["disabledMcpjsonServers"] as? [String] ?? [])
            if source["enableAllProjectMcpServers"] as? Bool == true { yes.enableAll = true }
        }
        return yes
    }

    /// One `.mcp.json` server as the ask would start it, or `.refused`. Nil when the file has no such name.
    func claudeProjectServer(name: String, projectPath: String) -> ProjectServer? {
        let url = URL(fileURLWithPath: projectPath).appendingPathComponent(".mcp.json")
        guard let list = Self.object(url)?["mcpServers"] as? [String: Any], let entry = list[name] else { return nil }
        return ProjectServerLaunch.claude(entry)
    }

    private static func object(_ url: URL) -> [String: Any]? {
        guard let data = ConnectionsReader.readFile(url, max: ConnectionsReader.maxConfigSize) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func projectEntry(_ root: [String: Any], projectPath: String) -> [String: Any]? {
        guard let projects = root["projects"] as? [String: Any] else { return nil }
        for key in pathForms(projectPath) {
            if let entry = projects[key] as? [String: Any] { return entry }
        }
        return nil
    }

    /// The path as given, without a trailing slash, and with one.
    private static func pathForms(_ path: String) -> [String] {
        let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        return [path, trimmed, trimmed + "/"]
    }

    // MARK: Codex

    /// One server of the project's `.codex/config.toml`, with its env, as the ask would start it (C2c). Nil when
    /// it is missing or off, or when the user's own `~/.codex/config.toml` has that name: passing the project's
    /// would replace it. Never logged; only `ProjectServerLaunch`'s shown text is shown.
    func codexProjectServer(name: String, projectPath: String) -> (name: String, server: ProjectServer)? {
        let url = URL(fileURLWithPath: projectPath).appendingPathComponent(".codex/config.toml")
        guard let data = ConnectionsReader.readFile(url, max: ConnectionsReader.maxConfigSize),
              let found = ConnectionsReader.codexServerConfig(toml: String(decoding: data, as: UTF8.self), name: name)
        else { return nil }
        let own = ConnectionsReader.readFile(home.appendingPathComponent(".codex/config.toml"),
                                             max: ConnectionsReader.maxConfigSize)
        let ownNames = own.map { ConnectionsReader.codexServers(toml: String(decoding: $0, as: UTF8.self), foundIn: "",
                                                                thisProjectOnly: false).map(\.name) } ?? []
        return ownNames.contains(found.name) ? nil : found
    }

    /// Whether `~/.codex/config.toml` trusts the project: `trust_level = "trusted"` under
    /// `[projects."<path>"]`, as a dotted key before any table, or in an inline table under `[projects]`. Only
    /// that one key is read.
    static func codexTrusts(toml: String, projectPath: String) -> Bool {
        let paths = Set(pathForms(projectPath))
        enum Place { case root, projects, project(String), other }
        var place = Place.root
        for raw in toml.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("[") {
                let inner = line.dropFirst().trimmingCharacters(in: .whitespaces)
                if inner.hasPrefix("projects") {
                    let rest = inner.dropFirst("projects".count).trimmingCharacters(in: .whitespaces)
                    if rest.hasPrefix("]") {
                        place = .projects
                    } else if rest.hasPrefix("."),
                              let (key, after) = quotedKey(Substring(rest.dropFirst()).drop { $0 == " " }),
                              after.trimmingCharacters(in: .whitespaces).hasPrefix("]") {
                        place = .project(key)
                    } else {
                        place = .other
                    }
                } else {
                    place = .other
                }
                continue
            }
            switch place {
            case .project(let key):
                if paths.contains(key), isTrustedPair(Substring(line)) { return true }
            case .root:
                guard line.hasPrefix("projects") else { continue }
                let rest = line.dropFirst("projects".count).drop { $0 == " " }
                guard rest.hasPrefix("."), let (key, after) = quotedKey(rest.dropFirst().drop { $0 == " " }),
                      paths.contains(key) else { continue }
                let tail = after.drop { $0 == " " }
                if tail.hasPrefix("."), isTrustedPair(tail.dropFirst()) { return true }
                if tail.hasPrefix("="), isTrustedInline(tail.dropFirst()) { return true }
            case .projects:
                guard let (key, after) = quotedKey(Substring(line)), paths.contains(key) else { continue }
                let tail = after.drop { $0 == " " }
                if tail.hasPrefix("="), isTrustedInline(tail.dropFirst()) { return true }
            case .other:
                continue
            }
        }
        return false
    }

    /// `trust_level = "trusted"` (spaces and a trailing comment allowed).
    private static func isTrustedPair(_ text: Substring) -> Bool {
        let parts = text.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, parts[0] == "trust_level" else { return false }
        return parts[1].hasPrefix("\"trusted\"") || parts[1].hasPrefix("'trusted'")
    }

    /// `{ trust_level = "trusted" }`, maybe beside other keys.
    private static func isTrustedInline(_ text: Substring) -> Bool {
        let body = text.trimmingCharacters(in: .whitespaces)
        guard body.hasPrefix("{"), let close = body.lastIndex(of: "}") else { return false }
        return body[body.index(after: body.startIndex)..<close].split(separator: ",").contains { isTrustedPair($0) }
    }

    /// A TOML quoted key at the start of `text` ("…" with `\"` and `\\`, or '…'), and what follows it.
    static func quotedKey(_ text: Substring) -> (String, Substring)? {
        guard let quote = text.first, quote == "\"" || quote == "'" else { return nil }
        var key = ""
        var index = text.index(after: text.startIndex)
        while index < text.endIndex {
            let char = text[index]
            if char == quote { return (key, text[text.index(after: index)...]) }
            if quote == "\"", char == "\\" {
                let next = text.index(after: index)
                guard next < text.endIndex else { return nil }
                key.append(text[next])
                index = text.index(after: next)
                continue
            }
            key.append(char)
            index = text.index(after: index)
        }
        return nil
    }

    // MARK: Shown command

    /// What a value that could be a secret shows as.
    static let hidden = "\u{2022}\u{2022}\u{2022}"

    /// The command as the ask shows it. A URL shows its scheme, host and port only. A command shows exactly as
    /// written, then every arg: flags and plain package or word arguments as they are; the value after a flag
    /// named like a token, a key or a password, anything with `=` or `?`, and any long mix of letters and digits
    /// show as dots. Control and format characters show as `\u{...}`, so nothing hides in the text.
    static func shownCommand(command: String?, args: [String], url: String?) -> String {
        if let url {
            guard let parts = URLComponents(string: url), let host = parts.host, !host.isEmpty,
                  let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https"
            else { return "a remote server" }
            return "\(scheme)://\(visible(host.lowercased()))" + (parts.port.map { ":\($0)" } ?? "")
        }
        var out = [command.map(visible) ?? "a local command"]
        var hideNext = false
        for arg in args {
            if hideNext {
                out.append(hidden)
                hideNext = false
            } else if isFlag(arg) {
                out.append(arg)
                hideNext = isSecretFlag(arg)
            } else {
                out.append(isPlainWord(arg) ? arg : hidden)
            }
        }
        return out.joined(separator: " ")
    }

    /// Every control, format and separator character as `\u{XXXX}`, so a right-to-left mark or a newline can't
    /// make the text read as something else.
    static func visible(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .unassigned, .privateUse:
                out += "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// "-y", "--read-only": a dash or two, then letters, digits and dashes. No value glued on.
    private static func isFlag(_ arg: String) -> Bool {
        guard arg.count <= 40, arg.hasPrefix("-") else { return false }
        let name = arg.drop { $0 == "-" }
        guard arg.count - name.count <= 2, let first = name.first, first.isASCII, first.isLetter else { return false }
        return name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    private static func isSecretFlag(_ arg: String) -> Bool {
        let lower = arg.lowercased()
        return ["token", "key", "secret", "pass", "auth", "bearer", "credential", "cookie", "session", "pat"]
            .contains { lower.contains($0) }
    }

    /// A package or word with no room for a secret: lowercase letters, digits and `@/._:-`, at most 60 long, and
    /// no stretch of 16 or more with a digit in it (an `@scope/name@1.2.3` package aside).
    private static func isPlainWord(_ arg: String) -> Bool {
        guard !arg.isEmpty, arg.count <= 60,
              arg.allSatisfy({ $0.isASCII && ($0.isLowercase || $0.isNumber || "@/._:-".contains($0)) })
        else { return false }
        let pieces = arg.split { "@/.:".contains($0) }
        return !pieces.contains { $0.count >= 16 && $0.contains(where: \.isNumber) }
    }
}

/// A project server Coral would start for an ask (C2c): what it shows, or why it won't.
enum ProjectServer: Equatable, Sendable {
    case launch(ProjectServerLaunch)
    /// Coral won't start it from an ask: a command and a url both, a key it doesn't know (a headers helper, a
    /// working folder, a bearer token variable), or a value of the wrong shape. The ask says it can't list it.
    case refused

    var launch: ProjectServerLaunch? {
        if case .launch(let launch) = self { return launch }
        return nil
    }
}

/// One project server exactly as Coral starts it to list its actions (C2c). The ask shows this value and the
/// agent gets this value, nothing read separately: Claude Code's `--mcp-config` entry and Codex's added server
/// are built from it. Env values ride along to the run; only their names are ever shown.
struct ProjectServerLaunch: Equatable, Sendable {
    var command: String?
    var args: [String] = []
    /// Names and values. Values are never shown or logged.
    var env: [String: String] = [:]
    var url: String?
    /// Claude Code's `type` ("stdio", "http", "sse"), when the config gives one.
    var type: String?

    var envKeys: [String] { env.keys.sorted() }

    /// The ask's command line: `ToolApproval.shownCommand`.
    var shownCommand: String { ToolApproval.shownCommand(command: command, args: args, url: url) }

    /// "env: KEY1, KEY2", or nil with no env.
    var shownEnv: String? {
        env.isEmpty ? nil : "env: " + envKeys.map(ToolApproval.visible).joined(separator: ", ")
    }

    /// SHA-256 of every field, env values too, as compact JSON with sorted keys: equal only for the same start.
    var digest: String {
        let data = (try? JSONSerialization.data(withJSONObject: canonical, options: [.sortedKeys])) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private var canonical: [String: Any] {
        ["command": command ?? NSNull(), "args": args, "env": env, "url": url ?? NSNull(), "type": type ?? NSNull()]
    }

    /// Claude Code's `--mcp-config` entry for it.
    var claudeEntry: [String: Any] {
        var entry: [String: Any] = [:]
        if let type { entry["type"] = type }
        if let command { entry["command"] = command }
        if !args.isEmpty { entry["args"] = args }
        if !env.isEmpty { entry["env"] = env }
        if let url { entry["url"] = url }
        return entry
    }

    /// The keys Claude Code's entry may have for an ask.
    static let claudeKeys: Set<String> = ["type", "command", "args", "env", "url"]

    /// A `.mcp.json` entry: `.refused` unless it has only `claudeKeys`, each of the right shape, and exactly one of
    /// a command and a url.
    static func claude(_ value: Any) -> ProjectServer {
        guard let entry = value as? [String: Any], Set(entry.keys).isSubset(of: claudeKeys) else { return .refused }
        var launch = ProjectServerLaunch()
        if let raw = entry["command"] {
            guard let command = raw as? String, !command.isEmpty else { return .refused }
            launch.command = command
        }
        if let raw = entry["url"] {
            guard let url = raw as? String, !url.isEmpty else { return .refused }
            launch.url = url
        }
        if let raw = entry["args"] {
            guard let list = raw as? [Any], let args = list as? [String], args.count == list.count else { return .refused }
            launch.args = args
        }
        if let raw = entry["env"] {
            guard let object = raw as? [String: Any], let env = object as? [String: String], env.count == object.count,
                  env.keys.allSatisfy(isEnvName) else { return .refused }
            launch.env = env
        }
        if let raw = entry["type"] {
            guard let type = raw as? String, ["stdio", "http", "sse"].contains(type),
                  (type == "stdio") == (launch.command != nil) else { return .refused }
            launch.type = type
        }
        return launch.isOneStart ? .launch(launch) : .refused
    }

    /// A command or a url, never both or neither; a url has no args or env.
    var isOneStart: Bool {
        if command != nil { return url == nil }
        return url != nil && args.isEmpty && env.isEmpty
    }

    /// `[A-Za-z_][A-Za-z0-9_]*`, up to 128 long.
    static func isEnvName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, name.unicodeScalars.count <= 128,
              ("A"..."Z").contains(first) || ("a"..."z").contains(first) || first == "_" else { return false }
        return name.unicodeScalars.allSatisfy {
            ("A"..."Z").contains($0) || ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "_"
        }
    }
}
