import SwiftUI

/// `coral/status-card` (P3.10, approved 2026-11-18): one agent as a card, a grid of them a wall. Its status
/// in words, its mark, name and place, and its line. Needs you is a light amber wash, an amber edge and a dot, with the
/// words in the theme's text colors: never words on full amber, where they read at too low a contrast.
struct StatusCardBlock: View {
    let kind: AgentKind
    let status: AgentStatus
    /// "Claude 1"
    let name: String
    /// "main", after a middle dot; none when nil or empty.
    var place: String? = nil
    /// What it waits on or works on; up to two lines.
    let line: String

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var needs: Bool { status == .needsYou }
    private var shownPlace: String? { place.flatMap { $0.isEmpty ? nil : $0 } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(status.sectionTitle)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(StatusWords.color(status))
                Spacer(minLength: 0)
                if needs {
                    Circle().fill(Theme.needs).frame(width: 8, height: 8)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
                }
            }
            HStack(spacing: 6) {
                AgentMark(kind: kind, status: status, size: 18)
                (Text(name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                 + Text(shownPlace.map { " · \($0)" } ?? "").font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary))
                    .lineLimit(1)
            }
            Text(line)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(2)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(needs ? Theme.needs.opacity(scheme == .dark ? 0.16 : 0.14) : Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(needs ? Theme.needs.opacity(0.55) : Theme.canvasHairline, lineWidth: 1))
        .animation(.easeOut(duration: 0.18), value: status)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(StatusWords.spoken(name: name, status: status, place: shownPlace, line: line))
    }
}

/// A status as words, in the colors the window gives them (`needsText`, `workingText`, `doneText`), so they read in
/// Light, Dark and Increase Contrast. Shared by the status card, the headline's kicker and the ranked row.
enum StatusWords {
    static func color(_ status: AgentStatus?) -> Color {
        switch status {
        case .needsYou: Theme.needsText
        case .working: Theme.workingText
        case .done: Theme.doneText
        case .idle, nil: Theme.textSecondary
        }
    }

    /// "Claude 1, needs you, on main. Add the orders migration."
    static func spoken(name: String, status: AgentStatus, place: String?, line: String) -> String {
        var said = "\(name), \(status.sectionTitle.lowercased())"
        if let place { said += ", on \(place)" }
        return line.isEmpty ? said : "\(said). \(line)"
    }
}
