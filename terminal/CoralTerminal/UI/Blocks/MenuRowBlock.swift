import SwiftUI

/// `coral/menu-row`: one row of a dropdown list, its content side by side, lit while it is the selection; a press
/// runs it. Taken from the top bar dropdowns' row, which every dropdown draws with. Which row is the selection, and
/// whether the pointer moving over a row makes it so, belong to the list around it (`hovered`).
struct MenuRowBlock<Content: View>: View {
    let selected: Bool
    let action: () -> Void
    /// The pointer moved over the row. Nil: the list doesn't follow the pointer.
    var hovered: (() -> Void)? = nil
    @ViewBuilder let content: () -> Content

    /// Where the pointer last was over this row, so a redraw at the same spot isn't a move.
    @State private var lastHover: CGPoint?

    var body: some View {
        Button(action: action) {
            content()
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(selected ? Theme.overlay(0.06) : .clear, in: .rect(cornerRadius: 8))
                .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(PressStyle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                // A row that only slides under a still pointer (the list scrolling for ↑ ↓) is no move.
                guard location != lastHover else { return }
                lastHover = location
                hovered?()
            case .ended:
                lastHover = nil
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
