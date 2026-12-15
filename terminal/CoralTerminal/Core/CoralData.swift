import Foundation
import Observation
import TerminalKit

// Coral's data interface (plan F.1, `docs/36-parts-architecture.md` §5): one read-only, versioned view of what the
// window knows, for readers outside the window's own views: Parts later, the `coral-terminal` CLI, the phone. Values
// are plain data that encode to JSON, never the model's own types, so the model can change without breaking a
// reader. Asks show only their kind and which tab waits: never what they say or a way to answer them (`docs/36` §11).

/// The interface's version. Fields are only added within a version; a removal or a change of meaning needs a new one.
enum CoralDataVersion {
    static let current = 1
}

enum CoralResource: String, CaseIterable, Codable, Sendable {
    case projects, groups, tabs, agents, asks, servers
}

struct DataProject: Codable, Hashable, Sendable {
    var id: String
    var name: String
    /// "#FF6F61"
    var color: String
    var pinned: Bool
    var current: Bool
}

struct DataGroup: Codable, Hashable, Sendable {
    var id: String
    var project: String
    var name: String
    /// A `GroupTint` name; "none" for the neutral one.
    var tint: String
}

struct DataTab: Codable, Hashable, Sendable {
    var id: String
    var project: String
    var group: String?
    var title: String
    /// "agent" or "shell".
    var kind: String
    /// Place in its project's sidebar order, from 0.
    var order: Int
    var selected: Bool
    /// The id of the agent tab that started it; left out when nobody did.
    var startedBy: String? = nil
}

struct DataAgent: Codable, Hashable, Sendable {
    var tab: String
    /// The agent face's short name: "cc", "cx", "oc", "cp".
    var agent: String
    var name: String
    var model: String?
    /// The agent face's compact state: "run", "idle", "ask", "done".
    var state: String
}

struct DataAsk: Codable, Hashable, Sendable {
    var tab: String
    /// The agent face's ask kind: "perm", "q", "plan", "form", "net", "secret".
    var kind: String
}

struct DataServer: Codable, Hashable, Sendable {
    var project: String
    var tab: String
    /// ":3000"
    var port: String
    var label: String
}

/// Every resource at one moment.
struct CoralDataSnapshot: Codable, Equatable, Sendable {
    var version = CoralDataVersion.current
    var seq: UInt64
    var projects: [DataProject]
    var groups: [DataGroup]
    var tabs: [DataTab]
    var agents: [DataAgent]
    var asks: [DataAsk]
    var servers: [DataServer]
}

/// One resource changed. It carries the resource's whole new list: lists are short, and a reader never has to
/// merge.
struct CoralDataChange: Equatable, Sendable {
    var seq: UInt64
    var resource: CoralResource
    var snapshot: CoralDataSnapshot
}

@MainActor
final class CoralData {
    private let reader: WorkspaceReading
    private(set) var seq: UInt64 = 0
    private var last: CoralDataSnapshot
    private var subscribers: [UUID: (resources: Set<CoralResource>, handler: (CoralDataChange) -> Void)] = [:]
    private var tracking = false

    init(reader: WorkspaceReading) {
        self.reader = reader
        last = Self.read(reader, seq: 0)
    }

    /// Everything, now.
    func snapshot() -> CoralDataSnapshot {
        refresh()
        return last
    }

    /// Calls `handler` once per changed resource, in order, each with a higher `seq`. Changes are found by
    /// observing the model, so nothing polls. Keep the token: the subscription ends when it's released or cancelled.
    func subscribe(_ resources: Set<CoralResource> = Set(CoralResource.allCases),
                   _ handler: @escaping (CoralDataChange) -> Void) -> CoralDataSubscription {
        let id = UUID()
        subscribers[id] = (resources, handler)
        if !tracking { readTracked() }
        return CoralDataSubscription { [weak self] in self?.subscribers[id] = nil }
    }

    /// Re-reads the model and tells subscribers what changed. The observation does this on its own; tests and
    /// readers that want an answer at once call it.
    func refresh() {
        publish(Self.read(reader, seq: seq))
    }

    /// One read that both registers the observation and is diffed, so a change costs one read, not two. The
    /// observation covers whole arrays (`tabs` changes when a timer on a row ticks), so a change no reader can see
    /// costs a read and a compare, never a message: `publish` sends only what differs.
    private func readTracked() {
        tracking = true
        let next = withObservationTracking {
            Self.read(reader, seq: seq)
        } onChange: { [weak self] in
            // Called before the change lands: read it on the next turn of the main loop.
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.tracking = false
                if self.subscribers.isEmpty { self.refresh() } else { self.readTracked() }
            }
        }
        publish(next)
    }

    private func publish(_ next: CoralDataSnapshot) {
        let changed = CoralResource.allCases.filter { Self.differs(last, next, in: $0) }
        guard !changed.isEmpty else { return }
        var current = next
        for resource in changed {
            seq += 1
            current.seq = seq
            last = current
            // A handler may cancel another subscription: read the list fresh for each one.
            for id in Array(subscribers.keys) {
                guard let subscriber = subscribers[id], subscriber.resources.contains(resource) else { continue }
                subscriber.handler(CoralDataChange(seq: seq, resource: resource, snapshot: current))
            }
        }
    }

    private static func differs(_ a: CoralDataSnapshot, _ b: CoralDataSnapshot, in resource: CoralResource) -> Bool {
        switch resource {
        case .projects: a.projects != b.projects
        case .groups: a.groups != b.groups
        case .tabs: a.tabs != b.tabs
        case .agents: a.agents != b.agents
        case .asks: a.asks != b.asks
        case .servers: a.servers != b.servers
        }
    }

    // MARK: Reading the model

    static func read(_ reader: WorkspaceReading, seq: UInt64) -> CoralDataSnapshot {
        let projects = reader.projects.map {
            DataProject(id: $0.id, name: $0.name, color: hex($0.color), pinned: $0.pinned,
                        current: $0.id == reader.selectedProjectID)
        }
        let groups = reader.groups.map {
            DataGroup(id: $0.id, project: $0.projectID, name: $0.name, tint: $0.tint.rawValue)
        }
        // Sidebar order, project by project. A tab the sidebar can't place (its group is gone, or belongs to another
        // project) still counts: it goes last in its project, ungrouped, so `agents` never names a missing tab.
        let groupProject = Dictionary(reader.groups.map { ($0.id, $0.projectID) }, uniquingKeysWith: { a, _ in a })
        var ordered: [TabItem] = reader.projects.flatMap { reader.sidebarOrder($0.id) }
        let placed = Set(ordered.map(\.id))
        ordered += reader.tabs.filter { !placed.contains($0.id) }
        var position: [String: Int] = [:]
        let tabs = ordered.map { tab -> DataTab in
            let order = position[tab.projectID, default: 0]
            position[tab.projectID] = order + 1
            let group = tab.groupID.flatMap { groupProject[$0] == tab.projectID ? $0 : nil }
            return DataTab(id: tab.id, project: tab.projectID, group: group, title: tab.title,
                           kind: tab.isAgent ? "agent" : "shell", order: order, selected: tab.id == reader.selectedTabID,
                           startedBy: tab.startedBy)
        }
        // By tab id: where a tab sits is `tabs`' business, so moving one changes `tabs` only.
        let agents = ordered.filter(\.isAgent).map {
            DataAgent(tab: $0.id, agent: faceAgent($0.kind).rawValue, name: $0.agentName, model: $0.model,
                      state: faceState($0.status).rawValue)
        }.sorted { $0.tab < $1.tab }
        let asks = reader.asks.map { DataAsk(tab: $0.key, kind: askKind($0.value.content).rawValue) }
            .sorted { $0.tab < $1.tab }
        // Sorted on their own, not by the current project first, so switching projects changes no server.
        let tabProject = Dictionary(reader.tabs.map { ($0.id, $0.projectID) }, uniquingKeysWith: { a, _ in a })
        // Running ones: a server stopped from Coral stays listed with Start, but nothing listens.
        let servers = reader.serverGroups().flatMap(\.servers).filter { !$0.stopped && $0.job == nil }.map {
            DataServer(project: $0.projectID ?? tabProject[$0.tabID] ?? "", tab: $0.tabID, port: $0.port, label: $0.label)
        }.sorted { ($0.project, $0.tab, $0.port) < ($1.project, $1.tab, $1.port) }
        return CoralDataSnapshot(seq: seq, projects: projects, groups: groups, tabs: tabs, agents: agents,
                                 asks: asks, servers: servers)
    }

    static func hex(_ c: RGB) -> String {
        String(format: "#%02X%02X%02X", Int((c.r * 255).rounded()), Int((c.g * 255).rounded()),
               Int((c.b * 255).rounded()))
    }

    /// The agent face's own types (`TerminalKit/AgentFace.swift`), so the CLI and this say the same thing.
    static func faceAgent(_ kind: AgentKind) -> FaceAgent {
        switch kind {
        case .claudeCode: .claude
        case .codex: .codex
        case .openCode: .opencode
        case .copilot: .copilot
        case .antigravity: .antigravity
        case .pi: .pi
        case .shell: .shell
        }
    }

    static func faceState(_ status: AgentStatus) -> FaceState {
        switch status {
        case .needsYou: .ask
        case .working: .run
        case .done: .done
        case .idle: .idle
        }
    }

    /// As the agent face sorts them: asking for network is `net`, other access is `perm`. A command card doesn't
    /// say whether the command needs the network, so it stays `perm`, as Claude Code's Bash asks do in the face.
    static func askKind(_ content: AskContent) -> FaceAskKind {
        switch content {
        case .questions: .q
        case .secret: .secret
        case .plan: .plan
        case .form: .form
        case .website: .net
        case .moreAccess(let ask): ask.rows.contains { $0.label == "Network" } ? .net : .perm
        case .command, .fileChange, .tool, .autoModeStop: .perm
        }
    }
}

/// Ends a `CoralData` subscription when cancelled or released.
final class CoralDataSubscription: @unchecked Sendable {
    private var cancelAction: (@MainActor @Sendable () -> Void)?

    init(_ cancel: @escaping @MainActor @Sendable () -> Void) { cancelAction = cancel }

    @MainActor func cancel() {
        cancelAction?()
        cancelAction = nil
    }

    deinit {
        guard let action = cancelAction else { return }
        // Released on the main thread (the usual case): stop at once, so no later read in this turn calls it.
        if Thread.isMainThread {
            MainActor.assumeIsolated { action() }
        } else {
            Task { @MainActor in action() }
        }
    }
}
