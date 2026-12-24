import SwiftUI

/// What Chat needs to show mentions (T5.24): the window's grants, and the other tabs by id.
@MainActor
struct ChatMentions {
    let grants: MentionGrants
    let tab: (String) -> TabItem?
    let open: (String) -> Void
    /// Takes a message still waiting out of the other tab's queue.
    let cancel: (MentionGrant) -> Void
}

extension EnvironmentValues {
    @Entry var chatMentions: ChatMentions? = nil
}

/// Figma AM4: each mention's receipt in the chat that was given it.
@MainActor
struct MentionPlacement {
    private var placed: [MentionGrants.Place: [MentionGrant]] = [:]
    private let mentions: ChatMentions?
    private let agent: String

    init(tab: TabItem, items: [ChatItem], hasOlder: Bool, mentions: ChatMentions?) {
        self.mentions = mentions
        agent = tab.shortName
        guard let mine = mentions?.grants.grants.filter({ $0.from == tab.id }), !mine.isEmpty else { return }
        let entries = items.map { (id: $0.id, at: $0.entry.at) }
        for grant in mine {
            guard let place = MentionGrants.place(grant, entries: entries, hasOlder: hasOlder) else { continue }
            placed[place, default: []].append(grant)
        }
    }

    @ViewBuilder
    func view(_ place: MentionGrants.Place) -> some View {
        if let mentions {
            ForEach(placed[place] ?? []) { grant in
                MentionReceipt(grant: grant, agent: agent, mentions: mentions)
                    .askCardTransition()
            }
        }
    }
}

/// What a receipt says. Pure.
enum MentionWords {
    /// `live`: both agents are still the ones the person meant.
    static func title(_ grant: MentionGrant, name: String, live: Bool) -> String {
        switch grant.state {
        case .waiting: live ? "Will message \(name)" : "Didn't message \(name)"
        case .held: "Will message \(name)"
        case .sent: "Sent to \(name)"
        case .failed: "Didn't reach \(name)"
        }
    }

    static func line(_ grant: MentionGrant, agent: String, live: Bool, now: Date = Date()) -> String {
        switch grant.state {
        case .waiting: live ? "One message, when \(agent) is ready" : "It was one message, for the two agents as they were"
        case .held(_, let preview): "\u{201C}\(firstLine(preview))\u{201D} · goes in when it stops"
        case .sent(let preview, let at): "\u{201C}\(firstLine(preview))\u{201D} · \(PromptBubble.time(at, now: now))"
        case .failed: "It quit or started over first. Mention it again to retry."
        }
    }

    private static func firstLine(_ text: String) -> String {
        text.split(separator: "\n").first.map(String.init) ?? ""
    }
}

/// "Will message Fix flaky auth test · Cancel", which becomes "Sent to …" in place.
struct MentionReceipt: View {
    let grant: MentionGrant
    /// The chat's own agent, "Claude".
    let agent: String
    let mentions: ChatMentions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let target = mentions.tab(grant.to)
        let live = mentions.grants.isLive(grant)
        let title = MentionWords.title(grant, name: target?.otherName ?? grant.title, live: live)
        let line = MentionWords.line(grant, agent: agent, live: live)
        HStack(spacing: 12) {
            if let target {
                AgentMark(kind: target.kind, status: target.status, background: target.inBackground, size: 22)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                Text(line)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textTertiary)
            }
            .contentTransition(.opacity)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            switch grant.state {
            case .waiting, .held:
                MentionChip(title: live || grant.state != .waiting ? "Cancel" : "Dismiss",
                            hint: "\(agent) can't message it then") { mentions.cancel(grant) }
                    .transition(.opacity)
            case .sent:
                if target != nil {
                    MentionChip(title: "Open", hint: "Opens that chat") { mentions.open(grant.to) }
                        .transition(.opacity)
                }
            case .failed:
                MentionChip(title: "Dismiss", hint: "Takes this line away") { mentions.cancel(grant) }
                    .transition(.opacity)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.vertical, 12)
        .background(Theme.dynamic(light: (0xFFFFFF, 1), dark: (0x0C0C0E, 1)), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline(0.07), lineWidth: 1))
        .animation(reduceMotion ? Motion.hover : .easeOut(duration: 0.18), value: grant.state)
        .textSelection(.disabled)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title). \(line)")
    }
}

private struct MentionChip: View {
    let title: String
    let hint: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(hovering ? Theme.textPrimary : Theme.textSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Theme.overlay(hovering ? 0.09 : 0.05), in: .rect(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.hairline(0.07), lineWidth: 1))
                .contentShape(.rect(cornerRadius: 7))
        }
        .buttonStyle(PressStyle())
        .fixedSize()
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityHint(hint)
    }
}

/// Figma AM5: a message another agent sent here. Outlined, not filled as the person's own are, with the sender's mark
/// and "From Search p95 under 200 ms · 9:36", which opens that chat. The words are plain text, never styled.
struct AgentMessageBubble: View {
    let mark: ModSendMark
    /// The message without Coral's frame (`AgentSendText.body`).
    let text: String
    @Environment(\.chatMentions) private var mentions
    @State private var hovering = false

    var body: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 16, bottomTrailingRadius: 6,
                                           topTrailingRadius: 16)
        let sender = mentions?.tab(mark.sender.id)
        let name = sender?.otherName ?? PreviewPolicy.agentWord(mark.sender.name)
        let time = PromptBubble.time(mark.at)
        VStack(alignment: .trailing, spacing: 6) {
            Button { mentions?.open(mark.sender.id) } label: {
                HStack(spacing: 6) {
                    if let sender {
                        AgentMark(kind: sender.kind, status: sender.status, background: sender.inBackground, size: 16)
                    }
                    Text("From \(name) · \(time)")
                        .font(TypeScale.small)
                        .foregroundStyle(hovering && sender != nil ? Theme.textPrimary : Theme.textSecondary)
                        .lineLimit(1)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(sender == nil)
            .onHover { over in withAnimation(Motion.hover) { hovering = over } }
            .accessibilityLabel("From \(name), another agent, \(time)")
            .accessibilityHint(sender == nil ? "" : "Opens that chat")
            Text(TextDirection.shown(text, in: TextDirection.layout(text)))
                .font(TypeScale.prompt)
                .lineSpacing(3)
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .readingDirection(of: text)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .overlay(shape.strokeBorder(Theme.hairline(0.16), lineWidth: 1))
        }
        .padding(.leading, 64)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .contain)
    }
}
