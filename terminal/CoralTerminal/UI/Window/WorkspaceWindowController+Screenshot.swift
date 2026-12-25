import AppKit
import TerminalKit

extension WorkspaceWindowController {
    /// The Screenshot card's Send (T5.21 phase 4, Figma LP9): its own message, the note as its words, the picture as
    /// the agent's own pasted image, as Mark's Send goes (`sendPreviewMarks`). Nil when it went; else why not, and
    /// the card stays with everything in it.
    func sendScreenshot(_ png: Data, note: String, source: String?, to tab: TabItem) -> String? {
        let target: PreviewSendTarget
        switch previewSendTarget(tab) {
        case .success(let found): target = found
        case .failure(let problem): return problem.words + " Or press Add to message."
        }
        guard let image = try? ui.images.save(png, tab: tab.id) else { return "Couldn't keep the screenshot. Try Save." }
        let text = note.isEmpty ? Self.screenshotWords(source: source) : note
        sendNow(tab, text: text, images: [image], launch: target.launch, agent: target.agent, session: target.session,
                link: target.link, changes: nil, fromBox: false)
        ui.showToast(Toast(text: "Screenshot sent to \(tab.shortName)", tabID: tab.id))
        return nil
    }

    /// A Send with no note still says what the picture is.
    static func screenshotWords(source: String?) -> String {
        guard let source, !source.isEmpty else { return "A screenshot." }
        return "A screenshot of \(source)."
    }

    /// The Screenshot card's Add to message (Figma LP10): the picture waits in the agent's message with the note,
    /// nothing sent until the person sends it. In Chat, a chip in the box (Undo takes both back); in Terminal, in
    /// the agent's own prompt as a ⌘V of an image puts it there ("[Image #1]" in Claude Code). Nil when it went in.
    func addScreenshot(_ png: Data, note: String, to tab: TabItem) -> String? {
        guard let now = model.tabs.first(where: { $0.id == tab.id }), model.launches[tab.id] != nil else {
            return "Couldn't reach \(tab.shortName) from here"
        }
        if ui.face(for: now) == .chat {
            guard let image = ui.chats.draftImages.add(png, tab: tab.id, store: ui.images) else {
                return "Couldn't keep the screenshot. Try Save."
            }
            if !note.isEmpty { ui.restoreComposer(tab.id, text: note) }
            let toast = Toast(text: "Screenshot in \(tab.shortName)'s message", action: "Undo", tabID: tab.id)
            ui.showToast(toast) { [weak self] in
                guard let self else { return }
                self.ui.chats.draftImages.remove(image, store: self.ui.images)
                if !note.isEmpty { self.ui.takeBackComposer(tab.id, text: note) }
                self.ui.announce("Screenshot taken back")
            }
            ui.announce("Screenshot added to \(tab.shortName)'s message")
            return nil
        }
        // In the terminal an ask's list would take the words as its answer.
        if now.status == .needsYou { return "\(tab.shortName) is asking you something. Answer it first." }
        guard let surface = sendSurface(tab.id) else { return "Couldn't reach \(tab.shortName) from here" }
        guard let image = try? ui.images.save(png, tab: tab.id) else { return "Couldn't keep the screenshot. Try Save." }
        guard surface.pasteScreenshot(image, note: note, in: tab.id) else {
            ui.images.remove(image)
            return "Couldn't reach \(tab.shortName) from here"
        }
        ui.showToast(Toast(text: "Screenshot in \(tab.shortName)'s prompt", tabID: tab.id))
        ui.announce("Screenshot added to \(tab.shortName)'s prompt")
        return nil
    }
}
