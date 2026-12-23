import CoralHistory
import Foundation

/// The window's side of the model and effort in Chat's message box.
extension WorkspaceWindowController {
    /// Puts the change in the tab's line of messages, so one sent right after waits behind it, and one that fails
    /// holds nothing back. `done` hears how it ended.
    func changeModel(_ tab: TabItem, _ change: ModelChange, done: @escaping @MainActor (ModelSwitch.Outcome) -> Void) {
        ui.chats.sends.personSending(tab.id)
        var outcome = ModelSwitch.Outcome.failed
        sends.add(MessageSend.Message(text: ""), tab: tab.id) { [weak self] _ in
            if let self { outcome = await self.runModelChange(tab, change) }
            return .nothing
        } finish: { [weak self] _, _, _ in
            guard let self else { return }
            // A message of theirs waiting behind the change is still on its way: no mod's goes in before it.
            if !self.sends.isWaiting(tab.id) { self.ui.chats.sends.personSendEnded(tab.id, sent: false, at: Date()) }
            guard self.hasTab(tab.id) else { return }
            switch outcome {
            case .done(let now):
                self.ui.chats.holdModel(now, tab: tab.id)
                if case .model(let option) = change.to { self.keepModel(option.id, tab: tab, forNewChats: change.forNewChats) }
                self.ui.announce([now.name, now.effort.map { "\(Effort.name($0)) effort" }].compactMap { $0 }.joined(separator: ", "))
            case .asks: self.ui.modelAsks[tab.id] = change
            case .busy: self.actions.showToast(Toast(text: "\(tab.agentName) is busy. Change it when it stops."))
            case .draft:
                self.actions.showToast(Toast(text: "\(tab.agentName)'s own prompt has unsent text. Clear it in Terminal first."))
            case .failed: self.actions.showToast(Toast(text: "Couldn't change it. \(tab.agentName) stays as it was."))
            case .unsure: self.actions.showToast(Toast(text: "\(tab.agentName) didn't confirm the change. Check in Terminal."))
            }
            done(outcome)
        }
    }

    /// The tab starts on the picked model again when it is restored, reopened or handed off; with `forNewChats` Coral's
    /// own starts take it too, not only the agent's.
    private func keepModel(_ id: String, tab: TabItem, forNewChats: Bool) {
        guard var launch = model.launches[tab.id], launch.kind == tab.kind else { return }
        launch.model = id
        actions.setLaunch(launch, for: tab.id)
        guard forNewChats else { return }
        starter.lastStarts.record(kind: tab.kind, model: id, started: false,
                                  projectFolder: model.projects.first { $0.id == tab.projectID }?.folder)
    }

    private func runModelChange(_ tab: TabItem, _ change: ModelChange) async -> ModelSwitch.Outcome {
        guard let item = model.tabs.first(where: { $0.id == tab.id }), let launch = model.launches[tab.id],
              launch.kind == tab.kind, ChatLive.allows(launch, linked: chatLinked(tab.id)),
              let agent = ChatLive.hookAgent(launch.kind), let session = store.session(of: tab.id),
              let link = AgentLink.forSession(session), let name = item.model else { return .failed }
        // A message sent just before this one started a turn.
        guard item.status != .working, item.status != .needsYou, let screen = sendSurface(tab.id)?.activeText(),
              !ChatLive.working(launch.kind, screen: screen) else { return .busy }
        let seams = ModelSwitch.Seams(
            screen: { [weak self] in self?.sendSurface(tab.id)?.activeText() },
            type: { text in
                MCPCards.shared.willType(text, tab: tab.id)
                return await link.type(session: session, agent: agent, text: text) == .answered(.typed)
            },
            press: { [weak self] key in
                // The session host typed the command into this agent a moment ago. Just after Coral opens it may not have
                // said who is in front yet; once it has, it must still be this agent.
                guard let self, self.typedAgents.mayBeInFront(agent, tab: tab.id), let surface = self.sendSurface(tab.id) else { return false }
                surface.press(key)
                return true
            },
            sleep: { try? await Task.sleep(for: $0) })
        if !ChatLive.inputEmpty(launch.kind, screen: screen), await !ModelSwitch.onlySuggests(launch.kind, seams: seams) {
            return ChatLive.ready(launch.kind, screen: screen, started: true) ? .draft : .busy
        }
        return await ModelSwitch.run(change, kind: launch.kind, now: SessionModel(name: name, effort: item.effort), seams: seams)
    }
}
