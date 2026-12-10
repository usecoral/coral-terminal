import Foundation

/// Every message either side sends. The case name is the wire `type`.
public enum Message: Sendable, Equatable {
    case snapshot(Snapshot)
    case itemAdded(QueueItem)
    case itemResolved(ItemResolved)
    case briefUpdated(BriefUpdate)
    case answer(Answer)
    case answerResult(AnswerResult)
    /// Mac → phone, after `answerResult` `applied`: whether the answer reached the agent's hook.
    case answerDelivered(AnswerDelivered)
    /// Mac → phone, on Coral Free: the Mac keeps that action until the user sends or drops it there.
    case heldAction(HeldAction)
    case ask(Ask)
    case askAnswer(AskAnswer)
    /// Phone → Mac: tell an agent something.
    case message(AgentMessage)
    case messageResult(MessageResult)
    /// Phone → Mac: take back a message still waiting on the Mac.
    case messageUndo(MessageUndo)
    /// Phone → Mac, only in the relay's blob table: one photo of an `AgentMessage`.
    case image(PhoneImage)
    /// Mac → phone: one agent changed. Sent right away for agents the phone messaged lately; the rest
    /// wait for the next snapshot.
    case agentUpdated(AgentSummary)
    /// Mac → phone: the agents' chat threads, kept on the Mac.
    case chats(ChatHistory)
    /// Phone → Mac: start a new agent in one of the Mac's folders.
    case startAgent(StartAgent)
    case startResult(StartResult)
    /// Phone → Mac: hand a session off to a new one.
    case handoffRequest(HandoffRequest)
    /// Phone → Mac: start or cancel that hand off.
    case handoffAction(HandoffAction)
    /// Phone → Mac: Watch, Not now, Stop watching or Send it back for an agent's watched prompt (M7 §1).
    case watchAnswer(WatchAnswer)
    /// Mac → phone: what happened to a `handoffRequest` or `handoffAction`.
    case handoffResult(HandoffResult)
    /// Phone → Mac: do something on the Mac's screen.
    case computerMessage(ComputerMessage)
    /// Phone → Mac: stop that task, or answer its approval request.
    case computerControl(ComputerControl)
    /// Mac → phone: that task's progress.
    case computerChat(ComputerChatUpdate)
    case pairingRequest(PairingRequest)
    case pairingConfirm(PairingConfirm)
    case revoke(Revoke)
    /// Only inside an Apple push, never on the relay's message table.
    case notice(PushNotice)
    /// Mac → phone, only inside an Apple push: a "Your Mac" chat needs the user, or a turn finished.
    case computerNotice(ComputerNotice)
    /// Mac → phone: what happened while the phone was away.
    case awayReport(AwayReport)
    /// Mac → phone, only inside an Apple push: the morning report is ready.
    case reportNotice(ReportNotice)
    /// Mac → phone, only inside an Apple push: an agent finished while the user was away.
    case doneNotice(DoneNotice)
    /// Phone → Mac: when to send the morning push.
    case reportSettings(ReportSettings)
    /// Phone → Mac: a page of an agent's whole conversation.
    case conversationRequest(ConversationRequest)
    /// Mac → phone: that page.
    case conversation(ConversationPage)
    /// Mac → phone: the answer to a `DiffRequest` (sent as an unsigned read): a session's changed files, or a page
    /// of one file.
    case diff(DiffReply)
    /// Mac → phone: the Mac stopped relaying for now; the phone shows it as paused until the next snapshot.
    case paused(RelayPaused)
    /// Mac → phone: a server with relay mode on, to confirm with Face ID.
    case addServer(AddServer)
    /// Phone → Mac: the answer to `addServer`.
    case addServerResult(AddServerResult)
    /// Mac → phone: forget that server. Phone → Mac: the user removed it.
    case removeServer(RemoveServer)
    /// A type this build doesn't know. Callers ignore it.
    case unknown(type: String)

    public var type: String {
        switch self {
        case .snapshot: "snapshot"
        case .itemAdded: "itemAdded"
        case .itemResolved: "itemResolved"
        case .briefUpdated: "briefUpdated"
        case .answer: "answer"
        case .answerResult: "answerResult"
        case .answerDelivered: "answerDelivered"
        case .heldAction: "heldAction"
        case .ask: "ask"
        case .askAnswer: "askAnswer"
        case .message: "message"
        case .messageResult: "messageResult"
        case .image: "image"
        case .messageUndo: "messageUndo"
        case .agentUpdated: "agentUpdated"
        case .chats: "chats"
        case .startAgent: "startAgent"
        case .startResult: "startResult"
        case .handoffRequest: "handoff"
        case .handoffAction: "handoffAction"
        case .watchAnswer: "watchAnswer"
        case .handoffResult: "handoffResult"
        case .computerMessage: "computerMessage"
        case .computerControl: "computerControl"
        case .computerChat: "computerChat"
        case .pairingRequest: "pairingRequest"
        case .pairingConfirm: "pairingConfirm"
        case .revoke: "revoke"
        case .notice: "notice"
        case .computerNotice: "computerNotice"
        case .awayReport: "awayReport"
        case .reportNotice: "reportNotice"
        case .doneNotice: "doneNotice"
        case .reportSettings: "reportSettings"
        case .conversationRequest: "conversationRequest"
        case .conversation: "conversation"
        case .diff: "diff"
        case .paused: "paused"
        case .addServer: "addServer"
        case .addServerResult: "addServerResult"
        case .removeServer: "removeServer"
        case .unknown(let type): type
        }
    }
}

/// The signed unit: one message plus who sent it, when, and a nonce for replay protection.
/// JSON keys: `v, type, id, deviceID, sentAt, nonce, payload`.
public struct Envelope: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public var v: Int
    public var id: UUID
    /// The sender's `DeviceID`.
    public var deviceID: String
    public var sentAt: Date
    /// 16 random bytes.
    public var nonce: Data
    public var message: Message

    /// Fills v = currentVersion, a new id and 16 random nonce bytes.
    public init(deviceID: String, sentAt: Date = Date(), message: Message) {
        var rng = SystemRandomNumberGenerator()
        self.init(v: Self.currentVersion, id: UUID(), deviceID: deviceID, sentAt: sentAt,
                  nonce: Data((0..<16).map { _ in UInt8.random(in: .min ... .max, using: &rng) }), message: message)
    }

    public init(v: Int, id: UUID, deviceID: String, sentAt: Date, nonce: Data, message: Message) {
        self.v = v
        self.id = id
        self.deviceID = deviceID
        self.sentAt = sentAt
        self.nonce = nonce
        self.message = message
    }

    enum CodingKeys: String, CodingKey {
        case v, type, id, deviceID, sentAt, nonce, payload
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = try c.decode(Int.self, forKey: .v)
        id = try c.decode(UUID.self, forKey: .id)
        deviceID = try c.decode(String.self, forKey: .deviceID)
        sentAt = try c.decode(Date.self, forKey: .sentAt)
        nonce = try c.decode(Data.self, forKey: .nonce)
        let type = try c.decode(String.self, forKey: .type)
        func payload<T: Decodable>(_: T.Type) throws -> T { try c.decode(T.self, forKey: .payload) }
        switch type {
        case "snapshot": message = .snapshot(try payload(Snapshot.self))
        case "itemAdded": message = .itemAdded(try payload(QueueItem.self))
        case "itemResolved": message = .itemResolved(try payload(ItemResolved.self))
        case "briefUpdated": message = .briefUpdated(try payload(BriefUpdate.self))
        case "answer": message = .answer(try payload(Answer.self))
        case "answerResult": message = .answerResult(try payload(AnswerResult.self))
        case "answerDelivered": message = .answerDelivered(try payload(AnswerDelivered.self))
        case "heldAction": message = .heldAction(try payload(HeldAction.self))
        case "ask": message = .ask(try payload(Ask.self))
        case "askAnswer": message = .askAnswer(try payload(AskAnswer.self))
        case "message": message = .message(try payload(AgentMessage.self))
        case "messageResult": message = .messageResult(try payload(MessageResult.self))
        case "image": message = .image(try payload(PhoneImage.self))
        case "messageUndo": message = .messageUndo(try payload(MessageUndo.self))
        case "agentUpdated": message = .agentUpdated(try payload(AgentSummary.self))
        case "chats": message = .chats(try payload(ChatHistory.self))
        case "startAgent": message = .startAgent(try payload(StartAgent.self))
        case "startResult": message = .startResult(try payload(StartResult.self))
        case "handoff": message = .handoffRequest(try payload(HandoffRequest.self))
        case "handoffAction": message = .handoffAction(try payload(HandoffAction.self))
        case "watchAnswer": message = .watchAnswer(try payload(WatchAnswer.self))
        case "handoffResult": message = .handoffResult(try payload(HandoffResult.self))
        case "computerMessage": message = .computerMessage(try payload(ComputerMessage.self))
        case "computerControl": message = .computerControl(try payload(ComputerControl.self))
        case "computerChat": message = .computerChat(try payload(ComputerChatUpdate.self))
        case "pairingRequest": message = .pairingRequest(try payload(PairingRequest.self))
        case "pairingConfirm": message = .pairingConfirm(try payload(PairingConfirm.self))
        case "revoke": message = .revoke(try payload(Revoke.self))
        case "notice": message = .notice(try payload(PushNotice.self))
        case "computerNotice": message = .computerNotice(try payload(ComputerNotice.self))
        case "awayReport": message = .awayReport(try payload(AwayReport.self))
        case "reportNotice": message = .reportNotice(try payload(ReportNotice.self))
        case "doneNotice": message = .doneNotice(try payload(DoneNotice.self))
        case "reportSettings": message = .reportSettings(try payload(ReportSettings.self))
        case "conversationRequest": message = .conversationRequest(try payload(ConversationRequest.self))
        case "conversation": message = .conversation(try payload(ConversationPage.self))
        case "diff": message = .diff(try payload(DiffReply.self))
        case "paused": message = .paused(try payload(RelayPaused.self))
        case "addServer": message = .addServer(try payload(AddServer.self))
        case "addServerResult": message = .addServerResult(try payload(AddServerResult.self))
        case "removeServer": message = .removeServer(try payload(RemoveServer.self))
        default: message = .unknown(type: type)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(v, forKey: .v)
        try c.encode(id, forKey: .id)
        try c.encode(deviceID, forKey: .deviceID)
        try c.encode(sentAt, forKey: .sentAt)
        try c.encode(nonce, forKey: .nonce)
        try c.encode(message.type, forKey: .type)
        switch message {
        case .snapshot(let p): try c.encode(p, forKey: .payload)
        case .itemAdded(let p): try c.encode(p, forKey: .payload)
        case .itemResolved(let p): try c.encode(p, forKey: .payload)
        case .briefUpdated(let p): try c.encode(p, forKey: .payload)
        case .answer(let p): try c.encode(p, forKey: .payload)
        case .answerResult(let p): try c.encode(p, forKey: .payload)
        case .answerDelivered(let p): try c.encode(p, forKey: .payload)
        case .heldAction(let p): try c.encode(p, forKey: .payload)
        case .ask(let p): try c.encode(p, forKey: .payload)
        case .askAnswer(let p): try c.encode(p, forKey: .payload)
        case .message(let p): try c.encode(p, forKey: .payload)
        case .messageResult(let p): try c.encode(p, forKey: .payload)
        case .image(let p): try c.encode(p, forKey: .payload)
        case .messageUndo(let p): try c.encode(p, forKey: .payload)
        case .agentUpdated(let p): try c.encode(p, forKey: .payload)
        case .chats(let p): try c.encode(p, forKey: .payload)
        case .startAgent(let p): try c.encode(p, forKey: .payload)
        case .startResult(let p): try c.encode(p, forKey: .payload)
        case .handoffRequest(let p): try c.encode(p, forKey: .payload)
        case .handoffAction(let p): try c.encode(p, forKey: .payload)
        case .watchAnswer(let p): try c.encode(p, forKey: .payload)
        case .handoffResult(let p): try c.encode(p, forKey: .payload)
        case .computerMessage(let p): try c.encode(p, forKey: .payload)
        case .computerControl(let p): try c.encode(p, forKey: .payload)
        case .computerChat(let p): try c.encode(p, forKey: .payload)
        case .pairingRequest(let p): try c.encode(p, forKey: .payload)
        case .pairingConfirm(let p): try c.encode(p, forKey: .payload)
        case .revoke(let p): try c.encode(p, forKey: .payload)
        case .notice(let p): try c.encode(p, forKey: .payload)
        case .computerNotice(let p): try c.encode(p, forKey: .payload)
        case .awayReport(let p): try c.encode(p, forKey: .payload)
        case .reportNotice(let p): try c.encode(p, forKey: .payload)
        case .doneNotice(let p): try c.encode(p, forKey: .payload)
        case .reportSettings(let p): try c.encode(p, forKey: .payload)
        case .conversationRequest(let p): try c.encode(p, forKey: .payload)
        case .conversation(let p): try c.encode(p, forKey: .payload)
        case .diff(let p): try c.encode(p, forKey: .payload)
        case .paused(let p): try c.encode(p, forKey: .payload)
        case .addServer(let p): try c.encode(p, forKey: .payload)
        case .addServerResult(let p): try c.encode(p, forKey: .payload)
        case .removeServer(let p): try c.encode(p, forKey: .payload)
        case .unknown: try c.encode([String: String](), forKey: .payload)
        }
    }
}
