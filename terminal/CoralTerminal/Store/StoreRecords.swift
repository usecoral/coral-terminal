import Foundation
import GRDB

/// What every record in the terminal's database shares: times are stored as REAL seconds since 1970.
protocol StoreRecord: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {}

extension StoreRecord {
    static func databaseDateDecodingStrategy(for column: String) -> DatabaseDateDecodingStrategy {
        .timeIntervalSince1970
    }

    static func databaseDateEncodingStrategy(for column: String) -> DatabaseDateEncodingStrategy {
        .timeIntervalSince1970
    }
}

/// One project: a folder the sidebar shows, with its color and place in the list.
struct ProjectRecord: StoreRecord {
    static let databaseTableName = "project"

    var id: String
    /// Absolute, links resolved. One project per folder.
    var folder: String
    var name: String
    /// 0xRRGGBB.
    var color: Int
    var pinned: Bool
    var position: Int
    var created: Date

    enum CodingKeys: String, CodingKey {
        case id, folder, name, color, pinned, position, created
    }
}

/// One tab group inside a project. The table is `tab_group` because `group` is an SQL word.
struct GroupRecord: StoreRecord {
    static let databaseTableName = "tab_group"

    var id: String
    var projectID: String
    var name: String
    /// A `GroupTint` raw value.
    var tint: String
    var position: Int

    enum CodingKeys: String, CodingKey {
        case id, name, tint, position
        case projectID = "project_id"
    }
}

/// One tab: a plain shell or an agent, loose in its project or inside a group.
struct TabRecord: StoreRecord {
    static let databaseTableName = "tab"

    /// What runs in the tab.
    enum Kind: String, Codable, Sendable {
        case shell, agent
    }

    var id: String
    var projectID: String
    /// Nil: a loose tab.
    var groupID: String?
    var position: Int
    var title: String
    var kind: Kind
    /// An `AgentKind` raw value; nil for shells.
    var agentKind: String?
    var sessionID: String?
    var transcriptPath: String?
    var cwd: String
    var branch: String?
    var worktree: String?
    var pinned: Bool
    var created: Date
    var lastSeen: Date
    /// "Claude 2"; nil for shells and for rows written before `tab_restore`.
    var agentName: String? = nil
    /// The model as the row shows it ("Opus") and the id the start used; nil is Default.
    var model: String? = nil
    var modelID: String? = nil
    /// The repo `worktree` was made from, so closing the tab can offer to remove it.
    var worktreeRepo: String? = nil
    /// An agent's state as the row last showed it (an `AgentStatus` raw value) and when it began, so Restore after
    /// restart can say "still waiting for you" or "done 9 min before the restart" (T4.2). Nil for shells.
    var state: String? = nil
    var stateSince: Date? = nil
    /// The terminal's text over Settings' size, in points (⌘+ ⌘−); nil is Actual Size.
    var textStep: Int? = nil
    /// The id of the agent tab that started this one, its task (first 2,000 characters), the tab a Hand off continued,
    /// and when it was put away. Not links: the other tab may be gone.
    var startedBy: String? = nil
    var startedTask: String? = nil
    var continuedFrom: String? = nil
    var putAwayAt: Date? = nil
    /// The agent run a started tab began with (`TabItem.startedRun`).
    var startedRun: String? = nil
    /// AS9: when a snoozed tab comes back (`Date.distantFuture`: when woken), Keep in the list, and when something last
    /// happened on the tab, for the idle rule.
    var snoozedUntil: Date? = nil
    var keepInList = false
    var lastActive: Date? = nil
    /// Why it put itself away (`AutoAwayReason.saved`), while it is away by itself.
    var putAwayReason: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, position, title, kind, cwd, branch, worktree, pinned, created, model, state
        case startedBy = "started_by"
        case startedTask = "started_task"
        case continuedFrom = "continued_from"
        case putAwayAt = "put_away_at"
        case startedRun = "started_run"
        case snoozedUntil = "snoozed_until"
        case keepInList = "keep_in_list"
        case lastActive = "last_active"
        case putAwayReason = "put_away_reason"
        case projectID = "project_id"
        case groupID = "group_id"
        case agentKind = "agent_kind"
        case sessionID = "session_id"
        case transcriptPath = "transcript_path"
        case lastSeen = "last_seen"
        case agentName = "agent_name"
        case modelID = "model_id"
        case worktreeRepo = "worktree_repo"
        case stateSince = "state_since"
        case textStep = "text_step"
    }
}

/// One pane of a tab, with the pty-host session a restart reattaches to.
struct PaneRecord: StoreRecord {
    static let databaseTableName = "pane"

    var id: String
    var tabID: String
    var position: Int
    var cwd: String?
    /// The pty-host's session id for this pane.
    var hostSession: String?

    enum CodingKeys: String, CodingKey {
        case id, position, cwd
        case tabID = "tab_id"
        case hostSession = "host_session"
    }
}

/// A note in a project, tied to a tab while that tab exists.
struct NoteRecord: StoreRecord {
    static let databaseTableName = "note"

    var id: String
    var projectID: String
    /// Nil once the tab is gone, or for a project note.
    var tabID: String?
    var text: String
    var created: Date
    var updated: Date

    enum CodingKeys: String, CodingKey {
        case id, text, created, updated
        case projectID = "project_id"
        case tabID = "tab_id"
    }
}

/// A port a tab's process listens on. One row per tab and port.
struct ServerRecord: StoreRecord {
    static let databaseTableName = "server"

    var id: String
    var tabID: String
    var port: Int
    var label: String
    var seen: Date

    enum CodingKeys: String, CodingKey {
        case id, port, label, seen
        case tabID = "tab_id"
    }
}

/// A closed tab kept for Recently closed and restore. Its id is the closed tab's id.
struct ClosedTabRecord: StoreRecord {
    static let databaseTableName = "closed_tab"

    var id: String
    var projectID: String
    /// The group it was in. Not a link: the group may be gone.
    var groupID: String?
    var title: String
    /// A `TabRecord.Kind` raw value.
    var kind: String
    var agentKind: String?
    var sessionID: String?
    var transcriptPath: String?
    var cwd: String
    var branch: String?
    var worktree: String?
    var closed: Date
    /// Where it sat among its project's tabs, so Reopen puts it back there. 0 for rows written before `closed_place`.
    var position: Int = 0
    /// "Claude 2", its model as shown and as the start's id, and its worktree's repo: what the tab comes back with.
    var agentName: String? = nil
    var model: String? = nil
    var modelID: String? = nil
    var worktreeRepo: String? = nil
    /// Who started it and with what task, so Reopen keeps the lineage.
    var startedBy: String? = nil
    var startedTask: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, title, kind, cwd, branch, worktree, closed, position, model
        case startedBy = "started_by"
        case startedTask = "started_task"
        case projectID = "project_id"
        case groupID = "group_id"
        case agentKind = "agent_kind"
        case sessionID = "session_id"
        case transcriptPath = "transcript_path"
        case agentName = "agent_name"
        case modelID = "model_id"
        case worktreeRepo = "worktree_repo"
    }
}

extension ClosedTabRecord {
    /// The agent it ran; nil for a Terminal tab, or an agent this build doesn't know.
    var agent: AgentKind? {
        guard kind == TabRecord.Kind.agent.rawValue else { return nil }
        return agentKind.flatMap(AgentKind.init(rawValue:)).flatMap { $0 == .shell ? nil : $0 }
    }

    /// The closed copy of a tab.
    init(tab: TabRecord, closed: Date) {
        id = tab.id
        projectID = tab.projectID
        groupID = tab.groupID
        title = tab.title
        kind = tab.kind.rawValue
        agentKind = tab.agentKind
        sessionID = tab.sessionID
        transcriptPath = tab.transcriptPath
        cwd = tab.cwd
        branch = tab.branch
        worktree = tab.worktree
        self.closed = closed
        position = tab.position
        agentName = tab.agentName
        model = tab.model
        modelID = tab.modelID
        worktreeRepo = tab.worktreeRepo
        startedBy = tab.startedBy
        startedTask = tab.startedTask
    }
}

/// One entry in the agent journal. Never changed once written.
struct AgentEventRecord: StoreRecord {
    static let databaseTableName = "agent_event"

    /// Set by the database on insert; nil before.
    var seq: Int64?
    /// Unique per event, so a hook that fires twice is written once.
    var eventID: String
    /// An `AgentEventKind` raw value. Kept as text so a kind written by a newer version still reads.
    var kind: String
    var time: Date
    /// An `AgentKind` raw value.
    var agent: String
    var sessionID: String
    /// Not a link: events outlive tabs.
    var tabID: String?
    var subagent: Bool
    var pendingWork: Bool
    /// JSON or plain text, opaque here.
    var detail: String?

    enum CodingKeys: String, CodingKey {
        case seq, kind, time, agent, subagent, detail
        case eventID = "event_id"
        case sessionID = "session_id"
        case tabID = "tab_id"
        case pendingWork = "pending_work"
    }
}

extension AgentEventRecord {
    /// A new event of a kind this version knows.
    init(seq: Int64? = nil, eventID: String, kind: AgentEventKind, time: Date, agent: String, sessionID: String,
         tabID: String? = nil, subagent: Bool = false, pendingWork: Bool = false, detail: String? = nil) {
        self.seq = seq
        self.eventID = eventID
        self.kind = kind.rawValue
        self.time = time
        self.agent = agent
        self.sessionID = sessionID
        self.tabID = tabID
        self.subagent = subagent
        self.pendingWork = pendingWork
        self.detail = detail
    }

    /// The kind, or nil when this version doesn't know it.
    var eventKind: AgentEventKind? { AgentEventKind(rawValue: kind) }
}

extension TabRecord {
    /// This row with `other`'s state and put-away time, to compare everything but those.
    func withState(of other: TabRecord) -> TabRecord {
        var copy = self
        copy.state = other.state
        copy.stateSince = other.stateSince
        // Putting a tab away isn't seeing it either, nor snoozing it, keeping it in the list or its activity.
        copy.putAwayAt = other.putAwayAt
        copy.snoozedUntil = other.snoozedUntil
        copy.keepInList = other.keepInList
        copy.lastActive = other.lastActive
        copy.putAwayReason = other.putAwayReason
        return copy
    }
}
