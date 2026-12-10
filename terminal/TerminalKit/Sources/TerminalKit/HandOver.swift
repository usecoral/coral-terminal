import Foundation

// T0.13: when the user turns Coral Terminal off under Login Items, launchd sends the agent's host SIGTERM. Instead of
// hanging up every session at once, the host tells the app (`Message.stopping`), and on the app's answer either ends
// them or hands each one to the app's own socket host (`Message.adopt`), which keeps them running until the app quits.

/// What the agent's host says to each window whose session it handed over, as an `error` frame (every client version
/// reads those) right before it closes the connection. Only this tells a window's feed to reopen the session on the
/// socket host; any other hang-up is a lost host, as before.
public enum HandOverNote {
    public static let moved = "This session moved to Coral Terminal's own session host"
    /// L6: the host is replacing itself with its updated binary in the same process (`ExecHandOff`) and keeps every
    /// session. A window reopens its session where it was, on the same route, once the new image listens.
    public static let upgrading = "Coral Terminal's session host is updating in place"
}

/// Host to every app that follows stops (`Message.stopFollow`), version 6: the host was told to stop and holds
/// `sessions` sessions for at most `seconds` more, waiting for `Message.stopAnswer`. No answer by then ends them.
public struct StopNotice: Codable, Equatable, Sendable {
    public var sessions: Int
    public var seconds: Int

    public init(sessions: Int, seconds: Int) {
        self.sessions = sessions
        self.seconds = seconds
    }
}

/// App to host, version 6: what to do with the sessions a `StopNotice` held. `keep` hands them to this bundle's socket
/// host, which the app starts; otherwise they end now. `switchedOff` says the user turned the agent off in Login Items,
/// so each window may say that is why its session ended; false for anything else (logout, shutdown).
public struct StopAnswer: Codable, Equatable, Sendable {
    public var keep: Bool
    public var switchedOff: Bool

    public init(keep: Bool, switchedOff: Bool = true) {
        self.keep = keep
        self.switchedOff = switchedOff
    }
}

/// Host to every app that follows stops, version 6, right before it exits: the sessions the socket host took over
/// (`kept`) and the ones that ended (`ended`).
public struct StopResult: Codable, Equatable, Sendable {
    public var kept: [UUID]
    public var ended: [UUID]

    public init(kept: [UUID], ended: [UUID]) {
        self.kept = kept
        self.ended = ended
    }
}

/// Host to host, version 6: one live session handed over. The PTY's master and the session's `SharedRing` arrive with
/// this frame (SCM_RIGHTS, in that order). `pid` is the session's child (login(1)), which the adopting host didn't
/// start: it tracks its exit with kqueue, never `waitpid`. `input` is what the shell hadn't read yet.
public struct AdoptRequest: Codable, Equatable, Sendable {
    /// The most queued input that travels with a session; past it the rest is dropped (and logged).
    public static let maxInput = 256 * 1024

    public var session: UUID
    public var pid: Int32
    /// Seconds since 1970.
    public var startedAt: Double
    public var input: Data

    public init(session: UUID, pid: Int32, startedAt: Double, input: Data = Data()) {
        self.session = session
        self.pid = pid
        self.startedAt = startedAt
        self.input = input
    }
}

/// Host to host, version 6: the answer to one `AdoptRequest`. Nil `refusal` means the session runs here now.
public struct AdoptReply: Codable, Equatable, Sendable {
    public var session: UUID
    public var refusal: String?

    public init(session: UUID, refusal: String? = nil) {
        self.session = session
        self.refusal = refusal
    }
}
