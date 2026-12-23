import Foundation
import TerminalKit

/// T0.15: an agent typed in a Terminal tab (`claude`, `codex`, `opencode`, `copilot`) makes it an agent tab while it
/// runs, from the host's word on the session's foreground process (`AgentForegroundEvent`, with or without hooks). The
/// tab gets a typed launch, so it has the agent's name and mark, Chat (Claude Code, Codex) and cards like a tab the
/// start card started. When the agent exits, the tab is a Terminal again, with the launch it had before.
@MainActor
final class TypedAgents {
    enum Change: Equatable {
        case none
        /// The tab becomes this agent's tab (or another agent took the old one's place).
        case promote(AgentKind)
        /// The typed agent left: a Terminal again.
        case demote
    }

    private let actions: CoralActions
    /// The tab's agent reported its session id (`ChatStore.setAgentSession`).
    var agentSession: (_ id: String, _ tab: String) -> Void = { _, _ in }
    /// The launch each promoted tab had before (a Terminal tab the start card opened), put back on demote.
    private var previous: [String: TabLaunch] = [:]
    /// The name each tab's typed agent had, so the same agent back in it (⌃Z, then `fg`) keeps it.
    private var names: [String: (kind: AgentKind, name: String)] = [:]
    /// The newest session id each tab's hooks reported, kept while it isn't an agent tab yet: Claude Code's first
    /// hook often comes before the host's next look at the foreground, and the host sends an id only once.
    private var reported: [String: (agent: HookAgent, id: String)] = [:]
    /// The launch each tab had when its hooks last reported an id (`TabLaunch.resumeKey`), so a start again
    /// doesn't resume the run before it.
    private var reportedUnder: [String: String?] = [:]

    /// The agent the session host last said runs in each tab's foreground, by its process; none while a shell or
    /// another program has the terminal. Chat's image send asks this before it pastes a path or presses Return.
    private(set) var inFront: [String: HookAgent] = [:]

    /// The tabs the host has said so of, an agent or none: `inFront` alone can't tell "none" from "not said yet".
    private var said: Set<String> = []

    init(actions: CoralActions) {
        self.actions = actions
    }

    /// `agent` is in front, or the host hasn't said who is yet (just after Coral opens). Never once it quit.
    func mayBeInFront(_ agent: HookAgent, tab: String) -> Bool {
        said.contains(tab) ? inFront[tab] == agent : true
    }

    /// The tab's kind for a host agent; nil for one no tab is made for.
    nonisolated static func kind(_ agent: HookAgent?) -> AgentKind? {
        agent.map(AgentAlerts.agentKind).flatMap { $0 == .shell ? nil : $0 }
    }

    /// What a tab does when the agent in its foreground is `agent`. A start card's agent tab keeps its own launch; a
    /// Terminal tab, the start card's or not, follows what runs in it.
    nonisolated static func change(tab: TabItem, launch: TabLaunch?, agent: AgentKind?) -> Change {
        if let launch, !launch.typed {
            guard launch.state == .plain, tab.kind == .shell, let agent else { return .none }
            return .promote(agent)
        }
        switch (launch, agent) {
        case (nil, let agent?): return tab.kind == .shell ? .promote(agent) : .none
        case (let launch?, let agent?): return launch.kind == agent ? .none : .promote(agent)
        case (_?, nil): return .demote
        case (nil, nil): return .none
        }
    }

    /// The host says which agent runs in the tab's foreground now.
    func foreground(_ event: AgentForegroundEvent, tab id: String) {
        let before = inFront[id]
        inFront[id] = event.agent
        said.insert(id)
        let model = actions.workspace
        guard let tab = model.tabs.first(where: { $0.id == id }) else { return }
        // P8.8: a build room's own agent left: the tab is a Terminal in the room now, never "Closed in" again.
        if var launch = model.launches[id], launch.room != nil, !launch.typed, launch.state == .started, before != nil,
           event.agent == nil {
            launch.state = .plain
            actions.setLaunch(launch, for: id)
            actions.updateTab(id) {
                $0.kind = .shell
                $0.agentName = AgentKind.shell.displayName
                $0.model = nil
                $0.effort = nil
                $0.status = .idle
                $0.detail = "ended"
            }
            return
        }
        switch Self.change(tab: tab, launch: model.launches[id], agent: Self.kind(event.agent)) {
        case .none:
            break
        case .promote(let kind):
            promote(tab, to: kind, folder: event.folder)
        case .demote:
            demote(tab)
        }
    }

    /// The tab's hooks reported the agent's session id. Kept for a tab that isn't an agent's yet.
    func agentSessionReported(_ event: AgentSessionEvent, tab: String) {
        reported[tab] = (event.agent, event.id)
        reportedUnder[tab] = actions.workspace.launches[tab]?.resumeKey
    }

    /// The session id the tab's hooks last reported, when it came from the tab's own kind of agent: under `launch`, or
    /// for an agent typed in the tab, the report that made it one.
    func sessionID(of tab: TabItem, launch: TabLaunch) -> String? {
        guard let session = reported[tab.id], Self.kind(session.agent) == tab.kind,
              launch.typed || reportedUnder[tab.id] == .some(launch.resumeKey) else { return nil }
        return session.id
    }

    func forget(_ tab: String) {
        inFront[tab] = nil
        said.remove(tab)
        previous[tab] = nil
        reported[tab] = nil
        reportedUnder[tab] = nil
        names[tab] = nil
    }

    private func promote(_ tab: TabItem, to kind: AgentKind, folder: String?) {
        let model = actions.workspace
        if let launch = model.launches[tab.id], !launch.typed { previous[tab.id] = launch }
        // P8.8: an agent typed in a build room's tab isn't closed in, and the room is no longer only its own agent's.
        previous[tab.id]?.room?.leftOpen = true
        let before = previous[tab.id]
        let name = if tab.kind == kind {
            tab.agentName
        } else if let last = names[tab.id], last.kind == kind,
                  !model.tabs.contains(where: { $0.id != tab.id && $0.agentName == last.name }) {
            last.name
        } else {
            model.nextAgentName(kind)
        }
        names[tab.id] = (kind, name)
        let hooked = model.hasHostState(of: tab.id)
        let project = model.projects.first { $0.id == tab.projectID }?.folder
        let working = folder ?? previous[tab.id]?.workingFolder ?? project ?? NSHomeDirectory()
        actions.updateTab(tab.id) {
            $0.kind = kind
            $0.agentName = name
            $0.model = nil
            $0.effort = nil
            $0.detail = ""
            $0.last = "Just started."
            // Its hooks may have spoken already; with none yet it shows no state, never a made-up "working".
            if !hooked { $0.status = .idle }
        }
        // A start card's Terminal keeps what it was opened with: its worktree (⌘W still asks about it), its folders.
        actions.setLaunch(TabLaunch(kind: kind, agentName: name, projectFolder: before?.projectFolder ?? project ?? working,
                                    workingFolder: working, task: "", worktree: before?.worktree,
                                    readDirs: before?.readDirs ?? [], scriptID: "typed-" + UUID().uuidString,
                                    state: .started, typed: true, room: before?.room), for: tab.id)
        if let session = reported[tab.id], Self.kind(session.agent) == kind { agentSession(session.id, tab.id) }
    }

    private func demote(_ tab: TabItem) {
        actions.setLaunch(previous.removeValue(forKey: tab.id), for: tab.id)
        reported[tab.id] = nil
        actions.updateTab(tab.id) {
            $0.kind = .shell
            $0.agentName = AgentKind.shell.displayName
            $0.model = nil
            $0.effort = nil
            $0.status = .idle
            $0.noHooks = false
            $0.detail = $0.branch
        }
    }
}
