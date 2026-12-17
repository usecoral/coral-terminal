import CoralCrash
import SwiftUI

/// The "Rate Coral Terminal" card (Figma RV1 to RV4): one card at the window's top right, under the bar, that becomes
/// each step in turn, its height animating and its content cross-fading. Not a sheet: nothing dims, and the terminal
/// keeps the keys until the person clicks in the card (`RatingAsk.hasKeys`).
struct RatingCard: View {
    @Bindable var ask: RatingAsk
    @FocusState private var focus: RatingAsk.Field?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Stars under the pointer on RV2: the fill previews up to it.
    @State private var hovered = 0

    static let width: CGFloat = 380

    var body: some View {
        // Old and new steps overlap while they cross-fade; the card's height springs to the new one.
        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 12) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .transition(.opacity)
                .id(stepID)
        }
        .padding(18)
        .frame(width: Self.width, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 14).fill(Theme.card)
                .shadow(color: Theme.popoverShadow, radius: 20, y: 10)
        }
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .clipShape(.rect(cornerRadius: 14))
        .animation(reduceMotion ? .easeOut(duration: 0.18) : .spring(duration: 0.3, bounce: 0.1), value: stepID)
        .animation(reduceMotion ? nil : Motion.standard, value: ask.problem)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(stepLabel)
        // The ring moves focus into a field only while the card has the keys.
        .onChange(of: ask.field, initial: true) { _, field in if ask.hasKeys || field == nil { focus = field } }
        .onChange(of: focus) { _, field in
            ask.fieldFocused = field != nil
            // A click in a field moves the ring there too.
            if let field { ask.ring = field == .text ? .text : field == .email ? .email : .handle }
        }
    }

    /// The step, with RV3a and RV3b told apart, so the card cross-fades between them.
    private var stepID: String {
        switch ask.stage {
        case .updated: "updated"
        case .stars: "stars"
        case .form: ask.loves ? "love" : "off"
        case .sent: ask.loves ? "sentLove" : "sentOff"
        }
    }

    private var stepLabel: String {
        switch ask.stage {
        case .updated: "Coral Terminal updated to \(ask.version)"
        case .stars, .form, .sent: "Rate Coral Terminal"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch ask.stage {
        case .updated: updated
        case .stars: starsStep
        case .form: form
        case .sent: sent
        }
    }

    // MARK: RV1

    @ViewBuilder
    private var updated: some View {
        HStack {
            Text("Updated to \(ask.version)")
                .font(TypeScale.name)
                .foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            close
        }
        if !ask.highlights.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(ask.highlights.enumerated()), id: \.offset) { _, line in
                    HStack(spacing: 9) {
                        Circle().fill(Theme.coral).frame(width: 5, height: 5)
                            .accessibilityHidden(true)
                        Text(line)
                            .font(TypeScale.body)
                            .foregroundStyle(Theme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        Button {
            ask.press(.seeAll)
        } label: {
            Text("See all ↗")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.workingText)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .ring(ask, .seeAll, radius: 5)
        .accessibilityLabel("See all changes on usecoral.app")
    }

    // MARK: RV2

    @ViewBuilder
    private var starsStep: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Enjoying Coral Terminal?")
                .font(TypeScale.name)
                .foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Text("Coral sends us nothing, so we only know how it's going if you tell us.")
                .font(TypeScale.body)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: 10) {
            ForEach(1...5, id: \.self) { n in
                StarButton(ask: ask, n: n, size: 34, lit: n <= max(hovered, ask.stars))
                    .onHover { over in
                        withAnimation(Motion.hover) { hovered = over ? n : (hovered == n ? 0 : hovered) }
                    }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Stars")
        HStack(spacing: 18) {
            Button("Not now") { ask.press(.notNow) }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .ring(ask, .notNow, radius: 4)
                .help("Ask again in a couple of months")
            Button("Don't ask again") { ask.press(.never) }
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textTertiary)
                .ring(ask, .never, radius: 4)
        }
    }

    // MARK: RV3a, RV3b

    @ViewBuilder
    private var form: some View {
        HStack {
            HStack(spacing: 3) {
                ForEach(1...5, id: \.self) { n in
                    StarButton(ask: ask, n: n, size: 16, lit: n <= ask.stars)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(ask.stars) of 5 stars")
            Spacer(minLength: 8)
            close
        }
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(ask.loves ? "You made us blush!" : "Thanks for being honest")
                    .font(TypeScale.name)
                    .foregroundStyle(Theme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                // Reduce Motion: one 🥰 scales in instead of the rain.
                if ask.loves, reduceMotion { Blush(size: 18) }
            }
            Text(ask.loves ? "Thank you. What do you love most?" : "What's off?")
                .font(TypeScale.body)
                .foregroundStyle(Theme.textSecondary)
        }
        ChipFlow(spacing: 6) {
            ForEach(ask.choices, id: \.self) { pick in
                PickChip(ask: ask, pick: pick)
            }
        }
        field("Anything else? (optional)", text: $ask.text, field: .text, multiline: true)
        HStack(spacing: 8) {
            field("Email (optional)", text: $ask.email, field: .email)
            field("X handle (optional)", text: $ask.handle, field: .handle)
        }
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { ask.quoteOK }, set: { ask.setQuote($0) })) {
                Text("OK to quote me on usecoral.app")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textPrimary)
            }
            .toggleStyle(.checkbox)
            .disabled(!ask.hasWords)
            .opacity(ask.hasWords ? 1 : 0.5)
            .animation(.easeOut(duration: 0.15), value: ask.hasWords)
            .ring(ask, .quote, radius: 5)
            .help(ask.hasWords ? "" : "Write a few words first")
            QuoteChoice(ask: ask)
                .padding(.leading, 22)
        }
        Text(ask.whatWeGet)
            .font(TypeScale.small)
            .foregroundStyle(Theme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(ask.whatWeGet)
        if let problem = ask.problem {
            Text(problem)
                .font(TypeScale.small)
                .foregroundStyle(Theme.failure)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4)))
        }
        HStack {
            Spacer()
            SheetChoiceButton(title: ask.sending ? "Sending…" : "Send", key: "⌘↵", style: .coral,
                              focused: ask.hasKeys && ask.ring == .send) { ask.sendIfReady() }
                .opacity(ask.canSend ? 1 : 0.5)
                .disabled(!ask.canSend)
        }
    }

    private func field(_ prompt: String, text: Binding<String>, field: RatingAsk.Field, multiline: Bool = false) -> some View {
        ZStack(alignment: .topLeading) {
            if multiline {
                if text.wrappedValue.isEmpty {
                    Text(prompt)
                        .font(TypeScale.body)
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.horizontal, 5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                TextEditor(text: text)
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textPrimary)
                    .scrollContentBackground(.hidden)
                    .focused($focus, equals: field)
                    .accessibilityLabel(prompt)
            } else {
                TextField(prompt, text: text)
                    .textFieldStyle(.plain)
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textPrimary)
                    .focused($focus, equals: field)
                    .accessibilityLabel(prompt)
            }
        }
        .padding(.horizontal, multiline ? 5 : 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, minHeight: multiline ? 64 : nil, maxHeight: multiline ? 64 : nil, alignment: .topLeading)
        .background(Theme.overlay(0.06), in: .rect(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7)
            .strokeBorder(focus == field ? Theme.coral.opacity(0.7) : Theme.hairline(0.1), lineWidth: 1))
    }

    // MARK: RV4a, RV4b

    @ViewBuilder
    private var sent: some View {
        if ask.loves {
            HStack {
                HStack(spacing: 6) {
                    Text("Thank you!")
                        .font(TypeScale.name)
                        .foregroundStyle(Theme.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    Blush(size: 18)
                }
                Spacer(minLength: 8)
                close
            }
            HStack(spacing: 8) {
                Spacer()
                SheetChoiceButton(title: "Share on X", key: nil, style: .plain,
                                  focused: ask.hasKeys && ask.ring == .share) { ask.press(.share) }
                SheetChoiceButton(title: "Done", key: nil, style: .coral,
                                  focused: ask.hasKeys && ask.ring == .done) { ask.press(.done) }
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text("Thanks. We read every one.")
                    .font(TypeScale.name)
                    .foregroundStyle(Theme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                if ask.sentWithEmail {
                    Text("We'll write back.")
                        .font(TypeScale.body)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            HStack {
                Spacer()
                SheetChoiceButton(title: "Done", key: nil, style: .coral,
                                  focused: ask.hasKeys && ask.ring == .done) { ask.press(.done) }
            }
        }
    }

    private var close: some View {
        Button {
            ask.press(.close)
        } label: {
            Icon(.cancel, .caption)
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 22, height: 22)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .ring(ask, .close, radius: 6)
        .padding(.trailing, -4)
        .help("Close")
        .accessibilityLabel("Close")
    }
}

/// One star: filled up to the pick, never by colour alone (a filled shape against an outline). A pick pops the stars
/// up to it one after another, 40 ms apart (scale 1 to 1.18 to 1, 180 ms).
private struct StarButton: View {
    let ask: RatingAsk
    let n: Int
    let size: CGFloat
    let lit: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            ask.pick(stars: n)
        } label: {
            ZStack {
                if lit {
                    Star().fill(Theme.needs)
                } else {
                    Star().stroke(Theme.textTertiary, style: StrokeStyle(lineWidth: size > 20 ? 1.5 : 1.1, lineJoin: .round))
                }
            }
                .padding(size > 20 ? size * 0.1 : 0.5)
                .frame(width: size, height: size)
                .contentShape(.rect)
                .keyframeAnimator(initialValue: 1.0, trigger: ask.popWave) { view, scale in
                    view.scaleEffect(scale)
                } keyframes: { _ in
                    KeyframeTrack {
                        if reduceMotion || n > ask.stars {
                            LinearKeyframe(1.0, duration: 0.01)
                        } else {
                            LinearKeyframe(1.0, duration: 0.04 * Double(n - 1) + 0.001)
                            SpringKeyframe(1.18, duration: 0.09)
                            SpringKeyframe(1.0, duration: 0.09)
                        }
                    }
                }
                .animation(reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.12).delay(0.04 * Double(n - 1)),
                           value: lit)
        }
        .buttonStyle(.plain)
        .ring(ask, .star(n), radius: size / 3)
        .accessibilityLabel("\(n) of 5 stars")
        .accessibilityAddTraits(n <= ask.stars ? .isSelected : [])
    }
}

/// A five-pointed star in its square, a point up.
private struct Star: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY + rect.height * 0.04)
        let outer = min(rect.width, rect.height) / 2, inner = outer * 0.45
        var path = Path()
        for i in 0..<10 {
            let radius = i.isMultiple(of: 2) ? outer : inner
            let angle = Double(i) * .pi / 5 - .pi / 2
            let point = CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

/// A pick: a hairline pill, or, picked, a blue wash with a ✓ before the words (never colour alone).
private struct PickChip: View {
    let ask: RatingAsk
    let pick: RatingAsk.Pick
    @State private var hovering = false

    var body: some View {
        let on = ask.picks.contains(pick)
        Button {
            withAnimation(.easeOut(duration: 0.14)) { ask.toggle(pick) }
        } label: {
            Text(on ? "✓ \(pick.title)" : pick.title)
                .font(.system(size: 12.5, weight: on ? .medium : .regular))
                .foregroundStyle(on ? Theme.workingText : Theme.textPrimary)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(on ? Theme.working.opacity(0.2) : Theme.overlay(hovering ? 0.09 : 0.06), in: .capsule)
                .overlay(Capsule().strokeBorder(on ? Theme.working.opacity(0.8) : Theme.hairline(0.1), lineWidth: 1))
                .contentShape(.capsule)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .ring(ask, .pick(pick), radius: 999)
        .accessibilityLabel(pick.title)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityHint(on ? "Picked" : "")
    }
}

/// With my X handle / Anonymous: greyed while "OK to quote me" is off, and With my X handle only once a handle is
/// typed.
private struct QuoteChoice: View {
    let ask: RatingAsk

    var body: some View {
        HStack(spacing: 2) {
            segment("With my X handle", .handle, item: .quoteHandle, enabled: ask.handleUsable)
            segment("Anonymous", .anonymous, item: .quoteAnonymous, enabled: true)
        }
        .padding(2)
        .background(Theme.overlay(0.06), in: .rect(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.hairline(0.1), lineWidth: 1))
        .opacity(ask.quoteOK ? 1 : 0.4)
        .disabled(!ask.quoteOK)
        .animation(.easeOut(duration: 0.15), value: ask.quoteOK)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Quote me")
    }

    private func segment(_ title: String, _ how: Feedback.Quote, item: RatingAsk.Item, enabled: Bool) -> some View {
        let picked = ask.quoteAs == how
        return Button {
            ask.quote(as: how)
        } label: {
            Text(title)
                .font(.system(size: 12, weight: picked ? .medium : .regular))
                .foregroundStyle(Theme.textPrimary)
                .opacity(enabled ? 1 : 0.5)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(picked ? Theme.overlay(0.14) : .clear, in: .rect(cornerRadius: 5))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .ring(ask, item, radius: 6)
        .accessibilityLabel(title)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}

/// The 🥰 beside a title: it scales in 0.6 to 1 with a small pop.
private struct Blush: View {
    let size: CGFloat
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text("🥰")
            .font(.system(size: size))
            .scaleEffect(shown ? 1 : 0.6)
            .opacity(shown ? 1 : 0)
            .onAppear {
                withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.35, bounce: 0.45).delay(0.12)) {
                    shown = true
                }
            }
            .accessibilityHidden(true)
    }
}

private extension View {
    /// The keyboard ring on `item` once the card has the keys: coral, outside the control.
    func ring(_ ask: RatingAsk, _ item: RatingAsk.Item, radius: CGFloat) -> some View {
        overlay {
            RoundedRectangle(cornerRadius: radius + 3)
                .strokeBorder(Theme.coral, lineWidth: 2)
                .padding(-3)
                .opacity(ask.hasKeys && ask.ring == item ? 1 : 0)
                .animation(Motion.hover, value: ask.ring)
                .allowsHitTesting(false)
        }
    }
}
