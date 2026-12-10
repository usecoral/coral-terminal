import Foundation

/// Phone → Mac: a message in the "Your Mac" chat. Signed like an answer. The first message with a new `chatID`
/// starts a chat (ending the one before it); later ones start the next turn, or join the turn that's running.
public struct ComputerMessage: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// Stays the same on a resend, so the Mac takes it once.
    public var id: UUID
    public var chatID: UUID
    public var text: String
    public var sentAt: Date

    public init(id: UUID = UUID(), chatID: UUID, text: String, sentAt: Date) {
        self.id = id
        self.chatID = chatID
        self.text = text
        self.sentAt = sentAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        chatID = try c.decode(UUID.self, forKey: .chatID)
        text = try c.value(.text, or: "")
        sentAt = try c.value(.sentAt, or: wireEpoch)
    }
}

/// Phone → Mac: steer a chat. Signed.
public struct ComputerControl: Codable, Equatable, Hashable, Sendable {
    public enum Action: String, Codable, Sendable, Hashable, CaseIterable {
        /// Ends the turn that's running or paused; the chat stays open.
        case stop
        /// Picks a paused turn up again, once the user's hands are off the Mac.
        case resume
        /// Ends the chat: the turn, the model process and the chat's app approvals.
        case end
        /// Answers the approval whose id is `approvalID`.
        case approve, deny
        /// One fresh screenshot of the Mac, as a `screen` entry.
        case showScreen
        /// A raw value this build doesn't know.
        case unknown

        public init(from decoder: Decoder) throws {
            self = Action(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    public var chatID: UUID
    public var action: Action
    /// The `ComputerApproval.id` this answers; nil for the other actions.
    public var approvalID: UUID?
    /// The approval's `nonce`, echoed back with Allow; the Mac takes an unlock's Allow only with it.
    public var nonce: String?

    public init(chatID: UUID, action: Action, approvalID: UUID? = nil, nonce: String? = nil) {
        self.chatID = chatID
        self.action = action
        self.approvalID = approvalID
        self.nonce = nonce
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        chatID = try c.decode(UUID.self, forKey: .chatID)
        action = try c.value(.action, or: .unknown)
        approvalID = try c.decodeIfPresent(UUID.self, forKey: .approvalID)
        nonce = try c.decodeIfPresent(String.self, forKey: .nonce)
    }
}

/// What a turn waits for the user to allow: using an app the chat hasn't used yet, or (`unlock`) unlocking the
/// locked Mac for a message.
public struct ComputerApproval: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, Hashable, CaseIterable {
        /// Using the app `appName`.
        case app
        /// "Work while locked": unlocking the Mac for the message in `reason`. Allow needs Face ID.
        case unlock
        /// A raw value this build doesn't know.
        case unknown

        public init(from decoder: Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    public var id: UUID
    public var kind: Kind
    /// "Simulator".
    public var appName: String
    public var bundleID: String
    /// What allowing it lets Coral do there, short; for `unlock`, the message.
    public var reason: String
    /// Fresh random from the Mac for each `unlock`, to echo back in `ComputerControl.nonce`.
    public var nonce: String?

    public init(id: UUID = UUID(), kind: Kind = .app, appName: String, bundleID: String, reason: String,
                nonce: String? = nil) {
        self.id = id
        self.kind = kind
        self.appName = appName
        self.bundleID = bundleID
        self.reason = reason
        self.nonce = nonce
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        kind = try c.value(.kind, or: .app)
        appName = try c.value(.appName, or: "")
        bundleID = try c.value(.bundleID, or: "")
        reason = try c.value(.reason, or: "")
        nonce = try c.decodeIfPresent(String.self, forKey: .nonce)
    }
}

/// Mac → phone: what changed in a chat. The phone keeps the chat's entries by id: an entry here replaces the one
/// with its id, keeping that one's screenshot when this one has none. State, allowed apps and end reason replace
/// the previous ones.
public struct ComputerChatUpdate: Codable, Equatable, Hashable, Sendable {
    public enum State: String, Codable, Sendable, Hashable, CaseIterable {
        /// Open, between turns: waiting for the next message.
        case idle
        /// A turn is acting on the Mac.
        case working
        /// A turn waits for an approval.
        case waiting
        /// A turn is paused because someone used the Mac.
        case paused
        /// Over: ended by the user, after 30 minutes idle, or because Coral restarted or failed. Final.
        case ended
        /// A raw value this build doesn't know.
        case unknown

        public init(from decoder: Decoder) throws {
            self = State(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    public var chatID: UUID
    public var state: State
    /// Changed or new entries, oldest first.
    public var entries: [ComputerEntry]
    /// Apps the user allowed for this chat, by name.
    public var allowedApps: [String]
    /// Why it ended; set with `ended`.
    public var endReason: String?
    public var updatedAt: Date

    public var isEnded: Bool { state == .ended }

    public init(chatID: UUID, state: State, entries: [ComputerEntry] = [], allowedApps: [String] = [],
                endReason: String? = nil, updatedAt: Date) {
        self.chatID = chatID
        self.state = state
        self.entries = entries
        self.allowedApps = allowedApps
        self.endReason = endReason
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        chatID = try c.decode(UUID.self, forKey: .chatID)
        state = try c.value(.state, or: .unknown)
        entries = try c.value(.entries, or: [])
        allowedApps = try c.value(.allowedApps, or: [])
        endReason = try c.decodeIfPresent(String.self, forKey: .endReason)
        updatedAt = try c.value(.updatedAt, or: wireEpoch)
    }
}

/// One item in a chat's thread.
public struct ComputerEntry: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, Hashable, CaseIterable {
        /// The user's message, as the Mac took it; its id is the `ComputerMessage` id.
        case user
        /// Something Claude said: a short reply, or its answer at the end of a turn.
        case reply
        /// A turn's progress card: the live step line in `text`, the details in `turn`.
        case turn
        /// A request to use an app, with `approval`, `screenshot` and, once answered, `answer`.
        case approval
        /// A screenshot the user asked for ("Show screen").
        case screen
        /// A line from Coral itself: "Calculator allowed for this chat", why something was refused.
        case notice
        /// A raw value this build doesn't know: not shown.
        case unknown

        public init(from decoder: Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    public enum Answer: String, Codable, Sendable, Hashable, CaseIterable {
        case allowed, denied
        /// Nobody answered in time, or the turn ended first.
        case expired
        case unknown

        public init(from decoder: Decoder) throws {
            self = Answer(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    public var id: UUID
    public var kind: Kind
    public var at: Date
    /// The message, reply or notice; for a turn, its latest step in plain words ("Typing /2 in Calculator").
    public var text: String
    /// Set for `turn`.
    public var turn: ComputerTurnInfo?
    /// Set for `approval`.
    public var approval: ComputerApproval?
    public var answer: Answer?
    /// HEIC, or JPEG from a Mac that can't encode HEIC: with an approval, at the end of a turn, after a failure, and for `screen`.
    public var screenshot: Data?

    public init(id: UUID = UUID(), kind: Kind, at: Date, text: String = "", turn: ComputerTurnInfo? = nil,
                approval: ComputerApproval? = nil, answer: Answer? = nil, screenshot: Data? = nil) {
        self.id = id
        self.kind = kind
        self.at = at
        self.text = text
        self.turn = turn
        self.approval = approval
        self.answer = answer
        self.screenshot = screenshot
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        kind = try c.value(.kind, or: .unknown)
        at = try c.value(.at, or: wireEpoch)
        text = try c.value(.text, or: "")
        turn = try c.decodeIfPresent(ComputerTurnInfo.self, forKey: .turn)
        approval = try c.decodeIfPresent(ComputerApproval.self, forKey: .approval)
        answer = try c.decodeIfPresent(Answer.self, forKey: .answer)
        screenshot = try c.decodeIfPresent(Data.self, forKey: .screenshot)
    }

    /// This entry as an update to `older` (same id): what this one leaves out, the older one keeps.
    public func merged(over older: ComputerEntry?) -> ComputerEntry {
        guard let older, older.id == id else { return self }
        var merged = self
        if merged.screenshot == nil { merged.screenshot = older.screenshot }
        return merged
    }
}

/// A turn's progress, for its card.
public struct ComputerTurnInfo: Codable, Equatable, Hashable, Sendable {
    public enum State: String, Codable, Sendable, Hashable, CaseIterable {
        case working, waiting, paused
        /// Claude finished and answered.
        case done
        /// The user stopped it, or a rule did (`summary` says which).
        case stopped
        /// Something broke (`summary` says what).
        case failed
        case unknown

        public init(from decoder: Decoder) throws {
            self = State(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }

        public var isFinished: Bool { self == .done || self == .stopped || self == .failed }
    }

    public var state: State
    /// Actions taken in this turn.
    public var step: Int
    /// The steps before the live one, newest last, at most `ComputerTurnInfo.doneLimit`.
    public var done: [String]
    public var startedAt: Date
    public var endedAt: Date?
    /// Why it stopped or failed, or why it's paused.
    public var summary: String?

    public static let doneLimit = 3

    public init(state: State, step: Int = 0, done: [String] = [], startedAt: Date, endedAt: Date? = nil,
                summary: String? = nil) {
        self.state = state
        self.step = step
        self.done = done
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.summary = summary
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        state = try c.value(.state, or: .unknown)
        step = try c.value(.step, or: 0)
        done = try c.value(.done, or: [])
        startedAt = try c.value(.startedAt, or: wireEpoch)
        endedAt = try c.decodeIfPresent(Date.self, forKey: .endedAt)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
    }
}

/// Mac → phone, only inside an Apple push: a chat needs the user ("Your Mac needs you: allow Calculator?") or a
/// turn finished. Carries no entries or screenshots; the app fetches the chat when opened.
public struct ComputerNotice: Codable, Equatable, Hashable, Sendable {
    public var chatID: UUID
    /// "Your Mac".
    public var title: String
    /// What to show, short.
    public var body: String
    /// True for "needs you" (a turn waits or is paused), false for "turn done".
    public var needsYou: Bool

    public init(chatID: UUID, title: String, body: String, needsYou: Bool) {
        self.chatID = chatID
        self.title = title
        self.body = body
        self.needsYou = needsYou
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        chatID = try c.decode(UUID.self, forKey: .chatID)
        title = try c.value(.title, or: "Your Mac")
        body = try c.value(.body, or: "")
        needsYou = try c.value(.needsYou, or: false)
    }
}
