import Foundation

/// The permissions page's sample (Figma C2, C2b, C2c): invented action lists and switches for
/// `SampleConnections`, for screenshots and demos. Nothing here is read from this Mac or started.
enum SamplePermissions {
    /// The 23 read-only supabase actions that fold under "23 more read-only actions".
    private static let moreSupabase = [
        "confirm_cost", "generate_typescript_types", "get_advisors", "get_anon_key", "get_cost", "get_edge_function",
        "get_organization", "get_project", "get_project_url", "get_publishable_keys", "list_branches",
        "list_edge_functions", "list_extensions", "list_organizations", "list_projects", "list_storage_buckets",
        "search_docs", "get_storage_config", "list_users", "get_branch", "list_secrets_names", "get_usage",
        "list_functions_logs",
    ]

    /// supabase: four that can change things, then 25 read-only. Shown as 29 rows.
    static let supabaseActions: [ToolAction] = [
        ToolAction(name: "execute_sql", readOnly: false),
        ToolAction(name: "apply_migration", readOnly: false),
        ToolAction(name: "deploy_edge_function", readOnly: false),
        ToolAction(name: "create_branch", readOnly: true),
        ToolAction(name: "get_logs", readOnly: true),
        ToolAction(name: "list_tables", readOnly: true),
        ToolAction(name: "list_migrations", readOnly: true),
    ] + moreSupabase.map { ToolAction(name: $0, readOnly: true) }

    /// The plain words the sample gives supabase's actions, in the order they show.
    static let labels: [String: [ActionLabel]] = [
        "supabase": [
            ActionLabel(names: ["execute_sql"], title: "Run any SQL", production: true),
            ActionLabel(names: ["apply_migration"], title: "Change the database", production: true),
            ActionLabel(names: ["deploy_edge_function"], title: "Deploy an edge function", production: true),
            ActionLabel(names: ["create_branch"], title: "Create a branch database"),
            ActionLabel(names: ["get_logs"], title: "Read logs"),
            ActionLabel(names: ["list_tables", "list_migrations"], title: "List tables and migrations"),
        ],
    ]

    /// The production actions every agent but Claude 1 has unchecked, and New agents too.
    private static let production = ["execute_sql", "apply_migration", "deploy_edge_function"]

    /// The saved lists, dated two hours before `now`: supabase from Claude 1's last session, playwright waiting
    /// for a login. linear has none.
    static func lists(now: Date) -> [String: ToolList] {
        // `ToolList` sorts by name; the page's order comes from `labels` and the read-only marks.
        [
            "supabase": ToolList(server: "supabase", actions: supabaseActions, source: .claudeSession,
                                 date: now.addingTimeInterval(-2 * 3600)),
            "playwright": ToolList(server: "playwright", actions: [], needsLogin: true, source: .claudeSession,
                                   date: now.addingTimeInterval(-3 * 3600)),
        ]
    }

    /// What a sample Refresh or List actions brings back after its 0.8 s: the saved list again, new, and for
    /// linear a short one.
    static func refreshed(_ server: String, now: Date) -> ToolList? {
        switch server.lowercased() {
        case "supabase":
            return ToolList(server: "supabase", actions: supabaseActions, source: .claudeRefresh, date: now)
        case "linear":
            return ToolList(server: "linear", actions: [
                ToolAction(name: "create_issue", readOnly: false), ToolAction(name: "update_issue", readOnly: false),
                ToolAction(name: "create_comment", readOnly: false), ToolAction(name: "list_issues", readOnly: true),
                ToolAction(name: "get_issue", readOnly: true), ToolAction(name: "list_projects", readOnly: true),
                ToolAction(name: "list_teams", readOnly: true), ToolAction(name: "search_issues", readOnly: true),
            ], source: .codexRefresh, date: now)
        case "playwright":
            return ToolList(server: "playwright", actions: [], needsLogin: true, source: .claudeRefresh, date: now)
        default:
            return nil
        }
    }

    /// Whose session the saved lists came from.
    static let listedFrom = "Claude 1"

    /// Each sample tool's approval: linear is core-api's own `.codex/config.toml` server and Codex doesn't trust
    /// core-api yet, so it asks first.
    static let approvals: [String: ToolApproval.Server] = [
        "supabase": ToolApproval.Server(name: "supabase", approved: true, lister: .claudeCode),
        "linear": ToolApproval.Server(name: "linear", approved: false, lister: .codex,
                                      project: .launch(ProjectServerLaunch(command: "npx",
                                                                           args: ["-y", "@linear/mcp-server"]))),
        "playwright": ToolApproval.Server(name: "playwright", approved: true, lister: .claudeCode),
    ]

    /// The cell that shows "next start" in the sample, as Figma C2 first had it: Codex 4's "Create a branch
    /// database". The sample tabs are adopted as started with the guard, so the store itself never says so.
    static func waitsForNextStart(_ target: PermissionTarget, agent: String) -> Bool {
        agent == "codex-4" && target == .action(server: "supabase", name: "create_branch")
    }

    /// The switches of Figma C2 and C2d: every tab registered with everything on, Claude 1 may run SQL, the
    /// other agents have the production actions unchecked; New agents can't use supabase or linear, nor vercel,
    /// can't see GEMINI_API_KEY, and has the production actions unchecked. Then every agent tab is adopted as if Coral had started it with its
    /// guard and `servers`, so the labels read Strong as in Figma. Writes to `store`, which lives in memory only
    /// (`PermissionsStore.sample`).
    @MainActor
    static func seed(_ store: PermissionsStore, project: String, tabs: [TabItem], servers: Set<String> = []) {
        for tab in tabs {
            // Registers the tab from New agents while that is still all on.
            store.set(.tool("supabase"), on: true, column: .agent(tab.id), project: project, kind: tab.kind)
        }
        for tab in tabs where tab.isAgent {
            for action in production where !(tab.agentName == "Claude 1" && action == "execute_sql") {
                store.set(.action(server: "supabase", name: action), on: false, column: .agent(tab.id),
                          project: project, kind: tab.kind)
            }
        }
        for action in production {
            store.set(.action(server: "supabase", name: action), on: false, column: .newAgents, project: project)
        }
        for target in [PermissionTarget.tool("supabase"), .tool("linear"), .cli("vercel"), .secret("GEMINI_API_KEY")] {
            store.set(target, on: false, column: .newAgents, project: project)
        }
        for tab in tabs where tab.isAgent {
            store.adoptForSample(id: tab.id, kind: tab.kind, project: project, servers: servers)
        }
    }
}
