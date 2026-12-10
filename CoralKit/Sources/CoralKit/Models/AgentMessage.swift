import Foundation

/// Phone → Mac: something the user tells one of their agents. The Mac decides whether and how it goes
/// (to the session now, or as a note after the agent's current step) and replies with a `MessageResult`.
public struct AgentMessage: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// Stays the same when the phone sends it again, so the Mac delivers it once.
    public var id: UUID
    /// The agent's session.
    public var sessionID: String
    public var text: String
    public var sentAt: Date
    /// The user saw that this agent runs without asking and sends anyway. The Mac refuses a message to
    /// such an agent without it.
    public var allowWithoutAsking: Bool
    /// Photos sent with it, in order, each already in the relay's blob table. At most `maxImages`.
    public var images: [MessageImage]

    public static let maxImages = 5

    public init(id: UUID = UUID(), sessionID: String, text: String, sentAt: Date, allowWithoutAsking: Bool = false,
                images: [MessageImage] = []) {
        self.id = id
        self.sessionID = sessionID
        self.text = text
        self.sentAt = sentAt
        self.allowWithoutAsking = allowWithoutAsking
        self.images = images
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        text = try c.value(.text, or: "")
        sentAt = try c.value(.sentAt, or: wireEpoch)
        allowWithoutAsking = try c.value(.allowWithoutAsking, or: false)
        images = try c.value(.images, or: [])
    }
}

/// Phone → Mac: take back a message that still waits on the Mac (a note for the agent's next step, or held on
/// Coral Free). The Mac answers with a `MessageResult`: `undone`, or the outcome it already had when it's too late.
public struct MessageUndo: Codable, Equatable, Hashable, Sendable {
    public var messageID: UUID
    public var sessionID: String

    public init(messageID: UUID, sessionID: String) {
        self.messageID = messageID
        self.sessionID = sessionID
    }
}

/// A photo of an `AgentMessage`: the blob holding its sealed `image` envelope.
public struct MessageImage: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// The `PhoneImage` id inside the blob.
    public var id: UUID
    public var blobID: UUID

    public init(id: UUID, blobID: UUID) {
        self.id = id
        self.blobID = blobID
    }
}

/// Phone → Mac, sealed into one relay blob: a photo, already scaled on the phone (long edge at most
/// `maxEdge`). The Mac decodes and normalizes it again before it reaches a project; anything that isn't
/// a PNG, JPEG or HEIC image is refused.
public struct PhoneImage: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var data: Data
    /// "jpg" or "png".
    public var fileExtension: String

    public static let maxEdge = 1568
    /// Raw bytes; the blob table takes about 9 MB once sealed and base64'd.
    public static let maxBytes = 6_000_000

    public init(id: UUID, data: Data, fileExtension: String) {
        self.id = id
        self.data = data
        self.fileExtension = fileExtension
    }
}

/// Mac → phone: what happened to an `AgentMessage`.
public struct MessageResult: Codable, Equatable, Hashable, Sendable {
    /// Encodes as `{"kind": ..., ...}`. `detail` and `reason` are user-facing.
    public enum Outcome: Codable, Equatable, Hashable, Sendable {
        /// Reached the session now: "Sent to its Claude Code session".
        case delivered(detail: String)
        /// Waits on the Mac as a note: "Arrives after its current step".
        case queued(detail: String)
        /// Not sent: "This agent ended."
        case rejected(reason: String)
        /// Taken back with `MessageUndo` before the agent read it.
        case undone
        /// A kind this build doesn't know.
        case unsupported(kind: String)

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: TagKey.self)
            let kind = try c.decode(String.self, forKey: .kind)
            switch kind {
            case "delivered": self = .delivered(detail: try c.value(TagKey("detail"), or: ""))
            case "queued": self = .queued(detail: try c.value(TagKey("detail"), or: ""))
            case "rejected": self = .rejected(reason: try c.value(TagKey("reason"), or: ""))
            case "undone": self = .undone
            default: self = .unsupported(kind: kind)
            }
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: TagKey.self)
            switch self {
            case .delivered(let detail):
                try c.encode("delivered", forKey: .kind)
                try c.encode(detail, forKey: TagKey("detail"))
            case .queued(let detail):
                try c.encode("queued", forKey: .kind)
                try c.encode(detail, forKey: TagKey("detail"))
            case .rejected(let reason):
                try c.encode("rejected", forKey: .kind)
                try c.encode(reason, forKey: TagKey("reason"))
            case .undone:
                try c.encode("undone", forKey: .kind)
            case .unsupported(let kind):
                try c.encode(kind, forKey: .kind)
            }
        }
    }

    public var messageID: UUID
    public var outcome: Outcome

    public init(messageID: UUID, outcome: Outcome) {
        self.messageID = messageID
        self.outcome = outcome
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        messageID = try c.decode(UUID.self, forKey: .messageID)
        outcome = try c.value(.outcome, or: .unsupported(kind: ""))
    }
}

/// One message a phone sent to an agent, as the Mac keeps it.
public struct ChatEntry: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// The `AgentMessage` id.
    public var id: UUID
    public var text: String
    public var sentAt: Date
    /// Nil while the Mac is still delivering it.
    public var outcome: MessageResult.Outcome?
    /// How many photos went with it. The phone that sent them keeps their thumbnails; another phone shows
    /// this count.
    public var imageCount: Int

    public init(id: UUID, text: String, sentAt: Date, outcome: MessageResult.Outcome? = nil, imageCount: Int = 0) {
        self.id = id
        self.text = text
        self.sentAt = sentAt
        self.outcome = outcome
        self.imageCount = imageCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        text = try c.value(.text, or: "")
        sentAt = try c.value(.sentAt, or: wireEpoch)
        outcome = try c.decodeIfPresent(MessageResult.Outcome.self, forKey: .outcome)
        imageCount = try c.value(.imageCount, or: 0)
    }
}

/// The messages phones sent to one agent, oldest first.
public struct ChatThread: Codable, Equatable, Hashable, Sendable {
    public var sessionID: String
    public var entries: [ChatEntry]

    public init(sessionID: String, entries: [ChatEntry]) {
        self.sessionID = sessionID
        self.entries = entries
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        entries = try c.value(.entries, or: [])
    }
}

/// Mac → phone: chat threads with live agents, after a snapshot and whenever one changes. A thread
/// replaces what the phone had for that session; sessions not listed are left alone.
public struct ChatHistory: Codable, Equatable, Hashable, Sendable {
    public var threads: [ChatThread]

    public init(threads: [ChatThread]) {
        self.threads = threads
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        threads = try c.value(.threads, or: [])
    }
}
