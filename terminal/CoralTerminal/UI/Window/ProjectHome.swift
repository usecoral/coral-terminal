import SwiftUI

/// The Overview page (O1): the project at a glance (`OverviewBoard`), shown for Overview and ⌘1, and whenever
/// the project has no tab open. A project with nothing to list (no tabs, or none needing you, working, done, in
/// a worktree or running) shows the empty state instead: the mark, "What's next in …?" and the start card. In All
/// (AO1) it is every project's Overview, and with no tab open anywhere "What's next?" (AO3).
struct ProjectHome: View {
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    let project: Project
    let menus: TabMenus
    let starter: TabStarter

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// All shows, so this is every project's Overview, not the one selected underneath.
    private var inAll: Bool { model.allShown }

    var body: some View {
        let sections = inAll ? OverviewSections.all(model: model, ui: ui)
            : OverviewSections(model: model, ui: ui, project: project)
        ZStack {
            if sections.isEmpty {
                emptyState
                    .transition(.opacity)
            } else {
                OverviewBoard(actions: actions, ui: ui, project: project, menus: menus, starter: starter,
                              sections: sections, inAll: inAll)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.2) : Motion.standard, value: sections.isEmpty)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 28) {
            CoralMark(size: 44)
                .accessibilityHidden(true)
            Text(inAll ? "What's next?"
                 : model.isHome(project.id) ? "Terminals with no project" : "What's next in \(project.name)?")
                .font(.system(size: 24, weight: .semibold))
                .tracking(-0.5)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            // All's two buttons sit side by side (AO3); a project's start card stacks over its New Terminal.
            let stack = inAll ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 16))
            stack {
                // Home takes Terminals only: an agent starts in a project. All has no one project to start in: New
                // agent asks for the folder first (AO3).
                if inAll {
                    CTButton("New agent", key: "⌘N", icon: .plus) { ui.pickProjectForAgent?() }
                        .accessibilityLabel("New agent")
                } else if !model.isHome(project.id) {
                    StartCard(actions: actions, ui: ui, menus: menus, starter: starter, project: project)
                        .frame(maxWidth: 640)
                }
                // The other way in (Figma C7): a plain Terminal, loose in the project's folder. Its key shows only
                // while ⌘T opens a Terminal (Settings' "+ and ⌘T open"), as the person's own keys.
                CTButton("New Terminal", key: starter.newTabIsTerminal ? ShortcutMap.shown(.newTab) : nil,
                         icon: .terminal, action: openTerminal)
                    .accessibilityLabel("New Terminal")
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func openTerminal() {
        // In All, Home's, as ⌘T there.
        if inAll {
            ui.hideCard()
            ui.closeOverlays(refocus: false)
            actions.perform(.terminalNew)
            return
        }
        // This project's, loose in its folder, whatever the sidebar lists (in All, ⌘T's would be Home's).
        let placement = TabStarter.Placement(projectID: project.id, groupID: nil, afterTab: nil, folder: project.folder)
        ui.hideCard()
        ui.closeOverlays(refocus: false)
        starter.openTerminal(at: placement)
    }
}
