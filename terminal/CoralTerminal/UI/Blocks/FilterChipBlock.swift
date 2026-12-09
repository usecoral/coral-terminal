import SwiftUI

/// `coral/filter-chip`: "core-api only". A small chip that narrows a list: neutral off, coral hairline and label on.
/// Taken from the Servers menu's filter.
struct FilterChipBlock: View {
    let title: String
    let on: Bool
    /// What it does, said on hover.
    var tip: String? = nil
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(on ? Theme.coralText : Theme.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Theme.overlay(hovering ? 0.08 : 0.05), in: .rect(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(on ? Theme.coralHairline : Theme.hairline(0.08), lineWidth: 1))
                .contentShape(.rect(cornerRadius: 7))
                .animation(Motion.standard, value: on)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip(tip ?? "")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
