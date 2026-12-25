import SwiftUI

/// "Restore agents?" (T4.2, Figma `1436:12920`): the projects on the left, the selected project's tabs on the right,
/// a checkbox each. ↵ restores what is checked, Esc is Not now; ↑ ↓ move, ← → and Tab switch between the lists,
/// Space checks. Rows fade in one after another; checks and counts change in place.
struct RestoreSheet: View {
    @Bindable var restore: RestoreAgents
    /// The room it has: it shrinks to fit a small window, never past its own size.
    var room: CGSize = CGSize(width: 980, height: 600)

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    static let title = "Restore agents?"

    var body: some View {
        HStack(spacing: 0) {
            projectColumn
                .frame(width: min(360, room.width * 0.38))
                .background(Theme.overlay(0.025))
            Rectangle().fill(Theme.hairline(0.08)).frame(width: 1)
            tabColumn
        }
        .frame(width: max(min(980, room.width), 0), height: max(min(600, room.height), 0))
        .background {
            RoundedRectangle(cornerRadius: 14).fill(Theme.card)
                .shadow(color: Theme.popoverShadow, radius: 24, y: 8)
        }
        .clipShape(.rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel(Self.title)
        .onAppear {
            withAnimation(reduceMotion ? nil : Motion.standard) { shown = true }
            restore.loadStories()
            AccessibilityNotification.Announcement("\(Self.title) \(restore.subtitle())").post()
        }
    }

    // MARK: Projects

    private var projectColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(Self.title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(restore.subtitle())
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)
            .padding(.bottom, 14)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(Array(restore.projects.enumerated()), id: \.element.id) { index, project in
                        projectRow(project, index: index)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 2)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Keycap("⇧⌘T")
                Text("Recently closed, any time")
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 18)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Shift Command T opens Recently closed, any time")
        }
    }

    private func projectRow(_ project: RestoreAgents.ProjectRow, index: Int) -> some View {
        let selected = restore.selectedProject == project.id
        let none = !project.tabs.contains(where: restore.checked.contains)
        let all = project.tabs.allSatisfy(restore.checked.contains)
        return HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 3)
                .fill(Color(rgb: project.color))
                .frame(width: 10, height: 10)
                .padding(.top, 4)
                .opacity(none ? 0.45 : 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(project.name)
                        .font(TypeScale.rowTitle)
                        .foregroundStyle(none ? Theme.textTertiary : Theme.textPrimary)
                        .lineLimit(1)
                    if let status = restore.projectStatus(project), !none {
                        Circle().fill(Self.color(status)).frame(width: 6, height: 6)
                            .transition(.opacity)
                    }
                }
                Text(restore.projectLine(project))
                    .font(TypeScale.rowSubtitle)
                    .foregroundStyle(none ? Theme.textTertiary : Theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                Text(restore.countLabel(project))
                    .contentTransition(.numericText())
                if !none {
                    Icon(.tick, size: 11, lineWidth: 1.8)
                        .transition(.opacity)
                }
            }
            .font(TypeScale.small)
            .foregroundStyle(Theme.textTertiary)
            .padding(.top, 2)
            .onTapGesture { restore.toggleProject(project.id) }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(selected ? Theme.overlay(0.07) : .clear)
        }
        // The keyboard ring sits inside the row, on its own shape, so the list's edge never cuts it.
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Theme.coral, lineWidth: 2)
                .opacity(selected && restore.focus == .projects ? 1 : 0)
        }
        .contentShape(.rect)
        .onTapGesture {
            restore.focus = .projects
            restore.select(project.id)
        }
        .opacity(shown || reduceMotion ? 1 : 0)
        .offset(y: shown || reduceMotion ? 0 : 4)
        .animation(reduceMotion ? nil : Motion.standard.delay(Double(index) * 0.03), value: shown)
        .animation(Motion.hover, value: restore.checked)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(project.name), \(restore.projectLine(project)), \(restore.countLabel(project))")
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityValue(all ? "all checked" : none ? "skipped" : "some checked")
        .accessibilityAction(named: all ? "Skip project" : "Check project") { restore.toggleProject(project.id) }
    }

    // MARK: Tabs

    private var tabColumn: some View {
        let project = restore.projects.first { $0.id == restore.selectedProject }
        return VStack(alignment: .leading, spacing: 0) {
            if let project {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color(rgb: project.color))
                        .frame(width: 10, height: 10)
                    Text("\(project.name) · \(project.tabs.count == 1 ? "1 tab" : "\(project.tabs.count) tabs")")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                }
                .padding(.horizontal, 24)
                .padding(.top, 24)
                .padding(.bottom, 14)
                .accessibilityAddTraits(.isHeader)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(project.tabs.enumerated()), id: \.element) { index, id in
                            if let row = restore.rows[id] { tabRow(row, index: index) }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 2)
                }
                .id(project.id)
                .transition(.opacity)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                SheetChoiceButton(title: restore.restoreTitle, key: "↵", style: .coral, focused: false) {
                    restore.restore()
                }
                .disabled(restore.checked.isEmpty)
                .opacity(restore.checked.isEmpty ? 0.5 : 1)
                SheetChoiceButton(title: "Not now", key: "esc", style: .plain, focused: false) { restore.notNow() }
            }
            .animation(Motion.hover, value: restore.checked.count)
            .padding(.horizontal, 24)
            .padding(.bottom, 22)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(Motion.standard, value: restore.selectedProject)
    }

    private func tabRow(_ row: RestoreAgents.TabRow, index: Int) -> some View {
        let on = restore.checked.contains(row.id)
        let focused = restore.focus == .tabs && restore.focusedTab == row.id
        let detail = restore.detail(row)
        return HStack(alignment: .top, spacing: 12) {
            Checkbox(on: on)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(row.title) · \(PreviewPolicy.agentWord(row.agentName))")
                    .font(TypeScale.rowTitle)
                    .foregroundStyle(on ? Theme.textPrimary : Theme.textTertiary)
                    .lineLimit(1)
                Text(detail)
                    .font(TypeScale.caption)
                    .foregroundStyle(on ? Theme.textSecondary : Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineLimit(3)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8).fill(focused ? Theme.overlay(0.05) : .clear))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Theme.coral, lineWidth: 2)
                .opacity(focused ? 1 : 0)
        }
        .contentShape(.rect)
        .onTapGesture {
            restore.focus = .tabs
            restore.focusedTab = row.id
            restore.toggle(row.id)
        }
        .animation(Motion.hover, value: on)
        .animation(Motion.standard, value: detail)
        .opacity(shown || reduceMotion ? 1 : 0)
        .animation(reduceMotion ? nil : Motion.standard.delay(0.06 + Double(index) * 0.03), value: shown)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.title), \(PreviewPolicy.agentWord(row.agentName)). \(detail)")
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(on ? "checked" : "unchecked")
        .accessibilityAction { restore.toggle(row.id) }
    }

    static func color(_ status: AgentStatus) -> Color {
        switch status {
        case .needsYou: Theme.needs
        case .working: Theme.working
        case .done: Theme.done
        case .idle: Theme.neutralDot
        }
    }
}
