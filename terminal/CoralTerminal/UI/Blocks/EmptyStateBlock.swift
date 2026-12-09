import SwiftUI

/// `coral/empty-state`: "Nothing here yet" over one line, centered in all the space it is given and read as one.
/// Taken from the Chat face's empty state; `compact`, from the file pane's "File not found", drawn as that pane drew
/// it (two lines VoiceOver reads one by one).
struct EmptyStateBlock: View {
    let title: String
    var line: String? = nil
    /// A smaller title, for a side pane ("File not found").
    var compact = false

    var body: some View {
        if compact {
            VStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                lineText
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .tracking(-0.2)
                    .foregroundStyle(Theme.textPrimary)
                lineText
            }
            .multilineTextAlignment(.center)
            .accessibilityElement(children: .combine)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var lineText: some View {
        if let line {
            Text(line)
                .font(TypeScale.body)
                .foregroundStyle(Theme.textTertiary)
        }
    }
}
