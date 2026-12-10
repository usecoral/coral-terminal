import Foundation

/// The Watchdog's watch of an agent's prompt as the phone sees it (M7 §1): the asks and how far they got. Phones that
/// don't know it ignore it; a Mac that doesn't send it leaves `AgentSummary.watch` nil.
public struct AgentWatchSummary: Codable, Equatable, Hashable, Sendable {
    public enum Phase: String, Codable, Sendable {
        /// Asks found; the Mac waits for Watch or Not now.
        case offered
        /// Accepted; the agent works, or Coral is checking or nudging it.
        case watching
        /// Every check is in: the statuses are final for this prompt.
        case finished
        /// A phase this build doesn't know.
        case unknown

        public init(from decoder: Decoder) throws {
            self = Phase(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    public struct Ask: Codable, Equatable, Hashable, Sendable {
        public enum Status: String, Codable, Sendable {
            case open, done, unsure
            /// A status this build doesn't know.
            case unknown

            public init(from decoder: Decoder) throws {
                self = Status(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
            }
        }

        /// "Add the dark icons".
        public var text: String
        public var status: Status
        /// How many nudges named this ask.
        public var nudges: Int

        public init(text: String, status: Status = .open, nudges: Int = 0) {
            self.text = text
            self.status = status
            self.nudges = nudges
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            text = try c.value(.text, or: "")
            status = try c.value(.status, or: .unknown)
            nudges = try c.value(.nudges, or: 0)
        }
    }

    public var phase: Phase
    public var asks: [Ask]
    /// When the prompt was watched (the offer's start), so the phone can tell one prompt's watch from the next.
    public var startedAt: Date

    public init(phase: Phase, asks: [Ask], startedAt: Date) {
        self.phase = phase
        self.asks = asks
        self.startedAt = startedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        phase = try c.value(.phase, or: .unknown)
        asks = try c.value(.asks, or: [])
        startedAt = try c.value(.startedAt, or: wireEpoch)
    }

    public var doneCount: Int { asks.filter { $0.status == .done }.count }
    public var openCount: Int { asks.filter { $0.status == .open }.count }
}

/// Phone → Mac: the user's answer to a watch, from the agent's thread or a done notification. The Mac acts on it only
/// while the watch it names is still current (`startedAt`); on Coral Free it holds it like any phone action
/// (`HeldAction.Kind.watch`). Macs that don't know it ignore it.
public struct WatchAnswer: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum Choice: String, Codable, Sendable {
        /// The offer's Watch.
        case watch
        /// The offer's Not now.
        case notNow
        /// Stop watching this prompt.
        case stopWatching
        /// The done card's Send it back: nudge the open asks once more.
        case sendBack
        /// A choice this build doesn't know.
        case unknown

        public init(from decoder: Decoder) throws {
            self = Choice(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    public var id: UUID
    public var agentID: String
    public var choice: Choice
    /// `AgentWatchSummary.startedAt` of the watch answered.
    public var startedAt: Date

    public init(id: UUID = UUID(), agentID: String, choice: Choice, startedAt: Date) {
        self.id = id
        self.agentID = agentID
        self.choice = choice
        self.startedAt = startedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        agentID = try c.decode(String.self, forKey: .agentID)
        choice = try c.value(.choice, or: .unknown)
        startedAt = try c.value(.startedAt, or: wireEpoch)
    }
}
