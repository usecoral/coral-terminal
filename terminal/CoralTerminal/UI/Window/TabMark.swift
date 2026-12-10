import CoralParts
import SwiftUI

/// A mod's mark on a tab (I3, Figma option A `1506:15421` sidebar, `1506:15700` strip): a small pill at the end of the
/// row's second line, its shape and colour Coral's own for each state, so no mod can make one look like another or
/// like Coral's amber "needs you". Failing is the error red; passed a small green check; the rest quiet. The words are
/// in the tooltip and VoiceOver. A click is a press: it opens the mark's link only when the mod may open links.
struct TabMarkView: View {
    let tab: String
    var marks: TabMarks = .shared

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let placed = marks.mark(for: tab)
        ZStack {
            if let placed {
                pill(placed)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : Motion.status, value: placed?.mark)
    }

    private func pill(_ placed: TabMarks.Placed) -> some View {
        let mark = placed.mark
        let style = TabMarkStyle(mark.state)
        // Whose it is, first: no mod's words pass for another's or for Coral's.
        let words = (placed.name.isEmpty ? "" : placed.name + ": ") + (mark.tip.isEmpty ? mark.label : mark.tip)
        return Button { marks.open(tab) } label: {
            HStack(spacing: 4) {
                TabMarkGlyph(state: mark.state, reduceMotion: reduceMotion)
                    .frame(width: 10, height: 10)
                Text(mark.label)
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(style.text)
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(style.fill.opacity(hovering ? 1.6 : 1), in: .rect(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(style.hairline, lineWidth: 1))
            .contentShape(.rect(cornerRadius: 5))
            .contentTransition(.opacity)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip(words)
        .accessibilityLabel(words)
        .accessibilityHint(mark.url == nil ? "" : "Opens it in your browser")
    }
}

/// The small dot a narrow strip tab shows at its mark's corner instead of the pill (Figma `1506:15700`): the state's
/// colour only where the tab has no room for words; the tooltip and VoiceOver still say them.
struct TabMarkDot: View {
    let tab: String
    var marks: TabMarks = .shared

    var body: some View {
        if let placed = marks.mark(for: tab) {
            Circle()
                .fill(TabMarkStyle(placed.mark.state).dot)
                .frame(width: 7, height: 7)
                .overlay(Circle().strokeBorder(Theme.canvas, lineWidth: 1.5))
                .transition(.opacity.combined(with: .scale(scale: 0.5)))
                .accessibilityLabel((placed.name.isEmpty ? "" : placed.name + ": ") + (placed.mark.tip.isEmpty ? placed.mark.label : placed.mark.tip))
        }
    }
}

/// Each state's colours, the same for every mod. `failing` is the error token, never `Theme.needs`.
struct TabMarkStyle {
    let text: Color
    let fill: Color
    let hairline: Color
    let dot: Color

    init(_ state: ModMarks.State) {
        switch state {
        case .failing:
            text = Theme.failure
            fill = Theme.failure.opacity(0.1)
            hairline = Theme.failure.opacity(0.45)
            dot = Theme.failure
        case .passed:
            text = Theme.textSecondary
            fill = Theme.overlay(0.06)
            hairline = Theme.hairline(0.08)
            dot = Theme.doneText
        case .running, .changes, .draft, .merged:
            text = Theme.textSecondary
            fill = Theme.overlay(0.06)
            hairline = Theme.hairline(0.08)
            dot = Theme.textTertiary
        }
    }
}

/// Each state's shape on a 10 pt square (Figma's legend under the options board `1511:15603`): a turning arc while
/// checks run (still with Reduce Motion), a check in a circle for passed, a cross in a circle for failing, a speech
/// bubble for changes requested, a dashed circle for a draft, and a merge for merged.
struct TabMarkGlyph: View {
    let state: ModMarks.State
    let reduceMotion: Bool
    @State private var turning = false

    var body: some View {
        switch state {
        case .running:
            Circle()
                .trim(from: 0.12, to: 0.88)
                .stroke(Theme.textSecondary, style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                .rotationEffect(.degrees(turning ? 360 : 0))
                .onAppear {
                    guard !reduceMotion else { return }
                    withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { turning = true }
                }
        case .passed:
            ZStack {
                Circle().fill(Theme.doneText)
                Icon(.tick, size: 7, lineWidth: 2).foregroundStyle(Theme.canvas)
            }
        case .failing:
            Icon(.cancelCircle, size: 10, lineWidth: 1.5).foregroundStyle(Theme.failure)
        case .changes:
            ChangesBubble()
                .stroke(Theme.textSecondary, style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
        case .draft:
            Circle()
                .stroke(Theme.textSecondary, style: StrokeStyle(lineWidth: 1.2, dash: [2, 1.6]))
        case .merged:
            Icon(.gitBranch, size: 10, lineWidth: 1.4).foregroundStyle(Theme.textSecondary)
        }
    }
}

/// A rounded speech bubble with its tail at the lower left.
struct ChangesBubble: Shape {
    func path(in rect: CGRect) -> Path {
        let body = CGRect(x: rect.minX + 0.6, y: rect.minY + 0.6, width: rect.width - 1.2, height: rect.height * 0.72)
        var p = Path(roundedRect: body, cornerRadius: 2)
        p.move(to: CGPoint(x: body.minX + body.width * 0.25, y: body.maxY))
        p.addLine(to: CGPoint(x: body.minX + body.width * 0.18, y: rect.maxY - 0.4))
        p.addLine(to: CGPoint(x: body.minX + body.width * 0.48, y: body.maxY))
        return p
    }
}
