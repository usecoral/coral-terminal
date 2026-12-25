import AppKit
import TerminalKit

/// One message from Chat's box on its way into a tab's agent (T5.7). With images it goes in three steps, since an
/// agent takes an image only as a path pasted alone and loads it a moment later:
///
/// 1. One paste of the images' paths, escaped, a space between them and nothing else. Only while the session
///    host says the agent is the terminal's foreground process: a path is never pasted onto a shell's line.
/// 2. A wait until the agent shows that many new placeholders ("[Image #3]") at the bottom of its screen, where
///    its input box is, and, in Claude Code, has written its own copies of them. Looked for every 100 ms for up to
///    10 s. When they don't come, nothing more is typed: the words go back into the box and a toast says so.
/// 3. The text, typed as Chat always types it (`AgentLink.type`, which ends it with Return); with no text, Return
///    alone. Before either, the agent is checked once more to have no dialog up (the wait was long enough for one
///    to appear, and Return would answer it) and to be in front still.
///
/// Everything it touches is in `Seams`, so tests run it without a window, a terminal or a clock.
@MainActor
enum MessageSend {
    struct Message: Equatable, Sendable {
        var text: String
        var images: [PastedImage] = []
        /// The person's versions of emails and messages the agent wrote (Figma CC6), typed in front of `text`. Never put
        /// back into the box with it: they wait as chips there.
        var edited: [DraftEdits.Waiting] = []

        /// Everything the agent is typed.
        var typed: String { (edited.map(\.draft.forAgent) + [text]).filter { !$0.isEmpty }.joined(separator: "\n\n") }
        /// The agents mentioned in it (T5.24): allowed as it goes in.
        var mentions: [AgentMention] = []

        /// Whether there are words to type, as the session host reads them: not only space and line breaks.
        var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// What a send needs of the window and the tab's terminal.
    struct Seams {
        /// Waits until the agent can take a message (its prompt is drawn, no dialog in its place), or says why not.
        var ready: @MainActor () async -> Readiness
        /// Whether the session host says the agent is the terminal's foreground process now: what it checks
        /// itself before it types a message. A paste and a lone Return don't go through the host, so they ask.
        var inFront: @MainActor () -> Bool
        /// The tab's screen now; nil once its terminal is gone.
        var screen: @MainActor () -> String?
        /// The images' paths are about to go in: what the agent already has is noted (`PastedImageStore.handed`).
        /// `shown`: the placeholders at the bottom of the screen now.
        var handing: @MainActor ([PastedImage], _ shown: Int) async -> Void
        /// Pastes text into the tab's terminal as ⌘V of it would (`SurfaceView.pasteGuarded`, the route ⌘V of an
        /// image takes in the Terminal face). False with no terminal to paste into.
        var paste: @MainActor (String) -> Bool
        /// The images' paths went in: the agent's own copies are looked for, which say their numbers.
        var pasted: @MainActor ([PastedImage]) -> Void
        /// Whether the agent has made its own copies of the images just pasted (Claude Code writes one file each).
        /// True for an agent that keeps none.
        var arrived: @MainActor ([PastedImage]) async -> Bool
        var sleep: @MainActor (Duration) async -> Void
        /// Types the text into the agent as one message and ends it with Return (`AgentLink.type`).
        var type: @MainActor (String) async -> AgentLink.TypeResult
        /// Return alone, for a message that is only images. False with no terminal.
        var pressReturn: @MainActor () -> Bool
    }

    enum Outcome: Equatable, Sendable {
        case sent
        /// It didn't go out. `imagesIn`: its images are in the agent's own box already, so only the words come back.
        case failed(Failure, imagesIn: Bool)
        /// Written, but the session host never said it went in: sending it again could send it twice.
        case unconfirmed
        /// Nothing in it to send (the host found only control characters): dropped, and the next message goes.
        case nothing
        /// The tab closed while the message waited: nothing more is done or said.
        case stopped
    }

    enum Failure: Equatable, Sendable {
        /// The agent shows a screen of its own that Return would answer.
        case notReady
        /// No message box was seen, and no dialog either: the terminal couldn't be read, or shows something else.
        case notSeen
        case unreachable
        /// The agent isn't the terminal's foreground process.
        case notRunning
        /// The session host still has the window's own input to write.
        case busy
        case tooLong
        /// The paths went in, but the agent never showed the images.
        case imagesNotShown
    }

    /// How often the agent is looked at while waiting for the images, and how many times: 10 s in all.
    nonisolated static let pollEvery: Duration = .milliseconds(100)
    nonisolated static let polls = 100
    /// The rows at the bottom of the screen where placeholders count: the agent's input box. Before the paste a
    /// few rows fewer are counted than after, since the box may grow by a row or two and push an older
    /// placeholder out of the count.
    nonisolated static let boxRows = 14
    nonisolated static let boxRowsBefore = 10

    /// What the wait for the agent's message box came to.
    enum Readiness: Equatable, Sendable {
        case ready
        /// A dialog, a list or a turn that Return must not touch.
        case ownScreen
        /// No message box and no dialog: no terminal to read, a blank one, or other words.
        case notSeen

        var failure: Failure? {
            switch self {
            case .ready: nil
            case .ownScreen: .notReady
            case .notSeen: .notSeen
            }
        }
    }

    /// One look at the tab for `waitReady`.
    enum Look: Equatable, Sendable {
        case closed
        case noTerminal
        case screen(String)
    }

    /// How many times the agent is looked at for its message box, `pollEvery` apart: 3 s in all.
    nonisolated static let readyPolls = 30

    /// Waits until the agent can take a message. After a relaunch a tab that shows Chat has no terminal yet, only a
    /// session the host still runs: `open` makes it, once, and says whether it did.
    ///
    /// A new terminal is blank until the host's output is on it, and a blank screen says nothing about a dialog
    /// (`ChatLive.ready` takes it for ready once a hook was heard): it never counts, and the first look with words may
    /// catch them half drawn, so the one after it decides.
    static func waitReady(_ kind: AgentKind, open: () -> Bool, look: () -> Look, started: () -> Bool,
                          sleep: (Duration) async -> Void) async -> Readiness {
        var drawn = !open()
        var last = Readiness.notSeen
        for _ in 0..<readyPolls {
            switch look() {
            case .closed: return .notSeen
            case .noTerminal:
                drawn = false
                last = .notSeen
            case .screen(let screen):
                if screen.allSatisfy(\.isWhitespace) {
                    drawn = false
                    last = .notSeen
                } else if !drawn {
                    drawn = true
                } else if ChatLive.ready(kind, screen: screen, started: started()) {
                    return .ready
                } else {
                    last = ChatLive.ownScreen(kind, screen: screen) ? .ownScreen : .notSeen
                }
            }
            await sleep(pollEvery)
        }
        return last
    }

    static func deliver(_ message: Message, kind: AgentKind, seams: Seams) async -> Outcome {
        if let failure = await seams.ready().failure { return .failed(failure, imagesIn: false) }
        // pi shows no mark for a pasted image: its paths go in the message, and pi's own read tool opens them.
        if kind == .pi, !message.images.isEmpty {
            guard let text = piText(Message(text: message.typed, images: message.images)) else { return .failed(.unreachable, imagesIn: false) }
            return await deliver(Message(text: text), kind: kind, seams: seams)
        }
        var imagesIn = false
        if !message.images.isEmpty {
            guard seams.inFront() else { return .failed(.notRunning, imagesIn: false) }
            guard let paths = ImagePaste.text(forPaths: message.images.map(\.file.path)), let before = seams.screen()
            else { return .failed(.unreachable, imagesIn: false) }
            await seams.handing(message.images, SentImages.placeholders(atBottomOf: before))
            // Noting what the agent has took a moment off the main actor: it must be in front still.
            guard seams.inFront() else { return .failed(.notRunning, imagesIn: false) }
            guard seams.paste(paths) else { return .failed(.unreachable, imagesIn: false) }
            imagesIn = true
            seams.pasted(message.images)
            let wanted = placeholders(atBottomOf: before, rows: boxRowsBefore, kind: kind) + message.images.count
            var shown = false
            for _ in 0..<polls {
                await seams.sleep(pollEvery)
                guard let screen = seams.screen() else { return .failed(.unreachable, imagesIn: true) }
                if placeholders(atBottomOf: screen, rows: boxRows, kind: kind) >= wanted, await seams.arrived(message.images) {
                    shown = true
                    break
                }
            }
            // The images never showed: typing on would put the words right after the paths, or send without them.
            guard shown else { return .failed(.imagesNotShown, imagesIn: true) }
            // The agent may have put up a dialog meanwhile (it asks to run a tool): Return must never answer it.
            if let failure = await seams.ready().failure { return .failed(failure, imagesIn: true) }
        }
        guard message.hasText else { return returnAlone(imagesIn, seams) }
        switch await seams.type(message.typed) {
        case .answered(.typed): return .sent
        // No agent took the paste (its paths lie on a shell's line at most): the images come back too.
        case .answered(.notRunning): return .failed(.notRunning, imagesIn: false)
        case .answered(.noSession): return .failed(.unreachable, imagesIn: imagesIn)
        case .answered(.busy): return .failed(.busy, imagesIn: imagesIn)
        case .answered(.tooLong): return .failed(.tooLong, imagesIn: imagesIn)
        // Nothing in it the host types (control characters only): the images still go, with Return.
        case .answered(.empty): return imagesIn ? returnAlone(true, seams) : .nothing
        case .notSent: return .failed(.unreachable, imagesIn: imagesIn)
        case .unconfirmed: return .unconfirmed
        }
    }

    /// A message to pi with images: the words, then a line naming each image's file for pi to read. Nil when a path
    /// can't go in a message (a control character in it).
    nonisolated static func piText(_ message: Message) -> String? {
        let paths = message.images.map(\.file.path)
        guard !paths.isEmpty, !paths.contains(where: { path in
            path.unicodeScalars.contains { $0.properties.generalCategory == .control }
        }) else { return paths.isEmpty ? message.text : nil }
        let list = (paths.count == 1 ? "Image: " : "Images: ") + paths.joined(separator: ", ")
        return message.hasText ? message.text + "\n\n" + list : list
    }

    /// Return alone sends what the paste put in the agent's box. It goes in as a key, past the session host's own
    /// check, so the host's word that the agent is in front is asked right before.
    private static func returnAlone(_ imagesIn: Bool, _ seams: Seams) -> Outcome {
        guard imagesIn else { return .nothing }
        guard seams.inFront() else { return .failed(.notRunning, imagesIn: false) }
        return seams.pressReturn() ? .sent : .failed(.unreachable, imagesIn: true)
    }

    /// How long the placeholders may show without any sign of Claude Code's own image folder before the wait for
    /// its copies is given up: it then keeps its temporary files where Coral doesn't look, and none will come.
    nonisolated static let folderPatience: Duration = .seconds(3)

    /// Whether Claude Code has made its own copies of a paste of `count` images: that many `new` numbered files
    /// since the paste. Where Coral sees no image folder for the session at all (`folderSeen`), there is nothing
    /// to wait for once the placeholders have shown for `folderPatience`.
    nonisolated static func copiesArrived(new: Int, count: Int, folderSeen: Bool, shownFor: Duration) -> Bool {
        new >= count || (!folderSeen && shownFor >= folderPatience)
    }

    /// How many image placeholders `screen` shows, in the form `kind` prints them: Claude Code and Codex
    /// "[Image #3]", OpenCode "[Image 3]", Copilot "[image: shot.png]", agy one line for all it holds,
    /// "📎 2 media attached" (once sent it reads "📎 2 image(s)", which doesn't count). 0 for pi and a Terminal.
    nonisolated static func placeholders(in screen: String, kind: AgentKind) -> Int {
        switch kind {
        case .claudeCode, .codex: screen.matches(of: #/\[Image #[1-9][0-9]{0,8}\]/#).count
        case .openCode: screen.matches(of: #/\[Image [1-9][0-9]{0,8}\]/#).count
        case .copilot: screen.matches(of: #/\[image: [^\]\n]+\]/#).count
        case .antigravity: screen.matches(of: #/📎 ([1-9][0-9]{0,3}) media attached/#).reduce(0) { $0 + (Int($1.1) ?? 0) }
        // pi's placeholder form isn't measured yet: Coral sees none and doesn't wait on one.
        case .pi, .shell: 0
        }
    }

    /// The same in the bottom `rows` of the screen only, where the agent's input box is: a placeholder printed
    /// higher up (the agent's own output, an earlier message) says nothing about what was just pasted.
    nonisolated static func placeholders(atBottomOf screen: String, rows: Int, kind: AgentKind) -> Int {
        placeholders(in: SentImages.bottom(of: screen, rows: rows), kind: kind)
    }

    /// What goes back into the message box for messages that didn't go out, oldest first: their words a blank line
    /// apart, and their images. A message whose images are in the agent's box already gives only its words.
    nonisolated static func returned(_ messages: [(message: Message, imagesIn: Bool)]) -> Message {
        // Coral's note about a mention is put on again when it is sent again.
        Message(text: messages.map { AgentMention.withoutNote($0.message.text) }.filter { !$0.isEmpty }.joined(separator: "\n\n"),
                images: messages.flatMap { $0.imagesIn ? [] : $0.message.images },
                mentions: messages.flatMap(\.message.mentions))
    }
}

/// The messages on their way from a window's message boxes into its agents: a line per tab. A message sent while
/// an earlier one is still going in (it waits for its images' placeholders) goes behind it, so two never mix in
/// the agent's box and they arrive in the order they were sent. When one doesn't go out, those behind it don't
/// either: they are handed back with it, in order.
@MainActor
final class SendLine {
    typealias Message = MessageSend.Message
    typealias Deliver = @MainActor (Message) async -> MessageSend.Outcome
    /// A message's end. `behind`: the messages that waited behind one that didn't go out and now won't either.
    typealias Finish = @MainActor (Message, MessageSend.Outcome, _ behind: [Message]) -> Void

    private struct Entry {
        let message: Message
        let deliver: Deliver
        let finish: Finish
    }

    private var waiting: [String: [Entry]] = [:]
    private var running: Set<String> = []

    /// Whether a message of the tab is still going in or waiting to.
    func isBusy(_ tab: String) -> Bool { running.contains(tab) }

    /// Whether a message waits behind the one going in.
    func isWaiting(_ tab: String) -> Bool { waiting[tab]?.isEmpty == false }

    /// Puts `message` at the end of the tab's line. `deliver` sends it once every message before it went out;
    /// `finish` hears how it ended.
    func add(_ message: Message, tab: String, deliver: @escaping Deliver, finish: @escaping Finish) {
        waiting[tab, default: []].append(Entry(message: message, deliver: deliver, finish: finish))
        guard running.insert(tab).inserted else { return }
        Task { @MainActor in await self.run(tab) }
    }

    /// One message at a time, oldest first, until the tab's line is empty. A message with nothing in it to send
    /// lets the next one go; any other that didn't go out takes those behind it back with it.
    private func run(_ tab: String) async {
        while let next = waiting[tab]?.first {
            waiting[tab]?.removeFirst()
            let outcome = await next.deliver(next.message)
            var behind: [Message] = []
            if outcome != .sent, outcome != .nothing {
                behind = (waiting[tab] ?? []).map(\.message)
                waiting[tab] = nil
            }
            next.finish(next.message, outcome, behind)
        }
        waiting[tab] = nil
        running.remove(tab)
    }
}

// MARK: The window's side

extension WorkspaceWindowController {
    /// Whether the tab is still in this window. A closed tab has no terminal any more, and asking the surface store
    /// for one would start it again.
    func hasTab(_ tabID: String) -> Bool {
        model.tabs.contains { $0.id == tabID }
    }

    /// The tab's terminal for a send: only one that is there and alive. A send never starts a shell; it only opens
    /// the terminal of a session that still runs (`sendReady`).
    func sendSurface(_ tabID: String) -> SurfaceView? {
        hasTab(tabID) ? store.existing(tabID) : nil
    }

    /// Waits up to 3 s, looking every 100 ms, until the tab's agent can take a message: Claude Code's prompt box
    /// is drawn, and neither agent shows a dialog that Return would answer (`ChatLive`). False at once for a tab
    /// that closed. A tab reattached after a relaunch gets its terminal here if it has none yet.
    func sendReady(_ tabID: String, kind: AgentKind) async -> MessageSend.Readiness {
        await MessageSend.waitReady(
            kind,
            open: { hasTab(tabID) && store.openReattached(tabID) },
            look: {
                guard hasTab(tabID) else { return .closed }
                return sendSurface(tabID)?.viewportText().map { .screen($0) } ?? .noTerminal
            },
            started: { model.hasHostState(of: tabID) },
            sleep: { try? await Task.sleep(for: $0) })
    }

    /// What `MessageSend` needs of this window for `tab`, whose agent is `agent`: its terminal's screen, paste
    /// and Return, the session host's word on who is in front, and Claude Code's own image files. `type` is the
    /// session host's typing, as Chat always used it.
    func sendSeams(_ tab: TabItem, kind: AgentKind, agent: HookAgent,
                   type: @escaping @MainActor (String) async -> AgentLink.TypeResult) -> MessageSend.Seams {
        let id = tab.id
        /// Claude Code's image files as they were just before the paste, and when its placeholders first showed,
        /// for `arrived`.
        @MainActor final class Before {
            var present: Set<Int> = []
            var shown: ContinuousClock.Instant?
        }
        let before = Before()
        return MessageSend.Seams(
            ready: { [weak self] in await self?.sendReady(id, kind: kind) ?? .notSeen },
            inFront: { [weak self] in self?.typedAgents.inFront[id] == agent },
            screen: { [weak self] in self?.sendSurface(id)?.viewportText() },
            handing: { [weak self] images, shown in
                guard let self else { return }
                if let session = self.claudeSession(of: id) {
                    before.present = await Task.detached(priority: .userInitiated) {
                        ClaudeImageFiles().numbers(session: session)
                    }.value
                }
                self.ui.images.handed(images, present: before.present, placeholders: shown)
            },
            paste: { [weak self] text in
                guard let surface = self?.sendSurface(id) else { return false }
                surface.pasteGuarded(text)
                return true
            },
            pasted: { [weak self] _ in self?.imagePathPasted(in: id) },
            arrived: { [weak self] images in
                guard let self, let session = self.claudeSession(of: id) else { return true }
                let present = before.present
                let shown = before.shown ?? .now
                before.shown = shown
                let (new, folder) = await Task.detached(priority: .userInitiated) {
                    let files = ClaudeImageFiles()
                    return (files.numbers(session: session).subtracting(present).count, files.hasFolder(session: session))
                }.value
                return MessageSend.copiesArrived(new: new, count: images.count, folderSeen: folder,
                                                 shownFor: ContinuousClock.now - shown)
            },
            sleep: { try? await Task.sleep(for: $0) },
            type: type,
            pressReturn: { [weak self] in
                guard let surface = self?.sendSurface(id) else { return false }
                // An empty line typed: Return alone, as a key.
                surface.typeLine("")
                return true
            })
    }

    /// The images a message typed into `tab` takes with it though they aren't its own: pasted into the terminal
    /// there and still on its screen now, as the Return rule reads it. Asked just before the message goes in.
    func imagesRidingAlong(in tab: String) -> [PastedImage] {
        guard returnSendsImages(in: tab),
              !ui.imagesWaitingForReturn(in: tab, decides: true).isEmpty,
              let screen = sendSurface(tab)?.viewportText() else { return [] }
        return ui.imagesSentByReturn(in: tab, screen: screen, decides: true)
    }

    /// A message's end (`SendLine`): one that didn't go out comes back into the box with a toast, and with it
    /// those that waited behind it, in order. Images that reached the agent's own box stay there.
    func sendEnded(_ tab: TabItem, _ message: MessageSend.Message, _ outcome: MessageSend.Outcome,
                   behind: [MessageSend.Message]) {
        for one in [message] + behind {
            DraftEdits.shared.rideEnded(one.edited, landed: one == message && (outcome == .sent || outcome == .unconfirmed))
        }
        let toast: String
        var back = behind.map { (message: $0, imagesIn: false) }
        switch outcome {
        case .sent:
            // They went out with the message, after the agent showed them: the inspector lists them now.
            ui.images.markSent(message.images)
            return
        case .stopped, .nothing:
            return
        case .unconfirmed:
            // It may have gone in: putting it back could send it twice.
            toast = "Coral couldn't confirm it went in. Check before sending again."
        case .failed(let failure, let imagesIn):
            back.insert((message, imagesIn), at: 0)
            toast = switch failure {
            case .notReady:
                // agy and pi take a message only while idle (`ChatLive.antigravityReady`, `piReady`).
                (tab.kind == .antigravity || tab.kind == .pi) && sendSurface(tab.id)?.viewportText()
                    .map({ ChatLive.working(tab.kind, screen: $0) }) == true
                    ? "\(tab.shortName) is working. Send again when it stops."
                    : "\(tab.shortName) has its own screen open. Answer it in Terminal."
            case .notSeen: "Couldn't see \(tab.shortName)'s message box. Look in Terminal."
            case .notRunning: "\(tab.shortName) isn't running in this tab."
            case .busy: "\(tab.shortName) is still reading what you typed. Send again in a moment."
            case .tooLong: "That message is too long to send."
            case .unreachable: "Couldn't reach \(tab.shortName). Your message is still here."
            case .imagesNotShown: "The image didn't go in. Look in Terminal."
            }
        }
        let returned = MessageSend.returned(back)
        ui.chats.mentions.put(returned.mentions, in: tab.id)
        if !returned.text.isEmpty { ui.restoreComposer(tab.id, text: returned.text) }
        ui.chats.draftImages.restore(returned.images, tab: tab.id, store: ui.images)
        actions.showToast(Toast(text: toast))
    }
}
