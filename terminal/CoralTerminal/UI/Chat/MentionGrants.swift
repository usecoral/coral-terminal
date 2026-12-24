import Foundation
import Observation

/// One mention that was sent: this agent may send that tab one message, for this run of both. In memory only.
struct MentionGrant: Identifiable, Equatable, Sendable {
    enum State: Equatable, Sendable {
        /// Nothing was sent on it yet.
        case waiting
        /// Its message waits for the other agent's stop, by the message's nonce.
        case held(nonce: String, preview: String)
        case sent(preview: String, at: Date)
        /// Its message never went in: the other agent quit or changed first.
        case failed
    }

    let id: UUID
    let from: String
    let to: String
    /// The agent in each tab when the person mentioned it (`MentionGrants.current`): another one there ends it.
    let fromRun: String
    let toRun: String
    let title: String
    let made: Date
    /// The sender's conversation, once known: a new one there (/clear) never saw the mention.
    var session: String?
    var state: State = .waiting

    var isOpen: Bool { state == .waiting }
}

/// T5.24: a window's mentions. The ones in its message boxes, and what each sent one lets the chat's agent do.
///
/// The rule: the person's mention is the permission. It is made only by a message the person sent with a mention they
/// picked or pasted (never by words that look like one), it covers one message from that agent to that tab, never
/// reading, stopping or answering, and it ends when used, cancelled, a day old, or when either agent gives way to
/// another. Nothing is saved: a relaunch ends them all.
@MainActor
@Observable
final class MentionGrants {
    nonisolated static let lifetime: TimeInterval = 24 * 60 * 60

    // MARK: The message box

    private(set) var boxes: [String: [AgentMention]] = [:]

    /// The person picked or pasted `mention` in `tab`'s box, or a message that didn't go out brought it back.
    func put(_ mentions: [AgentMention], in tab: String) {
        guard !mentions.isEmpty else { return }
        var list = boxes[tab] ?? []
        // Picked again, the newer one counts: the same words may name a newer agent there.
        for mention in mentions {
            list.removeAll { $0.token == mention.token }
            list.append(mention)
        }
        boxes[tab] = list
    }

    /// Those `text` still holds.
    func used(in text: String, of tab: String) -> [AgentMention] { AgentMention.used(in: text, boxes[tab] ?? []) }

    func clearBox(_ tab: String) {
        if boxes[tab] != nil { boxes[tab] = nil }
    }

    // MARK: Grants

    private(set) var grants: [MentionGrant] = []

    /// The run of a tab's agent now; nil when the tab or its agent is gone.
    @ObservationIgnored var run: @MainActor (String) -> String? = { _ in nil }
    /// The conversation it is in, when known.
    @ObservationIgnored var session: @MainActor (String) -> String? = { _ in nil }
    /// Agents can start agents is on.
    @ObservationIgnored var isOn: @MainActor () -> Bool = { true }

    /// How many agents left each tab. A tab keeps its launch when its agent quits, so the run alone would let the next
    /// one typed there pass for it.
    private(set) var left: [String: Int] = [:]

    /// Which agent is in `tab` now: its run, and how many left the tab before it.
    func current(_ tab: String) -> String? { run(tab).map { "\($0)#\(left[tab] ?? 0)" } }

    /// The tab's agent quit: whatever was allowed to it or about it ends.
    func agentGone(_ tab: String) { left[tab, default: 0] += 1 }

    /// The tab's agent is heard: its grants bind to the first conversation seen, and go when it starts another.
    func heard(_ tab: String) {
        guard grants.contains(where: { $0.from == tab }), let now = session(tab) else { return }
        grants.removeAll { $0.from == tab && $0.session != nil && $0.session != now }
        for i in grants.indices where grants[i].from == tab && grants[i].session == nil { grants[i].session = now }
    }

    /// Both agents run and the other is still the one the person mentioned, so a mention sent now allows something.
    func canGrant(_ mention: AgentMention, from: String) -> Bool {
        isOn() && mention.tab != from && current(from) != nil && mention.run != nil && current(mention.tab) == mention.run
    }

    /// The person's message with these mentions goes to `from`'s agent now. A new mention of the same tab takes the
    /// place of one still unused. Returns what was made, to take back if the message doesn't go in.
    @discardableResult
    func grant(_ mentions: [AgentMention], from: String, now: Date = Date()) -> [UUID] {
        guard let fromRun = current(from) else { return [] }
        var made: [UUID] = []
        for mention in mentions where canGrant(mention, from: from) {
            guard let toRun = mention.run else { continue }
            grants.removeAll { $0.from == from && $0.to == mention.tab && $0.isOpen }
            let grant = MentionGrant(id: UUID(), from: from, to: mention.tab, fromRun: fromRun, toRun: toRun,
                                     title: mention.title, made: now, session: session(from))
            grants.append(grant)
            made.append(grant.id)
        }
        return made
    }

    /// The unused grant that lets `from` send `to` a message now; nil for none.
    func open(from: String, to: String, now: Date = Date()) -> MentionGrant? {
        grants.last { $0.from == from && $0.to == to && $0.isOpen && isLive($0, now: now) }
    }

    /// Whether the person mentioned `to` to `from` before, and that one message is used.
    func isUsed(from: String, to: String) -> Bool {
        grants.contains { $0.from == from && $0.to == to && !$0.isOpen && current(from) == $0.fromRun }
    }

    /// Both agents are still the ones the person meant, and it isn't a day old.
    func isLive(_ grant: MentionGrant, now: Date = Date()) -> Bool {
        current(grant.from) == grant.fromRun && current(grant.to) == grant.toRun
            && (grant.session == nil || session(grant.from) == nil || grant.session == session(grant.from))
            && now.timeIntervalSince(grant.made) < Self.lifetime
    }

    /// Its one message is on its way.
    func use(_ id: UUID, nonce: String, preview: String) {
        guard let i = grants.firstIndex(where: { $0.id == id && $0.isOpen }) else { return }
        grants[i].state = .held(nonce: nonce, preview: preview)
    }

    /// Whether `nonce` is a mention's message, and if so whether the agent it is for is still there.
    func targetHolds(nonce: String) -> Bool? {
        grants.first { if case .held(nonce, _) = $0.state { true } else { false } }.map { current($0.to) == $0.toRun }
    }

    /// How the message ended.
    func ended(nonce: String, _ outcome: AgentSendQueue.Outcome, at now: Date = Date()) {
        guard let i = grants.firstIndex(where: { if case .held(nonce, _) = $0.state { true } else { false } }),
              case .held(_, let preview) = grants[i].state else { return }
        switch outcome {
        case .sent, .pasted, .unconfirmed: grants[i].state = .sent(preview: preview, at: now)
        // The person's Cancel, here or on the other tab's strip.
        case .cancelled: grants.remove(at: i)
        default: grants[i].state = .failed
        }
    }

    /// Cancel or Dismiss on the receipt. Returns the nonce of a message to take out of the queue.
    func cancel(_ id: UUID) -> String? {
        guard let i = grants.firstIndex(where: { $0.id == id }) else { return nil }
        // Its message says how it ended itself: it may be going in this moment.
        if case .held(let nonce, _) = grants[i].state { return nonce }
        grants.remove(at: i)
        return nil
    }

    /// The person's message didn't go in: what it allowed never was.
    func takeBack(_ ids: [UUID]) { grants.removeAll { ids.contains($0.id) && $0.isOpen } }

    /// Agents can start agents went off: nothing unused stays.
    func endOpen() { grants.removeAll(where: \.isOpen) }

    /// A closed tab's own grants go. One to a closed tab stays as its receipt.
    func tabClosed(_ tab: String) {
        clearBox(tab)
        grants.removeAll { $0.from == tab }
    }

    /// Where a receipt shows: one still under way at the end, one sent after the newest entry from before it (nil:
    /// further up than what is loaded).
    nonisolated static func place(_ grant: MentionGrant, entries: [(id: String, at: Date?)], hasOlder: Bool) -> Place? {
        guard case .sent(_, let at) = grant.state else { return .end }
        let timed = entries.compactMap { entry in entry.at.map { (id: entry.id, at: $0) } }
        guard let first = timed.first else { return .end }
        guard at >= first.at else { return hasOlder ? nil : .top }
        guard let last = timed.last(where: { $0.at <= at }), last.id != entries.last?.id else { return .end }
        return .after(last.id)
    }

    enum Place: Hashable, Sendable { case top, after(String), end }
}
