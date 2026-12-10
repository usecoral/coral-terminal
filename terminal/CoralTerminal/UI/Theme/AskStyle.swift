import AppKit
import SwiftUI

/// The v2 look of the ask cards (Figma "Coral Terminal · v2 look", the "Ask" node in A1 dark and light). Its
/// own colors on purpose: the window's `Theme` is being restyled, and the cards must not move with it. It follows
/// the Increase Contrast set like `Theme` does.
enum AskStyle {
    static let maxWidth: CGFloat = 680
    static let cardRadius: CGFloat = 14

    // Text
    static let primary = dynamic(dark: (0xEDEDEF, 1), light: (0x1D1D20, 1), contrast: ((0x000000, 1), (0xFFFFFF, 1)))
    static let strong = dynamic(dark: (0xD4D4D8, 1), light: (0x3A3A40, 1), contrast: ((0x1D1D20, 1), (0xF4F4F5, 1)))
    static let secondary = dynamic(dark: (0xA1A1AA, 1), light: (0x6E6D75, 1),
                                   contrast: ((0x3F3E45, 1), (0xD4D4D8, 1)))
    static let tertiary = dynamic(dark: (0x6B6B73, 1), light: (0x9A98A0, 1), contrast: ((0x55545B, 1), (0xB4B4BC, 1)))

    /// White at `a` on dark, black at three quarters of it on light.
    static func overlay(_ a: Double) -> Color {
        dynamic(dark: (0xFFFFFF, a), light: (0x000000, 0.75 * a),
                contrast: ((0x000000, min(1.5 * 0.75 * a, 0.2)), (0xFFFFFF, min(1.5 * a, 0.3))))
    }

    // Card
    static let amber = Color(hex: 0xFFB224)
    static let cardTop = dynamic(dark: (0xFFB224, 0.10), light: (0xFFB224, 0.08))
    static let cardBottom = dynamic(dark: (0xFFB224, 0.04), light: (0xFFB224, 0.03))
    static let cardHairline = dynamic(dark: (0xFFB224, 0.30), light: (0xFFB224, 0.30),
                                      contrast: ((0xB45309, 0.80), (0xFFB224, 0.85)))

    // The focused option
    static let selectedTop = dynamic(dark: (0xFFFFFF, 0.09), light: (0xFFFFFF, 1))
    static let selectedBottom = dynamic(dark: (0xFFFFFF, 0.05), light: (0xFFFFFF, 1))
    static let selectedHairline = dynamic(dark: (0xFFFFFF, 0.10), light: (0x000000, 0.06), contrast: Theme.edge)
    static let selectedShadow = dynamic(dark: (0x000000, 0), light: (0x000000, 0.08))

    /// Inset boxes inside a card: the plan, review answers, named fields, the address, the sketch.
    static let surface = dynamic(dark: (0xFFFFFF, 0.04), light: (0xFFFFFF, 0.72))
    static let surfaceHairline = dynamic(dark: (0xFFFFFF, 0.08), light: (0x000000, 0.07), contrast: Theme.edge)

    // Buttons
    static let primaryFill = dynamic(dark: (0xEDEDEF, 1), light: (0x1D1D20, 1))
    static let onPrimary = dynamic(dark: (0x111113, 1), light: (0xFFFFFF, 1))
    static let keycapOnPrimary = dynamic(dark: (0x000000, 0.12), light: (0xFFFFFF, 0.20))
    static let keycapOnPrimaryText = dynamic(dark: (0x3F3F46, 1), light: (0xD4D4D8, 1),
                                             contrast: ((0xFFFFFF, 1), (0x18181B, 1)))

    // Code, diffs, tags
    static let diffAdded = dynamic(dark: (0x32D74B, 1), light: (0x1A7F37, 1), contrast: ((0x0F5A26, 1), (0x5BE374, 1)))
    static let diffRemoved = dynamic(dark: (0xFF6961, 1), light: (0xCF222E, 1),
                                     contrast: ((0xA40E26, 1), (0xFF8A84, 1)))
    static let production = dynamic(dark: (0xFF453A, 1), light: (0xD70015, 1), contrast: ((0xA00010, 1), (0xFF7A70, 1)))
    static let productionFill = dynamic(dark: (0xFF453A, 0.14), light: (0xFF3B30, 0.12))

    // Inputs
    static let coral = Color(hex: 0xFF6F61)
    static let switchOn = dynamic(dark: (0x32D74B, 1), light: (0x34C759, 1))

    /// The canvas the gallery shows cards on.
    static let canvas = dynamic(dark: (0x161618, 1), light: (0xFFFFFF, 1))
    static let galleryList = dynamic(dark: (0x1C1C1F, 1), light: (0xF4F3EF, 1))

    // Type
    static let headerFont = Font.system(size: 13, weight: .semibold)
    static let elsewhereFont = Font.system(size: 11)
    static let questionFont = Font.system(size: 16, weight: .semibold)
    static let optionTitle = Font.system(size: 14, weight: .medium)
    static let optionDetail = Font.system(size: 12)
    static let keyFont = Font.system(size: 11, weight: .semibold)
    static let buttonFont = Font.system(size: 13, weight: .semibold)
    static let hintFont = Font.system(size: 11.5)
    static let bodyFont = Font.system(size: 13)
    static let labelFont = Font.system(size: 12, weight: .semibold)
    static let codeSize: CGFloat = 12.5
    static func mono(_ size: CGFloat = codeSize) -> Font { .system(size: size, design: .monospaced) }

    /// Picks, steps and expansions: the window's standard spring, or a short fade with Reduce Motion.
    static func motion(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.18) : Motion.standard
    }

    /// Dark first, as the Figma frames are; `contrast` is the Increase Contrast (light, dark) pair.
    private static func dynamic(dark: (UInt32, Double), light: (UInt32, Double),
                                contrast: ((UInt32, Double), (UInt32, Double))? = nil) -> Color {
        Theme.dynamic(light: light, dark: dark, contrast: contrast)
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

// MARK: Card in and out

extension View {
    /// Rises 12pt and fades in; sinks and fades out. Only a fade with Reduce Motion.
    func askCardTransition() -> some View { modifier(AskCardTransition()) }
}

private struct AskCardTransition: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.transition(reduceMotion ? .opacity : .offset(y: 12).combined(with: .opacity))
    }
}

// MARK: Pieces

/// A key drawn as a small cap ("↵", "⌘⌫").
struct AskKeycap: View {
    let text: String
    var onPrimary = false

    var body: some View {
        Text(text)
            .font(AskStyle.keyFont)
            .foregroundStyle(onPrimary ? AskStyle.keycapOnPrimaryText : AskStyle.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(onPrimary ? AskStyle.keycapOnPrimary : AskStyle.overlay(0.07), in: .rect(cornerRadius: 5))
            .fixedSize()
    }
}

/// A card button with its key. Primary is the solid one; secondary sits on a soft fill.
struct AskButton: View {
    enum Role { case primary, secondary }

    let title: String
    var key: String?
    var role: Role = .secondary
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .font(AskStyle.buttonFont)
                    .foregroundStyle(role == .primary ? AskStyle.onPrimary : AskStyle.primary)
                    .contentTransition(.opacity)
                if let key { AskKeycap(text: key, onPrimary: role == .primary) }
            }
            .padding(.leading, 14)
            .padding(.trailing, key == nil ? 14 : 8)
            .padding(.vertical, 6)
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(role == .primary ? AskStyle.primaryFill : AskStyle.overlay(hovering ? 0.09 : 0.05))
            }
            .overlay {
                if role == .secondary {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(AskStyle.overlay(0.06), lineWidth: 1)
                }
            }
            .brightness(role == .primary && hovering ? -0.04 : 0)
            .contentShape(.rect)
        }
        .buttonStyle(AskPressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .fixedSize()
    }
}

/// Presses sink a little.
struct AskPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// The hint after the buttons ("1 to 3 picks · type for your own words").
struct AskHint: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(AskStyle.hintFont)
            .foregroundStyle(AskStyle.tertiary)
            .lineLimit(1)
            .contentTransition(.opacity)
    }
}

/// A small tag after the header ("Speed fix", "+6 −1", "Production").
struct AskTag: View {
    /// `production` also tags a deleted file; `new` a file the change creates.
    enum Style { case neutral, production, new }

    let text: String
    var style: Style = .neutral

    var body: some View {
        Text(text)
            .font(AskStyle.keyFont)
            .foregroundStyle(foreground)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(fill, in: .rect(cornerRadius: 5))
            .fixedSize()
    }

    private var foreground: Color {
        switch style {
        case .neutral: AskStyle.secondary
        case .production: AskStyle.production
        case .new: AskStyle.diffAdded
        }
    }

    private var fill: Color {
        switch style {
        case .neutral: AskStyle.overlay(0.06)
        case .production: AskStyle.productionFill
        case .new: AskStyle.diffAdded.opacity(0.12)
        }
    }
}

/// The 22×22 key square in front of an option: its number, or a check when picked in pick-several.
struct AskKeySquare: View {
    let number: Int
    var focused: Bool
    var checked: Bool?

    var body: some View {
        let isChecked = checked == true
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isChecked ? AskStyle.primaryFill : AskStyle.overlay(focused ? 0.14 : 0.07))
            Text("\(number)")
                .font(AskStyle.keyFont)
                .foregroundStyle(focused ? AskStyle.primary : AskStyle.secondary)
                .opacity(isChecked ? 0 : 1)
            Icon(.tick, size: 14, lineWidth: 1.75)
                .foregroundStyle(AskStyle.onPrimary)
                .opacity(isChecked ? 1 : 0)
                .scaleEffect(isChecked ? 1 : 0.6)
        }
        .frame(width: 22, height: 22)
    }
}

/// The focused option's background: a raised gradient with a hairline (dark), solid white with a soft
/// shadow (light).
struct AskSelectedBackground: View {
    var radius: CGFloat = 10

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(LinearGradient(colors: [AskStyle.selectedTop, AskStyle.selectedBottom],
                                 startPoint: .top, endPoint: .bottom))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(AskStyle.selectedHairline, lineWidth: 1)
            }
            .shadow(color: AskStyle.selectedShadow, radius: 1.5, y: 1)
    }
}

/// The focused option while the card doesn't have the keys (the sidebar's tab list does): a flat neutral fill
/// in the same shape, no gradient, hairline or shadow, like an inactive selection in a macOS list.
struct AskInactiveBackground: View {
    var radius: CGFloat = 10

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(AskStyle.overlay(0.06))
    }
}

extension View {
    /// An inset box inside a card.
    func askSurface(radius: CGFloat = 10) -> some View {
        background(AskStyle.surface, in: .rect(cornerRadius: radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(AskStyle.surfaceHairline, lineWidth: 1)
            }
    }
}

/// A text field the card draws itself, typed into through `AskCardState`: the text (or the placeholder),
/// a caret while focused, a coral hairline when focused. A click focuses it.
struct AskInput: View {
    let text: String
    let placeholder: String
    let focused: Bool
    var multiline = false
    let onFocus: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if text.isEmpty {
                ZStack(alignment: .leading) {
                    Text(placeholder)
                        .foregroundStyle(AskStyle.tertiary)
                        .lineLimit(1)
                    if focused { caret.offset(x: -1) }
                }
            } else {
                content
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AskStyle.overlay(0.05), in: .rect(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(focused ? AskStyle.coral.opacity(0.6) : AskStyle.overlay(0.08), lineWidth: 1)
        }
        // Its own direction, so an English placeholder stays left in a Hebrew card and Hebrew typed goes right.
        .environment(\.layoutDirection, TextDirection.layout(text.isEmpty ? placeholder : text))
        .contentShape(.rect)
        .onTapGesture(perform: onFocus)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(placeholder)
        .accessibilityValue(text)
        .accessibilityAddTraits(.isButton)
    }

    /// The text with the caret after its last character, so it follows wrapped lines.
    @ViewBuilder private var content: some View {
        if focused {
            TimelineView(.periodic(from: .now, by: 0.53)) { timeline in
                let on = reduceMotion || Int(timeline.date.timeIntervalSinceReferenceDate / 0.53) % 2 == 0
                (Text(text).foregroundStyle(AskStyle.primary)
                    + Text("|").foregroundStyle(AskStyle.coral.opacity(on ? 1 : 0)).fontWeight(.light))
                    .lineLimit(multiline ? nil : 1)
                    .truncationMode(.head)
                    .fixedSize(horizontal: false, vertical: multiline)
            }
        } else {
            Text(text)
                .foregroundStyle(AskStyle.primary)
                .lineLimit(multiline ? nil : 1)
                .truncationMode(.head)
                .fixedSize(horizontal: false, vertical: multiline)
        }
    }

    private var caret: some View {
        TimelineView(.periodic(from: .now, by: 0.53)) { timeline in
            let on = reduceMotion || Int(timeline.date.timeIntervalSinceReferenceDate / 0.53) % 2 == 0
            Rectangle()
                .fill(AskStyle.coral)
                .frame(width: 1.5, height: 15)
                .opacity(on ? 1 : 0)
        }
    }
}

/// A code box: an optional head (label on the left, a quiet line or action on the right) over mono text that
/// never wraps; wider than the card, it scrolls sideways. Past `maxHeight` it scrolls inside the box too, so
/// the card around it keeps its size and its buttons stay put. With `wraps` (a command) the text wraps at the
/// box's width instead, so nothing sits out of sight to the right, and only scrolls down.
struct AskCodeBox<Trailing: View>: View {
    var label: String?
    let text: AttributedString
    var maxHeight: CGFloat?
    var wraps = false
    @ViewBuilder var trailing: () -> Trailing

    @Environment(\.chatStaticRender) private var isStatic
    @State private var textHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if label != nil || Trailing.self != EmptyView.self {
                HStack(spacing: 8) {
                    if let label {
                        Text(label)
                            .font(.system(size: 12))
                            .foregroundStyle(AskStyle.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    trailing()
                }
                .padding(.horizontal, 14)
                .padding(.top, 7)
                .padding(.bottom, 2)
            }
            codeText(text)
                .padding(.top, label == nil && Trailing.self == EmptyView.self ? 12 : 4)
                .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AskStyle.overlay(0.06), in: .rect(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder private func codeText(_ text: AttributedString) -> some View {
        if wraps {
            wrappedText(text)
        } else {
            sidewaysText(text)
        }
    }

    @ViewBuilder private func wrappedText(_ text: AttributedString) -> some View {
        let set = Text(text)
            .font(AskStyle.mono())
            .lineSpacing(3)
            .foregroundStyle(AskStyle.primary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
        if isStatic {
            set.frame(maxHeight: maxHeight, alignment: .top).clipped()
        } else {
            let limit = maxHeight ?? .infinity
            ScrollView(.vertical) {
                set.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize, axes: .vertical)
            .scrollIndicators(textHeight > limit ? .visible : .automatic, axes: .vertical)
            .frame(height: min(textHeight, limit))
        }
    }

    @ViewBuilder private func sidewaysText(_ text: AttributedString) -> some View {
        let set = Text(text)
            .font(AskStyle.mono())
            .lineSpacing(3)
            .foregroundStyle(AskStyle.primary)
            .fixedSize()
            .padding(.horizontal, 14)
        if isStatic {
            set.frame(maxWidth: .infinity, alignment: .leading).clipped()
        } else if let maxHeight {
            let scrolls = textHeight > maxHeight
            ScrollView([.horizontal, .vertical]) {
                set.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize, axes: [.horizontal, .vertical])
            .scrollIndicators(scrolls ? .visible : .automatic, axes: .vertical)
            .frame(height: min(textHeight, maxHeight))
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ScrollView(.horizontal) { set }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .scrollIndicators(.automatic)
        }
    }
}

extension AskCodeBox where Trailing == EmptyView {
    init(label: String? = nil, text: String, maxHeight: CGFloat? = nil, wraps: Bool = false) {
        self.init(label: label, text: AttributedString(text), maxHeight: maxHeight, wraps: wraps) { EmptyView() }
    }
}

/// One label and value row.
struct AskRow: Identifiable {
    let id: Int
    var label: String
    var value: String
    var mono = false
}

/// Label and value rows in an inset box (A4's fields, A7's access, Q5's answers).
struct AskRows<Accessory: View>: View {
    let rows: [AskRow]
    var labelWidth: CGFloat = 80
    @ViewBuilder var accessory: (Int) -> Accessory

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(row.label)
                        .font(.system(size: 13))
                        .foregroundStyle(AskStyle.secondary)
                        .frame(width: labelWidth, alignment: .leading)
                    Text(row.value)
                        .font(row.mono ? AskStyle.mono(13) : .system(size: 13))
                        .foregroundStyle(AskStyle.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    accessory(row.id)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
        .padding(.vertical, 2)
        .askSurface(radius: 9)
    }
}

extension AskRows where Accessory == EmptyView {
    init(rows: [AskRow], labelWidth: CGFloat = 80) {
        self.init(rows: rows, labelWidth: labelWidth) { _ in EmptyView() }
    }
}
