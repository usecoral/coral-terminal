import Foundation
import os
import TerminalKit

/// A window that shows what the session host says about its tabs' agents (`WorkspaceWindowController`).
@MainActor
protocol AgentLinkListener: AnyObject {
    /// True when the event concerns one of the window's tabs.
    func agentLink(_ event: AgentLink.Event) -> Bool
}

/// R.5: when each agent state began, as a version 9 host says just before the state itself. One per session waits,
/// until that session's next state takes it.
struct AgentSinces {
    private var waiting: [UUID: (seq: UInt64, since: Date)] = [:]
    /// More sessions than a host ever has: past it the states that never came are let go.
    static let limit = 1024

    mutating func keep(_ event: AgentSinceEvent) {
        keep(seq: event.seq, session: event.session, since: event.since)
    }

    /// When `state` began: only what was sent for this very state. An older host sends none, and one sent for
    /// another state is stale.
    mutating func take(for state: AgentStateEvent) -> Date? {
        take(seq: state.seq, session: state.session)
    }

    // By raw values, for tests: the test target compiles its own copy of TerminalKit's types.

    mutating func keep(seq: UInt64, session: UUID, since: Date) {
        if waiting.count >= Self.limit, waiting[session] == nil { waiting.removeAll() }
        waiting[session] = (seq, since)
    }

    mutating func take(seq: UInt64, session: UUID) -> Date? {
        guard let kept = waiting.removeValue(forKey: session), kept.seq == seq else { return nil }
        return kept.since
    }

    mutating func removeAll() {
        waiting.removeAll()
    }
}

/// T3.1 and T3.4: the app's links to its hosts' asks and agent states, one per host: the socket host's (`shared`,
/// for as long as the app runs) and the launchd agent's (`agentHost`, while a window's session lives there, T0.12). A
/// background thread per link subscribes (`askSync`), hands every event to each open window on the main actor, and
/// sends the cards' answers. It reconnects (1 s, then 2 s, at most 5 s apart), asking for everything after the newest
/// event it saw, and sends again any answer the host hasn't confirmed (same answer id, so the same result). An answer
/// or release goes back on the link its ask came from (`forAsk`), a message for an agent on the link of its tab's
/// session (`forSession`). Not on the relay path, which has asks of its own. Connecting to the socket never starts a
/// host (only a window does); the agent's link reconnects only while a session is there, since a message to the agent
/// starts its host. Neither link keeps a host running: with no session left it exits idle.
///
/// An ask no window takes goes back to the agent (`release`), after one more offer `unclaimedGrace` later for a
/// window that is still on its way in: otherwise nothing would answer it, and Codex waits on its hook.
final class AgentLink: @unchecked Sendable {
    enum Event: Sendable {
        case askOpen(HeldAskEvent)
        case askResolved(HeldAskResolution)
        case askResult(HeldAskResult)
        case synced(seq: UInt64)
        /// `since`: when that state began, from a host that says (v9, R.5); nil from an older one.
        case agentState(AgentStateEvent, since: Date?)
        /// T5.1: the agent in a host session reported its own session id (v5), so Chat can read that tab's file.
        case agentSession(AgentSessionEvent)
        /// T0.15: which agent runs in a host session's foreground, by its process (v8).
        case agentForeground(AgentForegroundEvent)
        /// T1.9: the shell at a session's prompt (v10), for command suggestions.
        case shellEvent(ShellEvent)
        /// What an agent left running after its turn ended (v13): its background shells, subagents and monitors.
        case agentBackground(AgentBackgroundEvent)
        /// P8.2: an agent outside Coral asks to share (v14); the answer goes back on this link (`replyShare`).
        case shareAsk(ShareRequest)
        /// The asker of that share left or waited too long (v14).
        case shareWithdrawn(UUID)
        /// AS1: the agent in a tab acts on other agent tabs (v16), the caller proven by the host; the answer goes back
        /// on this link (`answer`).
        case faceAct(FaceActRelay)
        /// Subscribed. `typing`: the host takes messages for agents (v5), so Chat can send.
        case linked(typing: Bool)
    }

    private static let log = Logger(subsystem: "app.usecoral.Terminal", category: "agent-link")
    /// The socket host's link, nil until `startIfNeeded` started it.
    nonisolated(unsafe) private(set) static var shared: AgentLink?
    /// The launchd agent's link (`startAgentHostIfNeeded`), nil until a window's session lives there.
    @MainActor private static var agentHost: AgentLink?
    /// Which link each open ask came from, so its answer goes back there.
    @MainActor private static var askLinks: [UUID: AgentLink] = [:]
    /// The links whose live connection takes messages for agents (v5).
    @MainActor private static var typingLinks: Set<ObjectIdentifier> = []
    @MainActor private static var listeners: [WeakListener] = []
    /// Asks no window took yet, offered once more after `unclaimedGrace`.
    @MainActor private static var unclaimed: [UUID: HeldAskEvent] = [:]
    static let unclaimedGrace: TimeInterval = 3
    /// AS1: Settings › Agents › Agents can start agents, as last set (`setFaceEnabled`). Sent to every host on each
    /// (re)connect; a host in Release serves the face only while it is on. Guarded by `faceLock`.
    nonisolated(unsafe) private static var faceEnabled = false
    private static let faceLock = NSLock()
    /// True while a live connection takes messages for agents (v5), as last told by `.linked`.
    @MainActor private(set) static var typing = false
    /// How long `type` waits for the host's answer.
    static let typeTimeout: TimeInterval = 3
    /// How long after a typing connection ends the windows hear `.linked(typing: false)`, so a quick reconnect
    /// doesn't flip their tabs to Terminal and back.
    static let unlinkDelay: TimeInterval = 2

    /// What became of a `type` call.
    enum TypeResult: Sendable, Equatable {
        /// The host's answer.
        case answered(AgentTypeOutcome)
        /// Never written to the socket: no v5 link, the send failed, or its connection ended first.
        case notSent
        /// Written, but no answer came: the timeout passed, or the connection ended after sending.
        case unconfirmed
    }

    /// Opens a connection to this link's host, greeted at the given version.
    private let open: @Sendable (Int) throws -> HostConnection
    /// Asked between connections: false ends the thread (the agent's link once no session lives there).
    private let keepGoing: @Sendable () -> Bool
    /// Guards `connection` and every write to the socket, so a send never races a close.
    private let sendLock = NSLock()
    private var connection: HostConnection?
    /// Guards `outbox` and `lastSeq`. Never held while writing, so a slow write can't stall the reader.
    private let lock = NSLock()
    /// Answers not yet confirmed by an `askResult`, oldest first.
    private var outbox: [HeldAskAnswer] = []
    private var lastSeq: UInt64 = 0
    /// Guarded by `lock`: the version of the live connection, 0 with none.
    private var linkedVersion = 0
    /// Guarded by `lock`: when the state each session's next `agentState` names began (v9).
    private var sinces = AgentSinces()
    /// Guarded by `lock`: bumped for each connection that subscribes. A `type` request goes out only on the
    /// connection it was registered on, never on a later one.
    private var generation = 0
    /// Guarded by `lock`: `type` calls waiting for their `agentTyped`, each resumed exactly once (by the answer, the
    /// timeout or the end of the connection, whichever comes first removes it).
    private var pending: [UUID: Pending] = [:]

    private struct Pending {
        let continuation: CheckedContinuation<TypeResult, Never>
        /// The connection it may go out on.
        let generation: Int
        /// Written to the socket: past this point an unanswered request is `unconfirmed`, not `notSent`.
        var sent = false
    }
    private let sendQueue = DispatchQueue(label: "app.usecoral.Terminal.agent-link.send")

    private init(open: @escaping @Sendable (Int) throws -> HostConnection,
                 keepGoing: @escaping @Sendable () -> Bool = { true }) {
        self.open = open
        self.keepGoing = keepGoing
    }

    /// Starts the link once, unless the Debug auto-answer owns asks (`-CoralTerminalAnswerAsks`).
    @MainActor
    static func startIfNeeded() {
        guard shared == nil else { return }
        #if DEBUG || CORAL_GATE
        if LaunchArgument.string("CoralTerminalAnswerAsks") != nil { return }
        #endif
        let socket = PTYHostClient.socketPath, host = PTYHostClient.hostExecutable
        let link = AgentLink { version in try HostConnection.open(path: socket, expectedListener: host, version: version) }
        shared = link
        link.start(name: "agent-link")
    }

    /// Starts the agent's link unless it runs: from a window whose session lives in the agent's host (T0.12). It ends
    /// once none does, and the next such window starts it again.
    @MainActor
    static func startAgentHostIfNeeded() {
        guard agentHost == nil, let xpc = PTYHostClient.xpc else { return }
        #if DEBUG || CORAL_GATE
        if LaunchArgument.string("CoralTerminalAnswerAsks") != nil { return }
        #endif
        let link = AgentLink(open: { version in try xpc.openStream(version: version, timeout: 2) }, keepGoing: {
            DispatchQueue.main.sync { MainActor.assumeIsolated { agentHostKeepsGoing() } }
        })
        agentHost = link
        link.start(name: "agent-link-xpc")
    }

    /// Asked by the agent's link between connections: on while a window's session lives in the agent's host. When it
    /// stops, in the same turn of the main actor (a window that comes next starts a new link): its asks can't be
    /// answered any more, so their cards leave as withdrawn, and its typing ends.
    @MainActor
    private static func agentHostKeepsGoing() -> Bool {
        guard !PTYHostClient.hasXPCRoutes, let link = agentHost else { return true }
        agentHost = nil
        for (id, owner) in askLinks where owner === link {
            handOut(.askResolved(HeldAskResolution(seq: 0, askID: id, state: .withdrawn, by: 0)), from: link)
        }
        handOut(.linked(typing: false), from: link)
        return false
    }

    /// The link of the host `session` lives in.
    @MainActor
    static func forSession(_ session: UUID) -> AgentLink? {
        PTYHostClient.route(of: session) == .xpc ? agentHost : shared
    }

    /// Whether the link of `session`'s host takes messages for agents now, so its tab may show live Chat.
    @MainActor
    static func typing(forSession session: UUID) -> Bool {
        forSession(session).map { typingLinks.contains(ObjectIdentifier($0)) } ?? false
    }

    /// The link `askID` came from (the socket host's when it isn't known).
    @MainActor
    static func forAsk(_ askID: UUID) -> AgentLink? {
        askLinks[askID] ?? shared
    }

    private func start(name: String) {
        let thread = Thread { [self] in run() }
        thread.name = name
        thread.start()
    }

    @MainActor
    static func add(_ listener: AgentLinkListener) {
        listeners.removeAll { $0.value == nil || $0.value === listener }
        listeners.append(WeakListener(value: listener))
    }

    @MainActor
    static func remove(_ listener: AgentLinkListener) {
        listeners.removeAll { $0.value == nil || $0.value === listener }
    }

    /// Sends `reply` for the ask `askID` and returns the answer's id; its `askResult` carries the same id. Safe from
    /// any thread. With no connection the answer waits and goes out on the next one.
    func answer(askID: UUID, reply: Data) -> UUID {
        let answer = HeldAskAnswer(answerID: UUID(), askID: askID, reply: Array(reply))
        lock.withLock { outbox.append(answer) }
        sendQueue.async { [self] in
            sendLock.withLock {
                guard let connection else { return }
                do { try connection.send(.askAnswer(answer)) } catch {
                    Self.log.error("Answer not sent: \(String(describing: error), privacy: .public)")
                }
            }
        }
        return answer.answerID
    }

    /// Hands the ask back to the agent, unanswered: its tab shows Terminal, where the agent's own prompt answers.
    /// Safe from any thread. With no connection it is dropped; the ask then waits for the agent's own answer.
    func release(askID: UUID) {
        sendQueue.async { [self] in
            sendLock.withLock {
                guard let connection else { return }
                do { try connection.send(.askRelease(askID: askID)) } catch {
                    Self.log.error("Release not sent: \(String(describing: error), privacy: .public)")
                }
            }
        }
    }

    /// P8.2: the person's answer to a share an agent outside Coral asked for. Sent once, on this connection only: the
    /// host waits for it on this one. Safe from any thread.
    func replyShare(_ reply: ShareReply) {
        guard lock.withLock({ linkedVersion >= FrameType.shareReply.sinceVersion }) else { return }
        sendQueue.async { [self] in
            sendLock.withLock {
                guard let connection else { return }
                do { try connection.send(.shareReply(reply)) } catch {
                    Self.log.error("Share answer not sent: \(String(describing: error), privacy: .public)")
                }
            }
        }
    }

    /// AS1: the app's answer to a face act this link relayed. Sent once, on this connection only: the host waits for
    /// it on this one. Safe from any thread.
    func answer(_ answer: FaceActAnswer) {
        guard lock.withLock({ linkedVersion >= FrameType.faceActAnswer.sinceVersion }) else { return }
        sendQueue.async { [self] in
            sendLock.withLock {
                guard let connection else { return }
                do { try connection.send(.faceActAnswer(answer)) } catch {
                    Self.log.error("Face act answer not sent: \(String(describing: error), privacy: .public)")
                }
            }
        }
    }

    /// AS1: tells every host whether agents may use the face (Settings › Agents › Agents can start agents). Kept, and
    /// sent again on every (re)connect, so a host that started later hears it too.
    @MainActor
    static func setFaceEnabled(_ on: Bool) {
        faceLock.withLock { faceEnabled = on }
        for link in [shared, agentHost].compactMap({ $0 }) { link.sendFaceConfig() }
    }

    private func sendFaceConfig() {
        guard lock.withLock({ linkedVersion >= FrameType.faceConfig.sinceVersion }) else { return }
        let on = Self.faceLock.withLock { Self.faceEnabled }
        sendQueue.async { [self] in
            sendLock.withLock {
                guard let connection else { return }
                do { try connection.send(.faceConfig(FaceConfig(enabled: on))) } catch {
                    Self.log.error("Face setting not sent: \(String(describing: error), privacy: .public)")
                }
            }
        }
    }

    /// T1.9 (AC3): the choice picked in a shell's Tab list. Sent once, never again on a later connection: the host
    /// types it only while that list's prompt shows. Safe from any thread.
    func pick(_ request: ShellPickRequest) {
        guard lock.withLock({ linkedVersion >= FrameType.shellPick.sinceVersion }) else { return }
        sendQueue.async { [self] in
            sendLock.withLock {
                guard let connection else { return }
                do { try connection.send(.shellPick(request)) } catch {
                    Self.log.error("Pick not sent: \(String(describing: error), privacy: .public)")
                }
            }
        }
    }

    /// T5.1: types `text` into `session`'s agent, as one message, only if `agent` is its foreground process. Goes out
    /// at most once, on the connection that was live when it was asked: never sent again, since a second try could
    /// type the message twice. Safe from any thread.
    /// `strict` (I3, a mod's send): the host takes out hidden characters too. Only to a host of
    /// `TerminalKit.strictTypingVersion` or newer; an older one gets nothing (`notSent`), never the lenient path.
    func type(session: UUID, agent: HookAgent, text: String, strict: Bool = false) async -> TypeResult {
        let request = AgentTypeRequest(requestID: UUID(), session: session, agent: agent, text: text, strict: strict)
        let needs = max(strict ? TerminalKit.strictTypingVersion : FrameType.agentType.sinceVersion, agent.sinceVersion)
        let id = request.requestID
        return await withCheckedContinuation { (continuation: CheckedContinuation<TypeResult, Never>) in
            let ready = lock.withLock { () -> Bool in
                guard linkedVersion >= needs else { return false }
                pending[id] = Pending(continuation: continuation, generation: generation)
                return true
            }
            guard ready else { continuation.resume(returning: .notSent); return }
            sendQueue.async { [self] in
                let sent = sendLock.withLock { () -> Bool in
                    // Only while it still waits and its own connection is the live one: after the end of that
                    // connection it was already answered, and a new one must not carry it.
                    let live = lock.withLock { pending[id].map { $0.generation == generation } ?? false }
                    guard live, let connection else { return false }
                    do {
                        try connection.send(.agentType(request))
                        lock.withLock { pending[id]?.sent = true }
                        return true
                    } catch {
                        Self.log.error("Message not sent: \(String(describing: error), privacy: .public)")
                        return false
                    }
                }
                if !sent { resolve(id, .notSent) }
            }
            sendQueue.asyncAfter(deadline: .now() + Self.typeTimeout) { [self] in resolve(id, nil) }
        }
    }

    /// Resumes the `type` call waiting on `requestID`, if it still waits. nil: no answer came, so `unconfirmed` once
    /// written and `notSent` before.
    private func resolve(_ requestID: UUID, _ result: TypeResult?) {
        guard let waiting = lock.withLock({ pending.removeValue(forKey: requestID) }) else { return }
        waiting.continuation.resume(returning: result ?? (waiting.sent ? .unconfirmed : .notSent))
    }

    // MARK: The thread

    private func run() {
        var delay: TimeInterval = 1
        while keepGoing() {
            if session() { delay = 1 }
            Thread.sleep(forTimeInterval: delay)
            delay = min(delay * 2, 5)
        }
    }

    /// One connection, until the host hangs up or fails. True when it got as far as subscribing. Greets with v16 (face
    /// acts from agents in tabs), v15
    /// (Antigravity named as itself, not `.other`), v14 (share asks from outside Coral), v13 (what
    /// agents left running), v12 (strict typing), v10 (the shell at each prompt, T1.9) and, when the host is older,
    /// again right away with v9 (when each agent state began),
    /// v8 (each session's foreground agent), then v5 (typing into agents), then v4 (asks and agent states only).
    private func session() -> Bool {
        var greeted: HostConnection?
        var version = 0
        for next in [TerminalKit.piVersion, FrameType.faceAct.sinceVersion, TerminalKit.antigravityVersion, FrameType.shareAsk.sinceVersion, FrameType.agentBackground.sinceVersion,
                     TerminalKit.strictTypingVersion]
            + [FrameType.shellEvent, .agentSince, .agentForeground, .agentType, .agentState].map(\.sinceVersion) {
            version = next
            do {
                greeted = try open(version)
                break
            } catch let error as HostConnectionError where Self.isOlderHost(error, than: version) {
                continue
            } catch {
                return false
            }
        }
        guard let opened = greeted else { return false }
        do {
            // The outbox is read under the send lock: an answer added later sends itself on this connection.
            try sendLock.withLock {
                let (seq, unconfirmed) = lock.withLock { (lastSeq, outbox) }
                try opened.send(.askSync(lastSeq: seq))
                for answer in unconfirmed { try opened.send(.askAnswer(answer)) }
                // The person's face setting, before anything could ask the host for the face.
                if version >= FrameType.faceConfig.sinceVersion {
                    try opened.send(.faceConfig(FaceConfig(enabled: Self.faceLock.withLock { Self.faceEnabled })))
                }
                connection = opened
                lock.withLock {
                    linkedVersion = version
                    generation += 1
                }
            }
        } catch {
            opened.close()
            return false
        }
        let linked = lock.withLock { generation }
        Self.log.notice("Subscribed to asks and agent states (v\(version, privacy: .public))")
        deliver(.linked(typing: version >= FrameType.agentType.sinceVersion))
        do {
            while let message = try opened.receive(timeout: nil) {
                if let event = handle(message) { deliver(event) }
            }
        } catch {
            Self.log.error("Link ended: \(String(describing: error), privacy: .public)")
        }
        sendLock.withLock {
            connection = nil
            opened.close()
        }
        // The host told the agent its share can't be answered: the sheet goes too, so nothing pushes unheard.
        if self === Self.shared {
            DispatchQueue.main.async { MainActor.assumeIsolated { OutsideShares.linkLost() } }
        }
        let waiting = lock.withLock { () -> [Pending] in
            linkedVersion = 0
            sinces.removeAll()
            defer { pending.removeAll() }
            return Array(pending.values)
        }
        for request in waiting { request.continuation.resume(returning: request.sent ? .unconfirmed : .notSent) }
        // Chat goes only if no new connection subscribed meanwhile; checked on the main actor, in order with the
        // new connection's own `.linked`.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.unlinkDelay) { [self] in
            MainActor.assumeIsolated {
                guard lock.withLock({ generation == linked }) else { return }
                Self.handOut(.linked(typing: false), from: self)
            }
        }
        return true
    }

    /// True when `error` is the hello refusal of a host older than `version`.
    static func isOlderHost(_ error: HostConnectionError, than version: Int) -> Bool {
        guard case .host(let text) = error else { return false }
        return (TerminalKit.minimumVersion..<version).contains {
            text == TerminalKit.versionMismatchMessage(host: $0, client: version)
        }
    }

    /// Notes the newest sequence number and the confirmed answers; nil for messages windows don't need.
    private func handle(_ message: Message) -> Event? {
        switch message {
        case .askOpen(let e):
            see(e.seq)
            return .askOpen(e)
        case .askResolved(let r):
            see(r.seq)
            return .askResolved(r)
        case .askResult(let r):
            lock.withLock { outbox.removeAll { $0.answerID == r.answerID } }
            return .askResult(r)
        case .askSynced(let seq):
            see(seq)
            return .synced(seq: seq)
        case .agentSince(let e):
            lock.withLock { sinces.keep(e) }
            return nil
        case .agentState(let e):
            see(e.seq)
            return .agentState(e, since: lock.withLock { sinces.take(for: e) })
        case .agentSession(let e):
            return .agentSession(e)
        case .agentForeground(let e):
            return .agentForeground(e)
        case .shellEvent(let e):
            return .shellEvent(e)
        case .agentBackground(let e):
            return .agentBackground(e)
        case .shareAsk(let r):
            return .shareAsk(r)
        case .shareReply(let r) where r.outcome == .withdrawn:
            return .shareWithdrawn(r.id)
        case .faceActRelay(let r):
            return .faceAct(r)
        case .agentTyped(let r):
            resolve(r.requestID, .answered(r.outcome))
            return nil
        default:
            return nil
        }
    }

    private func see(_ seq: UInt64) {
        lock.withLock { lastSeq = max(lastSeq, seq) }
    }

    private func deliver(_ event: Event) {
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated { Self.handOut(event, from: self) }
        }
    }

    @MainActor
    private static func handOut(_ event: Event, from link: AgentLink) {
        var event = event
        if case .linked(let on) = event {
            if on { typingLinks.insert(ObjectIdentifier(link)) } else { typingLinks.remove(ObjectIdentifier(link)) }
            // Windows hear whether any link takes messages; each message goes on its own session's link.
            typing = !typingLinks.isEmpty
            event = .linked(typing: typing)
        }
        // Share asks are the window's own business, not a tab's: one window takes it (`OutsideShares`).
        if case .shareAsk(let request) = event {
            return OutsideShares.asked(request) { [weak link] reply in link?.replyShare(reply) }
        }
        if case .shareWithdrawn(let id) = event { return OutsideShares.withdrawn(id) }
        // Face acts are the app's business, not a tab's (`FaceActs`).
        if case .faceAct(let relay) = event {
            return FaceActs.received(relay) { [weak link] answer in link?.answer(answer) }
        }
        if case .askOpen(let e) = event { askLinks[e.id] = link }
        if case .askResolved(let r) = event {
            unclaimed[r.askID] = nil
            askLinks[r.askID] = nil
        }
        guard !offer(event), case .askOpen(let e) = event else { return }
        unclaimed[e.id] = e
        DispatchQueue.main.asyncAfter(deadline: .now() + unclaimedGrace) {
            MainActor.assumeIsolated {
                guard let e = unclaimed.removeValue(forKey: e.id), !offer(.askOpen(e)) else { return }
                log.notice("Handing an ask back to the agent: no window has its tab")
                forAsk(e.id)?.release(askID: e.id)
            }
        }
    }

    /// Hands `event` to every window; true when one of them took it.
    @MainActor
    private static func offer(_ event: Event) -> Bool {
        listeners.removeAll { $0.value == nil }
        var taken = false
        for listener in listeners {
            if listener.value?.agentLink(event) == true { taken = true }
        }
        return taken
    }

    private struct WeakListener {
        weak var value: AgentLinkListener?
    }
}
