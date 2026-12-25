import Foundation

/// One column of the permissions grid (I2, Figma C2): an open tab of the project, or the New agents default.
struct PermissionsColumn: Identifiable, Equatable {
    /// The tab's id, or `PermissionsPageModel.newAgentsID`.
    var id: String
    var column: PermissionColumn
    /// The tab's kind; nil for New agents.
    var kind: AgentKind?
    /// "Claude 1", "bench", "New agents".
    var name: String
    /// The tab's task, "zsh" for a shell, "the default".
    var subtitle: String

    var isShell: Bool { kind == .shell }
    var isNewAgents: Bool { kind == nil }
}

/// One action row: an action, or a few that a sample shows as one ("List tables and migrations").
struct PermissionsActionRow: Identifiable, Equatable {
    /// The actions' own names, as the server gives them.
    var names: [String]
    /// The plain words a sample gives it; nil shows the raw name instead.
    var title: String?
    var production: Bool
    /// Every one of its actions says it only reads.
    var readOnly: Bool

    var id: String { names.joined(separator: "+") }
}

/// A sample's plain words for some of a server's actions.
struct ActionLabel: Equatable, Sendable {
    var names: [String]
    var title: String
    var production: Bool = false
}

/// A checkbox's look: every action of its row checked, none, or some (a combined or folded row).
enum CheckState: Equatable {
    case on, off, mixed
}

/// Where Refresh or List actions stands for one tool.
enum RefreshPhase: Equatable, Sendable {
    case idle, running, failed
}

/// What a tool's title row and grid show about its action list.
enum ToolListStatus: Equatable {
    /// A list is in: "Listed from ...", Refresh.
    case listed
    /// Refresh or List actions is running.
    case refreshing
    /// The last try failed: "Couldn't list them", Refresh stays.
    case failed
    /// Approved but never listed: "Not listed yet", List.
    case notListed
    /// Not approved in this project and never listed: the ask row (C2c).
    case ask
    /// The server answered that it needs a login first.
    case needsLogin
}

/// One line under the grid: a tag, then whose and what it means.
struct LegendLine: Equatable {
    enum Tag: Equatable {
        case strength(PermissionStrength)
        case nextStart
        /// A rule the person can't change (F.8): a lock and who set it.
        case locked(RuleSource)
    }

    var tag: Tag
    var text: String
}

/// The permissions page's logic, apart from SwiftUI: which columns and rows show, in what order, what each
/// cell's state is and what the lines around the grid say.
enum PermissionsPageModel {
    static let newAgentsID = "new-agents"
    /// More read-only rows than this fold, leaving `foldedShown` of them.
    static let foldAbove = 6
    static let foldedShown = 3

    // MARK: Columns

    /// Each open tab whose kind can use the item, in sidebar order (terminals only for a login), then New
    /// agents. For a secret every tab, agents and terminals: each starts from the terminal settings, and a
    /// removed one still shows who had it.
    static func columns(item: ConnectionItem, tabs: [TabItem]) -> [PermissionsColumn] {
        let able = tabs.filter { tab in
            item.kind == .secret || (item.agents.contains(tab.kind) && (tab.isAgent || item.kind == .login))
        }
        return able.map { tab in
            PermissionsColumn(id: tab.id, column: .agent(tab.id), kind: tab.kind, name: shortName(tab),
                              subtitle: tab.isAgent ? tab.title : tab.agentName)
        } + [PermissionsColumn(id: newAgentsID, column: .newAgents, kind: nil, name: "New agents",
                               subtitle: "the default")]
    }

    /// An agent's name ("Claude"); a shell's command, its title's first word ("bench").
    static func shortName(_ tab: TabItem) -> String {
        guard !tab.isAgent else { return tab.shortName }
        return tab.title.split(separator: " ").first.map(String.init) ?? tab.agentName
    }

    // MARK: Switches

    /// What the page's main switch turns: the tool by its config name, the login by its command, the secret by
    /// its variable name.
    static func mainTarget(_ item: ConnectionItem) -> PermissionTarget {
        switch item.kind {
        case .login: .cli(cliName(item))
        case .tool: .tool(item.name)
        case .secret: .secret(item.name)
        }
    }

    /// "gh", "vercel": a login's command, from its id ("login:vercel").
    static func cliName(_ item: ConnectionItem) -> String {
        item.id.hasPrefix("login:") ? String(item.id.dropFirst("login:".count)) : item.name.lowercased()
    }

    /// A row's checkbox for one column's rules. The tool's switch doesn't change it: off only locks it.
    static func checkState(_ rules: PermissionRules, server: String, names: [String]) -> CheckState {
        let checked = names.filter { rules.isActionChecked(server: server, action: $0) }.count
        if checked == names.count { return .on }
        return checked == 0 ? .off : .mixed
    }

    /// A row's checkbox with every source merged (F.8): an action a source the person can't change turned off
    /// shows unchecked.
    static func checkState(_ effective: EffectiveRules, server: String, names: [String]) -> CheckState {
        let checked = names.filter {
            effective.rules.isActionChecked(server: server, action: $0)
                && effective.lockedBy(.action(server: server, name: $0)) == nil
        }.count
        if checked == names.count { return .on }
        return checked == 0 ? .off : .mixed
    }

    /// The source that locks every one of these switches, or nil when any of them is the person's to flip.
    static func lockedBy(_ effective: EffectiveRules, targets: [PermissionTarget]) -> RuleSource? {
        let sources = targets.map { effective.lockedBy($0) }
        guard !sources.isEmpty, sources.allSatisfy({ $0 != nil }) else { return nil }
        return RuleSource.strongest(sources.compactMap { $0 })
    }

    /// What a click on a row's checkbox sets the person's own actions in it to: off when every one the person
    /// can change is checked, else on. Actions a source locked count for neither, so a row with some locked
    /// still turns the rest off.
    static func checkboxTurnsOn(_ effective: EffectiveRules, server: String, names: [String]) -> Bool {
        let own = names.filter { effective.lockedBy(.action(server: server, name: $0)) == nil }
        return !own.allSatisfy { effective.rules.isActionChecked(server: server, action: $0) }
    }

    /// Under a locked control: "Set by your company".
    static func lockText(_ source: RuleSource) -> String {
        source == .project ? "Set by this project" : "Set by your company"
    }

    /// The legend's tag for a lock: "Your company".
    static func lockTag(_ source: RuleSource) -> String {
        source == .project ? "This project" : "Your company"
    }

    /// The legend line for what is locked on this page: "Run any SQL is off for every agent on this Mac. Only your
    /// company can turn it on." `names`: the locked rows' titles, in page order. Everything off (a company file
    /// Coral can't read) says so instead. Nil when nothing is locked.
    static func lockedLine(names: [String], source: RuleSource?, everything: Bool) -> LegendLine? {
        if everything {
            return LegendLine(tag: .locked(.managed),
                              text: "Coral can't read your company's settings, so everything is off until they're fixed.")
        }
        guard let source, !names.isEmpty else { return nil }
        let who = source == .project ? "this project's rules file" : "your company"
        let verb = names.count == 1 ? "is" : "are"
        let scope = source == .project ? "in this project" : "on this Mac"
        return LegendLine(tag: .locked(source),
                          text: "\(ConnectionWords.list(names)) \(verb) off for every agent \(scope). Only \(who) can turn \(names.count == 1 ? "it" : "them") on.")
    }

    /// Whether a column's checkboxes take clicks: its "Can use" switch is on, in every source.
    static func actionsEnabled(_ rules: EffectiveRules, server: String) -> Bool {
        rules.allows(.tool(server))
    }

    /// Whether a column's "Can use" switch takes clicks: not for a shell, which Coral can't stop.
    static func mainEnabled(_ column: PermissionsColumn) -> Bool {
        !column.isShell
    }

    /// The strength tag under a login's or a secret's switch: "Partial" for agents, "None" for terminals, none
    /// for New agents.
    static func strength(_ item: ConnectionItem, column: PermissionsColumn) -> PermissionStrength? {
        guard let kind = column.kind else { return nil }
        return PermissionStrength.of(mainTarget(item), kind: kind)
    }

    // MARK: Rows

    /// The rows for a list: a sample's labelled groups first in their order, then every other action, one row
    /// each in the list's order; then the actions not marked read-only before the read-only ones, Production
    /// first of all.
    static func rows(_ actions: [ToolAction], labels: [ActionLabel] = []) -> [PermissionsActionRow] {
        let byName = Dictionary(actions.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var used = Set<String>()
        var rows: [PermissionsActionRow] = []
        for label in labels {
            let names = label.names.filter { byName[$0] != nil && !used.contains($0) }
            guard !names.isEmpty else { continue }
            used.formUnion(names)
            rows.append(PermissionsActionRow(names: names, title: label.title, production: label.production,
                                             readOnly: names.allSatisfy { byName[$0]?.readOnly == true }))
        }
        for action in actions where !used.contains(action.name) {
            used.insert(action.name)
            rows.append(PermissionsActionRow(names: [action.name], title: nil, production: false,
                                             readOnly: action.readOnly == true))
        }
        func rank(_ row: PermissionsActionRow) -> Int { row.production ? 0 : row.readOnly ? 2 : 1 }
        return rows.enumerated().sorted { a, b in
            rank(a.element) != rank(b.element) ? rank(a.element) < rank(b.element) : a.offset < b.offset
        }.map(\.element)
    }

    /// What shows and what folds into "<N> more read-only actions": with more than six read-only rows and the
    /// fold closed, the first three of them show.
    static func fold(_ rows: [PermissionsActionRow], open: Bool)
        -> (shown: [PermissionsActionRow], folded: [PermissionsActionRow]) {
        let readOnly = rows.filter(\.readOnly)
        guard !open, readOnly.count > foldAbove else { return (rows, []) }
        let kept = Set(readOnly.prefix(foldedShown).map(\.id))
        let folded = readOnly.filter { !kept.contains($0.id) }
        let foldedIDs = Set(folded.map(\.id))
        return (rows.filter { !foldedIDs.contains($0.id) }, folded)
    }

    // MARK: Words

    /// "Connected tool (MCP) · Claude Code and Codex · 29 actions"; "Login on this Mac · vercel · team core".
    static func subtitle(_ item: ConnectionItem, rowCount: Int?) -> String {
        if item.kind == .secret { return secretSubtitle(item) }
        guard item.kind == .tool else { return "Login on this Mac · \(item.source)" }
        let count = rowCount.map { $0 == 1 ? "1 action" : "\($0) actions" } ?? "actions not listed yet"
        return "Connected tool (MCP) · \(ConnectionWords.kindNames(item.agents)) · \(count)"
    }

    // MARK: Secrets

    /// "Secret in your terminal settings · OpenCode can log in with it"; "... · removed" once Coral removed it.
    static func secretSubtitle(_ item: ConnectionItem) -> String {
        let base = "Secret in your terminal settings"
        if item.removed { return base + " · removed" }
        let logins = ConnectionWords.secretLogins(item.name)
        return logins.isEmpty ? base : base + " · \(ConnectionWords.list(logins)) can log in with it"
    }

    /// C2f's line: who stops working without it, then that Coral keeps a copy.
    static func removeLine(_ name: String) -> String {
        let copy = "Coral keeps a copy for 7 days, so you can put it back."
        return ConnectionWords.stopsWorking(name).map { "\($0) \(copy)" } ?? copy
    }

    /// C2e's line.
    static let replaceLine = "Coral writes the new value into your terminal settings and keeps a copy of the old file for 7 days. Agents and terminals get it when they start again."

    /// C2g's banner.
    static let removedBanner = "Removed from your terminal settings. New agents and terminals start without it."

    /// "Listed from Claude's last session, 2 h ago", "Listed by Codex just now". `agentName` names the agent
    /// whose session it came from, when Coral knows it.
    static func listedLine(_ list: ToolList, agentName: String?, now: Date) -> String {
        let when = relative(list.date, now: now)
        switch list.source {
        case .claudeSession: return "Listed from \(agentName ?? "Claude Code")'s last session, \(when)"
        case .copilotCache: return "Listed from \(agentName ?? "Copilot")'s last session, \(when)"
        case .claudeRefresh: return "Listed by Claude Code \(when)"
        case .codexRefresh: return "Listed by Codex \(when)"
        }
    }

    /// Who answered for a list: the agent whose session or refresh it came from.
    static func lister(_ source: ToolList.Source) -> AgentKind {
        switch source {
        case .claudeSession, .claudeRefresh: .claudeCode
        case .copilotCache: .copilot
        case .codexRefresh: .codex
        }
    }

    /// "just now", "5 min ago", "2 h ago", "yesterday", "3 days ago".
    static func relative(_ date: Date, now: Date) -> String {
        let seconds = max(now.timeIntervalSince(date), 0)
        switch seconds {
        case ..<60: return "just now"
        case ..<3600: return "\(Int(seconds / 60)) min ago"
        case ..<86_400: return "\(Int(seconds / 3600)) h ago"
        case ..<172_800: return "yesterday"
        default: return "\(Int(seconds / 86_400)) days ago"
        }
    }

    /// Where a tool's list stands. A list in hand wins over an ask; a tool not approved here asks before Coral
    /// starts it, unless the user said Not now.
    static func status(list: ToolList?, approved: Bool, askDismissed: Bool, phase: RefreshPhase) -> ToolListStatus {
        if phase == .running { return .refreshing }
        if phase == .failed { return .failed }
        if let list { return list.needsLogin ? .needsLogin : .listed }
        return approved || askDismissed ? .notListed : .ask
    }

    /// "Claude 1, Claude 2 and Codex 4"; names that share one word read "Codex 1, 2 and 4", numbers in order.
    static func names(_ names: [String]) -> String {
        let parts = names.map { name -> (head: String, number: String)? in
            let words = name.split(separator: " ")
            guard words.count > 1, let last = words.last, Int(last) != nil else { return nil }
            return (words.dropLast().joined(separator: " "), String(last))
        }
        if names.count > 1, let first = parts.first ?? nil,
           parts.allSatisfy({ $0?.head == first.head }) {
            let numbers = parts.compactMap { $0?.number }.sorted { Int($0)! < Int($1)! }
            return "\(first.head) " + ConnectionWords.list(numbers)
        }
        return ConnectionWords.list(names)
    }

    /// The lines under the grid: one per strength the columns have, then "next start" for columns where a
    /// switch holds only once Coral starts the agent again, then "None" for columns where nothing Coral has holds
    /// it. `unguarded`: the waiting columns Coral didn't start, or started without its guard; the others wait
    /// because they started with the switch off. A column Coral can't stop leaves the strength lines. New agents
    /// isn't named: nothing runs there yet.
    static func legend(_ item: ConnectionItem, columns: [PermissionsColumn], waiting: Set<String>,
                       unguarded: Set<String> = [], unenforced: Set<String> = []) -> [LegendLine] {
        let running = columns.filter { !$0.isNewAgents }
        var lines: [LegendLine] = []
        // A line about one tab: its title when another column has its name too.
        func own(_ column: PermissionsColumn) -> String {
            running.filter { $0.name == column.name }.count > 1 && !column.isShell ? column.subtitle : column.name
        }
        for strength in [PermissionStrength.strong, .partial, .none] {
            // Strength goes by kind, so two Claude columns are one name here.
            var names: [String] = []
            for column in running where self.strength(item, column: column) == strength && !unenforced.contains(column.id)
                && !names.contains(column.name) { names.append(column.name) }
            guard !names.isEmpty else { continue }
            let who = self.names(names)
            let text: String
            switch strength {
            case .strong: text = "\(who) \(names.count == 1 ? "refuses" : "refuse") an unchecked action, right away."
            case .partial where item.kind == .secret:
                text = names.count == 1
                    ? "\(who): Coral starts this agent without it, but its own terminal can load it again."
                    : "\(who): Coral starts them without it, but their own terminal can load it again."
            case .partial:
                text = "\(who): Coral stops the \(cliName(item)) command. An agent could still run it another way or read the login file."
            case .none where item.kind == .secret:
                text = "\(who): a plain terminal loads it itself."
            case .none: text = "\(who): Coral can't stop a plain terminal. Full isolation comes later, with Guard."
            }
            lines.append(LegendLine(tag: .strength(strength), text: text))
        }
        let late = running.filter { waiting.contains($0.id) }
        let outside = late.filter { unguarded.contains($0.id) }.map(own)
        if !outside.isEmpty {
            lines.append(LegendLine(tag: .nextStart, text: "\(names(outside)): started outside Coral or without its guard, so this applies when Coral starts it again."))
        }
        let hidden = late.filter { !unguarded.contains($0.id) }.map(own)
        if !hidden.isEmpty {
            lines.append(LegendLine(tag: .nextStart, text: "\(names(hidden)): it started with this off, so turning it back on applies when Coral starts it again."))
        }
        let stuck = running.filter { unenforced.contains($0.id) && !$0.isShell }.map(own)
        if !stuck.isEmpty {
            lines.append(LegendLine(tag: .strength(.none), text: "\(names(stuck)): Coral can't stop this one for this agent."))
        }
        return lines
    }

    /// The tools footer shows when anything on the page says Production.
    static func showsProduction(_ item: ConnectionItem, rows: [PermissionsActionRow]) -> Bool {
        item.flag == .production || rows.contains(where: \.production)
    }
}
