import Foundation

/// Claude Code's plan approval (`ExitPlanMode`). Verified on Claude Code 2.1.301: the request carries
/// `plan` and `planFilePath` and no suggestions; a bare allow is ignored, so every approve echoes the input back as
/// `updatedInput` and sets the session's mode, as the terminal's own options do. A deny with words keeps Claude
/// planning with them.
public enum PlanApproval {
    public static let tool = "ExitPlanMode"
    public static let title = "Ready to code?"
    public static let manualLabel = "Yes, manually approve edits"
    public static let replyPlaceholder = "Tell Claude what to change…"
    /// The mode "Yes, manually approve edits" switches to.
    public static let manualMode = "default"

    /// The first option: auto mode where the user has it, else auto-accept edits.
    public static func fastLabel(autoMode: Bool) -> String {
        autoMode ? "Yes, and use auto mode" : "Yes, auto-accept edits"
    }

    public static func fastMode(autoMode: Bool) -> String { autoMode ? "auto" : "acceptEdits" }

    /// What Claude reads for "Keep planning" with no note: the generic deny would tell it to stop.
    public static let keepPlanningMessage = "The user wants to keep planning: this plan isn't approved yet. Ask what they'd like to change, then revise the plan."

    /// The line under "Yes, manually approve edits".
    public static let manualDetail = "You approve every edit."

    /// The line under the fast option, by its label (the phone gets only the label); nil for an unknown one.
    public static func fastDetail(label: String) -> String? {
        switch label {
        case fastLabel(autoMode: true): "Claude asks only when it matters."
        case fastLabel(autoMode: false): "Edits without asking. Commands still ask."
        default: nil
        }
    }

    /// The plan's text, trimmed; nil when empty.
    public static func plan(_ input: JSONValue) -> String? {
        guard let text = input["plan"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    public static func planFilePath(_ input: JSONValue) -> String? {
        input["planFilePath"]?.string.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// A session `setMode` permission update.
    public static func setMode(_ mode: String) -> JSONValue {
        .object(["type": .string("setMode"), "mode": .string(mode), "destination": .string("session")])
    }

    /// The mode of the first `setMode` in `suggestions`, if any.
    public static func mode(from suggestions: [JSONValue]) -> String? {
        suggestions.first { $0["type"]?.string == "setMode" }?["mode"]?.string
    }

    /// Approve the plan and switch the session to `mode`.
    public static func approve(mode: String, toolInput: JSONValue) -> Data {
        AgentHookReply.permissionRequest([
            "behavior": .string("allow"),
            "updatedInput": toolInput,
            "updatedPermissions": .array([setMode(mode)]),
        ])
    }
}
