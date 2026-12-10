import SwiftUI

/// `coral/ranked-row` (P3.10, Figma B3.3, approved 2026-11-18): a row with its place, as the drawing test's Arcade
/// drew a high-score table by hand. The rank numeral (VoiceOver says "1st"), the agent's mark, name and line, a status
/// word and the mod's own value, right-aligned in tabular figures so numbers line up. Rank 1 gets a coral wash and a
/// coral numeral; the order and the numeral say first too, never the wash alone. A look (a neon theme, a pixel font)
/// restyles the same rows.
struct RankedRowBlock: View {
    let rank: Int
    let name: String
    var kind: AgentKind? = nil
    var line: String? = nil
    /// "41", or a short word.
    var value: String? = nil
    var status: AgentStatus? = nil

    private var first: Bool { rank == 1 }
    private var shownLine: String? { line.flatMap { $0.isEmpty ? nil : $0 } }
    private var shownValue: String? { value.flatMap { $0.isEmpty ? nil : $0 } }

    var body: some View {
        HStack(spacing: 12) {
            Text(String(rank))
                .font(.system(size: 20, weight: .bold).monospacedDigit())
                .foregroundStyle(first ? Theme.coralText : Theme.textSecondary)
                .frame(minWidth: 24, alignment: .leading)
                .lineLimit(1)
            if let kind { AgentMark(kind: kind, status: status ?? .idle, size: 18) }
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                if let shownLine {
                    Text(shownLine)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 8)
            if let status {
                Text(status.sectionTitle)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(StatusWords.color(status))
                    .lineLimit(1)
            }
            if let shownValue {
                Text(shownValue)
                    .font(.system(size: 20, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(first ? Theme.coral.opacity(0.09) : Color.clear))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private static let ordinal: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .ordinal
        formatter.locale = Locale(identifier: "en")
        return formatter
    }()

    /// "1st, Codex 1, 41, working. Fix the flaky auth test."
    var spoken: String {
        var parts = [Self.ordinal.string(from: NSNumber(value: rank)) ?? String(rank), name]
        if let shownValue { parts.append(shownValue) }
        if let status { parts.append(status.sectionTitle.lowercased()) }
        let said = parts.joined(separator: ", ")
        return shownLine.map { "\(said). \($0)" } ?? said
    }
}
