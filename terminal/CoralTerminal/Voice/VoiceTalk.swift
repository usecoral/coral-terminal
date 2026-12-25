import AppKit
import CoralSpeech
import Observation

/// Talk to your agents (docs/46 §16, Figma V1): hold Right ⌥ alone, or click the composer's mic, and talk; letting go
/// sends. In Chat the words go through the message box's own send, so a busy agent queues them like typed words; in
/// a Terminal tab they go in as one bracketed paste and a Return while the agent is in front, or wait in the same
/// queue. Never into a plain shell. Esc while talking drops the words.
///
/// A talk belongs to one place: its window (with the keys), its tab and that tab's face, with nothing of the window's
/// own over it. Leaving it (another tab, another of Coral's windows, an overlay, another app) drops the talk, so the
/// microphone never stays on behind the person's back.
///
/// Settings › General › Talking: which microphone, whether the key listens, and Send when I stop (off: the words wait
/// in the box, or in a Terminal tab's pill until ↵). Nothing here logs what was said.
@MainActor @Observable
final class VoiceTalk {
    static let shared = VoiceTalk()

    enum Mode: Equatable, Sendable {
        /// Right ⌥ held: letting go sends.
        case hold
        /// The mic clicked: a second click, or Return, sends.
        case click
    }

    /// Where a talk, or words waiting in a Terminal tab's pill, belong.
    struct Place {
        weak var window: WorkspaceWindowController?
        let tabID: String
        /// The tab open in the window when it started (a block's box may talk into another tab).
        let openTab: String?
        let face: TabFace
        let agentName: String
    }

    /// Who is talking now, into which place.
    struct Listening {
        let place: Place
        let mode: Mode
        /// The microphone's owner for this talk alone (`VoiceInput.owner`): two talks in one tab never touch each
        /// other's session.
        let owner: String
        var tabID: String { place.tabID }
        var face: TabFace { place.face }
    }

    /// A Terminal tab's words after the key was let go with Send when I stop off: they wait in the pill until ↵
    /// sends them through the checked path, or Esc (or typing into the terminal) drops them.
    struct Held {
        let place: Place
        let words: String
        var tabID: String { place.tabID }
    }

    /// Where the words go when talking ends. Pure (`destination`).
    enum Destination: Equatable, Sendable {
        /// Nothing heard: back to idle, quietly.
        case nothing
        /// Sent from the Chat box as if typed.
        case sendInChat
        /// Put in the Chat box for the person to send (Send when I stop off).
        case draftInChat
        /// Typed into the tab's agent with a Return, or queued while it works.
        case typeIntoAgent
        /// Kept in the Terminal tab's pill until ↵ (Send when I stop off).
        case holdInPill
        /// A plain shell: spoken words never go into one.
        case noAgent
    }

    /// What a key does while a talk or held words are around. Pure (`keyAction`).
    enum KeyAction: Equatable, Sendable {
        case pass, cancel, end, sendHeld, dropHeld
        /// A key going to the terminal under held words: they go quietly and the key types as ever.
        case dropHeldAndPass
    }

    /// Words for the Chat box of `tabID`, taken by its `ComposerBar` in the order they were said.
    struct Delivery: Equatable {
        let id = UUID()
        let tabID: String
        let words: String
        var send: Bool
    }

    private(set) var listening: Listening?
    private(set) var held: Held?
    /// Words waiting for a Chat box, oldest first.
    private(set) var deliveries: [Delivery] = []

    @ObservationIgnored let input: VoiceInput
    @ObservationIgnored private let keys = TalkKeyMonitor()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// The microphone starting: an end or a cancel waits for it, so a quick release never leaves it on.
    @ObservationIgnored private var startTask: Task<Bool, Never>?
    /// The last talk's end, still taking its last words: the next talk starts after it, so they aren't lost.
    @ObservationIgnored private var finishing: Task<Void, Never>?
    /// Talks whose last words are still coming in: the microphone is theirs, not a leftover to turn off.
    @ObservationIgnored private var finishingCount = 0
    /// Checks the talk's place while one is going or words are held.
    @ObservationIgnored private var placeWatch: Task<Void, Never>?
    @ObservationIgnored private var prepared = false
    @ObservationIgnored private var serial = 0

    init(input: VoiceInput = .shared) {
        self.input = input
    }

    /// Whether `tabID` is being talked into now.
    func isListening(_ tabID: String) -> Bool { listening?.tabID == tabID }

    // MARK: Pure

    static func destination(words: String, face: TabFace, isAgent: Bool, sendWhenStop: Bool) -> Destination {
        guard isAgent else { return .noAgent }
        guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .nothing }
        switch face {
        case .chat: return sendWhenStop ? .sendInChat : .draftInChat
        // Typed bytes can't be taken back, so with Send when I stop off they wait in the pill, never in the
        // agent's own prompt (a paste could land in a shell if the agent quit).
        case .terminal: return sendWhenStop ? .typeIntoAgent : .holdInPill
        }
    }

    /// Whether Right ⌥ may start a talk in this tab: only where spoken words can go. A plain shell, or an agent
    /// Coral can't type into from its Terminal face, gets nothing at all (no toast, no microphone).
    static func armable(talkKeyOn: Bool, face: TabFace, isAgent: Bool, canSendSpoken: Bool) -> Bool {
        guard talkKeyOn, isAgent else { return false }
        return face == .chat || canSendSpoken
    }

    /// Whether a talk's place still stands: its window has the keys with nothing of its own over the tab, which is
    /// still there, still the one shown, in the same face.
    static func placeStands(windowKey: Bool, covered: Bool, shownTab: String?, placeOpenTab: String?, tabThere: Bool,
                            sameFace: Bool) -> Bool {
        windowKey && !covered && shownTab == placeOpenTab && tabThere && sameFace
    }

    /// Esc and Return while talking or while words are held. Only in the talk's own place (`inPlace`); anywhere
    /// else they are the window's as ever. Held words take Return only while the agent's prompt row is empty
    /// (`promptEmpty`); otherwise it goes to the terminal and the pill stays. Caps Lock, the keypad and fn don't
    /// change what a key is.
    static func keyAction(keyCode: UInt16, mods: NSEvent.ModifierFlags, talking: Mode?, holding: Bool,
                          promptEmpty: Bool, inPlace: Bool) -> KeyAction {
        guard inPlace else { return .pass }
        let mods = mods.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        let escape = keyCode == 53 && mods.isEmpty
        let enter = (keyCode == 36 || keyCode == 76) && mods.isEmpty
        if let talking {
            if escape { return .cancel }
            if talking == .click, enter { return .end }
            return .pass
        }
        guard holding else { return .pass }
        if escape { return .dropHeld }
        if enter { return promptEmpty ? .sendHeld : .pass }
        // ⌘ shortcuts go to the menus, not the terminal.
        return mods.contains(.command) ? .pass : .dropHeldAndPass
    }

    /// What the box already holds, then the spoken words, with one space between.
    static func joined(_ typed: String, _ spoken: String) -> String {
        guard !typed.isEmpty else { return spoken }
        guard let last = typed.last, !last.isWhitespace else { return typed + spoken }
        return typed + " " + spoken
    }

    /// A failure in plain words.
    static func words(for error: SpeechError) -> String {
        switch error {
        case .micDenied: "Coral Terminal can't use the microphone. Allow it in System Settings."
        case .speechDenied: "Coral Terminal can't turn speech into text. Allow Speech Recognition in System Settings."
        case .onDeviceUnavailable(let language): "Talking on this Mac doesn't support \(language) yet."
        case .dictationOff: "Turn on Dictation in System Settings › Keyboard to talk."
        case .audio(let words): words
        }
    }

    /// Where System Settings fixes `error`, if anywhere.
    static func settingsURL(for error: SpeechError) -> URL? {
        switch error {
        case .micDenied:
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        case .speechDenied:
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition")
        case .onDeviceUnavailable, .dictationOff:
            URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")
        case .audio:
            nil
        }
    }

    // MARK: The key

    /// Starts hearing Right ⌥ (the app calls it once at launch). The speech model is fetched now only when the key
    /// is on; otherwise on the first talk.
    func startKeys() {
        if TerminalSettings.shared.talkKey == .rightOption { prepare() }
        input.onFailure = { [weak self] error in self?.failed(error) }
        keys.canArm = { [weak self] in
            guard let self, self.listening == nil, NSApp.isActive, let window = Self.keyWindowController(),
                  let tab = window.talkTarget() else { return false }
            let face = window.ui.face(for: tab)
            return Self.armable(talkKeyOn: TerminalSettings.shared.talkKey == .rightOption, face: face,
                                isAgent: tab.isAgent, canSendSpoken: face == .terminal && window.canSendSpoken(to: tab))
        }
        keys.onBegin = { [weak self] in
            guard let self, let window = Self.keyWindowController(), let tab = window.talkTarget() else { return }
            self.begin(tab: tab, in: window, mode: .hold)
        }
        keys.onEnd = { [weak self] in
            guard self?.listening?.mode == .hold else { return }
            self?.end()
        }
        keys.onCancel = { [weak self] in
            guard self?.listening?.mode == .hold else { return }
            self?.cancel()
        }
        keys.onKey = { [weak self] code, mods in
            guard let self else { return false }
            guard let place = self.listening?.place ?? self.held?.place else { return false }
            let promptEmpty = self.held.flatMap { held in
                held.place.window.flatMap { window in
                    window.model.tabs.first { $0.id == held.tabID }.map(window.agentPromptEmpty)
                }
            } ?? false
            let action = Self.keyAction(keyCode: code, mods: mods, talking: self.listening?.mode,
                                        holding: self.held != nil, promptEmpty: promptEmpty,
                                        inPlace: self.stands(place))
            switch action {
            case .pass: return false
            case .cancel: self.cancel()
            case .end: self.end()
            case .sendHeld: self.sendHeld()
            case .dropHeld: self.dropHeld(announce: true)
            case .dropHeldAndPass:
                self.dropHeld(announce: false)
                return false
            }
            return true
        }
        keys.start()
        // Another app in front: a held key's release is never heard, and nobody watches a click talk. Both drop.
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.leftPlace() }
            })
        // Keys held while away were never seen let go: start clean.
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.keys.clear() }
            })
    }

    private func prepare() {
        guard !prepared else { return }
        prepared = true
        VoiceInput.prepare()
    }

    /// The workspace window with the keys; nil when another of Coral's windows (Settings) has them.
    private static func keyWindowController() -> WorkspaceWindowController? {
        WorkspaceWindowController.all.first { $0.window.isKeyWindow }
    }

    /// `place` still stands, and the person is in it (`placeStands`), with Coral in front.
    private func stands(_ place: Place) -> Bool {
        guard NSApp.isActive, let window = place.window,
              WorkspaceWindowController.all.contains(where: { $0 === window }) else { return false }
        let tab = window.model.tabs.first { $0.id == place.tabID }
        return Self.placeStands(windowKey: window.window.isKeyWindow && window.window.isVisible,
                                covered: window.talkCovered, shownTab: window.model.selectedTabID,
                                placeOpenTab: place.openTab, tabThere: tab != nil,
                                sameFace: tab.map { window.ui.face(for: $0) == place.face } ?? false)
    }

    // MARK: Talking

    /// The composer's mic: ends this tab's talk (which sends); another tab's talk is dropped and this one starts.
    func toggle(tab: TabItem, ui: WorkspaceUI) {
        if listening?.tabID == tab.id {
            end()
            return
        }
        if listening != nil { cancel() }
        guard let window = WorkspaceWindowController.all.first(where: { $0.ui === ui }) else { return }
        begin(tab: tab, in: window, mode: .click)
    }

    func begin(tab: TabItem, in window: WorkspaceWindowController, mode: Mode) {
        guard listening == nil else { return }
        let face = window.ui.face(for: tab)
        if face == .terminal {
            // The key never arms here; only a click on a mic could get this far.
            guard tab.isAgent, window.canSendSpoken(to: tab) else {
                if mode == .click {
                    window.ui.showToast(Toast(text: tab.isAgent ? "Can't send words to \(tab.shortName) here"
                                              : "No agent in this tab", seconds: 2))
                }
                keys.reset()
                return
            }
        }
        // Words held in another tab's pill go; this tab's stay, and this talk's words join them.
        if let held, held.tabID != tab.id { dropHeld(announce: false) }
        prepare()
        serial += 1
        let owner = "\(tab.id)#\(serial)"
        let place = Place(window: window, tabID: tab.id, openTab: window.model.selectedTabID, face: face,
                          agentName: tab.shortName)
        listening = Listening(place: place, mode: mode, owner: owner)
        window.ui.announce("Listening")
        input.inputChoice = TerminalSettings.shared.talkMicrophone
        let vocabulary = window.talkVocabulary(for: tab)
        let input = input
        let before = finishing
        let start = Task { [weak self] in
            // The last talk's tail first, or starting would cut its last words off.
            await before?.value
            // Dropped while waiting (Esc): the microphone never comes on for it.
            guard let self, self.listening?.owner == owner else { return false }
            return await input.start(owner: owner, vocabulary: vocabulary)
        }
        startTask = start
        watchPlace()
        Task {
            let started = await start.value
            guard !started, listening?.owner == owner else { return }
            listening = nil
            keys.reset()
            if let failure = input.failure { show(failure, in: window) }
        }
    }

    /// Stops listening and sends (or drafts, or holds) what was heard.
    func end() {
        guard let talk = listening else { return }
        listening = nil
        keys.reset()
        let start = startTask
        let input = input
        finishingCount += 1
        finishing = Task {
            _ = await start?.value
            let words = await input.finish(owner: talk.owner)
            finishingCount -= 1
            deliver(words, talk: talk)
        }
    }

    /// Esc, or the talk's place gone: stops at once and drops the words. Only this talk's session: an earlier
    /// talk still taking its last words keeps them.
    func cancel() {
        guard let talk = listening else { return }
        listening = nil
        keys.reset()
        if input.owner == talk.owner { input.cancel() }
        talk.place.window?.ui.announce("Cancelled")
        // Still starting: it may come on after this, so once it has, the microphone goes off whenever nobody is
        // talking and no earlier talk is finishing.
        let start = startTask
        let input = input
        Task {
            _ = await start?.value
            if input.owner == talk.owner || (listening == nil && finishingCount == 0 && input.isListening) {
                input.cancel()
            }
        }
    }

    /// Takes the words waiting for `tabID`'s Chat box, oldest first.
    func take(_ tabID: String) -> [Delivery] {
        pruneDeliveries()
        let mine = deliveries.filter { $0.tabID == tabID }
        if !mine.isEmpty { deliveries.removeAll { $0.tabID == tabID } }
        return mine
    }

    /// Coral went to the back: any talk drops, and so do words held in a pill.
    private func leftPlace() {
        keys.clear()
        cancel()
        dropHeld(announce: false)
    }

    /// While a talk goes on or words are held, checks a few times a second that their place still stands.
    private func watchPlace() {
        guard placeWatch == nil else { return }
        placeWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self else { return }
                if let talk = self.listening, !self.stands(talk.place) { self.cancel() }
                if let held = self.held, !self.stands(held.place) { self.dropHeld(announce: false) }
                if self.listening == nil, self.held == nil {
                    self.placeWatch = nil
                    return
                }
            }
        }
    }

    private func deliver(_ words: String, talk: Listening) {
        guard let window = talk.place.window, let tab = window.model.tabs.first(where: { $0.id == talk.tabID }) else {
            return
        }
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        let destination = Self.destination(words: words, face: talk.face, isAgent: tab.isAgent,
                                           sendWhenStop: TerminalSettings.shared.talkSendWhenStop)
        switch destination {
        case .nothing:
            if let failure = input.failure { show(failure, in: window) }
        case .noAgent:
            window.ui.showToast(Toast(text: "No agent in this tab", seconds: 2))
        case .sendInChat, .draftInChat:
            let send = destination == .sendInChat
            toChatBox(words, send: send, tab: tab, window: window)
            if send { window.ui.announce("Sent to \(tab.shortName)") }
        case .typeIntoAgent:
            // Words this tab already held go first, with these.
            let earlier = held?.tabID == tab.id ? held?.words ?? "" : ""
            sendToAgent(Self.joined(earlier, words), tab: tab, place: talk.place)
        case .holdInPill:
            let earlier = held?.tabID == tab.id ? held?.words ?? "" : ""
            held = Held(place: talk.place, words: Self.joined(earlier, words))
            watchPlace()
            window.ui.announce("\(words). Return sends, Escape drops.")
        }
    }

    /// Words for `tab`'s Chat box. The box takes them on its next draw; one that isn't on screen gets them after what
    /// it holds, the way the box would, and sends only with no prompt blanks waiting. A prompt kept with its blanks
    /// while the tab is away is never touched: the words wait, as a draft, until the box shows again.
    private func toChatBox(_ words: String, send: Bool, tab: TabItem, window: WorkspaceWindowController) {
        let handoff = Delivery(tabID: tab.id, words: words, send: send)
        pruneDeliveries()
        deliveries.append(handoff)
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard let index = deliveries.firstIndex(where: { $0.id == handoff.id }) else { return }
            if ComposerHandle.kept[tab.id] != nil {
                deliveries[index].send = false
                return
            }
            deliveries.remove(at: index)
            let combined = Self.joined(window.ui.chats.drafts[tab.id] ?? "", words)
            // The agents mentioned in the draft stay mentioned.
            let mentioned = window.ui.chats.mentions.boxes[tab.id] ?? []
            window.ui.clearComposer(tab.id)
            window.ui.chats.mentions.put(mentioned, in: tab.id)
            window.ui.restoreComposer(tab.id, text: combined)
            if send { window.ui.sendMessage?(tab) }
        }
    }

    /// Words waiting for a tab that has closed since go with it.
    private func pruneDeliveries() {
        let open = Set(WorkspaceWindowController.all.flatMap { $0.model.tabs.map(\.id) })
        deliveries = Self.pruned(deliveries, openTabs: open)
    }

    /// Pure: the deliveries whose tab is still open, in order.
    static func pruned(_ deliveries: [Delivery], openTabs: Set<String>) -> [Delivery] {
        deliveries.filter { openTabs.contains($0.tabID) }
    }

    /// Words into a Terminal tab's agent: sent, queued, or (its prompt holding typed text, or no agent to reach) put
    /// in its Chat box.
    private func sendToAgent(_ words: String, tab: TabItem, place: Place) {
        guard let window = place.window else { return }
        switch window.sendSpoken(words, to: tab) {
        case .sending:
            held = nil
            window.ui.showToast(Toast(text: "Sent to \(tab.shortName)", seconds: 1.5))
            window.ui.announce("Sent to \(tab.shortName)")
        case .queued:
            held = nil
            window.ui.showToast(Toast(text: "Queued. It goes when \(tab.shortName) stops.", seconds: 2))
            window.ui.announce("Queued. It goes when \(tab.shortName) stops.")
        case .promptHasText:
            // Never added to half-typed words, and typing there to clear them would drop a pill: they wait in the
            // tab's Chat box instead.
            held = nil
            toChatBox(words, send: false, tab: tab, window: window)
            let line = "\(tab.shortName)'s prompt has text, so your words are in its Chat box."
            window.ui.showToast(Toast(text: line, seconds: 3))
            window.ui.announce(line)
        case .unreachable:
            // Nothing went, and nothing said is lost: the words wait in the tab's Chat box.
            held = nil
            toChatBox(words, send: false, tab: tab, window: window)
            let line = "Couldn't reach \(tab.shortName). Your words are in its Chat box."
            window.ui.showToast(Toast(text: line, seconds: 3))
            window.ui.announce(line)
        }
    }

    /// ↵ on the pill's held words (only while the agent's prompt row is empty).
    private func sendHeld() {
        guard let held, let window = held.place.window,
              let tab = window.model.tabs.first(where: { $0.id == held.tabID }) else {
            dropHeld(announce: false)
            return
        }
        sendToAgent(held.words, tab: tab, place: held.place)
    }

    private func dropHeld(announce: Bool) {
        guard let dropped = held else { return }
        held = nil
        if announce { dropped.place.window?.ui.announce("Dropped") }
    }

    /// The engine stopped by itself (a microphone unplugged, permission taken away).
    private func failed(_ error: SpeechError) {
        guard let talk = listening else { return }
        listening = nil
        keys.reset()
        if let window = talk.place.window { show(error, in: window) }
    }

    private func show(_ error: SpeechError, in window: WorkspaceWindowController) {
        let words = Self.words(for: error)
        if let url = Self.settingsURL(for: error) {
            window.ui.showToast(Toast(text: words, action: "Open Settings")) { NSWorkspace.shared.open(url) }
        } else {
            window.ui.showToast(Toast(text: words))
        }
        window.ui.announce(words)
    }
}
