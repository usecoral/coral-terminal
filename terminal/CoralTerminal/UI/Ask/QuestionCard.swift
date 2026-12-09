import CoralKit
import SwiftUI

/// Q1 to Q6 and Q8: pick one, pick several, choices with a sketch, several questions as steps with a review,
/// just type, and a question after the agent's message (the message itself is drawn by `AskCardView`).
struct QuestionCard: View {
    let state: AskCardState
    let ask: QuestionAsk
    let agent: AskAgent

    @Environment(\.askAct) private var act
    @Environment(\.askMotion) private var motion
    @Environment(\.askCardActive) private var active
    @Environment(\.askEnterAnswers) private var enterAnswers
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var focusSpace

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AskHeader(agent: agent, title: "\(agent.name) asks")
            if ask.hasSteps { stepChips }
            ZStack(alignment: .topLeading) {
                Group {
                    if state.isReview { review } else if let question = state.currentQuestion { step(question) }
                }
                .id(state.step)
                .transition(stepTransition)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            actions
        }
    }

    private var stepTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        let d = CGFloat(state.stepDirection) * 18
        return .asymmetric(insertion: .offset(x: d).combined(with: .opacity),
                           removal: .offset(x: -d).combined(with: .opacity))
    }

    // MARK: Steps

    private var stepChips: some View {
        HStack(spacing: 6) {
            ForEach(Array(ask.questions.enumerated()), id: \.offset) { i, question in
                let label = question.header.flatMap { $0.isEmpty ? nil : $0 } ?? "Question \(i + 1)"
                let done = state.answers[i] != nil && i != state.step
                chip(done ? "✓ \(label)" : label, current: i == state.step, done: done)
            }
            chip("Review", current: state.isReview, done: false)
        }
    }

    private func chip(_ text: String, current: Bool, done: Bool) -> some View {
        Text(text)
            .font(AskStyle.labelFont)
            .foregroundStyle(current ? AskStyle.onPrimary : done ? AskStyle.secondary : AskStyle.tertiary)
            .contentTransition(.opacity)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(current ? AskStyle.primaryFill : AskStyle.overlay(0.05), in: .rect(cornerRadius: 6))
            .fixedSize()
    }

    // MARK: One question

    @ViewBuilder private func step(_ question: QueueItem.Question) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            AskTitle(question.text)
            if question.multiSelect {
                Text("Pick any")
                    .font(AskStyle.optionDetail)
                    .foregroundStyle(AskStyle.tertiary)
                    .padding(.top, -6)
            }
            if question.options.isEmpty {
                AskInput(text: state.ownWords, placeholder: "Type your answer", focused: state.field == .ownWords,
                         multiline: true) { act { state.focus(.ownWords) } }
            } else if question.options.contains(where: { $0.preview != nil }) {
                sketchOptions(question)
            } else if ask.context != nil, question.options.allSatisfy({ ($0.description ?? "").isEmpty }) {
                compactOptions(question)
            } else {
                optionList(question)
            }
            if !question.options.isEmpty, !ask.ownWordsRow || question.multiSelect, state.showsOwnWords {
                AskInput(text: state.ownWords, placeholder: "Tell \(agent.name) in your own words.",
                         focused: state.field == .ownWords) { act { state.focus(.ownWords) } }
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4)))
            }
            if let placeholder = ask.notePlaceholder, !question.options.isEmpty {
                AskInput(text: state.note, placeholder: placeholder, focused: state.field == .note) {
                    act { state.focus(.note) }
                }
            }
        }
        // A Hebrew question lays its options out right to left; the header and buttons stay as they are.
        .readingDirection(of: question.text)
    }

    private func optionList(_ question: QueueItem.Question) -> some View {
        let n = question.options.count
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(question.options.enumerated()), id: \.offset) { i, option in
                OptionRow(number: i + 1, title: option.label, detail: option.description,
                          focused: state.focus == i, checked: question.multiSelect ? state.picked.contains(i) : nil,
                          focusSpace: reduceMotion ? nil : focusSpace) { act { state.clickOption(i) } }
            }
            if ask.ownWordsRow, !question.multiSelect {
                OwnWordsRow(number: n + 1, agent: agent.name, text: state.ownWords, focused: state.focus == n,
                            typing: state.field == .ownWords, focusSpace: reduceMotion ? nil : focusSpace) {
                    act { state.clickOption(n) }
                }
            }
        }
    }

    /// Q8: short options in a row under the agent's message.
    private func compactOptions(_ question: QueueItem.Question) -> some View {
        HStack(spacing: 8) {
            ForEach(Array(question.options.enumerated()), id: \.offset) { i, option in
                OptionRow(number: i + 1, title: option.label, detail: nil, focused: state.focus == i,
                          checked: question.multiSelect ? state.picked.contains(i) : nil,
                          focusSpace: reduceMotion ? nil : focusSpace, fills: false) { act { state.clickOption(i) } }
            }
        }
    }

    /// Q3: the options on the left, the focused one's sketch beside them (mirrored for a right-to-left question).
    private func sketchOptions(_ question: QueueItem.Question) -> some View {
        let shown = min(state.focus, question.options.count - 1)
        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(question.options.enumerated()), id: \.offset) { i, option in
                    OptionRow(number: i + 1, title: option.label, detail: nil, focused: state.focus == i,
                              checked: question.multiSelect ? state.picked.contains(i) : nil,
                              focusSpace: reduceMotion ? nil : focusSpace) { act { state.clickOption(i) } }
                }
            }
            .frame(width: 200)
            AskSketchPanel(option: question.options[shown], index: shown)
        }
    }

    // MARK: Review

    private var review: some View {
        VStack(alignment: .leading, spacing: 12) {
            AskTitle("Send these answers?")
            AskRows(rows: reviewRows) { i in
                Button { act { state.change(step: i) } } label: {
                    HStack(spacing: 6) {
                        Text("Change")
                            .font(AskStyle.labelFont)
                            .foregroundStyle(AskStyle.secondary)
                        AskKeycap(text: "\(i + 1)")
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(AskPressStyle())
            }
        }
    }

    private var reviewRows: [AskRow] {
        ask.questions.enumerated().map { i, question in
            let label = question.header.flatMap { $0.isEmpty ? nil : $0 } ?? "Question \(i + 1)"
            return .init(id: i, label: label, value: Self.describe(state.answers[i], question))
        }
    }

    static func describe(_ answer: QuestionAnswer?, _ question: QueueItem.Question) -> String {
        guard let answer else { return "" }
        var parts = answer.picks.compactMap { question.options.indices.contains($0) ? question.options[$0].label : nil }
        if let words = answer.ownWords { parts.append(words) }
        return parts.joined(separator: ", ")
    }

    // MARK: Buttons

    @ViewBuilder private var actions: some View {
        HStack(spacing: 10) {
            if state.isReview {
                AskButton(title: "Send answers", key: "↵", role: .primary) { act { state.primaryQuestionAction() } }
                AskButton(title: "Back", key: "←") { act { state.goBack() } }
            } else if ask.hasSteps {
                AskButton(title: "Next", key: "↵", role: .primary) { act { state.primaryQuestionAction() } }
                if state.step > 0 {
                    AskButton(title: "Back", key: "←") { act { state.goBack() } }
                        .transition(.opacity)
                }
                AskHint("Question \(state.step + 1) of \(ask.questions.count)")
            } else if let question = state.currentQuestion {
                let count = state.picked.count
                AskButton(title: question.multiSelect && count > 0 ? "Answer · \(count) picked" : "Answer", key: "↵",
                          role: .primary) { act { state.primaryQuestionAction() } }
                // While the sidebar's tab list has the keys, ↵ there gives them to this card.
                AskHint(!active && enterAnswers ? "↵ to answer here" : hint(question))
                    .animation(reduceMotion ? nil : motion, value: active)
            }
        }
    }

    private func hint(_ question: QueueItem.Question) -> String {
        let n = question.options.count
        if n == 0 { return "⇧↵ new line" }
        if question.options.contains(where: { $0.preview != nil }) { return "↑↓ changes the sketch" }
        if question.multiSelect { return "1 to \(n) or Space picks · type for your own words" }
        let keys = n + (ask.ownWordsRow ? 1 : 0)
        return "1 to \(keys) picks · type for your own words"
    }
}

// MARK: Rows

/// One option: its key square, title and description. The focused one is raised; its background slides
/// from row to row.
struct OptionRow: View {
    let number: Int
    let title: String
    let detail: String?
    let focused: Bool
    /// Pick several: whether it is picked. Nil for pick one.
    let checked: Bool?
    let focusSpace: Namespace.ID?
    /// Rows in a list fill the width; chips in a row don't.
    var fills = true
    let action: () -> Void

    @Environment(\.layoutDirection) private var direction

    var body: some View {
        HStack(spacing: 12) {
            AskKeySquare(number: number, focused: focused, checked: checked)
            VStack(alignment: .leading, spacing: 1) {
                Text(TextDirection.shown(title, in: direction))
                    .font(AskStyle.optionTitle)
                    .foregroundStyle(focused ? AskStyle.primary : AskStyle.strong)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail, !detail.isEmpty {
                    Text(TextDirection.shown(detail, in: direction))
                        .font(AskStyle.optionDetail)
                        .foregroundStyle(AskStyle.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if fills { Spacer(minLength: 0) }
        }
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .padding(.vertical, 8)
        .background { FocusBackground(focused: focused, space: focusSpace) }
        .contentShape(.rect)
        .onTapGesture(perform: action)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(focused || checked == true ? [.isButton, .isSelected] : .isButton)
    }
}

/// "Something else": what you type shows in place of its description.
private struct OwnWordsRow: View {
    let number: Int
    let agent: String
    let text: String
    let focused: Bool
    let typing: Bool
    let focusSpace: Namespace.ID?
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 12) {
            AskKeySquare(number: number, focused: focused, checked: nil)
            VStack(alignment: .leading, spacing: 1) {
                Text("Something else")
                    .font(AskStyle.optionTitle)
                    .foregroundStyle(focused ? AskStyle.primary : AskStyle.strong)
                if typing || !text.isEmpty {
                    typed
                } else {
                    Text("Tell \(agent) in your own words.")
                        .font(AskStyle.optionDetail)
                        .foregroundStyle(AskStyle.tertiary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .padding(.vertical, 8)
        .background { FocusBackground(focused: focused, space: focusSpace) }
        .contentShape(.rect)
        .onTapGesture(perform: action)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private var typed: some View {
        TimelineView(.periodic(from: .now, by: 0.53)) { timeline in
            let on = !typing || reduceMotion || Int(timeline.date.timeIntervalSinceReferenceDate / 0.53) % 2 == 0
            (Text(text).foregroundStyle(AskStyle.primary)
                + Text("|").foregroundStyle(AskStyle.coral.opacity(typing && on ? 1 : 0)).fontWeight(.light))
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The focused option's background: raised while the card has the keys, a flat gray while the sidebar's tab
/// list has them (`askCardActive`), crossfading with the card's motion (at once with Reduce Motion).
private struct FocusBackground: View {
    let focused: Bool
    let space: Namespace.ID?

    @Environment(\.askCardActive) private var active
    @Environment(\.askMotion) private var motion
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if focused {
            if let space {
                background.matchedGeometryEffect(id: "focus", in: space)
            } else {
                background.transition(.opacity)
            }
        }
    }

    private var background: some View {
        ZStack {
            AskSelectedBackground().opacity(active ? 1 : 0)
            AskInactiveBackground().opacity(active ? 0 : 1)
        }
        .animation(reduceMotion ? nil : motion, value: active)
    }
}

// MARK: Sketch

/// The focused option's description and sketch (its `preview`), beside the options. The sketch never wraps:
/// its font shrinks from 11 to 9 pt to fit the widest line, and wider still it scrolls sideways. Taller than
/// 300, the panel scrolls. A new option crossfades in.
struct AskSketchPanel: View {
    let option: QueueItem.Option
    let index: Int

    @State private var width: CGFloat = 380
    @Environment(\.chatStaticRender) private var isStatic
    @Environment(\.layoutDirection) private var direction

    static let maxHeight: CGFloat = 300

    var body: some View {
        ZStack(alignment: .topLeading) {
            ViewThatFits(in: .vertical) {
                content
                ScrollView(.vertical) { content }.scrollBounceBehavior(.basedOnSize)
            }
            .id(index)
            .transition(.opacity)
        }
        .frame(maxWidth: .infinity, maxHeight: isStatic ? nil : Self.maxHeight, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .askSurface()
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let description = option.description, !description.isEmpty {
                Text(TextDirection.shown(description, in: direction))
                    .font(.system(size: 13))
                    .foregroundStyle(AskStyle.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let preview = option.preview { sketch(preview) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The sketch reads left to right even in a Hebrew card.
    private func sketch(_ preview: String) -> some View {
        let fit = Self.fit(preview, width: width)
        return Group {
            if DrawingGrid.usesGrid(preview) {
                // Right-to-left words inside: a grid keeps the borders in their columns.
                scrollsOrClips(DrawingGrid(text: preview, size: fit.size).foregroundStyle(AskStyle.primary),
                               scrolls: fit.scrolls)
            } else {
                // No line gap: box-drawing strokes must meet from line to line.
                scrollsOrClips(Text(preview)
                    .font(AskStyle.mono(fit.size))
                    .foregroundStyle(AskStyle.primary)
                    .fixedSize(), scrolls: fit.scrolls)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    @ViewBuilder private func scrollsOrClips(_ sketch: some View, scrolls: Bool) -> some View {
        if scrolls && !isStatic {
            ScrollView(.horizontal) { sketch }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        } else {
            sketch.frame(maxWidth: .infinity, alignment: .leading).clipped()
        }
    }

    /// The largest of 11, 10 and 9 pt whose widest line fits `width`, and whether it still overflows at 9.
    static func fit(_ preview: String, width: CGFloat) -> (size: CGFloat, scrolls: Bool) {
        let longest = preview.split(separator: "\n", omittingEmptySubsequences: false).map(\.count).max() ?? 0
        guard longest > 0, width > 0 else { return (11, false) }
        for size in stride(from: CGFloat(11), through: 9, by: -1)
        where CGFloat(longest) * CodeContent.advance(size) <= width {
            return (size, false)
        }
        return (9, true)
    }
}
