import AppKit
import Observation
import SwiftUI
import UserNotifications

/// AS4 (docs/41 §2.5, Figma AS4): the first time an agent asks to start agents in a project, Coral's own card asks the
/// person. It is the trust layer's, like the mod consent card (`ModConsent`) and a view's action ask (`ModActionAsks`):
/// it arms only once it has been drawn in the key window for `armDelay`; any key typed starts that wait over; a click
/// counts only when its press came after the card armed. Return and Space never answer it: Esc is Don't allow, ⌘↩ (not
/// held) is Allow. One card a window. When Coral isn't in front the card waits in its window and a notification says
/// who asks; Coral never takes focus by itself (as `OutsideShares`).
@MainActor
@Observable
final class AgentStartAsks {
    static let shared = AgentStartAsks()

    /// The notification's key in `userInfo`: a click brings up the window that holds the card.
    nonisolated static let noticeKey = "coral-agent-start"

    enum Choice: Equatable { case allow, once, deny }
    enum Source { case key, click, accessibility }

    struct Ask: Identifiable, Equatable {
        let id = UUID()
        /// `ObjectIdentifier` of the window's `WorkspaceUI`.
        let window: AnyHashable
        /// "Claude 4", "core-api", "Codex": cleaned by `make`.
        let agent: String
        let project: String
        let child: String
        /// The task's first words, cleaned, no quote marks of its own; nil for none.
        let task: String?
        var drawn = false
        /// When it was last drawn in the key window with no key typed since; nil while it isn't.
        var armedAt: Date?

        static func == (a: Ask, b: Ask) -> Bool { a.id == b.id && a.drawn == b.drawn && a.armedAt == b.armedAt }

        var title: String { "Let \(agent) start agents in \(project)?" }
        var line: String { task.map { "It wants to start \(child): “\($0)”." } ?? "It wants to start \(child)." }
        /// The yes button's words: a long project name keeps its start and end, so the button fits the card.
        var allowTitle: String { "Allow in \(Self.short(project))" }
        /// What VoiceOver says for that button: the whole name.
        var allowSpoken: String { "Allow in \(project)" }

        /// `name` as it fits a button: up to 24 characters as it is, else its first 15, "…" and its last 8.
        static func short(_ name: String) -> String {
            name.count <= 24 ? name : String(name.prefix(15)) + "…" + String(name.suffix(8))
        }
        /// What VoiceOver says as it comes up: the title first.
        var spoken: String { title + " " + line }

        static let rows = [
            "Up to 4 at a time, in this project",
            "They use your plans, like any agent you start",
            "Each asks you as usual, with your own settings",
            "It can message them and read their replies",
        ]
        static let note = "Change it any time in Settings › Agents."

        /// The card for `agent` starting `child` in `project`, every name cleaned so none can pose as Coral's words.
        static func make(window: AnyHashable, agent: String, project: String, child: String, task: String?) -> Ask {
            let words = task.flatMap { raw -> String? in
                let line = AgentSendText.name(raw.replacingOccurrences(of: "\n", with: " "), limit: 80)
                    .replacingOccurrences(of: "“", with: "'").replacingOccurrences(of: "”", with: "'")
                    .replacingOccurrences(of: "\"", with: "'")
                return raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : line
            }
            return Ask(window: window, agent: AgentSendText.quotedName(agent), project: AgentSendText.name(project, limit: 40),
                       child: child, task: words)
        }
    }

    /// The card up in each window.
    private(set) var slots: [AnyHashable: Ask] = [:]
    @ObservationIgnored private var answered: [UUID: @MainActor (Choice?) -> Void] = [:]
    @ObservationIgnored private var lastMouseDown: [AnyHashable: Date] = [:]

    @ObservationIgnored var now: () -> Date = { Date() }
    @ObservationIgnored var armDelay: TimeInterval = 0.8
    /// Whether a window is the key window: the card arms only there.
    @ObservationIgnored var isKeyWindow: @MainActor (AnyHashable) -> Bool = { _ in true }
    /// Told when the card comes up, for VoiceOver.
    @ObservationIgnored var announce: @MainActor (_ words: String, _ window: AnyHashable) -> Void = { _, _ in }
    /// Whether Coral is the app in front; when it isn't, a notification says the card waits.
    @ObservationIgnored var appIsActive: @MainActor () -> Bool = { NSApp.isActive }

    /// The card `window` shows; nil when it has none.
    func asking(in window: AnyHashable) -> Ask? { slots[window] }

    /// Puts `ask` up in its window; false when one is up there already. `answered` runs once: with the person's choice,
    /// or nil when the card went any other way (its window closed, it was withdrawn).
    @discardableResult
    func ask(_ ask: Ask, answered done: @escaping @MainActor (Choice?) -> Void) -> Bool {
        guard slots[ask.window] == nil else { return false }
        var ask = ask
        ask.drawn = false
        ask.armedAt = nil
        slots[ask.window] = ask
        answered[ask.id] = done
        announce(ask.spoken, ask.window)
        if !appIsActive() { notify(ask) }
        #if DEBUG
        answerForTests(ask)
        #endif
        return true
    }

    /// The card goes with no answer (the face stopped waiting): `answered` hears nil.
    func withdraw(_ id: UUID) { finish(id, nil) }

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

    /// The card's window closed: no one can answer it there.
    func windowClosed(_ window: AnyHashable) {
        if let id = slots[window]?.id { finish(id, nil) }
        lastMouseDown[window] = nil
    }

    /// A key other than Esc and ⌘↩ went down in `window` while its card was up: the wait starts over.
    func typed(in window: AnyHashable) {
        if slots[window]?.armedAt != nil { slots[window]?.armedAt = now() }
    }

    func mouseDown(in window: AnyHashable) {
        guard slots[window] != nil else { return }
        lastMouseDown[window] = now()
    }

    /// Whether a yes of `window`'s card takes a press now (its look follows: dim until then).
    func armed(in window: AnyHashable) -> Bool { slots[window].map { armed($0, by: .key) } ?? false }

    private func armed(_ ask: Ask, by source: Source) -> Bool {
        guard let start = ask.armedAt else { return false }
        let at = start.addingTimeInterval(armDelay)
        guard now() >= at else { return false }
        // A click whose press went down before the card armed was meant for what was under it.
        guard source == .click else { return true }
        return (lastMouseDown[ask.window] ?? .distantPast) >= at
    }

    // MARK: The answer

    /// Don't allow always answers. Allow and Only this one do nothing until the card armed; a key that tried early
    /// starts the wait over.
    func answer(_ choice: Choice, by source: Source, in window: AnyHashable) {
        guard let ask = slots[window] else { return }
        if choice != .deny, !armed(ask, by: source) {
            if source == .key { typed(in: window) }
            return
        }
        finish(ask.id, choice)
    }

    private func finish(_ id: UUID, _ choice: Choice?) {
        guard let window = window(of: id) else { return }
        let run = answered.removeValue(forKey: id)
        slots[window] = nil
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.noticeID(id)])
        run?(choice)
    }

    /// For tests: every card down, nothing remembered.
    func reset() {
        for ask in slots.values { finish(ask.id, nil) }
        lastMouseDown = [:]
    }

    // MARK: Away from Coral

    private static func noticeID(_ id: UUID) -> String { "coral-agent-start-\(id.uuidString)" }

    /// "Claude 4 wants to start agents", only when macOS already lets Coral post: never macOS's own question.
    private func notify(_ ask: Ask) {
        let id = ask.id
        let body = "\(ask.agent) wants to start agents"
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            let status = await center.notificationSettings().authorizationStatus
            guard status == .authorized || status == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = "Coral Terminal"
            content.body = body
            content.subtitle = "Coral asks you first."
            content.userInfo = [Self.noticeKey: id.uuidString]
            try? await center.add(UNNotificationRequest(identifier: Self.noticeID(id), content: content, trigger: nil))
        }
    }

    /// A click on the notification: Coral comes forward with the window that shows the card.
    static func clicked(_ id: String) {
        guard let controller = WorkspaceWindowController.all.first(where: {
            shared.asking(in: AnyHashable(ObjectIdentifier($0.ui)))?.id.uuidString == id
        }) else { return }
        controller.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    #if DEBUG
    /// Debug, for a live check with no synthetic clicks: `-AgentStartCardAnswer allow|once|deny` answers the card as a
    /// key would, once it has had its full wait. Never in Release.
    private func answerForTests(_ ask: Ask) {
        guard let word = UserDefaults.standard.string(forKey: "AgentStartCardAnswer") else { return }
        let choice: Choice? = switch word {
        case "allow": .allow
        case "once": .once
        case "deny": .deny
        default: nil
        }
        guard let choice else { return }
        let delay = armDelay + 0.5
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.slots[ask.window]?.id == ask.id else { return }
                // As if drawn in the key window long enough: the live check runs in the background.
                self.slots[ask.window]?.armedAt = self.now().addingTimeInterval(-self.armDelay - 1)
                self.answer(choice, by: .key, in: ask.window)
            }
        }
    }
    #endif
}

/// The AS4 card itself: the title, what the agent wants to start, four rows, the footnote and three buttons. Drawn
/// only by the trust layer (`TrustWindowLayer`); `TrustLayerTests` holds every other file to never naming it.
struct AgentStartCard: View {
    let ask: AgentStartAsks.Ask
    let asks: AgentStartAsks
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The yeses dim until the card is armed; read on a short clock so they brighten on time.
    @State private var armed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(ask.title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilitySortPriority(2)
                Text(ask.line)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilitySortPriority(1)
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(AgentStartAsks.Ask.rows, id: \.self) { row in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Icon(.tick, size: 11, lineWidth: 2)
                            .foregroundStyle(Theme.textTertiary)
                            .accessibilityHidden(true)
                        Text(row)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.overlay(0.035), in: .rect(cornerRadius: 9))
            Text(AgentStartAsks.Ask.note)
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textTertiary)
            // One row when the three fit the card; else the yes on a row of its own under the other two, still last
            // and on the right, as macOS puts a sheet's default button.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Spacer(minLength: 8)
                    dontAllow
                    onlyThisOne
                    allow
                }
                VStack(alignment: .trailing, spacing: 8) {
                    HStack(spacing: 8) {
                        Spacer(minLength: 8)
                        dontAllow
                        onlyThisOne
                    }
                    allow
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: armed)
        }
        .padding(22)
        .frame(width: 460, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 14).fill(Theme.card)
                .shadow(color: Theme.popoverShadow, radius: 18, y: 6)
        }
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel(ask.title)
        .onAppear { asks.appeared(ask.id) }
        .onDisappear { asks.disappeared(ask.id) }
        .task(id: ask.id) {
            // How the yeses look follows the arming; the arming itself is the model's.
            while !Task.isCancelled {
                armed = asks.armed(in: ask.window)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private var dontAllow: some View {
        SheetChoiceButton(title: "Don't allow", key: "esc", style: .plain, focused: false) {
            asks.answer(.deny, by: .click, in: ask.window)
        }
    }

    private var onlyThisOne: some View {
        SheetChoiceButton(title: "Only this one", key: nil, style: .plain, focused: false) {
            asks.answer(.once, by: .click, in: ask.window)
        }
        .accessibilityAction(.default) { asks.answer(.once, by: .accessibility, in: ask.window) }
        .opacity(armed ? 1 : 0.45)
    }

    private var allow: some View {
        SheetChoiceButton(title: ask.allowTitle, key: "⌘↩", style: .coral, focused: false) {
            asks.answer(.allow, by: .click, in: ask.window)
        }
        .accessibilityLabel(ask.allowSpoken)
        // VoiceOver's press has no pointer: it answers once the card has armed, as a key does.
        .accessibilityAction(.default) { asks.answer(.allow, by: .accessibility, in: ask.window) }
        .opacity(armed ? 1 : 0.45)
        .accessibilityHint(armed ? "" : "Waits a moment before it can be pressed")
    }
}
