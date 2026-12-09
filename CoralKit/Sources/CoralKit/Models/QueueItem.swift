import Foundation

/// A string coding key for tagged enums (`{"kind": "...", ...fields}`).
struct TagKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }

    static let kind = TagKey("kind")
}

/// What the phone may do with a queue item. An unknown value decodes to `macOnly`, the safe default.
public enum PhonePolicy: String, Codable, Sendable, Hashable, CaseIterable {
    /// Any answer, no Face ID needed.
    case answer
    /// Needs Face ID on the phone.
    case faceID
    /// Needs your Mac.
    case macOnly

    public init(from decoder: Decoder) throws {
        self = PhonePolicy(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .macOnly
    }
}

/// One thing an agent is waiting on the user for.
public struct QueueItem: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// A permission prompt.
    public struct Permission: Codable, Equatable, Hashable, Sendable {
        public var title: String
        public var detail: String?
        /// Label for "always allow", nil when the prompt offers no such option.
        public var alwaysLabel: String?
        public var folder: String?
        public var branch: String?
        public var reason: String?
        /// `detail` was too long to send whole and is cut, so allowing needs the Mac.
        public var cut: Bool

        public init(title: String, detail: String? = nil, alwaysLabel: String? = nil, folder: String? = nil,
                    branch: String? = nil, reason: String? = nil, cut: Bool = false) {
            self.title = title
            self.detail = detail
            self.alwaysLabel = alwaysLabel
            self.folder = folder
            self.branch = branch
            self.reason = reason
            self.cut = cut
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            title = try c.value(.title, or: "")
            detail = try c.decodeIfPresent(String.self, forKey: .detail)
            alwaysLabel = try c.decodeIfPresent(String.self, forKey: .alwaysLabel)
            folder = try c.decodeIfPresent(String.self, forKey: .folder)
            branch = try c.decodeIfPresent(String.self, forKey: .branch)
            reason = try c.decodeIfPresent(String.self, forKey: .reason)
            cut = try c.value(.cut, or: false)
        }

        private enum CodingKeys: String, CodingKey { case title, detail, alwaysLabel, folder, branch, reason, cut }

        /// `cut` only when true, so most permissions keep their old shape.
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(title, forKey: .title)
            try c.encodeIfPresent(detail, forKey: .detail)
            try c.encodeIfPresent(alwaysLabel, forKey: .alwaysLabel)
            try c.encodeIfPresent(folder, forKey: .folder)
            try c.encodeIfPresent(branch, forKey: .branch)
            try c.encodeIfPresent(reason, forKey: .reason)
            if cut { try c.encode(cut, forKey: .cut) }
        }
    }

    /// One choice of a question.
    public struct Option: Codable, Equatable, Hashable, Sendable {
        public var label: String
        public var description: String?
        /// Claude Code's `preview`: a sketch the agent drew for this choice (monospace text, often a box
        /// drawing), at most `maxPreview` characters. Nil when it drew none. Older phones ignore it.
        public var preview: String?

        /// The longest preview kept; a longer one is cut at a line end.
        public static let maxPreview = 4_000

        public init(label: String, description: String? = nil, preview: String? = nil) {
            self.label = label
            self.description = description
            self.preview = Self.clip(preview)
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            label = try c.value(.label, or: "")
            description = try c.decodeIfPresent(String.self, forKey: .description)
            preview = Self.clip(try c.decodeIfPresent(String.self, forKey: .preview))
        }

        /// Nil when empty or only whitespace; else trailing blank lines dropped, cut to `maxPreview` at a line end.
        static func clip(_ s: String?) -> String? {
            guard var s, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            while let last = s.last, last.isNewline || last == " " { s.removeLast() }
            guard s.count > maxPreview else { return s }
            let head = s.prefix(maxPreview)
            return String(head.lastIndex(of: "\n").map { head[..<$0] } ?? head)
        }
    }

    /// One question the agent asked.
    public struct Question: Codable, Equatable, Hashable, Sendable {
        /// Also the key of the answer in `Answer.Choice.answers`.
        public var text: String
        public var header: String?
        public var options: [Option]
        public var multiSelect: Bool

        public init(text: String, header: String? = nil, options: [Option] = [], multiSelect: Bool = false) {
            self.text = text
            self.header = header
            self.options = options
            self.multiSelect = multiSelect
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            text = try c.value(.text, or: "")
            header = try c.decodeIfPresent(String.self, forKey: .header)
            options = try c.value(.options, or: [])
            multiSelect = try c.value(.multiSelect, or: false)
        }
    }

    /// What the item asks. Encodes as `{"kind": ..., ...}`.
    public enum Content: Codable, Equatable, Hashable, Sendable {
        /// kind "permission", the permission's fields flattened in.
        case permission(Permission)
        /// kind "questions", key `questions`.
        case questions([Question])
        /// kind "stuck", key `alert`.
        case stuck(StuckAlert)
        /// A kind this build doesn't know.
        case unsupported(kind: String)

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: TagKey.self)
            let kind = try c.decode(String.self, forKey: .kind)
            switch kind {
            case "permission": self = .permission(try Permission(from: decoder))
            case "questions": self = .questions(try c.value(TagKey("questions"), or: []))
            case "stuck": self = .stuck(try c.decode(StuckAlert.self, forKey: TagKey("alert")))
            default: self = .unsupported(kind: kind)
            }
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: TagKey.self)
            switch self {
            case .permission(let p):
                try c.encode("permission", forKey: .kind)
                try p.encode(to: encoder)
            case .questions(let q):
                try c.encode("questions", forKey: .kind)
                try c.encode(q, forKey: TagKey("questions"))
            case .stuck(let alert):
                try c.encode("stuck", forKey: .kind)
                try c.encode(alert, forKey: TagKey("alert"))
            case .unsupported(let kind):
                try c.encode(kind, forKey: .kind)
            }
        }
    }

    public var id: UUID
    public var sessionID: String
    public var askedAt: Date
    public var toolName: String
    public var content: Content
    public var policy: PhonePolicy
    /// Questions only: what the agent wrote just before asking (its turn's last message, markdown kept), so
    /// the question reads in context. Nil when it wrote nothing worth showing. Older phones ignore it.
    public var context: String?

    public init(id: UUID = UUID(), sessionID: String, askedAt: Date, toolName: String = "", content: Content,
                policy: PhonePolicy = .macOnly, context: String? = nil) {
        self.id = id
        self.sessionID = sessionID
        self.askedAt = askedAt
        self.toolName = toolName
        self.content = content
        self.policy = policy
        self.context = context
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        askedAt = try c.value(.askedAt, or: wireEpoch)
        toolName = try c.value(.toolName, or: "")
        content = try c.value(.content, or: .unsupported(kind: ""))
        policy = try c.value(.policy, or: .macOnly)
        context = try c.decodeIfPresent(String.self, forKey: .context)
    }
}
