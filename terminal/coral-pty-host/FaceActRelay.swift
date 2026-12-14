import Dispatch
import Foundation
import TerminalKit

/// AS1 (docs/41 §2): the face's acts once the host proved which tab's main agent calls (`FaceCaller`, in
/// `Host.faceAct`). Aliases become session ids by the face's own table (`FaceBoard`); `wait` is answered here, from
/// the face's state lines (`FaceWaits`); every other verb goes to the newest app that speaks version 16, as a share
/// ask does (`ShareRelay`), with the proven caller, and the app's answer goes back as the face's final reply. Nothing
/// here starts, types or stops anything: the app does, after its own checks (consent, limits, scope).
@MainActor
final class FaceActRouter {
    /// At most this many acts relayed, and this many waits, at once (`FaceActLimits`).
    static let limits = FaceActLimits()
    /// Waits hold a face connection for up to 15 minutes each, so a tab gets fewer (`FaceAdmission`).
    static let waitLimits = FaceActLimits(perCaller: 4)
    /// How long the app may take: a start may wait on the person's consent card.
    static let startAnswerWait: TimeInterval = 150
    static let answerWait: TimeInterval = 30
    /// How long a session the app just opened may take to reach the host before its id is printed instead of an alias.
    static let sessionWait: TimeInterval = 2
    static let defaultTimeout = 600
    static let timeoutRange = 1...3600

    static let noWindow = "Open Coral Terminal, then ask again"
    static let windowClosed = "Coral Terminal's window closed"
    static let noAnswer = "No answer from Coral"
    static let tooMany = "Too many at once"

    private struct Relay {
        /// The face's own act, for its id and verb.
        let act: FaceAct
        let caller: UUID
        weak var face: Connection?
        weak var app: Connection?
        let timer: DispatchSourceTimer
        /// The app answered: later answers to the same id change nothing.
        var answered = false
    }

    private struct Wait {
        let actID: UUID
        let caller: UUID
        weak var face: Connection?
        let targets: [(session: UUID, alias: String)]
        let until: FaceWaits.Until
        let after: UInt64?
        let since: UInt64
        var reported: Set<UUID> = []
        let timer: DispatchSourceTimer
    }

    private let board: FaceBoard
    /// Whether the host has a session now (`Host.sessions`).
    private let knows: @MainActor (UUID) -> Bool
    /// Keyed by the host's own relay id.
    private var relays: [UUID: Relay] = [:]
    private var waits: [UUID: Wait] = [:]
    private var tracker = FaceWaits()

    init(board: FaceBoard, knows: @escaping @MainActor (UUID) -> Bool) {
        self.board = board
        self.knows = knows
        // What the board already showed before the first act, so a turn that ended then still counts.
        for (id, line) in board.current.sorted(by: { $0.value.seq < $1.value.seq }) {
            tracker.observe(id, state: line.state, seq: line.seq)
        }
        board.onLine = { [weak self] id, line in self?.tracker.observe(id, state: line.state, seq: line.seq) }
        board.onChange = { [weak self] in self?.checkWaits() }
    }

    /// Sessions the host took back across an exec hand-over (`Host.resume`), told once it took them.
    func tookBack(_ sessions: Set<UUID>) {
        tracker.takenBack.formUnion(sessions)
    }

    /// An act from `face`, whose main agent in `caller` the host proved. `apps`: the app connections, newest first.
    func act(_ act: FaceAct, from face: Connection, caller: UUID, apps: [Connection]) {
        // From the first act on, the board follows every state change, so a wait sees each turn a child takes.
        board.activate()
        // The same id again from the same face while the first runs: a resend, not a second act.
        if relays.values.contains(where: { $0.face === face && $0.act.id == act.id })
            || waits.values.contains(where: { $0.face === face && $0.actID == act.id }) {
            log.notice("Ignoring a face act that reused a running act's id")
            return
        }
        guard act.hasRightTargets else { return final(face, act.id, .usage, ["\(act.verb.rawValue): wrong number of aliases"]) }
        var targets: [(session: UUID, alias: String)] = []
        for alias in act.targets where !targets.contains(where: { $0.alias == alias }) {
            guard let session = board.session(for: alias) else { return final(face, act.id, .usage, ["No tab \(alias)"]) }
            guard session != caller else { return final(face, act.id, .usage, ["\(alias) is this tab"]) }
            targets.append((session, alias))
        }
        if act.verb == .wait { return wait(act, targets: targets, caller: caller, from: face) }
        if act.verb == .send { tracker.sent(to: targets.map(\.session)) }
        relay(act, targets: targets.map(\.session), caller: caller, from: face, apps: apps)
    }

    /// From an app: the answer to a relay. Only the connection that was asked may answer, once.
    func answer(_ answer: FaceActAnswer, from app: Connection) {
        guard var relay = relays[answer.id], relay.app === app, !relay.answered else { return }
        relay.answered = true
        relay.timer.cancel()
        relays[answer.id] = relay
        deliver(answer, deadline: .now() + Self.sessionWait)
    }

    func connectionClosed(_ connection: Connection) {
        for (id, relay) in relays {
            if relay.face === connection || relay.face == nil {
                relay.timer.cancel()
                relays[id] = nil
            } else if relay.app === connection || relay.app == nil, !relay.answered {
                relay.timer.cancel()
                relays[id] = nil
                final(relay.face, relay.act.id, .noWindow, [Self.windowClosed])
            }
        }
        for (id, wait) in waits where wait.face === connection || wait.face == nil {
            end(id)
        }
    }

    // MARK: Relay

    private func relay(_ act: FaceAct, targets: [UUID], caller: UUID, from face: Connection, apps: [Connection]) {
        // Each CLI call is its own connection: the caps count by the proven caller tab, and in all.
        guard Self.limits.admits(caller: caller, running: relays.values.map(\.caller)) else {
            return final(face, act.id, .limit, [Self.tooMany])
        }
        guard let app = apps.first(where: { !$0.isClosed && $0.version >= FrameType.faceActRelay.sinceVersion }) else {
            return final(face, act.id, .noWindow, [Self.noWindow])
        }
        // The hint did its job at the proof; the app hears only the proven caller.
        var args = act.args
        args["tab"] = nil
        let id = UUID()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + (act.verb == .start ? Self.startAnswerWait : Self.answerWait))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let relay = self.relays.removeValue(forKey: id) else { return }
                self.final(relay.face, relay.act.id, .no, [Self.noAnswer])
            }
        }
        relays[id] = Relay(act: act, caller: caller, face: face, app: app, timer: timer)
        timer.resume()
        app.send(.faceActRelay(FaceActRelay(id: id, verb: act.verb, args: args, caller: caller, targets: targets)))
    }

    /// Sends the app's answer with each `{sN}` as an alias. A session the app just opened may not have reached the
    /// host yet: it is looked for again until `deadline`, then printed as its id.
    private func deliver(_ answer: FaceActAnswer, deadline: DispatchTime) {
        guard let relay = relays[answer.id] else { return }
        let missing = answer.sessions.contains { !knows($0) }
        if missing, DispatchTime.now() < deadline {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                MainActor.assumeIsolated { self?.deliver(answer, deadline: deadline) }
            }
            return
        }
        relays[answer.id] = nil
        var lines = answer.rendered { [board, knows] id in (knows(id) ? board.alias(of: id) : nil) ?? id.uuidString }
        // A message queued: the face's SEQ now, so `wait --after` hears only what comes after it.
        if relay.act.verb == .send, answer.code == .ok, let last = lines.indices.last { lines[last] += " @\(board.seq)" }
        final(relay.face, relay.act.id, answer.code, lines)
    }

    // MARK: Wait

    private func wait(_ act: FaceAct, targets: [(session: UUID, alias: String)], caller: UUID, from face: Connection) {
        guard let until = FaceWaits.Until(rawValue: act.args["until"] ?? "done") else {
            return final(face, act.id, .usage, ["wait: --until is done, stop, ask or any"])
        }
        guard let timeout = act.args["timeout"].map({ Int($0) }) ?? Self.defaultTimeout else {
            return final(face, act.id, .usage, ["wait: --timeout takes whole seconds"])
        }
        var after: UInt64?
        if let word = act.args["after"] {
            guard let seq = UInt64(word) else { return final(face, act.id, .usage, ["wait: --after takes a SEQ"]) }
            after = seq
        }
        guard Self.waitLimits.admits(caller: caller, running: waits.values.map(\.caller)) else {
            return final(face, act.id, .limit, [Self.tooMany])
        }
        // A fresh look, so the wait starts from what is true now.
        board.refresh()
        // A SEQ past this board's came from an image that couldn't hand its count on (`FaceWaits.clampedAfter`).
        after = FaceWaits.clampedAfter(after, board: board.seq, until: until)
        let id = UUID()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        let seconds = min(max(timeout, Self.timeoutRange.lowerBound), Self.timeoutRange.upperBound)
        timer.schedule(deadline: .now() + .seconds(seconds))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let wait = self.waits[id] else { return }
                let left = wait.targets.filter { !wait.reported.contains($0.session) }.map(\.alias)
                self.end(id)
                self.final(wait.face, wait.actID, .no, ["timeout " + left.joined(separator: " ")])
            }
        }
        waits[id] = Wait(actID: act.id, caller: caller, face: face, targets: targets, until: until, after: after, since: board.seq,
                         timer: timer)
        timer.resume()
        board.hold()
        check(id)
    }

    private func checkWaits() {
        for id in Array(waits.keys) { check(id) }
    }

    /// Sends a line for each target that got where the wait wants it, once, and the final `@SEQ` when all did.
    private func check(_ id: UUID) {
        guard var wait = waits[id] else { return }
        guard let face = wait.face, !face.isClosed else { return end(id) }
        for target in wait.targets where !wait.reported.contains(target.session) {
            guard let word = tracker.word(for: target.session, until: wait.until, after: wait.after, since: wait.since)
            else { continue }
            wait.reported.insert(target.session)
            face.send(.faceActReply(FaceActReply(id: wait.actID, code: .ok, lines: ["\(target.alias) \(word)"], final: false)))
        }
        waits[id] = wait
        if wait.reported.count == wait.targets.count {
            end(id)
            final(face, wait.actID, .ok, ["@\(board.seq)"])
        }
    }

    private func end(_ id: UUID) {
        guard let wait = waits.removeValue(forKey: id) else { return }
        wait.timer.cancel()
        board.release()
    }

    private func final(_ face: Connection?, _ id: UUID, _ code: FaceExit, _ lines: [String]) {
        face?.send(.faceActReply(FaceActReply(id: id, code: code, lines: lines, final: true)))
    }
}
