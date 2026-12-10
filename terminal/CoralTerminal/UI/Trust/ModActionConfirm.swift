import SwiftUI

/// What a view's action waits on (docs/39 section 3.3, Figma K3.1 and K3.2): Coral's own small card in the trust layer,
/// labeling the mod as a mod, before a view closes any tab, a group's tabs or the window, or adds a folder as a
/// project. The mod never draws it and never answers it.
///
/// It arms like the consent card (`ModConsent`): only once it is drawn in the key window and has been there `armDelay`;
/// any key typed restarts the wait; a click counts only when its press came after the card armed. It is never answered
/// by Return or Space: Esc cancels; the verb's button, VoiceOver's press on it or ⌘↩ (not held) confirms. One card a
/// window and one a mod; after Cancel the mod raises none for `cancelQuiet`.
@MainActor
@Observable
final class ModActionAsks {
    static let shared = ModActionAsks()

    /// One card: who asks, what it says, and the window it goes up in (`ObjectIdentifier` of the window's `WorkspaceUI`).
    struct Ask: Identifiable, Equatable {
        let id = UUID()
        /// The mod's folder id, and its name as `mod.json` gives it.
        let mod: String
        let modName: String
        /// What it wants, after the mod's name: "wants to close Claude 1".
        let wants: String
        /// One short line under it: "It is working."; nil for none.
        let line: String?
        /// The button that does it: "Close", "Add".
        let verb: String
        let window: AnyHashable
        /// K10+: the mod's own text for an agent, shown whole under the title; nil for every other card.
        var message: Message?
        /// Whether its view is on screen now.
        var drawn = false
        /// When it was last drawn in the key window with no key typed since; nil while it isn't.
        var armedAt: Date?

        /// K10+: when the person had the whole text in view (scrolled to its end, or it fit); nil until then. A send's
        /// verb waits for it.
        var readAt: Date?
        /// K10+: when the pointer last came onto the verb's button; nil while it is off it.
        var onVerbAt: Date?

        static func == (a: Ask, b: Ask) -> Bool {
            a.id == b.id && a.drawn == b.drawn && a.armedAt == b.armedAt && a.readAt == b.readAt && a.onVerbAt == b.onVerbAt
        }

        /// What a send to an agent shows (K10+, docs/39 section 16): the agent, and the exact text that would be typed,
        /// Coral's frame around the mod's words included.
        struct Message: Equatable {
            /// "Claude 2", cleaned.
            let agent: String
            let text: String
            /// What follows the mod's name on the line: "12 lines · 1 secret hidden".
            var facts = ""
        }

        /// The mod's name as the card prints it inside Coral's quotes: no quote marks of its own, so it can't close the
        /// quote and go on as Coral's words, and never an app's or Coral's ("a mod" then). Quotes go first, so a
        /// quoted app name is still caught. Here, so every card's caller gets it (V1.6 security audit).
        var shownName: String { ModFiles.displayName(ModConsentText.name(modName)) }
        /// When Coral speaks of it as "a mod" (an app's or Coral's name, or none): then not in quotes, which would read as
        /// the mod's own choice of name.
        var unnamed: Bool { shownName == ModFiles.displayName("") }

        /// "Mod “World of Codecraft” wants to close Claude 1": the name is the mod's own words, so it stands in quotes.
        /// A send's is Coral's question, "Send to Claude 2?", with the mod named on the line under it.
        var title: String {
            if let message { return "Send to \(message.agent)?" }
            return unnamed ? "A mod \(wants)" : "Mod “\(shownName)” \(wants)"
        }
        /// What VoiceOver says as it comes up.
        var spoken: String { [title, line].compactMap { $0 }.joined(separator: message == nil ? ". " : " ") }
    }

    enum Source { case key, click, accessibility }

    /// The card up in each window: each window has its own slot, so a card left in a window behind holds up nothing in
    /// another. Only the trust layer draws them (`ModActionConfirm`, in `UI/Trust`).
    private(set) var slots: [AnyHashable: Ask] = [:]
    @ObservationIgnored private var confirmed: [UUID: @MainActor () -> Void] = [:]
    @ObservationIgnored private var cancelled: [UUID: @MainActor () -> Void] = [:]
    @ObservationIgnored private var lastMouseDown: [AnyHashable: Date] = [:]
    /// When the person last said Cancel to each mod.
    @ObservationIgnored private var cancelledAt: [String: Date] = [:]
    /// Whether the card that just ended was answered by the person (Cancel, Esc, the verb), read by its `cancel`: false
    /// when its window closed or its mod went.
    @ObservationIgnored private(set) var endedByPerson = false

    @ObservationIgnored var now: () -> Date = { Date() }
    @ObservationIgnored var armDelay: TimeInterval = 0.8
    /// A send's card (K10+) waits longer: its verb puts a mod's words into an agent.
    @ObservationIgnored var sendArmDelay: TimeInterval = 1.2
    /// After the person's Cancel, the mod raises no card for this long.
    @ObservationIgnored var cancelQuiet: TimeInterval = 30
    /// Whether a window is the key window: the card arms only there.
    @ObservationIgnored var isKeyWindow: @MainActor (AnyHashable) -> Bool = { _ in true }
    /// Told when the card comes up, for VoiceOver.
    @ObservationIgnored var announce: @MainActor (_ words: String, _ window: AnyHashable) -> Void = { _, _ in }

    /// Keys a mod's key command may never take (docs/39 section 5, Lane D): they answer this card.
    static let reservedKeys = ["⌘↩", "⌘⇧↩"]

    /// Any card up, in any window.
    var asking: Ask? { slots.values.first }

    /// The card `window` shows; nil when it has none.
    func asking(in window: AnyHashable) -> Ask? { slots[window] }

    /// Why `mod` can't raise a card in `window` now; nil when it can.
    func refusal(mod: String, window: AnyHashable) -> String? {
        if slots[window] != nil { return "another card is up in this window" }
        if slots.values.contains(where: { $0.mod == mod }) { return "this mod's card is up in another window" }
        if let at = cancelledAt[mod], now().timeIntervalSince(at) < cancelQuiet {
            return "the person said Cancel to this mod in the last \(Int(cancelQuiet)) s"
        }
        return nil
    }

    /// Puts `ask` up in its window; false when `refusal` says no. `confirm` runs on the verb; `cancel` on Cancel, Esc,
    /// its window closing and its mod going.
    @discardableResult
    func ask(_ ask: Ask, confirm: @escaping @MainActor () -> Void, cancel: @escaping @MainActor () -> Void = {}) -> Bool {
        guard refusal(mod: ask.mod, window: ask.window) == nil else { return false }
        var ask = ask
        ask.drawn = false
        ask.armedAt = nil
        slots[ask.window] = ask
        confirmed[ask.id] = confirm
        cancelled[ask.id] = cancel
        announce(ask.spoken, ask.window)
        return true
    }

    // MARK: Arming

    private func window(of id: UUID) -> AnyHashable? { slots.first { $0.value.id == id }?.key }

    func appeared(_ id: UUID) {
        guard let window = window(of: id) else { return }
        slots[window]?.drawn = true
        if isKeyWindow(window) { slots[window]?.armedAt = now() }
    }

    func disappeared(_ id: UUID) {
        guard let window = window(of: id) else { return }
        slots[window]?.drawn = false
        slots[window]?.armedAt = nil
    }

    func windowBecameKey(_ window: AnyHashable) {
        if slots[window]?.drawn == true { slots[window]?.armedAt = now() }
    }

    func windowResignedKey(_ window: AnyHashable) {
        if slots[window] != nil { slots[window]?.armedAt = nil }
    }

    /// The card's window closed: what it asked about went with it, so it is cancelled.
    func windowClosed(_ window: AnyHashable) {
        if let id = slots[window]?.id { finish(id, confirm: false, byPerson: false) }
        lastMouseDown[window] = nil
    }

    /// A key other than Esc and ⌘↩ went down in `window` while its card was up: the verb waits again.
    func typed(in window: AnyHashable) {
        if slots[window]?.armedAt != nil { slots[window]?.armedAt = now() }
    }

    func mouseDown(in window: AnyHashable) {
        guard let ask = slots[window] else { return }
        lastMouseDown[window] = now()
        // A send's card (K10+): a click anywhere before it armed starts the wait over, so clicks a mod taught the
        // person to repeat never land on an armed Send.
        if ask.message != nil, ask.armedAt != nil, !armed(ask, by: .key) { slots[window]?.armedAt = now() }
    }

    /// K10+: the person had the whole text in view.
    func readToEnd(_ id: UUID) {
        guard let window = window(of: id), slots[window]?.readAt == nil else { return }
        slots[window]?.readAt = now()
    }

    /// K10+: the pointer came onto the verb's button, or left it.
    func pointerOnVerb(_ id: UUID, _ inside: Bool) {
        guard let window = window(of: id) else { return }
        slots[window]?.onVerbAt = inside ? now() : nil
    }

    /// Whether the verb of `window`'s card takes a press now (its look follows: dim until then).
    func armed(in window: AnyHashable) -> Bool { slots[window].map { armed($0, by: .key) } ?? false }

    /// When the card's verb arms: drawn in the key window (and, for a send, the text read to its end) and the wait
    /// after it; nil while it can't.
    private func armTime(_ ask: Ask) -> Date? {
        guard var start = ask.armedAt else { return nil }
        guard ask.message != nil else { return start.addingTimeInterval(armDelay) }
        guard let read = ask.readAt else { return nil }
        start = max(start, read)
        return start.addingTimeInterval(sendArmDelay)
    }

    private func armed(_ ask: Ask, by source: Source) -> Bool {
        guard let at = armTime(ask), now() >= at else { return false }
        guard source == .click else { return true }
        // A click whose press went down before the card armed was meant for what was under it. A key and VoiceOver's
        // press have no pointer: the wait is theirs. A send's Send also needs the pointer to have come onto it after
        // it armed, so a pointer left resting where Send appears never presses it.
        let pressed = lastMouseDown[ask.window] ?? .distantPast
        if ask.message == nil { return pressed >= (ask.armedAt ?? .distantFuture) }
        guard let onVerb = ask.onVerbAt else { return false }
        return pressed >= at && onVerb >= at
    }

    // MARK: The answer

    /// The verb does nothing until `window`'s card is armed; a key that tried it early restarts the wait. Cancel always
    /// answers.
    func answer(confirm: Bool, by source: Source, in window: AnyHashable) {
        guard let ask = slots[window] else { return }
        if confirm, !armed(ask, by: source) {
            if source == .key { typed(in: window) }
            return
        }
        finish(ask.id, confirm: confirm, byPerson: true)
    }

    private func finish(_ id: UUID, confirm: Bool, byPerson: Bool) {
        guard let window = window(of: id), let ask = slots[window] else { return }
        let run = confirm ? confirmed[id] : cancelled[id]
        slots[window] = nil
        confirmed[id] = nil
        cancelled[id] = nil
        if !confirm, byPerson { cancelledAt[ask.mod] = now() }
        endedByPerson = byPerson
        run?()
    }

    /// The mod went, changed, paused or was turned off while its card was up: the card goes, as a Cancel the person
    /// didn't say.
    func forget(_ mod: String) {
        for ask in slots.values where ask.mod == mod { finish(ask.id, confirm: false, byPerson: false) }
    }

    /// For tests: every card down, nothing remembered.
    func reset() {
        for ask in slots.values { finish(ask.id, confirm: false, byPerson: false) }
        cancelledAt = [:]
        lastMouseDown = [:]
    }
}

/// The whole text a mod would send, on Coral's own ask (K10+): every line, scrolling past `maxHeight`, never cut;
/// anything that would draw nothing shows as <U+XXXX>. Selectable, read left to right as typed.
struct ModSendTextBox: View {
    let message: ModActionAsks.Ask.Message
    /// Told once the end of the text has been in view (it fit, or the person scrolled to it).
    var readToEnd: () -> Void = {}

    static let maxHeight: CGFloat = 260
    private static let lineHeight: CGFloat = 16
    private static let space = "ModSendTextBox"

    /// How far below the box's bottom the text's end is, live; nil until laid out.
    @State private var below: CGFloat?

    private var rows: Int {
        message.text.split(separator: "\n", omittingEmptySubsequences: false)
            .reduce(0) { $0 + max(1, Int((Double($1.count) / 64).rounded(.up))) }
    }

    /// As tall as its lines (wrapped at about 64 characters), up to `maxHeight`; the rest scrolls.
    private var height: CGFloat { min(Self.maxHeight, CGFloat(rows) * Self.lineHeight + 20) }

    /// Lines still below the box: measured while it shows, estimated in an offscreen render.
    private var linesBelow: Int {
        if staticRender { return max(0, rows - Int((height - 20) / Self.lineHeight)) }
        guard let below else { return 0 }
        return max(0, Int((below / Self.lineHeight).rounded(.up)))
    }

    private struct EndKey: PreferenceKey {
        static let defaultValue: CGFloat = .infinity
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = min(value, nextValue()) }
    }

    /// An offscreen render draws no scroll view's content: the text is drawn as it first shows, clipped to the box.
    @Environment(\.chatStaticRender) private var staticRender

    private var words: some View {
        Text(AgentSendText.visible(message.text))
            .font(TypeScale.mono(11.5))
            .lineSpacing(2)
            .foregroundStyle(Theme.textPrimary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.layoutDirection, .leftToRight)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
    }

    var body: some View {
        Group {
            if staticRender {
                words.frame(height: height, alignment: .top).clipped()
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        words
                        // The text's end: where it sits against the box says how much is still below.
                        Color.clear.frame(height: 1).background(GeometryReader { geometry in
                            Color.clear.preference(key: EndKey.self, value: geometry.frame(in: .named(Self.space)).minY)
                        })
                    }
                }
                .coordinateSpace(name: Self.space)
                .frame(height: height)
                .onPreferenceChange(EndKey.self) { end in
                    below = max(0, end - height)
                    if end <= height + 1 { readToEnd() }
                }
            }
        }
        .overlay(alignment: .bottom) {
            if linesBelow > 0 {
                Text(linesBelow == 1 ? "1 more line below" : "\(linesBelow) more lines below")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Theme.card, in: .capsule)
                    .overlay(Capsule().strokeBorder(Theme.hairline(0.1), lineWidth: 1))
                    .padding(.bottom, 8)
                    .transition(.opacity)
                    .accessibilityLabel(linesBelow == 1 ? "1 more line below; Send waits until you read to the end"
                                        : "\(linesBelow) more lines below; Send waits until you read to the end")
            }
        }
        .animation(.easeOut(duration: 0.15), value: linesBelow == 0)
        .background(Theme.sheetField, in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.08), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("The exact text \(message.agent) will get")
    }
}

/// The card itself (Figma K3.1): the mod's name in the title, one short line, Cancel and the verb. Drawn only by the
/// trust layer (`TrustWindowLayer`); `TrustLayerTests` holds every other file to never naming it.
struct ModActionConfirm: View {
    let ask: ModActionAsks.Ask
    let asks: ModActionAsks
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The verb dims until the card is armed; read on a short clock so it brightens on time.
    @State private var armed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Group {
                    if ask.message != nil || ask.unnamed {
                        Text(ask.title).fontWeight(.semibold)
                    } else {
                        Text("Mod “") + Text(ask.shownName).fontWeight(.semibold) + Text("” " + ask.wants)
                    }
                }
                    .font(.system(size: 17))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let message = ask.message {
                    // The mod's name set apart from Coral's words around it.
                    (ask.unnamed ? Text("From a mod" + (message.facts.isEmpty ? "" : " · " + message.facts))
                        : Text("From mod “") + Text(ask.shownName).fontWeight(.medium).foregroundColor(Theme.textPrimary)
                        + Text("”" + (message.facts.isEmpty ? "" : " · " + message.facts)))
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let line = ask.line {
                    Text(line)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let message = ask.message { ModSendTextBox(message: message) { asks.readToEnd(ask.id) } }
            HStack(spacing: 8) {
                Spacer(minLength: 8)
                SheetChoiceButton(title: "Cancel", key: "esc", style: .plain, focused: false) {
                    asks.answer(confirm: false, by: .click, in: ask.window)
                }
                SheetChoiceButton(title: ask.verb, key: "⌘↩", style: .coral, focused: false) {
                    asks.answer(confirm: true, by: .click, in: ask.window)
                }
                .onHover { inside in asks.pointerOnVerb(ask.id, inside) }
                // VoiceOver's press has no pointer: it answers once the card has armed, as a key does.
                .accessibilityAction(.default) { asks.answer(confirm: true, by: .accessibility, in: ask.window) }
                .opacity(armed ? 1 : 0.45)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: armed)
                .accessibilityHint(armed ? "" : "Waits a moment before it can be pressed")
            }
        }
        .padding(22)
        .frame(width: ask.message == nil ? 420 : 520, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 14).fill(Theme.card)
                .shadow(color: Theme.popoverShadow, radius: 18, y: 6)
        }
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel(ask.spoken)
        .onAppear { asks.appeared(ask.id) }
        .onDisappear { asks.disappeared(ask.id) }
        .task(id: ask.id) {
            // How the verb looks follows the arming; the arming itself is the model's.
            while !Task.isCancelled {
                armed = asks.armed(in: ask.window)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }
}
