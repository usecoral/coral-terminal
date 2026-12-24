import Foundation

/// The window's side of the /mcp card: Claude Code's own commands in the tab's folder, and the reconnect typed into the
/// tab's agent.
extension WorkspaceWindowController {
    /// Whether `text` is the bare /mcp Coral answers itself. "/mcp reconnect x" is the agent's.
    static func opensMCPCard(_ text: String, kind: AgentKind) -> Bool {
        kind == .claudeCode && text.trimmingCharacters(in: .whitespacesAndNewlines) == "/mcp"
    }

    /// False when Claude Code isn't found: /mcp then goes to the agent as before.
    func openMCPCard(_ tab: TabItem, launch: TabLaunch) -> Bool {
        if MCPCards.shared.bringForward(tab.id) {
            ui.chats.showCard(tab.id)
            return true
        }
        guard let claude = starter.catalog.installed(.claudeCode)?.executable else { return false }
        let folder = launch.workingFolder ?? model.projects.first { $0.id == tab.projectID }?.folder
        let commands = MCPCommands(executable: claude, folder: folder.map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser)
        let card = MCPCard(tab: tab.id, agent: tab.agentName, seams: MCPSeams(
            list: { await commands.list() },
            signIn: { await commands.signIn($0) },
            signOut: { await commands.signOut($0) },
            state: { await commands.state($0) },
            reconnect: { [weak self] name, waiting in await self?.reconnectMCP(name, tab: tab, waiting: waiting) },
            openInTerminal: { [weak self] in self?.typeForMCP("/mcp", tab: tab, thenTerminal: true) },
            announce: { [weak self] in self?.ui.announce($0) }))
        MCPCards.shared.open(card)
        card.load()
        ui.chats.showCard(tab.id)
        return true
    }

    /// Types the reconnect once the agent is between turns, then reads its answer; nil when none came in a minute.
    private func reconnectMCP(_ name: String, tab: TabItem,
                              waiting: @escaping @MainActor (Bool) -> Void) async -> MCPServerInfo.State? {
        var waited = false, quiet = 0
        while let status = model.tabs.first(where: { $0.id == tab.id })?.status {
            if status == .working || status == .needsYou || sends.isBusy(tab.id) {
                if !waited { waiting(true) }
                waited = true
                quiet = 0
            } else {
                // A stop sends the next queued message, whose turn shows a moment later: a second and a half of quiet first.
                quiet += 1
                if !waited || quiet > 3 { break }
            }
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { return nil }
        }
        if waited { waiting(false) }
        guard await typeToAgent(MCPCards.command(reconnecting: name), tab: tab) else { return nil }
        // A first look after half a second: the command is on the screen by then, below any earlier one.
        for _ in 0..<120 {
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { return nil }
            // The live screen, wherever the person scrolled its Terminal to.
            if let screen = sendSurface(tab.id)?.activeText(), let answer = Self.reconnectAnswer(name, on: screen) { return answer }
        }
        return nil
    }

    /// What Claude Code answered to the last `/mcp reconnect name` on the screen; nil while it hasn't. "Reconnected to x",
    /// "Couldn't reconnect to x", "x needs sign-in. Use /mcp to sign in.", `MCP server "x" not found` (Fact, Claude Code
    /// 2.1.355, 2026-12-23). A long line wraps anywhere, and a name ends with its line: "figma" isn't "figma-desktop".
    static func reconnectAnswer(_ name: String, on screen: String) -> MCPServerInfo.State? {
        let text = screen.split(whereSeparator: \.isNewline).map { $0.filter { !$0.isWhitespace } }.joined(separator: "\n")
        let name = name.filter { !$0.isWhitespace }
        /// What follows the last `words` in `text`; nil without them.
        func after(_ words: String, ends: Bool, in text: String) -> String? {
            let wrapped = words.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "\\n?")
            guard let regex = try? NSRegularExpression(pattern: wrapped + (ends ? "(?=\\n|$)" : "")) else { return nil }
            guard let match = regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).last,
                  let range = Range(match.range, in: text) else { return nil }
            return String(text[range.upperBound...])
        }
        guard let answer = after("/mcpreconnect" + name, ends: true, in: text) else { return nil }
        if after("Reconnectedto" + name, ends: true, in: answer) != nil { return .connected }
        if after("⎿" + name + "needssign-in", ends: false, in: answer) != nil { return .needsSignIn }
        if after("reconnectto" + name, ends: true, in: answer) != nil { return .failed }
        return after("MCPserver\"\(name)\"notfound", ends: false, in: answer) != nil ? .failed : nil
    }

    private func typeForMCP(_ text: String, tab: TabItem, thenTerminal: Bool) {
        Task { @MainActor in
            guard await typeToAgent(text, tab: tab) else {
                actions.showToast(Toast(text: "Couldn't reach \(tab.agentName). Try again when it stops."))
                return
            }
            if thenTerminal { ui.setFace(.terminal, for: tab) }
        }
    }

    /// Types Coral's own words into the tab's agent, once any message still going in is through. True once they went in.
    private func typeToAgent(_ text: String, tab: TabItem) async -> Bool {
        guard let launch = model.launches[tab.id], ChatLive.allows(launch, linked: chatLinked(tab.id)),
              let agent = ChatLive.hookAgent(launch.kind), let session = store.session(of: tab.id),
              let link = AgentLink.forSession(session) else { return false }
        // Never behind another message: one that fails takes those behind it back to the person's box, unheard here.
        while sends.isBusy(tab.id) {
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return false }
        }
        // Nothing a mod holds for this agent goes in meanwhile (I3).
        ui.chats.sends.personSending(tab.id)
        defer { ui.chats.sends.personSendEnded(tab.id, sent: false, at: Date()) }
        return await withCheckedContinuation { continuation in
            sends.add(MessageSend.Message(text: text), tab: tab.id) { [weak self] message in
                guard let self, self.hasTab(tab.id) else { return .stopped }
                let seams = self.sendSeams(tab, kind: launch.kind, agent: agent) {
                    MCPCards.shared.willType(text, tab: tab.id)
                    return await link.type(session: session, agent: agent, text: $0)
                }
                return await MessageSend.deliver(message, kind: launch.kind, seams: seams)
            } finish: { [weak self] _, outcome, behind in
                // The person's messages that waited behind it go back to their box, not lost with it.
                if outcome != .sent, let first = behind.first {
                    let unseen = outcome == .failed(.notSeen, imagesIn: false)
                    self?.sendEnded(tab, first, outcome == .stopped ? .stopped
                                        : .failed(unseen ? .notSeen : .notReady, imagesIn: false),
                                    behind: Array(behind.dropFirst()))
                }
                continuation.resume(returning: outcome == .sent)
            }
        }
    }
}
