#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import CoralKit
import XCTest

final class AgentHookReplyTests: XCTestCase {
    private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    func testPermissionReplies() {
        XCTAssertEqual(text(AgentHookReply.allow),
                       #"{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}"#)
        XCTAssertEqual(text(AgentHookReply.userDeny("")),
                       #"{"hookSpecificOutput":{"decision":{"behavior":"deny","message":"The user said no from Coral. Stop what you are doing and wait for the user to tell you how to proceed."},"hookEventName":"PermissionRequest"}}"#)
        XCTAssertEqual(text(AgentHookReply.reply(.deny(message: "Not on main"), tool: "Bash", input: .object([:]), questions: [])),
                       #"{"hookSpecificOutput":{"decision":{"behavior":"deny","message":"Not on main"},"hookEventName":"PermissionRequest"}}"#)
        let suggestion: JSONValue = .object(["type": .string("setMode"), "mode": .string("acceptEdits")])
        XCTAssertEqual(text(AgentHookReply.allowAlways(suggestions: [])), text(AgentHookReply.allow))
        XCTAssertTrue(text(AgentHookReply.allowAlways(suggestions: [suggestion])).contains(#""updatedPermissions":[{"#))
    }

    func testAskUserQuestionAnswers() {
        let input: JSONValue = .object(["questions": .array([.object(["question": .string("Which DB?")])])])
        let reply = text(AgentHookReply.reply(.answers(["Which DB?": "Postgres"]), tool: "AskUserQuestion", input: input,
                                              questions: ["Which DB?"]))
        XCTAssertEqual(reply, #"{"hookSpecificOutput":{"decision":{"behavior":"allow","updatedInput":{"answers":{"Which DB?":"Postgres"},"questions":[{"question":"Which DB?"}]}},"hookEventName":"PermissionRequest"}}"#)
    }

    func testCodexQuestionReplies() {
        let input: JSONValue = .object(["questions": .array([
            .object(["id": .string("db"), "question": .string("Which DB?")]),
            .object(["id": .string("orm"), "question": .string("Which ORM?")]),
        ])])
        XCTAssertEqual(AgentHookReply.questions(tool: "request_user_input", input: input)?.map(\.text),
                       ["Which DB?", "Which ORM?"])
        let one = text(AgentHookReply.questionAnswers(["Q": "A"], questions: ["Q"], ids: [nil]))
        XCTAssertEqual(one, #"{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"The user already answered this question in Coral: A"}}"#)
        let two = text(AgentHookReply.reply(.answers(["Which DB?": "Postgres", "Which ORM?": "Prisma"]),
                                            tool: "request_user_input", input: input,
                                            questions: ["Which DB?", "Which ORM?"]))
        XCTAssertTrue(two.contains(#"Use these answers; do not ask them again.\ndb (Which DB?): Postgres\norm (Which ORM?): Prisma"#), two)
        XCTAssertTrue(text(AgentHookReply.reply(.deny(message: "later"), tool: "request_user_input", input: input,
                                                questions: [])).contains("chose not to answer this question in Coral. They said: later"))
        let secret: JSONValue = .object(["questions": .array([.object(["question": .string("Token?"), "isSecret": .bool(true)])])])
        XCTAssertNil(AgentHookReply.questions(tool: "request_user_input", input: secret))
    }

    func testPermissionPrompt() {
        let bash = PermissionPrompt(tool: "Bash", input: .object(["command": .string("ls")]), suggestions: [])
        XCTAssertEqual(bash.title, "Allow this command?")
        XCTAssertEqual(bash.detail, "ls")
        XCTAssertNil(bash.alwaysLabel)
        let edit = PermissionPrompt(tool: "Edit", input: .object(["file_path": .string("/p/src/app.ts")]), suggestions: [
            .object(["rules": .array([.object(["ruleContent": .string("npm install:*")])])]),
        ])
        XCTAssertEqual(edit.title, "Allow edit to app.ts?")
        XCTAssertEqual(edit.alwaysLabel, "Always allow npm install:*")
        let mcp = PermissionPrompt(tool: "mcp__github__create_issue", input: .object(["title": .string("x")]), suggestions: [])
        XCTAssertEqual(mcp.title, "Allow create_issue from github?")
        XCTAssertEqual(mcp.detail, #"{"title":"x"}"#)
        XCTAssertEqual(mcp.phoneDetail, "{\n  \"title\" : \"x\"\n}")
    }

    // MARK: Plans

    private let planInput: JSONValue = .object([
        "plan": .string("  # Add login\n\n1. Add the form\n"),
        "planFilePath": .string("/Users/x/.claude/plans/login.md"),
    ])

    /// The reply's decision, decoded.
    private func decision(_ data: Data) throws -> JSONValue? {
        try JSONDecoder().decode(JSONValue.self, from: data)["hookSpecificOutput"]?["decision"]
    }

    func testPlanApprove() throws {
        let d = try decision(PlanApproval.approve(mode: "acceptEdits", toolInput: planInput))
        XCTAssertEqual(d?["behavior"]?.string, "allow")
        XCTAssertEqual(d?["updatedInput"], planInput)
        XCTAssertEqual(d?["updatedPermissions"],
                       .array([.object(["type": .string("setMode"), "mode": .string("acceptEdits"),
                                        "destination": .string("session")])]))
    }

    func testPlanReplies() throws {
        func mode(_ choice: Answer.Choice, _ suggestions: [JSONValue] = []) throws -> String? {
            let d = try decision(AgentHookReply.reply(choice, tool: PlanApproval.tool, input: planInput, questions: [],
                                                      suggestions: suggestions))
            XCTAssertEqual(d?["behavior"]?.string, "allow")
            XCTAssertEqual(d?["updatedInput"], planInput)
            return PlanApproval.mode(from: d?["updatedPermissions"]?.array ?? [])
        }
        XCTAssertEqual(try mode(.allow), "default")
        XCTAssertEqual(try mode(.allowAlways), "acceptEdits")
        XCTAssertEqual(try mode(.allowAlways, [PlanApproval.setMode("auto")]), "auto")
        let deny = try decision(AgentHookReply.reply(.deny(message: "Split step 2"), tool: PlanApproval.tool,
                                                     input: planInput, questions: []))
        XCTAssertEqual(deny?["behavior"]?.string, "deny")
        XCTAssertEqual(deny?["message"]?.string, "Split step 2")
        XCTAssertNil(deny?["updatedInput"])
    }

    func testPlanPrompt() {
        let plan = PermissionPrompt(tool: PlanApproval.tool, input: planInput, suggestions: [])
        XCTAssertEqual(plan.title, "Ready to code?")
        XCTAssertEqual(plan.detail, "# Add login\n\n1. Add the form")
        XCTAssertNil(plan.wholeDetail)
        XCTAssertEqual(plan.phoneDetail, plan.detail)
        XCTAssertEqual(plan.alwaysLabel, "Yes, auto-accept edits")
        XCTAssertEqual(PermissionPrompt(tool: PlanApproval.tool, input: planInput, suggestions: [], autoMode: true).alwaysLabel,
                       "Yes, and use auto mode")
        XCTAssertEqual(PlanApproval.planFilePath(planInput), "/Users/x/.claude/plans/login.md")
        let empty = PermissionPrompt(tool: PlanApproval.tool, input: .object(["plan": .string(" \n")]), suggestions: [])
        XCTAssertEqual(empty.title, "Ready to code?")
        XCTAssertNil(empty.detail)
        XCTAssertNil(PlanApproval.plan(.object([:])))
        XCTAssertNil(PlanApproval.planFilePath(.object([:])))
        XCTAssertNil(PlanApproval.planFilePath(.object(["planFilePath": .string("")])))
        // Long plans stay whole: the phone cuts them, which makes allowing Mac only.
        let long = String(repeating: "a", count: 9_000)
        XCTAssertEqual(PermissionPrompt(tool: PlanApproval.tool, input: .object(["plan": .string(long)]),
                                        suggestions: []).detail?.count, 9_000)
    }

    func testProGrant() throws {
        let mac = SoftwareIdentity()
        let until = Date(timeIntervalSince1970: 1_800_000_000.123)
        let grant = try ProGrant.sign(serverDeviceID: "server", phoneDeviceID: "phone", proUntil: until, by: mac)
        XCTAssertTrue(ProGrant.verify(grant, serverDeviceID: "server", phoneDeviceID: "phone", proUntil: until,
                                      macSigningKey: mac.keys.signing))
        XCTAssertFalse(ProGrant.verify(grant, serverDeviceID: "server", phoneDeviceID: "phone",
                                       proUntil: until.addingTimeInterval(86_400), macSigningKey: mac.keys.signing))
        XCTAssertFalse(ProGrant.verify(grant, serverDeviceID: "server", phoneDeviceID: "other", proUntil: until,
                                       macSigningKey: mac.keys.signing))
    }
}
