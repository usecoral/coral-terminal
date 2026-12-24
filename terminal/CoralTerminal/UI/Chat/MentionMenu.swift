import Foundation

/// The `@` menu's two kinds (Figma AM1, AM2): agents and files, each its own section, one list to the arrow keys. Pure.
/// A bare `@` lists agents first, then files. Typing filters both, and the section with the best match goes first; a
/// tie keeps files first, as `@` was theirs before.
struct MentionMenu: Equatable {
    /// An agent that may be mentioned.
    struct Candidate: Equatable, Identifiable {
        var tab: TabItem
        /// The project it is in, for a row from another one.
        var project: String
        /// In the project of the chat that asks.
        var here: Bool

        var id: String { tab.id }
    }

    struct AgentRow: Equatable, Identifiable {
        var candidate: Candidate
        /// Offsets into the title of the letters that matched, for coral.
        var hits: [Int]

        var id: String { candidate.id }
    }

    enum Row: Equatable, Identifiable {
        case agent(AgentRow)
        /// "Show all 7", under the first few.
        case allAgents(Int)
        /// Agents can start agents is off: they can't message each other, and this opens the setting.
        case turnOn
        case file(FileMenu.Row)

        var id: String {
            switch self {
            case .agent(let row): "a:" + row.id
            case .allAgents: "all"
            case .turnOn: "on"
            case .file(let row): row.id
            }
        }
    }

    enum Kind: Equatable { case agents, files }

    struct Section: Equatable, Identifiable {
        var kind: Kind
        var rows: [Row]
        var matched: Int
        var total: Int
        var id: Kind { kind }
    }

    var sections: [Section]

    /// Agents can start agents is on: only then does the host carry a message between two agents.
    @MainActor static var isOn: Bool {
        #if DEBUG
        if LaunchArgument.integer("SampleMentionsOn") == 1 { return true }
        #endif
        return TerminalSettings.shared.agentsStartAgents
    }

    var rows: [Row] { sections.flatMap(\.rows) }

    /// Agents shown for a bare `@`, and while typing.
    static let few = 3
    static let most = 6

    /// nil: nothing to show. `files` is nil while the project's are being read, or when it has no folder.
    static func build(word: String, agents: [Candidate], files: FileMenu.Result?, expanded: Bool, isOn: Bool) -> MentionMenu? {
        let q = word.lowercased()
        var sections: [Section] = []
        let ranked = rank(q, agents)
        if !isOn {
            // Said once, on the bare @; while typing the files are what is looked for.
            if q.isEmpty, !agents.isEmpty {
                sections.append(Section(kind: .agents, rows: [.turnOn], matched: 0, total: 0))
            }
        } else if !ranked.isEmpty {
            let cap = q.isEmpty ? (expanded ? ranked.count : few) : most
            var rows = ranked.prefix(cap).map { Row.agent($0.row) }
            if q.isEmpty, ranked.count > cap { rows.append(.allAgents(ranked.count)) }
            sections.append(Section(kind: .agents, rows: rows, matched: q.isEmpty ? min(cap, ranked.count) : ranked.count,
                                    total: q.isEmpty ? ranked.count : agents.count))
        }
        if let files {
            let section = Section(kind: .files, rows: files.rows.map(Row.file), matched: files.matched, total: files.total)
            if !files.rows.isEmpty {
                let filesFirst = !q.isEmpty && (files.best ?? .max) <= (ranked.first?.score ?? .max)
                // With the setting off, the files stay first: Return adds one, as it always did.
                sections.insert(section, at: filesFirst || !isOn ? 0 : sections.count)
            } else if sections.isEmpty {
                // Nothing at all matches: "No file matches", as the menu always said.
                sections.append(section)
            }
        }
        return sections.isEmpty ? nil : MentionMenu(sections: sections)
    }

    /// The agents for `q` (lowercased), best match first, then this project's, then the most recent. A bare `@` lists
    /// only this project's.
    static func rank(_ q: String, _ agents: [Candidate]) -> [(row: AgentRow, score: Int)] {
        agents.compactMap { agent -> (row: AgentRow, score: Int)? in
            if q.isEmpty { return agent.here ? (AgentRow(candidate: agent, hits: []), 0) : nil }
            if let (score, hits) = FileMenu.match(q, name: agent.tab.title.lowercased()) {
                return (AgentRow(candidate: agent, hits: hits), score)
            }
            // "@codex" finds every Codex.
            let kind = agent.tab.agentName.lowercased()
            return kind.hasPrefix(q) || agent.tab.kind.displayName.lowercased().hasPrefix(q)
                ? (AgentRow(candidate: agent, hits: []), 2) : nil
        }
        .enumerated()
        .sorted { a, b in
            let (x, y) = (a.element, b.element)
            if x.score != y.score { return x.score < y.score }
            if x.row.candidate.here != y.row.candidate.here { return x.row.candidate.here }
            let (s, t) = (x.row.candidate.tab.since ?? .distantPast, y.row.candidate.tab.since ?? .distantPast)
            return s != t ? s > t : a.offset < b.offset
        }
        .map(\.element)
    }

    /// Where ⌘↓ or ⌘↑ goes from `index`: the next section's first row, or this one's first, then the one before.
    func jump(from index: Int, down: Bool) -> Int {
        var starts: [Int] = []
        var at = 0
        for section in sections {
            starts.append(at)
            at += section.rows.count
        }
        if down { return starts.first { $0 > index } ?? max(at - 1, 0) }
        return starts.last { $0 < index } ?? 0
    }

    /// Who may be mentioned from `me`: every other agent of the window Coral can type into, never a Terminal, one that
    /// handed its work off, or one of Coral's own (`hidden`).
    static func candidates(for me: TabItem, tabs: [TabItem], projects: [Project], hidden: Set<String> = []) -> [Candidate] {
        tabs.filter { tab in
            tab.id != me.id && tab.isAgent && tab.handedOffTo == nil && !hidden.contains(tab.id)
                && PartAsks.route(for: tab.kind) == .type
        }.map { tab in
            Candidate(tab: tab, project: projects.first { $0.id == tab.projectID }?.name ?? "", here: tab.projectID == me.projectID)
        }
    }
}
