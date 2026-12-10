import Foundation

/// The Connections page's sample (Figma C1): invented data, for screenshots and demos. Nothing here is read
/// from this Mac, so it needs no consent.
struct SampleConnections: ConnectionsSource {
    var needsConsent: Bool { false }

    func check(projectPath: String) async -> [ConnectionItem] {
        try? await Task.sleep(for: .milliseconds(600))
        // A secret the sample removed (C2g) is gone, as it would be from the terminal settings.
        return Self.items.filter { $0.kind != .secret || SampleShellSecrets.shared.locate($0.name) != .missing }
    }

    static let items: [ConnectionItem] = [
        ConnectionItem(
            id: "login:gh", kind: .login, name: "GitHub", source: "gh · signed in as maya-d",
            can: "Read and write code, run workflows", short: "code, workflows", flag: nil,
            agents: ConnectionItem.everyAgent.union([.shell]),
            foundIn: ["gh auth status", "Scopes: repo, workflow, read:org"]),
        ConnectionItem(
            id: "login:supabase", kind: .login, name: "Supabase", source: "supabase · full-access token",
            can: "Every project in your account", short: "every project", flag: .production,
            agents: ConnectionItem.everyAgent.union([.shell]),
            foundIn: ["supabase projects list", "~/.supabase/access-token", "3 projects, 1 named production"]),
        ConnectionItem(
            id: "login:vercel", kind: .login, name: "Vercel", source: "vercel · team core",
            can: "Deploys previews and production", short: "deploys", flag: .production,
            agents: ConnectionItem.everyAgent.union([.shell]),
            foundIn: ["vercel whoami", "~/Library/Application Support/com.vercel.cli/auth.json"]),
        ConnectionItem(
            id: "tool:supabase", kind: .tool, name: "supabase", source: "Claude Code and Codex · all projects",
            can: "Runs SQL and manages every Supabase project", short: "SQL, projects", flag: .production,
            agents: [.claudeCode, .codex],
            foundIn: ["~/.claude.json", "~/.codex/config.toml", "No --read-only flag, no project ref"]),
        ConnectionItem(
            id: "tool:linear", kind: .tool, name: "linear", source: "Codex · this project",
            can: "Reads and edits issues", short: "issues", flag: nil,
            agents: [.codex],
            // A project server in a project Codex doesn't trust, so the permissions page asks first (C2c).
            foundIn: ["~/code/core-api/.codex/config.toml", "Runs @linear/mcp-server"]),
        ConnectionItem(
            id: "tool:playwright", kind: .tool, name: "playwright", source: "Claude Code · all projects",
            can: "Controls a browser on this Mac", short: "a browser", flag: nil,
            agents: [.claudeCode],
            foundIn: ["~/.claude.json"]),
        ConnectionItem(
            id: "secret:GEMINI_API_KEY", kind: .secret, name: "GEMINI_API_KEY", source: "set in your terminal settings",
            can: "Gemini key, readable by every agent", short: "readable", flag: .secret,
            agents: ConnectionItem.everyAgent.union([.shell]),
            foundIn: ["~/.zshrc, line 12"]),
        ConnectionItem(
            id: "secret:STRIPE_SECRET_KEY", kind: .secret, name: "STRIPE_SECRET_KEY",
            source: "set in your terminal settings",
            can: "Stripe key, readable by every agent", short: "readable", flag: .secret,
            agents: ConnectionItem.everyAgent.union([.shell]),
            foundIn: ["~/.zshrc, line 42", "Every terminal and agent started from it inherits it"]),
    ]
}
