import SwiftUI

/// What the Chat face needs to show an ask's card in a reply (AL5): the window's asks, the tab and its agent's name.
struct AllowContext {
    let asks: AllowAsks
    let tab: String
    let agent: String
}

extension EnvironmentValues {
    @Entry var allowContext: AllowContext? = nil
}

/// The card for rules the agent was blocked from (Figma AL2, AL4, AL5): each rule with what it lets the agent do,
/// a box per rule, Allow N and Not now; once allowed, Tell <agent> to go on and Undo. The same card in the Terminal
/// face (over a rule's line, or out of the pill) and inside a Chat reply. Nothing is allowed from a key: every write
/// is a click on Allow, with every rule in view.
struct AllowRulesCard: View {
    let ask: AllowAsks.Ask
    let asks: AllowAsks
    let agent: String
    /// Over the terminal: a lifted card. In a reply: a framed box.
    var floating = true
    var onDone: () -> Void = {}

    static let width: CGFloat = 440

    @State private var picked: Set<String>

    init(ask: AllowAsks.Ask, asks: AllowAsks, agent: String, floating: Bool = true, onDone: @escaping () -> Void = {}) {
        self.ask = ask
        self.asks = asks
        self.agent = agent
        self.floating = floating
        self.onDone = onDone
        _picked = State(initialValue: Set(ask.rules.filter { $0.reach != .broad }.map(\.text)))
    }

    var body: some View {
        let state = asks.state(ask)
        VStack(alignment: .leading, spacing: 0) {
            head(state)
                .padding(.bottom, 8)
            ForEach(ask.rules, id: \.self) { rule in
                row(rule, state: state)
            }
            Rectangle().fill(Theme.hairline(0.07)).frame(height: 1)
                .padding(.top, 6)
            foot(state)
                .padding(.top, 10)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: floating ? Self.width : nil, alignment: .leading)
        .frame(maxWidth: floating ? nil : .infinity, alignment: .leading)
        .background(floating ? Theme.card : Theme.overlay(0.04), in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(floating ? Theme.cardHairline : Theme.hairline(0.08),
                                                                lineWidth: 1))
        .shadow(color: floating ? Theme.cardShadow : .clear, radius: 14, y: 6)
        .animation(Motion.hover, value: state)
        .animation(Motion.hover, value: picked)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(agent) asks to allow \(ask.rules.count == 1 ? "1 rule" : "\(ask.rules.count) rules")")
    }

    private var selectable: [AllowRule] { ask.rules.filter { $0.reach != .broad } }
    private var chosen: [AllowRule] { selectable.filter { picked.contains($0.text) } }

    @ViewBuilder
    private func head(_ state: AllowAsks.State) -> some View {
        HStack(spacing: 8) {
            if case .allowed(let added) = state {
                Text("✓").font(TypeScale.rowTitle).foregroundStyle(Theme.doneText)
                Text("Allowed \(count(max(added.count, allowedHere))) in \(ask.target.scope)")
                    .font(TypeScale.rowTitle)
                    .foregroundStyle(Theme.textStrong)
            } else {
                Circle().fill(Theme.needs).frame(width: 7, height: 7).accessibilityHidden(true)
                Text(selectable.isEmpty ? "\(agent) asks to allow too much" : "Allow in \(ask.target.scope)?")
                    .font(TypeScale.rowTitle)
                    .foregroundStyle(Theme.textStrong)
            }
            Spacer(minLength: 12)
            Text(ask.target.shown)
                .font(TypeScale.mono(11.5))
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .truncationMode(.head)
        }
    }

    /// The rules this ask has that are in the file now.
    private var allowedHere: Int { ask.rules.filter { asks.isAllowed($0, in: ask) }.count }

    private func count(_ n: Int) -> String { n == 1 ? "1 rule" : "\(n) rules" }

    @ViewBuilder
    private func row(_ rule: AllowRule, state: AllowAsks.State) -> some View {
        let broad = rule.reach == .broad
        let on = picked.contains(rule.text)
        let allowed: Bool = if case .allowed = state { asks.isAllowed(rule, in: ask) } else { false }
        HStack(spacing: 10) {
            if allowed {
                Text("✓").font(TypeScale.small).foregroundStyle(Theme.doneText).frame(width: 15)
            } else if broad {
                Text("–").font(TypeScale.small).foregroundStyle(Theme.textTertiary).frame(width: 15)
            } else {
                // The row takes the click (below), so the box and the words toggle alike.
                Checkbox(on: on)
                    .opacity(isOpen(state) ? 1 : 0.5)
            }
            // Isolated left to right, so letters of a right-to-left script inside can't reorder what shows.
            Text("\u{2066}" + rule.text + "\u{2069}")
                .font(TypeScale.mono(12.5))
                .foregroundStyle(allowed || on || broad ? Theme.textPrimary : Theme.textTertiary)
                .lineLimit(2)
                .truncationMode(.middle)
            Spacer(minLength: 10)
            Text(rule.meaning)
                .font(TypeScale.small)
                .foregroundStyle(rule.reach == .reads ? Theme.textTertiary : Theme.needsText)
                .fixedSize()
        }
        .padding(.vertical, 6)
        .contentShape(.rect)
        .onTapGesture {
            guard !broad, !allowed, isOpen(state) else { return }
            if on { picked.remove(rule.text) } else { picked.insert(rule.text) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(rule.text), \(rule.meaning)\(allowed ? ", allowed" : broad ? ", too broad" : "")")
        .accessibilityAddTraits(broad || allowed ? [] : .isButton)
        .accessibilityValue(broad || allowed ? "" : on ? "on" : "off")
    }

    private func isOpen(_ state: AllowAsks.State) -> Bool {
        switch state {
        case .open, .failed: true
        case .saving, .allowed, .dismissed: false
        }
    }

    @ViewBuilder
    private func foot(_ state: AllowAsks.State) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if case .failed(let words) = state {
                Text(words)
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.failure)
            }
            HStack(spacing: 8) {
                switch state {
                case .allowed:
                    CTButton("Tell \(agent) to go on", style: .coral) {
                        asks.tellGoOn(ask)
                        onDone()
                    }
                    CTButton("Undo") { asks.undo(ask) }
                case .open, .failed, .saving, .dismissed:
                    if selectable.isEmpty {
                        CTButton("Ask \(agent) for narrower rules", style: .coral) {
                            asks.askNarrower(ask)
                            onDone()
                        }
                    } else {
                        CTButton(chosen.count == selectable.count && chosen.count > 1 ? "Allow all \(chosen.count)"
                                    : "Allow \(chosen.count)", style: .coral) {
                            asks.allow(ask, rules: chosen)
                        }
                        .disabled(chosen.isEmpty || state == .saving)
                        .opacity(chosen.isEmpty ? 0.5 : 1)
                        CTButton("Not now") {
                            asks.dismiss(ask)
                            onDone()
                        }
                    }
                }
                Spacer(minLength: 8)
                Button("Open \((ask.target.shown as NSString).lastPathComponent)") { asks.openFile(ask) }
                    .buttonStyle(.plain)
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textSecondary)
            }
            Text(note(state))
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
        }
    }

    private func note(_ state: AllowAsks.State) -> String {
        if case .allowed = state { return "\(agent) can use them now. Undo takes them out." }
        if selectable.isEmpty { return "Too broad for one click. You can still add it by hand." }
        if ask.rules.contains(where: { $0.reach == .broad }) { return "Rules marked – are too broad for one click." }
        return "Coral adds them to \(ask.target.shown). \(agent) can use them at once."
    }
}

/// At the foot of a Claude Code tab's terminal (Figma AL1, AL3): "Claude 1 was blocked · 3 rules to allow" and
/// Review, which opens the card above it; once allowed, Undo and Tell Claude 1 to go on. Gone once the person sends
/// something.
struct AllowPill: View {
    let ask: AllowAsks.Ask
    let asks: AllowAsks
    let agent: String
    // Debug renders: `-SampleAllowOpen 1` shows the card already open.
    @State private var open = AllowPill.startsOpen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static var startsOpen: Bool {
        #if DEBUG
        LaunchArgument.integer("SampleAllowOpen") == 1
        #else
        false
        #endif
    }

    var body: some View {
        VStack(spacing: 10) {
            if open {
                AllowRulesCard(ask: ask, asks: asks, agent: agent) { withAnimation(Motion.standard) { open = false } }
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
            }
            pill
        }
        .animation(Motion.standard, value: open)
        .animation(Motion.hover, value: asks.state(ask))
    }

    private var pill: some View {
        HStack(spacing: 10) {
            switch asks.state(ask) {
            case .allowed(let added):
                Text("✓").font(TypeScale.rowTitle).foregroundStyle(Theme.doneText)
                Text("Allowed \(count(added.isEmpty ? ask.rules.count : added.count)) in \(ask.target.scope)")
                    .font(TypeScale.rowTitle)
                    .foregroundStyle(Theme.textStrong)
                CTButton("Undo") { asks.undo(ask) }
                CTButton("Tell \(agent) to go on", style: .coral) { asks.tellGoOn(ask) }
            default:
                Circle().fill(Theme.needs).frame(width: 7, height: 7).accessibilityHidden(true)
                Text("\(agent) was blocked · \(count(ask.rules.count)) to allow")
                    .font(TypeScale.rowTitle)
                    .foregroundStyle(Theme.textStrong)
                CTButton(open ? "Hide" : "Review", style: .coral) { open.toggle() }
            }
            Button {
                asks.dismiss(ask)
            } label: {
                Icon(.cancel, .caption).foregroundStyle(Theme.textTertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 6)
        .background(Theme.card, in: .capsule)
        .overlay(Capsule().strokeBorder(Theme.cardHairline, lineWidth: 1))
        .shadow(color: Theme.cardShadow, radius: 16, y: 8)
        .accessibilityElement(children: .contain)
    }

    private func count(_ n: Int) -> String { n == 1 ? "1 rule" : "\(n) rules" }
}

/// In a Chat reply that asks for rules (AL5): the card, or once put off with Not now, one line to bring it back.
struct AllowRulesBlock: View {
    let item: ChatItem
    @Environment(\.allowContext) private var context

    var body: some View {
        if let context, let ask = context.asks.ask(in: item, tab: context.tab) {
            if context.asks.state(ask) == .dismissed {
                HStack(spacing: 8) {
                    Text(ask.rules.count == 1 ? "1 rule not allowed" : "\(ask.rules.count) rules not allowed")
                        .font(TypeScale.small)
                        .foregroundStyle(Theme.textTertiary)
                    Button("Review") { context.asks.reopen(ask) }
                        .buttonStyle(.plain)
                        .font(TypeScale.small)
                        .foregroundStyle(Theme.coralText)
                }
                .transition(.opacity)
            } else {
                AllowRulesCard(ask: ask, asks: context.asks, agent: context.agent, floating: false)
                    .transition(.opacity)
            }
        }
    }
}

/// The card on lines the agent asked the person to put in a file (Figma FE1): whose lines and for which file, the
/// lines, then Add to <file> (opens it on the right with them at the end, unsaved), Open and Copy. Nothing is
/// written from here: Save in the pane does that.
struct FileAddCard: View {
    let add: FileAdd
    let agent: String
    let addLines: () -> Void
    let open: () -> Void
    let copy: () -> Void

    static let width: CGFloat = 384

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(add.lines.count == 1 ? "\(agent) wrote 1 line for \(add.file)" : "\(agent) wrote \(add.lines.count) lines for \(add.file)")
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
            ScrollView(.vertical) {
                Text("\u{2066}" + add.lines.joined(separator: "\n") + "\u{2069}")
                    .font(TypeScale.mono(12))
                    .foregroundStyle(Theme.textPrimary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 140)
            .fixedSize(horizontal: false, vertical: true)
            .background(Theme.overlay(0.05), in: .rect(cornerRadius: 6))
            HStack(spacing: 8) {
                if add.appends {
                    CTButton("Add to \((add.file as NSString).lastPathComponent)", style: .coral, action: addLines)
                    CTButton("Open", action: open)
                } else {
                    CTButton("Open \((add.file as NSString).lastPathComponent)", style: .coral, action: open)
                }
                CTButton("Copy", action: copy)
            }
            Text(FileEdits.isEnvFile(add.file) ? "You type the values on the right. They stay out of the chat."
                 : add.appends ? "Add puts them at the end. Nothing saves until you do." : "Copy them in where they go.")
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(12)
        .frame(width: Self.width, alignment: .leading)
        .background(Theme.card, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardHairline, lineWidth: 1))
        .shadow(color: Theme.cardShadow, radius: 14, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(agent) wrote \(add.lines.count) lines for \(add.file)")
    }
}

/// Under a Chat reply that asks to add lines to a file (FE1): Add to <file> (or Open) for each.
struct FileAddsBlock: View {
    let item: ChatItem
    @Environment(\.allowContext) private var context

    var body: some View {
        if let context {
            let adds = context.asks.adds(in: item)
            if !adds.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(adds, id: \.self) { add in
                        HStack(spacing: 8) {
                            if add.appends {
                                CTButton(add.lines.count == 1 ? "Add 1 line to \(add.file)" : "Add \(add.lines.count) lines to \(add.file)",
                                         style: .coral) { context.asks.add(add, tab: context.tab) }
                            } else {
                                CTButton("Open \(add.file)") { context.asks.open(add, tab: context.tab) }
                            }
                            if FileEdits.isEnvFile(add.file) {
                                Text("You type the values on the right.")
                                    .font(TypeScale.small)
                                    .foregroundStyle(Theme.textTertiary)
                            }
                        }
                    }
                }
                .transition(.opacity)
            }
        }
    }
}
