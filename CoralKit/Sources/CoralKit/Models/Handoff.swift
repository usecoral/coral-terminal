import Foundation

/// Phone → Mac: hand this session off. The Mac asks the agent for a note and replies with a `HandoffResult`
/// (`accepted` with the hand off's id); the hand off itself then travels on the agent's `AgentSummary.handoff`.
public struct HandoffRequest: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// Stays the same when the phone sends it again, so the Mac starts one hand off.
    public var id: UUID
    /// The old session.
    public var sessionID: String

    public init(id: UUID = UUID(), sessionID: String) {
        self.id = id
        self.sessionID = sessionID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        sessionID = try c.value(.sessionID, or: "")
    }
}

/// Phone → Mac: what to do with a hand off whose note is in.
public struct HandoffAction: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// Encodes as `{"kind": ..., ...}`.
    public enum Action: Codable, Equatable, Hashable, Sendable {
        /// Start the new session with `kind`. `note`: the note as edited on the phone; nil keeps the Mac's.
        case start(kind: AgentKind, note: String?)
        case cancel
        /// A kind this build doesn't know.
        case unsupported(kind: String)

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: TagKey.self)
            let kind = try c.decode(String.self, forKey: .kind)
            switch kind {
            case "start":
                self = .start(kind: try c.value(TagKey("agent"), or: .unknown),
                              note: try c.decodeIfPresent(String.self, forKey: TagKey("note")))
            case "cancel": self = .cancel
            default: self = .unsupported(kind: kind)
            }
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: TagKey.self)
            switch self {
            case .start(let agent, let note):
                try c.encode("start", forKey: .kind)
                try c.encode(agent, forKey: TagKey("agent"))
                try c.encodeIfPresent(note, forKey: TagKey("note"))
            case .cancel:
                try c.encode("cancel", forKey: .kind)
            case .unsupported(let kind):
                try c.encode(kind, forKey: .kind)
            }
        }
    }

    /// Stays the same when the phone sends it again, so the Mac acts once.
    public var id: UUID
    /// `AgentHandoff.id`.
    public var handoffID: UUID
    public var action: Action

    public init(id: UUID = UUID(), handoffID: UUID, action: Action) {
        self.id = id
        self.handoffID = handoffID
        self.action = action
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        handoffID = try c.decode(UUID.self, forKey: .handoffID)
        action = try c.value(.action, or: .unsupported(kind: ""))
    }

    /// The most a note edited on the phone may hold; the Mac refuses longer.
    public static let noteMaxLength = 20_000
}

/// Mac → phone: what happened to a `HandoffRequest` or `HandoffAction` (`id` is theirs).
public struct HandoffResult: Codable, Equatable, Hashable, Sendable {
    /// Encodes as `{"kind": ..., ...}`. `reason` is user-facing.
    public enum Outcome: Codable, Equatable, Hashable, Sendable {
        /// The request runs (its hand off is `handoffID`), or the cancel went through.
        case accepted(handoffID: UUID)
        /// The new session opened on the Mac in `app` ("iTerm").
        case started(app: String)
        case rejected(reason: String)
        /// A kind this build doesn't know.
        case unsupported(kind: String)

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: TagKey.self)
            let kind = try c.decode(String.self, forKey: .kind)
            switch kind {
            case "accepted":
                guard let id = try c.decodeIfPresent(UUID.self, forKey: TagKey("handoffID")) else {
                    self = .unsupported(kind: kind)
                    return
                }
                self = .accepted(handoffID: id)
            case "started": self = .started(app: try c.value(TagKey("app"), or: ""))
            case "rejected": self = .rejected(reason: try c.value(TagKey("reason"), or: ""))
            default: self = .unsupported(kind: kind)
            }
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: TagKey.self)
            switch self {
            case .accepted(let id):
                try c.encode("accepted", forKey: .kind)
                try c.encode(id, forKey: TagKey("handoffID"))
            case .started(let app):
                try c.encode("started", forKey: .kind)
                try c.encode(app, forKey: TagKey("app"))
            case .rejected(let reason):
                try c.encode("rejected", forKey: .kind)
                try c.encode(reason, forKey: TagKey("reason"))
            case .unsupported(let kind):
                try c.encode(kind, forKey: .kind)
            }
        }
    }

    public var id: UUID
    public var outcome: Outcome

    public init(id: UUID, outcome: Outcome) {
        self.id = id
        self.outcome = outcome
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        outcome = try c.value(.outcome, or: .unsupported(kind: ""))
    }
}

/// Mac → phone, on `AgentSummary.handoff`: the session's hand off in progress.
public struct AgentHandoff: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum Stage: String, Codable, Sendable, Hashable, CaseIterable {
        /// The request went out.
        case asking
        /// The agent is writing the note.
        case writing
        /// The note is in.
        case ready
        /// The new session is opening.
        case starting
        /// The start failed (`failure`); it can be tried again.
        case failed
        /// A raw value this build doesn't know.
        case unknown

        public init(from decoder: Decoder) throws {
            self = Stage(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    public var id: UUID
    public var stage: Stage
    /// Markdown, cut to `noteLimit` characters. Nil until it's in.
    public var note: String?
    /// The agent wrote none: Coral's note from its task and last message.
    public var noteIsFallback: Bool
    /// What the new session may run, in the order to offer them.
    public var kinds: [AgentKind]
    /// Why the start failed, in plain words.
    public var failure: String?

    public init(id: UUID, stage: Stage, note: String? = nil, noteIsFallback: Bool = false, kinds: [AgentKind] = [],
                failure: String? = nil) {
        self.id = id
        self.stage = stage
        self.note = note
        self.noteIsFallback = noteIsFallback
        self.kinds = kinds
        self.failure = failure
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        stage = try c.value(.stage, or: .unknown)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        noteIsFallback = try c.value(.noteIsFallback, or: false)
        kinds = try c.value(.kinds, or: [])
        failure = try c.decodeIfPresent(String.self, forKey: .failure)
    }

    /// Notes on the wire are cut to this many characters (plus "…").
    public static let noteLimit = 4_000

    /// `note` cut to `noteLimit` characters with "…"; whole when it fits.
    public static func wireNote(_ note: String) -> String {
        note.count > noteLimit ? String(note.prefix(noteLimit)) + "…" : note
    }
}

/// Mac → phone, on `AgentSummary.handedOffFrom`: this session started from another one's hand off note.
public struct HandedOffFrom: Codable, Equatable, Hashable, Sendable {
    public var oldSessionID: String
    /// Markdown, cut like `AgentHandoff.note`.
    public var note: String
    /// When the hand off started this session.
    public var at: Date

    public init(oldSessionID: String, note: String, at: Date) {
        self.oldSessionID = oldSessionID
        self.note = note
        self.at = at
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        oldSessionID = try c.value(.oldSessionID, or: "")
        note = try c.value(.note, or: "")
        at = try c.value(.at, or: wireEpoch)
    }
}

/// A hand off note's sections, for the phone: `## Done` and its text, and so on.
public enum HandoffNote {
    public struct Section: Equatable, Hashable, Sendable {
        /// "Done"; empty for text before the first heading.
        public var title: String
        public var text: String

        public init(title: String, text: String) {
            self.title = title
            self.text = text
        }
    }

    /// Splits on Markdown headings (`#` to `###`); empty sections are left out.
    public static func sections(_ note: String) -> [Section] {
        var out: [Section] = []
        var title = ""
        var lines: [String] = []
        func flush() {
            let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { out.append(Section(title: title, text: text)) }
            lines = []
        }
        for line in note.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let heading = heading(trimmed) {
                flush()
                title = heading
            } else {
                lines.append(line)
            }
        }
        flush()
        return out
    }

    /// Lines with text: "4 lines".
    public static func lineCount(_ note: String) -> Int {
        note.components(separatedBy: "\n").filter {
            let t = $0.trimmingCharacters(in: .whitespaces)
            return !t.isEmpty && heading(t) == nil
        }.count
    }

    private static func heading(_ line: String) -> String? {
        guard line.hasPrefix("#") else { return nil }
        let hashes = line.prefix { $0 == "#" }.count
        guard hashes <= 3 else { return nil }
        let rest = line.dropFirst(hashes)
        guard rest.first == " " else { return nil }
        let text = rest.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }
}
