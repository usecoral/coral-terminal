import Foundation

/// The phone's reply to a queue item.
public struct Answer: Codable, Equatable, Hashable, Sendable {
    /// Encodes as `{"kind": ..., ...}`. An unknown kind throws: the Mac must never guess an answer.
    public enum Choice: Codable, Equatable, Hashable, Sendable {
        case allow
        case allowAlways
        case deny(message: String)
        /// Question text → chosen label(s) or free text. Key `answers`.
        case answers([String: String])

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: TagKey.self)
            let kind = try c.decode(String.self, forKey: .kind)
            switch kind {
            case "allow": self = .allow
            case "allowAlways": self = .allowAlways
            case "deny": self = .deny(message: try c.value(TagKey("message"), or: ""))
            case "answers": self = .answers(try c.value(TagKey("answers"), or: [:]))
            default:
                throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unknown choice kind \(kind)")
            }
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: TagKey.self)
            switch self {
            case .allow:
                try c.encode("allow", forKey: .kind)
            case .allowAlways:
                try c.encode("allowAlways", forKey: .kind)
            case .deny(let message):
                try c.encode("deny", forKey: .kind)
                try c.encode(message, forKey: TagKey("message"))
            case .answers(let answers):
                try c.encode("answers", forKey: .kind)
                try c.encode(answers, forKey: TagKey("answers"))
            }
        }
    }

    public var itemID: UUID
    public var choice: Choice
    /// Photos sent with a typed reply or a deny's reason, each already in the relay's blob table (see
    /// `AgentMessage.images`). At most `AgentMessage.maxImages`.
    public var images: [MessageImage]

    public init(itemID: UUID, choice: Choice, images: [MessageImage] = []) {
        self.itemID = itemID
        self.choice = choice
        self.images = images
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        itemID = try c.decode(UUID.self, forKey: .itemID)
        choice = try c.decode(Choice.self, forKey: .choice)
        images = try c.value(.images, or: [])
    }
}

/// What the Mac did with an answer.
public struct AnswerResult: Codable, Equatable, Hashable, Sendable {
    /// Encodes as `{"kind": ..., ...}`.
    public enum Outcome: Codable, Equatable, Hashable, Sendable {
        case applied
        /// "mac" or "terminal".
        case answeredElsewhere(where: String)
        case expired
        case needsMac(reason: String)
        case rejected(reason: String)
        /// A kind this build doesn't know.
        case unsupported(kind: String)

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: TagKey.self)
            let kind = try c.decode(String.self, forKey: .kind)
            switch kind {
            case "applied": self = .applied
            case "answeredElsewhere": self = .answeredElsewhere(where: try c.value(TagKey("where"), or: ""))
            case "expired": self = .expired
            case "needsMac": self = .needsMac(reason: try c.value(TagKey("reason"), or: ""))
            case "rejected": self = .rejected(reason: try c.value(TagKey("reason"), or: ""))
            default: self = .unsupported(kind: kind)
            }
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: TagKey.self)
            switch self {
            case .applied:
                try c.encode("applied", forKey: .kind)
            case .answeredElsewhere(let place):
                try c.encode("answeredElsewhere", forKey: .kind)
                try c.encode(place, forKey: TagKey("where"))
            case .expired:
                try c.encode("expired", forKey: .kind)
            case .needsMac(let reason):
                try c.encode("needsMac", forKey: .kind)
                try c.encode(reason, forKey: TagKey("reason"))
            case .rejected(let reason):
                try c.encode("rejected", forKey: .kind)
                try c.encode(reason, forKey: TagKey("reason"))
            case .unsupported(let kind):
                try c.encode(kind, forKey: .kind)
            }
        }
    }

    public var itemID: UUID
    public var outcome: Outcome

    public init(itemID: UUID, outcome: Outcome) {
        self.itemID = itemID
        self.outcome = outcome
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        itemID = try c.decode(UUID.self, forKey: .itemID)
        outcome = try c.value(.outcome, or: .unsupported(kind: ""))
    }
}

/// Mac → phone, after an `answerResult` `applied`: whether the answer reached the agent's hook (true) or the
/// hook had stopped waiting (false).
public struct AnswerDelivered: Codable, Equatable, Hashable, Sendable {
    public var itemID: UUID
    public var delivered: Bool

    public init(itemID: UUID, delivered: Bool) {
        self.itemID = itemID
        self.delivered = delivered
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        itemID = try c.decode(UUID.self, forKey: .itemID)
        delivered = try c.value(.delivered, or: false)
    }
}
