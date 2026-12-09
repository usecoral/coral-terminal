import Foundation

/// A free-text question the user asks Coral from the phone.
public struct Ask: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var text: String
    public var askedAt: Date
    /// The agent the question is about (swipe to ask); nil for a general question.
    public var sessionID: String?

    public init(id: UUID = UUID(), text: String, askedAt: Date, sessionID: String? = nil) {
        self.id = id
        self.text = text
        self.askedAt = askedAt
        self.sessionID = sessionID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        text = try c.value(.text, or: "")
        askedAt = try c.value(.askedAt, or: wireEpoch)
        sessionID = try c.decodeIfPresent(String.self, forKey: .sessionID)
    }
}

/// Where an answer came from.
public struct AskSource: Codable, Equatable, Hashable, Sendable {
    /// Like "From the Brief".
    public var label: String
    public var sessionID: String?
    public var updatedAt: Date?

    public init(label: String, sessionID: String? = nil, updatedAt: Date? = nil) {
        self.label = label
        self.sessionID = sessionID
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = try c.value(.label, or: "")
        sessionID = try c.decodeIfPresent(String.self, forKey: .sessionID)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
    }
}

/// A button under an answer. Encodes as `{"kind": ..., ...}`.
public enum AskLink: Codable, Equatable, Hashable, Sendable {
    case answerItem(itemID: UUID)
    case openBrief(sessionID: String)
    /// A kind this build doesn't know.
    case unsupported(kind: String)

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: TagKey.self)
        let kind = try c.decode(String.self, forKey: .kind)
        switch kind {
        case "answerItem": self = .answerItem(itemID: try c.decode(UUID.self, forKey: TagKey("itemID")))
        case "openBrief": self = .openBrief(sessionID: try c.decode(String.self, forKey: TagKey("sessionID")))
        default: self = .unsupported(kind: kind)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: TagKey.self)
        switch self {
        case .answerItem(let itemID):
            try c.encode("answerItem", forKey: .kind)
            try c.encode(itemID, forKey: TagKey("itemID"))
        case .openBrief(let sessionID):
            try c.encode("openBrief", forKey: .kind)
            try c.encode(sessionID, forKey: TagKey("sessionID"))
        case .unsupported(let kind):
            try c.encode(kind, forKey: .kind)
        }
    }
}

/// One row under an answer: something the answer is about.
public struct AskItem: Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// A live agent; tapping opens it.
        case agent
        /// A request waiting for the user; tapping opens it to answer.
        case waiting
        /// A closed session (not on the phone).
        case past
        /// A kind this build doesn't know.
        case unknown

        public init(from decoder: Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    public var kind: Kind
    public var sessionID: String?
    /// For `.waiting`.
    public var itemID: UUID?
    /// The agent's or session's title.
    public var title: String
    /// One short line about it.
    public var note: String
    /// `.past`: when the session was last active.
    public var at: Date?

    public init(kind: Kind, sessionID: String? = nil, itemID: UUID? = nil, title: String, note: String = "",
                at: Date? = nil) {
        self.kind = kind
        self.sessionID = sessionID
        self.itemID = itemID
        self.title = title
        self.note = note
        self.at = at
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.value(.kind, or: .unknown)
        sessionID = try c.decodeIfPresent(String.self, forKey: .sessionID)
        itemID = try c.decodeIfPresent(UUID.self, forKey: .itemID)
        title = try c.value(.title, or: "")
        note = try c.value(.note, or: "")
        at = try c.decodeIfPresent(Date.self, forKey: .at)
    }
}

/// The Mac's reply to an `Ask`.
public struct AskAnswer: Codable, Equatable, Hashable, Sendable {
    public var askID: UUID
    /// A short answer; `items` carry the details.
    public var text: String
    public var source: AskSource?
    public var links: [AskLink]
    public var items: [AskItem]
    /// Questions the user may want to ask next.
    public var followUps: [String]

    public init(askID: UUID, text: String, source: AskSource? = nil, links: [AskLink] = [], items: [AskItem] = [],
                followUps: [String] = []) {
        self.askID = askID
        self.text = text
        self.source = source
        self.links = links
        self.items = items
        self.followUps = followUps
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        askID = try c.decode(UUID.self, forKey: .askID)
        text = try c.value(.text, or: "")
        source = try c.decodeIfPresent(AskSource.self, forKey: .source)
        links = try c.value(.links, or: [])
        items = try c.value(.items, or: [])
        followUps = try c.value(.followUps, or: [])
    }
}
