import Foundation

/// Mac → the phone that sent it: on Coral Free the Mac keeps this phone's action until the user sends it from the
/// Mac (Return), or it leaves another way (answered on the Mac, an hour old, too many held). The usual result
/// follows: `answerResult`, `askAnswer`, `messageResult`, `startResult`, `computerChat` or `handoffResult`. Phones that don't know
/// it ignore it.
public struct HeldAction: Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case answer, ask, message, start, computerMessage
        /// A `HandoffRequest`, and a `HandoffAction`.
        case handoff, handoffAction
        /// A `WatchAnswer`.
        case watch
        /// A kind this version doesn't know.
        case unknown

        public init(from decoder: Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    public var kind: Kind
    /// The held action's own id: `Answer.itemID`, `Ask.id`, `AgentMessage.id`, `StartAgent.id`, `ComputerMessage.id`,
    /// `HandoffRequest.id`, `HandoffAction.id` or `WatchAnswer.id`.
    public var id: UUID

    public init(kind: Kind, id: UUID) {
        self.kind = kind
        self.id = id
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        kind = try c.value(.kind, or: .unknown)
    }
}
