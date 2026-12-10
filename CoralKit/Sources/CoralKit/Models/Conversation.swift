import Foundation

/// Phone → Mac: one page of an agent's whole conversation (prompts from the Mac and the phone, every reply, the
/// steps between), read from the transcript the Mac already reads for every agent.
public struct ConversationRequest: Codable, Equatable, Sendable {
    public var requestID: UUID
    public var sessionID: String
    /// Only entries before this one (an `ConversationEntry.id` from an earlier page); nil for the newest page.
    public var before: String?
    /// At most this many entries.
    public var limit: Int

    public static let defaultLimit = 40

    public init(requestID: UUID = UUID(), sessionID: String, before: String? = nil, limit: Int = defaultLimit) {
        self.requestID = requestID
        self.sessionID = sessionID
        self.before = before
        self.limit = limit
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        requestID = try c.decode(UUID.self, forKey: .requestID)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        before = try c.decodeIfPresent(String.self, forKey: .before)
        limit = try c.value(.limit, or: Self.defaultLimit)
    }
}

/// Mac → phone: the answer to a `ConversationRequest`.
public struct ConversationPage: Codable, Equatable, Sendable {
    public var requestID: UUID
    public var sessionID: String
    /// Oldest first.
    public var entries: [ConversationEntry]
    /// Older entries exist: ask again with `before: entries.first?.id`.
    public var hasOlder: Bool
    /// While the agent works, what it's doing now, like "Reading AgentDetector.swift". Nil otherwise.
    public var now: String?
    /// The Mac couldn't read this session's transcript (gone, or an agent it can't read).
    public var unavailable: Bool
    /// Subagents the newest turn started, oldest first: running ones and those that finished. Newest page only.
    public var subagents: [SubagentStatus]

    public init(requestID: UUID, sessionID: String, entries: [ConversationEntry] = [], hasOlder: Bool = false,
                now: String? = nil, unavailable: Bool = false, subagents: [SubagentStatus] = []) {
        self.requestID = requestID
        self.sessionID = sessionID
        self.entries = entries
        self.hasOlder = hasOlder
        self.now = now
        self.unavailable = unavailable
        self.subagents = subagents
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        requestID = try c.decode(UUID.self, forKey: .requestID)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        entries = try c.value(.entries, or: [])
        hasOlder = try c.value(.hasOlder, or: false)
        now = try c.decodeIfPresent(String.self, forKey: .now)
        unavailable = try c.value(.unavailable, or: false)
        subagents = try c.value(.subagents, or: [])
    }
}

/// A subagent the agent started (Claude Code's Task/Agent tool), as the phone lists it under the live stream.
public struct SubagentStatus: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// The subagent's id ("ab8dc0c012975317f").
    public var id: String
    /// Like "general-purpose" or "Explore".
    public var type: String
    /// What it was asked to do, in a few words ("Reading the payment flow").
    public var description: String
    public var startedAt: Date?
    /// Nil while it runs.
    public var finishedAt: Date?
    /// While running: its newest step, like "Reading QueueModel.swift". Nil when unknown or finished.
    public var now: String?
    /// Tool steps it has run so far.
    public var steps: Int

    public init(id: String, type: String, description: String, startedAt: Date? = nil, finishedAt: Date? = nil,
                now: String? = nil, steps: Int = 0) {
        self.id = id
        self.type = type
        self.description = description
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.now = now
        self.steps = steps
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        type = try c.value(.type, or: "")
        description = try c.value(.description, or: "")
        startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt)
        finishedAt = try c.decodeIfPresent(Date.self, forKey: .finishedAt)
        now = try c.decodeIfPresent(String.self, forKey: .now)
        steps = try c.value(.steps, or: 0)
    }
}

/// An image the user pasted into a prompt, as the agent's session file holds it: where its bytes are, never the
/// bytes themselves (`ConversationReader.imageData` reads them when asked). Read on this Mac and never encoded.
public struct ConversationImage: Equatable, Hashable, Sendable {
    /// The session file that holds the image.
    public var file: String
    /// Where the line that holds it starts in `file`, and how long the line is, in bytes.
    public var offset: UInt64
    public var length: Int
    /// Its place among that line's images, from 0.
    public var index: Int
    /// The agent's own number for it, as in "[Image #7]". Nil when the file doesn't say.
    public var number: Int?
    /// "image/png". Nil when the file doesn't say.
    public var mediaType: String?
    /// The file the agent took it from, when the session file names it (Codex). Often a temp file that is gone.
    public var path: String?

    public init(file: String, offset: UInt64, length: Int, index: Int, number: Int? = nil, mediaType: String? = nil,
                path: String? = nil) {
        self.file = file
        self.offset = offset
        self.length = length
        self.index = index
        self.number = number
        self.mediaType = mediaType
        self.path = path
    }

    /// "[Image #7]": how the agent shows the image in the prompt's text. Nil without a number.
    public var placeholder: String? { number.map { "[Image #\($0)]" } }
}

/// One thing in a conversation, in the order it happened.
public struct ConversationEntry: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, Hashable {
        /// The user's prompt (`text`), from `origin`.
        case prompt
        /// The agent's reply, markdown (`text`), whole up to 20 000 characters.
        case reply
        /// The tools run between two texts: `text` sums them up ("Explored 8 files · ran 1 command"), `steps`
        /// lists them.
        case steps
        /// A turn finished: `duration`, `filesChanged`, `costUSD`.
        case turnEnd
        /// A turn stopped on an error: `text` says why, in one line.
        case failure
        /// A kind this build doesn't know. Skipped.
        case unknown

        public init(from decoder: Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    /// Where a prompt was typed.
    public enum Origin: String, Codable, Sendable, Hashable {
        /// In the agent itself, on the Mac.
        case mac
        /// Sent from the phone through Coral.
        case phone
        /// A note Coral passed on (from the island, Peek or a voice note).
        case coral
        case unknown

        public init(from decoder: Decoder) throws {
            self = Origin(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    /// One tool call, as one line: a file read or edited, a command, a search.
    public struct Step: Codable, Equatable, Hashable, Sendable {
        public enum Kind: String, Codable, Sendable, Hashable {
            case read, edit, command, search, web, agent, other

            public init(from decoder: Decoder) throws {
                self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
            }
        }

        public var kind: Kind
        /// A file name, a command or a query, at most 200 characters. Never the tool's output.
        public var text: String
        /// Edits only: lines the edit added and removed, when the transcript says. Nil when unknown.
        public var added: Int?
        public var removed: Int?
        /// Edits of one file only: the file's full path as the transcript names it, so the Mac can open it. Read on
        /// this Mac and never encoded: it stays off the wire to the phone and out of anything saved.
        public var path: String?

        private enum CodingKeys: String, CodingKey { case kind, text, added, removed }

        public init(kind: Kind, text: String, added: Int? = nil, removed: Int? = nil, path: String? = nil) {
            self.kind = kind
            self.text = text
            self.added = added
            self.removed = removed
            self.path = path
        }
    }

    /// Stable within the session, so pages and refreshes line up.
    public var id: String
    public var kind: Kind
    public var at: Date?
    public var text: String
    /// Prompts only.
    public var origin: Origin?
    /// Steps only.
    public var steps: [Step]
    /// Turn ends only. Seconds.
    public var duration: TimeInterval?
    public var filesChanged: Int?
    public var costUSD: Double?
    /// Turn ends only. Fresh tokens the turn used; nil when unknown.
    public var tokens: Int?
    /// Turn ends only. How the turn was paid for; nil from an older Mac.
    public var billing: Billing?
    /// Prompts only: the images pasted into it, in the order the session file holds them. Read on this Mac and
    /// never encoded: they stay off the wire to the phone and out of anything saved.
    public var images: [ConversationImage] = []

    private enum CodingKeys: String, CodingKey {
        case id, kind, at, text, origin, steps, duration, filesChanged, costUSD, tokens, billing
    }

    public init(id: String, kind: Kind, at: Date? = nil, text: String = "", origin: Origin? = nil, steps: [Step] = [],
                duration: TimeInterval? = nil, filesChanged: Int? = nil, costUSD: Double? = nil, tokens: Int? = nil,
                billing: Billing? = nil, images: [ConversationImage] = []) {
        self.id = id
        self.kind = kind
        self.at = at
        self.text = text
        self.origin = origin
        self.steps = steps
        self.duration = duration
        self.filesChanged = filesChanged
        self.costUSD = costUSD
        self.tokens = tokens
        self.billing = billing
        self.images = images
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.value(.kind, or: .unknown)
        at = try c.decodeIfPresent(Date.self, forKey: .at)
        text = try c.value(.text, or: "")
        origin = try? c.decodeIfPresent(Origin.self, forKey: .origin)
        steps = try c.value(.steps, or: [])
        duration = try c.decodeIfPresent(TimeInterval.self, forKey: .duration)
        filesChanged = try c.decodeIfPresent(Int.self, forKey: .filesChanged)
        costUSD = try c.decodeIfPresent(Double.self, forKey: .costUSD)
        tokens = try c.decodeIfPresent(Int.self, forKey: .tokens)
        billing = try c.decodeIfPresent(Billing.self, forKey: .billing)
    }
}
