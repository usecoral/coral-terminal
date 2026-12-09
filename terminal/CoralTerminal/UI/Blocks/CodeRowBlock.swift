import SwiftUI

/// `coral/code-row`: one code block in a list: its language in a small badge, its first line in mono, and where it
/// is on the right ("0042_bench_runs.sql · 9:14"). Strong when it is the picked one. Taken from All code (MD4).
struct CodeRowBlock: View {
    /// "sql"; "code" when none.
    let language: String
    let line: String
    let place: String
    var strong = false

    var body: some View {
        HStack(spacing: 10) {
            Text(language)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .frame(width: 40)
                .padding(.vertical, 2)
                .background(Theme.overlay(0.06), in: .rect(cornerRadius: 5))
            Text(line)
                .font(TypeScale.mono(12.5))
                .foregroundStyle(strong ? Theme.textPrimary : Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            Text(place)
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
    }
}
