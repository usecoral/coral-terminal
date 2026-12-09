import SwiftUI

/// The selected state shared by rows, segments and rail squares: a soft white gradient with a hairline in
/// dark, solid white with a hairline and a small shadow in light.
struct SelectedBackground: View {
    var cornerRadius: CGFloat = 10

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        shape
            .fill(LinearGradient(colors: [Theme.selectedTop, Theme.selectedBottom], startPoint: .top, endPoint: .bottom))
            .overlay(shape.strokeBorder(Theme.selectedHairline, lineWidth: 1))
            .shadow(color: Theme.selectedShadow, radius: 1.5, y: 1)
    }
}

/// New agent's coral wash: a top-to-bottom coral gradient with a coral hairline.
struct CoralWash: View {
    var cornerRadius: CGFloat = 9

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        shape
            .fill(LinearGradient(colors: [Theme.coralWashTop, Theme.coralWashBottom], startPoint: .top, endPoint: .bottom))
            .overlay(shape.strokeBorder(Theme.coralHairline, lineWidth: 1))
    }
}

/// A floating card on the canvas (the composer, the start card, the terminal bar): solid fill, hairline,
/// drop shadow and, in dark, a 1pt light along the top edge.
struct FloatingCard: ViewModifier {
    var cornerRadius: CGFloat = 16
    var hairline: Color = Theme.cardHairline
    var shadow: Color = Theme.cardShadow
    var shadowRadius: CGFloat = 15
    var shadowY: CGFloat = 10

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        content
            .background {
                shape.fill(Theme.card)
                    .shadow(color: shadow, radius: shadowRadius, y: shadowY)
            }
            .overlay {
                // The top highlight: a hairline that fades out down the sides.
                shape.strokeBorder(
                    LinearGradient(colors: [Theme.cardHighlight, .clear], startPoint: .top, endPoint: .init(x: 0.5, y: 0.08)),
                    lineWidth: 1)
                    .padding(1)
            }
            .overlay(shape.strokeBorder(hairline, lineWidth: 1))
    }
}

extension View {
    func floatingCard(cornerRadius: CGFloat = 16, hairline: Color = Theme.cardHairline, shadow: Color = Theme.cardShadow,
                      shadowRadius: CGFloat = 15, shadowY: CGFloat = 10) -> some View {
        modifier(FloatingCard(cornerRadius: cornerRadius, hairline: hairline, shadow: shadow,
                              shadowRadius: shadowRadius, shadowY: shadowY))
    }

    /// `matchedGeometryEffect` that steps aside with Reduce Motion, so the change is a plain crossfade.
    @ViewBuilder
    func matched(_ id: some Hashable, in namespace: Namespace.ID, enabled: Bool, isSource: Bool = true) -> some View {
        if enabled {
            matchedGeometryEffect(id: id, in: namespace, isSource: isSource)
        } else {
            self
        }
    }
}

/// The coral send circle with a white arrow (composer, start card).
struct SendButton: View {
    var size: CGFloat = 30
    var help: String = "Send"
    var keys: String? = nil
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Icon(.arrowUp, .large, .medium)
                .foregroundStyle(Theme.onCoral)
                .frame(width: size, height: size)
                .background(Theme.coral.opacity(hovering ? 0.9 : 1), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip(help, keys: keys)
    }
}

/// The 28pt outlined circle with a paperclip (attach). Not in this build: it shows a note.
struct AttachButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Icon(.attachment, size: 17)
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 28, height: 28)
                .background(hovering ? Theme.overlay(0.05) : .clear, in: .circle)
                .overlay(Circle().strokeBorder(Theme.hairline(0.12), lineWidth: 1))
                .contentShape(.circle)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip("Attach a file")
    }
}

/// A plain 16pt symbol button in tertiary (the two sidebar icons).
struct IconButton: View {
    let icon: HugeIcon
    let help: String
    var keys: String? = nil
    var size: CGFloat = 16
    /// The button's own square: smaller for a bar item drawn small (L5).
    var frame: CGFloat = IconButton.frameSize
    let action: () -> Void

    /// The button's square, hover fill included.
    static let frameSize: CGFloat = 26

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Icon(icon, size: size + 3)
                .foregroundStyle(hovering ? Theme.textSecondary : Theme.textTertiary)
                .frame(width: frame, height: frame)
                .background(hovering ? Theme.overlay(0.06) : .clear, in: .rect(cornerRadius: 7))
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip(help, keys: keys)
    }
}

/// A project's colored tile with its letters.
struct ProjectTile: View {
    let project: Project
    var size: CGFloat = 28
    var radius: CGFloat = 8
    var letters: Int = 2

    var body: some View {
        RoundedRectangle(cornerRadius: radius)
            .fill(Color(rgb: project.color))
            .frame(width: size, height: size)
            .overlay {
                Text(letters == 1 ? String(project.initials.prefix(1)) : project.initials)
                    .font(.system(size: size * (letters == 1 ? 0.5 : 0.39), weight: .bold))
                    .foregroundStyle(Theme.onTile)
            }
    }
}

/// The amber count: "2" on a soft amber pill.
struct NeedsPill: View {
    let count: Int

    var body: some View {
        Text("\(count)")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(Theme.needsText)
            .contentTransition(.numericText())
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Theme.needsPill, in: .rect(cornerRadius: 8))
            .animation(Motion.status, value: count)
    }
}

/// Coral's mark: eight dots on a 24 grid, the top three full coral and the rest at 40%.
struct CoralMark: View {
    var size: CGFloat = 44

    private static let dots: [(CGFloat, CGFloat, Bool)] = [
        (12, 3.5, true), (18, 6, true), (6, 6, true),
        (20.5, 12, false), (18, 18, false), (12, 20.5, false), (6, 18, false), (3.5, 12, false),
    ]

    var body: some View {
        let k = size / 24
        ZStack(alignment: .topLeading) {
            ForEach(Array(Self.dots.enumerated()), id: \.offset) { _, dot in
                Circle()
                    .fill(Theme.coral.opacity(dot.2 ? 1 : 0.4))
                    .frame(width: 7 * size / 44, height: 7 * size / 44)
                    .position(x: dot.0 * k, y: dot.1 * k)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
