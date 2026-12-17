import AppKit
import CoralCrash
import SwiftUI

/// The "Rate Coral Terminal" card while it shows (Figma RV1 to RV4): one card at the window's top right that becomes
/// each step in turn. It never takes the keys from the terminal on its own: only after the person clicks in it
/// (`hasKeys`). Nothing leaves the Mac until Send, and then only what "What we get" lists.
@MainActor
@Observable
final class RatingAsk {
    /// The step the card shows.
    enum Stage: Equatable, Sendable {
        /// RV1: "Updated to 0.2.16" and up to three lines.
        case updated
        /// RV2: "Enjoying Coral Terminal?" and five stars.
        case stars
        /// RV3a (4 or 5 stars) or RV3b (1 to 3): picks, words, email, X handle, quote, Send.
        case form
        /// RV4a or RV4b: sent.
        case sent
    }

    /// One pick (a chip). The raw value is the server's tag.
    enum Pick: String, CaseIterable, Sendable {
        case fast, easy, looks, savesTime = "saves_time", agents, buggy, slow, hard, missing, other

        var title: String {
            switch self {
            case .fast: "Fast"
            case .easy: "Easy to use"
            case .looks: "Looks great"
            case .savesTime: "Saves me time"
            case .agents: "Works with my agents"
            case .buggy: "Buggy"
            case .slow: "Slow"
            case .hard: "Hard to use"
            case .missing: "Missing something"
            case .other: "Something else"
            }
        }

        /// The chips for 4 or 5 stars (RV3a), and for 1 to 3 (RV3b).
        static let love: [Pick] = [.fast, .easy, .looks, .savesTime, .agents, .other]
        static let off: [Pick] = [.buggy, .slow, .hard, .missing, .other]
    }

    /// What the keyboard ring can sit on once the card has the keys.
    enum Item: Hashable, Sendable {
        case close, seeAll, star(Int), notNow, never, pick(Pick), text, email, handle, quote, quoteHandle,
             quoteAnonymous, send, share, done
    }

    /// The fields that take typing, for the view's focus.
    enum Field: Hashable, Sendable { case text, email, handle }

    let id = UUID()
    /// The same id for a Send retried unchanged after a failure, so it stays one rating. Changing anything first
    /// (quote, email, handle, words) gets a new id: the server keeps the first copy of an id, so reusing it would
    /// report "sent" for a choice it never stored.
    private(set) var noteID = UUID()
    /// What the last Send carried, with its id, to tell an unchanged retry from a changed one.
    @ObservationIgnored private var tried: Feedback?
    private(set) var stage: Stage
    /// "0.2.16" (RV1's title).
    let version: String
    /// At most three, from the /log entry (`WhatsNewHighlights`); none shows only the title and See all.
    let highlights: [String]
    /// The versions line sent with a rating (`FeedbackAsk.versionsLine`).
    let versions: String

    /// 0 until a star is picked.
    private(set) var stars = 0
    /// Bumped on each star pick: the stars up to it pop one after another.
    private(set) var popWave = 0
    private(set) var picks: [Pick] = []
    var text = "" {
        // Quoting needs words to quote: with none, the permission goes too.
        didSet { if !hasWords, quoteOK { quoteOK = false } }
    }
    var email = ""
    var handle = "" {
        didSet { if !handleUsable, quoteAs == .handle { quoteAs = .anonymous } }
    }
    /// "OK to quote me on usecoral.app": off until the person ticks it.
    var quoteOK = false
    /// With my X handle, or Anonymous; only sent while `quoteOK`.
    var quoteAs: Feedback.Quote = .anonymous
    private(set) var sending = false
    /// Why it didn't go, under Send; what was typed stays.
    var problem: String?
    /// The rating sent had an email: RV4b says "We'll write back."
    private(set) var sentWithEmail = false

    /// The person clicked in the card: it takes the keys until they click elsewhere or it closes.
    var hasKeys = false
    /// One of the card's own fields is what has the keys (the view reports it), so typing there is the card's.
    var fieldFocused = false
    /// Where the keyboard ring is (`items`), once the card has the keys.
    var ring: Item?
    /// The field the view focuses, set from the ring.
    var field: Field? {
        switch ring {
        case .text: .text
        case .email: .email
        case .handle: .handle
        default: nil
        }
    }

    /// The card's answers, wired by the window.
    @ObservationIgnored var closed: (_ by: Closing) -> Void = { _ in }
    @ObservationIgnored var send: () -> Void = {}
    @ObservationIgnored var openLog: () -> Void = {}
    @ObservationIgnored var shareOnX: () -> Void = {}
    /// 4 or 5 stars: the window rains 🥰 (`BlushRain`).
    @ObservationIgnored var rain: () -> Void = {}
    /// Whether RV1 turns into the stars when it closes (`RatingSchedule.asksAfterUpdate`); the window answers.
    @ObservationIgnored var asksAfterWhatsNew: () async -> Bool = { false }
    /// Said to VoiceOver.
    @ObservationIgnored var announce: (String) -> Void = { _ in }
    /// The card lets go of the keys on its own (RV4): the terminal takes them back.
    @ObservationIgnored var giveBackKeys: () -> Void = {}
    @ObservationIgnored var reduceMotion: () -> Bool = { Motion.reduce }

    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var stageTask: Task<Void, Never>?
    /// RV1 closing, while it asks whether the stars follow: a second ×, Esc or See all waits for it.
    @ObservationIgnored private var whatsNewTask: Task<Void, Never>?

    /// How the card went.
    enum Closing: Equatable, Sendable {
        /// ×, Esc, Done, See all with no stars to follow, or typing in a terminal for a while (RV1).
        case closed
        /// Not now (RV2): asks again in 60 days at the earliest.
        case notNow
        /// Don't ask again (RV2).
        case never
    }

    static let typingHide: Duration = .seconds(12)
    static let sentHide: Duration = .seconds(8)
    static let tweetText = "Enjoying Coral Terminal by @coralagents https://usecoral.app/terminal"

    init(stage: Stage, version: String, highlights: [String], versions: String) {
        self.stage = stage
        self.version = version
        self.highlights = Array(highlights.prefix(3))
        self.versions = versions
    }

    var loves: Bool { stars >= 4 }
    var choices: [Pick] { loves ? Pick.love : Pick.off }
    var handleUsable: Bool { Feedback.isHandle(Self.trimmed(handle)) }
    /// "OK to quote me" only means something with words to quote.
    var hasWords: Bool { !Self.trimmed(text).isEmpty }
    var canSend: Bool { stars > 0 && !sending }

    /// The rating as sent: exactly what the card shows.
    var note: Feedback {
        let typedHandle = Self.trimmed(handle)
        return Feedback(id: noteID, app: .terminal, text: text, versions: versions,
                        email: Self.trimmed(email).isEmpty ? nil : email, rating: stars,
                        tags: picks.map(\.rawValue), xHandle: typedHandle.isEmpty ? nil : typedHandle,
                        quote: quoteOK ? quoteAs : .none)
    }

    /// "What we get: …": every part that leaves, in the words of the card.
    var whatWeGet: String {
        var parts = [stars == 1 ? "1 star" : "\(stars) stars"]
        if !picks.isEmpty { parts.append("your picks") }
        if !Self.trimmed(text).isEmpty { parts.append("your words") }
        if !Self.trimmed(email).isEmpty { parts.append("your email") }
        if !Self.trimmed(handle).isEmpty { parts.append("your X handle") }
        if quoteOK { parts.append(quoteAs == .handle ? "OK to quote you by handle" : "OK to quote you anonymously") }
        parts.append(versions)
        return "What we get: " + parts.joined(separator: ", ")
    }

    // MARK: Steps

    /// RV1's ×, or See all: the stars follow when they are due, else the card goes.
    func whatsNewDone() {
        guard stage == .updated, whatsNewTask == nil else { return }
        hideTask?.cancel()
        whatsNewTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let due = await self.asksAfterWhatsNew()
            guard !Task.isCancelled, self.stage == .updated else { return }
            if due { self.go(.stars) } else { self.closed(.closed) }
        }
    }

    /// A star picked (a click, or 1 to 5 once the card has the keys). From RV2 the card grows into the form after the
    /// stars pop (and, for 4 or 5, after the rain starts); on the form it swaps between RV3a and RV3b.
    func pick(stars count: Int) {
        guard (1...5).contains(count), stage == .stars || stage == .form else { return }
        let wasLoving = loves
        stars = count
        popWave += 1
        // 🥰 over the window, once per rating (and again only on a change from 1 to 3 up to 4 or 5).
        if loves, !reduceMotion(), stage == .stars || !wasLoving { rain() }
        // Picks from the other set don't carry over.
        if wasLoving != loves { picks.removeAll { !choices.contains($0) } }
        guard stage == .stars else { return }
        stageTask?.cancel()
        let wait = reduceMotion() ? 120 : 40 * count + 260
        stageTask = Task { @MainActor [weak self] in
            // The pop runs 40 ms a star; the form grows once the rain has started.
            try? await Task.sleep(for: .milliseconds(wait))
            guard let self, !Task.isCancelled, self.stage == .stars else { return }
            self.go(.form)
        }
    }

    func toggle(_ pick: Pick) {
        if let at = picks.firstIndex(of: pick) {
            picks.remove(at: at)
        } else {
            picks.append(pick)
            // Something else: say it in the field.
            if pick == .other { ring = .text }
        }
    }

    func setQuote(_ on: Bool) {
        quoteOK = on && hasWords
        if on, quoteAs == .handle, !handleUsable { quoteAs = .anonymous }
    }

    func quote(as how: Feedback.Quote) {
        guard quoteOK, how != .none, how != .handle || handleUsable else { return }
        quoteAs = how
    }

    func sendIfReady() {
        guard stage == .form, canSend else { return }
        send()
    }

    func sendingStarted() {
        if let tried, tried != note { noteID = UUID() }
        tried = note
        sending = true
        problem = nil
    }

    func failed(_ words: String) {
        sending = false
        problem = words
    }

    func sent() {
        sending = false
        sentWithEmail = !Self.trimmed(email).isEmpty
        go(.sent)
    }

    /// Esc once the card has the keys: Not now on the stars, else the card closes. Closing the form sends nothing.
    func escape() {
        if stage == .stars { closed(.notNow) } else if stage == .updated { whatsNewDone() } else { closed(.closed) }
    }

    /// A key went to a terminal: RV1 goes 12 s after the typing starts, unless the person clicked into it.
    func terminalTyped() {
        guard stage == .updated, !hasKeys, hideTask == nil else { return }
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.typingHide)
            guard let self, !Task.isCancelled, self.stage == .updated, !self.hasKeys else { return }
            // Mid-task: never the stars now.
            self.closed(.closed)
        }
    }

    /// Clicked in: it takes the keys, and the timers that close it on their own stop.
    func clickedIn() {
        hasKeys = true
        hideTask?.cancel()
        hideTask = nil
    }

    func stop() {
        hideTask?.cancel()
        stageTask?.cancel()
        whatsNewTask?.cancel()
    }

    private func go(_ next: Stage) {
        stage = next
        ring = hasKeys ? items.first : nil
        switch next {
        case .stars: announce("Rate Coral Terminal. Coral sends us nothing, so we only know how it's going if you tell us.")
        case .form: announce(loves ? "You made us blush! What do you love most?" : "Thanks for being honest. What's off?")
        case .sent: announce(loves ? "Thank you!" : "Thanks. We read every one.")
        case .updated: break
        }
        if next == .sent {
            // Sent: the keys go back to the terminal, and the card closes itself after 8 s unless clicked again.
            if hasKeys {
                hasKeys = false
                fieldFocused = false
                ring = nil
                giveBackKeys()
            }
            hideTask?.cancel()
            hideTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.sentHide)
                guard let self, !Task.isCancelled, self.stage == .sent, !self.hasKeys else { return }
                self.closed(.closed)
            }
        }
    }

    // MARK: Keys

    /// What the ring moves through on this step, in order.
    var items: [Item] {
        switch stage {
        case .updated: return [.seeAll, .close]
        case .stars: return (1...5).map(Item.star) + [.notNow, .never]
        case .form:
            var list = (1...5).map(Item.star) + [.close] + choices.map(Item.pick) + [.text, .email, .handle]
            if hasWords { list.append(.quote) }
            if quoteOK {
                if handleUsable { list.append(.quoteHandle) }
                list.append(.quoteAnonymous)
            }
            return list + [.send]
        case .sent: return loves ? [.share, .done, .close] : [.done]
        }
    }

    func moveRing(_ step: Int) {
        let list = items
        guard !list.isEmpty else { return }
        guard let ring, let at = list.firstIndex(of: ring) else {
            self.ring = step > 0 ? list.first : list.last
            return
        }
        self.ring = list[(at + step + list.count) % list.count]
    }

    /// Space or Return on the ring.
    func press(_ item: Item) {
        switch item {
        case .close: stage == .updated ? whatsNewDone() : closed(.closed)
        case .seeAll:
            openLog()
            whatsNewDone()
        case .star(let n): pick(stars: n)
        case .notNow: closed(.notNow)
        case .never: closed(.never)
        case .pick(let pick): toggle(pick)
        case .quote: setQuote(!quoteOK)
        case .quoteHandle: quote(as: .handle)
        case .quoteAnonymous: quote(as: .anonymous)
        case .send: sendIfReady()
        case .share: shareOnX()
        case .done: closed(.closed)
        case .text, .email, .handle: ring = item
        }
    }

    /// A key while the card has them (`hasKeys`): Esc, ⌘↩ (Send), Tab, and, outside a field, 1 to 5, arrows, Space and
    /// Return. Returns whether the card used it; a ⌘ key it doesn't use goes on to the menus.
    func key(code: UInt16, characters: String, command: Bool, shift: Bool, isRepeat: Bool, typing: Bool) -> Bool {
        if code == 53 {
            escape()
            return true
        }
        if command, code == 36 || code == 76 {
            if !isRepeat { sendIfReady() }
            return true
        }
        if code == 48 {
            moveRing(shift ? -1 : 1)
            return true
        }
        if typing || command { return false }
        if let n = Int(characters), (1...5).contains(n), stage == .stars || stage == .form {
            pick(stars: n)
            ring = .star(n)
            return true
        }
        // ← → move the ring (along the stars on a star); Space and Return press what has it.
        switch code {
        case 123, 124:
            if case .star(let n) = ring {
                let next = min(max(n + (code == 124 ? 1 : -1), 1), 5)
                ring = .star(next)
            } else {
                moveRing(code == 124 ? 1 : -1)
            }
        case 49, 36, 76:
            if !isRepeat, let ring { press(ring) }
        default:
            break
        }
        // Other keys stay in the card while it has them, as on the window's other cards.
        return true
    }

    static func trimmed(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// What a failed Send says: the server refusing a rating is about the two fields it checks.
    static func words(for error: Error) -> String {
        if case .refused(400) = error as? FeedbackSender.Failure { return "Couldn't send that. Check the X handle and email." }
        return FeedbackAsk.words(for: error)
    }
}

/// The highlights of each Coral Terminal version, bundled at release time from `site/lib/log.ts`
/// (`Resources/Highlights.json`, `site/scripts/release-notes.mjs --highlights`). Never fetched.
enum WhatsNewHighlights {
    static func lines(for version: String, bundle: Bundle = .main) -> [String] {
        guard let url = bundle.url(forResource: "Highlights", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let all = try? JSONDecoder().decode([String: [String]].self, from: data) else { return [] }
        return Array((all[version] ?? []).prefix(3))
    }
}

#if DEBUG
extension RatingAsk {
    /// `-CoralTerminalSampleRating love|off|sentLove|sentOff` (`RatingFlow`): a step filled as in Figma, without clicking.
    func fillSample(_ name: String) {
        let loving = name == "love" || name == "sentLove"
        stars = loving ? 5 : 2
        if loving {
            picks = [.fast, .savesTime]
            // Quoting needs words (the card's rule since the design review).
            text = "My agents never wait on me now."
            handle = "@devsam"
            quoteOK = true
            quoteAs = .handle
        } else {
            picks = [.slow, .missing]
            text = "Opening a new agent tab takes a few seconds on my Intel Mac."
            email = "dana@example.com"
        }
        if name.hasPrefix("sent") {
            sentWithEmail = !loving
            stage = .sent
        } else {
            stage = .form
        }
    }
}
#endif
