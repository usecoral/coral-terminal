import SwiftUI

/// `coral/list-row`: ":3000  api dev server  Claude 1". A mono value, a label that truncates first, and a quiet note
/// on the right; read as one line. Taken from the Servers menu's row. Hover and selection belong to the list around it.
struct ListRowBlock: View {
    /// ":3000"
    var value: String? = nil
    /// "api dev server"
    let label: String
    /// "Claude 1"
    var note: String? = nil

    var body: some View {
        HStack(spacing: 8) {
            if let value {
                Text(value)
                    .font(TypeScale.mono(12))
                    .foregroundStyle(Theme.textPrimary)
            }
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let note {
                Text(note)
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
