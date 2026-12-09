import SwiftUI

/// `coral/agent-row`: "Claude 1 · core-api" over what it is on, the agent's mark and status ring at the leading edge
/// and the place's dot before the name. Taken from the needs-you menu's row.
struct AgentRowBlock: View {
    let kind: AgentKind
    let status: AgentStatus
    /// "Claude 1"
    let name: String
    /// "core-api", after a middle dot; none when nil or empty.
    var place: String? = nil
    /// The place's color (a project's), as a dot before the name.
    var placeColor: Color? = nil
    /// What it waits on or works on; up to two lines.
    let line: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AgentMark(kind: kind, status: status, size: 22)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if let placeColor {
                        Circle()
                            .fill(placeColor)
                            .frame(width: 7, height: 7)
                    }
                    (Text(name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                     + Text(place.flatMap { $0.isEmpty ? nil : " · \($0)" } ?? "")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textTertiary))
                        .lineLimit(1)
                }
                Text(line)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
