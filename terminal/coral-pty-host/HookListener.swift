import Darwin
import Dispatch
import Foundation
import CoralKit
import TerminalKit

/// Coral Terminal's own hook listener, in the host (T0.12 step 2b; the T0.6 spike's job, `spikes/hook-listener`).
/// coral-hook connects here, and to every other host's hook socket, when Coral.app isn't running, and alongside Coral.app
/// when it is (`hook/Sources/coral-hook/Transport.swift`); it writes one JSON
/// line (the agent's payload in an envelope) and half-closes. A blocking ask (the same events coral-hook waits on)
/// becomes an ask in `AskTable`, held on this connection until a client's answer wins (its reply bytes go back, then
/// the connection closes) or the agent goes on without us: the hook goes away, or `AgentCalls` sees the call finish,
/// the session move on, or the call's result in the transcript (Claude Code keeps the hook running after the user
/// answers in its own dialog). Anything else is closed at once with no reply, which is what coral-hook expects, after
/// it is read for those signs.
///
/// Every event from this host's own sessions also sets the agent's state in that session (`AgentStates`, T3.1), sent to
/// the app through `AskTable`. An ask the app has no card for yet is handed straight back to the agent (closed with no
/// reply, so it shows its own prompt), and still marks the session as needing you, unless the agent goes on without
/// an answer (Claude Code's auto mode block). A hook counts as a session's only when it runs in that session's
/// terminal (`PeerTTY`).
///
/// Every host serves its own path (`HostSocket.hookPath`, T0.14), in every build, so the launchd agent's host and the
/// socket host each see the hooks of their own sessions, and a Debug host never takes a real one's.
@MainActor
final class HookListener {
    /// coral-hook writes one line; Coral's own listener reads at most this much, within this long. A held line goes
    /// out whole in an `askOpen` frame, so it stays under the frame limit with room for the frame's own fields (a
    /// type byte, a sequence number and two ids). A longer one is closed with no reply.
    static let lineLimit = Frame.maxLength - 1024
    static let readDeadline: TimeInterval = 5
    /// How often a held hook is checked for life (one NUL byte, which coral-hook drops from a reply): its half-close
    /// leaves nothing to read, so a dead hook shows only when a write fails.
    static let probeInterval: TimeInterval = 0.5
    /// How long a reply may wait on a full socket buffer. A hook that stopped reading mid-reply gives up its answer
    /// rather than hold the host's main queue.
    static let replyDeadline: TimeInterval = 1

    private let path: String
    private let asks: AskTable
    private let sessionForTTY: @MainActor (String) -> UUID?
    /// The terminals of this host's sessions (`Session.ttyName`), for the check at accept.
    private let ownTTYs: @MainActor () -> [String]
    /// The leader of a session's foreground process group (`Describe.foreground`), nil when it has none.
    private let foregroundPID: @MainActor (UUID) -> pid_t?
    /// Whether the process `pid` (or an ancestor) runs on the terminal `tty`. Swappable, for fake terminals.
    var runsOnTTY: @MainActor (pid_t, String) -> Bool = { PeerTTY.runs($0, on: $1) }
    /// The host's clock, as coral-hook's `mono`.
    var now: @MainActor () -> UInt64 = { clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) }
    /// Debug, for the tests (`--test-hook-any-session`): hold asks from agents on any terminal, not only this
    /// host's sessions.
    var anySession = false
    private var listener: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var hooks: [ObjectIdentifier: HookConnection] = [:]
    private var probe: DispatchSourceTimer?
    /// The background shells under an agent's process (BG-D). Off the main actor: a tab may hold many processes.
    var shellServers: @Sendable (pid_t) -> ShellServers.Found? = { ShellServers.look(under: $0) }
    /// Sessions being looked at now: one look each at a time, however many Stops come.
    private var shellsLooking: Set<UUID> = []
    /// The agent's process when its turn ended: an editor it opens in front later has none of its shells.
    private var shellsAgent: [UUID: pid_t] = [:]
    /// When each session's background shells were last looked at.
    private var shellsLooked: [UUID: ContinuousClock.Instant] = [:]
    private let calls = AgentCalls()
    private var states = AgentStates()

    init(path: String, asks: AskTable, sessionForTTY: @escaping @MainActor (String) -> UUID?,
         ownTTYs: @escaping @MainActor () -> [String], foregroundPID: @escaping @MainActor (UUID) -> pid_t?) {
        self.path = path
        self.asks = asks
        self.sessionForTTY = sessionForTTY
        self.ownTTYs = ownTTYs
        self.foregroundPID = foregroundPID
        asks.onAnswered = { [weak self] session in self?.answered(session) }
    }

    /// The session ended: its agent's state goes with it.
    func forget(_ session: UUID) {
        states.drop(session)
        asks.dropState(session)
    }

    /// The agent in `session` left while the session lives on (T0.15): its hook state and session id go.
    func forgetAgent(_ session: UUID) {
        states.drop(session)
        asks.dropAgent(session)
    }

    /// T3.3: an OSC 7501 report printed by `agent`, the session's foreground agent (`Host.programStatus`).
    func report(_ status: ProgramStatus, session: UUID, agent: HookAgent) {
        let before = states.entries[session]?.state
        guard let entry = states.report(session: session, agent: agent, status: status, now: now()) else { return }
        asks.setBackground(states.backgroundEvent(of: session))
        // Working after an ask goes on with the same turn; any other Working is your message starting one.
        asks.setState(session, entry.state, agent: entry.agent, newTurn: entry.state == .working && before != .needsYou)
    }

    /// T3.3: hooked agents still Working that went quiet end their turn (`AgentStates.settle`). `lastOutput`: when
    /// each session last printed, on this clock (0 for never), nil for one that is gone.
    func settleQuiet(lastOutput: (UUID) -> UInt64?) {
        let clock = now()
        for session in states.settling {
            guard let last = lastOutput(session),
                  let entry = states.settle(session: session, quietSince: last, now: clock) else { continue }
            log.info("Session \(session.uuidString, privacy: .public)'s agent went quiet with no Stop: idle")
            asks.setState(session, entry.state, agent: entry.agent)
        }
    }

    /// BG-D: a dev server often opens its port a moment after the turn that started it ended, and may stop later: look
    /// every 2 s for the first half minute, then every 10 s. Called once a second.
    func checkShells(at time: Date = Date()) {
        let sessions = states.withShells
        shellsLooked = shellsLooked.filter { sessions[$0.key] != nil }
        shellsAgent = shellsAgent.filter { sessions[$0.key] != nil }
        for (session, ended) in sessions {
            let fresh = time.timeIntervalSince(AgentBackgroundEvent.date(ended)) < 30
            if let last = shellsLooked[session], ContinuousClock.now - last < .seconds(fresh ? 2 : 10) { continue }
            lookAtShells(of: session)
        }
    }

    /// Looks at its background shells, then says what is left, and done when that is servers and artifacts alone.
    /// `stopped`: its turn just ended and changed its state, which is said only now, so a server already up never shows
    /// as work for a moment. False when it can't look now.
    @discardableResult
    private func lookAtShells(of session: UUID, stopped: Bool = false) -> Bool {
        guard !shellsLooking.contains(session), let agent = shellsAgent[session] ?? foregroundPID(session) else { return false }
        shellsLooked[session] = .now
        shellsLooking.insert(session)
        let look = shellServers
        Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { look(agent) }.value
            guard let self else { return }
            self.shellsLooking.remove(session)
            let done = found.flatMap { self.states.shells(session: session, ports: $0.ports, alive: $0.alive) }
            self.asks.setBackground(self.states.backgroundEvent(of: session))
            if let entry = done ?? (stopped ? self.states.entries[session] : nil) {
                self.asks.setState(session, entry.state, agent: entry.agent)
            }
        }
        return true
    }

    /// An ask in `session` was answered from Coral Terminal: the agent goes on. A withdrawn or lost ask changes
    /// nothing; the agent's next hook says what it does.
    private func answered(_ session: UUID) {
        guard let entry = states.answered(session: session, now: now()) else { return }
        asks.setState(session, entry.state, agent: entry.agent)
    }

    enum StartError: Error, CustomStringConvertible {
        case taken(String)
        case socket(String, Int32)

        var description: String {
            switch self {
            case .taken(let path): "Another listener already serves \(path)"
            case .socket(let call, let code): "\(call) failed: \(String(cString: strerror(code)))"
            }
        }
    }

    /// Binds the hook socket. A live listener there (Coral Terminal's, or another host's) is never taken over; a
    /// stale file of ours is replaced.
    func start() throws {
        try HostSocket.prepareDirectory((path as NSString).deletingLastPathComponent)
        if let fd = try? HostSocket.makeSocket() {
            var addr = try HostSocket.address(for: path)
            let live = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            } == 0
            close(fd)
            if live { throw StartError.taken(path) }
        }
        var st = stat()
        if lstat(path, &st) == 0 {
            guard UInt32(st.st_mode) & UInt32(S_IFMT) == UInt32(S_IFSOCK), st.st_uid == getuid() else { throw StartError.taken(path) }
            unlink(path)
        }
        let fd = try HostSocket.makeSocket()
        var addr = try HostSocket.address(for: path)
        let oldMask = umask(0o177)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        umask(oldMask)
        guard bound == 0 else {
            let code = errno
            close(fd)
            throw StartError.socket("bind", code)
        }
        chmod(path, 0o600)
        guard Darwin.listen(fd, 64) == 0 else {
            let code = errno
            close(fd)
            throw StartError.socket("listen", code)
        }
        HostSocket.setNonBlocking(fd)
        listener = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.acceptAll() } }
        source.setCancelHandler { close(fd) }
        source.resume()
        acceptSource = source
        log.info("Hook listener on \(self.path, privacy: .public)")
    }

    func stop() {
        acceptSource?.cancel()
        acceptSource = nil
        unlink(path)
        for hook in hooks.values { hook.close() }
    }

    private func acceptAll() {
        while true {
            let fd = accept(listener, nil, nil)
            guard fd >= 0 else { return }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            // Same user only, as Coral's own hook socket: coral-hook runs inside whatever agent the user started.
            guard let uid = HostSocket.peerUID(fd), HostSocket.isAllowedPeer(uid: uid) else {
                close(fd)
                continue
            }
            // coral-hook sends every hook to every host (T0.14), so most come from agents this host doesn't run (in
            // another host, or another terminal app). Those close here, before a byte is read: no host reads what an
            // agent it doesn't run sends.
            let peer = PeerTTY.peerPID(fd)
            guard anySession || peer.map(runsInOwnSession) ?? false else {
                close(fd)
                continue
            }
            var on: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            HostSocket.setNonBlocking(fd)
            let hook = HookConnection(fd: fd, peer: peer, listener: self)
            hooks[ObjectIdentifier(hook)] = hook
        }
    }

    /// Whether `pid` (or an ancestor) runs on one of this host's sessions' terminals.
    private func runsInOwnSession(_ pid: pid_t) -> Bool {
        ownTTYs().contains { runsOnTTY(pid, $0) }
    }

    // MARK: From a hook

    fileprivate func received(_ line: [UInt8], from hook: HookConnection) {
        guard var envelope = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else {
            return hook.close()
        }
        // Antigravity's camelCase payload, in Claude Code's shape from here on, held asks included.
        var line = line
        if envelope["agent"] as? String == "antigravity" {
            guard let normalized = Self.antigravity(envelope) else { return hook.close() }
            (envelope, line) = normalized
        }
        let payload = envelope["payload"] as? [String: Any] ?? [:]
        // Only agents in this host's own sessions: while Coral.app is quit every agent's hooks come here, and an ask
        // from anywhere else is closed at once with no reply, so that agent shows its own prompt as if nothing
        // listened. Nothing here may answer for an agent the user runs elsewhere, or read what it sends.
        let tty = envelope["tty"] as? String
        let own = tty.flatMap(sessionForTTY)
        guard own != nil || anySession else { return hook.close() }
        // Any process of this user may name a tab's terminal: only one running in it speaks for its agent.
        if let own, let tty, !(hook.peer.map { runsOnTTY($0, tty) } ?? false) {
            log.error("Closing a hook that names session \(own.uuidString, privacy: .public)'s terminal but doesn't run in it")
            return hook.close()
        }
        let session = own ?? UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        let blocking = Self.isBlocking(envelope)
        let event = AgentStates.eventName(envelope)
        let mono = AgentStates.clamped((envelope["mono"] as? NSNumber)?.uint64Value, now: now())
        let agent = AgentStates.agent(envelope["agent"] as? String)
        if event == "Stop" {
            log.info("Stop in session \(session.uuidString, privacy: .public): \(AgentStates.backgroundSummary(payload), privacy: .public)")
        }
        let entry = states.apply(session: session, agent: agent, event: event,
                                 payload: payload, mono: mono, blocking: blocking && Self.waitsOnYou(envelope))
        var looks = false
        if event == "Stop", states.withShells[session] != nil {
            shellsAgent[session] = foregroundPID(session)
            looks = lookAtShells(of: session, stopped: entry != nil)
        }
        if !looks {
            // What still runs goes first: a state after it never shows the list of a turn that is over.
            asks.setBackground(states.backgroundEvent(of: session))
            if let entry { asks.setState(session, entry.state, agent: entry.agent, newTurn: event == "UserPromptSubmit") }
        }
        // The main agent's own session id (a subagent names itself in `agent_id`), for the app to find its transcript.
        // Only from the tab's foreground agent: a nested one run by its tools shares the terminal but not the chat.
        if let id = Self.agentSessionID(payload, agent: agent), AgentSessionEvent.isValidID(id),
           (payload["agent_id"] as? String ?? "").isEmpty, own == nil || isFromMainAgent(hook, in: session) {
            asks.setAgentSession(session, agent: agent, id: id)
        }
        guard blocking else {
            hook.close()
            return noted(Self.scoped(payload, to: session))
        }
        guard Self.hasCard(envelope) else {
            log.info("Handing a \(event ?? (envelope["event"] as? String) ?? "?", privacy: .public) ask back to the agent: no card for it")
            return hook.close()
        }
        // A form waits for its card alone (Claude draws its own only once the hook ends): with no app to show one, it
        // goes straight back.
        if payload["hook_event_name"] as? String == "Elicitation", !asks.hasSubscribers {
            log.info("Handing a form back to the agent: no app is open to show it")
            return hook.close()
        }
        hook.held = UUID()
        hook.call = calls.held(Self.scoped(payload, to: session), taken: Set(hooks.values.compactMap { $0.call?.id }))
        // Only Claude Code shows its own dialog while the hook waits, and only its PermissionRequest can be denied
        // there (an auto mode block's own denial is already in the transcript).
        if envelope["agent"] == nil, payload["hook_event_name"] as? String == "PermissionRequest", hook.call?.id != nil,
           let path = payload["transcript_path"] as? String, !path.isEmpty {
            hook.transcript = TranscriptTail(path: path)
        }
        guard asks.register(HeldAsk(id: hook.held!, session: session, payload: line), from: hook) else {
            log.error("Handing an ask back to the agent: too many are open")
            hook.held = nil
            return hook.close()
        }
        log.info("Holding a \(payload["hook_event_name"] as? String ?? "?", privacy: .public) ask from a hook")
        startProbe()
    }

    /// Whether `hook` was run by `session`'s foreground process, the agent the tab shows, rather than by an agent nested
    /// under it.
    private func isFromMainAgent(_ hook: HookConnection, in session: UUID) -> Bool {
        guard let peer = hook.peer, let leader = foregroundPID(session) else { return false }
        return PeerTTY.isMainAgent(peer: peer, foreground: leader, parent: PeerPolicy.parentPID)
    }

    /// `payload` with its `session_id` tied to the host session it came from (O1.6e): an agent's session id is only
    /// what its payload says, so a script in another tab that writes the same id must not withdraw this tab's asks.
    static func scoped(_ payload: [String: Any], to session: UUID) -> [String: Any] {
        guard let sid = payload["session_id"] as? String else { return payload }
        var payload = payload
        payload["session_id"] = session.uuidString + "/" + sid
        return payload
    }

    /// An event that isn't an ask, from an agent in one of this host's sessions: a call to pair later, or a sign that
    /// the agent went on without the answer a held ask waits for.
    private func noted(_ payload: [String: Any]) {
        guard let sid = payload["session_id"] as? String else { return }
        switch payload["hook_event_name"] as? String {
        case "PreToolUse":
            calls.record(payload)
        case "PostToolUse", "PostToolUseFailure":
            calls.finished(payload)
            guard let hook = hooks.values.first(where: { $0.call?.finishedBy(payload) == true }) else { return }
            log.info("Withdrawing an ask: its call finished in the agent")
            hook.close()
        case let event? where AgentCalls.movedOn.contains(event):
            calls.drop(sid)
            for hook in hooks.values where hook.call?.session == sid {
                log.info("Withdrawing an ask: the agent's session went on (\(event, privacy: .public))")
                hook.close()
            }
        default:
            break
        }
    }

    fileprivate func closed(_ hook: HookConnection) {
        hooks[ObjectIdentifier(hook)] = nil
        if hook.held != nil { asks.sourceClosed(hook) }
        if !hooks.values.contains(where: { $0.held != nil }) { stopProbe() }
    }

    /// The agent's own session id from a hook's payload: `session_id`, or Copilot's `sessionId` (its payloads are
    /// camelCase, as Coral.app's `CopilotHook` reads them).
    static func agentSessionID(_ payload: [String: Any], agent: HookAgent) -> String? {
        if let id = payload["session_id"] as? String { return id }
        return agent == .copilot ? payload["sessionId"] as? String : nil
    }

    /// An Antigravity envelope with its payload in Claude Code's shape (`AntigravityHooks.normalize`, as Coral for the
    /// notch reads it) and agy's own event name in `event`, and the line re-encoded from it. Nil when it doesn't parse.
    static func antigravity(_ envelope: [String: Any]) -> (envelope: [String: Any], line: [UInt8])? {
        guard let raw = envelope["payload"] as? [String: Any],
              let rawData = try? JSONSerialization.data(withJSONObject: raw),
              let json = try? JSONDecoder().decode(JSONValue.self, from: rawData),
              let data = try? JSONEncoder().encode(AntigravityHooks.normalize(json)),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var out = envelope
        out["payload"] = payload
        out["event"] = raw["hookEventName"] as? String
        guard let line = try? JSONSerialization.data(withJSONObject: out) else { return nil }
        return (out, [UInt8](line))
    }

    /// The events coral-hook waits on (`run()` in `hook/Sources/coral-hook/main.swift`): a PermissionRequest, Claude
    /// Code's PermissionDenied (an auto mode block) and form `Elicitation` (A5; held only for Coral Terminal), a Codex,
    /// Copilot or Antigravity question.
    static func isBlocking(_ envelope: [String: Any]) -> Bool {
        let payload = envelope["payload"] as? [String: Any] ?? [:]
        let agent = envelope["agent"] as? String
        let event = payload["hook_event_name"] as? String
        if event == "PermissionRequest" { return true }
        if agent == nil && event == "PermissionDenied" { return true }
        if agent == nil && event == "Elicitation" { return isFormElicitation(payload) }
        if agent == "codex" || agent == "antigravity", event == "PreToolUse",
           payload["tool_name"] as? String == "request_user_input" { return true }
        if agent == "copilot" {
            let hookEvent = envelope["event"] as? String
            return hookEvent == "permissionRequest" || (hookEvent == "preToolUse" && payload["toolName"] as? String == "ask_user")
        }
        return false
    }

    /// A blocking ask that waits on you, on its card or in the agent's own prompt: all but Claude Code's auto mode
    /// block, which is handed back unheld and which the agent takes as a denial and goes on.
    static func waitsOnYou(_ envelope: [String: Any]) -> Bool {
        let payload = envelope["payload"] as? [String: Any] ?? [:]
        return !(envelope["agent"] == nil && payload["hook_event_name"] as? String == "PermissionDenied")
    }

    /// A blocking ask Coral Terminal shows a card for, so it is held: a Claude Code or Codex `PermissionRequest`
    /// (questions and plans included, T3.6 and T3.7), Claude Code's form `Elicitation` (T3.8) and Codex's
    /// `request_user_input` on `PreToolUse`. Every other one
    /// (Claude Code's `PermissionDenied`, Copilot's asks) goes back to the agent's own prompt. The app hands back any
    /// it can't show (a secret question, a plan with no text).
    static func hasCard(_ envelope: [String: Any]) -> Bool {
        let payload = envelope["payload"] as? [String: Any] ?? [:]
        let agent = envelope["agent"] as? String
        let event = payload["hook_event_name"] as? String
        if agent == "codex" || agent == "antigravity", event == "PreToolUse" {
            return payload["tool_name"] as? String == "request_user_input"
        }
        if agent == nil, event == "Elicitation" { return isFormElicitation(payload) }
        return (agent == nil || agent == "codex" || agent == "pi") && event == "PermissionRequest"
    }

    /// A form Elicitation, as coral-hook holds it: `mode` "form" or none (a URL one opens a page and isn't held).
    static func isFormElicitation(_ payload: [String: Any]) -> Bool {
        (payload["mode"] as? String ?? "form") == "form"
    }

    private func startProbe() {
        guard probe == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + Self.probeInterval, repeating: Self.probeInterval, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                for hook in self.hooks.values where hook.held != nil {
                    hook.probe()
                    // Denied in the agent's own dialog: no hook fires, only the call's result reaches the transcript.
                    if !hook.isClosed, let id = hook.call?.id, hook.transcript?.hasResult(for: id) == true {
                        log.info("Withdrawing an ask: its call's result is in the transcript")
                        hook.close()
                    }
                }
            }
        }
        timer.resume()
        probe = timer
    }

    private func stopProbe() {
        probe?.cancel()
        probe = nil
    }
}

/// One hook connection: its line, then (for a blocking ask) the wait for a reply.
@MainActor
final class HookConnection: AskSource {
    private let fd: Int32
    /// The process at the other end, as the socket says at accept.
    let peer: pid_t?
    private weak var listener: HookListener?
    /// Owns the fd: it closes it when cancelled. Suspended once the line is in (EOF would fire forever), and only
    /// cancelled on `close`.
    private let readSource: DispatchSourceRead
    private var suspended = false
    private var line: [UInt8] = []
    private var deadline: DispatchWorkItem?
    private(set) var isClosed = false
    private(set) var outputFailed = false
    /// The ask this hook holds, once it is one.
    var held: UUID?
    /// The agent's call behind that ask, and its transcript when the agent may deny it in its own dialog.
    var call: HeldCall?
    var transcript: TranscriptTail?

    init(fd: Int32, peer: pid_t?, listener: HookListener) {
        self.fd = fd
        self.peer = peer
        self.listener = listener
        readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        readSource.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.readAvailable() } }
        readSource.setCancelHandler { [fd] in Darwin.close(fd) }
        readSource.resume()
        let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.close() } }
        deadline = item
        DispatchQueue.main.asyncAfter(deadline: .now() + HookListener.readDeadline, execute: item)
    }

    private func readAvailable() {
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN { return }
                return close()
            }
            // EOF: coral-hook half-closed after its line (or sent nothing).
            if n == 0 { return finishLine() }
            let end = buffer[0..<n].firstIndex(of: 0x0A)
            line += buffer[0..<(end ?? n)]
            if line.count > HookListener.lineLimit { return close() }
            if end != nil { return finishLine() }
        }
    }

    private func finishLine() {
        deadline?.cancel()
        deadline = nil
        // Nothing more to read: the source would fire on EOF forever.
        readSource.suspend()
        suspended = true
        guard !line.isEmpty, line.count <= HookListener.lineLimit else { return close() }
        listener?.received(line, from: self)
    }

    func probe() {
        var nul: UInt8 = 0
        let n = write(fd, &nul, 1)
        if n < 0 && errno != EAGAIN && errno != EINTR { close() }
    }

    func deliverReply(askID: UUID, reply: [UInt8]) -> Bool {
        var offset = 0
        let giveUpAt = DispatchTime.now() + HookListener.replyDeadline
        while offset < reply.count {
            let n = reply[offset...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if n > 0 {
                offset += n
            } else if n < 0 && errno == EINTR {
                continue
            } else if n < 0 && errno == EAGAIN {
                // A reply is a few hundred bytes into an empty socket buffer; a full one means the hook stopped reading.
                usleep(1000)
                if offset == 0 && !isAlive() { break }
                if DispatchTime.now() >= giveUpAt { break }
            } else {
                outputFailed = true
                break
            }
        }
        if offset < reply.count { outputFailed = true }
        if offset > 0 && offset < reply.count {
            // Part of a reply went out: a reset, not an EOF, so coral-hook reads an error instead of a cut-off reply.
            var reset = linger(l_onoff: 1, l_linger: 0)
            setsockopt(fd, SOL_SOCKET, SO_LINGER, &reset, socklen_t(MemoryLayout<linger>.size))
        }
        // Closing is how coral-hook knows the reply is complete.
        close()
        return !outputFailed
    }

    private func isAlive() -> Bool {
        var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        return poll(&p, 1, 0) >= 0 && p.revents & Int16(POLLHUP | POLLERR | POLLNVAL) == 0
    }

    func release() { close() }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        deadline?.cancel()
        transcript = nil
        // A suspended source must be resumed to be cancelled; the cancel handler closes the fd.
        if suspended { readSource.resume() }
        readSource.cancel()
        listener?.closed(self)
    }
}
