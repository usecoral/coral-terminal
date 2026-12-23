import SwiftUI

/// The live waveform (Figma V1.2): `count` coral bars, the newest loudness on the right, older ones drifting left.
/// Only the microphone's level moves it, so silence lies flat; with Reduce Motion the bars still follow the voice
/// but without the easing. Hidden from VoiceOver: "Listening" is said instead.
struct TalkWaveform: View {
    var input: VoiceInput = .shared
    var count = 18
    var height: CGFloat = 18

    @State private var levels: [Float] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<count, id: \.self) { index in
                Capsule()
                    .fill(Theme.coral.opacity(0.55 + 0.45 * Double(index) / Double(max(count - 1, 1))))
                    .frame(width: 2, height: barHeight(index))
            }
        }
        .frame(height: height)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: levels)
        .onChange(of: input.level) { _, level in
            var next = levels
            next.append(level)
            if next.count > count { next.removeFirst(next.count - count) }
            levels = next
        }
        .accessibilityHidden(true)
    }

    private func barHeight(_ index: Int) -> CGFloat {
        let offset = count - levels.count
        let level = index >= offset ? CGFloat(levels[index - offset]) : 0
        // A soft curve: quiet talk still shows, shouting doesn't clip every bar.
        return max(3, height * min(1, sqrt(level) * 1.2))
    }
}

/// The composer's 30 pt round mic (Figma V1.1, V1.2): outlined at rest; while it listens a coral wash and ring,
/// and the hint and VoiceOver say so too, so the state is never colour alone. Click starts talking; a second click sends.
struct MicButton: View {
    let listening: Bool
    let agentName: String
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Icon(.mic, size: 16)
                .foregroundStyle(listening ? Theme.coral : Theme.textSecondary)
                .frame(width: 30, height: 30)
                .background(listening ? Theme.coral.opacity(0.16) : hovering ? Theme.overlay(0.05) : .clear, in: .circle)
                .overlay(Circle().strokeBorder(listening ? Theme.coral.opacity(0.6) : Theme.hairline(0.12), lineWidth: 1))
                .contentShape(.circle)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip(listening ? "Send what you said" : "Talk to \(agentName)", keys: listening ? nil : "Right ⌥")
        .accessibilityLabel("Talk to \(agentName)")
        .accessibilityValue(listening ? "Listening" : "")
        .accessibilityHint(listening ? "Click to send, Escape to cancel" : "Hold Right Option, or click")
    }
}

/// A Terminal tab's talk (Figma V1.4): a floating pill over the bottom of the terminal with the waveform and the
/// live words. Nothing reaches the terminal until the key is let go: typed bytes can't be taken back. With Send when
/// I stop off the words stay in it after the key is let go, for ↵ to send or Esc to drop.
struct TalkPill: View {
    var input: VoiceInput = .shared
    /// Words waiting for ↵ (Send when I stop off); nil while talking.
    var held: String?

    private var words: String { held ?? input.text }

    var body: some View {
        HStack(spacing: 10) {
            if held == nil {
                TalkWaveform(input: input, count: 14, height: 16)
                    .transition(.opacity)
            }
            Text(words.isEmpty ? "Listening…" : words)
                .font(.system(size: 13))
                .foregroundStyle(words.isEmpty ? Theme.textTertiary : Theme.textPrimary)
                // The newest words stay in view.
                .lineLimit(1)
                .truncationMode(.head)
                .frame(maxWidth: 420, alignment: .leading)
                .fixedSize(horizontal: words.count < 40, vertical: false)
            Text(held == nil ? "let go to send · esc" : "↵ send · esc drop")
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize()
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .background(.regularMaterial, in: .rect(cornerRadius: 18))
        .environment(\.colorScheme, .dark)
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.coral.opacity(0.7), lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
        .animation(.easeOut(duration: 0.15), value: held == nil)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(held != nil ? "Waiting: \(words)" : words.isEmpty ? "Listening" : "Listening: \(words)")
        .accessibilityHint(held == nil ? "Let go of Right Option to send, Escape to cancel" : "Return sends, Escape drops")
    }
}

/// Where a Terminal tab's `TalkPill` shows: rises 8 pt and fades in, sinks back as it goes; with Reduce Motion a
/// cross-fade.
struct TalkPillSpot: View {
    let tabID: String
    var talk: VoiceTalk = .shared

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let talking = talk.listening.map { $0.tabID == tabID && $0.face == .terminal } ?? false
        let held = talk.held.flatMap { $0.tabID == tabID ? $0.words : nil }
        let shown = talking || held != nil
        ZStack(alignment: .bottomLeading) {
            if shown {
                TalkPill(held: talking ? nil : held)
                    .padding(.leading, 16)
                    .padding(.trailing, 16)
                    // Clear of an agent's prompt box at the foot of its screen.
                    .padding(.bottom, 64)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.25, dampingFraction: 0.86),
                   value: shown)
    }
}
