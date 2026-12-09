import Dispatch
import Foundation
import TerminalKit

/// The agent face's view of every session (T0.12 step 3): one `FaceLine` per session, a
/// sequence number that moves only when a line changes, and `wait` requests held until it does, so an agent never
/// polls in a loop. Read only: it looks at sessions and the ask table and changes neither.
///
/// State: `ask` while the session has an open ask, `run` while it printed in the last `quietAfter`, `idle` after that,
/// `gone` once it ended. `done` and `err` need the agent's own state (hooks, T3) and aren't set yet.
@MainActor
final class FaceBoard {
    /// Output this recent counts as working.
    static let quietAfter: Duration = .seconds(2)
    /// How often state is looked at again while someone waits (the run → idle change has no event of its own).
    static let tick: TimeInterval = 1
    /// Ended sessions kept as `gone` lines, so a waiter that missed the end still hears of it.
    static let goneMemory = 64

    struct Snapshot {
        let id: UUID
        let agent: FaceAgent
        let state: FaceState
        let ask: FaceAsk?
    }

    private struct Waiter {
        let connection: Connection
        let request: FaceRequest
        let deadline: ContinuousClock.Instant
    }

    /// What the board shows, asked fresh on every look.
    private let snapshot: @MainActor () -> [Snapshot]
    private var aliases: [UUID: String] = [:]
    private var nextAlias = 1
    private var seq: UInt64 = 1
    private var lines: [UUID: FaceLine] = [:]
    private var gone: [UUID] = []
    private var waiters: [Waiter] = []
    private var timer: DispatchSourceTimer?
    /// Nothing is looked at until a face first asks: a host nobody reads does no work for it.
    private var active = false

    init(snapshot: @escaping @MainActor () -> [Snapshot]) {
        self.snapshot = snapshot
    }

    func request(_ request: FaceRequest, from connection: Connection) {
        active = true
        refresh()
        if request.ids {
            let text = lines.sorted { $0.value.alias.localizedStandardCompare($1.value.alias) == .orderedAscending }
                .filter { $0.value.state != .gone }
                .map { "\($0.value.alias) \($0.key.uuidString)\n" }.joined()
            return connection.send(.face(seq: seq, text: text))
        }
        // A `since` past this board's (from before a host restart) gets everything, as a first look does.
        if request.since > seq {
            var fresh = request
            fresh.since = 0
            return reply(to: connection, fresh)
        }
        if request.since == 0 || request.since < seq || request.timeoutMs == 0 {
            return reply(to: connection, request)
        }
        waiters.append(Waiter(connection: connection, request: request,
                              deadline: .now + .milliseconds(Int(request.timeoutMs))))
        startTimer()
    }

    /// Looks at every session again; any line that changed takes the next sequence number, and waiters behind it are
    /// answered. Called on every ask event, session start and end, and each `tick` while someone waits.
    func refresh() {
        guard active else { return }
        let now = snapshot()
        var changed = false
        var seen = Set<UUID>()
        for s in now {
            seen.insert(s.id)
            let alias = alias(for: s.id)
            let old = lines[s.id]
            let line = FaceLine(seq: old?.seq ?? 0, alias: alias, agent: s.agent, state: s.state, ask: s.ask)
            if old.map({ $0.agent != line.agent || $0.state != line.state || $0.ask != line.ask }) ?? true {
                seq += 1
                var updated = line
                updated.seq = seq
                lines[s.id] = updated
                changed = true
            }
        }
        for (id, line) in lines where !seen.contains(id) && line.state != .gone {
            seq += 1
            lines[id] = FaceLine(seq: seq, alias: line.alias, agent: line.agent, state: .gone)
            gone.append(id)
            changed = true
        }
        while gone.count > Self.goneMemory {
            let id = gone.removeFirst()
            lines[id] = nil
            aliases[id] = nil
        }
        if changed { answerWaiters() }
    }

    private func alias(for id: UUID) -> String {
        if let alias = aliases[id] { return alias }
        let alias = "c\(nextAlias)"
        nextAlias += 1
        aliases[id] = alias
        return alias
    }

    private func reply(to connection: Connection, _ request: FaceRequest) {
        let text = lines.values.filter { $0.seq > request.since && (request.since > 0 || $0.state != .gone) }
            .sorted { $0.seq < $1.seq }
            .map { (request.json ? $0.json : $0.positional) + "\n" }.joined()
        connection.send(.face(seq: seq, text: text))
    }

    /// Answers every waiter that has news (something changed after its `since`) or whose time is up (an empty reply).
    private func answerWaiters() {
        let now = ContinuousClock.now
        waiters.removeAll { waiter in
            if waiter.connection.isClosed { return true }
            guard waiter.request.since < seq || waiter.deadline <= now else { return false }
            reply(to: waiter.connection, waiter.request)
            return true
        }
        if waiters.isEmpty { stopTimer() }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + Self.tick, repeating: Self.tick, leeway: .milliseconds(200))
        t.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refresh()
                self.answerWaiters()
            }
        }
        t.resume()
        timer = t
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }
}
