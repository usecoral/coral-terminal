import CoralKit
import Foundation

/// When a pasted image counts as sent (T5.7). The inspector's Images lists only what went to the agent in a
/// message: an image still in the agent's draft, or pasted and deleted from it again, never shows there. An image
/// is sent only by a sign of that very image, never by a rule that covers all of a tab's:
///
/// - Claude Code, exactly: its session file names the images of every sent message by number
///   (`ConversationEntry.images`), and a number names one image in a session.
/// - A message sent from Chat's box: its own images, once the agent showed them and the message went in.
/// - Any other paste into a tab's terminal (a plain Terminal, Codex, OpenCode, Copilot, a Claude Code whose
///   session Coral doesn't know): by the Return that runs the line holding its path, or that sends it from a
///   program that took the path in (`sentAtReturn`).
/// - A picture read from a conversation was in a sent message by definition.
///
/// Pure, so tests pin the rules; the window's side is below.
enum SentImages {
    /// How many rows at the bottom of the screen are read for a Return: the prompt line with a path that wraps
    /// over several rows, or an agent's input box. What scrolled further up was sent or printed earlier.
    nonisolated static let bottomRows = 14

    /// The numbers of the images that `session`'s sent messages carry, among `images` (a page of a conversation):
    /// only those of that session's own file, since another file's numbers count in another session.
    nonisolated static func numbers(in images: [ConversationImage], session: String) -> Set<Int> {
        Set(images.compactMap { image in
            TranscriptImages.session(ofFile: image.file) == session ? image.number : nil
        })
    }

    /// Whether a tab going from `before` to `now` is its agent starting a turn: it rested and now works. An agent
    /// that goes on after a question (Needs you to working) is still in the turn it was in.
    nonisolated static func startsTurn(from before: AgentStatus?, to now: AgentStatus) -> Bool {
        now == .working && (before == .done || before == .idle || before == nil)
    }

    /// The bottom rows of `screen` as one line: what is read for a Return. Line breaks are taken out, since a
    /// long path (or a placeholder) wraps.
    nonisolated static func bottom(of screen: String, rows: Int = bottomRows) -> String {
        ChatLive.bottomLines(screen, count: rows).filter { !$0.isNewline }
    }

    /// How many agent placeholders the bottom of `screen` shows, in any agent's form ("[Image #1]", "[Image 1]",
    /// "[image: shot.png]", "📎 2 media attached"). Noted just before a path is pasted, and counted again at Return.
    nonisolated static func placeholders(atBottomOf screen: String, rows: Int = bottomRows) -> Int {
        let bottom = bottom(of: screen, rows: rows)
        return [AgentKind.claudeCode, .openCode, .copilot, .antigravity].reduce(0) { $0 + MessageSend.placeholders(in: bottom, kind: $1) }
    }

    /// The images Return sends, of `unsent` (pasted in the tab's terminal, not sent yet), by what `screen` shows
    /// just before the key goes in. Only its bottom rows count (`bottomRows`): the same file name printed higher
    /// up (a listing of the folder) says nothing.
    /// - One whose file name is there: the line that holds its path is about to run. The name needs no escaping.
    ///   A path the user cut into is no longer that file's, so it isn't sent.
    /// - One whose name is gone while the bottom shows more agent placeholders than it did just before that paste
    ///   (`shownAtPaste`, by image id): an agent started by hand took the path in and shows the image its own way.
    ///   An image with no count noted is never sent this way.
    nonisolated static func sentAtReturn(screen: String, unsent: [PastedImage], shownAtPaste: [String: Int]) -> Set<String> {
        guard !unsent.isEmpty else { return [] }
        let line = bottom(of: screen)
        let now = placeholders(atBottomOf: screen)
        return Set(unsent.filter { image in
            line.contains(image.file.lastPathComponent) || shownAtPaste[image.id].map { now > $0 } ?? false
        }.map(\.id))
    }
}

// MARK: The window's side

extension WorkspaceUI {
    /// The tab's conversation was read (`ChatSession`, for Chat or the inspector's This turn) and its messages
    /// carry `found`. In a Claude Code tab the numbers among them say which of the tab's images were sent.
    func imagesInMessages(_ found: [ConversationImage], tab: String) {
        guard let session = claudeSession(tab) else { return }
        let numbers = SentImages.numbers(in: found, session: session)
        guard !numbers.isEmpty else { return }
        // An image may not know its number yet: Claude Code's own copies say it (at most once a second).
        refreshImages(for: tab)
        images.markSent(tab: tab, numbers: numbers, session: session)
    }

    /// Whether a new state of the tab's agent is a reason to read its conversation for sent images, and whether
    /// once more a moment later (a turn just started, and its message may not be in the file yet). Only where
    /// Claude Code runs with a session Coral knows, and only while the tab has an image that isn't sent yet. No
    /// other agent's state sends anything.
    func readsConversationForImages(_ status: AgentStatus, after before: AgentStatus?, tab: String) -> (read: Bool, again: Bool) {
        guard claudeSession(tab) != nil, images.images(for: tab).contains(where: { !$0.sent }) else { return (false, false) }
        return (true, SentImages.startsTurn(from: before, to: status))
    }

    /// The images a Return in the tab's terminal may send: pasted into the terminal there (their path was handed
    /// over) and not sent yet, but for what waits in Chat's message box. `decides`: evaluated only when there is
    /// such an image (`returnSendsImages`).
    func imagesWaitingForReturn(in tab: String, decides: @autoclosure () -> Bool) -> [PastedImage] {
        let unsent = images.images(for: tab).filter { !$0.sent && PastedImageStore.isPaste($0) && !images.waiting.contains($0.id) }
        guard !unsent.isEmpty, decides() else { return [] }
        return unsent
    }

    /// The images the Return rule sends for `screen` as it is now, among those waiting in `tab`.
    func imagesSentByReturn(in tab: String, screen: String, decides: @autoclosure () -> Bool) -> [PastedImage] {
        let waiting = imagesWaitingForReturn(in: tab, decides: decides())
        guard !waiting.isEmpty else { return [] }
        let shown = Dictionary(uniqueKeysWithValues: waiting.compactMap { image in
            images.handedInfo(image.id)?.placeholders.map { (image.id, $0) }
        })
        let sent = SentImages.sentAtReturn(screen: screen, unsent: waiting, shownAtPaste: shown)
        return waiting.filter { sent.contains($0.id) }
    }
}

extension WorkspaceWindowController {
    /// Whether Return in `tab`'s terminal is what sends the images pasted there: everywhere but where Claude Code
    /// runs with a session Coral knows, whose own file says it exactly.
    func returnSendsImages(in tab: String) -> Bool {
        hasTab(tab) && claudeSession(of: tab) == nil
    }

    /// A new state of the tab's agent, for its images (`WorkspaceUI.readsConversationForImages`).
    ///
    /// Claude Code's file is read by the tab's `ChatSession`. While only the Terminal face shows there may be none
    /// yet, so one is made here: it reads once now and again on every state the agent reports (`ChatStore.poke`),
    /// with no timer of its own. A turn that starts is read once more a moment later.
    func imagesHeard(_ status: AgentStatus, after before: AgentStatus?, tab: String) {
        let step = ui.readsConversationForImages(status, after: before, tab: tab)
        guard step.read, let item = model.tabs.first(where: { $0.id == tab }) else { return }
        _ = ui.chats.session(for: item, in: model.tabs)
        guard step.again else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            self?.ui.chats.poke(tab)
        }
    }
}
