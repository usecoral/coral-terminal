import SwiftUI

/// The window's chip button: a label and its key on a soft wash with a hairline ("Hand off ⇧H", "Allow ⌘↵").
/// `primary` is the solid default button (Deny on the ask card); `coral` the solid coral one (Try again);
/// `destructive` red text on a faint red wash (Erase…).
struct CTButton: View {
    enum Style { case standard, primary, coral, destructive }

    let title: String
    var key: String?
    var style: Style = .standard
    /// An icon before the title ("+ New agent").
    var icon: HugeIcon?
    let action: () -> Void

    init(_ title: String, key: String? = nil, style: Style = .standard, icon: HugeIcon? = nil,
         action: @escaping () -> Void) {
        self.title = title
        self.key = key
        self.style = style
        self.icon = icon
        self.action = action
    }

    @State private var hovering = false
    @Environment(\.showsKeycaps) private var showsKeycaps

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon {
                    Icon(icon, .body, .medium)
                        .foregroundStyle(textColor)
                        .padding(.trailing, -3)
                }
                Text(title)
                    .font(TypeScale.chip)
                    .foregroundStyle(textColor)
                if let key { Keycap(key, onPrimary: style == .primary, onCoral: style == .coral) }
            }
            .padding(.leading, icon == nil ? 10 : 8)
            .padding(.trailing, key == nil || !showsKeycaps ? 10 : 8)
            .padding(.vertical, 6)
            .background(fill, in: .rect(cornerRadius: 9))
            .overlay {
                if style == .standard {
                    RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.hairline(0.06), lineWidth: 1)
                } else if style == .destructive {
                    RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.failure.opacity(0.22), lineWidth: 1)
                }
            }
            .contentShape(.rect(cornerRadius: 9))
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
    }

    private var fill: Color {
        switch style {
        case .primary: Theme.primary.opacity(hovering ? 0.88 : 1)
        case .coral: Theme.coral.opacity(hovering ? 0.88 : 1)
        case .standard: Theme.overlay(hovering ? 0.08 : 0.05)
        case .destructive: Theme.failure.opacity(hovering ? 0.16 : 0.10)
        }
    }

    private var textColor: Color {
        switch style {
        case .primary: Theme.onPrimary
        case .coral: Theme.onCoral
        case .standard: Theme.textStrong
        case .destructive: Theme.failure
        }
    }
}

/// A light press: the control dips to 0.97 while held.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(Motion.hover, value: configuration.isPressed)
    }
}
