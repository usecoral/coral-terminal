import SwiftUI

/// `coral/strip-button`: one of tabs on top's buttons (Figma H1, H2, PA5): the open project's chip, Overview, "N more",
/// the put-away chip and + (new agent). Taken from the strip, which says from its live window what each shows: lit
/// while its list is open (`pressed`), Overview while it shows, the rows out of sight.
struct StripButtonBlock: View {
    enum Kind {
        /// The open project at the strip's left: its tile, name and ⇅.
        case project(Project)
        case home(selected: Bool)
        /// The tabs scrolled out of sight, those that need you first.
        case more([TabItem])
        /// The put-away tabs, still running.
        case away([TabItem], snoozed: Int = 0)
        case new
    }

    let kind: Kind
    var pressed = false
    let action: () -> Void

    var body: some View {
        switch kind {
        case .project(let project):
            ProjectChip(project: project, pressed: pressed, action: action)
        case .home(let selected):
            StripIconButton(icon: .home, help: "Overview", keys: "⌘1", selected: selected, action: action)
        case .more(let rows):
            MoreButton(rows: rows, pressed: pressed, action: action)
        case .away(let tabs, let snoozed):
            PutAwayChip(tabs: tabs, snoozed: snoozed, pressed: pressed, action: action)
        case .new:
            StripIconButton(icon: .plus, help: "New agent", keys: "⌘N", selected: false, coral: true, action: action)
        }
    }
}

/// The open project at the strip's left: its tile, name and ⇅. A click lists every project to switch to.
private struct ProjectChip: View {
    let project: Project
    let pressed: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                ProjectTile(project: project, size: 20, radius: 5, letters: 1)
                Text(project.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .contentTransition(.opacity)
                Icon(.unfoldMore, size: 14)
                    .foregroundStyle(Theme.chromeTertiary)
            }
            .padding(.leading, 6)
            .padding(.trailing, 10)
            .padding(.vertical, 5)
            .background(Theme.overlay(pressed ? 0.1 : hovering ? 0.08 : 0.06), in: .rect(cornerRadius: 8))
            .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip("Switch project")
        .accessibilityLabel("Project \(project.name)")
        .accessibilityHint("Lists every project")
        .accessibilityAddTraits(pressed ? .isSelected : [])
    }
}

/// A 30pt square on the strip: Overview (selected while it shows) and + (coral).
private struct StripIconButton: View {
    let icon: HugeIcon
    let help: String
    let keys: String
    let selected: Bool
    var coral = false
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Icon(icon, size: 16, lineWidth: coral ? 1.75 : 1.5)
                .foregroundStyle(coral ? Theme.coralText : selected || hovering ? Theme.textPrimary : Theme.textSecondary)
                .frame(width: 30, height: 30)
                .background { fill }
                .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip(help, keys: keys)
        .accessibilityLabel(help)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private var fill: some View {
        if coral {
            CoralWash(cornerRadius: 8)
        } else if selected {
            SelectedBackground(cornerRadius: 8)
        } else if hovering {
            RoundedRectangle(cornerRadius: 8).fill(Theme.overlay(0.06))
        }
    }
}

/// "4 more": the tabs scrolled out of sight. An amber dot when one of them needs you; the list says so in words.
private struct MoreButton: View {
    let rows: [TabItem]
    let pressed: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        let needs = rows.count { $0.status == .needsYou }
        Button(action: action) {
            HStack(spacing: 6) {
                if needs > 0 {
                    Circle()
                        .fill(Theme.needs)
                        .frame(width: 7, height: 7)
                        .transition(.scale.combined(with: .opacity))
                }
                Text("\(rows.count) more")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                    .contentTransition(.numericText())
                Icon(.arrowDown, size: 12, lineWidth: 1.75)
                    .foregroundStyle(Theme.chromeTertiary)
            }
            .padding(.leading, needs > 0 ? 9 : 10)
            .padding(.trailing, 9)
            .frame(height: 24)
            .background(Theme.overlay(pressed ? 0.1 : hovering ? 0.08 : 0.06), in: .rect(cornerRadius: 7))
            .contentShape(.rect(cornerRadius: 7))
            .animation(Motion.status, value: needs > 0)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip(needs > 0 ? "\(rows.count) more tabs, \(needs) needs you" : "\(rows.count) more tabs")
        .accessibilityLabel("\(rows.count) more tabs")
        .accessibilityValue(needs > 0 ? "\(needs) needs you" : "")
    }
}
