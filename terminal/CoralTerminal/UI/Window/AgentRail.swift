import SwiftUI

/// The sidebar folded (A3, ⌃⌘S): a narrow rail of the project's agents with their rings, the actions as
/// squares, and the other projects as tiles with their badges. Nothing waiting is ever hidden.
struct AgentRail: View {
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    let menus: TabMenus
    /// Shared with the sidebar: each mark travels between the two.
    let marks: Namespace.ID
    /// The tab strip as a block of its own in a narrow, tall block (L5, Figma Q3): the same marks with no sidebar
    /// behind them. The project's tile lists the projects, and search is a piece of its own.
    var piece = false
    /// As wide as its block lets it be, the rail's own at most.
    var width: CGFloat = AgentRail.width

    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let width: CGFloat = 68

    var body: some View {
        VStack(spacing: 10) {
            if let project = model.selectedProject {
                if piece {
                    ProjectSquare(project: project, pressed: ui.topMenu == .switcher) {
                        ui.toggleTopMenu(.switcher, selection: TopBar.projectRow(model))
                    }
                    .modifier(AnchorRecorder(menu: .switcher, ui: ui))
                } else {
                    ExpandTile(project: project) { actions.perform(.sidebarToggle) }
                }
            }
            Button {
                // A piece is drawn over the click catcher, as the strip is: its own clicks close what is open.
                if piece {
                    ui.closeOverlays(refocus: false)
                    ui.releaseListKeys()
                }
                ui.toggleComposer(model: model)
            } label: {
                Icon(.plus, size: 18, lineWidth: 1.75)
                    .foregroundStyle(Theme.coralText)
                    .frame(width: 36, height: 36)
                    .background { CoralWash(cornerRadius: 10) }
                    .contentShape(.rect(cornerRadius: 10))
            }
            .buttonStyle(PressStyle())
            .tip("New agent", keys: "⌘N")
            if !piece {
                SquareButton(icon: .search, plain: true, help: "Search", keys: "⌘K") { actions.perform(.searchOpen) }
            }
            SquareButton(icon: .dashboardSquare, selected: homeSelected && ui.yoursTab == nil, plain: true, help: "Overview", keys: "⌘1") {
                if piece { ui.closeOverlays(refocus: false) }
                actions.perform(.overview)
            }
            Rectangle().fill(Theme.overlay(0.08)).frame(width: 22, height: 1)
            ScrollView {
                VStack(spacing: 8) {
                    // The list on screen: the open project's tabs, or All's.
                    ForEach(model.scopeTabs()) { tab in
                        // A piece's marks travel nowhere: a sidebar of the same layout may hold the same ones.
                        RailMark(tab: tab, selected: !homeSelected && model.selectedTabID == tab.id, actions: actions,
                                 ui: ui, selection: selection, marks: marks, morph: !reduceMotion && !piece,
                                 closes: piece, tracked: tracked)
                            .transition(.opacity)
                    }
                    // A piece's block may be short: the other projects scroll with the marks, so neither is ever
                    // squeezed out of it.
                    if piece {
                        Rectangle().fill(Theme.overlay(0.08)).frame(width: 22, height: 1).padding(.vertical, 2)
                        projects
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 2)
                .id(model.allShown ? WorkspaceUI.allRowID : model.selectedProjectID)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
            }
            .scrollIndicators(.never)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { if tracked { ui.rowsViewport = $0 } }
            .frame(maxHeight: .infinity, alignment: .top)
            if !piece { projects }
        }
        .padding(.top, 6)
        .padding(.bottom, 8)
        .frame(width: width)
        .frame(maxHeight: .infinity)
    }

    /// As the Projects list: by last use, each with its own ⌃ key. All lists every project's tabs above, so each
    /// project keeps its tile: the way to its own list.
    private var projects: some View {
        ForEach(model.projectsByRecent.filter { model.allShown || $0.project.id != model.selectedProjectID },
                id: \.project.id) { item in
            let project = item.project
            RailProject(project: project, index: item.index, needs: model.needsCount(project.id),
                        activity: model.activity(project.id)) {
                if piece { ui.closeOverlays(refocus: false) }
                actions.perform(.projectSwitch(project.id))
            }
        }
    }

    private var homeSelected: Bool { ui.homeShown || model.selectedTab == nil }

    /// Whether the marks are the window's own rows for a right-click, a drag and the hover card. A piece beside a
    /// sidebar is not: the sidebar's rows are, and two lists can't both say where a tab's row is.
    private var tracked: Bool { !piece || !ui.layout.columns.contains(.sidebar) }
}

/// The top of the folded rail: the project's tile, which is also the way back. Hovering turns it into the
/// sidebar icon; a click opens the sidebar (like an app logo on a folded web sidebar).
private struct ExpandTile: View {
    let project: Project
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                ProjectTile(project: project, size: 32, radius: 9)
                    .opacity(hovering ? 0 : 1)
                    .scaleEffect(hovering ? 0.9 : 1)
                Icon(.sidebarLeft, size: 19)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 32, height: 32)
                    .background(Theme.overlay(0.06), in: .rect(cornerRadius: 9))
                    .opacity(hovering ? 1 : 0)
                    .scaleEffect(hovering ? 1 : 0.9)
            }
            .contentShape(.rect(cornerRadius: 9))
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip("Show sidebar", keys: ShortcutMap.shown(.toggleSidebar))
    }
}

/// The top of the tab strip's column form (L5): the open project's tile, which lists every project.
private struct ProjectSquare: View {
    let project: Project
    let pressed: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ProjectTile(project: project, size: 32, radius: 9)
                .padding(2)
                .background(Theme.overlay(pressed ? 0.1 : hovering ? 0.06 : 0), in: .rect(cornerRadius: 10))
                .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip("Switch project")
        .accessibilityLabel("Project \(project.name)")
        .accessibilityHint("Lists every project")
        .accessibilityAddTraits(pressed ? .isSelected : [])
    }
}

/// One agent on the rail: its mark in a 36pt square, raised when it's the open tab. Hover shows the title
/// card; right-click the tab menu, as on a sidebar row.
private struct RailMark: View {
    let tab: TabItem
    let selected: Bool
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    let selection: Namespace.ID
    let marks: Namespace.ID
    let morph: Bool
    /// A click closes an open dropdown or the search box first (the tab strip's column form, drawn over the catcher).
    var closes = false
    /// Whether this mark is the tab's row for the hover card and a right-click.
    var tracked = true

    @State private var hovering = false

    var body: some View {
        AgentMark(kind: tab.kind, status: tab.status, background: tab.inBackground, size: 24)
            .matched("mark-\(tab.id)", in: marks, enabled: morph)
            .frame(width: 36, height: 36)
            .background {
                if selected {
                    SelectedBackground(cornerRadius: 10)
                        .matchedGeometryEffect(id: "selection", in: selection)
                } else if hovering {
                    RoundedRectangle(cornerRadius: 10).fill(Theme.overlay(0.05)).transition(.opacity)
                }
            }
            .overlay {
                if ui.menuTabID == tab.id {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Theme.textSecondary, lineWidth: 1.5)
                        .transition(.opacity)
                }
            }
            .contentShape(.rect(cornerRadius: 10))
            .onTapGesture {
                if closes { ui.closeOverlays(refocus: false) }
                ui.hideCard()
                ui.hideHome()
                actions.perform(.tabFocus(tab.id))
                ui.focusOpened(tab.id, model: model)
            }
            .onHover { inside in
                withAnimation(Motion.hover) { hovering = inside }
                if tracked { ui.rowHover(tab.id, inside) }
            }
            .anchorPreference(key: RowAnchorKey.self, value: .bounds) { tracked ? [tab.id: $0] : [:] }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                if tracked { ui.setRowFrame(tab.id, $0, from: .rail) }
            }
            .onDisappear { if tracked { ui.setRowFrame(tab.id, nil, from: .rail) } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(tab.title), \(tab.subtitle)")
            .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}

/// Needs you's count on the bell's corner, where its block has no room for it beside the bell (L5, Figma Q1): the
/// amber capsule a project's count is on the folded sidebar.
struct NeedsBadge: View {
    let count: Int

    var body: some View {
        Text("\(count)")
            .font(.system(size: 9.5, weight: .bold))
            .foregroundStyle(Theme.onNeeds)
            .contentTransition(.numericText())
            .padding(.horizontal, 4)
            .frame(minWidth: 15, minHeight: 15)
            .background(Theme.needs, in: .capsule)
    }
}

/// Another project on the rail: its tile, with an amber count when something there needs you, or a blue dot
/// while something works.
private struct RailProject: View {
    let project: Project
    let index: Int
    let needs: Int
    let activity: AgentStatus?
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            ProjectTile(project: project, size: 26, radius: 7, letters: 1)
                .opacity(activity == nil ? 0.5 : 1)
                .frame(width: 36, height: 30)
                .overlay(alignment: .topTrailing) {
                    ZStack {
                        if needs > 0 {
                            Text("\(needs)")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(Theme.onNeeds)
                                .contentTransition(.numericText())
                                .padding(.horizontal, 4)
                                .frame(minWidth: 15, minHeight: 15)
                                .background(Theme.needs, in: .capsule)
                                .padding(2)
                                .background(Theme.chrome, in: .capsule)
                                .offset(x: 2, y: -5)
                                .transition(.scale(scale: 0.5).combined(with: .opacity))
                        } else if activity == .working {
                            Circle().fill(Theme.working)
                                .frame(width: 8, height: 8)
                                .padding(2)
                                .background(Theme.chrome, in: .circle)
                                .offset(x: -1, y: -3)
                                .transition(.scale(scale: 0.5).combined(with: .opacity))
                        }
                    }
                    .animation(Motion.status, value: needs)
                    .animation(Motion.status, value: activity)
                }
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .tip(project.name, keys: index < 9 ? "⌃\(index + 1)" : nil)
    }
}
