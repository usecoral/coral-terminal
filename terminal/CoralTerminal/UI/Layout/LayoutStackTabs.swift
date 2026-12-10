import SwiftUI

/// A stack's plain strip of tabs (K6, `docs/36` §10.1; herdr's `"header": { "content": "tabs", "height": 30 }`): one
/// tab a child, by its `title`, in a sunken tray (a segmented control, so it never reads as Coral's own tab bar), the
/// one that shows on a raised segment with a coral line under it (a shape, not a color alone). A press turns the stack, as `layout.select` does, and is held to every rule a layout is. Tab and Space
/// reach and press each with Full Keyboard Access; VoiceOver hears "Logs, tab, selected, 2 of 3".
struct LayoutStackTabs: View {
    let strip: LayoutFrames.Strip
    /// Turns the stack to a child.
    let select: (String) -> Void

    @Namespace private var marks
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(Array(strip.tabs.enumerated()), id: \.element.id) { place, tab in
                    LayoutStackTab(title: tab.title, chosen: tab.id == strip.active, height: strip.frame.height - 6, marks: marks,
                                   place: place, count: strip.tabs.count) {
                        if tab.id != strip.active { select(tab.id) }
                    }
                }
            }
            .padding(2)
            .background(Theme.overlay(0.07), in: .rect(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.hairline(0.06), lineWidth: 1))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .frame(width: strip.frame.width, height: strip.frame.height, alignment: .leading)
        .clipped()
        .animation(reduceMotion ? Motion.hover : Motion.standard, value: strip.active)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tabs")
    }
}

private struct LayoutStackTab: View {
    let title: String
    let chosen: Bool
    let height: CGFloat
    let marks: Namespace.ID
    let place: Int
    let count: Int
    let press: () -> Void

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: press) {
            Text(title)
                .font(.system(size: 11.5, weight: chosen ? .semibold : .medium))
                .foregroundStyle(chosen ? Theme.textPrimary : Theme.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(height: max(height - 4, 14))
                .background {
                    if chosen {
                        ZStack(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 7).fill(Theme.card)
                                .shadow(color: Theme.cardShadow.opacity(0.5), radius: 1.5, y: 0.5)
                            Capsule().fill(Theme.coral).frame(height: 2).padding(.horizontal, 8).padding(.bottom, 1)
                        }
                        .matchedGeometryEffect(id: "chosen", in: marks, isSource: !reduceMotion)
                        .transition(.opacity)
                    } else if hovering {
                        RoundedRectangle(cornerRadius: 7).fill(Theme.overlay(0.06)).transition(.opacity)
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityLabel(title)
        .accessibilityAddTraits(chosen ? [.isSelected, .isButton] : .isButton)
        .accessibilityHint("\(place + 1) of \(count)")
    }
}
