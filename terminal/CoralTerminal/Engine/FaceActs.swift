import Foundation
import TerminalKit

/// AS1: the app's side of the agent face's acts (`coral-terminal start|send|read|stop|list|group`). The host proved
/// the calling tab and relayed the act (`AgentLink.Event.faceAct`); whatever handles it answers exactly once through
/// `reply`, which goes back on the link it came from. Until the handler is built (consent, limits and the tabs
/// themselves), every act hears that it is off.
@MainActor
enum FaceActs {
    /// Set by whatever carries the acts out. Nil: this build answers every act with `off`.
    static var handler: ((FaceActRelay, @escaping (FaceActAnswer) -> Void) -> Void)?

    static let notBuilt = "Agents can't start agents in this build yet"

    static func received(_ relay: FaceActRelay, reply: @escaping (FaceActAnswer) -> Void) {
        guard let handler else { return reply(FaceActAnswer(id: relay.id, code: .off, lines: [notBuilt])) }
        handler(relay, reply)
    }
}
