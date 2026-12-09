import SwiftUI

/// `coral/headline` (P3.10, Figma B3.2, approved 2026-11-18): a kicker in capitals, a title and a byline, as the
/// drawing test's Morning paper drew them by hand. `lead` makes the title 26 points bold, one per screen (the check
/// says so when a tree has more). The kicker takes the status's words color; everything else the theme's text colors.
/// The masthead above them stays the mod's own drawing; a `divider` goes between headlines.
struct HeadlineBlock: View {
    let title: String
    var kicker: String? = nil
    var byline: String? = nil
    var status: AgentStatus? = nil
    var lead = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let kicker = shown(kicker) {
                Text(kicker.uppercased())
                    .font(.system(size: 11, weight: .bold))
                    .tracking(0.45)
                    .foregroundStyle(StatusWords.color(status))
                    .lineLimit(1)
            }
            Text(title)
                .font(.system(size: lead ? 26 : 18, weight: lead ? .bold : .semibold))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(2)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
            if let byline = shown(byline) {
                Text(byline)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([shown(kicker), title, shown(byline)].compactMap { $0 }.joined(separator: ". "))
        .accessibilityAddTraits(.isHeader)
    }

    private func shown(_ text: String?) -> String? {
        text.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
    }
}
