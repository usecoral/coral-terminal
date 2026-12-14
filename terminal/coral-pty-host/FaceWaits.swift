import Foundation
// The tests compile this file in next to TerminalKit's sources, which they then have without an import.
#if !TERMINALKIT_COMPILED_IN
import TerminalKit
#endif

/// AS1: what `coral-terminal wait ALIAS...` waits for, from the face's own state lines (`FaceBoard`). Fed every line
/// change with the SEQ it took, it keeps when each session last started a turn (entered `run`) and last ended one
/// (left `run` or `ask` for `done` or `idle`), so a wait can tell a turn that ended after a given SEQ from one that
/// ended before it. Pure: the host holds the waits and their connections (`FaceActRouter`).
///
/// `after` is for a lead that just sent a child a message: the child may still show the end of its earlier turn, which
/// must not answer a wait for the reply. `send` prints the SEQ to pass as `--after`.
struct FaceWaits {
    enum Until: String {
        case done, stop, ask, any
    }

    struct Track: Equatable {
        var state: FaceState
        /// The SEQ of the line's last change.
        var seq: UInt64
        var lastRunSeq: UInt64?
        var lastStopSeq: UInt64?
    }

    private(set) var tracks: [UUID: Track] = [:]
    /// Sessions the host took back across an exec hand-over (`Host.resume`): what they did before it isn't known here.
    var takenBack: Set<UUID> = []
    /// Sessions the board forgot (`FaceBoard.goneMemory`) are dropped here too, oldest first.
    static let limit = 1024

    /// `--after` as this board counts. The SEQ carries across an exec (`ExecHandOff.State.faceSeq`), so one past it
    /// is from an image that couldn't hand it on: for a turn, any turn seen here (0); for `any`, a change after the
    /// wait began (nil).
    static func clampedAfter(_ after: UInt64?, board seq: UInt64, until: Until) -> UInt64? {
        guard let after, after > seq else { return after }
        return until == .any ? nil : 0
    }

    /// A message went to these sessions: what comes now is a turn this image will see start, never one that ended
    /// before the exec.
    mutating func sent(to sessions: [UUID]) {
        takenBack.subtract(sessions)
    }

    mutating func observe(_ session: UUID, state: FaceState, seq: UInt64) {
        var track = tracks[session] ?? Track(state: state, seq: seq)
        let before = tracks[session]?.state
        if state == .run, before != .run { track.lastRunSeq = seq }
        if let before, before == .run || before == .ask, state == .done || state == .idle { track.lastStopSeq = seq }
        track.state = state
        track.seq = seq
        if tracks[session] == nil, tracks.count >= Self.limit {
            // Gone ones first: they can only answer with "gone", which an unknown session answers too.
            if let old = tracks.first(where: { $0.value.state == .gone })?.key ?? tracks.keys.first { tracks[old] = nil }
        }
        tracks[session] = track
    }

    /// The word a target's line in the wait's output takes once it got where the wait wants it, nil until then. An
    /// unknown session is gone (the board forgot it): it can't get anywhere any more.
    /// - Parameters:
    ///   - after: the `--after` SEQ, if any.
    ///   - since: the board's SEQ when the wait began: `any` counts only changes after it, or after `after`.
    func word(for session: UUID, until: Until, after: UInt64?, since: UInt64) -> String? {
        guard let track = tracks[session], track.state != .gone else { return "gone" }
        switch until {
        case .done, .stop:
            // `stop` is `done` or gone, which the guard above answered.
            // At rest with no turn this image saw start, in a session taken back across an exec: its turn ended under
            // the image before, which kept the sessions but not this history (MS0.2b: waits timed out on two children
            // long done). One this image made stays strict: idle from its start may not have run yet. With `--after`,
            // whose SEQ may be the old image's, a new turn is still awaited.
            if track.lastRunSeq == nil, after == nil, takenBack.contains(session),
               track.state == .done || track.state == .idle { return "done" }
            guard let run = track.lastRunSeq, let stop = track.lastStopSeq, stop > run, after.map({ run > $0 }) ?? true,
                  track.state == .done || track.state == .idle else { return nil }
            return "done"
        case .ask:
            return track.state == .ask ? "ask" : nil
        case .any:
            return track.seq > (after ?? since) ? track.state.rawValue : nil
        }
    }
}

/// AS1: which face connections are taken at accept, before any proof: at most `perPeer` from one process (an agent's
/// MCP server holds one per tool call, a wait up to 15 minutes) and `total` in all, so one lead can't hold every one
/// and shut out the other tabs and the person's own `coral-terminal state`.
struct FaceAdmission {
    var perPeer = 6
    var total = 32

    /// Whether one more from `pid` fits beside the face connections open now (`open`, each one's pid).
    func admits(pid: pid_t, open: [pid_t]) -> Bool {
        open.count < total && open.filter { $0 == pid }.count < perPeer
    }
}

/// AS1: how many relayed acts, or waits, may run at once. Each `coral-terminal` call is its own connection, so a cap
/// per connection holds nothing: they count by the tab the host proved is calling, and across every tab.
struct FaceActLimits {
    var perCaller = 8
    var total = 64

    /// Whether one more from `caller` fits beside `running` (the caller of each one running now).
    func admits(caller: UUID, running: [UUID]) -> Bool {
        running.count < total && running.filter { $0 == caller }.count < perCaller
    }
}
