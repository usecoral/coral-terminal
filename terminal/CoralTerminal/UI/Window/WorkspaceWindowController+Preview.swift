import AppKit
import TerminalKit

extension WorkspaceWindowController {
    /// Running servers' Preview (T5.21): the server's page beside the tab that runs it. A server started outside
    /// Coral's tabs opens beside the open tab when that tab is in the server's project, else beside the project's
    /// first agent. False when there is no page or no tab to show it by.
    func previewServer(_ id: String) -> Bool {
        guard let server = TopBar.serverGroups(model: model, ui: ui).lazy.flatMap(\.servers).first(where: { $0.id == id }),
              !server.stopped, let port = server.portNumber, let url = ServerWatch.url(port) else { return false }
        let project = server.projectID ?? model.tabs.first(where: { $0.id == server.tabID })?.projectID
        let tab: TabItem?
        if let own = model.tabs.first(where: { $0.id == server.tabID }) {
            tab = own
        } else if let open = model.selectedTab, open.projectID == project {
            tab = open
        } else {
            tab = model.tabs.first { $0.projectID == project && $0.isAgent } ?? model.tabs.first { $0.projectID == project }
        }
        guard let tab else {
            ui.showToast(Toast(text: "Open a tab in its project to preview \(server.port) there"))
            return false
        }
        if model.selectedTabID != tab.id { actions.perform(.tabFocus(tab.id)) }
        ui.showPreview(url, project: tab.projectID, for: tab)
        return true
    }

    /// Mark's Send (T5.21 phase 2): its own message, apart from anything in Chat's box, sent as Chat sends one, so every
    /// agent Chat reaches takes the pictures as its own pasted images. Nil when it went; else why not, and nothing
    /// was sent (the marks stay drafts). Only while the agent waits: a message with pictures can't wait in a queue.
    func sendPreviewMarks(_ marks: [PreviewMark], url: URL, tab: TabItem) -> String? {
        let target: PreviewSendTarget
        switch previewSendTarget(tab) {
        case .success(let found): target = found
        case .failure(let problem): return problem.words
        }
        // A picture that can't be saved goes as no picture: the message then says that mark has none.
        var sent = marks
        var images: [PastedImage] = []
        for index in sent.indices {
            guard let data = sent[index].image, let image = try? ui.images.save(data, tab: tab.id) else {
                sent[index].image = nil
                continue
            }
            images.append(image)
        }
        sendNow(tab, text: PreviewMarkMessage.text(sent, url: url), images: images, launch: target.launch, agent: target.agent,
                session: target.session, link: target.link, changes: nil, fromBox: false)
        return nil
    }

    /// The Network and Console drawer's Copy and Send (T5.21 phase 3): the project's .env values, tokens and keys
    /// come out first (`PreviewScrub`), then the text goes onto the clipboard or to the tab's agent as its own message.
    func previewLogOut(_ make: @escaping PreviewDrawerActions.Make, send: Bool, tab: TabItem) {
        var roots: [String] = []
        if let folder = model.launches[tab.id]?.workingFolder { roots.append(folder) }
        if let folder = model.projects.first(where: { $0.id == tab.projectID })?.folder, !roots.contains(folder) { roots.append(folder) }
        Task { @MainActor [weak self] in
            let env = await PreviewSecrets.shared.values(roots)
            guard let self else { return }
            let clean = make { PreviewScrub.scrub($0, env: env) }
            guard send else {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(clean, forType: .string)
                self.ui.showToast(Toast(text: "Copied"))
                return
            }
            switch self.previewSendTarget(tab) {
            case .failure(let problem):
                self.ui.showToast(Toast(text: problem.words))
            case .success(let target):
                self.sendNow(tab, text: clean, images: [], launch: target.launch, agent: target.agent, session: target.session,
                             link: target.link, changes: nil, fromBox: false)
            }
        }
    }

    struct PreviewSendTarget {
        var launch: TabLaunch
        var agent: HookAgent
        var session: UUID
        var link: AgentLink
    }

    struct PreviewSendProblem: Error {
        var words: String
    }

    /// Where the preview's own messages go: the tab's agent, reached as Chat reaches it, and only while it waits (a
    /// message with pictures can't wait in a queue, and one the agent gets mid-turn reads as an interruption).
    func previewSendTarget(_ tab: TabItem) -> Result<PreviewSendTarget, PreviewSendProblem> {
        guard tab.isAgent, let launch = model.launches[tab.id], ChatLive.allows(launch, linked: chatLinked(tab.id)),
              let agent = ChatLive.hookAgent(launch.kind), let session = store.session(of: tab.id),
              let link = AgentLink.forSession(session) else {
            return .failure(PreviewSendProblem(words: "Couldn't reach \(tab.agentName) from here"))
        }
        let now = model.tabs.first { $0.id == tab.id }
        if now?.status == .working { return .failure(PreviewSendProblem(words: "\(tab.agentName) is working. Send when it stops.")) }
        if now?.status == .needsYou { return .failure(PreviewSendProblem(words: "\(tab.agentName) is asking you something. Answer it first.")) }
        if ui.changes(for: tab)?.undoingTurn == true { return .failure(PreviewSendProblem(words: "Wait a moment: Coral is undoing the turn.")) }
        return .success(PreviewSendTarget(launch: launch, agent: agent, session: session, link: link))
    }
}
