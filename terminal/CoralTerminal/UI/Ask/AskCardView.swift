import CoralKit
import SwiftUI

/// One ask card in the v2 look, for any kind of ask. It reads `state` and calls its actions; keys reach it
/// through `askKeys(_:)` (or `AskCardState.handle(_:)`) on whatever view holds the keyboard focus.
///
/// The card doesn't animate itself in or out: the view that inserts it applies `askCardTransition()`.
struct AskCardView: View {
    let state: AskCardState
    /// Q8: the agent's last message above the card. Off where the transcript already shows it.
    var showsContext = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.askKeysRing) private var keysRing
    /// The look of the window around it (L7). The card shows none of it.
    @Environment(\.look) private var look
    @State private var width: CGFloat = AskStyle.maxWidth

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if showsContext, case .questions(let q) = state.request.content, let context = q.context {
                ReplyBlocks(blocks: ReplyBlock.make(context))
                    .environment(\.chatColumnWidth, width)
            }
            card
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    RoundedRectangle(cornerRadius: AskStyle.cardRadius, style: .continuous)
                        .fill(LinearGradient(colors: [AskStyle.cardTop, AskStyle.cardBottom],
                                             startPoint: .top, endPoint: .bottom))
                        // Its wash lies on Coral's own canvas, not on a look's: the card's words were chosen for it.
                        .background { if look != nil { RoundedRectangle(cornerRadius: AskStyle.cardRadius, style: .continuous).fill(AskStyle.canvas) } }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: AskStyle.cardRadius, style: .continuous)
                        .strokeBorder(AskStyle.cardHairline, lineWidth: 1)
                }
                .clipShape(.rect(cornerRadius: AskStyle.cardRadius, style: .continuous))
                .overlay { AskKeysRing(shown: keysRing) }
                .environment(\.look, nil)
        }
        .frame(maxWidth: AskStyle.maxWidth, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .environment(\.askMotion, AskStyle.motion(reduceMotion))
    }

    @ViewBuilder private var card: some View {
        let agent = state.request.agent
        switch state.request.content {
        case .questions(let q):
            QuestionCard(state: state, ask: q, agent: agent)
        case .secret(let ask):
            SecretCard(state: state, ask: ask, agent: agent)
        case .plan(let p):
            PlanCard(state: state, plan: p, agent: agent)
        case .command(let p):
            CommandCard(state: state, permission: p, agent: agent)
        case .fileChange(let f):
            FileChangeCard(state: state, change: f, agent: agent)
        case .website(let p):
            WebsiteCard(state: state, permission: p, agent: agent)
        case .tool(let t):
            ToolCard(state: state, tool: t, agent: agent)
        case .form(let f):
            FormCard(state: state, form: f, agent: agent)
        case .autoModeStop(let p):
            AutoModeCard(state: state, permission: p, agent: agent)
        case .moreAccess(let a):
            MoreAccessCard(state: state, access: a, agent: agent)
        }
    }
}

extension EnvironmentValues {
    /// The animation every card change uses (the standard spring, or a fade with Reduce Motion).
    @Entry var askMotion: Animation = Motion.standard
    /// False while a sidebar list has the keys (5k): the focused option turns a flat gray.
    @Entry var askCardActive = true
    /// While inactive: ↵ in the sidebar's tab list goes into this card, so the hint says so ("↵ to answer here").
    @Entry var askEnterAnswers = false
    /// The card has ↑ ↓ ↵ (`AskKeyRoute.cardHasArrowKeys`): its keys ring shows.
    @Entry var askKeysRing = false
}

/// The coral ring 3 pt outside the card while it has the keys, the same ring the sidebar row draws when its
/// list has them: one visible focus at a time. It fades with the hover motion; with Reduce Motion it just
/// shows. Whoever holds the card leaves room around it (`room`).
struct AskKeysRing: View {
    let shown: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Focus rings show only in the window in front, as macOS draws them.
    @Environment(\.controlActiveState) private var active

    /// How far the ring reaches past the card's edge, its stroke included.
    static let room: CGFloat = 5

    var body: some View {
        let shown = shown && active == .key
        ZStack {
            if shown {
                RoundedRectangle(cornerRadius: AskStyle.cardRadius + 3, style: .continuous)
                    .stroke(Theme.coralText, lineWidth: 2)
                    .padding(-3)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : Motion.hover, value: shown)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Sends the keys this view receives to the card. Put it on the view that holds the keyboard focus.
    func askKeys(_ state: AskCardState) -> some View { modifier(AskKeys(state: state)) }
}

private struct AskKeys: ViewModifier {
    let state: AskCardState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.onKeyPress(phases: [.down, .repeat]) { press in
            state.handle(press, reduceMotion: reduceMotion)
        }
    }
}

/// The card's first row: the agent's mark with the amber ring, who asks, an optional tag, and where else it
/// can be answered.
struct AskHeader: View {
    let agent: AskAgent
    let title: String
    var tag: AskTag?
    /// More tags after `tag` ("New", "60 lines").
    var tags: [AskTag] = []
    /// "Or answer in Terminal". The island and iPhone join it once Coral.app shares asks with the terminal (T3.2);
    /// until then nothing else can answer. Secrets are only answered in Terminal.
    var elsewhere = true

    var body: some View {
        HStack(spacing: 8) {
            AgentMark(kind: agent.kind, status: .needsYou, size: 22)
            // Cut in the middle, so a long file name keeps its end.
            Text(title)
                .font(AskStyle.headerFont)
                .foregroundStyle(AskStyle.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(2)
            if let tag { tag.layoutPriority(2) }
            ForEach(Array(tags.enumerated()), id: \.offset) { $0.element.layoutPriority(2) }
            Spacer(minLength: 12)
            if elsewhere {
                Text("Or answer in Terminal")
                    .font(AskStyle.elsewhereFont)
                    .foregroundStyle(AskStyle.tertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The question or the main line of a card: 16 semibold.
struct AskTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    @Environment(\.layoutDirection) private var direction

    var body: some View {
        Text(TextDirection.shown(text, in: direction))
            .font(AskStyle.questionFont)
            .tracking(-0.2)
            .foregroundStyle(AskStyle.primary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A plain line under the main content: the agent's reason, what a choice does.
struct AskLine: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(AskStyle.bodyFont)
            .foregroundStyle(AskStyle.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Runs a card action with the card's animation.
struct AskAct {
    let animation: Animation
    func callAsFunction(_ body: () -> Void) { withAnimation(animation, body) }
}

extension EnvironmentValues {
    var askAct: AskAct { AskAct(animation: askMotion) }
}
