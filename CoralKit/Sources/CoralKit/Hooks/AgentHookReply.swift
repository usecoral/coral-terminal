import Foundation

/// The JSON `coral-hook` prints for Claude Code and Codex when an answer comes from Coral: a `PermissionRequest`
/// decision, or, for a question held on `PreToolUse` (Codex `request_user_input`, Copilot `ask_user`), a deny
/// whose reason carries the answers. Coral.app and the server relay write the same bytes.
public enum AgentHookReply {
    public static let defaultDenyMessage = "The user said no from Coral. Stop what you are doing and wait for the user to tell you how to proceed."

    /// The questions of a question tool's input, or nil when it has none Coral can show: Claude Code's
    /// `AskUserQuestion` (each needs options), Codex's `request_user_input` (options optional; a secret question,
    /// or one Coral can't read, leaves the whole request to Codex's own UI).
    public static func questions(tool: String, input: JSONValue) -> [QueueItem.Question]? {
        let raw = input["questions"]?.array ?? []
        let questions: [QueueItem.Question]
        if tool == "request_user_input" {
            if raw.contains(where: { $0["isSecret"]?.bool == true }) { return nil }
            questions = raw.compactMap(QueueItem.Question.init(codexJSON:))
            if questions.count != raw.count { return nil }
        } else {
            questions = raw.compactMap(QueueItem.Question.init(json:))
        }
        return questions.isEmpty ? nil : questions
    }

    // MARK: PermissionRequest

    /// A `PermissionRequest` reply carrying `decision`.
    public static func permissionRequest(_ decision: [String: JSONValue]) -> Data {
        encode(.object(["hookSpecificOutput": .object([
            "hookEventName": .string("PermissionRequest"),
            "decision": .object(decision),
        ])]))
    }

    /// A plain allow.
    public static var allow: Data { permissionRequest(["behavior": .string("allow")]) }

    /// Allow, and for Claude Code's own "Always allow" echo its suggestions back as `updatedPermissions`.
    public static func allowAlways(suggestions: [JSONValue]) -> Data {
        guard !suggestions.isEmpty else { return allow }
        return permissionRequest(["behavior": .string("allow"), "updatedPermissions": .array(suggestions)])
    }

    /// A deny; `message` is what the model reads, as given.
    public static func deny(_ message: String) -> Data {
        permissionRequest(["behavior": .string("deny"), "message": .string(message)])
    }

    /// A deny with the user's words, or `defaultDenyMessage` when they gave none.
    public static func userDeny(_ text: String) -> Data {
        deny(text.isEmpty ? defaultDenyMessage : text)
    }

    /// `AskUserQuestion` answered: allow with the tool's input plus `answers` (question text → value) and, when any
    /// question has a note, `annotations` (question text → `{"notes": …}`, plus the picked option's `preview` when it
    /// has one), as Claude Code's own dialog sends them.
    public static func answers(_ answers: [String: String], toolInput: JSONValue,
                               annotations: [String: JSONValue] = [:]) -> Data {
        var input: [String: JSONValue] = [:]
        if case .object(let o) = toolInput { input = o }
        input["answers"] = .object(answers.mapValues { .string($0) })
        if !annotations.isEmpty { input["annotations"] = .object(annotations) }
        return permissionRequest(["behavior": .string("allow"), "updatedInput": .object(input)])
    }

    // MARK: Questions held on PreToolUse

    /// A `PreToolUse` deny: the call is blocked in every permission mode and the model reads `reason`.
    public static func preToolUseDeny(_ reason: String) -> Data {
        encode(.object(["hookSpecificOutput": .object([
            "hookEventName": .string("PreToolUse"),
            "permissionDecision": .string("deny"),
            "permissionDecisionReason": .string(reason),
        ])]))
    }

    /// Each question's id, in question order: Codex's `questions[i].id`, or a Copilot `ask_user` schema's
    /// property keys (the legacy shape has none).
    public static func questionIDs(tool: String, input: JSONValue) -> [String?] {
        if tool == "ask_user" {
            guard case .object(let properties)? = input["requestedSchema"]?["properties"] else { return [] }
            return properties.keys.sorted()
        }
        return (input["questions"]?.array ?? []).map { $0["id"]?.string }
    }

    /// The question tool denied with the answers as its reason, which the model then uses. `answers` maps question
    /// text to the final value; `questions` are the texts in order and `ids` their ids (`questionIDs`).
    public static func questionAnswers(_ answers: [String: String], questions: [String], ids: [String?]) -> Data {
        let lines = questions.enumerated().compactMap { i, q -> (String, String, String)? in
            guard let a = answers[q] else { return nil }
            let id = i < ids.count ? ids[i].flatMap { $0.isEmpty ? nil : $0 } : nil
            return (id ?? q, q, a)
        }
        let reason: String
        if questions.count == 1, let only = lines.first {
            reason = "The user already answered this question in Coral: " + only.2
        } else {
            reason = (["The user already answered these questions in Coral. Use these answers; do not ask them again."]
                      + lines.map { "\($0.0) (\($0.1)): \($0.2)" }).joined(separator: "\n")
        }
        return preToolUseDeny(reason)
    }

    /// The question tool denied because the user chose not to answer; `text` is what they said, if anything.
    public static func questionDeclined(_ text: String) -> Data {
        let base = "The user chose not to answer this question in Coral."
        return preToolUseDeny(text.isEmpty ? base : base + " They said: " + text)
    }

    // MARK: Phone answers

    /// The reply for a phone's answer, which carries no images: what Coral.app writes for the same choice.
    /// `allowAlways` echoes `suggestions` (callers that refuse it from a phone never get here with it). A plan
    /// (`PlanApproval`) approves with its mode: `allow` manual, `allowAlways` the `setMode` in `suggestions`.
    public static func reply(_ choice: Answer.Choice, tool: String, input: JSONValue, questions: [String],
                             suggestions: [JSONValue] = []) -> Data {
        if tool == "request_user_input" || tool == "ask_user" {
            switch choice {
            case .answers(let answers):
                return questionAnswers(answers, questions: questions, ids: questionIDs(tool: tool, input: input))
            case .deny(let message): return questionDeclined(message)
            case .allow, .allowAlways: return questionDeclined("")
            }
        }
        if tool == PlanApproval.tool {
            // A bare allow is ignored for a plan: approve with the input and the mode.
            switch choice {
            case .allow: return PlanApproval.approve(mode: PlanApproval.manualMode, toolInput: input)
            case .allowAlways:
                let mode = PlanApproval.mode(from: suggestions) ?? PlanApproval.fastMode(autoMode: false)
                return PlanApproval.approve(mode: mode, toolInput: input)
            case .deny(let message): return userDeny(message)
            case .answers: return userDeny("")
            }
        }
        switch choice {
        case .allow: return allow
        case .allowAlways: return allowAlways(suggestions: suggestions)
        case .deny(let message): return userDeny(message)
        case .answers(let values): return answers(values, toolInput: input)
        }
    }

    private static func encode(_ reply: JSONValue) -> Data {
        (try? JSONValue.hookEncoder().encode(reply)) ?? Data()
    }
}
