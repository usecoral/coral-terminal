import Foundation
import TerminalKit

/// Every ask the host holds, for every session, on the main queue: the one place answers are ordered (T0.12 step 2).
/// A source registers an ask and keeps its connection open; every subscribed client gets it;
/// the first answer taken off the queue is handed to the source, and every answer gets exactly one result. An ask
/// leaves `open` before its reply goes out, so no second answer can also be sent.
///
/// What "exactly once" means here: the source gets at most one reply, every answer gets exactly one result, every
/// subscribed client ends in the same state for every ask, and no open ask is lost while the host lives. What the agent
/// finally applies is the agent's call.
/// Who holds an ask open and gets its reply: a held hook connection (`HookListener`), or a protocol client that
/// registered one (the tests, later a Codex app-server bridge).
@MainActor
protocol AskSource: AnyObject {
    var isClosed: Bool { get }
    /// True once a write to it failed: a reply sent then didn't reach it.
    var outputFailed: Bool { get }
    /// Hands the source its reply; false when it didn't get there (the source was gone at that instant).
    func deliverReply(askID: UUID, reply: [UInt8]) -> Bool
    /// Ends the ask with no reply, so the agent shows its own prompt. A hook closes; a protocol client keeps its
    /// connection (it may hold other asks) and only sees the ask end.
    func release()
}

extension Connection: AskSource {
    func deliverReply(askID: UUID, reply: [UInt8]) -> Bool {
        send(.askReply(HeldAskReply(askID: askID, reply: reply)))
        // Closed by the send itself (too slow, or the write failed): the reply never left.
        return !isClosed && !outputFailed
    }

    func release() {}
}

@MainActor
final class AskTable {
    /// Events kept for `askSync`; a client further behind gets a snapshot.
    static let logSize = 1024
    /// Results kept per answer id, so the same answer sent again (after a reconnect) gets the same result.
    static let resultMemory = 1024
    /// Ended asks kept, so a late answer gets `already` rather than `unknown`.
    static let endedMemory = 1024
    /// The most asks held open for one session, and for all of them: past either, a new ask isn't held (a hook is
    /// closed with no reply, so its agent shows its own prompt).
    static let maxOpenPerSession = 16
    static let maxOpen = 256

    private struct Ask {
        let id: UUID
        let session: UUID
        let payload: [UInt8]
        let openSeq: UInt64
        var state: HeldAskState = .open
        var by: UInt32 = 0
        weak var source: (any AskSource)?
    }

    private var asks: [UUID: Ask] = [:]
    private var ended: [UUID] = []
    /// Starts at 1, so a sync never reports 0, which a client sends only to ask for a snapshot.
    private var seq: UInt64 = 1
    private var log: [(seq: UInt64, message: Message)] = []
    private var results: [UUID: HeldAskResult] = [:]
    private var resultOrder: [UUID] = []
    private var subscribers: [Int: Connection] = [:]
    /// Called after every event (an ask opened or ended, an agent's state): the agent face looks again.
    var onChange: (@MainActor () -> Void)?
    /// AS1: told after each agent state change, at once, even while a publish is under way (`onChange` then comes
    /// once for all of them), so the face sees every turn: a run, done, run inside one publish is three changes.
    var onState: (@MainActor (UUID) -> Void)?
    /// Called when a client's answer reached an ask's source, with the ask's session: the agent goes on.
    var onAnswered: (@MainActor (UUID) -> Void)?
    /// The latest hook state of each session that has one (T3.1), as last published.
    private var states: [UUID: AgentStateEvent] = [:]
    /// When each of those states began (v9, R.5), as last published; `turnStarts`: when the turn each working or
    /// waiting session is in began.
    private var sinces: [UUID: AgentSinceEvent] = [:]
    private var turnStarts: [UUID: Date] = [:]
    /// The agent session id each host session's hooks last reported (v5), as last published.
    private var agentSessions: [UUID: AgentSessionEvent] = [:]
    /// The agent each host session runs in its foreground (v8, T0.15), as last published. Once a session had one, its
    /// entry stays when it leaves (agent nil), so a client that syncs after hears that too. No entry: never had one.
    private var foregrounds: [UUID: AgentForegroundEvent] = [:]
    /// v13: what each session's agent left running after its turn ended; only sessions with some.
    private var backgrounds: [UUID: AgentBackgroundEvent] = [:]

    func foregroundAgent(of session: UUID) -> HookAgent? { foregrounds[session]?.agent }

    /// What the agent in `session` is doing, as its hooks last told it.
    func hookState(for session: UUID) -> AgentHookState? { states[session]?.state }

    /// Each session's open asks, newest last, with what the agent face shows of them (parsed once, at register).
    private var openBySession: [UUID: [(id: UUID, face: FaceAsk)]] = [:]

    /// What the agent face shows of `session`'s newest open ask, if it has one. An ask whose payload says nothing
    /// the face knows still shows, with no tool or subject.
    func openAsk(for session: UUID) -> FaceAsk? { openBySession[session]?.last?.face }

    // MARK: Sources

    /// A source's ask. The same id again (a retried registration) makes no second ask: an open one moves to the new
    /// connection, an ended one stays ended. False when it isn't held: too many asks are open already.
    @discardableResult
    func register(_ registration: HeldAsk, from source: any AskSource) -> Bool {
        if var ask = asks[registration.id] {
            if ask.state == .open {
                ask.source = source
                asks[registration.id] = ask
            }
            return true
        }
        guard openBySession[registration.session, default: []].count < Self.maxOpenPerSession,
              openBySession.values.reduce(0, { $0 + $1.count }) < Self.maxOpen else { return false }
        seq += 1
        asks[registration.id] = Ask(id: registration.id, session: registration.session, payload: registration.payload,
                                    openSeq: seq, source: source)
        let face = FaceAskSummary.from(payload: registration.payload) ?? FaceAsk(kind: .perm, tool: "-", subject: nil, options: 0)
        openBySession[registration.session, default: []].append((registration.id, face))
        publish(.askOpen(HeldAskEvent(seq: seq, id: registration.id, session: registration.session,
                                  payload: registration.payload)))
        return true
    }

    // MARK: Clients

    func answer(_ answer: HeldAskAnswer, from client: Connection) {
        if let earlier = results[answer.answerID] { return client.send(.askResult(earlier)) }
        let outcome = take(answer, from: client)
        let result = HeldAskResult(answerID: answer.answerID, askID: answer.askID, outcome: outcome)
        remember(result)
        client.send(.askResult(result))
    }

    private func take(_ answer: HeldAskAnswer, from client: Connection) -> AnswerOutcome {
        guard var ask = asks[answer.askID] else { return .unknown }
        guard ask.state == .open else { return .already(ask.state, by: ask.by) }
        let by = UInt32(truncatingIfNeeded: client.id)
        guard let source = ask.source, !source.isClosed, !source.outputFailed else {
            end(&ask, .lost, by: by)
            return .lost
        }
        // Out of `open` first: nothing after this line can hand the source a second reply.
        end(&ask, .answered, by: by)
        guard source.deliverReply(askID: answer.askID, reply: answer.reply) else {
            // The source died at this instant: the reply didn't reach it.
            relabel(answer.askID, .lost)
            return .lost
        }
        onAnswered?(ask.session)
        return .won
    }

    /// Subscribes `client` and replays what it missed after `lastSeq`: the logged events when the log still covers
    /// them, else every open ask. Then every session's current hook state, whatever `lastSeq` is (state events aren't
    /// logged, and only the latest counts; a version 9 client hears when each began just before it), and for a version
    /// 5 client every session's agent session id. Ends with `askSynced`.
    func sync(after lastSeq: UInt64, client: Connection) {
        subscribers[client.id] = client
        // A `lastSeq` past this host's (the client last synced with a host that has since restarted) gets a snapshot.
        if lastSeq > 0, lastSeq <= seq, let first = log.first, first.seq <= lastSeq + 1 {
            for event in log where event.seq > lastSeq { client.send(event.message) }
        } else {
            for ask in asks.values.filter({ $0.state == .open }).sorted(by: { $0.openSeq < $1.openSeq }) {
                client.send(.askOpen(HeldAskEvent(seq: ask.openSeq, id: ask.id, session: ask.session, payload: ask.payload)))
            }
        }
        for state in states.values.sorted(by: { $0.seq < $1.seq }) {
            if client.version >= FrameType.agentSince.sinceVersion, let since = sinces[state.session], since.seq == state.seq {
                client.send(.agentSince(since))
            }
            client.send(.agentState(state))
        }
        if client.version >= FrameType.agentSession.sinceVersion {
            for event in agentSessions.values.sorted(by: { $0.session.uuidString < $1.session.uuidString }) {
                client.send(.agentSession(event))
            }
        }
        if client.version >= FrameType.agentForeground.sinceVersion {
            for event in foregrounds.values.sorted(by: { $0.session.uuidString < $1.session.uuidString }) {
                client.send(.agentForeground(event))
            }
        }
        if client.version >= FrameType.agentBackground.sinceVersion {
            for event in backgrounds.values.sorted(by: { $0.session.uuidString < $1.session.uuidString }) {
                client.send(.agentBackground(event))
            }
        }
        client.send(.askSynced(seq: seq))
    }

    /// The app handed the ask back to the agent (its tab shows the Terminal face, where the agent's own prompt answers):
    /// the source gets no reply and the ask ends as withdrawn, as if the agent had gone first.
    func release(_ id: UUID) {
        guard let ask = asks[id], ask.state == .open else { return }
        // A hook's close ends the ask through `sourceClosed`.
        ask.source?.release()
        guard var still = asks[id], still.state == .open else { return }
        end(&still, .withdrawn, by: 0)
    }

    /// A connection closed: it stops getting events, and every open ask it was the source of is withdrawn. With the
    /// last app gone, forms go back to their agents: only a card answers one, and the agent draws its own only once
    /// the ask ends.
    func connectionClosed(_ connection: Connection) {
        let wasSubscribed = subscribers.removeValue(forKey: connection.id) != nil
        sourceClosed(connection)
        guard wasSubscribed, subscribers.isEmpty else { return }
        let forms = openBySession.values.joined().filter { [.form, .secret].contains($0.face.kind) }.map(\.id)
        for id in forms { release(id) }
    }

    /// An app is subscribed, so a held ask has a card that can answer it.
    var hasSubscribers: Bool { !subscribers.isEmpty }

    /// A source left before any answer: each of its open asks is withdrawn (the agent went on without us, as when its
    /// own screen answered first and it ended the hook).
    func sourceClosed(_ source: any AskSource) {
        for id in asks.keys {
            guard var ask = asks[id], ask.state == .open, ask.source === source || ask.source == nil else { continue }
            end(&ask, .withdrawn, by: 0)
        }
    }

    // MARK: Agent states

    /// The agent in `session` is now in `state` (T3.1): the next sequence number, kept as the session's latest and
    /// sent to every subscriber. A version 9 subscriber first hears when it began (R.5). `newTurn`: your message
    /// started it, so its count starts now even after an ask nothing closed.
    func setState(_ session: UUID, _ state: AgentHookState, agent: HookAgent, newTurn: Bool = false, at now: Date = Date()) {
        seq += 1
        let began = Self.began(state, after: states[session], agent: agent, since: sinces[session]?.since,
                               turnStart: newTurn ? nil : turnStarts[session], now: now)
        switch state {
        case .working: turnStarts[session] = began
        case .needsYou: break
        case .done, .idle, .gone: turnStarts[session] = nil
        }
        let event = AgentStateEvent(seq: seq, session: session, state: state, agent: agent)
        let since = AgentSinceEvent(seq: seq, session: session, since: began)
        states[session] = event
        sinces[session] = since
        publish(.agentSince(since), logged: false)
        publish(.agentState(event), logged: false)
        onState?(session)
    }

    /// When `state` began, for a tab's time (R.5). The same agent in the same state: when it did before. Working after
    /// an ask: when the turn started, so an approval in the middle doesn't start the count again. Anything else: now.
    static func began(_ state: AgentHookState, after old: AgentStateEvent?, agent: HookAgent, since: Date?,
                      turnStart: Date?, now: Date) -> Date {
        guard let old, old.agent == agent else { return now }
        if old.state == state, let since { return min(since, now) }
        if state == .working, old.state == .needsYou, let turnStart { return min(turnStart, now) }
        return now
    }

    /// The agent in `session` reported its own session id (v5): kept, and sent to every version 5 subscriber when it
    /// differs from the one kept (a new agent, or Claude Code's `/clear`). Not logged, like the states.
    func setAgentSession(_ session: UUID, agent: HookAgent, id: String) {
        let event = AgentSessionEvent(session: session, agent: agent, id: id)
        guard agentSessions[session] != event else { return }
        agentSessions[session] = event
        publish(.agentSession(event), logged: false)
    }

    /// The agent in `session`'s foreground changed (v8, T0.15): sent to every version 8 subscriber when it differs from
    /// the one kept. nil: no agent runs there now. Not logged, like the states.
    func setForeground(_ session: UUID, agent: HookAgent?, folder: String?) {
        let event = AgentForegroundEvent(session: session, agent: agent, folder: folder)
        guard foregrounds[session] ?? AgentForegroundEvent(session: session, agent: nil) != event else { return }
        foregrounds[session] = event
        publish(.agentForeground(event), logged: false)
    }

    /// What the agent in `session` left running after its turn ended (v13): sent to every version 13 subscriber when it
    /// differs from the one kept. Not logged, like the states.
    func setBackground(_ event: AgentBackgroundEvent) {
        let kept = backgrounds[event.session] ?? AgentBackgroundEvent(session: event.session, turnEnded: nil, tasks: [])
        guard kept != event else { return }
        backgrounds[event.session] = event.tasks.isEmpty ? nil : event
        publish(.agentBackground(event), logged: false)
    }

    /// T1.9: what a session's shell is doing at its prompt (v10). Not kept: a late subscriber hears the next change.
    func shellEvent(_ event: ShellEvent) {
        publish(.shellEvent(event), logged: false)
    }

    /// The agent in `session` left (T0.15): its hook state and agent session id are forgotten, with no message (the
    /// foreground event says it left).
    func dropAgent(_ session: UUID) {
        states[session] = nil
        sinces[session] = nil
        turnStarts[session] = nil
        agentSessions[session] = nil
        // The app clears its list only when told: a new agent here must not show the old one's.
        if backgrounds.removeValue(forKey: session) != nil {
            publish(.agentBackground(AgentBackgroundEvent(session: session, turnEnded: nil, tasks: [])), logged: false)
        }
    }

    /// The session ended: its state, agent session id and foreground agent are forgotten, with no message (the app
    /// sees the session end).
    func dropState(_ session: UUID) {
        states[session] = nil
        sinces[session] = nil
        turnStarts[session] = nil
        agentSessions[session] = nil
        foregrounds[session] = nil
        backgrounds[session] = nil
    }

    // MARK: Bookkeeping

    private func end(_ ask: inout Ask, _ state: HeldAskState, by: UInt32) {
        let id = ask.id
        openBySession[ask.session]?.removeAll { $0.id == id }
        if openBySession[ask.session]?.isEmpty == true { openBySession[ask.session] = nil }
        ask.state = state
        ask.by = by
        asks[ask.id] = ask
        ended.append(ask.id)
        if ended.count > Self.endedMemory { asks[ended.removeFirst()] = nil }
        seq += 1
        publish(.askResolved(HeldAskResolution(seq: seq, askID: ask.id, state: state, by: by)))
    }

    /// The reply was written but the source was gone: the ask ends as lost after all, as a new event.
    private func relabel(_ id: UUID, _ state: HeldAskState) {
        guard var ask = asks[id] else { return }
        ask.state = state
        asks[id] = ask
        seq += 1
        publish(.askResolved(HeldAskResolution(seq: seq, askID: id, state: state, by: ask.by)))
    }

    private func remember(_ result: HeldAskResult) {
        results[result.answerID] = result
        resultOrder.append(result.answerID)
        if resultOrder.count > Self.resultMemory { results[resultOrder.removeFirst()] = nil }
    }

    /// Events not yet sent, in order. A send can close a slow subscriber, which can end asks and publish again:
    /// those events wait here, so every subscriber gets every event in sequence order.
    private var outgoing: [Message] = []
    private var publishing = false

    /// `logged` false for agent states: a sync sends each session's latest instead.
    /// True while a subscriber at `version` or later is connected.
    func hasSubscriber(since version: Int) -> Bool {
        subscribers.values.contains { !$0.isClosed && $0.version >= version }
    }

    private func publish(_ message: Message, logged: Bool = true) {
        if logged {
            log.append((seq, message))
            if log.count > Self.logSize { log.removeFirst(log.count - Self.logSize) }
        }
        outgoing.append(message)
        guard !publishing else { return }
        publishing = true
        while !outgoing.isEmpty {
            let next = outgoing.removeFirst()
            // A client never gets a frame newer than its greeting. Read from the message, so an ask's payload isn't
            // encoded once more just to learn its type.
            let since = next.frameType.sinceVersion
            for client in subscribers.values where !client.isClosed && client.version >= since { client.send(next) }
        }
        publishing = false
        onChange?()
    }
}
