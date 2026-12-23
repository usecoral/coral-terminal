import AppKit
import CoralSpeech

/// Talk to your agents (docs/46 §16): what `VoiceTalk` needs from a window.
extension WorkspaceWindowController {
    enum SpokenSend: Equatable {
        /// On its way in (`sendNow`); a failure later says so in its own toast and puts the words in the Chat box.
        case sending
        /// The agent works: held in the tab's queue until it stops, like a typed message.
        case queued
        /// The agent's own prompt holds typed text (or its screen looks busy while its status doesn't): spoken words
        /// are never added to it. Nothing went; the words go
        /// to the tab's Chat box instead.
        case promptHasText
        /// No live agent to send to: nothing went.
        case unreachable

        /// Pure: only a tab whose status is working queues (its next stop sends the queue). Otherwise the words go
        /// in only with the prompt row empty and the screen at rest; a screen that looks busy under an idle status
        /// would leave them queued with no stop to come, so they go to the Chat box instead.
        static func decide(statusWorking: Bool, screenBusy: Bool, promptEmpty: Bool) -> SpokenSend {
            if statusWorking { return .queued }
            return promptEmpty && !screenBusy ? .sending : .promptHasText
        }
    }

    /// The tab the talk key talks into: the open one, while nothing else (a sheet, Overview, Connections) is over it.
    func talkTarget() -> TabItem? {
        guard !talkCovered, let tab = model.selectedTab else { return nil }
        return tab
    }

    /// Something of the window's own is over the tab (a sheet, Overview, Connections, Search): its keys are its own.
    var talkCovered: Bool {
        window.attachedSheet != nil || ui.homeShown || ui.connectionsShown || ui.searchShown
    }

    /// Whether the agent's own prompt row in `tab` is empty (no screen to read counts as not empty).
    func agentPromptEmpty(_ tab: TabItem) -> Bool {
        guard let kind = model.launches[tab.id]?.kind,
              let screen = store.surface(for: tab.id)?.viewportText() else { return false }
        return ChatLive.inputEmpty(kind, screen: screen)
    }

    /// Whether spoken words can go into `tab`'s agent from its Terminal face: a live agent Chat can type into.
    func canSendSpoken(to tab: TabItem) -> Bool {
        guard tab.isAgent, let launch = model.launches[tab.id], ChatLive.allows(launch, linked: chatLinked(tab.id)),
              ChatLive.hookAgent(launch.kind) != nil, let session = store.session(of: tab.id) else { return false }
        return AgentLink.forSession(session) != nil
    }

    /// Spoken words into a Terminal tab's agent, the way a typed Chat message goes, so the box's draft is left
    /// alone: held in the queue while the agent works, else one bracketed paste and a Return, only while the agent
    /// is the session's foreground process (the host checks) and its prompt row is empty, so the words never join
    /// something half typed there. Never a plain shell.
    func sendSpoken(_ text: String, to tab: TabItem) -> SpokenSend {
        guard tab.isAgent, let launch = model.launches[tab.id], ChatLive.allows(launch, linked: chatLinked(tab.id)),
              let agent = ChatLive.hookAgent(launch.kind), let session = store.session(of: tab.id),
              let link = AgentLink.forSession(session) else { return .unreachable }
        let screen = store.surface(for: tab.id)?.viewportText()
        let working = model.tabs.first(where: { $0.id == tab.id })?.status == .working
        let screenBusy = screen.map { ChatLive.working(launch.kind, screen: $0) } == true
        // No screen to read counts as not empty: the words wait rather than join something unseen.
        let promptEmpty = screen.map { ChatLive.inputEmpty(launch.kind, screen: $0) } ?? false
        let outcome = SpokenSend.decide(statusWorking: working, screenBusy: screenBusy, promptEmpty: promptEmpty)
        switch outcome {
        case .queued:
            ui.chats.prompts.add(text, agent: Self.queueAgent(launch), tab: tab.id)
        case .sending:
            sendNow(tab, text: text, images: [], launch: launch, agent: agent, session: session, link: link,
                    changes: nil, fromBox: false)
        case .promptHasText, .unreachable:
            break
        }
        return outcome
    }

    /// Words the engine should expect in `tab`: the files this chat changed first, then the project's own, with the
    /// agents' names and developer words (`Vocabulary.coding`). Only names, never what was said.
    func talkVocabulary(for tab: TabItem) -> [String] {
        let changed = Array(Set(ui.chats.session(for: tab, in: model.tabs).codeFiles.values)).sorted()
            .map { ($0 as NSString).lastPathComponent }
        let folder = model.launches[tab.id]?.workingFolder ?? model.projects.first { $0.id == tab.projectID }?.folder
        let files = folder.flatMap { ProjectFiles.shared.entries(for: $0) {} }?.filter { !$0.folder }.map(\.name) ?? []
        return Vocabulary.coding(changed + files)
    }
}
