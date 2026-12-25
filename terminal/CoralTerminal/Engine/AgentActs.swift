import AppKit
import CoralHistory
import CoralKit
import CoralUsage
import Foundation
import TerminalKit

/// AS1 (docs/41 §2): the app's side of the agent face's acts. The host proved which tab's main agent calls and relayed
/// `start`, `send`, `read`, `stop`, `list` or `group` (`FaceActs`); this checks the setting, the caller, the scope and
/// the limits, asks the person where Coral's card says so, does the act through the window's own paths, writes one
/// journal line, and answers exactly once.
///
/// For every act, in order: the setting is on (else `off`); the caller is the main agent of a tab in a window (else
/// `notFromTab`); every target is in the caller's tree, tabs it or its children started, never the person's own (else
/// `usage`); then the verb's own checks.
@MainActor
final class AgentActs {
    static let shared = AgentActs()

    static let offWords = "Agents can't start agents: turn on Settings › Agents › Agents can start agents"
    static let notFromTab = "Not from a Coral Terminal agent tab"
    static let notStartedHere = "That tab wasn't started by this tab"
    static let closed = "That tab is closed"
    static let askingAlready = "Coral is asking the person already; try again in a moment"
    static let saidNo = "refused: the person said no"
    static let cardClosed = "refused: the card was closed"
    static let noReply = "No reply yet"
    /// How long the host waits for a start's answer (`FaceActRouter.startAnswerWait`).
    static let cardWait: TimeInterval = 150
    /// From the relay's arrival: past this, the card goes and an answer starts nothing (a margin under `cardWait`, so
    /// the face still hears the outcome).
    static let answerDeadline: TimeInterval = 145
    /// How long a message may wait for its agent's stop before it goes untyped.
    static let heldLimit: Duration = .seconds(600)

    // MARK: Seams

    var isOn: @MainActor () -> Bool = { TerminalSettings.shared.agentsStartAgents }
    var windows: @MainActor () -> [WorkspaceWindowController] = { WorkspaceWindowController.all }
    var database: @MainActor () -> TerminalDatabase? = { TerminalSettings.shared.database }
    var catalog: @MainActor () async -> (installed: Set<AgentKind>, models: [AgentKind: [String]]) = { await ModAgentStarts.catalog() }
    var now: () -> Date = { Date() }
    /// Coral's worktrees of a project's repo on disk now, as a mod's start counts them.
    var worktreesOnDisk: @MainActor (_ projectFolder: String) async -> Int = { await ModAgentStarts.worktreesOnDisk($0) }
    #if MISSIONS
    /// MS2.3: whether Coral started this tab's agent with its guard, which refuses a lead's edits.
    var isGuarded: @MainActor (_ tab: String, _ projectFolder: String) -> Bool = {
        PermissionsStore.app.isGuarded(agent: $0, project: $1)
    }
    /// MS2.3: the tabs whose edits the guard refuses, as leads of missions; every other tab's lead file goes.
    var setLeads: @MainActor (Set<String>) throws -> Void = { try AgentGuard.default.setLeads($0) }
    /// MS2.4: the briefs the guard gives back at each session start, by step tab; every other tab's brief goes.
    var setBriefs: @MainActor ([String: String]) throws -> Void = { try AgentGuard.default.setBriefs($0) }
    /// MS2.3: whether the guard ran lately for an agent known by this id (a typed agent: its terminal session).
    var guardRan: @MainActor (String) -> Bool = { AgentGuard.default.ranRecently($0) }
    var missionFiles: MissionFiles = .app
    /// 4.0: a role's rules for a project as an agent gets them (`MissionRoles.handed`), from the role cache. Tests
    /// set their own.
    var roleRules: @MainActor (MissionRole, _ projectFolder: String?) -> String = {
        MissionRoleCache.shared.handed($0, folder: $1)
    }
    /// 4.0: whether a project's role files haven't been read since launch (the cache lives in memory only).
    var rolesNeedRead: @MainActor (_ projectFolder: String) -> Bool = { MissionRoleCache.shared.needsRead($0) }
    /// 4.0: reads a project's role files again (the repo's from its commit) before a lead's rules or a brief use them.
    var refreshRoles: @MainActor (_ projectFolder: String) async -> Void = { await MissionRoleCache.shared.refresh($0) }
    /// Missions' runtime setting (`Missions.isOn`): off, the guard holds no lead and no brief.
    var missionsOn: @MainActor () -> Bool = { Missions.isOn }
    /// What a new mission starts with, from Settings › Missions (MS3.6). Tests set their own.
    var missionLimits: @MainActor () -> MissionLimits = { MissionLimits.current }
    /// Set by the app's wiring (`register`); a test's acts read no usage and meter nothing unless it sets its own.
    var usageForSpend: @MainActor () async -> [ToolUsage]? = { nil }
    /// Tells the usage reader a mission is metering, so it reads at the card's pace. The app's wiring sets it.
    var missionsMetering: @MainActor (Bool) -> Void = { _ in }
    /// Leads whose propose is reading the repo's files before its write (MS3.1).
    var proposing: Set<String> = []
    #if CORAL_MEMORY
    /// MEM5.1: Memory root and binary override for recording `projects/<slug>/missions/<id>.md` on Land, Stop, or Close.
    var memoryRoot: URL = MemoryExtension.defaultRootURL()
    var memoryBinary: URL?
    private var missionMemoryTask: Task<Void, Never>?
    #endif
    #endif

    // MARK: State

    private(set) var limits = AgentActLimits()
    /// Leads the person chose "Keep loose" for: their started tabs go right after them, with no group. In memory.
    private(set) var keepLoose: Set<String> = []
    /// Tabs this started and when, while their agent may still be loading (`AgentTrees.isBooting`).
    private(set) var booting: [String: Date] = [:]
    /// Tabs whose agent left (the host said gone) and said nothing since: the tab's status shows that as idle, but
    /// `stop` and `list` tell it apart (MS0.2). Ids only; a closed tab's id stays until relaunch.
    private var ended: Set<String> = []

    /// Every agent state the host sends for a tab (`WorkspaceWindowController`'s agent state handler).
    func heard(_ state: AgentHookState, of tab: String) {
        if state == .gone { ended.insert(tab) } else { ended.remove(tab) }
        // A turn that ended, or an agent that left, is past loading: it no longer counts as busy (MS0.2: three
        // Codex tabs stopped within the grace showed idle and filled the working limit).
        if state == .done || state == .gone { booting[tab] = nil }
    }

    func hasEnded(_ tab: String) -> Bool { ended.contains(tab) }

    /// A start opened `tab` at `since`: it counts as busy until its first turn ends (`isBooting`).
    func loading(_ tab: String, since: Date) { booting[tab] = since }

    /// How long `stop` waits for its agents to leave before it answers, in 100 ms steps.
    static let stopSteps = 20

    /// How long after the first Ctrl-C the second goes, inside Claude Code's "press again" window.
    static let secondPress = Duration.milliseconds(300)

    /// The tabs `stop` presses Ctrl-C twice in: Claude Code at rest, where one press only asks to press again.
    static func pressTwice(_ tabs: [TabItem]) -> [String] {
        tabs.filter { $0.kind == .claudeCode && ($0.status == .done || $0.status == .idle) }.map(\.id)
    }

    /// Wired at launch, where the other link handlers are: the acts' handler, the setting's change, the card's window.
    static func register() {
        FaceActs.handler = { relay, reply in shared.handle(relay, reply: reply) }
        TerminalSettings.agentsStartAgentsChanged = { on in
            AgentLink.setFaceEnabled(on)
            // Claude Code, Codex and pi get the tools as an MCP server from their next start (`AgentHooks`).
            AgentHooks.setAgentTools(on)
            if !on { shared.turnedOff() }
        }
        AgentLink.setFaceEnabled(TerminalSettings.shared.agentsStartAgents)
        // Before launch's own hook refresh, which writes the launcher files with it.
        AgentHooks.setAgentTools(TerminalSettings.shared.agentsStartAgents, refresh: false)
        #if MISSIONS
        // MS2.3: Codex and pi get the lead's guide from their next start (`AgentHooks.codexToolArguments`, `piTools`).
        TerminalSettings.missionsChanged = { on in
            AgentHooks.setMissions(on)
            // Off frees every lead and brief; on, the store's leads are guarded again.
            if let database = shared.database() { shared.syncGuard(database) }
        }
        AgentHooks.setMissions(TerminalSettings.shared.missions, refresh: false)
        // MS3.7: each usage read meters every running mission's spend.
        TerminalUsage.read = { tools in shared.meterSpend(tools) }
        shared.missionsMetering = { TerminalUsage.app.setMissionRunning($0) }
        shared.usageForSpend = {
            let usage = TerminalUsage.app
            guard usage.canMeter else { return nil }
            await usage.readForAgent()
            return usage.tools
        }
        #endif
        #if CORAL_MEMORY
        MemoryExtension.syncAtLaunch()
        #endif
        let asks = AgentStartAsks.shared
        asks.isKeyWindow = { id in WorkspaceWindowController.all.first { AnyHashable(ObjectIdentifier($0.ui)) == id }?.window.isKeyWindow ?? false }
        asks.announce = { words, id in WorkspaceWindowController.all.first { AnyHashable(ObjectIdentifier($0.ui)) == id }?.ui.announce(words) }
    }

    // MARK: Turned off, or a yes taken back

    /// The person turned the setting off: every agent's message still held goes from every window, and every card asking
    /// for a start goes. Starts on their way check the setting again before their tab opens (`go`).
    func turnedOff() {
        for controller in windows() {
            controller.ui.chats.sends.cancelAgentSends()
            controller.ui.chats.mentions.endOpen()
            if let ask = AgentStartAsks.shared.asking(in: AnyHashable(ObjectIdentifier(controller.ui))) {
                AgentStartAsks.shared.withdraw(ask.id)
            }
        }
    }

    /// A project's yes was taken back (Settings › Agents › Revoke): the agents' messages held for its tabs go. Starts on
    /// their way that needed that yes check it again before their tab opens.
    func revoked(project: String) {
        for controller in windows() {
            let tabs = Set(controller.model.tabs.filter { $0.projectID == project }.map(\.id))
            if !tabs.isEmpty { controller.ui.chats.sends.cancelAgentSends(tabs: tabs) }
        }
    }

    /// Whether `tab` is still loading the agent this started in it: busy for the limits.
    private func isBooting(_ tab: TabItem) -> Bool {
        let now = now()
        booting = booting.filter { now.timeIntervalSince($0.value) < AgentTrees.bootGrace }
        return AgentTrees.isBooting(tab, started: booting[tab.id], now: now)
    }

    // MARK: Every act

    /// One relayed act. `reply` is called exactly once.
    func handle(_ relay: FaceActRelay, reply: @escaping (FaceActAnswer) -> Void) {
        let act = Act(relay: relay, reply: reply, journal: { [weak self] caller, targets, bytes, code in
            self?.journal(relay, caller: caller, targets: targets, bytes: bytes, code: code)
        })
        // The preview's tools have their own yes per project (LP13), apart from "Agents can start agents".
        guard isOn() || relay.verb == .preview else { return act.answer(.off, [Self.offWords]) }
        guard let (controller, caller) = find(relay.caller) else { return act.answer(.notFromTab, [Self.notFromTab]) }
        act.caller = caller
        switch relay.verb {
        case .start:
            #if MISSIONS
            // A lead or a step's agent starts agents only as steps (the MS3 audit): a plain start would skip Ask first,
            // the budget, agents at once and the person's Stop.
            if let refusal = missionStartRefusal(caller) { return act.answer(refusal.code, [refusal.words]) }
            #endif
            start(act, controller: controller, caller: caller)
        case .send: send(act, controller: controller, caller: caller)
        case .read: read(act, controller: controller, caller: caller)
        case .stop: stop(act, controller: controller, caller: caller)
        case .list: list(act, controller: controller, caller: caller)
        case .group: group(act, controller: controller, caller: caller)
        case .wait: act.answer(.usage, ["wait is answered by the host"])
        case .preview: previewAct(act, controller: controller, caller: caller)
        #if MISSIONS
        case .mission: missionAct(act, controller: controller, caller: caller)
        #endif
        }
    }

    /// One act's answer and journal line, once.
    final class Act {
        let relay: FaceActRelay
        private let reply: (FaceActAnswer) -> Void
        private let journal: (_ caller: TabItem?, _ targets: [String], _ bytes: Int, _ code: FaceExit) -> Void
        var caller: TabItem?
        var targets: [String] = []
        var bytes = 0
        private(set) var answered = false

        init(relay: FaceActRelay, reply: @escaping (FaceActAnswer) -> Void,
             journal: @escaping (TabItem?, [String], Int, FaceExit) -> Void) {
            self.relay = relay
            self.reply = reply
            self.journal = journal
        }

        func answer(_ code: FaceExit, _ lines: [String], sessions: [UUID] = []) {
            guard !answered else { return }
            answered = true
            journal(caller, targets, bytes, code)
            reply(FaceActAnswer(id: relay.id, code: code, lines: lines, sessions: sessions))
        }

        func refuse(_ refusal: AgentTrees.Refusal) { answer(refusal.code, [refusal.words]) }

        /// Ends the act with its journal line and no reply: the face stopped waiting for it.
        func drop() {
            guard !answered else { return }
            answered = true
            journal(caller, targets, bytes, .no)
        }
    }

    /// The window and tab whose terminal is `session`.
    func find(_ session: UUID) -> (WorkspaceWindowController, TabItem)? {
        for controller in windows() {
            guard let id = controller.store.tab(forSession: session),
                  let tab = controller.model.tabs.first(where: { $0.id == id }) else { continue }
            return (controller, tab)
        }
        return nil
    }

    /// The relay's targets as tabs of the caller's tree, each still on the run it was started with, with their
    /// sessions, or why not.
    private func targets(_ act: Act, controller: WorkspaceWindowController,
                         caller: TabItem) -> Result<[(tab: TabItem, session: UUID)], AgentTrees.Refusal> {
        var out: [(TabItem, UUID)] = []
        for session in act.relay.targets {
            guard let (window, tab) = find(session) else { return .failure(.usage(Self.closed)) }
            guard window === controller else { return .failure(.usage(Self.notStartedHere)) }
            if let refusal = AgentTrees.scope(tab, caller: caller.id, tabs: controller.model.tabs,
                                              runKey: controller.model.launches[tab.id]?.resumeKey) {
                return .failure(refusal)
            }
            out.append((tab, session))
        }
        act.targets = out.map(\.0.id)
        return .success(out)
    }

    // MARK: start

    /// `place`: Coral's own pick of where the agent works (MS3.3: a restarted step in its own worktree). Never from a
    /// face's args: an agent can't name a folder to start in.
    private func start(_ act: Act, controller: WorkspaceWindowController, caller: TabItem, place chosen: ModStart.Place? = nil) {
        // The card's deadline runs from the relay's arrival, not from when the card comes up.
        let arrived = now()
        let args = act.relay.args
        let model = controller.model
        guard let kind = AgentTrees.kind(args["kind"] ?? "", defaultKind: controller.starter.defaultKind()) else {
            return act.answer(.usage, [args["kind"] == "default" ? "No default agent is set in Settings › General"
                : "start: KIND is claude, codex, copilot, opencode, antigravity or default"])
        }
        if args["on"] != nil { return act.answer(.usage, ["No other machines yet"]) }
        let project: Project
        if let name = args["project"] {
            switch AgentTrees.project(named: name, in: model.projects, isHome: { model.isHome($0) }) {
            case .success(let found): project = found
            case .failure(let refusal): return act.refuse(refusal)
            }
        } else {
            guard let own = model.projects.first(where: { $0.id == caller.projectID }) else { return act.answer(.notFromTab, [Self.notFromTab]) }
            project = own
        }
        guard !model.isHome(project.id), let folder = project.folder else {
            return act.answer(.usage, ["Agents start only in a project with a folder, never in Home"])
        }
        let task: String
        switch AgentTrees.cleanTask(args["task"] ?? "") {
        case .success(let cleaned): task = cleaned
        case .failure(let refusal): return act.refuse(refusal)
        }
        act.bytes = task.utf8.count
        let place: ModStart.Place
        if let chosen {
            place = chosen
        } else if args["worktree"] != nil || args["from"] != nil {
            let branch = args["worktree"].flatMap { $0.isEmpty ? nil : $0 }
            let from = args["from"]
            for value in [branch, from == "HEAD" ? nil : from].compactMap({ $0 }) {
                if let problem = Worktrees.branchProblem(value) { return act.answer(.usage, ["start: \(problem)"]) }
            }
            place = .newWorktree(branch: branch, from: from)
        } else if project.id == caller.projectID, let launch = model.launches[caller.id],
                  launch.worktree != nil || launch.workingFolder == folder {
            place = .folder(launch.workingFolder)
        } else {
            place = .project
        }
        let root = AgentTrees.root(of: caller.id, in: model.tabs)
        if let refusal = AgentTrees.checkStart(caller: caller.id, tabs: model.tabs, inFlight: limits.inFlight(root: root),
                                               booting: { self.isBooting($0) }) {
            return act.refuse(refusal)
        }
        guard limits.mayStart(project: project.id, now: now()) else {
            return act.answer(.limit, [AgentTrees.tooManyStarts(AgentSendText.name(project.name, limit: 40))])
        }
        let window = AnyHashable(ObjectIdentifier(controller.ui))
        guard AgentStartAsks.shared.asking(in: window) == nil else { return act.answer(.limit, [Self.askingAlready]) }
        let modelID = args["model"]
        let title = AgentTrees.title(args["name"])
        let settled = AgentStart(kind: kind, model: modelID, task: task, place: place, projectID: project.id, groupID: nil,
                                 after: nil, title: title, startedBy: caller.id)
        Task { @MainActor in
            let found = await self.catalog()
            guard found.installed.contains(kind) else { return act.answer(.usage, ["\(kind.displayName) isn't on this Mac"]) }
            if let modelID, !AgentModelLists.isSafeID(modelID) || found.models[kind]?.contains(modelID) != true {
                return act.answer(.usage, ["\(AgentSendText.name(modelID, limit: 60)) isn't one of \(kind.displayName)'s models here"])
            }
            if self.database()?.isGranted(project: project.id, power: TerminalDatabase.agentStartsPower) == true {
                return await self.go(act, start: settled, caller: caller.id, arrived: arrived, needsGrant: true)
            }
            // Coral's card, once per project. A grant revoked while it is up changes nothing: it already asks.
            let ask = AgentStartAsks.Ask.make(window: window, agent: caller.shortName, project: project.name,
                                              child: kind.displayName, task: task.isEmpty ? nil : task)
            let raised = AgentStartAsks.shared.ask(ask) { [weak self] choice in
                guard let self else { return }
                // Past the deadline: whatever the person says now starts nothing and grants nothing.
                guard !AgentTrees.pastDeadline(arrived: arrived, now: self.now(), deadline: Self.answerDeadline) else {
                    return act.answer(.no, [Self.cardClosed])
                }
                switch choice {
                case .allow?:
                    self.database()?.grant(project: project.id, power: TerminalDatabase.agentStartsPower)
                    Task { @MainActor in
                        await self.go(act, start: settled, caller: caller.id, arrived: arrived, needsGrant: true)
                    }
                case .once?:
                    Task { @MainActor in
                        await self.go(act, start: settled, caller: caller.id, arrived: arrived, needsGrant: false)
                    }
                case .deny?:
                    act.answer(.no, [Self.saidNo])
                case nil:
                    act.answer(.no, [Self.cardClosed])
                }
            }
            guard raised else { return act.answer(.limit, [Self.askingAlready]) }
            let left = max(0, Self.answerDeadline - self.now().timeIntervalSince(arrived))
            DispatchQueue.main.asyncAfter(deadline: .now() + left) {
                MainActor.assumeIsolated { AgentStartAsks.shared.withdraw(ask.id) }
            }
        }
    }

    /// Why a start on its way may no longer open its tab: the face stopped waiting, the setting went off, the project's
    /// yes was taken back (for a start that rode on it), or the caller closed. Nil while it may.
    enum Stop: Equatable { case late, off, revoked, closed }

    func stopReason(arrived: Date, needsGrant: Bool, project: String, caller: String) -> Stop? {
        if AgentTrees.pastDeadline(arrived: arrived, now: now(), deadline: Self.answerDeadline) { return .late }
        if !isOn() { return .off }
        if needsGrant, database()?.isGranted(project: project, power: TerminalDatabase.agentStartsPower) != true { return .revoked }
        if find(caller: caller) == nil { return .closed }
        return nil
    }

    private func find(caller: String) -> WorkspaceWindowController? {
        windows().first { $0.model.tabs.contains { $0.id == caller } }
    }

    /// Ends a start that may not go on. Too late: the face stopped waiting, so only the journal hears it.
    private func abort(_ act: Act, _ why: Stop) {
        switch why {
        case .late: act.drop()
        case .off: act.answer(.off, [Self.offWords])
        case .revoked: act.answer(.no, ["refused: the project's yes was taken back"])
        case .closed: act.answer(.notFromTab, ["This tab closed"])
        }
    }

    /// The start itself, every check again first: the caller may have closed, another start may have used the room.
    /// The start holds its place in the limits from here until it ends, so starts running at once can't pass them
    /// together. After every wait the deadline, the setting and the yes are asked again, up to the tab opening.
    private func go(_ act: Act, start: AgentStart, caller callerID: String, arrived: Date, needsGrant: Bool) async {
        if let why = stopReason(arrived: arrived, needsGrant: needsGrant, project: start.projectID, caller: callerID) {
            return abort(act, why)
        }
        guard let controller = find(caller: callerID),
              let caller = controller.model.tabs.first(where: { $0.id == callerID }) else { return abort(act, .closed) }
        let model = controller.model
        let root = AgentTrees.root(of: caller.id, in: model.tabs)
        if let refusal = AgentTrees.checkStart(caller: caller.id, tabs: model.tabs, inFlight: limits.inFlight(root: root),
                                               booting: { self.isBooting($0) }) {
            return act.refuse(refusal)
        }
        guard let project = model.projects.first(where: { $0.id == start.projectID }), let folder = project.folder else {
            return act.answer(.no, ["That project closed"])
        }
        guard limits.mayStart(project: project.id, now: now()) else {
            return act.answer(.limit, [AgentTrees.tooManyStarts(AgentSendText.name(project.name, limit: 40))])
        }
        let worktree = if case .newWorktree = start.place { true } else { false }
        // Reserved before the first wait; released however the start ends.
        limits.reserve(root: root, project: project.id, worktree: worktree)
        var opened: Date?
        defer { limits.release(root: root, project: project.id, worktree: worktree, startedAt: opened) }
        if worktree {
            // As a mod's start (K10): Coral's worktrees of this project on disk, and those being made now.
            let onDisk = await worktreesOnDisk(folder)
            if let why = stopReason(arrived: arrived, needsGrant: needsGrant, project: project.id, caller: caller.id) {
                return abort(act, why)
            }
            if onDisk + limits.worktreesInFlight(project: project.id) - 1 >= ModAgentStarts.worktreesKept {
                return act.answer(.limit, ["\(ModAgentStarts.worktreesKept) of Coral's worktrees of this project are on disk"])
            }
        }
        var start = start
        var madeGroup: String?
        // Placement is for the caller's own project; a start in another project opens loose there.
        if project.id == caller.projectID {
            let placed = controller.actions.prepareStartedPlacement(leadID: caller.id, keepLoose: keepLoose.contains(caller.id))
            start.groupID = placed.groupID
            start.after = placed.after
            if placed.madeGroup { madeGroup = placed.groupID }
        }
        var stopped: Stop?
        let outcome = await controller.starter.startForAgent(start) { [weak self] in
            stopped = self?.stopReason(arrived: arrived, needsGrant: needsGrant, project: project.id, caller: caller.id)
            return stopped == nil
        }
        switch outcome {
        case .failed(let why):
            // Only the group this start made, never whatever ⌘Z would take back now.
            if let madeGroup { controller.actions.rollBackStartedPlacement(madeGroup) }
            act.answer(.no, [why])
        case .aborted:
            if let madeGroup { controller.actions.rollBackStartedPlacement(madeGroup) }
            abort(act, stopped ?? .closed)
        case .started(let tab, let session):
            let at = now()
            opened = at
            loading(tab, since: at)
            act.targets = [tab]
            announceStart(controller: controller, caller: caller, tab: tab, groupID: start.groupID, madeGroup: madeGroup != nil)
            if let session { act.answer(.ok, ["{s0}"], sessions: [session]) } else { act.answer(.ok, ["started"]) }
        }
    }

    /// The toast the person sees: who started what, and with a group just made, Undo and Keep loose.
    private func announceStart(controller: WorkspaceWindowController, caller: TabItem, tab: String, groupID: String?,
                               madeGroup: Bool) {
        let lead = AgentSendText.name(caller.otherName, limit: 40)
        let child = AgentSendText.name(controller.model.tabs.first { $0.id == tab }?.shortName ?? "an agent", limit: 40)
        guard madeGroup, let groupID, let group = controller.model.group(groupID) else {
            controller.ui.showToast(Toast(text: "\(lead) started \(child)", tabID: tab))
            return
        }
        let toast = Toast(text: "\(lead) started \(child) · grouped as “\(group.name)”", action: "Undo", key: "⌘Z",
                          undoesMove: true, second: "Keep loose")
        controller.ui.showToast(toast, second: { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.keepLoose.insert(caller.id)
            controller.actions.ungroup(groupID, announce: .canvas)
        })
    }

    // MARK: send

    private func send(_ act: Act, controller: WorkspaceWindowController, caller: TabItem) {
        // T5.24: a tab the person mentioned to this agent takes one message from it, wherever it stands.
        let mentions = controller.ui.chats.mentions
        let mentioned = mentionedTarget(act, controller: controller, caller: caller)
        let found: [(tab: TabItem, session: UUID)]
        // Its own tree, still on the run it started; else the mention alone lets it.
        var inTree = true
        switch targets(act, controller: controller, caller: caller) {
        case .success(let list): found = list
        case .failure(let refusal):
            guard let mentioned else {
                if refusal == .usage(Self.notStartedHere), let other = act.relay.targets.first.flatMap(find)?.1,
                   mentions.isUsed(from: caller.id, to: other.id) {
                    return act.answer(.usage, ["The person's mention allowed one message to that agent, and it was used"])
                }
                return act.refuse(refusal)
            }
            inTree = false
            act.targets = [mentioned.tab.id]
            found = [(mentioned.tab, mentioned.session)]
        }
        guard let target = found.first else { return act.answer(.usage, ["send needs ALIAS"]) }
        let tab = target.tab
        let grant = mentioned?.grant
        #if MISSIONS
        // A stopped, interrupted or paused mission's agents wait for the person, whoever asks (MS3.1 live test).
        if let state = try? database()?.missionToolState(),
           let refusal = MissionTools.sendRefusal(to: tab.id, missions: state.missions, steps: state.steps) {
            return act.answer(.no, [refusal])
        }
        #endif
        guard tab.isAgent, PartAsks.route(for: tab.kind) == .type else {
            return act.answer(.usage, ["Coral can't type into \(tab.kind.displayName) yet"])
        }
        let model = controller.model
        // A tab at rest starts working on the message: it must fit the tree's working limit, as a start does.
        let root = AgentTrees.root(of: caller.id, in: model.tabs)
        if inTree, let refusal = AgentTrees.checkSend(to: tab, caller: caller.id, tabs: model.tabs, inFlight: limits.inFlight(root: root),
                                              booting: { self.isBooting($0) }) {
            return act.refuse(refusal)
        }
        let text: String
        switch AgentTrees.cleanText(act.relay.args["text"] ?? "") {
        case .success(let cleaned): text = cleaned
        case .failure(let refusal): return act.refuse(refusal)
        }
        guard !text.isEmpty else { return act.answer(.usage, ["send needs TEXT"]) }
        act.bytes = text.utf8.count
        let queue = controller.ui.chats.sends
        let sender = ModSender.agent(tab: caller.id, name: caller.agentName)
        if queue.held[tab.id]?.contains(where: { $0.send.sender.id == sender.id && $0.phase == .held }) == true {
            return act.answer(.limit, ["A message to that tab is still waiting"])
        }
        guard limits.maySend(to: tab.id, now: now()) else {
            return act.answer(.limit, ["\(AgentTrees.sendsPerMinute) messages a minute to that tab; wait a moment"])
        }
        let nonce = AgentSendText.nonce()
        let send: AgentSend
        // The caller's own tree: its own child, or one further down. Outside it, only an agent the person mentioned.
        let lead: AgentSendText.LeadRelation = !inTree ? .mention : tab.startedBy == caller.id ? .parent : .above
        switch AgentSendText.make(sender: sender, tab: tab.id, body: .text(text), key: "face:" + nonce, lead: lead,
                                  nonce: nonce) {
        case .success(let made): send = made
        case .failure(let refusal): return act.answer(.usage, ["The text can't be sent (\(refusal))"])
        }
        // Used before it is queued: an agent at rest may take it at once, and its end finds the mention by the nonce.
        if let grant { mentions.use(grant.id, nonce: nonce, preview: send.preview) }
        watch(queue)
        guard queue.add(send, seen: true) == .held else {
            if grant != nil { mentions.ended(nonce: nonce, .failed) }
            return act.answer(.no, ["That tab takes no text now"])
        }
        limits.sent(to: tab.id, at: now())
        // A snoozed tab wakes for a message (AS9): its agent is about to work on it.
        controller.actions.wakeEarly(tab.id, because: .message)
        database()?.recordFaceMessage(id: nonce, from: caller.id, to: tab.id, session: controller.sendIdentity(tab.id).session,
                                      typed: nil, state: "held")
        // One the person asked for waits as long as it takes; Cancel is on its receipt and on the other tab's strip.
        if grant == nil {
            let limit = Self.heldLimit
            Task { @MainActor [weak queue] in
                try? await Task.sleep(for: limit)
                queue?.expire(nonce: nonce, tab: tab.id)
            }
        }
        act.answer(.ok, ["queued {s0}"], sessions: [target.session])
    }

    /// The one tab this act names, when the person mentioned it to the caller and that message isn't used yet. In the
    /// caller's own window only.
    private func mentionedTarget(_ act: Act, controller: WorkspaceWindowController,
                                 caller: TabItem) -> (tab: TabItem, session: UUID, grant: MentionGrant)? {
        guard act.relay.targets.count == 1, let session = act.relay.targets.first, let (window, tab) = find(session),
              window === controller, tab.id != caller.id else { return nil }
        return controller.ui.chats.mentions.open(from: caller.id, to: tab.id, now: now()).map { (tab, session, $0) }
    }

    /// Hears how this window's agent messages end, to keep `face_message` up to date. A mod's sends still go to the
    /// broker as before; an agent's never do (no mod sent them).
    private func watch(_ queue: AgentSendQueue) {
        // Marked on the queue itself: a new window's queue is always wrapped, never mistaken for a gone one.
        guard !queue.agentOutcomesHeard else { return }
        queue.agentOutcomesHeard = true
        let before = queue.onOutcome
        queue.onOutcome = { [weak self] send, outcome in
            guard send.sender.provenance == .agent else { return before(send, outcome) }
            self?.sendEnded(send, outcome)
        }
    }

    private func sendEnded(_ send: AgentSend, _ outcome: AgentSendQueue.Outcome) {
        for controller in windows() { controller.ui.chats.mentions.ended(nonce: send.nonce, outcome, at: now()) }
        let state = switch outcome {
        case .sent, .pasted: "typed"
        case .unconfirmed: "unconfirmed"
        case .expired: "expired"
        // Turned off, or the project's yes taken back.
        case .cancelled: "declined"
        default: "failed"
        }
        let wentIn = state == "typed" || state == "unconfirmed"
        database()?.updateFaceMessage(id: send.nonce, typed: wentIn ? now() : nil, state: state)
    }

    // MARK: read

    private func read(_ act: Act, controller: WorkspaceWindowController, caller: TabItem) {
        let found: [(tab: TabItem, session: UUID)]
        switch targets(act, controller: controller, caller: caller) {
        case .success(let list): found = list
        case .failure(let refusal): return act.refuse(refusal)
        }
        guard let tab = found.first?.tab else { return act.answer(.usage, ["read needs ALIAS"]) }
        guard [.claudeCode, .codex, .pi].contains(tab.kind) else {
            return act.answer(.usage, ["Coral can't read \(tab.kind.displayName)'s replies yet"])
        }
        let args = act.relay.args
        let mode: AgentTrees.ReadMode = args["mode"] == "turn" ? .turn(Int(args["turn"] ?? "") ?? 1) : .last
        let max = AgentTrees.replyMax(args["max"])
        let typed: String?
        // A message dropped when Coral closed: said first, then the reply as it stands (MS0.2b live test).
        var note: [String] = []
        switch AgentTrees.readAnchor(database()?.faceMessages(to: tab.id) ?? []) {
        case .notTyped: return act.answer(.no, [AgentTrees.notTypedYet])
        case .notSent(let nonce):
            note = [AgentTrees.notSent]
            typed = nonce
        case .after(let nonce): typed = nonce
        case .latest: typed = nil
        }
        let kind = tab.kind
        let sender = ModSender.agent(tab: tab.id, name: tab.agentName)
        Task { @MainActor in
            // The session id and the reply can both land a moment after the turn ends (`AgentTrees.replyPending`), so a
            // `read` right after `wait … done` looks again for a few seconds before it answers.
            let deadline = Date().addingTimeInterval(Self.replyGrace)
            while true {
                let session = controller.agentSession(tab)
                let found = await Task.detached(priority: .userInitiated) { () -> (reply: String?, pending: Bool) in
                    guard let session,
                          let file = SessionFiles().file(kind: kind, id: session.id, folder: session.folder),
                          let entries = ConversationReader.page(transcriptAt: file.path, before: nil, limit: 2_000)?.entries
                    else { return (nil, true) }
                    return (AgentTrees.reply(in: entries, mode: mode, after: typed),
                            mode == .last && AgentTrees.replyPending(in: entries))
                }.value
                if let reply = found.reply, !found.pending || Date() >= deadline {
                    act.bytes = reply.utf8.count
                    return act.answer(.ok, note + [Self.framed(reply, from: sender, max: max)])
                }
                if Date() >= deadline || (found.reply == nil && !found.pending) {
                    return act.answer(.no, note + [Self.noReply])
                }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    /// How long `read` looks again for a reply the agent hasn't written yet.
    static let replyGrace: TimeInterval = 8

    /// The reply in Coral's frame, as one line that fits the host's cap.
    static func framed(_ reply: String, from sender: ModSender, max: Int) -> String {
        var room = max
        var line = AgentSendText.replyFrame(from: sender, reply: reply, max: room)
        while line.utf8.count > FaceActCaps.lineBytes, room > 1024 {
            room -= line.utf8.count - FaceActCaps.lineBytes + 64
            line = AgentSendText.replyFrame(from: sender, reply: reply, max: room)
        }
        return line
    }

    // MARK: stop

    private func stop(_ act: Act, controller: WorkspaceWindowController, caller: TabItem) {
        switch targets(act, controller: controller, caller: caller) {
        case .failure(let refusal): act.refuse(refusal)
        case .success(let found):
            let ids = found.map(\.tab.id)
            // Claude Code at rest takes a first Ctrl-C as "press again to exit" (MS0.2: every stop of one left it
            // open): those get the second press. One mid-turn is only interrupted, as before.
            let twice = Self.pressTwice(found.map(\.tab))
            controller.stopTabs(ids)
            // Answer once each agent left, or after 2 s, saying which: a `list` right after then agrees with it.
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !twice.isEmpty {
                    try? await Task.sleep(for: Self.secondPress)
                    let left = twice.filter { !self.hasEnded($0) }
                    if !left.isEmpty { controller.stopTabs(left) }
                }
                for _ in 0..<Self.stopSteps where !ids.allSatisfy(self.hasEnded) {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                act.answer(.ok, AgentTrees.stopLines(ended: ids.map(self.hasEnded)), sessions: found.map(\.session))
            }
        }
    }

    // MARK: list

    private func list(_ act: Act, controller: WorkspaceWindowController, caller: TabItem) {
        let model = controller.model
        var ordered = model.projects.flatMap { model.sidebarOrder($0.id) }
        let seen = Set(ordered.map(\.id))
        ordered += model.tabs.filter { !seen.contains($0.id) }
        // The tree's tabs with a terminal, in sidebar order, as many as one answer names.
        let mine = AgentTrees.listed(caller: caller.id, tabs: ordered, runKey: { model.launches[$0]?.resumeKey }).compactMap { tab in
            controller.store.session(of: tab.id).map { (tab, $0) }
        }
        let shown = Array(mine.prefix(FaceActCaps.targets))
        act.targets = shown.map(\.0.id)
        var lines = shown.enumerated().map {
            AgentTrees.listLine(index: $0.offset, tab: $0.element.0, ended: hasEnded($0.element.0.id))
        }
        if mine.count > shown.count { lines.append("\(mine.count - shown.count) more") }
        act.answer(.ok, lines, sessions: shown.map(\.1))
    }

    // MARK: group

    private func group(_ act: Act, controller: WorkspaceWindowController, caller: TabItem) {
        let args = act.relay.args
        let model = controller.model
        let actions = controller.actions
        let lead = AgentSendText.name(caller.otherName, limit: 40)
        let op = args["op"] ?? ""
        // Every op names only tabs of the caller's tree, on the run they were started with.
        let found: [(tab: TabItem, session: UUID)]
        switch targets(act, controller: controller, caller: caller) {
        case .success(let list): found = list
        case .failure(let refusal): return act.refuse(refusal)
        }
        func moved(_ words: String) {
            controller.ui.showToast(Toast(text: words, action: "Undo", key: "⌘Z", undoesMove: true))
        }
        if op == "new" {
            guard let name = AgentTrees.groupName(args["name"]) else { return act.answer(.usage, ["group new needs a NAME"]) }
            guard caller.groupID == nil else { return act.answer(.usage, ["This tab is in a group already; use group add"]) }
            guard found.allSatisfy({ $0.tab.projectID == caller.projectID && $0.tab.groupID == nil }) else {
                return act.answer(.usage, ["group new takes loose tabs of this tab's project"])
            }
            guard actions.groupTabs([caller.id] + found.map(\.tab.id), name: name, announce: .canvas) != nil else {
                return act.answer(.no, ["Those tabs couldn't be grouped"])
            }
            moved("\(lead) grouped \(found.count + 1) tabs as “\(name)”")
            return act.answer(.ok, ["grouped"])
        }
        guard let groupID = caller.groupID, let group = model.group(groupID) else {
            return act.answer(.usage, ["This tab isn't in a group"])
        }
        switch op {
        case "rename":
            guard let name = AgentTrees.groupName(args["name"]) else { return act.answer(.usage, ["group rename needs a name"]) }
            let old = group.name
            actions.renameGroup(groupID, to: name)
            controller.ui.showToast(Toast(text: "\(lead) renamed the group", action: "Undo"), action: { [weak actions] in
                actions?.renameGroup(groupID, to: old)
            })
            act.answer(.ok, ["renamed"])
        case "add":
            guard let target = found.first else { return act.answer(.usage, ["group add needs ALIAS"]) }
            // Never another project's tab, never a tab the person put away.
            guard target.tab.projectID == group.projectID, !model.isPutAway(target.tab.id) else {
                return act.answer(.usage, ["group add takes a tab of this group's project"])
            }
            guard target.tab.groupID != groupID else { return act.answer(.ok, ["added {s0}"], sessions: [target.session]) }
            guard actions.moveTab(target.tab.id, toGroup: groupID) else { return act.answer(.no, ["That tab didn't move"]) }
            moved("\(lead) moved \(AgentSendText.name(target.tab.otherName, limit: 40)) into \(group.name)")
            act.answer(.ok, ["added {s0}"], sessions: [target.session])
        case "remove":
            guard let target = found.first else { return act.answer(.usage, ["group remove needs ALIAS"]) }
            guard target.tab.groupID == groupID else { return act.answer(.usage, ["That tab isn't in this group"]) }
            guard actions.moveTab(target.tab.id, toGroup: nil) else { return act.answer(.no, ["That tab didn't move"]) }
            moved("\(lead) moved \(AgentSendText.name(target.tab.otherName, limit: 40)) out of \(group.name)")
            act.answer(.ok, ["removed {s0}"], sessions: [target.session])
        default:
            act.answer(.usage, ["group: rename, add, remove or new"])
        }
    }

    // MARK: Journal

    /// One `agent_event` line per act: the caller and target tabs, byte counts and the outcome. Never text.
    private func journal(_ relay: FaceActRelay, caller: TabItem?, targets: [String], bytes: Int, code: FaceExit) {
        guard let database = database() else { return }
        let kind: AgentEventKind = switch relay.verb {
        case .start: .faceStart
        case .send: .faceSend
        case .read: .faceRead
        case .stop: .faceStop
        case .list, .wait: .faceList
        case .group: .faceGroup
        case .preview: .facePreview
        #if MISSIONS
        case .mission: .faceMission
        #endif
        }
        let detail = Self.journalDetail(targets: targets, bytes: bytes, code: code)
        let record = AgentEventRecord(eventID: "face-" + relay.id.uuidString, kind: kind, time: now(),
                                      agent: caller?.kind.rawValue ?? "unknown", sessionID: relay.caller.uuidString,
                                      tabID: caller?.id, detail: detail)
        _ = try? database.append(record)
    }

    /// `{"targets":[…],"bytes":N,"outcome":"ok"}`: ids and numbers only.
    static func journalDetail(targets: [String], bytes: Int, code: FaceExit) -> String {
        let outcome = switch code {
        case .ok: "ok"
        case .no: "no"
        case .usage: "usage"
        case .noWindow: "noWindow"
        case .limit: "limit"
        case .notFromTab: "notFromTab"
        case .off: "off"
        }
        let object: [String: Any] = ["targets": targets, "bytes": bytes, "outcome": outcome]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    /// The host's cap on one answer line (`FaceActCaps.lineBytes`), for the tests, whose target holds its own copy of
    /// the wire types.
    static let lineCap = FaceActCaps.lineBytes

    #if DEBUG
    /// A relay as the host would send it, for the tests: `verb` by its word, from a session no window holds.
    static func sampleRelay(_ verb: String, args: [String: String] = [:]) -> FaceActRelay {
        FaceActRelay(id: UUID(), verb: FaceVerb(rawValue: verb) ?? .list, args: args, caller: UUID(), targets: [])
    }

    /// Tests start clean.
    func reset() {
        limits = AgentActLimits()
        keepLoose = []
        booting = [:]
    }
    #endif
}

#if MISSIONS
// MS2.1: the `mission` verb's glue (MissionTools.swift has the rules and the store side).
extension AgentActs {
    func missionAct(_ act: Act, controller: WorkspaceWindowController, caller: TabItem) {
        guard Missions.isOn else { return act.answer(.off, [MissionTools.offWords]) }
        guard let database = database() else { return act.answer(.no, ["Coral's store isn't open"]) }
        guard let state = try? database.missionToolState() else { return act.answer(.no, ["Coral couldn't read its missions"]) }
        let role = MissionTools.role(of: caller.id, missions: state.missions, steps: state.steps)
        if role == .none, act.relay.args["op"] == "status",
           let lines = MissionTools.heldLines(for: caller.id, missions: state.missions, steps: state.steps) {
            return act.answer(.ok, lines)
        }
        let effect: MissionTools.Effect
        switch MissionTools.decide(act.relay.args, role: role, steps: state.steps) {
        case .failure(let refusal): return act.answer(refusal.code, [refusal.words])
        case .success(let decided): effect = decided
        }
        if case .create = effect {
            let project = controller.model.launches[caller.id]?.projectFolder ?? ""
            // Started by Coral with its guard, or typed in the tab with Coral's hooks and its guard seen running (this
            // propose went through it).
            let session = controller.store.session(of: caller.id)?.uuidString
            let guarded = isGuarded(caller.id, project) || session.map(guardRan) == true
            if let refusal = MissionTools.leadRefusal(kind: caller.kind, guarded: guarded) {
                return act.answer(refusal.code, [refusal.words])
            }
            // The guard holds the new lead's edits before Coral says it leads (`syncGuard` after, from the store).
            let leads = state.missions.filter { MissionState.led.contains($0.state) }.compactMap(\.record.leadTab) + [caller.id]
            do { try setLeads(Set(leads.flatMap(guardIDs))) } catch {
                return act.answer(.no, [MissionTools.leadUnguarded])
            }
        }
        // A propose syncs after its own write, below: a sync now would take back the lead file set above.
        var syncNow = true
        defer { if syncNow { syncGuard(database) } }
        let files = missionFiles
        do {
            switch effect {
            case .create(_, _, let body), .replace(_, _, _, let body):
                // One propose of a lead at a time: the files are read between its checks and its write.
                guard !proposing.contains(caller.id) else { return act.answer(.no, ["A plan from this tab is being saved"]) }
                proposing.insert(caller.id)
                syncNow = false
                // MS3.1: the shaper reads the repo's files first (off the main thread), then the plan is written with
                // its shape, so the lead hears how many steps may run before it starts one.
                let folder = (try? database.projects().first { $0.id == caller.projectID }?.folder) ?? nil
                // A new mission takes Settings › Missions as they are now; a new version keeps the mission's own.
                let limits = missionLimits()
                var maxAgents = limits.maxAgents
                if case .replace(let id, _, _, _) = effect, let mission = state.missions.first(where: { $0.id == id }) {
                    maxAgents = mission.record.maxAgents
                }
                let limit = maxAgents
                Task { @MainActor [weak self] in
                    var files: [String]?
                    if let folder { files = await GitChanges.projectFiles(folder) }
                    guard let self else { return }
                    if let folder { await self.refreshRoles(folder) }
                    defer {
                        self.proposing.remove(caller.id)
                        self.syncGuard(database)
                    }
                    do {
                        try self.writeProposal(act, effect: effect, body: body, caller: caller, database: database,
                                               repoFiles: files ?? [], maxAgents: limit, limits: limits)
                    } catch {
                        act.answer(.no, ["Coral couldn't save that: \(AgentSendText.name("\(error)", limit: 120))"])
                    }
                }
            case .revise(let mission, let steps, let body):
                guard !proposing.contains(caller.id) else { return act.answer(.no, ["A plan from this tab is being saved"]) }
                proposing.insert(caller.id)
                syncNow = false
                act.bytes = (body?.utf8.count ?? 0) + (act.relay.args["steps"]?.utf8.count ?? 0)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    defer {
                        self.proposing.remove(caller.id)
                        self.syncGuard(database)
                    }
                    await self.revise(act, mission: mission, steps: steps, body: body, database: database)
                }
            case .start(let mission, let step, let key):
                // A new version being saved may drop this step (the MS3 audit): its start waits for the write.
                guard !proposing.contains(caller.id) else { return act.answer(.no, ["A plan from this tab is being saved"]) }
                // MS3.7: a fresh read first, so a start never goes past the mission's limit by more than a read.
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let refusal = await self.spendRefusal(mission: mission.id, step: step.id, database: database) {
                        return act.answer(.limit, [refusal])
                    }
                    self.startStep(act, controller: controller, caller: caller, mission: mission, step: step, key: key)
                }
            case .done(let missionID, let step):
                try database.moveStep(step, to: .done, at: now())
                act.answer(.ok, ["done: the lead hears it"])
                // The lead hears it as a message from Coral, typed at its next stop (any lead: Claude Code, Codex, pi),
                // so a lead that stopped waiting still starts what comes next.
                if let after = try? database.missionToolState(),
                   let mission = after.missions.first(where: { $0.id == missionID }), let lead = mission.record.leadTab,
                   let finished = after.steps.first(where: { $0.id == step }) {
                    tell(lead, MissionTools.doneNote(mission, step: finished, steps: after.steps), as: .coral)
                }
            case .ask(let mission, let questions):
                let ids = try database.writeDecisions(mission: mission, questions: questions, at: now())
                act.answer(.ok, ["asked \(ids.count): the person's answers come to you as a message"])
            case .ready(let mission, _):
                try database.writeReadyToLand(mission: mission, at: now())
                act.answer(.ok, ["ready: Coral lands only on the person's click, and never pushes"])
            case .status(let mission):
                let steps = (try? database.missionToolState().steps) ?? state.steps
                act.answer(.ok, MissionTools.statusLines(mission, steps: steps))
            case .usage(let mission):
                let usage = TerminalUsage.app
                let folder = projectFolder(caller.projectID)
                Task { @MainActor in
                    await usage.readForAgent()
                    // 4.0: the lead reads usage before it proposes (its guide says so), so its rules come with it.
                    if let folder { await self.refreshRoles(folder) }
                    let rules = self.roleRules(.lead, folder)
                    switch MissionUsage.lines(usage.tools, consented: usage.consented && !usage.isSample,
                                              maxAgents: mission?.record.maxAgents,
                                              spendLimit: mission?.record.spendLimit, now: self.now()) {
                    case .success(let lines): act.answer(.ok, rules.isEmpty ? lines : lines + ["", rules])
                    case .failure(let refusal): act.answer(refusal.code, [refusal.words] + (rules.isEmpty ? [] : ["", rules]))
                    }
                }
            }
        } catch {
            act.answer(.no, ["Coral couldn't save that: \(AgentSendText.name("\(error)", limit: 120))"])
        }
    }

    /// `propose`'s write (create or a new version), with the shaper's answer for `files`.
    private func writeProposal(_ act: Act, effect: MissionTools.Effect, body: String?, caller: TabItem,
                               database: TerminalDatabase, repoFiles: [String], maxAgents: Int,
                               limits: MissionLimits) throws {
        let files = missionFiles
        let steps: [FaceMissionStep] = switch effect {
        case .create(_, let s, _), .replace(_, _, let s, _): s
        default: []
        }
        // MS3.8: the splits the person undid in this project.
        let held = ((try? database.tasteRules()) ?? []).filter { $0.project == caller.projectID }
        let shape = MissionShaper.shape(MissionTools.shaperSteps(steps), files: repoFiles, maxAgents: maxAgents, held: held)
        var id = UUID().uuidString
        if case .replace(let mission, _, _, _) = effect { id = mission }
        // The secret pass on the plan too (the MS2 audit): it is shown to the person and read back by agents.
        let hash = try body.map { try files.writePlan(MissionTools.withoutSecrets($0), mission: id) }
        act.bytes = (body?.utf8.count ?? 0) + (act.relay.args["steps"]?.utf8.count ?? 0)
        let written = try database.writeProposedPlan(effect, project: caller.projectID, lead: caller, planHash: hash,
                                                     missionID: id, shape: shape, limits: limits, at: now())
        // MS2.4: the lead's words for each step, in the mission's private folder; Coral adds the rest at start.
        if case .create(_, let steps, _) = effect { try writeLeadWords(steps, mission: written, files: files) }
        if case .replace(_, _, let steps, _) = effect {
            // A new version's words only: an old version's brief for a key it keeps never comes back.
            try files.removeBriefs(written)
            try writeLeadWords(steps, mission: written, files: files)
        }
        let after = try database.missionToolState()
        guard let mission = after.missions.first(where: { $0.id == written }) else {
            return act.answer(.no, ["Coral couldn't read the plan back"])
        }
        let lines = MissionTools.statusLines(mission, steps: after.steps)
        // Ask first (MS3.6): no start until the person's Start; `statusLines` already says so.
        let first = mission.waitsForStart ? nil : after.steps.filter { $0.record.missionID == written && $0.waitsFor == nil }
            .min { $0.record.position < $1.record.position }
            .map { "next: start_step \(MissionTools.key(of: $0, mission: written))" }
        let leads = effect.isCreate ? [MissionTools.leadsNow] : []
        act.answer(.ok, lines + [MissionTools.shapeLine(shape)] + leads + [first].compactMap { $0 })
    }

    /// The guard follows the store: the lead of every mission not landed, stopped or interrupted leads (MS2.3), and each
    /// step at work in such a mission has its brief (MS2.4); no one else has either. With Missions off, no one does.
    func syncGuard(_ database: TerminalDatabase) {
        guard missionsOn() else {
            try? setLeads([])
            try? setBriefs([:])
            MissionCards.shared.clear()
            missionsMetering(false)
            return
        }
        // A failed read keeps the guard as it is (fail closed): clearing it would free every lead to write files.
        guard let state = try? database.missionToolState() else { return }
        let previous = (try? database.previousVersions(state.missions.map(\.id))) ?? [:]
        MissionCards.shared.update(missions: state.missions, steps: state.steps, previous: previous,
                                   meters: (try? database.spendMeters()) ?? [:])
        let led = state.missions.filter { MissionState.led.contains($0.state) }
        // MS3.7: usage reads keep the card's pace while a mission's spend is metered.
        missionsMetering(state.missions.contains { [.running, .reviewing].contains($0.state) })
        // A tab whose plan is being saved leads already (the propose set its guard before the git scan).
        try? setLeads(Set((led.compactMap(\.record.leadTab) + proposing).flatMap(guardIDs)))
        // 4.0: after a launch the role cache is empty; read the led projects' files once, then build the briefs again
        // with their rules (a brief is re-handed at every session start, so it must carry them).
        let unread = Set(led.compactMap { projectFolder($0.record.projectID) }.filter(rolesNeedRead))
        if !unread.isEmpty {
            Task { @MainActor [weak self] in
                guard let self else { return }
                for folder in unread { await self.refreshRoles(folder) }
                // Only once they read: a read that left one unread must not loop.
                if !unread.contains(where: self.rolesNeedRead) { self.syncGuard(database) }
            }
        }
        var briefs: [String: String] = [:]
        for step in state.steps where MissionTools.busy.contains(step.state) {
            guard let tab = step.record.tabID,
                  let mission = led.first(where: { $0.id == step.record.missionID }) else { continue }
            let text = briefText(mission: mission, step: step, steps: state.steps)
            for id in guardIDs(tab) { briefs[id] = text }
        }
        try? setBriefs(briefs)
    }

    /// Stop (⌘.), the person's only hard interrupt: written first (`stopMission`), then the guard follows (the lead is
    /// free and the steps' briefs go), then each step's agent is stopped as `stop` stops one. Returns those tabs.
    @discardableResult
    func stopMission(_ id: String) throws -> [String] {
        guard let database = database() else { throw MissionError.notFound(id) }
        let stopped = try database.stopMission(id, at: now())
        // Messages already waiting for those agents never go in: the person's Stop is the last word.
        for controller in windows() { controller.ui.chats.sends.cancelAgentSends(tabs: Set(stopped.tabs)) }
        syncGuard(database)
        stopAgents(stopped.tabs)
        #if CORAL_MEMORY
        scheduleMissionWorkstreamRecord(id, outcome: .stopped, database: database)
        #endif
        return stopped.tabs
    }

    /// Closes a mission's private `plan.md` and `briefs/`, recording a redacted `projects/<slug>/missions/<id>.md`
    /// summary first when Coral Memory is enabled (`MEM5.1`).
    @discardableResult
    func closeMission(_ id: String) throws -> MissionFiles.Closed {
        #if CORAL_MEMORY
        if let database = database() {
            scheduleMissionWorkstreamRecord(id, outcome: .closed, database: database)
        }
        #endif
        return try missionFiles.close(id)
    }

    #if CORAL_MEMORY
    private var shouldRecordMissionMemory: Bool {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            return true
        }
        return memoryRoot.standardizedFileURL.path != MemoryExtension.defaultRootURL().standardizedFileURL.path
    }

    func flushMissionMemoryTasks() async {
        await missionMemoryTask?.value
    }

    func scheduleMissionWorkstreamRecord(
        _ id: String,
        outcome: MissionMemoryRecorder.Outcome,
        database: TerminalDatabase
    ) {
        guard shouldRecordMissionMemory,
              let snap = MissionMemoryRecorder.snapshot(
                  missionID: id,
                  outcome: outcome,
                  database: database,
                  files: missionFiles,
                  at: now()
              ) else {
            return
        }
        if outcome == .closed,
           snap.mission.state == .landed,
           snap.planMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return
        }
        let previous = missionMemoryTask
        let root = memoryRoot
        let binary = memoryBinary
        missionMemoryTask = Task {
            await previous?.value
            _ = await MissionMemoryRecorder.record(snap, root: root, binary: binary)
        }
    }

    /// Records a Mission workstream summary (`projects/<slug>/missions/<id>.md`) and returns `true` when written.
    @discardableResult
    func recordMissionWorkstream(
        _ id: String,
        outcome: MissionMemoryRecorder.Outcome,
        database explicitDB: TerminalDatabase? = nil
    ) async -> Bool {
        guard shouldRecordMissionMemory,
              let db = explicitDB ?? database(),
              let snap = MissionMemoryRecorder.snapshot(
                  missionID: id,
                  outcome: outcome,
                  database: db,
                  files: missionFiles,
                  at: now()
              ) else {
            return false
        }
        await missionMemoryTask?.value
        return await MissionMemoryRecorder.record(snap, root: memoryRoot, binary: memoryBinary)
    }
    #endif

    /// Stop pressed on the card: a failure is said in a toast in the lead's window, never thrown at the view.
    func stopMissionFromCard(_ id: String) {
        do { try stopMission(id) } catch {
            WorkspaceWindowController.current?.ui.showToast(Toast(text: "Coral couldn't stop the mission", dot: true))
        }
    }

    // MARK: Budget (MS3.7)

    /// Plan usage to meter with: this Mac's, read now within the store's minute; nil without the person's yes.

    /// A usage read: every running mission's meters move on; one past its limit pauses, and its lead hears why.
    func meterSpend(_ tools: [ToolUsage]) {
        guard missionsOn(), let database = database(), let paused = try? database.readSpend(tools, at: now()),
              !paused.isEmpty else { return }
        tellPaused(paused, database: database)
        syncGuard(database)
    }

    private func tellPaused(_ ids: [String], database: TerminalDatabase) {
        guard let state = try? database.missionToolState(), let meters = try? database.spendMeters() else { return }
        for id in ids {
            guard let mission = state.missions.first(where: { $0.id == id }), let lead = mission.record.leadTab,
                  let limit = mission.record.spendLimit else { continue }
            let vendors = MissionSpend.pausing(meters[id] ?? [], limit: limit, mission: mission, steps: state.steps)
            tell(lead, MissionSpend.pausedNote(vendors: vendors, limit: limit))
        }
    }

    /// Before a step starts: read usage, meter (from now, for a first start), and refuse a start past the limit.
    func spendRefusal(mission id: String, step stepID: String, database: TerminalDatabase) async -> String? {
        guard let tools = await usageForSpend() else { return nil }
        guard let paused = try? database.readSpend(tools, starting: id, at: now()) else { return nil }
        if !paused.isEmpty {
            tellPaused(paused, database: database)
            syncGuard(database)
        }
        guard let state = try? database.missionToolState(), let mission = state.missions.first(where: { $0.id == id }),
              let step = state.steps.first(where: { $0.id == stepID }) else { return nil }
        if mission.state == .paused { return MissionTools.heldLines(for: mission.record.leadTab ?? "", missions: [mission],
                                                                    steps: state.steps)?.last }
        let meters = (try? database.spendMeters())?[id] ?? []
        return MissionSpend.startRefusal(meters, limit: mission.record.spendLimit, mission: mission, step: step)
    }

    /// Add 5% on the budget card: the limit goes up; with room again the mission runs and the lead hears it.
    @discardableResult
    func addSpend(_ id: String, percent: Int = 5) -> String? {
        guard missionsOn(), let database = database() else { return MissionTools.offWords }
        do {
            let state = try database.addSpend(id, percent: percent, at: now())
            syncGuard(database)
            if state == .running, let mission = try database.missionToolState().missions.first(where: { $0.id == id }),
               let lead = mission.record.leadTab {
                tell(lead, "The person raised this mission's limit to \(mission.record.spendLimit ?? 0)% of their week: "
                     + "it runs again. Carry on with the steps left.")
            }
            return nil
        } catch {
            return "Coral couldn't raise the limit"
        }
    }

    /// Finish with the vendor that has room: the mission runs again and every unfinished step on a paused vendor
    /// restarts on it through Edit's Apply, keeping its work.
    func finishWithVendor(_ id: String) async -> String? {
        guard missionsOn(), let database = database(), let state = try? database.missionToolState(),
              let mission = state.missions.first(where: { $0.id == id }), let limit = mission.record.spendLimit,
              let meters = try? database.spendMeters()[id] ?? [] else { return MissionTools.offWords }
        let pausing = MissionSpend.pausing(meters, limit: limit, mission: mission, steps: state.steps)
        guard let room = MissionSpend.room(meters, limit: limit), !pausing.isEmpty else {
            return "No other vendor has room in this mission's limit"
        }
        do { try database.resumeFromBudget(id, at: now()) } catch { return "Coral couldn't resume the mission" }
        guard let running = try? database.missionToolState(),
              let resumed = running.missions.first(where: { $0.id == id }) else { return "Coral couldn't read the mission" }
        let finish = MissionSpend.finishDraft(mission: resumed, steps: running.steps, pausing: pausing, to: room)
        // Coral's move, not the person's routing taste (the MS3 review).
        let outcome = await applyMissionEdit(finish.draft, answers: finish.answers, keepsTaste: false)
        guard outcome == .applied else {
            // Nothing moved: it stays paused at its limit, as it was.
            try? database.repauseForBudget(id, at: now())
            syncGuard(database)
            if case .failed(let words) = outcome { return words }
            return "Coral couldn't move the steps"
        }
        return nil
    }

    func budgetFromCard(_ id: String, _ pick: MissionBudgetPick) {
        Task { @MainActor in
            let words: String? = switch pick {
            case .add: addSpend(id)
            case .finish: await finishWithVendor(id)
            case .stop: (try? stopMission(id)) == nil ? "Coral couldn't stop the mission" : nil
            }
            if let words { WorkspaceWindowController.current?.ui.showToast(Toast(text: words, dot: true)) }
        }
    }

    /// Start on an Ask first card (MS3.6, Figma M1.5): the person's yes is written, then the lead hears which steps it
    /// may start. Returns why not, for a toast.
    @discardableResult
    func startMission(_ id: String) -> String? {
        guard missionsOn(), let database = database() else { return MissionTools.offWords }
        do {
            guard try database.personStarted(id, at: now()) else { return "This plan isn't waiting for Start" }
            syncGuard(database)
            let state = try database.missionToolState()
            if let mission = state.missions.first(where: { $0.id == id }), let lead = mission.record.leadTab {
                tell(lead, MissionTools.startedNote(mission, steps: state.steps))
            }
            return nil
        } catch {
            return "Coral couldn't start the mission"
        }
    }

    func startMissionFromCard(_ id: String) {
        if let words = startMission(id) {
            WorkspaceWindowController.current?.ui.showToast(Toast(text: words, dot: true))
        }
    }

    /// Resume on an Interrupted card: back where it was cut off (MS1.4), and the guard follows.
    func resumeMission(_ id: String) {
        guard let database = database() else { return }
        do { try database.resumeMission(id, at: now()) } catch {
            WorkspaceWindowController.current?.ui.showToast(Toast(text: "Coral couldn't resume the mission", dot: true))
        }
        syncGuard(database)
    }

    /// Ctrl-C in each tab, twice for Claude Code at rest (`pressTwice`), in whichever window holds it.
    private func stopAgents(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        for controller in windows() {
            let tabs = controller.model.tabs.filter { ids.contains($0.id) }
            guard !tabs.isEmpty else { continue }
            let twice = Self.pressTwice(tabs)
            controller.stopTabs(tabs.map(\.id))
            guard !twice.isEmpty else { continue }
            Task { @MainActor [weak self, weak controller] in
                try? await Task.sleep(for: Self.secondPress)
                guard let self, let controller else { return }
                let left = twice.filter { !self.hasEnded($0) }
                if !left.isEmpty { controller.stopTabs(left) }
            }
        }
    }

    /// At launch, once the window holds the host's sessions again (MS1.4, MS1.5): missions whose agents are gone are
    /// marked Interrupted, mission folders with no mission go, and the guard follows the store. `liveTabs` are the tabs
    /// whose host session is still alive, never the saved rows.
    @discardableResult
    func missionsLaunched(liveTabs: Set<String>) throws -> (recovered: MissionRecovery.Plan, swept: [String]) {
        guard let database = database() else { return (MissionRecovery.Plan(), []) }
        defer { syncGuard(database) }
        let plan = try database.recoverMissions(liveTabs: liveTabs, at: now())
        let known = try database.writer.read { try String.fetchAll($0, sql: "SELECT id FROM mission") }
        let swept = try missionFiles.sweep(keeping: Set(known))
        return (plan, swept)
    }

    /// The ids the guard may know a tab's agent by: the tab's own (an agent Coral started), and its terminal session's
    /// (an agent typed in it, `agent-launch.sh`).
    func guardIDs(_ tab: String) -> [String] {
        [tab] + [find(caller: tab)?.store.session(of: tab)?.uuidString].compactMap { $0 }
    }

    /// A step's brief, with the lead's words for it when they are there.
    func briefText(mission: Mission, step: MissionStep, steps: [MissionStep]) -> String {
        let words = try? missionFiles.readBrief(mission: mission.id, step: step.id)
        return MissionTools.brief(mission: mission, step: step, key: MissionTools.key(of: step, mission: mission.id),
                                  steps: steps, leadWords: words ?? nil,
                                  roleRules: roleRules(.worker, projectFolder(mission.record.projectID)))
    }

    /// 4.0: the project's folder, for its role files.
    func projectFolder(_ projectID: String) -> String? {
        ((try? database()?.projects().first { $0.id == projectID }?.folder) ?? nil)
    }

    private func writeLeadWords(_ steps: [FaceMissionStep], mission: String, files: MissionFiles) throws {
        for step in steps {
            guard let words = step.brief else { continue }
            try files.writeBrief(MissionTools.withoutSecrets(words), mission: mission, step: MissionTools.stepID(mission: mission, key: step.key))
        }
    }

    /// `start-step`: a `start` of the step's agent with its brief, in a worktree on the step's branch, through the very
    /// path `start` takes; once its tab is open the step records it.
    /// `restart` (MS3.3): the step was held by an edit's write (running, no tab), so no reserve; `folder` keeps its
    /// worktree (a new agent on the kept work), nil makes a fresh one; `note` goes before its brief.
    private func startStep(_ act: Act, controller: WorkspaceWindowController, caller: TabItem, mission: Mission,
                           step: MissionStep, key: String, restart: (folder: String?, note: String)? = nil) {
        let branch = step.record.branch ?? MissionTools.branch(mission: mission.id, key: key)
        guard let database = database() else { return act.answer(.no, ["Coral's store isn't open"]) }
        if restart == nil {
            do {
                if let refusal = try database.reserveStep(mission: mission.id, step: step.id, maxAgents: mission.atOnce,
                                                          at: now()) {
                    return act.answer(refusal.code, [refusal.words])
                }
            } catch {
                return act.answer(.no, ["Coral couldn't hold the step: \(AgentSendText.name("\(error)", limit: 120))"])
            }
        }
        let steps = try? database.missionToolState().steps
        var task = briefText(mission: mission, step: step, steps: steps ?? [step])
        if let note = restart?.note { task = MissionTools.withoutSecrets(note) + "\n\n" + task }
        var args = ["kind": step.record.agent ?? "default", "task": task,
                    "worktree": MissionTools.branch(mission: mission.id, key: key), "name": AgentSendText.name(step.record.title, limit: 60)]
        if let model = step.record.model { args["model"] = model }
        let relay = FaceActRelay(id: act.relay.id, verb: .start, args: args, caller: act.relay.caller, targets: [])
        final class Holder { var act: Act? }
        let holder = Holder()
        let inner = Act(relay: relay, reply: { [weak self] answer in
            if answer.code != .ok || holder.act?.targets.first == nil, let self {
                try? self.database()?.releaseStep(step.id, at: self.now())
            }
            if answer.code == .ok, let self, let tab = holder.act?.targets.first {
                let launch = self.find(caller: tab)?.model.launches[tab]
                // The branch git made ("-2" when the name was taken), or the kept one when it started in its worktree.
                let kept = try? self.database()?.writeStepStarted(mission: mission.id, step: step.id, tab: tab,
                                                                  branch: launch?.worktree?.branch ?? branch,
                                                                  worktree: launch?.workingFolder, agent: step.record.agent ?? "default",
                                                                  model: step.record.model, at: self.now())
                // Stopped, paused or waiting for Start while it opened (the MS3 audit): the agent doesn't run.
                if kept == false { self.stopAgents([tab]) }
                // Its brief is there for the next time its session starts (restart, resume, compaction).
                if let database = self.database() { self.syncGuard(database) }
            }
            act.targets = holder.act?.targets ?? []
            act.answer(answer.code, answer.lines, sessions: answer.sessions)
        }, journal: { [weak self] caller, targets, bytes, code in
            self?.journal(relay, caller: caller, targets: targets, bytes: bytes, code: code)
        })
        holder.act = inner
        start(inner, controller: controller, caller: caller, place: restart?.folder.map { .folder($0) })
    }

    // MARK: Edit (MS3.3)

    enum EditOutcome: Equatable {
        case applied
        /// Changed steps whose agents have work: the person picks keep or clean for each, then Apply again.
        case asks([String])
        case failed(String)
    }

    /// Apply on the edit form: what changed is written in one checked transaction, then only those steps' agents
    /// stop and restart (unchanged ones keep going), and the lead hears what the person changed.
    /// `by` (MS3.4): the person's Edit, the lead's new version (`words`: its briefs and plan, written once it applies),
    /// or the person's Undo changes. The lead hears the person's changes as a message; its own come back as its answer.
    /// `note`: what a restarted agent hears before its brief, in place of the edit's own note (Undo split, MS3.8).
    func applyMissionEdit(_ draft: MissionEdit.Draft, answers: [String: MissionEdit.Keep], by: MissionChange.By = .person,
                          words: (steps: [FaceMissionStep], body: String?)? = nil, note custom: String? = nil,
                          leadNote customLead: String? = nil, keepsTaste: Bool = true) async -> EditOutcome {
        guard missionsOn(), let database = database() else { return .failed(MissionTools.offWords) }
        guard let before = try? database.missionToolState(),
              let mission = before.missions.first(where: { $0.id == draft.missionID }) else {
            return .failed("Coral couldn't read the mission")
        }
        let changes = MissionEdit.changes(original: before.steps, draft: draft)
        let folder = (try? database.projects().first { $0.id == mission.record.projectID }?.folder) ?? nil
        var hasWork = Set(answers.keys)
        for step in before.steps where step.record.missionID == mission.id && changes[step.id] == .changed
            && step.record.tabID != nil && answers[step.id] == nil {
            if await Self.hasWork(step, project: folder) { hasWork.insert(step.id) }
        }
        // Read again after git: the plan and the check in the write are made from the same steps.
        guard let state = try? database.missionToolState() else { return .failed("Coral couldn't read the mission") }
        // A changed step that got its agent during the git reads wasn't probed: unknown counts as work (the MS3 review).
        for step in state.steps where step.record.missionID == mission.id && changes[step.id] == .changed
            && step.record.tabID != nil && answers[step.id] == nil
            && before.steps.first(where: { $0.id == step.id })?.record.tabID != step.record.tabID {
            hasWork.insert(step.id)
        }
        let plan = MissionEdit.plan(original: state.steps, draft: draft, hasWork: hasWork, answers: answers)
        if !plan.asks.isEmpty { return .asks(plan.asks) }
        let ids: [String: String]
        do {
            ids = try database.writeMissionEdit(draft, plan: plan, seen: draft.seen ?? MissionEdit.seen(state.steps, mission: mission.id),
                                                by: by, at: now())
        } catch let error as MissionEditError {
            return .failed(Self.words(error))
        } catch {
            return .failed("Coral couldn't save the edit")
        }
        if let words { writeRevisedWords(words.steps, body: words.body, mission: mission.id, database: database) }
        // MS3.8: what the person's own Edit shows of their taste (a merge counts like an Undo split).
        if by == .person, keepsTaste {
            try? database.keepTaste(MissionTaste.notes(fromEdit: draft, original: state.steps, project: mission.record.projectID),
                                    mission: mission.id, at: now())
        }
        let tabs = plan.acts.map { act -> String in
            switch act {
            case .brief(_, let tab), .newAgent(_, let tab, _), .fresh(_, let tab), .stop(_, let tab): tab
            }
        }
        // A message the lead queued for a restarting agent would land on the old step: the edit is the last word.
        for controller in windows() { controller.ui.chats.sends.cancelAgentSends(tabs: Set(tabs)) }
        syncGuard(database)
        stopAgents(tabs)
        guard let after = try? database.missionToolState(),
              let edited = after.missions.first(where: { $0.id == mission.id }) else { return .applied }
        let old = Dictionary(uniqueKeysWithValues: state.steps.map { ($0.id, $0) })
        let drafts = Dictionary(uniqueKeysWithValues: draft.steps.map { (ids[$0.id] ?? $0.id, $0) })
        let restarted = plan.acts.filter { if case .stop = $0 { false } else { true } }.count
        // After the Ctrl-C has landed (Claude Code at rest takes a second press).
        try? await Task.sleep(for: Self.secondPress + .milliseconds(300))
        for act in plan.acts {
            switch act {
            case .stop: continue
            case .brief(let id, let tab):
                guard let step = after.steps.first(where: { $0.id == id }), let was = old[id], let new = drafts[id] else { continue }
                let note = custom ?? MissionChange.restartNote(by: by, old: was, new: new, keptWork: hasWork.contains(id))
                // The lead's version is Coral's news, never framed as the person's edit (the MS3 audit).
                tell(tab, note + "\n\n" + briefText(mission: edited, step: step, steps: after.steps),
                     as: by == .lead ? .coral : .personEdit)
                // Its tab follows the new title in the sidebar (the live test: it kept the old one).
                if let controller = find(caller: tab), let current = controller.model.tabs.first(where: { $0.id == tab }),
                   let title = MissionEdit.tabTitle(current: current.title, old: was.record.title, new: step.record.title) {
                    controller.actions.retitleTab(tab, to: title)
                }
            case .newAgent(let id, _, _), .fresh(let id, _):
                guard let step = after.steps.first(where: { $0.id == id }), let was = old[id], let new = drafts[id],
                      let lead = edited.record.leadTab, let controller = find(caller: lead),
                      let caller = controller.model.tabs.first(where: { $0.id == lead }) else {
                    try? database.releaseStep(id, at: now())
                    continue
                }
                let kept: String? = if case .newAgent(_, _, let folder) = act { folder } else { nil }
                let note = custom ?? MissionChange.restartNote(by: by, old: was, new: new, keptWork: kept != nil && hasWork.contains(id))
                let relay = FaceActRelay(id: UUID(), verb: .mission, args: [:],
                                         caller: controller.store.session(of: lead) ?? UUID(), targets: [])
                let title = AgentSendText.name(step.record.title, limit: 40)
                let restart = Act(relay: relay, reply: { answer in
                    guard answer.code != .ok else { return }
                    WorkspaceWindowController.current?.ui.showToast(Toast(text: "Coral couldn't restart \(title)", dot: true))
                }, journal: { _, _, _, _ in })
                restart.caller = caller
                startStep(restart, controller: controller, caller: caller, mission: edited, step: step,
                          key: MissionTools.key(of: step, mission: edited.id), restart: (kept, note))
            }
        }
        if let lead = edited.record.leadTab, by != .lead {
            if let customLead {
                tell(lead, customLead)
                return .applied
            }
            let note = MissionEdit.leadNote(changes: changes, draft: draft, restarted: restarted)
            tell(lead, by == .undo ? note.replacingOccurrences(of: "The person edited the plan in Coral",
                                                                with: "The person undid the last change to the plan in Coral") : note)
        }
        return .applied
    }

    // MARK: Change in words (MS3.4)

    /// The lead's new version of a mission under way: Edit's draft from it, then Edit's Apply. A changed step with work
    /// waits for the person's keep-or-clean on the card (the decision of 2026-12-14); the lead hears that it waits.
    private func revise(_ act: Act, mission: Mission, steps: [FaceMissionStep], body: String?,
                        database: TerminalDatabase) async {
        guard let state = try? database.missionToolState(),
              let current = state.missions.first(where: { $0.id == mission.id }) else {
            return act.answer(.no, ["Coral couldn't read the mission"])
        }
        let draft = MissionChange.draft(MissionChange.steps(steps), mission: current, steps: state.steps)
        if let problem = MissionEdit.problems(draft).first { return act.answer(.no, [problem.words]) }
        guard MissionEdit.isEdited(original: state.steps, draft: draft) else {
            writeRevisedWords(steps, body: body, mission: mission.id, database: database)
            return act.answer(.ok, ["no change to the steps: v\(current.record.planVersion) stays"])
        }
        MissionCards.shared.pending[mission.id] = nil
        switch await applyMissionEdit(draft, answers: [:], by: .lead, words: (steps, body)) {
        case .applied:
            act.answer(.ok, appliedLines(mission.id, database: database))
        case .asks(let ids):
            MissionCards.shared.pending[mission.id] = MissionCards.Pending(draft: draft, by: .lead, asks: ids,
                                                                           words: (steps, body))
            act.answer(.ok, MissionChange.leadWaits(version: draft.planVersion + 1,
                                                    keys: ids.map { String($0.dropFirst(mission.id.count + 1)) }))
        case .failed(let words):
            act.answer(.no, [words])
        }
    }

    /// The lead's briefs and plan for the version that just applied. Best effort: the step's title and folders, which
    /// its brief always carries, are already written.
    private func writeRevisedWords(_ steps: [FaceMissionStep], body: String?, mission: String, database: TerminalDatabase) {
        let files = missionFiles
        try? writeLeadWords(steps, mission: mission, files: files)
        guard let body, let hash = try? files.writePlan(MissionTools.withoutSecrets(body), mission: mission) else { return }
        try? database.writer.write { db in
            try db.execute(sql: "UPDATE mission SET plan_hash = ? WHERE id = ?", arguments: [hash, mission])
        }
    }

    /// What the lead hears once its version applied: from the store's version before and the steps now.
    private func appliedLines(_ mission: String, database: TerminalDatabase) -> [String] {
        guard let state = try? database.missionToolState(), let record = state.missions.first(where: { $0.id == mission }),
              let previous = try? database.previousVersions([mission])[mission] else { return ["applied"] }
        let now = MissionChange.steps(state.steps, mission: mission)
        let diff = MissionChange.diff(old: previous.steps, new: now)
        let start = now.filter { diff.marks[$0.key] == [.new] }.map(\.key)
        return MissionChange.leadApplied(diff: diff, version: record.record.planVersion, restarted: previous.restarted,
                                         kept: previous.kept, start: start)
    }

    /// Undo changes (⌥⌘Z on the card): the version before comes back through Edit's Apply, as a new version.
    func undoMissionChange(_ mission: String) async -> EditOutcome {
        guard missionsOn(), let database = database() else { return .failed(MissionTools.offWords) }
        guard let state = try? database.missionToolState(),
              let current = state.missions.first(where: { $0.id == mission }),
              let previous = try? database.previousVersions([mission])[mission],
              previous.number == current.record.planVersion - 1 else { return .failed("Nothing to undo") }
        let draft = MissionChange.draft(previous.steps, mission: current, steps: state.steps)
        return await settle(draft, by: .undo, answers: [:])
    }

    /// A plain start from a mission's lead or one of its steps: refused while the mission isn't over.
    private func missionStartRefusal(_ caller: TabItem) -> MissionTools.Refusal? {
        guard missionsOn(), let database = database(), let state = try? database.missionToolState() else { return nil }
        switch MissionTools.role(of: caller.id, missions: state.missions, steps: state.steps) {
        case .none: return nil
        case .lead(let mission), .worker(let mission, _):
            guard ![.stopped, .landed].contains(mission.state) else { return nil }
            return MissionTools.Refusal(code: .no, words: "In a mission, agents start as its steps: propose_plan and start_step, "
                                        + "so Coral keeps the plan's limits and the person's Stop")
        }
    }

    // MARK: Undo split (MS3.8)

    /// The card's Undo split: the other steps stop, the first step's agent restarts with the whole plan and gathers their
    /// work from their branches; Coral changes no git state. Kept as the person's taste for the shaper.
    func undoSplit(_ missionID: String) async -> EditOutcome {
        guard missionsOn(), let database = database() else { return .failed(MissionTools.offWords) }
        guard let state = try? database.missionToolState(),
              let mission = state.missions.first(where: { $0.id == missionID }) else { return .failed("Coral couldn't read the mission") }
        let draft: MissionEdit.Draft
        switch MissionUndoSplit.draft(mission, steps: state.steps) {
        case .success(let d): draft = d
        case .failure(let refusal): return .failed(refusal.words)
        }
        guard let keeper = MissionUndoSplit.keeper(mission, steps: state.steps) else { return .failed("Nothing to undo") }
        let others = state.steps.filter { $0.record.missionID == missionID && $0.id != keeper.id }
            .sorted { $0.record.position < $1.record.position }
        let files = missionFiles
        // The keeper's brief names the others' branches and worktrees (read before Apply drops their rows).
        let own = (try? files.readBrief(mission: missionID, step: keeper.id)) ?? nil
        let words = MissionUndoSplit.briefWords(own: own.flatMap(MissionUndoSplit.ownWords),
                                                others: others.map { ($0, (try? files.readBrief(mission: missionID, step: $0.id)) ?? nil) })
        do { _ = try files.writeBrief(MissionTools.withoutSecrets(words), mission: missionID, step: keeper.id) } catch {
            return .failed("Coral couldn't write the brief")
        }
        let key = MissionTools.key(of: keeper, mission: missionID)
        let outcome = await applyMissionEdit(draft, answers: [keeper.id: .work], by: .undoSplit,
                                             note: MissionUndoSplit.restartNote(others: others.count),
                                             leadNote: MissionUndoSplit.leadNote(keeper: key, started: keeper.record.tabID != nil))
        guard case .applied = outcome else {
            // Nothing applied: the keeper's words go back to its own.
            _ = try? files.writeBrief(own ?? "", mission: missionID, step: keeper.id)
            return outcome
        }
        try? database.reshape(missionID, reason: MissionUndoSplit.reason, atOnce: 1, at: now())
        try? database.keepTaste([MissionUndoSplit.note(mission, steps: state.steps)], mission: missionID, at: now())
        syncGuard(database)
        return outcome
    }

    func undoSplitFromCard(_ id: String) {
        Task { @MainActor in
            if case .failed(let words) = await undoSplit(id) {
                WorkspaceWindowController.current?.ui.showToast(Toast(text: words, dot: true))
            }
        }
    }

    /// Before Undo changes brings an undone split back: the keeper's words lose Coral's part about the others (its
    /// restart reads them). Returns the words as they were, to put back if the version doesn't apply.
    private func beforeSplitComesBack(_ draft: MissionEdit.Draft, database: TerminalDatabase) -> [String: String] {
        guard let state = try? database.missionToolState(),
              let mission = state.missions.first(where: { $0.id == draft.missionID }),
              mission.record.shapeReason == MissionUndoSplit.reason, draft.steps.count > 1 else { return [:] }
        var was: [String: String] = [:]
        for step in state.steps where step.record.missionID == draft.missionID {
            guard let words = (try? missionFiles.readBrief(mission: draft.missionID, step: step.id)) ?? nil,
                  words.contains(MissionUndoSplit.othersMarker) else { continue }
            was[step.id] = words
            _ = try? missionFiles.writeBrief(MissionUndoSplit.ownWords(words) ?? "", mission: draft.missionID, step: step.id)
        }
        return was
    }

    /// After Undo changes brought an undone split back: it splits again, and that undo no longer counts as taste.
    private func afterSplitCameBack(_ missionID: String, database: TerminalDatabase) {
        guard let state = try? database.missionToolState(),
              let mission = state.missions.first(where: { $0.id == missionID }),
              mission.record.shapeReason == MissionUndoSplit.reason else { return }
        let steps = state.steps.filter { $0.record.missionID == missionID }
        guard steps.count > 1 else { return }
        let shaper = steps.map { MissionShaper.Step(key: $0.id, scope: $0.record.scope, waitsFor: $0.waitsFor) }
        try? database.reshape(missionID, reason: nil, atOnce: MissionUndoSplit.atOnce(shaper, maxAgents: mission.record.maxAgents),
                              at: now())
        try? database.unkeepUndoSplit(mission: missionID)
        syncGuard(database)
    }

    /// Apply a held version (Undo, or the lead's waiting for the person) once the person answered keep or clean.
    func answerPending(_ mission: String, step: String, keep: MissionEdit.Keep) async -> EditOutcome {
        guard var pending = MissionCards.shared.pending[mission] else { return .failed("Nothing waits") }
        pending.answers[step] = keep
        MissionCards.shared.pending[mission] = pending
        guard pending.asks.allSatisfy({ pending.answers[$0] != nil }) else { return .asks(pending.asks) }
        return await settle(pending.draft, by: pending.by, answers: pending.answers, words: pending.words)
    }

    /// Apply, or hold the version on the card until the person answers for each changed step with work. The lead hears
    /// its own version once it applies.
    private func settle(_ draft: MissionEdit.Draft, by: MissionChange.By, answers: [String: MissionEdit.Keep],
                        words: (steps: [FaceMissionStep], body: String?)? = nil) async -> EditOutcome {
        let store = database()
        let cut = by == .undo && store != nil ? beforeSplitComesBack(draft, database: store!) : [:]
        let outcome = await applyMissionEdit(draft, answers: answers, by: by, words: words)
        if by == .undo, case .applied = outcome, let store { afterSplitCameBack(draft.missionID, database: store) }
        // Not applied (held for keep or clean, or refused): the keeper keeps its whole-plan words (the MS3 review).
        if outcome != .applied {
            for (step, text) in cut { _ = try? missionFiles.writeBrief(text, mission: draft.missionID, step: step) }
        }
        switch outcome {
        case .asks(let ids):
            MissionCards.shared.pending[draft.missionID] = MissionCards.Pending(draft: draft, by: by, asks: ids,
                                                                                answers: answers, words: words)
        case .applied:
            MissionCards.shared.pending[draft.missionID] = nil
            if by == .lead, let database = database(),
               let lead = try? database.missionToolState().missions.first(where: { $0.id == draft.missionID })?.record.leadTab {
                tell(lead, "The person answered for your new version, and Coral applied it: "
                     + appliedLines(draft.missionID, database: database).joined(separator: "; ") + ".")
            }
        case .failed:
            MissionCards.shared.pending[draft.missionID] = nil
        }
        return outcome
    }

    /// Coral's own message for the person's edit (or, `as: .coral`, Coral's own news), queued in whichever window holds
    /// `tab`; it goes in when the agent is at rest.
    private func tell(_ tab: String, _ text: String, as relation: AgentSendText.LeadRelation = .personEdit) {
        guard let controller = find(caller: tab) else { return }
        let nonce = AgentSendText.nonce()
        // The secret pass on everything Coral types into an agent (the MS3 audit: step titles crossed unredacted).
        guard case .success(let send) = AgentSendText.make(sender: .missionEdit, tab: tab, body: .text(MissionTools.withoutSecrets(text)),
                                                           key: "edit:" + nonce, lead: relation, nonce: nonce) else { return }
        _ = controller.ui.chats.sends.add(send, seen: true)
    }

    /// Whether a step's worktree holds work: uncommitted changes, or commits its branch has that the project's HEAD
    /// (or the step's base) hasn't. Unknown counts as work, so Coral asks rather than guesses.
    static func hasWork(_ step: MissionStep, project: String?) async -> Bool {
        guard let worktree = step.record.worktree else { return false }
        guard let status = await Worktrees.readGit(["-C", worktree, "status", "--porcelain"]), status.status == 0 else { return true }
        if !status.out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        var base = step.record.baseCommit
        if base == nil, let project,
           let head = await Worktrees.readGit(["-C", project, "rev-parse", "--verify", "HEAD^{commit}"]), head.status == 0 {
            base = head.out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let base, Worktrees.isHash(base) else { return true }
        guard let count = await Worktrees.readGit(["-C", worktree, "rev-list", "--count", "HEAD", "--not", base]),
              count.status == 0 else { return true }
        return (Int(count.out.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1) > 0
    }

    // MARK: Read full plan (MS3.5)

    /// The reading pane's document for a mission: Coral's plan.md, each step's brief from the lead, and the names of
    /// the agents in the steps' tabs. Nil when Coral can't read the mission.
    func planDocument(_ missionID: String) -> MissionPlanDocument? {
        guard missionsOn(), let database = database(), let state = try? database.missionToolState(),
              let mission = state.missions.first(where: { $0.id == missionID }) else { return nil }
        let files = missionFiles
        let text = ((try? files.readPlan(mission.id)) ?? nil) ?? ""
        var briefs: [String: String] = [:]
        var agents: [String: String] = [:]
        for step in state.steps where step.record.missionID == mission.id {
            if let words = (try? files.readBrief(mission: mission.id, step: step.id)) ?? nil { briefs[step.id] = words }
            if let tab = step.record.tabID, let name = find(caller: tab)?.model.tabs.first(where: { $0.id == tab })?.shortName {
                agents[step.id] = name
            }
        }
        let lead = mission.record.leadTab.flatMap { tab in find(caller: tab)?.model.tabs.first { $0.id == tab }?.shortName }
        let path = ((try? files.planURL(mission.id).path) ?? "plan.md")
            .replacingOccurrences(of: NSHomeDirectory(), with: "~")
        return MissionPlanDocument(markdown: text, mission: mission, steps: state.steps, briefs: briefs, agents: agents,
                                   lead: lead, path: path)
    }

    /// The pane's Save after Edit: plan.md as the person wrote it (through the secret pass), its hash, and the lead
    /// hears what changed, as data. Refused when the plan changed on disk since the pane read it. Nil when saved.
    func savePlanEdit(_ missionID: String, old: String, new: String) -> String? {
        guard missionsOn(), let database = database(), let state = try? database.missionToolState(),
              let mission = state.missions.first(where: { $0.id == missionID }) else { return "Coral couldn't read the mission" }
        guard MissionEdit.editable.contains(mission.state) || mission.state == .ready else {
            return "A \(mission.state.rawValue) mission's plan can't change"
        }
        let files = missionFiles
        let onDisk = ((try? files.readPlan(mission.id)) ?? nil) ?? ""
        guard onDisk == old else { return "The lead changed the plan while you edited. Copy your text, then open it again" }
        guard new != old else { return nil }
        let text = MissionTools.withoutSecrets(new)
        guard let hash = try? files.writePlan(text, mission: mission.id) else { return "Coral couldn't save the plan" }
        try? database.writer.write { db in
            try db.execute(sql: "UPDATE mission SET plan_hash = ?, updated = ? WHERE id = ?",
                           arguments: [hash, now().timeIntervalSince1970, mission.id])
        }
        if let lead = mission.record.leadTab {
            let path = ((try? files.planURL(mission.id).path) ?? "plan.md")
            tell(lead, MissionPlanDocument.editNote(old: old, new: text, path: path))
        }
        return nil
    }

    /// Save to repo: the document as Markdown in a new file under the project's docs/plans/. Only on the person's
    /// click; nothing is staged or committed.
    enum RepoOutcome: Equatable { case saved(String), failed(String) }

    func savePlanToRepo(_ missionID: String, document: MissionPlanDocument) -> RepoOutcome {
        guard missionsOn(), let database = database(), let state = try? database.missionToolState(),
              let mission = state.missions.first(where: { $0.id == missionID }),
              let folder = (try? database.projects().first { $0.id == mission.record.projectID }?.folder) ?? nil else {
            return .failed("Coral couldn't find the project's folder")
        }
        do {
            return .saved(try MissionFiles.saveToRepo(MissionTools.withoutSecrets(document.exported), title: document.title,
                                                      project: folder))
        } catch .notAFolder(let path) {
            return .failed("\(path) isn't a folder in the project: nothing was saved")
        } catch {
            return .failed("Coral couldn't save the plan in the project")
        }
    }

    static func words(_ error: MissionEditError) -> String {
        switch error {
        case .planChanged: "The lead changed the plan while you edited. Your edit wasn't applied: open Edit again"
        case .stepsMoved: "A step started or finished while you edited. Check the steps and Apply again"
        case .notEditable(let state): "A \(state) mission can't be edited"
        case .refused(let words): words
        }
    }
}
#endif
