import Foundation

/// One switch on the permissions page (I2, Figma C2): a whole tool (MCP server), one action of a tool, a
/// login CLI, or a secret the user's shell exports.
enum PermissionTarget: Hashable, Codable, Sendable {
    case tool(String)
    case action(server: String, name: String)
    case cli(String)
    /// An environment variable, by its name as the dotfile writes it ("GEMINI_API_KEY").
    case secret(String)
}

/// Whose switches: one running agent's, or the project's default for the agents Coral starts later.
enum PermissionColumn: Hashable, Codable, Sendable {
    case agent(String)
    case newAgents
}

/// How well an agent keeps to a switch. `strong`: the agent itself refuses the call. `partial`: Coral matches
/// the command's text, so a CLI started some other way gets through, and a hidden secret is gone from the
/// agent's start but its own shell can read the dotfile again. `none`: Coral can't stop it (a shell reads its
/// dotfiles itself).
enum PermissionStrength: Sendable {
    case strong, partial, none

    var title: String {
        switch self {
        case .strong: "Strong"
        case .partial: "Partial"
        case .none: "None"
        }
    }

    static func of(_ target: PermissionTarget, kind: AgentKind) -> PermissionStrength {
        if kind == .shell { return .none }
        switch target {
        case .tool, .action: return .strong
        case .cli, .secret: return .partial
        }
    }
}

/// What is switched off for one agent, or for a project's new agents. Everything not listed is on.
struct PermissionRules: Codable, Equatable, Sendable {
    /// Whole tools that are off, by the server name the agent's config gives it.
    var offTools: Set<String>
    /// Unchecked actions, by server. Kept while the whole tool is off, so turning it back on restores them.
    var offActions: [String: Set<String>]
    /// Login CLIs that are off, by command name ("gh").
    var offCLIs: Set<String>
    /// Shell secrets hidden from the agent, by variable name as written ("GEMINI_API_KEY").
    var offSecrets: Set<String>
    /// Everything is off: every tool call is refused (F.8, a company's rules Coral can't read). Never set by a
    /// switch.
    var blocksEverything: Bool

    init(offTools: Set<String> = [], offActions: [String: Set<String>] = [:], offCLIs: Set<String> = [],
         offSecrets: Set<String> = [], blocksEverything: Bool = false) {
        self.offTools = offTools
        self.offActions = offActions
        self.offCLIs = offCLIs
        self.offSecrets = offSecrets
        self.blocksEverything = blocksEverything
    }

    func isToolOn(_ server: String) -> Bool { !blocksEverything && !offTools.contains(server) }

    /// Whether no switch turns this server off, whatever the case of either name ("Supabase", "supabase").
    func isToolOnIgnoringCase(_ server: String) -> Bool {
        let lower = server.lowercased()
        return !blocksEverything && !offTools.contains { $0.lowercased() == lower }
    }

    /// The checkbox's own state, whatever the tool's switch says.
    func isActionChecked(server: String, action: String) -> Bool {
        !(offActions[server]?.contains(action) ?? false)
    }

    /// Whether the agent may call the action: the tool is on and the action is checked.
    func isActionAllowed(server: String, action: String) -> Bool {
        isToolOn(server) && isActionChecked(server: server, action: action)
    }

    func isCLIOn(_ name: String) -> Bool { !blocksEverything && !offCLIs.contains(name) }

    func isSecretOn(_ name: String) -> Bool { !blocksEverything && !offSecrets.contains(name) }

    mutating func setTool(_ server: String, on: Bool) {
        if on { offTools.remove(server) } else { offTools.insert(server) }
    }

    mutating func setAction(server: String, action: String, on: Bool) {
        var actions = offActions[server] ?? []
        if on { actions.remove(action) } else { actions.insert(action) }
        offActions[server] = actions.isEmpty ? nil : actions
    }

    mutating func setCLI(_ name: String, on: Bool) {
        if on { offCLIs.remove(name) } else { offCLIs.insert(name) }
    }

    mutating func setSecret(_ name: String, on: Bool) {
        if on { offSecrets.remove(name) } else { offSecrets.insert(name) }
    }

    /// Sets any switch.
    mutating func set(_ target: PermissionTarget, on: Bool) {
        switch target {
        case .tool(let server): setTool(server, on: on)
        case .action(let server, let name): setAction(server: server, action: name, on: on)
        case .cli(let name): setCLI(name, on: on)
        case .secret(let name): setSecret(name, on: on)
        }
    }

    /// Whether the agent may use it: a tool that is on, an action that is allowed, a CLI or a secret that is on.
    func allows(_ target: PermissionTarget) -> Bool {
        switch target {
        case .tool(let server): isToolOn(server)
        case .action(let server, let name): isActionAllowed(server: server, action: name)
        case .cli(let name): isCLIOn(name)
        case .secret(let name): isSecretOn(name)
        }
    }

    /// Nothing is off.
    var isEmpty: Bool {
        !blocksEverything && offTools.isEmpty && offCLIs.isEmpty && offSecrets.isEmpty
            && offActions.values.allSatisfy(\.isEmpty)
    }

    /// Unchecked actions whose tool is on, sorted by server then action.
    var offActionsOfToolsOn: [(server: String, action: String)] {
        offActions.keys.sorted().filter { isToolOn($0) }.flatMap { server in
            (offActions[server] ?? []).sorted().map { (server: server, action: $0) }
        }
    }

    // Sets go to the file as sorted lists, so the same rules always write the same bytes. `blocksEverything` is
    // written only when set, so files from before F.8 read and write the same.
    private enum CodingKeys: String, CodingKey { case offTools, offActions, offCLIs, offSecrets, blocksEverything }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        offTools = try container.decodeIfPresent(Set<String>.self, forKey: .offTools) ?? []
        offActions = (try container.decodeIfPresent([String: Set<String>].self, forKey: .offActions) ?? [:])
            .filter { !$0.value.isEmpty }
        offCLIs = try container.decodeIfPresent(Set<String>.self, forKey: .offCLIs) ?? []
        offSecrets = try container.decodeIfPresent(Set<String>.self, forKey: .offSecrets) ?? []
        blocksEverything = try container.decodeIfPresent(Bool.self, forKey: .blocksEverything) ?? false
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(offTools.sorted(), forKey: .offTools)
        try container.encode(offActions.filter { !$0.value.isEmpty }.mapValues { $0.sorted() }, forKey: .offActions)
        try container.encode(offCLIs.sorted(), forKey: .offCLIs)
        try container.encode(offSecrets.sorted(), forKey: .offSecrets)
        if blocksEverything { try container.encode(true, forKey: .blocksEverything) }
    }
}

/// The names each agent gives MCP tools, and which switches Coral can pass on at all.
enum GuardNames {
    /// Every UTF-16 unit outside `[A-Za-z0-9_-]` becomes "_", as the agents do it ("claude.ai Figma" to
    /// "claude_ai_Figma").
    static func normalized(_ name: String) -> String {
        var out = ""
        out.reserveCapacity(name.utf16.count)
        for unit in name.utf16 {
            if let scalar = Unicode.Scalar(unit), isNameCharacter(scalar) {
                out.unicodeScalars.append(scalar)
            } else {
                out.append("_")
            }
        }
        return out
    }

    /// The names an agent's config gives the server a switch names: every one of `servers` that matches it
    /// ignoring case, sorted ("supabase" for a "Supabase" switch), else the switch's own name.
    static func spellings(_ server: String, in servers: Set<String>) -> [String] {
        let lower = server.lowercased()
        let found = servers.filter { $0.lowercased() == lower }.sorted()
        return found.isEmpty ? [server] : found
    }

    /// Whether a switch can become a rule and a flag. A CLI is a plain lowercase command name. A secret is a
    /// shell variable name. A tool or an action needs a name that is still something once normalized.
    static func isSwitchable(_ target: PermissionTarget) -> Bool {
        switch target {
        case .cli(let name): isCLIName(name)
        case .tool(let server): isToolName(server)
        case .action(let server, let name): isToolName(server) && isToolName(name)
        case .secret(let name): isVariableName(name)
        }
    }

    /// The tool name `kind` gives an action: "mcp__s__a" (Claude Code, Codex), "s_a" (OpenCode), "s-a"
    /// (Copilot). Nil for a shell.
    static func toolName(kind: AgentKind, server: String, action: String) -> String? {
        let action = kind == .pi ? piName(action) : normalized(action)
        return toolPrefix(kind: kind, server: server).map { $0 + action }
    }

    /// pi's MCP names (pi-mcp `createMcpToolName`): "-" becomes "_" too, so "dev-radius" is "dev_radius". pi's guard
    /// compares the same way, and also matches a name pi cut at 64.
    static func piName(_ name: String) -> String {
        normalized(name).replacingOccurrences(of: "-", with: "_")
    }

    /// What every tool name of a server starts with for `kind`. Nil for a shell.
    static func toolPrefix(kind: AgentKind, server: String) -> String? {
        let server = normalized(server)
        switch kind {
        case .claudeCode, .codex: return "mcp__\(server)__"
        case .openCode: return "\(server)_"
        case .copilot: return "\(server)-"
        case .antigravity: return "mcp_\(server)_"
        case .pi: return "mcp__\(piName(server))__"
        case .shell: return nil
        }
    }

    static func isCLIName(_ name: String) -> Bool {
        let scalars = Array(name.unicodeScalars)
        guard let first = scalars.first, scalars.count <= 64, isLowerOrDigit(first) else { return false }
        return scalars.dropFirst().allSatisfy { isLowerOrDigit($0) || $0 == "_" || $0 == "-" }
    }

    /// `[A-Za-z_][A-Za-z0-9_]*`, at most 128.
    static func isVariableName(_ name: String) -> Bool {
        let scalars = Array(name.unicodeScalars)
        guard let first = scalars.first, scalars.count <= 128, isLetter(first) || first == "_" else { return false }
        return scalars.dropFirst().allSatisfy { isLetter($0) || ("0"..."9").contains($0) || $0 == "_" }
    }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
    }

    private static func isToolName(_ name: String) -> Bool {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 128 else { return false }
        let normalized = normalized(name)
        return !normalized.isEmpty && normalized.contains { $0 != "_" }
    }

    private static func isLowerOrDigit(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar)
    }

    private static func isNameCharacter(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar)
            || scalar == "_" || scalar == "-"
    }
}
