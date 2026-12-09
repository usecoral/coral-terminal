import SwiftUI

/// Every ask card on its fixture (U.4): the list on the left, the selected card at its real width on the right,
/// and what the last answer was. Keyboard only works: the card gets every key, ⌘↑ ⌘↓ change the card, ⌘R
/// brings an answered card back. Nothing is sent anywhere. The list follows the Sample menu's "Hebrew samples".
struct AskGallery: View {
    @State private var model: AskGalleryModel
    private var hebrew: HebrewSamples.State { .shared }
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `initial`: the id of the fixture to open on ("Q3"); the first one when nil or unknown.
    init(initial: String? = nil) {
        _model = State(initialValue: AskGalleryModel(initial: initial))
    }

    var body: some View {
        HStack(spacing: 0) {
            list
            Rectangle().fill(AskStyle.overlay(0.08)).frame(width: 1)
            stage
        }
        .frame(minWidth: 1000, minHeight: 640)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(phases: [.down, .repeat]) { press in keyPress(press) }
        .onAppear { focused = true }
        .onChange(of: hebrew.on) { _, on in
            withAnimation(AskStyle.motion(reduceMotion)) { model.setHebrew(on) }
        }
    }

    private var list: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(model.fixtures.enumerated()), id: \.element.id) { i, fixture in
                    Button { withAnimation(AskStyle.motion(reduceMotion)) { model.select(i) } } label: {
                        Text(fixture.title)
                            .font(.system(size: 13, weight: i == model.selection ? .semibold : .regular))
                            .foregroundStyle(i == model.selection ? AskStyle.primary : AskStyle.secondary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background {
                                if i == model.selection { AskSelectedBackground(radius: 8) }
                            }
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(10)
        }
        .frame(width: 290)
        .background(AskStyle.galleryList)
    }

    private var stage: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(model.fixture.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AskStyle.secondary)
                    Spacer()
                    AskHint("⌘↑ ⌘↓ change the card")
                }
                ZStack(alignment: .top) {
                    if model.showing {
                        AskCardView(state: model.card)
                            .id(ObjectIdentifier(model.card))
                            .askCardTransition()
                    }
                }
                .frame(width: AskStyle.maxWidth, alignment: .top)
                HStack(spacing: 12) {
                    Text("Answered: \(model.lastAnswer ?? "nothing yet")")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(AskStyle.tertiary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if !model.showing {
                        AskButton(title: "Show again", key: "⌘R") {
                            withAnimation(AskStyle.motion(reduceMotion)) { model.showAgain() }
                        }
                        .transition(.opacity)
                    }
                }
                .frame(width: AskStyle.maxWidth)
            }
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .background(AskStyle.canvas)
    }

    private func keyPress(_ press: KeyPress) -> KeyPress.Result {
        if press.modifiers == .command {
            switch press.key {
            case .upArrow, .downArrow:
                let delta = press.key == .upArrow ? -1 : 1
                let next = min(max(model.selection + delta, 0), model.fixtures.count - 1)
                guard next != model.selection else { return .handled }
                withAnimation(AskStyle.motion(reduceMotion)) { model.select(next) }
                return .handled
            default:
                if press.characters.lowercased() == "r" {
                    withAnimation(AskStyle.motion(reduceMotion)) { model.showAgain() }
                    return .handled
                }
            }
        }
        guard model.showing else { return .ignored }
        return model.card.handle(press, reduceMotion: reduceMotion)
    }
}

/// The gallery's selection, its live card and the last answer.
@Observable @MainActor
final class AskGalleryModel {
    private(set) var fixtures: [AskFixture]
    private(set) var selection: Int
    private(set) var card: AskCardState
    private(set) var showing = true
    private(set) var lastAnswer: String?

    init(initial: String? = nil, hebrew: Bool = HebrewSamples.State.shared.on) {
        let fixtures = AskFixtures.shown(hebrew: hebrew)
        let selection = initial.flatMap { id in fixtures.firstIndex { $0.id == id } } ?? 0
        self.fixtures = fixtures
        self.selection = selection
        card = AskCardState(request: fixtures[selection].request)
        wire(card)
    }

    /// Hebrew samples on or off: the same place in the list, its card made again.
    func setHebrew(_ on: Bool) {
        fixtures = AskFixtures.shown(hebrew: on)
        select(selection)
    }

    var fixture: AskFixture { fixtures[selection] }

    func select(_ i: Int) {
        guard fixtures.indices.contains(i) else { return }
        selection = i
        lastAnswer = nil
        reset()
    }

    /// A fresh card for the same fixture.
    func showAgain() {
        reset()
    }

    private func reset() {
        card = AskCardState(request: fixtures[selection].request)
        wire(card)
        showing = true
    }

    private func wire(_ card: AskCardState) {
        card.onAnswer = { [weak self, weak card] answer in
            guard let self, let card else { return }
            lastAnswer = answer.summary(for: card.request)
            showing = false
        }
        card.onFlipToTerminal = { [weak self] in
            self?.lastAnswer = "nothing, the tab flips to the Terminal face"
        }
    }
}
