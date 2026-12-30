import CoralKit
import Foundation

/// The sample cast from the Figma page "Coral Terminal · v1" (screens 1, 2 and 5): four projects, a few
/// groups, Claude and Codex tabs and a shell. Invented data; nothing here comes from the user's sessions.
struct SampleWorkspace: WorkspaceSource {
    /// A big workspace for testing scale: 14 projects, 22 tabs in core-api.
    let busy: Bool
    /// More tabs than the strip fits (T2.8, Figma H2): 30 tabs in 4 groups in core-api, the last one needing you.
    let many: Bool

    /// True only in debug builds started with `-SampleBusy 1`.
    static var launchesBusy: Bool {
        #if DEBUG
        LaunchArgument.integer("SampleBusy") == 1
        #else
        false
        #endif
    }

    /// True only in debug builds started with `-SampleBusy 2`.
    static var launchesMany: Bool {
        #if DEBUG
        LaunchArgument.integer("SampleBusy") == 2
        #else
        false
        #endif
    }

    /// True only in debug builds started with `-SampleTimes 1`: each agent row counts from a real moment, so its time
    /// moves like a real tab's (R.5).
    static var launchesLiveTimes: Bool {
        #if DEBUG
        LaunchArgument.integer("SampleTimes") == 1
        #else
        false
        #endif
    }

    init(busy: Bool = SampleWorkspace.launchesBusy, many: Bool = SampleWorkspace.launchesMany) {
        self.busy = busy
        self.many = many
    }

    /// `tabs` with each agent row's sample time ("9m", "40m ago") as the moment it names before `now`, 50 seconds
    /// short of its next minute, so the first change shows soon after launch.
    static func dated(_ tabs: [TabItem], now: Date = Date()) -> [TabItem] {
        tabs.map { tab in
            let minutes = WorkspaceModel.minutes(tab.time)
            guard tab.since == nil, minutes < 1_000_000 else { return tab }
            var tab = tab
            tab.since = now.addingTimeInterval(-Double(minutes * 60 + 50))
            tab.asOf = now
            return tab
        }
    }

    /// The lines the search box finds in sessions. The first and last belong to the open Search p95 tab.
    private static let sessionHits = [
        SessionHit(id: "hit-1", projectID: "core-api", agentName: "Claude 1", text: "p95 was 214 ms after the cache change",
                   when: "2h", tabID: "claude-1"),
        SessionHit(id: "hit-2", projectID: "web-app", agentName: "Codex 3", text: "set a p95 budget of 200 ms",
                   when: "yesterday", tabID: nil),
        SessionHit(id: "hit-3", projectID: "core-api", agentName: "Codex 2",
                   text: "the flaky auth test waits on a real clock", when: "3d", tabID: nil),
        SessionHit(id: "hit-4", projectID: "data-pipeline", agentName: "Claude 4", text: "backfill finished, 1.2M events",
                   when: "1w", tabID: nil),
        SessionHit(id: "hit-5", projectID: "core-api", agentName: "Claude 1", text: "cache hot queries uses about 40 MB",
                   when: "2h", tabID: "claude-1"),
    ]

    func snapshot() -> WorkspaceSnapshot {
        var snapshot = many ? manySnapshot() : busy ? busySnapshot()
            : Self.launchesStarted ? Self.startedSnapshot(regularSnapshot()) : regularSnapshot()
        if Self.launchesLiveTimes { snapshot.tabs = Self.dated(snapshot.tabs) }
        snapshot.tabs = Self.withBackgroundWork(snapshot.tabs)
        return snapshot
    }

    /// Figma BG-A: Backfill March events ended its turn with an agent, a shell and a monitor still running.
    static func withBackgroundWork(_ tabs: [TabItem], now: Date = Date()) -> [TabItem] {
        tabs.map { tab in
            var tab = tab
            #if DEBUG
            // Figma BG-D: a finished agent that left its server and an artifact open.
            if LaunchArgument.integer("SampleLeftOpen") != nil, tab.id == "claude-2" {
                tab.status = .done
                tab.background = BackgroundWork(turnEnded: now.addingTimeInterval(-120), tasks: [
                    .init(id: "d1", kind: .shell, label: "npm run dev", since: now.addingTimeInterval(-540), port: 3000),
                    .init(id: "p1", kind: .other("artifact"), label: "Checkout flow, before and after",
                          since: now.addingTimeInterval(-240), link: URL(string: "https://claude.ai/artifact/sample")),
                ])
            }
            #endif
            guard tab.id == "claude-4" else { return tab }
            tab.background = BackgroundWork(turnEnded: now.addingTimeInterval(-120), tasks: [
                .init(id: "a1", kind: .agent, label: "Counting core-mode entries", since: now.addingTimeInterval(-240)),
                .init(id: "b1", kind: .shell, label: "npm run bench -- --watch", since: now.addingTimeInterval(-540)),
                .init(id: "m1", kind: .monitor, label: "Watch CI on #412", since: now.addingTimeInterval(-540)),
            ])
            return tab
        }
    }

    private func regularSnapshot() -> WorkspaceSnapshot {
        let projects = [
            Project(id: "core-api", name: "core-api", path: "~/code/core-api", color: RGB(hex: 0xE5584A),
                    pinned: true),
            Project(id: "web-app", name: "web-app", path: "~/code/web-app", color: RGB(hex: 0x2F6FD6),
                    pinned: true),
            Project(id: "data-pipeline", name: "data-pipeline", path: "~/code/data-pipeline", color: RGB(hex: 0x2E9E5B),
                    pinned: true),
            Project(id: "support-tools", name: "support-tools", path: "~/code/support-tools", color: RGB(hex: 0x8E8E93)),
        ]
        let groups = [
            TabGroup(id: "search-speed", projectID: "core-api", name: "Search speed", tint: .purple),
            TabGroup(id: "release-2", projectID: "core-api", name: "Release 2.0", tint: .green),
            TabGroup(id: "api-main", projectID: "core-api", name: "api · main", tint: .none),
            TabGroup(id: "staging", projectID: "web-app", name: "Staging", tint: .orange),
            TabGroup(id: "web-main", projectID: "web-app", name: "web · main", tint: .none),
            TabGroup(id: "nightly", projectID: "data-pipeline", name: "Nightly jobs", tint: .blue),
            TabGroup(id: "support-main", projectID: "support-tools", name: "support · main", tint: .none),
        ]
        let tabs = [
            // core-api · Search speed
            TabItem(id: "claude-1", projectID: "core-api", groupID: "search-speed", title: "Search p95 under 200 ms",
                    kind: .claudeCode, agentName: "Claude 1", model: "Opus", branch: "wt/search-p95",
                    status: .needsYou, detail: "4m",
                    last: "the query rewrite is in and tests pass at 214 ms. It wants to clear src/ and rebuild it.",
                    next: "answer the rm -rf src/ ask", lastSeen: "today 9:38"),
            TabItem(id: "codex-1", projectID: "core-api", groupID: "search-speed", title: "Latency badge in README",
                    kind: .codex, agentName: "Codex 1", model: "GPT-5", branch: "wt/latency-badge",
                    status: .working, detail: "9m",
                    last: "the badge renders on web and tests pass. It asked nothing.",
                    next: "merge PR #217", lastSeen: "yesterday 18:40"),
            TabItem(id: "bench", projectID: "core-api", groupID: "search-speed", title: "bench --watch",
                    kind: .shell, agentName: "Terminal", model: nil, branch: "wt/search-p95",
                    status: .idle, detail: "2 panes",
                    last: "bench is watching src/search and reran 12 times.", next: nil, lastSeen: "today 9:30"),
            // core-api · Release 2.0
            TabItem(id: "claude-2", projectID: "core-api", groupID: "release-2", title: "Changelog for 2.0",
                    kind: .claudeCode, agentName: "Claude 2", model: "Sonnet", branch: "release/2.0",
                    status: .done, detail: "40m ago",
                    last: "the changelog lists 31 changes, grouped by area.", next: "read it and tag v2.0.0",
                    lastSeen: "today 8:52"),
            TabItem(id: "codex-4", projectID: "core-api", groupID: "release-2", title: "Bump SDK versions",
                    kind: .codex, agentName: "Codex 4", model: "GPT-5", branch: "release/2.0",
                    status: .done, detail: "52m ago",
                    last: "7 packages bumped, lockfile updated, build green.", next: "open the PR",
                    lastSeen: "today 8:40"),
            // core-api · api · main
            TabItem(id: "codex-2", projectID: "core-api", groupID: "api-main", title: "Fix flaky auth test",
                    kind: .codex, agentName: "Codex 2", model: "GPT-5", branch: "main",
                    status: .done, detail: "12m ago",
                    last: "the test waited on a real clock. It now uses a fake one and passed 50 runs.",
                    next: "commit the fix", lastSeen: "today 9:12"),
            // web-app
            TabItem(id: "claude-3", projectID: "web-app", groupID: "staging", title: "Retire old staging stack",
                    kind: .claudeCode, agentName: "Claude 3", model: "Opus", branch: "wt/staging-v2",
                    status: .needsYou, detail: "2m",
                    last: "the new stack is up. It asks before deleting the old one.", next: "answer its question",
                    lastSeen: "today 9:40"),
            TabItem(id: "codex-3", projectID: "web-app", groupID: "web-main", title: "Dark mode for settings",
                    kind: .codex, agentName: "Codex 3", model: "GPT-5", branch: "main",
                    status: .working, detail: "14m",
                    last: "6 of 9 settings screens use the new colors.", next: nil, lastSeen: "today 9:41"),
            TabItem(id: "web-dev", projectID: "web-app", groupID: "web-main", title: "npm run dev",
                    kind: .shell, agentName: "Terminal", model: nil, branch: "main",
                    status: .working, detail: "dev server",
                    last: "the dev server is running on :5173.", next: nil, lastSeen: "today 9:00"),
            // data-pipeline
            TabItem(id: "claude-4", projectID: "data-pipeline", groupID: "nightly", title: "Backfill March events",
                    kind: .claudeCode, agentName: "Claude 4", model: "Sonnet", branch: "main",
                    status: .working, detail: "22m",
                    last: "11 of 31 days are backfilled, 0 errors.", next: nil, lastSeen: "today 9:41"),
            TabItem(id: "pipeline-shell", projectID: "data-pipeline", groupID: nil, title: "tail -f logs/etl.log",
                    kind: .shell, agentName: "Terminal", model: nil, branch: "main",
                    status: .idle, detail: "main",
                    last: "following the ETL log.", next: nil, lastSeen: "today 9:20"),
            // support-tools: nothing running
            TabItem(id: "support-shell", projectID: "support-tools", groupID: "support-main", title: "~/code/support-tools",
                    kind: .shell, agentName: "Terminal", model: nil, branch: "main",
                    status: .idle, detail: "main",
                    last: "nothing ran here today.", next: nil, lastSeen: "Monday 16:05"),
        ]
        // Screen 1's command asks, as A1 cards.
        let asks: [String: AskRequest] = [
            "claude-1": AskRequest(
                id: "claude-1·rm", agent: AskAgent(kind: .claudeCode, name: "Claude"),
                content: .command(QueueItem.Permission(
                    title: "Bash", detail: "rm -rf src/", reason: "Deletes 48 files. 6 aren't committed."))),
            "claude-3": AskRequest(
                id: "claude-3·terraform", agent: AskAgent(kind: .claudeCode, name: "Claude"),
                content: .command(QueueItem.Permission(
                    title: "Bash", detail: "terraform destroy -target=module.staging_v1",
                    reason: "Removes 14 resources from the old staging stack."))),
        ]
        typealias Row = TabInspector.Row
        let inspectors = [
            "claude-1": TabInspector(
                thisTurn: [Row(label: "Read", value: "3 files"), Row(label: "Edited", value: "1 file"),
                           Row(label: "Tests", value: "41 passed"), Row(label: "p95", value: "214 of 200 ms")],
                changes: [Row(label: "query.ts", value: "+38 −12"), Row(label: "query.test.ts", value: "+9")],
                contextUsed: 0.48, handOffAt: 0.8,
                running: [Row(label: ":3000", value: "api dev server")]),
            "codex-1": TabInspector(
                thisTurn: [Row(label: "Read", value: "5 files"), Row(label: "Edited", value: "2 files"),
                           Row(label: "Tests", value: "12 passed")],
                changes: [Row(label: "README.md", value: "+6 −1"), Row(label: "badge.ts", value: "+44")],
                contextUsed: 0.22, handOffAt: 0.8, running: []),
            "codex-2": TabInspector(
                thisTurn: [Row(label: "Read", value: "2 files"), Row(label: "Edited", value: "1 file"),
                           Row(label: "Tests", value: "50 runs passed")],
                changes: [Row(label: "auth.test.ts", value: "+11 −4")],
                contextUsed: 0.31, handOffAt: 0.8, running: []),
            "codex-3": TabInspector(
                thisTurn: [Row(label: "Read", value: "9 files"), Row(label: "Edited", value: "6 files")],
                changes: [Row(label: "settings.css", value: "+52 −18")],
                contextUsed: 0.37, handOffAt: 0.8,
                running: [Row(label: ":5173", value: "vite")]),
        ]
        return WorkspaceSnapshot(projects: projects, groups: groups, tabs: tabs, asks: asks, inspectors: inspectors,
                                 sessionHits: Self.sessionHits)
    }
}

// MARK: Busy sample

extension SampleWorkspace {
    /// 14 projects, pinned first, and a core-api with 6 groups and 22 tabs: 3 need you, 5 are working.
    fileprivate func busySnapshot() -> WorkspaceSnapshot {
        func project(_ name: String, _ hex: UInt32, pinned: Bool = false) -> Project {
            Project(id: name, name: name, path: "~/code/\(name)", color: RGB(hex: hex), pinned: pinned)
        }
        let projects = [
            project("core-api", 0xE5584A, pinned: true), project("web-app", 0x2F6FD6, pinned: true),
            project("data-pipeline", 0x2E9E5B, pinned: true), project("support-tools", 0x8E8E93),
            project("mobile-app", 0xAF52DE), project("billing", 0xFF9500), project("docs-site", 0x30B0C7),
            project("infra", 0x5E5CE6), project("auth-service", 0xC7A33A), project("search-ui", 0xFF2D55),
            project("analytics", 0x1D9A8A), project("admin", 0x7A5C3E), project("marketing-site", 0xD9468F),
            project("cli", 0x4A6572),
        ]
        let groups = [
            TabGroup(id: "search-speed", projectID: "core-api", name: "Search speed", tint: .purple),
            TabGroup(id: "release-2", projectID: "core-api", name: "Release 2.0", tint: .green),
            TabGroup(id: "api-main", projectID: "core-api", name: "api · main", tint: .none),
            TabGroup(id: "billing-webhooks", projectID: "core-api", name: "Billing webhooks", tint: .orange),
            TabGroup(id: "docs-pass", projectID: "core-api", name: "Docs pass", tint: .blue),
            TabGroup(id: "cleanup", projectID: "core-api", name: "Cleanup", tint: .none),
            TabGroup(id: "web-main", projectID: "web-app", name: "web · main", tint: .none),
            TabGroup(id: "nightly", projectID: "data-pipeline", name: "Nightly jobs", tint: .blue),
        ]

        func agent(_ id: String, _ project: String, _ group: String?, _ title: String, _ kind: AgentKind,
                   _ n: Int, _ branch: String, _ status: AgentStatus, _ detail: String, last: String,
                   next: String? = nil) -> TabItem {
            let name = (kind == .claudeCode ? "Claude " : "Codex ") + String(n)
            return TabItem(id: id, projectID: project, groupID: group, title: title, kind: kind, agentName: name,
                           model: kind == .claudeCode ? "Opus" : "GPT-5", branch: branch, status: status,
                           // A done agent's time is a moment, as on a real row (R.5).
                           detail: status == .done && !detail.isEmpty ? "\(detail) ago" : detail, last: last,
                           next: next, lastSeen: "today 9:\(10 + n)")
        }
        func shell(_ id: String, _ project: String, _ group: String?, _ title: String, _ branch: String) -> TabItem {
            TabItem(id: id, projectID: project, groupID: group, title: title, kind: .shell, agentName: "Terminal",
                    model: nil, branch: branch, status: .idle, detail: "2 panes", last: "running \(title).",
                    next: nil, lastSeen: "today 9:05")
        }

        let tabs = [
            // core-api · Search speed
            agent("claude-1", "core-api", "search-speed", "Search p95 under 200 ms", .claudeCode, 1, "wt/search-p95",
                  .needsYou, "4m", last: "the query rewrite is in and tests pass at 214 ms. It wants to clear src/ and rebuild it.",
                  next: "answer the rm -rf src/ ask"),
            agent("codex-1", "core-api", "search-speed", "Latency badge in README", .codex, 1, "wt/latency-badge",
                  .working, "9m", last: "the badge renders on web and tests pass."),
            shell("bench", "core-api", "search-speed", "bench --watch", "wt/search-p95"),
            agent("busy-claude-4", "core-api", "search-speed", "Cache warmup script", .claudeCode, 4, "wt/cache-warmup",
                  .working, "6m", last: "the script warms 120 hot queries on boot."),
            agent("busy-codex-4", "core-api", "search-speed", "Profile the ranking step", .codex, 4, "wt/search-p95",
                  .done, "35m", last: "the ranking step takes 61 percent of the request.", next: "pick a fix"),
            // core-api · Release 2.0
            agent("claude-2", "core-api", "release-2", "Changelog for 2.0", .claudeCode, 2, "release/2.0",
                  .done, "40m", last: "the changelog lists 31 changes, grouped by area.", next: "read it and tag v2.0.0"),
            agent("busy-codex-6", "core-api", "release-2", "Bump SDK versions", .codex, 6, "release/2.0",
                  .done, "52m", last: "7 packages bumped, lockfile updated, build green.", next: "open the PR"),
            agent("busy-claude-8", "core-api", "release-2", "Release checklist", .claudeCode, 8, "release/2.0",
                  .idle, "", last: "the checklist has 12 steps, 9 done."),
            shell("busy-release-log", "core-api", "release-2", "git log release/2.0", "release/2.0"),
            // core-api · api · main
            agent("codex-2", "core-api", "api-main", "Fix flaky auth test", .codex, 2, "main",
                  .done, "12m", last: "the test waited on a real clock. It now uses a fake one and passed 50 runs.",
                  next: "commit the fix"),
            agent("busy-claude-5", "core-api", "api-main", "Rate limit middleware", .claudeCode, 5, "main",
                  .working, "11m", last: "the limiter allows 100 requests a minute per key."),
            agent("busy-claude-6", "core-api", "api-main", "Migrate to Postgres 16", .claudeCode, 6, "main",
                  .needsYou, "7m", last: "the migration plan is ready. It asks which way to upgrade.",
                  next: "answer its question"),
            shell("busy-api-log", "core-api", "api-main", "tail -f api.log", "main"),
            // core-api · Billing webhooks
            agent("busy-codex-7", "core-api", "billing-webhooks", "Retry failed webhooks", .codex, 7, "wt/webhook-retry",
                  .working, "18m", last: "failed webhooks retry 5 times with a growing wait."),
            agent("busy-claude-9", "core-api", "billing-webhooks", "Webhook signature check", .claudeCode, 9, "wt/webhook-retry",
                  .done, "1h", last: "unsigned calls now get a 401."),
            agent("busy-codex-8", "core-api", "billing-webhooks", "Stripe event fixtures", .codex, 8, "wt/webhook-retry",
                  .done, "2h", last: "14 sample events saved under test/fixtures."),
            // core-api · Docs pass
            agent("busy-codex-5", "core-api", "docs-pass", "API reference examples", .codex, 5, "wt/docs-examples",
                  .working, "3m", last: "9 of 24 endpoints have a working example."),
            agent("busy-claude-10", "core-api", "docs-pass", "Fix broken doc links", .claudeCode, 10, "wt/docs-links",
                  .done, "3h", last: "17 broken links fixed, 2 pages removed."),
            shell("busy-docs-shell", "core-api", "docs-pass", "npm run docs", "wt/docs-examples"),
            // core-api · Cleanup
            agent("busy-claude-11", "core-api", "cleanup", "Remove dead feature flags", .claudeCode, 11, "wt/cleanup",
                  .done, "1d", last: "6 flags removed, 3 kept for the beta."),
            agent("busy-codex-10", "core-api", "cleanup", "Rename legacy helpers", .codex, 10, "wt/cleanup",
                  .idle, "", last: "stopped after renaming 4 of 11 helpers."),
            agent("busy-claude-7", "core-api", "cleanup", "Change log format", .claudeCode, 7, "wt/log-format",
                  .needsYou, "2m", last: "the new format is ready. It wants to edit the logger.",
                  next: "answer its ask"),
            // web-app
            agent("claude-3", "web-app", "web-main", "Fix signup copy", .claudeCode, 3, "wt/signup-copy",
                  .needsYou, "2m", last: "the new copy is in. It asks before deleting the old stack.",
                  next: "answer its question"),
            agent("busy-codex-3", "web-app", "web-main", "Dark mode for settings", .codex, 3, "main",
                  .done, "25m", last: "all 9 settings screens use the new colors."),
            // data-pipeline
            agent("busy-backfill", "data-pipeline", "nightly", "Backfill events", .codex, 5, "main",
                  .working, "22m", last: "11 of 31 days are backfilled, 0 errors."),
            // billing
            agent("busy-invoices", "billing", nil, "Reconcile invoices", .claudeCode, 2, "main",
                  .needsYou, "5m", last: "3 invoices don't match. It asks before opening the bank site.",
                  next: "answer its ask"),
            // mobile-app, infra
            agent("busy-mobile", "mobile-app", nil, "Fix push token refresh", .codex, 2, "main",
                  .done, "1h", last: "tokens refresh on app start."),
            agent("busy-infra", "infra", nil, "Rotate staging certs", .claudeCode, 2, "main",
                  .done, "2h", last: "certs rotated, expiry is 90 days out."),
        ]

        func asking(_ request: AskRequest, as name: String, kind: AgentKind = .claudeCode) -> AskRequest {
            var copy = request
            copy.agent = AskAgent(kind: kind, name: name)
            return copy
        }
        let asks: [String: AskRequest] = [
            "claude-1": AskRequest(
                id: "claude-1·rm", agent: AskAgent(kind: .claudeCode, name: "Claude"),
                content: .command(QueueItem.Permission(
                    title: "Bash", detail: "rm -rf src/", reason: "Deletes 48 files. 6 aren't committed."))),
            "claude-3": AskRequest(
                id: "claude-3·terraform", agent: AskAgent(kind: .claudeCode, name: "Claude"),
                content: .command(QueueItem.Permission(
                    title: "Bash", detail: "terraform destroy -target=module.staging_v1",
                    reason: "Removes 14 resources from the old staging stack."))),
            "busy-claude-6": asking(AskFixtures.q1.request, as: "Claude"),
            "busy-claude-7": asking(AskFixtures.a2.request, as: "Claude"),
            "busy-invoices": asking(AskFixtures.a3.request, as: "Claude"),
        ]

        typealias Row = TabInspector.Row
        let template = TabInspector(
            thisTurn: [Row(label: "Read", value: "2 files"), Row(label: "Edited", value: "1 file"),
                       Row(label: "Tests", value: "50 runs passed")],
            changes: [Row(label: "auth.test.ts", value: "+11 −4")],
            contextUsed: 0.31, handOffAt: 0.8, running: [])
        var inspectors: [String: TabInspector] = [:]
        for tab in tabs where tab.isAgent { inspectors[tab.id] = template }
        var apiDev = template
        apiDev.running = [Row(label: ":3000", value: "api dev server")]
        apiDev.thisTurn = [Row(label: "Read", value: "3 files"), Row(label: "Edited", value: "1 file"),
                           Row(label: "Tests", value: "41 passed"), Row(label: "p95", value: "214 of 200 ms")]
        apiDev.contextUsed = 0.48
        inspectors["claude-1"] = apiDev
        var vite = template
        vite.running = [Row(label: ":5173", value: "vite")]
        inspectors["busy-codex-3"] = vite

        return WorkspaceSnapshot(projects: projects, groups: groups, tabs: tabs, asks: asks, inspectors: inspectors,
                                 sessionHits: Self.sessionHits)
    }
}

// MARK: Many tabs

extension SampleWorkspace {
    /// The regular projects, with core-api holding 30 tabs in 4 groups (Figma H2): more than the strip fits, so
    /// the last one, which needs you, is out of sight and lights "N more".
    fileprivate func manySnapshot() -> WorkspaceSnapshot {
        let regular = regularSnapshot()
        let groups = [
            TabGroup(id: "search-speed", projectID: "core-api", name: "Search speed", tint: .purple),
            TabGroup(id: "release-2", projectID: "core-api", name: "Release 2.0", tint: .green),
            TabGroup(id: "api-main", projectID: "core-api", name: "api · main", tint: .none),
            TabGroup(id: "billing-webhooks", projectID: "core-api", name: "Billing webhooks", tint: .orange),
        ] + regular.groups.filter { $0.projectID != "core-api" }
        let titles: [(group: String, title: String)] = [
            ("search-speed", "Search p95 under 200 ms"), ("search-speed", "Latency badge in README"),
            ("search-speed", "bench --watch"), ("search-speed", "Cache warmup script"),
            ("search-speed", "Profile the ranking step"), ("search-speed", "Index the title field"),
            ("search-speed", "Trim stop words"), ("search-speed", "Load test at 2k rps"),
            ("search-speed", "Explain slow queries"),
            ("release-2", "Changelog for 2.0"), ("release-2", "Bump SDK versions"), ("release-2", "Release checklist"),
            ("release-2", "git log release/2.0"), ("release-2", "Tag v2.0.0"), ("release-2", "Upgrade guide"),
            ("release-2", "Deprecation warnings"),
            ("api-main", "Fix flaky auth test"), ("api-main", "Seed test data"), ("api-main", "Migrate users table"),
            ("api-main", "Docs for /search"), ("api-main", "tail -f api.log"), ("api-main", "Rate limit middleware"),
            ("api-main", "Health check endpoint"), ("api-main", "Remove dead feature flags"),
            ("billing-webhooks", "Retry failed webhooks"), ("billing-webhooks", "Webhook signature check"),
            ("billing-webhooks", "Stripe event fixtures"), ("billing-webhooks", "Invoice PDF layout"),
            ("billing-webhooks", "npm run dev"), ("billing-webhooks", "Rate limit login"),
        ]
        let statuses: [AgentStatus] = [.working, .done, .done, .idle, .working]
        var claude = 0, codex = 0
        let core: [TabItem] = titles.enumerated().map { i, entry in
            let id = "many-\(i + 1)"
            if entry.title.hasPrefix("bench") || entry.title.hasPrefix("tail") || entry.title.hasPrefix("npm")
                || entry.title.hasPrefix("git ") {
                return TabItem(id: id, projectID: "core-api", groupID: entry.group, title: entry.title, kind: .shell,
                               agentName: "Terminal", model: nil, branch: "main", status: .idle, detail: "2 panes",
                               last: "running \(entry.title).", next: nil, lastSeen: "today 9:05")
            }
            let isClaude = i % 2 == 0
            if isClaude { claude += 1 } else { codex += 1 }
            let n = isClaude ? claude : codex
            // The first tab and the last need you: one in sight, one out of it.
            let status: AgentStatus = i == 0 || i == titles.count - 1 ? .needsYou : statuses[i % statuses.count]
            return TabItem(id: id, projectID: "core-api", groupID: entry.group, title: entry.title,
                           kind: isClaude ? .claudeCode : .codex, agentName: (isClaude ? "Claude " : "Codex ") + "\(n)",
                           model: isClaude ? "Opus" : "GPT-5", branch: "main", status: status,
                           detail: status == .idle ? "" : "\(3 + i)m", last: "worked on \(entry.title.lowercased()).",
                           next: status == .needsYou ? "answer its ask" : nil, lastSeen: "today 9:\(10 + i)")
        }
        let tabs = core + regular.tabs.filter { $0.projectID != "core-api" }
        let asks = regular.asks.filter { key, _ in tabs.contains { $0.id == key } }
        return WorkspaceSnapshot(projects: regular.projects, groups: groups, tabs: tabs, asks: asks,
                                 inspectors: regular.inspectors, sessionHits: [])
    }
}

// MARK: Agents start agents

extension SampleWorkspace {
    /// True only in debug builds started with `-SampleStarted` (any value): core-api holds Figma AS1's group (a lead
    /// and the three agents it started) and AS13's (a lead and four alike agents, three with a PR).
    static var launchesStarted: Bool {
        #if DEBUG
        LaunchArgument.string("SampleStarted") != nil
        #else
        false
        #endif
    }

    /// The tabs `-SampleStarted` shows PR pills on, with their numbers.
    static let startedPRs = ["au-2": 44437, "au-3": 38439, "au-4": 37353]

    static func startedSnapshot(_ regular: WorkspaceSnapshot) -> WorkspaceSnapshot {
        func tab(_ id: String, group: String?, title: String, kind: AgentKind, name: String, model: String?,
                 branch: String = "wt/login-fix", status: AgentStatus, detail: String, by: String? = nil,
                 task: String? = nil) -> TabItem {
            var item = TabItem(id: id, projectID: "core-api", groupID: group, title: title, kind: kind, agentName: name,
                               model: model, branch: branch, status: status, detail: detail,
                               last: "it is on the task it was given.", next: nil, lastSeen: "today 9:40")
            item.startedBy = by
            item.startedTask = task
            return item
        }
        let groups = [
            TabGroup(id: "login-fix", projectID: "core-api", name: "Login redirect fix", tint: .blue),
            TabGroup(id: "audit", projectID: "core-api", name: "Audit the three open PRs", tint: .purple),
        ]
        let started = [
            tab("as-p95", group: nil, title: "Add a p95 budget check to CI", kind: .claudeCode, name: "Claude 3",
                model: "Opus", branch: "main", status: .working, detail: "12m"),
            tab("as-npm", group: nil, title: "npm test --watch", kind: .shell, name: "Terminal", model: nil,
                branch: "main", status: .idle, detail: ""),
            // AS1: the lead and what it started.
            tab("as-lead", group: "login-fix", title: "Fix the login redirect", kind: .claudeCode, name: "Claude 4",
                model: "Opus", status: .working, detail: "6m"),
            tab("as-c7", group: "login-fix", title: "Review: security", kind: .codex, name: "Codex 2", model: "gpt-5.5",
                status: .done, detail: "2m ago", by: "as-lead", task: "Review the diff for security."),
            tab("as-c8", group: "login-fix", title: "Run e2e on Linux", kind: .claudeCode, name: "Claude 5",
                model: "Sonnet", status: .working, detail: "4m", by: "as-lead",
                task: "Run the e2e suite on Linux and report failures."),
            tab("as-c9", group: "login-fix", title: "Review: tests", kind: .openCode, name: "OpenCode 1", model: nil,
                status: .needsYou, detail: "1m", by: "as-lead", task: "Review the tests."),
            // AS13: nothing differs, so one line each; three opened a PR.
            tab("au-lead", group: "audit", title: "Audit the three open PRs", kind: .claudeCode, name: "Claude 6",
                model: "Opus", branch: "main", status: .working, detail: "18m"),
            tab("au-1", group: "audit", title: "Fix #48445 desktop idle updates", kind: .claudeCode, name: "Claude 7",
                model: "Opus", branch: "main", status: .working, detail: "3m", by: "au-lead",
                task: "Fix #48445 desktop idle updates"),
            tab("au-2", group: "audit", title: "Fix #44437 terminal browser open", kind: .claudeCode, name: "Claude 8",
                model: "Opus", branch: "main", status: .working, detail: "7m", by: "au-lead",
                task: "Fix #44437 terminal browser open"),
            tab("au-3", group: "audit", title: "Fix #38439 mobile voice input", kind: .claudeCode, name: "Claude 9",
                model: "Opus", branch: "main", status: .working, detail: "9m", by: "au-lead",
                task: "Fix #38439 mobile voice input"),
            tab("au-4", group: "audit", title: "Fix #37353 question shortcuts", kind: .claudeCode, name: "Claude 10",
                model: "Opus", branch: "main", status: .done, detail: "1m ago", by: "au-lead",
                task: "Fix #37353 question shortcuts"),
        ]
        let tabs = started + regular.tabs.filter { $0.projectID != "core-api" }
        return WorkspaceSnapshot(projects: regular.projects,
                                 groups: groups + regular.groups.filter { $0.projectID != "core-api" }, tabs: tabs,
                                 asks: regular.asks.filter { key, _ in tabs.contains { $0.id == key } },
                                 inspectors: regular.inspectors.merging(["as-lead": regular.inspectors["claude-1"],
                                                                         "au-lead": regular.inspectors["claude-1"]]
                                     .compactMapValues { $0 }) { a, _ in a },
                                 sessionHits: [])
    }
}
