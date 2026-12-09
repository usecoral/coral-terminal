import Foundation

/// A folder the Mac lets a phone start agents in: one where Coral saw an agent work lately, or one the
/// user pinned on the Mac. The phone sends `path` back exactly as given.
public struct StartFolder: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// Absolute path on the Mac.
    public var path: String
    /// What the phone shows: "shop/web".
    public var label: String
    /// The user pinned it on the Mac (else it's recent).
    public var pinned: Bool
    /// When an agent last worked there, if Coral knows.
    public var lastUsedAt: Date?
    /// Codex already trusts it. Starting Codex in a folder it doesn't trust needs `StartAgent.trustFolder`.
    public var codexTrusted: Bool
    /// The project (git repo) the folder belongs to on the Mac; nil from a Mac that doesn't send it.
    public var project: ProjectRef?

    public var id: String { path }

    public init(path: String, label: String, pinned: Bool, lastUsedAt: Date? = nil, codexTrusted: Bool = false,
                project: ProjectRef? = nil) {
        self.path = path
        self.label = label
        self.pinned = pinned
        self.lastUsedAt = lastUsedAt
        self.codexTrusted = codexTrusted
        self.project = project
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        label = try c.value(.label, or: "")
        pinned = try c.value(.pinned, or: false)
        lastUsedAt = try c.decodeIfPresent(Date.self, forKey: .lastUsedAt)
        codexTrusted = try c.value(.codexTrusted, or: false)
        project = try c.decodeIfPresent(ProjectRef.self, forKey: .project)
    }
}

/// One model an agent can start with, from that agent's own list on the Mac (what its `/model` shows).
public struct AgentModel: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// What the Mac passes to the agent: "opus", "gpt-6-astra", "google/gemini-2.5-flash".
    public var id: String
    /// "Opus 5.5".
    public var name: String
    /// One short line from the agent: "For complex work and everyday tasks". May be empty.
    public var detail: String
    /// Listed under "More models" (older versions, or models not used lately).
    public var more: Bool

    public init(id: String, name: String, detail: String = "", more: Bool = false) {
        self.id = id
        self.name = name
        self.detail = detail
        self.more = more
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.value(.name, or: id)
        detail = try c.value(.detail, or: "")
        more = try c.value(.more, or: false)
    }
}

/// The models one agent kind offers on this Mac. No entry (or no models): that kind starts on its default only.
public struct AgentModels: Codable, Equatable, Hashable, Sendable {
    public var kind: AgentKind
    /// What Default means right now ("Opus 5.5"); nil when the Mac can't tell.
    public var defaultName: String?
    public var models: [AgentModel]

    public init(kind: AgentKind, defaultName: String? = nil, models: [AgentModel]) {
        self.kind = kind
        self.defaultName = defaultName
        self.models = models
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.value(.kind, or: .unknown)
        defaultName = try c.decodeIfPresent(String.self, forKey: .defaultName)
        models = try c.value(.models, or: [])
    }
}

/// Mac → phone, in the snapshot: where and what the phone may start.
public struct StartOptions: Codable, Equatable, Hashable, Sendable {
    /// Pinned first, then recent, newest first.
    public var folders: [StartFolder]
    /// The agents this Mac can start, in the order to offer them.
    public var kinds: [AgentKind]
    /// This Mac can do tasks on its screen for the phone ("Your Mac"). Missing: no.
    public var computerUse: Bool
    /// Why it can't, in plain words ("Coral needs Screen Recording on your Mac."); nil when it can, or when this
    /// Mac doesn't say.
    public var computerUnavailable: String?
    /// The models each kind can start with; a kind missing here starts on its default only. Missing: none.
    public var models: [AgentModels]

    public init(folders: [StartFolder], kinds: [AgentKind], computerUse: Bool = false,
                computerUnavailable: String? = nil, models: [AgentModels] = []) {
        self.folders = folders
        self.kinds = kinds
        self.computerUse = computerUse
        self.computerUnavailable = computerUnavailable
        self.models = models
    }

    /// `kind`'s models, if it offers any.
    public func models(for kind: AgentKind) -> AgentModels? {
        models.first { $0.kind == kind && !$0.models.isEmpty }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        folders = try c.value(.folders, or: [])
        kinds = try c.value(.kinds, or: [])
        computerUse = try c.value(.computerUse, or: false)
        computerUnavailable = try c.decodeIfPresent(String.self, forKey: .computerUnavailable)
        models = try c.value(.models, or: [])
    }
}

/// Phone → Mac: start a new agent in `folder` with `text` as its first message. Signed like an answer.
public struct StartAgent: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// Stays the same when the phone sends it again, so the Mac starts it once.
    public var id: UUID
    /// A `StartFolder.path` from the Mac's latest `StartOptions`.
    public var folder: String
    public var kind: AgentKind
    public var text: String
    public var sentAt: Date
    /// The user confirmed on the phone that Codex may trust `folder` (it can then read, edit and run files
    /// there). The Mac refuses to start Codex in a folder it doesn't trust without it.
    public var trustFolder: Bool
    /// Photos for the first message, each already in the relay's blob table (see `AgentMessage.images`).
    public var images: [MessageImage]
    /// An `AgentModel.id` from the Mac's latest `StartOptions` for `kind`; nil starts on the agent's default.
    /// The Mac refuses one it didn't offer.
    public var model: String?

    public init(id: UUID = UUID(), folder: String, kind: AgentKind, text: String, sentAt: Date,
                trustFolder: Bool = false, images: [MessageImage] = [], model: String? = nil) {
        self.id = id
        self.folder = folder
        self.kind = kind
        self.text = text
        self.sentAt = sentAt
        self.trustFolder = trustFolder
        self.images = images
        self.model = model
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        folder = try c.value(.folder, or: "")
        kind = try c.value(.kind, or: .unknown)
        text = try c.value(.text, or: "")
        sentAt = try c.value(.sentAt, or: wireEpoch)
        trustFolder = try c.value(.trustFolder, or: false)
        images = try c.value(.images, or: [])
        model = try c.decodeIfPresent(String.self, forKey: .model)
    }
}

/// Mac → phone: what happened to a `StartAgent`. The Mac may send more than one for the same request:
/// `opening` first, then `started` (or `unconfirmed`) once it knows.
public struct StartResult: Codable, Equatable, Hashable, Sendable {
    /// Encodes as `{"kind": ..., ...}`. `detail` and `reason` are user-facing.
    public enum Outcome: Codable, Equatable, Hashable, Sendable {
        /// Launched on the Mac; waiting to see the session start: "Opening in Terminal".
        case opening(detail: String)
        /// The new session is running; its chat is `sessionID`.
        case started(sessionID: String, detail: String)
        /// Launched, but Coral didn't see it start: "Opened in Codex. Press Send there."
        case unconfirmed(detail: String)
        /// Not started: "That folder isn't on your Mac's list."
        case rejected(reason: String)
        /// A kind this build doesn't know.
        case unsupported(kind: String)

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: TagKey.self)
            let kind = try c.decode(String.self, forKey: .kind)
            switch kind {
            case "opening": self = .opening(detail: try c.value(TagKey("detail"), or: ""))
            case "started":
                self = .started(sessionID: try c.value(TagKey("sessionID"), or: ""),
                                detail: try c.value(TagKey("detail"), or: ""))
            case "unconfirmed": self = .unconfirmed(detail: try c.value(TagKey("detail"), or: ""))
            case "rejected": self = .rejected(reason: try c.value(TagKey("reason"), or: ""))
            default: self = .unsupported(kind: kind)
            }
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: TagKey.self)
            switch self {
            case .opening(let detail):
                try c.encode("opening", forKey: .kind)
                try c.encode(detail, forKey: TagKey("detail"))
            case .started(let sessionID, let detail):
                try c.encode("started", forKey: .kind)
                try c.encode(sessionID, forKey: TagKey("sessionID"))
                try c.encode(detail, forKey: TagKey("detail"))
            case .unconfirmed(let detail):
                try c.encode("unconfirmed", forKey: .kind)
                try c.encode(detail, forKey: TagKey("detail"))
            case .rejected(let reason):
                try c.encode("rejected", forKey: .kind)
                try c.encode(reason, forKey: TagKey("reason"))
            case .unsupported(let kind):
                try c.encode(kind, forKey: .kind)
            }
        }
    }

    public var requestID: UUID
    public var outcome: Outcome

    public init(requestID: UUID, outcome: Outcome) {
        self.requestID = requestID
        self.outcome = outcome
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        requestID = try c.decode(UUID.self, forKey: .requestID)
        outcome = try c.value(.outcome, or: .unsupported(kind: ""))
    }
}
