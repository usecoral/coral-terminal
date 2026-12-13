import AppKit
import CoralHistory
import CoralKit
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

    // MARK: State

    private(set) var limits = AgentActLimits()
    /// Leads the person chose "Keep loose" for: their started tabs go right after them, with no group. In memory.
    private(set) var keepLoose: Set<String> = []
    /// Tabs this started and when, while their agent may still be loading (`AgentTrees.isBooting`).
    private var booting: [String: Date] = [:]
    /// Tabs whose agent left (the host said gone) and said nothing since: the tab's status shows that as idle, but
    /// `stop` and `list` tell it apart (MS0.2). Ids only; a closed tab's id stays until relaunch.
    private var ended: Set<String> = []

    /// Every agent state the host sends for a tab (`WorkspaceWindowController`'s agent state handler).
    func heard(_ state: AgentHookState, of tab: String) {
        if state == .gone { ended.insert(tab) } else { ended.remove(tab) }
    }

    func hasEnded(_ tab: String) -> Bool { ended.contains(tab) }

    /// How long `stop` waits for its agents to leave before it answers, in 100 ms steps.
    static let stopSteps = 20

    /// Wired at launch, where the other link handlers are: the acts' handler, the setting's change, the card's window.
    static func register() {
        FaceActs.handler = { relay, reply in shared.handle(relay, reply: reply) }
        TerminalSettings.agentsStartAgentsChanged = { on in
            AgentLink.setFaceEnabled(on)
            // Claude Code and Codex get the tools as an MCP server from their next start (`AgentHooks`).
            AgentHooks.setAgentTools(on)
            if !on { shared.turnedOff() }
        }
        AgentLink.setFaceEnabled(TerminalSettings.shared.agentsStartAgents)
        // Before launch's own hook refresh, which writes the launcher files with it.
        AgentHooks.setAgentTools(TerminalSettings.shared.agentsStartAgents, refresh: false)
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
        guard isOn() else { return act.answer(.off, [Self.offWords]) }
        guard let (controller, caller) = find(relay.caller) else { return act.answer(.notFromTab, [Self.notFromTab]) }
        act.caller = caller
        switch relay.verb {
        case .start: start(act, controller: controller, caller: caller)
        case .send: send(act, controller: controller, caller: caller)
        case .read: read(act, controller: controller, caller: caller)
        case .stop: stop(act, controller: controller, caller: caller)
        case .list: list(act, controller: controller, caller: caller)
        case .group: group(act, controller: controller, caller: caller)
        case .wait: act.answer(.usage, ["wait is answered by the host"])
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

    private func start(_ act: Act, controller: WorkspaceWindowController, caller: TabItem) {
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
        if args["worktree"] != nil || args["from"] != nil {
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
            let ask = AgentStartAsks.Ask.make(window: window, agent: caller.agentName, project: project.name,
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
            opened = now()
            booting[tab] = opened
            act.targets = [tab]
            announceStart(controller: controller, caller: caller, tab: tab, groupID: start.groupID, madeGroup: madeGroup != nil)
            if let session { act.answer(.ok, ["{s0}"], sessions: [session]) } else { act.answer(.ok, ["started"]) }
        }
    }

    /// The toast the person sees: who started what, and with a group just made, Undo and Keep loose.
    private func announceStart(controller: WorkspaceWindowController, caller: TabItem, tab: String, groupID: String?,
                               madeGroup: Bool) {
        let lead = AgentSendText.name(caller.agentName, limit: 40)
        let child = AgentSendText.name(controller.model.tabs.first { $0.id == tab }?.agentName ?? "an agent", limit: 40)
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
        let found: [(tab: TabItem, session: UUID)]
        switch targets(act, controller: controller, caller: caller) {
        case .success(let list): found = list
        case .failure(let refusal): return act.refuse(refusal)
        }
        guard let target = found.first else { return act.answer(.usage, ["send needs ALIAS"]) }
        let tab = target.tab
        guard tab.isAgent, PartAsks.route(for: tab.kind) == .type else {
            return act.answer(.usage, ["Coral can't type into \(tab.kind.displayName) yet"])
        }
        let model = controller.model
        // A tab at rest starts working on the message: it must fit the tree's working limit, as a start does.
        let root = AgentTrees.root(of: caller.id, in: model.tabs)
        if let refusal = AgentTrees.checkSend(to: tab, caller: caller.id, tabs: model.tabs, inFlight: limits.inFlight(root: root),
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
        switch AgentSendText.make(sender: sender, tab: tab.id, body: .text(text), key: "face:" + nonce, nonce: nonce) {
        case .success(let made): send = made
        case .failure(let refusal): return act.answer(.usage, ["The text can't be sent (\(refusal))"])
        }
        watch(queue)
        guard queue.add(send, seen: true) == .held else { return act.answer(.no, ["That tab takes no text now"]) }
        limits.sent(to: tab.id, at: now())
        database()?.recordFaceMessage(id: nonce, from: caller.id, to: tab.id, session: controller.sendIdentity(tab.id).session,
                                      typed: nil, state: "held")
        let limit = Self.heldLimit
        Task { @MainActor [weak queue] in
            try? await Task.sleep(for: limit)
            queue?.expire(nonce: nonce, tab: tab.id)
        }
        act.answer(.ok, ["queued {s0}"], sessions: [target.session])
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
        guard tab.kind == .claudeCode || tab.kind == .codex else {
            return act.answer(.usage, ["Coral can't read \(tab.kind.displayName)'s replies yet"])
        }
        let args = act.relay.args
        let mode: AgentTrees.ReadMode = args["mode"] == "turn" ? .turn(Int(args["turn"] ?? "") ?? 1) : .last
        let max = AgentTrees.replyMax(args["max"])
        let typed: String?
        switch AgentTrees.readAnchor(database()?.faceMessages(to: tab.id) ?? []) {
        case .notTyped: return act.answer(.no, [AgentTrees.notTypedYet])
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
                    return act.answer(.ok, [Self.framed(reply, from: sender, max: max)])
                }
                if Date() >= deadline || (found.reply == nil && !found.pending) {
                    return act.answer(.no, [Self.noReply])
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
            controller.stopTabs(ids)
            // Answer once each agent left, or after 2 s, saying which: a `list` right after then agrees with it.
            Task { @MainActor [weak self] in
                guard let self else { return }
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
        let lead = AgentSendText.name(caller.agentName, limit: 40)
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
            moved("\(lead) moved \(AgentSendText.name(target.tab.agentName, limit: 40)) into \(group.name)")
            act.answer(.ok, ["added {s0}"], sessions: [target.session])
        case "remove":
            guard let target = found.first else { return act.answer(.usage, ["group remove needs ALIAS"]) }
            guard target.tab.groupID == groupID else { return act.answer(.usage, ["That tab isn't in this group"]) }
            guard actions.moveTab(target.tab.id, toGroup: nil) else { return act.answer(.no, ["That tab didn't move"]) }
            moved("\(lead) moved \(AgentSendText.name(target.tab.agentName, limit: 40)) out of \(group.name)")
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
