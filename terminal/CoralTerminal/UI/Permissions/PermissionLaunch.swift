import Foundation

/// What Coral adds to an agent's start so its switches hold (I2). Two layers: the agent's own settings hide
/// what is off from the start, and the guard refuses calls the moment a switch changes mid-session. Only
/// flags and environment for that one process; no config file of the agent or the project is touched.
struct PermissionLaunch: Equatable, Sendable {
    /// Inserted by the launcher right after the agent's executable.
    var arguments: [String]
    var environment: [String: String]
    /// False when the guard couldn't be attached: then changes apply from the agent's next start.
    var liveGuard: Bool
    /// Shell secrets to take out of the agent's environment at start, sorted. The user's login shell already
    /// exported them, so the launcher runs the agent through `command(_:unsetting:)`. Empty for a shell.
    var unsetVariables: [String] = []
    /// SW: this Claude start has a settings file of its own with the mods' working words (`AgentGuard.writeAgentSettings`).
    var ownWords = false

    /// The environment variable that tells the guard whose rules to read.
    static let agentVariable = "CORAL_GUARD_AGENT"

    /// The start for one agent with the guard attached. `servers`: the tools configured for this agent kind;
    /// only those get Codex or Copilot server flags. `codexTrust`: the trust entry for Codex's guard hook;
    /// without it Codex starts with no guard (it would ask the user to review the hook).
    static func make(kind: AgentKind, agentID: String, rules: PermissionRules, guard: AgentGuard,
                     servers: Set<String>, codexTrust: CodexHookTrust.Entry?) -> PermissionLaunch {
        guard AgentGuard.isValidAgentID(agentID) else {
            return withoutGuard(kind: kind, rules: rules, servers: servers)
        }
        var launch = withoutGuard(kind: kind, rules: rules, servers: servers)
        switch kind {
        case .claudeCode:
            launch.arguments.insert(contentsOf: ["--settings", `guard`.claudeSettingsURL.path], at: 0)
            launch.liveGuard = true
        case .codex:
            guard let codexTrust else { break }
            // A table, not a dotted key: Codex splits a `-c` key at every ".", even inside quotes, and the
            // trust key holds "config.toml". Codex merges the table into the user's own hooks.state (live, I2).
            let key = GuardQuote.tomlKey(codexTrust.key)
            let trust = "hooks.state={\(key)={trusted_hash=\(GuardQuote.toml(codexTrust.hash))}}"
            launch.arguments.insert(contentsOf: ["-c", CodexHookTrust.hookOverride(guard: `guard`), "-c", trust], at: 0)
            launch.liveGuard = true
        case .copilot:
            launch.arguments.insert(contentsOf: ["--plugin-dir", `guard`.copilotFolder.path], at: 0)
            launch.liveGuard = true
        case .openCode:
            launch.environment["OPENCODE_CONFIG_CONTENT"] = openCodeConfig(rules: rules, plugin: `guard`.openCodeFolder,
                                                                           servers: servers)
            launch.liveGuard = true
        case .pi:
            launch.arguments.insert(contentsOf: ["-e", `guard`.piGuardURL.path], at: 0)
            launch.liveGuard = true
        // agy takes no hook for one start (terminal/docs/antigravity.md): no guard; its secrets still go.
        case .antigravity, .shell:
            return launch
        }
        launch.environment[agentVariable] = agentID
        return launch
    }

    /// Only the agent's own settings, no guard: what is off stays hidden, but a change applies from the next
    /// start. For when the guard folder or the rules file couldn't be written, and for the sample. Each switch
    /// takes the spelling `servers` gives its server (`GuardNames.spellings`), so a "Supabase" switch flags the
    /// agent's own "supabase".
    static func withoutGuard(kind: AgentKind, rules: PermissionRules, servers: Set<String>) -> PermissionLaunch {
        let spell = { (server: String) in GuardNames.spellings(server, in: servers) }
        let tools = rules.offTools.filter { GuardNames.isSwitchable(.tool($0)) }.sorted().flatMap(spell)
        let actions = rules.offActionsOfToolsOn.filter {
            GuardNames.isSwitchable(.action(server: $0.server, name: $0.action))
        }.flatMap { off in spell(off.server).map { (server: $0, action: off.action) } }
        let clis = rules.offCLIs.filter { GuardNames.isSwitchable(.cli($0)) }.sorted()
        let secrets = kind == .shell ? [] : rules.offSecrets.filter { GuardNames.isSwitchable(.secret($0)) }.sorted()
        var arguments: [String] = []
        var environment: [String: String] = [:]

        switch kind {
        case .claudeCode:
            let n = GuardNames.normalized
            let off = tools.map { "mcp__\(n($0))" } + actions.map { "mcp__\(n($0.server))__\(n($0.action))" }
                + clis.map { "Bash(\($0):*)" }
            // One `=` argument: the flag takes a list, so a separate value would also swallow what follows it.
            if !off.isEmpty { arguments.append("--disallowedTools=" + off.joined(separator: ",")) }
        case .codex:
            for server in tools where servers.contains(server) && codexFlags(server) {
                arguments += ["-c", "mcp_servers.\(server).enabled=false"]
            }
            let byServer = Dictionary(grouping: actions) { $0.server }
            for server in byServer.keys.sorted() where servers.contains(server) && codexFlags(server) {
                let names = (byServer[server] ?? []).map { $0.action }.sorted().map(GuardQuote.toml)
                arguments += ["-c", "mcp_servers.\(server).disabled_tools=[\(names.joined(separator: ","))]"]
            }
        case .copilot:
            let n = GuardNames.normalized
            for server in tools where servers.contains(server) {
                arguments.append("--disable-mcp-server=\(server)")
            }
            for (server, action) in actions where servers.contains(server) {
                arguments.append("--excluded-tools=\(n(server))-\(n(action))")
            }
            for cli in clis { arguments.append("--deny-tool=shell(\(cli):*)") }
        case .openCode:
            arguments.append("--standalone")
            environment["OPENCODE_CONFIG_CONTENT"] = openCodeConfig(rules: rules, plugin: nil, servers: servers)
        case .antigravity, .pi, .shell:
            break
        }
        return PermissionLaunch(arguments: arguments, environment: environment, liveGuard: false,
                                unsetVariables: secrets)
    }

    /// The agent's full command line with `names` taken out of its environment:
    /// `/usr/bin/env -u NAME [-u NAME2 ...] <argv>`. `argv` unchanged when there are none. A name that isn't a
    /// shell variable name is dropped. The launcher (T2.4) must run this result, not `argv`: else the hidden
    /// secrets stay in the agent's environment.
    static func command(_ argv: [String], unsetting names: [String]) -> [String] {
        let names = names.filter { GuardNames.isSwitchable(.secret($0)) }
        guard !names.isEmpty else { return argv }
        let unset = ["/usr/bin/env"] + names.flatMap { ["-u", $0] }
        // env reads a first word with `=` as a variable to set, not as the program: a shell runs it instead.
        guard argv.first?.contains("=") == true else { return unset + argv }
        return unset + ["/bin/sh", "-c", "exec \"$@\"", "sh"] + argv
    }

    /// Whether this server of the agent's gets a start flag that hides it: Codex and Copilot flag only servers
    /// they have, Codex only a bare TOML key; Claude Code and OpenCode match by name, so any. Matched ignoring
    /// case, as the switches are named.
    static func flagsServer(_ server: String, kind: AgentKind, servers: Set<String>) -> Bool {
        switch kind {
        case .claudeCode, .openCode: return true
        case .antigravity, .pi, .shell: return false
        case .codex, .copilot:
            return GuardNames.spellings(server, in: servers).contains {
                servers.contains($0) && (kind == .copilot || codexFlags($0))
            }
        }
    }

    /// Whether Codex can get a start flag for this server: only a bare TOML key. Codex splits a `-c` key at
    /// every ".", even inside quotes, and a table value would replace the server's own entry. Other names rely
    /// on the guard alone, so they don't wait for a next start either.
    static func codexFlags(_ server: String) -> Bool {
        GuardQuote.tomlKey(server) == server
    }

    /// OpenCode's inline config: the guard plugin (when given), then `extraPlugins` (Coral's hooks, T3.5), and the
    /// `permission` map that hides what is off, by the names `servers` spells. Compact JSON with sorted keys.
    static func openCodeConfig(rules: PermissionRules, plugin: URL?, extraPlugins: [URL] = [],
                               mcp: [String: Any] = [:], servers: Set<String> = []) -> String {
        let n = GuardNames.normalized
        var permission: [String: Any] = [:]
        for server in rules.offTools where GuardNames.isSwitchable(.tool(server)) {
            for name in GuardNames.spellings(server, in: servers) { permission["\(n(name))_*"] = "deny" }
        }
        for (server, action) in rules.offActionsOfToolsOn
        where GuardNames.isSwitchable(.action(server: server, name: action)) {
            for name in GuardNames.spellings(server, in: servers) { permission["\(n(name))_\(n(action))"] = "deny" }
        }
        let clis = rules.offCLIs.filter { GuardNames.isSwitchable(.cli($0)) }
        if !clis.isEmpty {
            permission["bash"] = Dictionary(uniqueKeysWithValues: clis.map { ("\($0) *", "deny") })
        }
        var config: [String: Any] = [:]
        let plugins = ([plugin].compactMap { $0 } + extraPlugins)
            .map { URL(fileURLWithPath: $0.path, isDirectory: true).absoluteString }
        if !plugins.isEmpty { config["plugin"] = plugins }
        if !mcp.isEmpty { config["mcp"] = mcp }
        if !permission.isEmpty { config["permission"] = permission }
        guard let data = try? JSONSerialization.data(withJSONObject: config,
                                                     options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return "{}"
        }
        return String(decoding: data, as: UTF8.self)
    }
}

extension PermissionLaunch {
    /// The value after `--settings`, if any.
    var settingsPath: String? {
        guard let at = arguments.firstIndex(of: "--settings"), at + 1 < arguments.count else { return nil }
        return arguments[at + 1]
    }

    /// T3.5: the same start with Coral's hooks (`AgentHooks`): its files take the guard's place (they hold the
    /// guard's hook too), or join a start that had none. Nil: unchanged.
    func adding(_ hooks: AgentHooks.Launch?, kind: AgentKind) -> PermissionLaunch {
        guard let hooks else { return self }
        let files = hooks.hooks
        var launch = self
        switch kind {
        case .claudeCode:
            let settingsURL = hooks.includeCoralHook ? files.claudeSettingsURL : files.claudeIslandSettingsURL
            launch.arguments = Self.setting("--settings", to: settingsURL.path, in: arguments)
            // AS1: Coral's agent tools (and Memory MCP when on), beside the person's own MCP servers. Right before
            // `--settings`: Claude's `--mcp-config` takes every word up to the next flag, so a prompt after it would
            // be read as a config.
            if hooks.toolArguments.count == 2, !launch.arguments.contains(hooks.toolArguments[1]),
               let at = launch.arguments.firstIndex(of: "--settings") {
                launch.arguments.insert(contentsOf: hooks.toolArguments, at: at)
            }
        case .copilot:
            let pluginDir = hooks.includeCoralHook ? files.copilotFolder : files.copilotIslandFolder
            launch.arguments = Self.setting("--plugin-dir", to: pluginDir.path,
                                            replacing: files.guardFiles.copilotFolder.path, in: arguments)
            if hooks.toolArguments.count == 2, !launch.arguments.contains(hooks.toolArguments[1]),
               let at = launch.arguments.firstIndex(of: "--plugin-dir") {
                launch.arguments.insert(contentsOf: hooks.toolArguments, at: at)
            }
        case .codex:
            guard let added = hooks.codexArguments else { return self }
            // The guard's hook and its trust go: Coral's set holds the same hook, trusted with the rest.
            var kept: [String] = []
            var index = 0
            while index < arguments.count {
                if arguments[index] == "-c", index + 1 < arguments.count,
                   arguments[index + 1] == CodexHookTrust.hookOverride(guard: files.guardFiles)
                    || arguments[index + 1].hasPrefix("hooks.state=") {
                    index += 2
                    continue
                }
                kept.append(arguments[index])
                index += 1
            }
            launch.arguments = added + hooks.toolArguments + kept
        case .openCode:
            let given = environment["OPENCODE_CONFIG_CONTENT"].flatMap {
                (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
            } ?? [:]
            var config = given
            let extras = files.openCodeExtraPluginFolders(includeCoralHook: hooks.includeCoralHook)
                .map { URL(fileURLWithPath: $0.path, isDirectory: true).absoluteString }
            var plugins = (given["plugin"] as? [String]) ?? []
            for extra in extras {
                plugins.removeAll { $0 == extra }
                plugins.append(extra)
            }
            if !plugins.isEmpty { config["plugin"] = plugins }
            #if CORAL_MEMORY
            let memoryMCP = files.openCodeMemoryMCPMap
            if !memoryMCP.isEmpty {
                var mcpMap = (given["mcp"] as? [String: Any]) ?? [:]
                for (key, value) in memoryMCP { mcpMap[key] = value }
                config["mcp"] = mcpMap
            }
            #endif
            guard let data = try? JSONSerialization.data(withJSONObject: config,
                                                         options: [.sortedKeys, .withoutEscapingSlashes]) else {
                return self
            }
            launch.environment["OPENCODE_CONFIG_CONTENT"] = String(decoding: data, as: UTF8.self)
        case .pi:
            // The card half joins the guard's extension (pi takes `-e` more than once), plus tools and memory when on.
            var tools: [String] = []
            var idx = 0
            while idx + 1 < hooks.toolArguments.count {
                let flag = hooks.toolArguments[idx]
                let value = hooks.toolArguments[idx + 1]
                if flag == "-e", !arguments.contains(value), !tools.contains(value) {
                    tools += ["-e", value]
                }
                idx += 2
            }
            let card = arguments.contains(files.piExtensionURL.path) ? [] : ["-e", files.piExtensionURL.path]
            guard !(card + tools).isEmpty else { return self }
            launch.arguments = card + tools + arguments
        // agy's hooks are the shared entry in ~/.gemini/config/hooks.json, not a start flag.
        case .antigravity, .shell:
            return self
        }
        // Coral's set holds the guard's hook: with an agent id, the guard holds from now on (Codex too, whose own
        // guard trust may have been missing).
        if environment[Self.agentVariable] != nil { launch.liveGuard = true }
        return launch
    }

    /// `arguments` with `flag`'s value set to `value`: in place where it is there (with `replacing`, only the one
    /// naming that), else in front.
    static func setting(_ flag: String, to value: String, replacing old: String? = nil,
                                in arguments: [String]) -> [String] {
        var arguments = arguments
        if let at = arguments.indices.first(where: {
            arguments[$0] == flag && $0 + 1 < arguments.count && (old == nil || arguments[$0 + 1] == old)
        }) {
            arguments[at + 1] = value
        } else {
            arguments.insert(contentsOf: [flag, value], at: 0)
        }
        return arguments
    }
}
