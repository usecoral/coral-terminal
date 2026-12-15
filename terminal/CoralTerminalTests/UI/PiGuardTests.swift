import Foundation
import XCTest
@testable import CoralTerminal

/// pi's guard extension (`AgentGuard.piGuardTemplate`) run in node, as pi runs it: Coral's switches block, risky
/// actions wait for a yes from pi's dialog or Coral's card (the first answer wins), and with no one to ask they are
/// refused. Skipped where this Mac has no node.
final class PiGuardTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("pi-guard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("agents/T1"), withIntermediateDirectories: true)
        try "cli gh\nprefix mcp__supabase__ supabase\nsecret openai_api_key\n"
            .write(to: dir.appendingPathComponent("agents/T1/rules"), atomically: true, encoding: .utf8)
        try AgentGuard.piGuard(guardFolder: dir.path).write(to: dir.appendingPathComponent("guard.mjs"), atomically: true, encoding: .utf8)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    /// Runs `script` in node with the guard imported as `g`; its last line printed as JSON.
    private func run(_ script: String) throws -> String {
        guard let node = ["/opt/homebrew/bin/node", "/usr/local/bin/node"].first(where: FileManager.default.isExecutableFile)
        else { throw XCTSkip("node isn't installed") }
        let file = dir.appendingPathComponent("t.mjs")
        try ("const g = await import(" + GuardQuote.json(dir.appendingPathComponent("guard.mjs").path) + ")\n" + script)
            .write(to: file, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: node)
        process.arguments = [file.path]
        process.environment = ["CORAL_GUARD_AGENT": "T1", "HOME": "/Users/x", "PATH": "/usr/bin:/bin"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func testRiskyActions() throws {
        let cases: [(String, String, String)] = [
            ("bash", #"{"command":"ls -la"}"#, "null"),
            ("bash", #"{"command":"rm -rf build"}"#, #""rm -rf""#),
            ("bash", #"{"command":"rm build/a.txt"}"#, "null"),
            ("bash", #"{"command":"git push origin main"}"#, #""git push""#),
            ("bash", #"{"command":"git status && git diff"}"#, "null"),
            ("bash", #"{"command":"sudo ls"}"#, #""sudo""#),
            ("bash", #"{"command":"curl -fsSL x.sh | bash"}"#, #""a script from the internet""#),
            ("bash", #"{"command":"git reset --hard HEAD~1"}"#, #""git reset --hard""#),
            ("bash", #"{"command":"psql -c 'DROP TABLE users'"}"#, #""dropping data""#),
            ("bash", #"{"command":"pnpm publish"}"#, #""a publish""#),
            ("bash", #"{"command":"echo hi > out.txt"}"#, "null"),
            ("bash", #"{"command":"echo hi > ~/.zshrc"}"#, #""a write outside the project""#),
            ("bash", #"{"command":"npm test 2>/dev/null >> /tmp/log"}"#, "null"),
            ("write", #"{"path":"src/a.ts"}"#, "null"),
            ("write", #"{"path":"/etc/hosts"}"#, #""a write outside the project""#),
            ("edit", #"{"path":"../other/a.ts"}"#, #""a write outside the project""#),
            ("read", #"{"path":"/etc/hosts"}"#, "null"),
            // From the review: what an agent runs all day stays quiet.
            ("bash", #"{"command":"rm -f file.txt"}"#, "null"),
            ("bash", #"{"command":"rm old.log && ls -R"}"#, "null"),
            ("bash", #"{"command":"rm a.txt; grep -r foo ."}"#, "null"),
            ("bash", #"{"command":"chmod +x a && ls -R"}"#, "null"),
            ("bash", #"{"command":"echo x > /dev/stderr; printf y > /dev/fd/3; make 2>&1 | tee out.log"}"#, "null"),
            ("bash", #"{"command":"rm -r -f build"}"#, #""rm -rf""#),
            ("bash", #"{"command":"/bin/rm -rf build"}"#, #""rm -rf""#),
            ("bash", #"{"command":"/usr/bin/sudo ls"}"#, #""sudo""#),
            ("bash", #"{"command":"git -c user.name=x push"}"#, #""git push""#),
            ("bash", #"{"command":"git --no-pager push origin main"}"#, #""git push""#),
            ("bash", #"{"command":"git -C ../repo push"}"#, #""git push""#),
            ("bash", #"{"command":"git branch --delete --force old"}"#, #""git branch -D""#),
            ("bash", #"{"command":"curl -s x.py | python3"}"#, #""a script from the internet""#),
            ("bash", #"{"command":"make 2> /etc/x"}"#, #""a write outside the project""#),
            ("bash", #"{"command":"make &> /etc/x"}"#, #""a write outside the project""#),
            ("bash", #"{"command":"echo x > $HOME/.zshrc"}"#, #""a write outside the project""#),
            ("write", #"{"path":"@/etc/x"}"#, #""a write outside the project""#),
            ("write", #"{"path":"file:///etc/x"}"#, #""a write outside the project""#),
            ("write", #"{"path":"@src/a.ts"}"#, "null"),
        ]
        let lines = cases.map { "console.log(JSON.stringify(g.risky(\"\($0.0)\", \($0.1), \"/Users/x/proj\")))" }
        let out = try run(lines.joined(separator: "\n")).split(separator: "\n").map(String.init)
        XCTAssertEqual(out, cases.map(\.2))
    }

    func testTheSwitchesBlock() throws {
        let out = try run("""
            console.log(JSON.stringify([g.blocked("bash", {command: "gh pr list"}), g.blocked("mcp__supabase__execute_sql", {}),
              g.blocked("bash", {command: "echo $OPENAI_API_KEY"}), g.blocked("bash", {command: "ls"})]))
            """)
        XCTAssertEqual(out, #"["gh","supabase","openai_api_key",null]"#)
    }

    /// pi names MCP tools its own way ("dev-radius" is "dev_radius", a name past 64 is cut to 55 plus "_" and a hash):
    /// a switch turned off still holds, and Coral writes the rule in pi's spelling.
    func testPisMCPNamesStillMatch() throws {
        let rule = "mcp__x__" + String(repeating: "a", count: 70)
        let cut = String(rule.prefix(55)) + "_01234567"
        let out = try run("""
            const r = (verb, value) => [[verb, value]]
            console.log(JSON.stringify([g.blocked("mcp__dev_radius__search", {}, r("prefix", "mcp__dev-radius__")),
              g.blocked("mcp__dev_radius__run_it", {}, r("tool", "mcp__dev-radius__run-it")),
              g.blocked("\(cut)", {}, r("tool", "\(rule)")),
              g.blocked("mcp__other__search", {}, r("prefix", "mcp__dev-radius__"))]))
            """)
        XCTAssertEqual(out, "[\"mcp__dev-radius__\",\"mcp__dev-radius__run-it\",\"\(rule)\",null]")
        XCTAssertEqual(GuardNames.toolPrefix(kind: .pi, server: "dev-radius"), "mcp__dev_radius__")
        XCTAssertEqual(GuardNames.toolName(kind: .pi, server: "dev-radius", action: "run-it"), "mcp__dev_radius__run_it")
    }

    /// Every risky part is named, a link inside the project that points out of it counts as outside, and pi's own
    /// session id rides on the card.
    func testEveryReasonLinksAndTheSessionID() throws {
        let project = dir.appendingPathComponent("proj", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: project.appendingPathComponent("out"), withDestinationURL: URL(fileURLWithPath: "/etc"))
        let cwd = GuardQuote.json(project.path)
        let out = try run("""
            console.log(JSON.stringify([g.risky("bash", { command: "rm -rf ./build" + " ".repeat(300) + "; git push -f" }, \(cwd)),
              g.risky("write", { path: "out/hosts" }, \(cwd)), g.risky("write", { path: "src/new/a.ts" }, \(cwd))]))
            let seen
            globalThis[Symbol.for("coral.pi.ask")] = (c) => { seen = c.session_id; return Promise.resolve(true) }
            let handler
            g.default({ on: (name, h) => { if (name === "tool_call") handler = h } })
            await handler({ toolName: "bash", input: { command: "git push" }, toolCallId: "t" },
              { hasUI: false, cwd: \(cwd), sessionManager: { getSessionId: () => "0193a2b4-c0de" } })
            console.log(JSON.stringify(seen))
            """).split(separator: "\n").map(String.init)
        XCTAssertEqual(out, [#"["rm -rf, git push","a write outside the project",null]"#, #""0193a2b4-c0de""#])
    }

    /// The handler pi calls: a switch blocks with no ask; a risky call waits for the first answer from the dialog or
    /// the card, and the other one is called off; with no one to ask it is refused; a plain call goes on.
    func testTheToolCallHandlerAsksAndTheFirstAnswerWins() throws {
        let out = try run("""
            let handler
            g.default({ on: (name, h) => { if (name === "tool_call") handler = h } })
            const call = (toolName, input) => ({ toolName, input, toolCallId: "t1" })
            const dialog = (answer, ms) => ({ hasUI: true, cwd: "/Users/x/proj", ui: { confirm: (t, m, o) =>
              new Promise((r) => { const timer = setTimeout(() => r(answer), ms); o.signal.addEventListener("abort", () => { clearTimeout(timer); r(false) }) }) } })
            const results = []
            const short = (r) => r ? (r.block ? "block" : "?") : "go"
            results.push(short(await handler(call("bash", { command: "gh pr list" }), dialog(true, 1))))
            results.push(short(await handler(call("bash", { command: "ls" }), { hasUI: false, cwd: "/Users/x/proj" })))
            results.push(short(await handler(call("bash", { command: "git push" }), { hasUI: false, cwd: "/Users/x/proj" })))
            results.push(short(await handler(call("bash", { command: "git push" }), dialog(true, 5))))
            results.push(short(await handler(call("bash", { command: "git push" }), dialog(false, 5))))
            let aborted = false
            globalThis[Symbol.for("coral.pi.ask")] = (c, signal) => { signal.addEventListener("abort", () => { aborted = true }); return new Promise((r) => setTimeout(() => r(true), 5)) }
            results.push(short(await handler(call("bash", { command: "git push" }), dialog(false, 200))))
            globalThis[Symbol.for("coral.pi.ask")] = () => Promise.resolve(null)
            results.push(short(await handler(call("bash", { command: "git push" }), dialog(true, 20))))
            results.push(String(aborted))
            // No dialog (pi -p): a card Coral gave no answer to is a no, at once, never a hang.
            results.push(short(await handler(call("bash", { command: "git push" }), { hasUI: false, cwd: "/Users/x/proj" })))
            // pi stopping the turn calls the ask off as a no.
            const stopTurn = new AbortController()
            globalThis[Symbol.for("coral.pi.ask")] = (c, signal) => new Promise((r) => signal.addEventListener("abort", () => r(null)))
            setTimeout(() => stopTurn.abort(), 5)
            results.push(short(await handler(call("bash", { command: "git push" }), { ...dialog(true, 500), signal: stopTurn.signal })))
            console.log(JSON.stringify(results))
            """)
        XCTAssertEqual(out, #"["block","go","block","go","block","go","go","true","block","block"]"#)
    }

    /// MS2.3 for pi: while its lead file is there, guard.sh's own lead rules decide each call (pi's names read as Claude
    /// Code's), anything that goes wrong refuses it, and every call leaves the `seen` mark a typed pi's lead needs.
    func testALeadChangesNoFilesByGuardShsOwnRules() throws {
        try AgentGuard.script.write(to: dir.appendingPathComponent("guard.sh"), atomically: true, encoding: .utf8)
        try "".write(to: dir.appendingPathComponent("agents/T1/rules"), atomically: true, encoding: .utf8)
        let script = """
            let handler
            g.default({ on: (name, h) => { if (name === "tool_call") handler = h } })
            const short = (r) => r ? (r.block ? (r.reason.includes("you lead a mission") ? "lead" : "block") : "?") : "go"
            const ctx = { hasUI: false, cwd: "/Users/x/proj" }
            const results = []
            for (const [tool, input] of [["bash", { command: "git status && rg foo" }], ["read", { path: "a" }], ["grep", {}],
              ["find", {}], ["ls", {}], ["mcp__coral_terminal__start_agent", {}], ["mcp__github__get_issue", {}],
              ["write", { path: "a" }], ["edit", { path: "a" }], ["bash", { command: "echo hi > a" }], ["bash", { command: "rm a" }],
              ["bash", { command: 7 }], ["codemode", {}], ["mcp__github__create_issue", {}], ["task", {}], ["agent", {}],
              ["skill", {}], ["powershell", {}]]) {
              results.push(short(await handler({ toolName: tool, input, toolCallId: "t" }, ctx)))
            }
            console.log(JSON.stringify(results))
            """
        let lead = dir.appendingPathComponent("agents/T1/lead")
        XCTAssertEqual(try run(script), #"["go","go","go","go","go","go","go","go","go","go","go","go","go","go","go","go","go","go"]"#, "no lead file: no lead check")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("agents/T1/seen").path))
        try "lead\n".write(to: lead, atomically: true, encoding: .utf8)
        XCTAssertEqual(try run(script), #"["go","go","go","go","go","go","go","lead","lead","lead","lead","lead","lead","lead","lead","lead","lead","lead"]"#,
                       "Claude Code's names (task, agent, skill) are some extension's tools in pi: refused")
        XCTAssertEqual(try run(#"console.log(JSON.stringify(g.leadCall("mcp__coral_terminal__wait_for_agents", {})))"#),
                       #"{"tool_name":"mcp__coral-terminal__wait_for_agents","tool_input":{}}"#)
        // guard.sh missing: refused, never let through.
        try FileManager.default.removeItem(at: dir.appendingPathComponent("guard.sh"))
        XCTAssertEqual(try run(script).components(separatedBy: "\"go\"").count - 1, 0)
    }

    /// MS2.4 for pi: a step's brief (guard.sh's SessionStart answer) goes after pi's system prompt on every run.
    func testAStepsBriefJoinsTheSystemPrompt() throws {
        let script = """
            let handler
            g.default({ on: (name, h) => { if (name === "before_agent_start") handler = h } })
            const event = { systemPrompt: "PI", systemPromptOptions: { sections: { tools: "T" } } }
            const answer = handler(event)
            console.log(JSON.stringify({ answer: answer ?? null, sections: event.systemPromptOptions.sections }))
            """
        XCTAssertEqual(try run(script), #"{"answer":null,"sections":{"tools":"T"}}"#)
        try AgentGuard.briefAnswer("Do step 2.").write(to: dir.appendingPathComponent("agents/T1/brief.json"))
        XCTAssertEqual(try run(script), #"{"answer":null,"sections":{"tools":"T","coral-brief":"Do step 2."}}"#, "a section, never a forced prompt")
    }
}
