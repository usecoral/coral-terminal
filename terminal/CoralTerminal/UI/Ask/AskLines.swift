import CoralKit
import Foundation

// The words around a live ask: who asks it on a tab, the toast after an answer, and the pick-up card's line.

extension AskRequest {
    /// The same ask from another agent: the card names it and shows its mark. A note placeholder that names
    /// the fixture's agent ("Add a note for Claude") names this one.
    func asked(by agent: AskAgent, id: String? = nil) -> AskRequest {
        var content = content
        if case .questions(var q) = content, let placeholder = q.notePlaceholder {
            let base = self.agent.name.split(separator: " ").first.map(String.init) ?? self.agent.name
            q.notePlaceholder = placeholder.replacingOccurrences(of: "for \(base)", with: "for \(agent.name)")
            content = .questions(q)
        }
        return AskRequest(id: id ?? self.id, agent: agent, content: content)
    }

    /// What the agent waits on, for "Waiting on you: …" ("rm -rf src/", "edit README.md"). A secret says
    /// only that it is one.
    var waitingLine: String {
        switch content {
        case .questions(let q): q.questions.first?.text ?? "a question"
        case .secret: "a secret"
        case .plan: "a plan to approve"
        case .command(let p), .autoModeStop(let p): p.detail ?? p.title
        case .fileChange(let f): "\(f.verb) \(f.file)"
        case .website(let p):
            URL(string: p.detail ?? p.title)?.host() ?? p.detail ?? p.title
        case .tool(let t): "\(t.server) \(t.tool)"
        case .form(let f): "a form from \(f.server)"
        case .moreAccess: "more access"
        }
    }

    /// What VoiceOver says when the keys go to the card (a click on the tab, ↵ on its row): "Claude 1 asks: How
    /// should search close the last 14 ms?, 3 options", "Claude 1 has a plan", "Claude 1 asks: rm -rf src/".
    /// The options are the rows the card shows, "Something else" included. Steps say the first question only.
    var announcement: String {
        let name = agent.name
        switch content {
        case .questions(let q):
            guard let first = q.questions.first else { return "\(name) asks: \(waitingLine)" }
            let shown = first.options.count + (q.ownWordsRow && !first.multiSelect && !first.options.isEmpty ? 1 : 0)
            guard !q.hasSteps, shown > 0 else { return "\(name) asks: \(first.text)" }
            return "\(name) asks: \(first.text), \(shown) \(shown == 1 ? "option" : "options")"
        case .plan:
            return "\(name) has a plan"
        default:
            return "\(name) asks: \(waitingLine)"
        }
    }
}

extension AskAnswer {
    /// The toast after an answer: what was chosen in plain words, and that it went nowhere.
    /// "Allowed once · sample, nothing sent", "Picked Cache hot queries · sample, nothing sent".
    func toastLine(for request: AskRequest) -> String {
        "\(choiceLine(for: request)) · sample, nothing sent"
    }

    /// What was chosen, in plain words ("Allowed once"): the toast after a real ask's answer reached the agent.
    func choiceLine(for request: AskRequest) -> String {
        switch self {
        case .questions(let answers):
            guard answers.count == 1, let answer = answers.first else { return "Answered \(answers.count) questions" }
            var options: [QueueItem.Option] = []
            if case .questions(let q) = request.content, let first = q.questions.first { options = first.options }
            let labels = answer.picks.compactMap { options.indices.contains($0) ? options[$0].label : nil }
            if labels.isEmpty { return answer.ownWords == nil ? "Answered" : "Answered in your own words" }
            let picked = "Picked " + labels.joined(separator: ", ")
            return answer.ownWords == nil ? picked : picked + " and your own words"
        case .plan(let choice, _):
            return switch choice {
            case .autoMode:
                if case .plan(let plan) = request.content, !plan.autoMode { "Approved the plan, accepting edits" }
                else { "Approved the plan in auto mode" }
            case .askBeforeEdits: "Approved the plan, asking before edits"
            case .keepPlanning: "Asked to keep planning"
            }
        case .permission(let choice):
            switch choice {
            case .allowOnce: return "Allowed once"
            case .always: return "Always allowed"
            case .allowForTask: return "Allowed for this task"
            case .deny:
                if case .autoModeStop = request.content { return "Kept it stopped" }
                return "Denied"
            }
        case .form(.sent):
            return "Filled in the form"
        case .form(.declined):
            return "Declined the form"
        case .secret(let characters):
            return "Gave the secret, \(characters) characters, not kept"
        }
    }
}

/// The toasts around a real ask (T3.4): how it ended when the answer wasn't the one that reached the agent.
enum HeldAskLines {
    /// Answered somewhere else while the card showed: the agent's own screen, or Coral.app's island or iPhone (the
    /// host sees only that the hook went away).
    static let answeredInAgent = "Answered elsewhere"
    /// This card's answer came after one from somewhere else.
    static let alreadyAnswered = "Already answered elsewhere"
    /// The agent was gone, or the host forgot the ask: nothing reached it.
    static let didntReach = "Didn't reach the agent. Check its screen."
}
