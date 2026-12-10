import SwiftUI

/// The two faces of an agent tab on one running process: Coral's Chat view of the conversation, and the
/// agent's own screen in the terminal.
enum TabFace: String, Sendable {
    case chat, terminal
}

/// The header's Chat | Terminal switch (screens 18, 20, 21). The thumb slides to the chosen face.
struct FaceSwitch: View {
    let face: TabFace
    let select: (TabFace) -> Void

    @Namespace private var thumb

    var body: some View {
        HStack(spacing: 2) {
            segment("Chat", .chat, weight: .semibold, key: nil)
            segment("Terminal", .terminal, weight: .medium, key: "⌘E")
        }
        .padding(3)
        .background(Theme.overlay(0.05), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline(0.06), lineWidth: 1))
        .tip("Switch faces", keys: "⌘E")
    }

    private func segment(_ title: String, _ value: TabFace, weight: Font.Weight, key: String?) -> some View {
        let on = face == value
        return Button { select(value) } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12, weight: weight))
                    .foregroundStyle(on ? Theme.textPrimary : Theme.textSecondary)
                if let key { Keycap(key) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background {
                if on {
                    SelectedBackground(cornerRadius: 7)
                        .matchedGeometryEffect(id: "thumb", in: thumb)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
