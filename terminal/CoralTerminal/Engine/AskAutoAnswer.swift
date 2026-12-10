#if DEBUG || CORAL_GATE
import CoralKit
import Foundation
import os
import TerminalKit

/// T0.12 step 2b, Debug: with `-CoralTerminalAnswerAsks allow` (or `deny`), the app subscribes to the session host's
/// asks (`AskTable`) and answers each one as soon as it opens, with the reply bytes Coral.app writes for that choice
/// (`AgentHookReply`). It proves the window's side of "answered once" end to end, with no synthetic input; the card a
/// person clicks comes with T3. Socket transport only, like the frames and ring paths.
enum AskAutoAnswer {
    private static let log = Logger(subsystem: "app.usecoral.Terminal", category: "ask-auto-answer")

    static func startIfAsked() {
        guard let word = LaunchArgument.string("CoralTerminalAnswerAsks") else { return }
        let choice: Answer.Choice
        switch word {
        case "allow": choice = .allow
        case "deny": choice = .deny(message: "Denied in Coral Terminal (Debug auto-answer).")
        default:
            log.error("CoralTerminalAnswerAsks is allow or deny, not \(word, privacy: .public)")
            return
        }
        let socket = PTYHostClient.socketPath
        let host = PTYHostClient.hostExecutable
        let thread = Thread { run(choice: choice, socket: socket, host: host) }
        thread.name = "ask-auto-answer"
        thread.start()
    }

    private static func run(choice: Answer.Choice, socket: String, host: String) {
        do {
            // The ring or frames feed starts the socket host with the first window; wait for it.
            let connection = try HostConnection.open(path: socket, expectedListener: host, waitingForHost: 15,
                                                     version: FrameType.askSync.sinceVersion)
            try connection.send(.askSync(lastSeq: 0))
            log.notice("Answering every ask with \(String(describing: choice), privacy: .public)")
            while let message = try connection.receive(timeout: nil) {
                switch message {
                case .askOpen(let event):
                    let reply = Self.reply(choice, payload: event.payload)
                    try connection.send(.askAnswer(HeldAskAnswer(answerID: UUID(), askID: event.id, reply: Array(reply))))
                case .askResult(let result):
                    log.notice("Ask \(result.askID, privacy: .public): \(String(describing: result.outcome), privacy: .public)")
                default:
                    break
                }
            }
        } catch {
            log.error("Auto-answer stopped: \(String(describing: error), privacy: .public)")
        }
    }

    /// Coral's reply for `choice` to the hook in `payload` (coral-hook's envelope around the agent's payload). An MCP
    /// form is declined either way: nothing here can fill in its fields.
    static func reply(_ choice: Answer.Choice, payload: [UInt8]) -> Data {
        let envelope = (try? JSONDecoder().decode(JSONValue.self, from: Data(payload))) ?? .object([:])
        let inner = envelope["payload"] ?? envelope
        if inner["hook_event_name"]?.string == HeldAskCard.elicitationEvent,
           let declined = HeldAskCard.formReply(.declined, shown: FormAsk(server: "", fields: [])) {
            return declined
        }
        let tool = inner["tool_name"]?.string ?? inner["toolName"]?.string ?? ""
        let input = inner["tool_input"] ?? inner["toolInput"] ?? .object([:])
        return AgentHookReply.reply(choice, tool: tool, input: input, questions: [])
    }
}
#endif
