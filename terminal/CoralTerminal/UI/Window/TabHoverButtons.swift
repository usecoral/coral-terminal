import SwiftUI

/// ⋯ and × on the tab under the pointer (T2.12, Figma HV1, HV4, HV6), as Warp has them: the tab menu under ⋯ and
/// Close. A narrow tab on the strip has room for × only; its menu stays on right-click. They show while the pointer is
/// on the tab or its menu is open, and fade with the hover (a plain swap with Reduce Motion: the fade is all they do).
/// VoiceOver reaches both as the tab's own actions, so the buttons are hidden from it.
struct TabHoverButtons: View {
    /// Opens the tab menu under ⋯ (`frame`: the button's, window coordinates, top-left origin). nil: × only.
    let more: ((CGRect) -> Void)?
    let close: () -> Void
    /// The button's side: 22 in the sidebar, 18 on the strip.
    let side: CGFloat
    /// The tab menu shows: ⋯ stays pressed.
    let menuOpen: Bool

    @State private var moreFrame: CGRect = .zero

    var body: some View {
        HStack(spacing: 0) {
            if let more {
                HoverIconButton(icon: .moreHorizontal, tip: "Tab menu", side: side, pressed: menuOpen) { more(moreFrame) }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { moreFrame = $0 }
            }
            HoverIconButton(icon: .cancel, tip: "Close tab", side: side, pressed: false, action: close)
        }
        .accessibilityHidden(true)
    }
}

private struct HoverIconButton: View {
    let icon: HugeIcon
    let tip: String
    let side: CGFloat
    let pressed: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Icon(icon, size: side < 20 ? 13 : 14, lineWidth: 1.75)
                .foregroundStyle(hovering || pressed ? Theme.textPrimary : Theme.textSecondary)
                .frame(width: side, height: side)
                .background {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Theme.overlay(pressed ? 0.14 : hovering ? 0.09 : 0))
                }
                // A little slop around a small target, as the strip's tabs are only 32 high.
                .contentShape(Rectangle().inset(by: -2))
        }
        .buttonStyle(.plain)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip(tip)
    }
}
