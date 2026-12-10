import SwiftUI

/// A key or shortcut drawn as a small cap: "⌘K", "⌃1", "↵".
struct Keycap: View {
    let text: String
    /// On the primary button the cap is a wash of the button's own text color.
    var onPrimary = false
    /// On a coral button: a white wash.
    var onCoral = false

    init(_ text: String, onPrimary: Bool = false, onCoral: Bool = false) {
        self.text = text
        self.onPrimary = onPrimary
        self.onCoral = onCoral
    }

    @Environment(\.showsKeycaps) private var shows

    var body: some View {
        if shows { cap }
    }

    private var cap: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(onCoral ? Theme.onCoral.opacity(0.85)
                             : onPrimary ? Theme.onPrimary.opacity(0.75) : Theme.textSecondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(onCoral ? Theme.onCoral.opacity(0.22) : onPrimary ? Theme.keycapOnPrimary : Theme.overlay(0.07),
                        in: .rect(cornerRadius: 5))
            .overlay {
                if !onPrimary && !onCoral {
                    RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.hairline(0.06), lineWidth: 1)
                }
            }
            .fixedSize()
    }
}

extension EnvironmentValues {
    /// False where a row is short of room: its buttons drop their keys before a name is cut (the pane header). The
    /// keys stay in tooltips, menus and ⌘K.
    @Entry var showsKeycaps = true
}
