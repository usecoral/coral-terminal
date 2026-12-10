import Foundation

// Agents start agents (docs/41 §4): where a started tab goes, what a group row says, and the pull request a
// started agent opened. Pure, so each rule is tested without a window.

/// Where a tab an agent started goes in the sidebar.
enum StartedPlacement: Equatable {
    /// The lead is in a group: join it, after the lead's last started tab that is still in it (or after the lead).
    case intoGroup(groupID: String, after: String)
    /// The lead is loose: make a group named from its title and put the lead and the new tab in it.
    case newGroup(name: String, lead: String)
    /// The lead is loose and the person chose "Keep loose": right after the lead's last loose started tab (or the lead).
    case afterLead(String)
}

enum AgentGroups {
    /// `tabs`: the lead's project's tabs in sidebar order.
    static func placement(lead: TabItem, tabs: [TabItem], keepLoose: Bool) -> StartedPlacement {
        let children = started(by: lead.id, in: tabs)
        if let group = lead.groupID {
            // A child the person dragged to another group doesn't count: the new tab joins the lead's own group.
            let anchor = children.last { $0.groupID == group }?.id ?? lead.id
            return .intoGroup(groupID: group, after: anchor)
        }
        if keepLoose {
            // Only loose children count: `after` is honored for a tab among the same loose tabs.
            return .afterLead(children.last { $0.groupID == nil }?.id ?? lead.id)
        }
        return .newGroup(name: groupName(fromTitle: lead.title), lead: lead.id)
    }

    /// A group name from a title: trimmed, one line, at most 40 characters (cut at a word boundary when one is within
    /// the last 12, then "…"). Counted in characters, so an emoji is one. Empty gives "Agents".
    static func groupName(fromTitle title: String) -> String {
        let first = title.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let line = first.trimmingCharacters(in: .whitespaces)
        if line.isEmpty { return "Agents" }
        let limit = 40
        guard line.count > limit else { return line }
        // Room for the "…" inside the limit.
        let head = Array(line.prefix(limit - 1))
        var cut = head.count
        let nextIsSpace = line[line.index(line.startIndex, offsetBy: head.count)].isWhitespace
        if !nextIsSpace, let space = head.lastIndex(where: \.isWhitespace), space >= head.count - 12 { cut = space }
        let text = String(head[..<cut]).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? "Agents" : text + "…"
    }

    /// The tabs this lead started, in order, among `tabs`.
    static func started(by leadID: String, in tabs: [TabItem]) -> [TabItem] {
        tabs.filter { $0.startedBy == leadID }
    }
}

/// One thing that varies in a group, with the value to show.
enum DiffField: Equatable { case agent(String), model(String), machine(String), branch(String), project(String) }

/// "Only what differs" (G7): a group's row shows the fields that vary across its members.
enum GroupDiff {
    /// nil when the group has one tab (the row keeps today's line). Else the fields of `tab` whose value is not the
    /// same across all `members`, in the order agent, model, machine, branch, project; [] when nothing differs.
    /// A tab with no model, no branch, or on this Mac (machine nil) shows nothing for that field, though it still
    /// counts as a different value for the others.
    static func fields(for tab: TabItem, members: [TabItem], machine: (TabItem) -> String?,
                       project: (TabItem) -> String) -> [DiffField]? {
        guard members.count > 1 else { return nil }
        func varies<V: Hashable>(_ value: (TabItem) -> V) -> Bool { Set(members.map(value)).count > 1 }
        var out: [DiffField] = []
        if varies(\.kind) { out.append(.agent(tab.agentName)) }
        if varies(\.model), let model = tab.model, !model.isEmpty { out.append(.model(model)) }
        if varies(machine), let name = machine(tab) { out.append(.machine(name)) }
        if varies(\.branch), !tab.branch.isEmpty { out.append(.branch(tab.branch)) }
        let home = project(tab)
        if varies(project), !home.isEmpty { out.append(.project(home)) }
        return out
    }
}

/// The pull request an agent opened, read from its own words (a `gh pr create` result).
enum PRLink {
    private static let pattern = try? NSRegularExpression(
        pattern: #"https://github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)/pull/([0-9]{1,9})(?![0-9])"#)

    /// The last GitHub pull request URL in `text`: https://github.com/<owner>/<repo>/pull/<n>. A longer number, another
    /// host, or a tail such as `/files` or `#discussion` doesn't change what is found.
    static func last(in text: String) -> (owner: String, repo: String, number: Int)? {
        let whole = NSRange(text.startIndex..., in: text)
        guard let match = pattern?.matches(in: text, range: whole).last,
              let owner = Range(match.range(at: 1), in: text), let repo = Range(match.range(at: 2), in: text),
              let number = Range(match.range(at: 3), in: text).flatMap({ Int(text[$0]) }) else { return nil }
        return (String(text[owner]), String(text[repo]), number)
    }
}
