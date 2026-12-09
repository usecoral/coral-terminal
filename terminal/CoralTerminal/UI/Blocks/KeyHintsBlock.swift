import SwiftUI

/// `coral/key-hints`: a row of keys and what they do, "↵ copy  ⌘O open  esc close". Taken from All code's foot.
struct KeyHintsBlock: View {
    struct Hint: Equatable, Sendable {
        let key: String
        let label: String
    }

    let hints: [Hint]

    var body: some View {
        HStack(spacing: 14) {
            ForEach(Array(hints.enumerated()), id: \.offset) { _, hint in
                HStack(spacing: 5) {
                    Keycap(hint.key)
                    Text(hint.label)
                        .font(TypeScale.small)
                        .foregroundStyle(Theme.textTertiary)
                }
            }
        }
    }
}
