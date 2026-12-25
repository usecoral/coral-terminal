import Foundation

// Agents start agents (docs/41 §4, Figma AS1, AS5 to AS7, AS11 to AS13): what the sidebar, the started strip, the
// inspector, the hover card and the stop sheet say about tabs an agent started. Pure, so each rule is tested without
// a window.

enum StartedRows {
    // MARK: Who started whom

    // A lead's tree is `AgentTrees.Lineage`'s: one rule for the sidebar, the stop sheet and the agents' acts. Build it
    // once per render and pass it in; the `tabs:` forms build their own.

    /// One row of a group, in the order the Groups view draws it.
    struct Placed: Equatable, Identifiable {
        let tab: TabItem
        /// The lead whose tree it is drawn under (indented, with a branch); nil for a row at the group's own level.
        let under: String?
        var id: String { tab.id }
    }

    /// A group's rows: each lead, then the tabs it started that are in the same group (grandchildren too, one level,
    /// in model order). Other members keep their order. A tab whose lead is outside the group has no branch: where a
    /// tab shows is not who it works for (Figma AS11, AS12).
    static func ordered(_ members: [TabItem]) -> [Placed] {
        let inGroup = Dictionary(members.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // The topmost tab of the group up a tab's chain of leads; nil when its own lead isn't in the group.
        func root(of tab: TabItem) -> String? {
            var seen: Set<String> = [tab.id]
            var top: String?
            var next = tab.startedBy
            while let id = next, let lead = inGroup[id] {
                // A loop in the links: no tree for any tab in it.
                if seen.contains(id) { return nil }
                seen.insert(id)
                top = id
                next = lead.startedBy
            }
            return top
        }
        let roots = Dictionary(members.compactMap { tab in root(of: tab).map { (tab.id, $0) } },
                               uniquingKeysWith: { a, _ in a })
        var out: [Placed] = []
        for tab in members where roots[tab.id] == nil {
            out.append(Placed(tab: tab, under: nil))
            for child in members where roots[child.id] == tab.id {
                out.append(Placed(tab: child, under: tab.id))
            }
        }
        return out
    }

    /// The trees `ordered` drew: each lead with its rows under it, for the sidebar's lines.
    static func trees(_ placed: [Placed]) -> [(lead: String, children: [String])] {
        var out: [(lead: String, children: [String])] = []
        for row in placed {
            guard let lead = row.under else { continue }
            if out.last?.lead == lead {
                out[out.count - 1].children.append(row.id)
            } else {
                out.append((lead, [row.id]))
            }
        }
        return out
    }

    // MARK: The row's second line

    /// What a row says under its title.
    enum Line: Equatable {
        /// Today's line (`TabItem.rowLine`): a loose tab, or a group of one with nothing to wait on.
        case plain
        /// Nothing differs and nothing asks: title, PR pill and ring on one line (Figma AS13).
        case one
        /// What differs, then the state words ("Codex 2 · gpt-5.5 · done").
        case words(String)
    }

    /// The tabs of `leadID`'s tree that are still at work (working or waiting for you).
    static func busy(in leadID: String, lineage: AgentTrees.Lineage) -> [TabItem] {
        lineage.tree(of: leadID).filter { $0.isAgent && ($0.status == .working || $0.status == .needsYou) }
    }

    static func busy(in leadID: String, tabs: [TabItem]) -> [TabItem] { busy(in: leadID, lineage: AgentTrees.Lineage(tabs)) }

    /// "waiting on 2": a working lead with tabs of its tree still at work. An approximation: the host knows the open
    /// waits per caller, the window doesn't yet, so a working lead counts as waiting on whatever of its tree is busy.
    static func waiting(_ tab: TabItem, lineage: AgentTrees.Lineage) -> Int {
        guard tab.isAgent, tab.status == .working else { return 0 }
        return busy(in: tab.id, lineage: lineage).count
    }

    static func waiting(_ tab: TabItem, tabs: [TabItem]) -> Int { waiting(tab, lineage: AgentTrees.Lineage(tabs)) }

    /// The state words a row ends with: "working", "needs you", "waiting on 2", a shell's detail.
    static func stateWords(_ tab: TabItem, waiting: Int) -> String {
        guard tab.isAgent else { return tab.detail.isEmpty ? tab.agentName : tab.detail }
        if tab.handedOffTo != nil { return "handed off" }
        if tab.handingOff, tab.status != .needsYou { return "handing off" }
        if waiting > 0 { return "waiting on \(waiting)" }
        switch tab.status {
        case .needsYou: return "needs you"
        case .working: return "working"
        case .done: return "done"
        case .idle: return tab.noHooks ? "no hooks" : "idle"
        }
    }

    /// The row's second line (G7). `members`: the tab's group's shown tabs, nil for a loose tab. `tabs`: every tab in
    /// the window, for "waiting on". The machine is nil on this Mac (K12 brings the others).
    /// `lineage`: built once for the render from `tabs`; nil builds one here.
    static func line(for tab: TabItem, members: [TabItem]?, tabs: [TabItem], lineage: AgentTrees.Lineage? = nil,
                     project: (TabItem) -> String) -> Line {
        let waiting = waiting(tab, lineage: lineage ?? AgentTrees.Lineage(tabs))
        // Only a group that holds an agent's tree drops what its rows share: the person's own groups keep today's
        // line, so a branch they filed by never disappears from their rows.
        let fields = members.flatMap { group -> [DiffField]? in
            let ids = Set(group.map(\.id))
            guard group.contains(where: { $0.startedBy.map(ids.contains) ?? false }) else { return nil }
            return GroupDiff.fields(for: tab, members: group, machine: { _ in nil }, project: project)
        }
        guard let fields else {
            // Loose, or a group of one: today's line, unless it waits on tabs it started.
            return waiting > 0 ? .words("\(tab.shortName) · \(stateWords(tab, waiting: waiting))") : .plain
        }
        let state = stateWords(tab, waiting: waiting)
        let plainState = tab.isAgent && waiting == 0 && tab.handedOffTo == nil && !tab.handingOff
            && (tab.status == .working || tab.status == .done || (tab.status == .idle && !tab.noHooks))
        if fields.isEmpty {
            if plainState { return .one }
            // Needs you (amber) and the rest name the agent, as today's words do.
            return .words(tab.isAgent ? "\(tab.shortName) · \(state)" : state)
        }
        let shown = fields.map(text)
        // A shell's agent field is "Terminal" and so is its detail with none: said once.
        let words = shown.last == state ? shown : shown + [state]
        return .words(words.joined(separator: " · "))
    }

    static func text(_ field: DiffField) -> String {
        switch field {
        case .agent(let v), .model(let v), .machine(let v), .branch(let v), .project(let v): v
        }
    }

    /// All by state and All as one list: "from Search p95" for a tab whose lead is open, else nil (the project's name
    /// stays).
    static func from(_ tab: TabItem, tabs: [TabItem]) -> String? {
        guard let lead = tab.startedBy, let tab = tabs.first(where: { $0.id == lead }) else { return nil }
        return "from \(tab.otherName)"
    }

    /// VoiceOver's ", started by Search p95" after a started row's words.
    static func spokenStartedBy(_ tab: TabItem, tabs: [TabItem], remembered: String? = nil) -> String? {
        guard let lead = tab.startedBy else { return nil }
        guard let name = tabs.first(where: { $0.id == lead })?.otherName ?? remembered else { return nil }
        return "started by \(name)"
    }

    // MARK: PR pill

    /// The number the row's pill shows: what the tab's transcript found, unless a mod's mark already shows a pull
    /// request (one pill, never two).
    static func pill(found: Int?, markLabel: String?) -> Int? {
        guard let found else { return nil }
        if let markLabel, marksPR(markLabel) { return nil }
        return found
    }

    /// A mark that names a pull request: "PR #42", "#42", "PR 42".
    static func marksPR(_ label: String) -> Bool {
        label.range(of: #"(?i)(\bPR\s*#?\d+)|(#\d+)"#, options: .regularExpression) != nil
    }

    // MARK: The started strip and the inspector

    struct Chip: Equatable, Identifiable {
        let id: String
        let name: String
        let status: AgentStatus
        let words: String
        let pr: Int?

        /// "Latency badge · done", "Fix auth · working · PR 44437".
        var text: String { [name, words, pr.map { "PR \($0)" }].compactMap { $0 }.joined(separator: " · ") }
        var spoken: String { [name, words, pr.map { "pull request \($0)" }].compactMap { $0 }.joined(separator: " ") }
    }

    /// One chip per tab the lead started itself, in order.
    static func chips(of leadID: String, in tabs: [TabItem], pr: (String) -> Int? = { _ in nil }) -> [Chip] {
        AgentGroups.started(by: leadID, in: tabs).map { tab in
            Chip(id: tab.id, name: tab.otherName, status: tab.status, words: stateWords(tab, waiting: 0), pr: pr(tab.id))
        }
    }

    /// The strip shows the first `limit` chips and "+N" for the rest.
    static func visible(_ chips: [Chip], limit: Int = 5) -> (shown: [Chip], more: Int) {
        (Array(chips.prefix(limit)), max(chips.count - limit, 0))
    }

    /// "Started 3: Latency badge done, Fix auth working, Bump SDK needs you".
    static func spoken(_ chips: [Chip]) -> String {
        "Started \(chips.count): " + chips.map(\.spoken).joined(separator: ", ")
    }

    // MARK: Hover card (Figma AS6)

    struct Hover: Equatable {
        /// "Started by Search p95 · 4 min ago", "Started by Search p95 (closed)".
        var startedBy: String?
        /// `Task: "Run the e2e suite"`; the card cuts it at 2 lines.
        var task: String?
        /// "Its last reply goes back to Search p95." while the lead works.
        var goesBack: String?
    }

    /// nil for a tab no agent started. `seen`: when this window first saw the tab, if it saw it start; `remembered`:
    /// the lead's name from when it was open. "Goes back" is an approximation: a working lead is taken as waiting on
    /// it (the host knows the open waits; the window doesn't yet).
    static func hover(_ tab: TabItem, tabs: [TabItem], seen: Date?, remembered: String?, now: Date) -> Hover? {
        guard let leadID = tab.startedBy else { return nil }
        let lead = tabs.first { $0.id == leadID }
        var out = Hover()
        if let lead {
            out.startedBy = (["Started by \(lead.otherName)"] + [seen.map { ago($0, now: now) }].compactMap { $0 })
                .joined(separator: " · ")
            if lead.status == .working { out.goesBack = "Its last reply goes back to \(lead.otherName)." }
        } else if let remembered {
            out.startedBy = "Started by \(remembered) (closed)"
        }
        if let task = tab.startedTask?.trimmingCharacters(in: .whitespacesAndNewlines), !task.isEmpty {
            out.task = "Task: \"\(task)\""
        }
        return out
    }

    /// "just now", "4 min ago", "2 h ago", "3 d ago".
    static func ago(_ date: Date, now: Date) -> String {
        let seconds = max(now.timeIntervalSince(date), 0)
        switch seconds {
        case ..<60: return "just now"
        case ..<3600: return "\(Int(seconds / 60)) min ago"
        case ..<86_400: return "\(Int(seconds / 3600)) h ago"
        default: return "\(Int(seconds / 86_400)) d ago"
        }
    }

    // MARK: Stop sheet (Figma AS7)

    struct StopAsk: Equatable {
        let title: String
        let message: String
        let only: String
        let all: String
        /// The tabs the all button stops (or closes) besides the lead, in tree order.
        let tree: [String]
        /// Whether the all button is the default (↵): only when closing a tree where nothing still works.
        var allIsDefault = false
    }

    /// The sheet for stopping a lead whose tree still works (nil when nothing it started is at work), or for closing a
    /// lead with any tab it started still open (nil when none is): those close with it or stay.
    static func stopAsk(lead: TabItem, tabs: [TabItem], closing: Bool) -> StopAsk? {
        let lineage = AgentTrees.Lineage(tabs)
        let busy = busy(in: lead.id, lineage: lineage)
        let name = lead.otherName, only = "Only \(lead.shortName)"
        let still = busy.isEmpty ? nil : {
            let titles = busy.map { plain($0.title) }
            let list = switch titles.count {
            case 1: titles[0]
            default: titles.dropLast().joined(separator: ", ") + " and " + titles[titles.count - 1]
            }
            return "\(list) \(titles.count == 1 ? "is" : "are") still working."
        }()
        if closing {
            let tree = lineage.tree(of: lead.id)
            guard !tree.isEmpty else { return nil }
            let message = still.map { "\($0) Closing stops \(busy.count == 1 ? "it" : "them")." }
                ?? (tree.count == 1 ? "It's done." : "All \(tree.count) are done.")
            return StopAsk(title: "Close \(name) and the \(tree.count) it started?", message: message,
                           only: only, all: "Close all \(tree.count + 1)", tree: tree.map(\.id),
                           allIsDefault: busy.isEmpty)
        }
        guard let still else { return nil }
        return StopAsk(title: "Stop \(name) and the \(busy.count) it started?", message: still, only: only,
                       all: "Stop all \(busy.count + 1)", tree: busy.map(\.id))
    }

    /// One plain line of at most 40 characters: a title can come from a program.
    private static func plain(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 40 ? String(trimmed.prefix(39)) + "…" : trimmed
    }
}
