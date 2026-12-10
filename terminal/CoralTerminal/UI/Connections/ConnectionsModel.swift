import Foundation

/// What the agents can reach outside the terminal (T6.5, Figma C1, C3, C4): logins on this Mac, connected tools
/// (MCP servers) and secrets exported in the shell. Read only: names and what each can do, never a token.
struct ConnectionItem: Identifiable, Hashable, Sendable {
    enum Kind: Int, Sendable, CaseIterable {
        case login, tool, secret

        /// The page's section titles, in this order.
        var sectionTitle: String {
            switch self {
            case .login: "Logins on this Mac"
            case .tool: "Connected tools (MCP)"
            case .secret: "Secrets in your terminal"
            }
        }
    }

    /// The pill after "What it can do". `fullAccount`: a login or token with no limits Coral can see.
    enum Flag: Sendable {
        case production, fullAccount, secret

        var title: String {
            switch self {
            case .production: "Production"
            case .fullAccount: "Full account"
            case .secret: "Secret"
            }
        }
    }

    /// Stable across checks: "login:gh", "tool:supabase", "secret:STRIPE_SECRET_KEY".
    let id: String
    var kind: Kind
    /// "GitHub", "supabase", "STRIPE_SECRET_KEY".
    var name: String
    /// The second line: "gh · signed in as maya-d", "Claude Code and Codex", "set in your terminal settings".
    var source: String
    /// "Read and write code, run workflows". Plain words; says so when Coral can't tell.
    var can: String
    /// The inspector's short value ("code, workflows", "a browser"); a flag shows instead when there is one.
    var short: String
    var flag: Flag?
    /// Which agents can use it. Shells count too for logins and secrets.
    var agents: Set<AgentKind>
    /// Where Coral found it and how it knows, for the row's details: "~/.codex/config.toml",
    /// "gh auth status: scopes repo, workflow".
    var foundIn: [String]
    /// A secret Coral removed from the terminal settings, which can be put back (C2g).
    var removed = false

    /// Every agent Coral runs, shells aside.
    static let everyAgent: Set<AgentKind> = Set(AgentKind.allCases.filter { $0 != .shell })

    /// The single letter on the row's tile.
    var initial: String {
        let letter = name.first { $0.isLetter }.map { String($0).uppercased() } ?? "?"
        return kind == .secret ? "$" : letter
    }

    /// Whether `tab` can use it.
    func reachable(by tab: TabItem) -> Bool { agents.contains(tab.kind) }
}

/// A check of one project's connections.
struct ConnectionsReport: Sendable {
    var items: [ConnectionItem]
    var checkedAt: Date
    /// When the check started reading: what it found is the files as they were then.
    var startedAt: Date
}

/// Where connections come from: the sample for screenshots, `ConnectionsReader` for this Mac.
protocol ConnectionsSource: Sendable {
    /// Every connection an agent started in `projectPath` (absolute, `~` expanded) can use. Never throws: a
    /// file that can't be read or a CLI that doesn't answer is left out.
    func check(projectPath: String) async -> [ConnectionItem]
    /// Whether the first check waits for the user's yes (C4). The sample reads nothing real, so it doesn't.
    var needsConsent: Bool { get }
}

extension ConnectionsSource {
    var needsConsent: Bool { true }
}

// MARK: Words

enum ConnectionWords {
    /// "Who can use it": "Every agent", "Every agent and terminal", or the project's open agents that can, by
    /// kind ("Claude 1, 2 · Codex 4"). With none open, the kinds by name ("Claude Code and Codex"). A removed
    /// secret: no new one.
    static func whoCanUse(_ item: ConnectionItem, tabs: [TabItem]) -> String {
        if item.removed { return "No new agent or terminal" }
        if item.agents.isSuperset(of: ConnectionItem.everyAgent) {
            return item.agents.contains(.shell) ? "Every agent and terminal" : "Every agent"
        }
        let able = tabs.filter { $0.isAgent && item.agents.contains($0.kind) }
        guard !able.isEmpty else { return kindNames(item.agents) }
        // "Claude 1", "Claude 2", "Codex 4" → "Claude 1, 2 · Codex 4", kinds in first-seen order.
        var order: [String] = []
        var numbers: [String: [String]] = [:]
        for tab in able {
            let parts = tab.agentName.split(separator: " ")
            let (head, tail): (String, String?) = parts.count > 1 && Int(parts.last!) != nil
                ? (parts.dropLast().joined(separator: " "), String(parts.last!))
                : (tab.agentName, nil)
            if numbers[head] == nil { order.append(head); numbers[head] = [] }
            if let tail { numbers[head]!.append(tail) }
        }
        return order.map { head in
            let n = numbers[head]!.sorted { Int($0)! < Int($1)! }
            return n.isEmpty ? head : "\(head) \(n.joined(separator: ", "))"
        }.joined(separator: " · ")
    }

    /// "Claude Code", "Claude Code and Codex", "Claude Code, Codex and OpenCode", in `AgentKind` order.
    static func kindNames(_ kinds: Set<AgentKind>) -> String {
        let names = AgentKind.allCases.filter { kinds.contains($0) && $0 != .shell }.map(\.displayName)
        switch names.count {
        case 0: return "No agent"
        case 1: return names[0]
        default: return names.dropLast().joined(separator: ", ") + " and " + names.last!
        }
    }

    /// The banner over the list, or nil when nothing reaches Production or a whole account.
    /// "3 can reach Production" over "Supabase and Vercel logins, and the supabase tool."
    static func banner(_ items: [ConnectionItem]) -> (title: String, line: String)? {
        let production = items.filter { $0.flag == .production }
        let full = items.filter { $0.flag == .fullAccount }
        let risky = production.isEmpty ? full : production
        guard !risky.isEmpty else { return nil }
        let title = production.isEmpty
            ? "\(risky.count) can reach a whole account"
            : "\(risky.count) can reach Production"
        var parts: [String] = []
        for kind in ConnectionItem.Kind.allCases {
            let names = risky.filter { $0.kind == kind }.map(\.name)
            guard !names.isEmpty else { continue }
            let noun: String
            switch kind {
            case .login: noun = names.count == 1 ? "login" : "logins"
            case .tool: noun = names.count == 1 ? "tool" : "tools"
            case .secret: noun = names.count == 1 ? "secret" : "secrets"
            }
            parts.append("\(list(names)) \(noun)")
        }
        let line = parts.count > 1
            ? parts.dropLast().joined(separator: ", ") + ", and the " + parts.last!
            : parts[0]
        return (title, line.prefix(1).uppercased() + line.dropFirst() + ".")
    }

    /// The agents and CLIs that log in with a secret, by its name: "OpenCode" for GEMINI_API_KEY. Empty when
    /// Coral doesn't know.
    static func secretLogins(_ name: String) -> [String] {
        switch name {
        case "GEMINI_API_KEY", "GOOGLE_GENERATIVE_AI_API_KEY": ["OpenCode"]
        case "OPENAI_API_KEY": ["Codex", "OpenCode"]
        case "ANTHROPIC_API_KEY": ["Claude Code", "OpenCode"]
        case "GH_TOKEN", "GITHUB_TOKEN": ["gh", "Copilot"]
        default: []
        }
    }

    /// The remove sheets' first sentence (C2f, T1): "OpenCode logs in with it and stops working until you log it
    /// in another way." Nil when Coral doesn't know who logs in with it.
    static func stopsWorking(_ name: String) -> String? {
        let logins = secretLogins(name)
        guard !logins.isEmpty else { return nil }
        let verbs = logins.count == 1 ? "logs in with it and stops working" : "log in with it and stop working"
        return "\(list(logins)) \(verbs) until you log it in another way."
    }

    /// A check's items with the secrets Coral removed: a removed secret the check didn't find shows as removed,
    /// and so does one it found that was removed after the check started reading (`readAt`). One the user set
    /// again after its removal stays as found. Newest removal first for a name removed twice.
    static func withRemoved(_ items: [ConnectionItem], removed: [RemovedSecret], readAt: Date) -> [ConnectionItem] {
        var items = items
        var seen: Set<String> = []
        for secret in removed.sorted(by: { $0.removedAt > $1.removedAt }) where seen.insert(secret.name).inserted {
            let id = "secret:\(secret.name)"
            let item = removedItem(secret)
            if let index = items.firstIndex(where: { $0.id == id }) {
                if secret.removedAt >= readAt { items[index] = item }
            } else {
                // Among the other secrets, in name order (the page groups by kind).
                let at = items.firstIndex { $0.kind == .secret && $0.name > secret.name } ?? items.count
                items.insert(item, at: at)
            }
        }
        return items
    }

    /// A removed secret's row: no pill, nothing new starts with it.
    static func removedItem(_ secret: RemovedSecret) -> ConnectionItem {
        ConnectionItem(id: "secret:\(secret.name)", kind: .secret, name: secret.name,
                       source: "removed from your terminal settings", can: "Removed. Coral keeps a copy", short: "removed",
                       flag: nil, agents: [], foundIn: [secret.display], removed: true)
    }

    /// "A", "A and B", "A, B and C".
    static func list(_ names: [String]) -> String {
        names.count > 1 ? names.dropLast().joined(separator: ", ") + " and " + names.last! : names.first ?? ""
    }
}
