import CoralKit
import XCTest
@testable import CoralTerminal

/// /mcp in Chat (Figma MC1 to MC5): reading Claude Code's list, the card's steps, and what goes to the agent.
@MainActor
final class MCPCardTests: XCTestCase {
    private let output = """
    welcome to my shell: have fun - today
    Checking MCP server health…

    claude.ai Google Drive: https://drivemcp.example.com/mcp - ✔ Connected
    plugin:posthog:posthog: https://mcp.example.com/mcp?key=sekret (HTTP) - ✔ Connected
    plugin:paradev:paradev: https://api.example.com/mcp (HTTP) - ! Needs authentication
    gum: /opt/homebrew/bin/gum mcp - x --token sekret - ✔ Connected
    broken: http://127.0.0.1:9/mcp (HTTP) - ✘ Failed to connect — ECONNREFUSED: Unable to connect - not connected
    untrusted: /usr/bin/false - - Not checked (folder not trusted; run `claude` here)
    local: node b.js - ⏸ Pending approval
    -rf: node b.js - ✔ Connected
    """

    func testReadsNamesAndStatesOnly() {
        let list = MCPServerInfo.parse(output)
        XCTAssertEqual(list.map(\.name), ["claude.ai Google Drive", "plugin:posthog:posthog", "plugin:paradev:paradev", "gum",
                                          "broken", "untrusted", "local"])
        XCTAssertEqual(list.map(\.state), [.connected, .connected, .needsSignIn, .connected, .failed, .other, .needsYes])
        XCTAssertEqual(list.filter(\.signsOut).map(\.name), ["plugin:posthog:posthog", "plugin:paradev:paradev", "broken"])
        XCTAssertFalse("\(list)".contains("sekret"))
        XCTAssertEqual(MCPServerInfo.ordered(list).map(\.name).prefix(3), ["plugin:paradev:paradev", "broken", "local"])
        XCTAssertEqual(MCPServerInfo.summary(list), "1 needs sign-in · 1 didn’t start · 1 needs your OK")
    }

    func testShownNames() {
        let names = MCPServerInfo.shownNames(["plugin:figma:figma", "claude.ai Figma", "plugin:posthog:posthog", "claude.ai Google Drive"]
            .map { MCPServerInfo(name: $0, state: .connected) })
        XCTAssertEqual(names["plugin:posthog:posthog"], "posthog")
        XCTAssertEqual(names["claude.ai Google Drive"], "Google Drive")
        XCTAssertEqual(names["plugin:figma:figma"], "plugin:figma:figma", "two figmas keep their whole names")
        XCTAssertEqual(names["claude.ai Figma"], "claude.ai Figma")
    }

    /// A name from a cloned repo's `.mcp.json` stays one word, whatever is in it.
    func testQuotingKeepsAnyNameOneWord() async throws {
        for word in ["plain", "it's", "a b", "$(touch /tmp/x)", "`id`", #"back\slash"#, #"'"; echo hi; '"#] {
            for shell in ["/bin/zsh", "/bin/bash"] {
                let run = await ConnectionsReader.runCLI(URL(fileURLWithPath: shell),
                                                         ["-c", "exec /usr/bin/printf %s " + MCPCommands.quoted(word)], .seconds(5))
                XCTAssertEqual(run?.out, word, shell)
            }
        }
    }

    func testHiddenTerminalIsATerminalAndCanBeStopped() async {
        let sh = URL(fileURLWithPath: "/bin/sh"), tmp = FileManager.default.temporaryDirectory
        let tty = await HiddenTerminal.run(shell: sh, arguments: ["-c", "test -t 0 && test -t 1 && exit 7"], folder: tmp, timeout: 10)
        XCTAssertEqual(tty, 7)
        // As the sign-in runs: an interactive shell that hands its place to the command.
        let zsh = await HiddenTerminal.run(shell: URL(fileURLWithPath: "/bin/zsh"),
                                           arguments: ["-f", "-i", "-c", "exec /bin/sh -c 'test -t 0 && exit 7'"], folder: tmp, timeout: 10)
        XCTAssertEqual(zsh, 7)
        let task = Task { await HiddenTerminal.run(shell: sh, arguments: ["-c", "trap '' TERM; sleep 30"], folder: tmp, timeout: 60) }
        // lint: allow sleep-then-assert: only lets the command start; stopped before or after that, the result is nil
        try? await Task.sleep(for: .milliseconds(300))
        task.cancel()
        let stopped = await task.value
        XCTAssertNil(stopped)
    }

    func testWhatOpensWhere() {
        XCTAssertTrue(WorkspaceWindowController.opensMCPCard("/mcp ", kind: .claudeCode))
        XCTAssertFalse(WorkspaceWindowController.opensMCPCard("/mcp reconnect x", kind: .claudeCode))
        XCTAssertFalse(WorkspaceWindowController.opensMCPCard("/mcp", kind: .codex))
        XCTAssertEqual(AgentCommands.claudeBuiltIns.first { $0.word == "mcp" }?.trailing, "opens here")
        XCTAssertEqual(AgentCommands.codexBuiltIns.first { $0.word == "mcp" }?.trailing, "opens in Terminal")
    }

    /// Claude Code 2.1.355's own words, and only its answer to the last ask.
    func testReadsTheReconnectsAnswer() {
        func read(_ name: String, _ screen: String) -> MCPServerInfo.State? { WorkspaceWindowController.reconnectAnswer(name, on: screen) }
        XCTAssertEqual(read("good one", "❯ /mcp reconnect good one\n  ⎿  Reconnected to good one"), .connected)
        XCTAssertEqual(read("plugin:a:a", "❯ /mcp reconnect plugin:a:a   \n  ⎿  Reconnected to plugin:\na:a   \n"), .connected)
        XCTAssertEqual(read("b", "❯ /mcp reconnect b\n  ⎿  Couldn't reconnect to b"), .failed)
        XCTAssertEqual(read("c", "❯ /mcp reconnect c\n  ⎿  MCP server \"c\" not found"), .failed)
        XCTAssertEqual(read("fake", "❯ /mcp reconnect fake\n  ⎿  fake needs sign-in. Use /mcp to sign in."), .needsSignIn)
        XCTAssertNil(read("b", "❯ /mcp reconnect b\n  ⎿  Reconnected to b\n❯ /mcp reconnect b\n"))
        XCTAssertNil(read("b", "Reconnected to b"))
        // One name the start of another.
        let two = "❯ /mcp reconnect figma\n  ⎿  Couldn't reconnect to figma\n❯ /mcp reconnect figma-desktop\n  ⎿  Reconnected to figma-desktop"
        XCTAssertEqual(read("figma", two), .failed)
        XCTAssertEqual(read("figma-desktop", two), .connected)
    }

    func testReadsOneServersDetails() {
        XCTAssertEqual(MCPCommands.state(inDetails: "keyed:\n  Scope: User config\n  Status: ✔ Connected\n  Type: http"), .connected)
        XCTAssertEqual(MCPCommands.state(inDetails: "fake:\n  Status: ! Needs authentication\n"), .needsSignIn)
        XCTAssertNil(MCPCommands.state(inDetails: "no such server"))
    }

    /// A helper the person's shell files started holds the output open long after the command is done.
    func testAHeldPipeDoesNotHoldTheResult() async {
        let run = await ConnectionsReader.runCLI(URL(fileURLWithPath: "/bin/sh"), ["-c", "sleep 8 & echo hi"], .seconds(5), environment: [:],
                                                 cap: 1024, endsAtExit: true)
        XCTAssertEqual(run?.out, "hi\n")
        XCTAssertEqual(run?.status, 0)
    }

    // MARK: The card

    @MainActor private final class Fake {
        var calls: [String] = []
        var signsIn = true
        var answer: MCPServerInfo.State? = .connected
        var afterSignOut: MCPServerInfo.State? = .needsSignIn
        /// The agent stays mid-turn: the reconnect waits until it is cancelled.
        var agentWorks = false
        var browserWaits = false
    }

    private func card(_ fake: Fake, _ servers: [(String, MCPServerInfo.State)]) async -> MCPCard {
        let defaults = UserDefaults(suiteName: "MCPCardTests-\(UUID().uuidString)")!
        let list = servers.map { MCPServerInfo(name: $0.0, state: $0.1, signsOut: true) }
        let card = MCPCard(tab: "t", agent: "Claude 1", seams: MCPSeams(
            list: { list },
            signIn: { name in
                fake.calls.append("in \(name)")
                if fake.browserWaits { try? await Task.sleep(for: .seconds(30)) }
                return fake.signsIn
            },
            signOut: { fake.calls.append("out \($0)"); return true },
            state: { _ in fake.afterSignOut },
            reconnect: { name, waiting in
                fake.calls.append("re \(name)")
                if fake.agentWorks { waiting(true); try? await Task.sleep(for: .seconds(30)) }
                return fake.answer
            },
            openInTerminal: {}, announce: { _ in }), defaults: defaults)
        card.load()
        await until { card.phase == .ready }
        return card
    }

    private func until(_ done: () -> Bool) async {
        for _ in 0..<200 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(done())
    }

    private let nine: [(String, MCPServerInfo.State)] = [("a", .connected), ("b", .connected), ("c", .needsSignIn), ("d", .failed),
        ("e", .connected), ("f", .connected), ("g", .connected), ("h", .connected), ("i", .connected)]

    func testShowsWhatNeedsYouFirstAndFoldsTheRest() async {
        let card = await card(Fake(), nine)
        XCTAssertEqual(card.rows.map(\.name), ["c", "d", "a", "b", "e"])
        XCTAssertEqual(card.moreLine, "Show 4 more")
        card.showAll()
        XCTAssertEqual(card.rows.count, 9)
        XCTAssertNil(card.moreLine)
    }

    func testSignInReconnectsTheChatAndFolds() async {
        let fake = Fake()
        let card = await card(fake, nine)
        card.signIn("c")
        await until { card.folded == "c" && card.doing.isEmpty }
        XCTAssertEqual(fake.calls, ["in c", "re c"])
        XCTAssertEqual(card.rows, [MCPServerInfo(name: "c", state: .connected, signsOut: true)])
        XCTAssertEqual(card.moreLine, "Show all 9")
    }

    func testSwitchAccountSaysItOnceThenSignsOutAndIn() async {
        let fake = Fake()
        let card = await card(fake, nine)
        card.change("a", .switchAccount)
        XCTAssertEqual(card.doing["a"], .asking(.switchAccount))
        XCTAssertEqual(fake.calls, [])
        card.change("a", .switchAccount)
        await until { card.folded == "a" && card.doing.isEmpty }
        XCTAssertEqual(fake.calls, ["out a", "in a", "re a"])
        fake.answer = .needsSignIn
        card.change("b", .signOut)
        await until { fake.calls.last == "re b" && card.doing.isEmpty }
        XCTAssertEqual(card.servers.first { $0.name == "b" }?.state, .needsSignIn)
    }

    func testCancelledBrowserWaitLeavesTheServerSignedOut() async {
        let fake = Fake()
        fake.browserWaits = true
        let card = await card(fake, nine)
        card.signIn("c")
        await until { card.doing["c"] == .inBrowser && fake.calls == ["in c"] }
        card.cancel("c")
        // lint: allow sleep-then-assert: gives a wrong reconnect the time to show; nothing to poll for
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(card.doing["c"])
        XCTAssertEqual(fake.calls, ["in c"], "no reconnect after Cancel")
        XCTAssertEqual(card.servers.first { $0.name == "c" }?.state, .needsSignIn)
    }

    func testFailuresSaySo() async {
        let fake = Fake()
        fake.signsIn = false
        let card = await card(fake, nine)
        card.signIn("c")
        await until { card.problems["c"] == "Sign-in didn’t finish" }
        fake.answer = .failed
        card.tryAgain("d")
        await until { card.problems["d"] == "Claude 1 couldn’t connect" }
        XCTAssertNil(card.folded)
    }

    private func state(_ card: MCPCard, _ name: String) -> MCPServerInfo.State? { card.servers.first { $0.name == name }?.state }

    func testCancelAfterTheSignInKeepsItSignedIn() async {
        let fake = Fake()
        fake.agentWorks = true
        let card = await card(fake, nine)
        card.signIn("c")
        await until { card.doing["c"] == .waitingForAgent }
        card.cancel("c")
        XCTAssertEqual(state(card, "c"), .signedIn)
        XCTAssertTrue(card.rows.contains { $0.name == "c" })
        fake.agentWorks = false
        card.tryAgain("c")
        await until { state(card, "c") == .connected }
        XCTAssertEqual(fake.calls, ["in c", "re c", "re c"], "no second trip to the browser")
    }

    func testAStoppedSwitchLetsGoOfTheOldAccount() async {
        let fake = Fake()
        fake.browserWaits = true
        fake.answer = .needsSignIn
        let card = await card(fake, nine)
        card.change("a", .switchAccount)
        card.change("a", .switchAccount)
        await until { card.doing["a"] == .inBrowser }
        card.cancel("a")
        await until { fake.calls == ["out a", "in a", "re a"] && card.doing.isEmpty }
        XCTAssertEqual(state(card, "a"), .needsSignIn)
    }

    func testSignOutWhileTheAgentWorksSaysSo() async {
        let fake = Fake()
        fake.agentWorks = true
        let card = await card(fake, nine)
        card.change("a", .signOut)
        card.change("a", .signOut)
        await until { card.doing["a"] == .leaving(waiting: true) }
        XCTAssertTrue(card.isBusy)
        card.close()
    }

    func testAServerWithAKeyHasNoSignIn() async {
        let fake = Fake()
        fake.afterSignOut = .connected
        let card = await card(fake, nine)
        card.change("a", .switchAccount)
        card.change("a", .switchAccount)
        await until { card.problems["a"] == "Has no sign-in" }
        XCTAssertEqual(state(card, "a"), .connected)
        XCTAssertEqual(card.servers.first { $0.name == "a" }?.signsOut, false)
        XCTAssertEqual(fake.calls, ["out a"], "no browser, no reconnect")
    }

    func testAnotherMcpKeepsWorkInProgress() async {
        let fake = Fake()
        fake.browserWaits = true
        let cards = MCPCards(), card = await card(fake, nine), before = card.openedAt
        cards.open(card)
        XCTAssertFalse(cards.bringForward("t"), "nothing going: a fresh look")
        card.signIn("c")
        await until { card.doing["c"] == .inBrowser }
        XCTAssertTrue(cards.bringForward("t"))
        XCTAssertEqual(card.doing["c"], .inBrowser)
        XCTAssertGreaterThan(card.openedAt, before)
        cards.close("t")
    }

    // MARK: In the conversation

    func testCoralsReconnectIsNotShownAsThePersons() {
        let cards = MCPCards(), now = Date()
        func item(_ text: String, _ at: Date) -> ChatItem { ChatItem(ConversationEntry(id: text, kind: .prompt, at: at, text: text)) }
        cards.willType("/mcp reconnect a", tab: "t", at: now)
        XCTAssertTrue(cards.typedByCoral(item("/mcp reconnect a", now + 1), tab: "t"))
        XCTAssertFalse(cards.typedByCoral(item("/mcp reconnect a", now + 300), tab: "t"))
        XCTAssertFalse(cards.typedByCoral(item("/mcp reconnect a", now + 1), tab: "other"))
        XCTAssertFalse(cards.typedByCoral(item("hello", now + 1), tab: "t"))
        let items = [item("one", now - 10), item("two", now + 10)]
        XCTAssertEqual(MCPCards.place(now, in: items), "one")
        XCTAssertNil(MCPCards.place(now - 60, in: items))
    }
}
