import Foundation

/// What a Mac last told the relay about itself.
public enum MacPresenceState: String, Codable, Sendable {
    case online, asleep, quit
}

/// A Mac's presence as the relay holds it. `seenAt` is the relay's clock when the Mac last wrote it.
public struct MacPresence: Sendable, Equatable {
    public var state: MacPresenceState
    public var seenAt: Date

    public init(state: MacPresenceState, seenAt: Date) {
        self.state = state
        self.seenAt = seenAt
    }
}

/// What the phone can say about a Mac it can't hear from.
public enum MacReachability: Equatable, Sendable {
    case online
    case asleep(since: Date)
    case quit(at: Date)
    /// Heartbeats stopped: the Mac lost its network, crashed or lost power.
    case offline(since: Date)
    /// No presence: a Mac on an older build, or not read yet.
    case unknown
}

extension MacPresence {
    /// How often a running Mac writes `.online`.
    public static let heartbeat: TimeInterval = 2 * 60
    /// Heartbeat is every 2 min; two missed plus a minute of slack.
    public static let staleAfter: TimeInterval = 5 * 60

    /// `seenAt` is the relay's clock and `now` the phone's; a few seconds of skew don't matter at this scale.
    public func reachability(now: Date) -> MacReachability {
        switch state {
        case .asleep: .asleep(since: seenAt)
        case .quit: .quit(at: seenAt)
        case .online: now.timeIntervalSince(seenAt) > Self.staleAfter ? .offline(since: seenAt) : .online
        }
    }
}

extension Optional where Wrapped == MacPresence {
    public func reachability(now: Date) -> MacReachability {
        self?.reachability(now: now) ?? .unknown
    }
}
