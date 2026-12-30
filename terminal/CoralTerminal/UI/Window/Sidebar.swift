import AppKit
import SwiftUI

/// The sidebar (A1, option E), sitting on the window chrome under the top bar: the current project's header,
/// New agent, Overview, the project's loose tabs and then its groups of agents, and under a divider every
/// project.
struct Sidebar: View {
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    let menus: TabMenus
    /// Opens a group's quick adds ("+ ⌄").
    let starter: TabStarter
    /// Shared with the rail: each tab's mark travels between the two when the sidebar folds.
    let marks: Namespace.ID
    /// How wide it is drawn: Coral's own, or what a layout or a line dragged gives it (L4).
    var width: CGFloat = Sidebar.width

    @Namespace private var selection
    @Namespace private var rows
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The Projects area's height and fold, kept for next time.
    @State private var split = SidebarSplitState()
    /// The column's height under the pinned top, and the Projects rows' own height.
    @State private var room: CGFloat = 0
    /// The column's own height: the person's sections together get a share of it (`yoursShare`).
    @State private var column: CGFloat = 0
    /// The shared room's whole height, and what the person's views between the two lists take of it (P4.1).
    @State private var whole: CGFloat = 0
    @State private var yoursHeights: [String: CGFloat] = [:]
    @State private var projectsListHeight: CGFloat = 0
    /// While the divider is dragged: the height it started at, the height asked for, and the one shown.
    @State private var splitStart: CGFloat?
    @State private var splitWanted: CGFloat = 0
    @State private var splitLive: CGFloat?

    /// The list's frames, and what they add up to: the edge fades, the "need you" chips, the pinned header.
    @State private var edges = ListEdges()
    @State private var fadeTop = false
    @State private var fadeBottom = false
    @State private var needsAbove: [String] = []
    @State private var needsBelow: [String] = []
    @State private var pinned: PinnedHeader?

    static let width: CGFloat = 252
    /// The pinned copy of a group header.
    static let stickyHeight: CGFloat = 28
    /// A header's top padding less its pinned copy's: the copy takes over where the two names line up.
    static let stickyLead: CGFloat = 7
    static let fadeHeight: CGFloat = 14
    /// The gap between the last loose tab and the first group header (Figma C4).
    static let looseGap: CGFloat = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Self.pieces(ui.layout.sidebar), id: \.self) { piece in
                switch piece {
                case .section(let element): section(element)
                case .room(let elements): sharedRoom(elements)
                }
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 6)
        .padding(.bottom, 4)
        // Leading: a line too wide for the column loses its end, never pushes every row's start out of sight.
        .frame(width: width, alignment: .leading)
        .frame(maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { column = $0 }
        .onChange(of: model.selectedProjectID) { _, project in
            ui.sidebarDrag.cancel(actions: actions, gestureContinues: false)
            // All keeps every project's rows.
            if !model.allShown {
                edges.keep(tabs: Set(model.tabs(in: project).map(\.id)),
                           groups: Set(model.groups(in: project).map(\.id)))
            }
            refresh()
        }
        .onChange(of: model.allShown) { _, all in
            ui.sidebarDrag.cancel(actions: actions, gestureContinues: false)
            if !all {
                let project = model.selectedProjectID
                edges.keep(tabs: Set(model.tabs(in: project).map(\.id)),
                           groups: Set(model.groups(in: project).map(\.id)))
            }
            refresh()
        }
        .onChange(of: needsHere) { refresh() }
        .onChange(of: model.sidebarMode) { refresh() }
        .onChange(of: model.allSort) { refresh() }
        // Also on appear: a folded sidebar comes out for the rename with it already set.
        .onChange(of: model.renamingGroupID, initial: true) { _, id in
            if let id { showHeader(forRenaming: id) }
        }
        .onDisappear { ui.sidebarDrag.cancel(actions: actions, gestureContinues: false) }
    }

    /// A group's name is edited in its header, which only the Groups view shows: it comes in and takes the
    /// keyboard. (A group of another project is `WorkspaceView`'s: it ends that rename at once.)
    private func showHeader(forRenaming id: String) {
        guard model.group(id)?.projectID == model.selectedProjectID else { return }
        // All shows no group headers: the project's own list comes in for the rename. Home has none, so its
        // group keeps its first name.
        if model.isHome(model.selectedProjectID) {
            actions.cancelGroupRename()
            return
        }
        if model.allShown { actions.perform(.projectSwitch(model.selectedProjectID)) }
        if model.sidebarMode != .groups { actions.perform(.sidebarMode(.groups)) }
    }

    private var projectTransition: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(y: 6)),
                                              removal: .opacity.combined(with: .offset(y: -6)))
    }

    /// The tabs of the list on screen that need you, so a chip comes or goes when one starts or stops.
    private var needsHere: [String] {
        (model.allShown ? model.tabs : model.tabs(in: model.selectedProjectID))
            .filter { $0.status == .needsYou }.map(\.id)
    }

    // MARK: Sections

    /// The layout's sections (F.3) as the column stacks them: the tab list and Projects share what's left of
    /// its height, so they go together.
    enum Piece: Hashable {
        case section(LayoutElement)
        case room([LayoutElement])
    }

    /// A view of the person's own between the tab list and Projects (Figma P1) sits in their room with them, at its
    /// own height; anywhere else it is a section like Coral's.
    static func pieces(_ sections: [LayoutElement]) -> [Piece] {
        let shares = { (element: LayoutElement) in element == .tabs || element == .projects }
        let first = sections.firstIndex(where: shares), last = sections.lastIndex(where: shares)
        var pieces: [Piece] = []
        for (i, element) in sections.enumerated() {
            let between = element.view != nil && first.map { i > $0 } == true && last.map { i < $0 } == true
            guard shares(element) || between else {
                pieces.append(.section(element))
                continue
            }
            if case .room(let shared)? = pieces.last {
                pieces[pieces.count - 1] = .room(shared + [element])
            } else {
                pieces.append(.room([element]))
            }
        }
        return pieces
    }

    @ViewBuilder
    private func section(_ element: LayoutElement) -> some View {
        switch element {
        case .projectHeader:
            // All's header takes the project's place, and back, with a short fade.
            ZStack {
                if model.allShown {
                    AllHeader(actions: actions, menus: menus)
                        .transition(.opacity)
                } else {
                    ProjectHeader(actions: actions, menus: menus, ui: ui)
                        .transition(.opacity)
                }
            }
        case .newAgent: newAgentButtons
        case .overview: nav
            GitHubHint(actions: actions)  // I3.5c: once per Mac, for a project with a GitHub remote
        case .yours(let view): YoursSection(view: view, ui: ui, actions: actions, most: yoursShare)
        default: EmptyView()
        }
    }

    /// How tall each of the person's sections may be at most (P4.1): together their areas take no more than 45% of
    /// the column, however many a layout places and however tall it asks them to be, so the tab list and Projects
    /// are never squeezed out of sight. Before the column is measured: no limit beyond the layout's own.
    private var yoursShare: CGFloat {
        let count = ui.layout.views(in: .sidebar).count
        guard column > 0, count > 0 else { return .infinity }
        return Self.yoursShare(column: column, count: count)
    }

    static func yoursShare(column: CGFloat, count: Int) -> CGFloat {
        column * 0.45 / CGFloat(max(count, 1))
    }

    /// The tab list over Projects, in what's left of the column. A view of the person's own between them takes its
    /// own height first; the two lists share the rest.
    private func sharedRoom(_ elements: [LayoutElement]) -> some View {
        // With a view of the person's own in the room the tab list is only as tall as its rows, so the view sits
        // right under the last one (Figma P1) and the room that is left opens above Projects. A list longer than
        // the room scrolls as before.
        let hugs = elements.contains { $0.view != nil }
        let rows = edges.content["list-\(model.listEpoch)"]?.height
        return VStack(spacing: 0) {
            ForEach(elements, id: \.self) { element in
                if element == .tabs {
                    ScrollViewReader { proxy in projectArea(proxy) }
                        .frame(maxHeight: hugs ? rows ?? .infinity : .infinity)
                } else if let view = element.view {
                    YoursSection(view: view, ui: ui, actions: actions, most: yoursShare)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { yoursHeights[view.part] = $0 }
                        .onDisappear { yoursHeights[view.part] = nil }
                } else {
                    if hugs { Spacer(minLength: 0) }
                    projectsArea
                }
            }
        }
        .frame(maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { whole = $0 }
        .onChange(of: whole - yoursHeights.values.reduce(0, +), initial: true) { _, left in room = max(left, 0) }
    }

    // MARK: Top

    /// New agent and its "⌄" (Figma C5): one coral wash, a hairline between the halves, like a group's "+ ⌄".
    private var newAgentButtons: some View {
        HStack(spacing: 0) {
            Button { startNewAgent() } label: {
                HStack(spacing: 6) {
                    Icon(.plus, size: 16, lineWidth: 1.75)
                    Text("New agent")
                        .font(TypeScale.button)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .tip("New agent", keys: "⌘N")
            Rectangle()
                .fill(Theme.coralHairline)
                .frame(width: 1, height: 18)
                .accessibilityHidden(true)
            NewAgentMenu(actions: actions, ui: ui, starter: starter)
        }
        .foregroundStyle(Theme.coralText)
        .background { CoralWash(cornerRadius: 9) }
        .clipShape(.rect(cornerRadius: 9))
        .padding(.horizontal, 4)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    /// The floating composer, on the open tab's group; a second click closes it.
    private func startNewAgent() {
        ui.releaseListKeys()
        ui.toggleComposer(model: model)
    }

    // MARK: Nav

    private var nav: some View {
        NavRow(icon: .dashboardSquare, title: "Overview", selected: homeSelected && ui.yoursTab == nil,
               hasKeys: ui.listKeys == .tabs && ui.homeShown, selection: selection) {
            actions.perform(.overview)
            ui.takeListKeys(.tabs)
        } trailing: {
            Keycap("⌘1")
        }
    }

    private var homeSelected: Bool { ui.homeShown || model.selectedTab == nil }

    // MARK: Project

    /// The project's list with what floats over it: the pinned group header, the "need you" chips, the toast.
    private func projectArea(_ proxy: ScrollViewProxy) -> some View {
        ZStack(alignment: .top) {
            if model.allShown || model.selectedProject != nil {
                // One list while All comes or goes, so its rows glide; a new one for another project's.
                listContent(key: "list-\(model.listEpoch)")
                    .id(model.listEpoch)
                    .transition(projectTransition)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .top) { topMarks(proxy) }
        .overlay(alignment: .bottom) { bottomChip(proxy) }
        .overlay(alignment: .bottom) { toast }
        .onAppear {
            // No animation: each step of the drag's auto-scroll is crisp.
            ui.sidebarDrag.scrollToward = { id, up in proxy.scrollTo(id, anchor: up ? .top : .bottom) }
        }
        .onDisappear {
            // A sidebar coming back while this one fades out has set its own already.
            if !ui.sidebarShown { ui.sidebarDrag.scrollToward = nil }
        }
        // ↑ ↓ in the list open the row above or below: it comes into sight with the least scroll.
        .onChange(of: model.selectedTabID) { _, id in
            guard ui.listKeys == .tabs, let id else { return }
            if reduceMotion {
                proxy.scrollTo(id)
            } else {
                withAnimation(Motion.standard) { proxy.scrollTo(id) }
            }
        }
    }

    /// The list: All's rows, or the open project's. `key` names its frames, so a list fading out on a project
    /// switch can't mix them into the new one's.
    private func listContent(key: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Self.rowSpacing) {
                // The person's whole-tab views (P4.1, Figma P3) lead the list: they belong to the window, not to a
                // group.
                ForEach(ui.layout.views(in: .tab), id: \.part) { view in
                    YoursTabRow(view: view, ui: ui, actions: actions, selection: selection)
                }
                if model.allShown {
                    allRows
                } else if let project = model.selectedProject {
                    switch model.sidebarMode {
                    case .groups: groupedRows(project)
                    case .byState: stateRows(project)
                    }
                }
            }
            // One line per tree (Figma AS1), over the rows, from each lead's mark to its last child's.
            .overlayPreferenceValue(TreeMarkKey.self) { anchors in
                GeometryReader { proxy in
                    StartedTreeLines(trees: treeLinks, marks: anchors.mapValues { proxy[$0] })
                }
                .allowsHitTesting(false)
            }
            // A tab an agent started slides in, and its group's count ticks (0.25 s).
            .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.25, dampingFraction: 0.9),
                       value: startedIDs)
            .onChange(of: model.tabs.map(\.id), initial: true) { StartedLog.shared.note(model.tabs) }
            // The drag's frames and pointer are in the content's own space, so scrolling doesn't move them.
            .coordinateSpace(.named(SidebarDragState.space))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                ui.sidebarDrag.listWidth = $0.width
                ui.sidebarDrag.listOrigin = $0.origin
            }
            .overlay(alignment: .topLeading) { SidebarDragOverlay(drag: ui.sidebarDrag, actions: actions) }
            .padding(.bottom, 8)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                edges.content[key] = $0
                scheduleRefresh()
            }
        }
        .scrollIndicators(.never)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
            ui.rowsViewport = $0
            edges.viewport[key] = $0
            scheduleRefresh()
        }
        .mask { fadeMask }
        .onDisappear { edges.forget(list: key) }
    }

    /// The started tabs, so one arriving animates in.
    private var startedIDs: [String] { model.tabs.filter { $0.startedBy != nil }.map(\.id) }

    /// Soft top and bottom edges, each only while there is more of the list past it.
    private var fadeMask: some View {
        VStack(spacing: 0) {
            ZStack {
                LinearGradient(colors: [.clear, Theme.mask], startPoint: .top, endPoint: .bottom)
                Rectangle().fill(Theme.mask).opacity(fadeTop ? 0 : 1)
            }
            .frame(height: Self.fadeHeight)
            Rectangle().fill(Theme.mask)
            ZStack {
                LinearGradient(colors: [Theme.mask, .clear], startPoint: .top, endPoint: .bottom)
                Rectangle().fill(Theme.mask).opacity(fadeBottom ? 0 : 1)
            }
            .frame(height: Self.fadeHeight)
        }
        .animation(Motion.hover, value: fadeTop)
        .animation(Motion.hover, value: fadeBottom)
    }

    // MARK: Over the list

    /// At the list's top: the pinned copy of the group whose header scrolled away, and the chip for rows that
    /// need you above. Neither shows during a drag.
    @ViewBuilder
    private func topMarks(_ proxy: ScrollViewProxy) -> some View {
        let dragging = ui.sidebarDrag.isActive
        let header = model.sidebarMode == .groups && !model.allShown && !dragging ? pinned : nil
        let group = header.flatMap { model.group($0.id) }
        ZStack(alignment: .top) {
            if let header, let group {
                PinnedGroupHeader(group: group, tabs: model.tabs(inGroup: group.id), glass: ui.glassChrome)
                    .offset(y: header.offset)
                    .onTapGesture {
                        withAnimation(Motion.standard) { proxy.scrollTo("header-\(group.id)", anchor: .top) }
                    }
                    .transition(.opacity)
            }
            if !dragging, let nearest = needsAbove.first {
                NeedsChip(count: needsAbove.count, up: true, glass: ui.glassChrome) {
                    withAnimation(Motion.standard) { proxy.scrollTo(nearest, anchor: .center) }
                }
                .padding(.top, 8 + (group != nil ? Self.stickyHeight : 0))
                .transition(chipTransition(up: true))
            }
        }
        .frame(maxWidth: .infinity)
        .clipped()
    }

    @ViewBuilder
    private func bottomChip(_ proxy: ScrollViewProxy) -> some View {
        if !ui.sidebarDrag.isActive, let nearest = needsBelow.first {
            NeedsChip(count: needsBelow.count, up: false, glass: ui.glassChrome) {
                withAnimation(Motion.standard) { proxy.scrollTo(nearest, anchor: .center) }
            }
            .padding(.bottom, 8)
            .transition(chipTransition(up: false))
        }
    }

    private func chipTransition(up: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: up ? -4 : 4))
    }

    /// A frame moved: one `refresh()` on the next main-queue turn, however many rows moved in this one.
    private func scheduleRefresh() {
        guard !edges.refreshPending else { return }
        edges.refreshPending = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                edges.refreshPending = false
                refresh()
            }
        }
    }

    /// Works out the fades, chips and pinned header from the frames in hand, and only writes what changed:
    /// the frames move on every scroll frame.
    private func refresh() {
        let project = model.selectedProjectID
        let key = "list-\(model.listEpoch)"
        guard let viewport = edges.viewport[key], !viewport.isEmpty else { return }
        let content = edges.content[key] ?? viewport
        let top = content.minY < viewport.minY - 0.5
        let bottom = content.maxY > viewport.maxY + 0.5
        if top != fadeTop || bottom != fadeBottom {
            withAnimation(Motion.hover) {
                fadeTop = top
                fadeBottom = bottom
            }
        }

        let needs = Set(needsHere)
        let off = SidebarSplit.offscreen(edges.rows.filter { needs.contains($0.key) }, in: viewport)
        if off.above != needsAbove || off.below != needsBelow {
            withAnimation(Motion.hover) {
                needsAbove = off.above
                needsBelow = off.below
            }
        }

        var next: PinnedHeader?
        if model.sidebarMode == .groups, !model.allShown {
            // The loose tabs sit above the first header, so no copy pins over them.
            let headers: [(id: String, frame: CGRect)] = model.groups(in: project).compactMap { group in
                edges.headers[group.id].map { (id: group.id, frame: $0.offsetBy(dx: 0, dy: Self.stickyLead)) }
            }
            if let hit = SidebarSplit.sticky(headers: headers, top: viewport.minY, height: Self.stickyHeight),
               !model.isCollapsed(hit.id), !model.tabs(inGroup: hit.id).isEmpty {
                next = PinnedHeader(id: hit.id, offset: hit.offset)
            }
        }
        if (next == nil) != (pinned == nil) {
            withAnimation(Motion.hover) { pinned = next }
        } else if next != pinned {
            pinned = next
        }
    }

    // MARK: Rows

    @ViewBuilder
    private func groupedRows(_ project: Project) -> some View {
        let drag = ui.sidebarDrag
        // A group whose every tab is put away has nothing to show: its header goes too (PA2).
        let groups = model.groups(in: project.id).filter { group in
            let tabs = model.tabs(inGroup: group.id)
            return tabs.isEmpty || !model.shown(tabs).isEmpty
        }
        let loose = model.shown(model.looseTabs(in: project.id))
        // Who started whom, once for this list's rows (`StartedRows.line`).
        let lineage = AgentTrees.Lineage(model.tabs)
        // Tabs and groups drag in this view only. A row or header whose name is being edited keeps the mouse
        // for its text; every other one still drags (and ends that edit). The loose tabs come first, right
        // under Overview (newest first), with a small gap before the first group (Figma C4: no heading).
        ForEach(loose) { tab in
            draggableRow(tab, enabled: model.renamingTabID != tab.id,
                         shape: RowShape(line: StartedRows.line(for: tab, members: nil, tabs: model.tabs,
                                                                lineage: lineage, project: projectName)))
            repoCard(after: tab)
        }
        // T2.6: under the loose tabs it is about, the offer to group the ones on one branch.
        // It stays while a drag goes on: going away would move every header under the pointer.
        if let suggestion = model.groupSuggestion(in: project.id) {
            GroupSuggestionCard(suggestion: suggestion, actions: actions, ui: ui)
                .id(suggestion.projectID + "\n" + suggestion.branch)
                .padding(.top, 4)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
        }
        if !loose.isEmpty && !groups.isEmpty {
            Color.clear.frame(height: Self.looseGap)
                .accessibilityHidden(true)
        }
        ForEach(groups) { group in
            let tabs = model.shown(model.tabs(inGroup: group.id))
            GroupHeader(group: group, tabs: tabs, collapsed: model.isCollapsed(group.id),
                        highlighted: drag.highlightedHeader == group.id, actions: actions, ui: ui, starter: starter) {
                guard !drag.suppressesTap else { return }
                actions.perform(.groupToggle(group.id))
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDragState.space)) } action: {
                drag.headerFrames[group.id] = $0
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                edges.headers[group.id] = $0
                scheduleRefresh()
            }
            .onDisappear { edges.headers[group.id] = nil }
            .modifier(SidebarSourceLook(look: drag.look(ofGroup: group.id), animation: drag.collapseAnimation))
            .modifier(SidebarDragSource(item: .group(group.id), actions: actions, ui: ui,
                                        enabled: model.renamingGroupID != group.id))
            .id("header-\(group.id)")
            .transition(.opacity)
            if !model.isCollapsed(group.id) {
                // Agents start agents (Figma AS1): each lead, then the tabs it started under it.
                let placed = StartedRows.ordered(tabs)
                let leads = Set(placed.compactMap(\.under))
                ForEach(placed) { row in
                    let tab = row.tab
                    draggableRow(tab, enabled: model.renamingTabID != tab.id,
                                 shape: RowShape(line: StartedRows.line(for: tab, members: tabs, tabs: model.tabs,
                                                                        lineage: lineage, project: projectName),
                                                 underLead: row.under != nil, leadsTree: leads.contains(tab.id)))
                    repoCard(after: tab)
                }
            }
        }
        putAwayFold(project.id, model.putAway(in: project.id))
        if drag.showsNewGroupSlot {
            NewGroupSlot(hovered: drag.newGroupHovered)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDragState.space)) } action: {
                    drag.newGroupFrame = $0
                }
                .padding(.top, 10)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4)))
        }
    }

    /// T2.11 (Figma K2, Home A3): under a plain Terminal that cloned a repo or sits in one, the offer to open it as a
    /// project. It slides in under the row, as the group suggestion does.
    @ViewBuilder
    private func repoCard(after tab: TabItem) -> some View {
        if let offer = model.repoOffer, offer.tabID == tab.id {
            RepoOfferCard(offer: offer, actions: actions, ui: ui)
                .id("repo-" + offer.folder)
                .padding(.top, 4)
                .padding(.bottom, 2)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
        }
    }

    /// A row of the Groups view, All by project or All's one list: it can be picked up and dragged to another spot or group.
    private func draggableRow(_ tab: TabItem, lead: String? = nil, project: String? = nil, enabled: Bool,
                              shape: RowShape = RowShape()) -> some View {
        let drag = ui.sidebarDrag
        return row(tab, lead: lead, shape: shape)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDragState.space)) } action: {
                drag.rowFrames[tab.id] = $0
            }
            .modifier(SidebarSourceLook(look: drag.look(ofTab: tab.id, group: tab.groupID, project: project),
                                        animation: drag.collapseAnimation))
            .modifier(SidebarDragSource(item: .tab(tab.id), actions: actions, ui: ui, enabled: enabled))
    }

    @ViewBuilder
    private func stateRows(_ project: Project) -> some View {
        let tabs = model.shown(model.tabs(in: project.id))
        ForEach(AgentStatus.allCases.sorted { $0.rank < $1.rank }, id: \.self) { status in
            let section = tabs.filter { $0.status == status }
            if !section.isEmpty {
                stateHeader(status, count: section.count)
                ForEach(section) { tab in row(tab) }
            }
        }
        putAwayFold(project.id, model.putAway(in: project.id))
    }

    /// Put away (Figma PA2, PA3): one row at the foot of a list, or of a project's section in All, holding the tabs put
    /// away there. Open, their rows show under it, dimmed and set in, with their live state; a click on one opens it,
    /// which brings it back. They never drag: Bring back first.
    @ViewBuilder
    private func putAwayFold(_ fold: String, _ tabs: [TabItem], names: [String: String]? = nil) -> some View {
        if !tabs.isEmpty {
            let open = model.isPutAwayFoldOpen(fold)
            PutAwayFoldHeader(tabs: tabs, open: open) { actions.togglePutAwayFold(fold) }
                .id("putaway-\(fold)")
                .transition(rowTransition)
            if open {
                ForEach(tabs) { tab in
                    row(tab, lead: names?[tab.projectID], dimmed: true)
                        .padding(.leading, 12)
                }
            }
        }
    }

    /// Snoozed (Figma SZ6): All's own section for snoozed tabs, foldable, each row with its countdown.
    @ViewBuilder
    private func snoozedSection(_ tabs: [TabItem], names: [String: String]) -> some View {
        if !tabs.isEmpty {
            let open = model.isPutAwayFoldOpen(PutAwayFold.snoozed)
            SnoozedSectionHeader(count: tabs.count, open: open) { actions.togglePutAwayFold(PutAwayFold.snoozed) }
                .id("snoozed-section")
                .transition(rowTransition)
            if open {
                ForEach(tabs) { tab in
                    row(tab, lead: names[tab.projectID], dimmed: true)
                        .padding(.leading, 12)
                }
            }
        }
    }

    /// A By state section's line: the state's dot, its name and how many.
    private func stateHeader(_ status: AgentStatus, count: Int) -> some View {
        HStack(spacing: 7) {
            Circle().fill(Theme.statusColor(status)).frame(width: 7, height: 7)
            Text(status.sectionTitle)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.chromeTertiary)
            Text("\(count)")
                .font(TypeScale.small)
                .foregroundStyle(Theme.chromeTertiary.opacity(0.7))
                .contentTransition(.numericText())
        }
        .padding(.top, 14)
        .padding(.bottom, 5)
        .padding(.leading, 10)
        .transition(.opacity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(status.sectionTitle), \(count == 1 ? "1 tab" : "\(count) tabs")")
        .accessibilityAddTraits(.isHeader)
    }

    /// A section's "+" in All by project: a Terminal last in the project, in its folder (Home: Home's start folder),
    /// its section unfolded so the new row shows.
    private func addTerminal(to project: Project) {
        ui.hideCard()
        if model.isSectionCollapsed(project.id) { actions.toggleSection(project.id) }
        let placement = model.isHome(project.id)
            ? starter.placementInHome()
            : TabStarter.Placement(projectID: project.id, groupID: nil, afterTab: nil, folder: project.folder)
        starter.openTerminal(at: placement)
    }

    /// All (Figma "All · 1" to "All · 3"): every project's tabs, by project, by state or as one list. By project a
    /// row drags among its own project's rows, and a Terminal into another project's (its shell goes there when idle);
    /// the one list is in your order, any row to any place; by state is sorted for you.
    @ViewBuilder
    private var allRows: some View {
        switch model.allSort {
        case .byProject:
            let sections = model.allSections()
            ForEach(sections) { section in
                let collapsed = model.isSectionCollapsed(section.project.id)
                AllSectionHeader(section: section, collapsed: collapsed, home: model.isHome(section.project.id),
                                 dragging: ui.sidebarDrag.isActive,
                                 toggle: {
                                     guard !ui.sidebarDrag.suppressesTap else { return }
                                     actions.toggleSection(section.project.id)
                                 },
                                 open: {
                                     guard !ui.sidebarDrag.suppressesTap else { return }
                                     actions.perform(.projectSwitch(section.project.id))
                                 },
                                 add: { addTerminal(to: section.project) })
                    .id("section-\(section.project.id)")
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDragState.space)) } action: {
                        ui.sidebarDrag.sectionFrames[section.project.id] = $0
                    }
                    .modifier(SidebarSourceLook(look: ui.sidebarDrag.look(ofProject: section.project.id),
                                                animation: ui.sidebarDrag.collapseAnimation))
                    .modifier(SidebarDragSource(item: .project(section.project.id), actions: actions, ui: ui,
                                                enabled: !model.isHome(section.project.id)))
                    .transition(.opacity)
                // A hand off dropped here (Figma AG5): where its new session lands, until it starts or goes.
                if starter.handoffs?.entries.values.contains(where: { $0.project == section.project.id }) == true {
                    NewSessionSlot()
                        .padding(.vertical, 2)
                        .transition(rowTransition)
                }
                // The section names the project, so its rows keep their usual words.
                if !collapsed {
                    ForEach(model.shown(section.tabs)) { tab in
                        draggableRow(tab, project: section.project.id, enabled: model.renamingTabID != tab.id)
                        repoCard(after: tab)
                    }
                    putAwayFold(section.project.id, model.putAway(in: section.project.id))
                }
            }
            if sections.isEmpty { allEmpty }
        case .byState:
            let sections = model.allStateSections().compactMap { section in
                let tabs = model.shown(section.tabs)
                return tabs.isEmpty ? nil : (status: section.status, tabs: tabs)
            }
            let names = projectNames
            let all = model.putAwayEverywhere()
            // Snoozed tabs leave the fold for a section of their own, last (Figma SZ6).
            let away = all.filter { !model.isSnoozed($0.id) }
            let snoozed = all.filter { model.isSnoozed($0.id) }
            ForEach(sections, id: \.status) { section in
                stateHeader(section.status, count: section.tabs.count)
                ForEach(section.tabs) { tab in
                    row(tab, lead: StartedRows.from(tab, tabs: model.tabs) ?? names[tab.projectID])
                    repoCard(after: tab)
                }
            }
            putAwayFold(PutAwayFold.all, away, names: names)
            snoozedSection(snoozed, names: names)
            if sections.isEmpty && all.isEmpty { allEmpty }
        case .list:
            let tabs = model.shown(model.allList())
            let names = projectNames
            let all = model.putAwayEverywhere()
            let away = all.filter { !model.isSnoozed($0.id) }
            ForEach(tabs) { tab in
                draggableRow(tab, lead: StartedRows.from(tab, tabs: model.tabs) ?? names[tab.projectID],
                             enabled: model.renamingTabID != tab.id)
                repoCard(after: tab)
            }
            putAwayFold(PutAwayFold.all, away, names: names)
            // As by state: snoozed tabs fold on their own, under Put away.
            snoozedSection(all.filter { model.isSnoozed($0.id) }, names: names)
            if tabs.isEmpty && all.isEmpty { allEmpty }
        }
    }

    /// The project a row of All names, by project id: "Claude 3 · working · core-api". A Terminal with no project
    /// says "~". Built once for the list, not per row.
    private var projectNames: [String: String] {
        let home = model.homeProjectID
        return Dictionary(model.projects.map { ($0.id, $0.id == home ? "~" : $0.name) }, uniquingKeysWith: { a, _ in a })
    }

    private var allEmpty: some View {
        Text("No tabs open")
            .font(TypeScale.small)
            .foregroundStyle(Theme.chromeTertiary)
            .padding(.top, 14)
            .padding(.leading, 10)
            .transition(.opacity)
    }

    private func row(_ tab: TabItem, lead: String? = nil, shape: RowShape = RowShape(), dimmed: Bool = false) -> some View {
        TabRow(tab: tab, selected: !homeSelected && ui.yoursTab == nil && model.selectedTabID == tab.id, actions: actions, ui: ui,
               selection: selection, marks: marks, morph: !reduceMotion, lead: lead,
               menu: { [menus] frame in menus.popTabMenu(for: tab.id, under: frame) },
               line: shape.line, underLead: shape.underLead, leadsTree: shape.leadsTree, tabs: model.tabs, dimmed: dimmed)
            .background { pairBox(tab) }
            .matchedGeometryEffect(id: tab.id, in: rows)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                edges.rows[tab.id] = $0
                scheduleRefresh()
            }
            .onDisappear {
                edges.rows[tab.id] = nil
                scheduleRefresh()
            }
            .id(tab.id)
            .transition(StartedLog.shared.isFresh(tab.id, startedBy: tab.startedBy) ? startedTransition : rowTransition)
    }

    /// A tab an agent just started slides in under its lead (Figma AS13), from no height; Reduce Motion: a fade.
    private var startedTransition: AnyTransition {
        reduceMotion ? .opacity
            : .asymmetric(insertion: .modifier(active: SlideIn(shown: 0), identity: SlideIn(shown: 1)),
                          removal: rowTransition)
    }

    /// A project's name for "only what differs" (G7).
    private func projectName(_ tab: TabItem) -> String {
        model.projects.first { $0.id == tab.projectID }?.name ?? ""
    }

    /// The Groups view's trees, in this list: each lead with the rows drawn under it.
    private var treeLinks: [(lead: String, children: [String])] {
        guard !model.allShown, model.sidebarMode == .groups, let project = model.selectedProject else { return [] }
        return model.groups(in: project.id).filter { !model.isCollapsed($0.id) }.flatMap { group in
            StartedRows.trees(StartedRows.ordered(model.shown(model.tabs(inGroup: group.id))))
        }
    }

    /// Split tabs (T1.2, Figma C1): one box behind a pair's two rows, the left tab's on top. Each row draws its half;
    /// the top half reaches across the gap to the next row, so the two read as one. The Groups view only: By state
    /// sorts the two apart.
    @ViewBuilder
    private func pairBox(_ tab: TabItem) -> some View {
        if model.sidebarMode == .groups, !model.allShown, let pair = model.split(of: tab.id) {
            let top = pair.left == tab.id
            UnevenRoundedRectangle(topLeadingRadius: top ? 11 : 0, bottomLeadingRadius: top ? 0 : 11,
                                   bottomTrailingRadius: top ? 0 : 11, topTrailingRadius: top ? 11 : 0)
                .fill(Theme.splitPair)
                .padding(.bottom, top ? -Self.rowSpacing : 0)
                .transition(.opacity)
                .accessibilityHidden(true)
        }
    }

    /// The space between rows in the list.
    static let rowSpacing: CGFloat = 2

    /// Rows fold under their header and fade in and out with a small shift.
    private var rowTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4))
    }

    // MARK: Projects

    /// The divider and every project under it. During a tab drag both step aside (down and out), so the
    /// project's list gets the whole column; folded, only the divider goes.
    private var projectsArea: some View {
        let aside = ui.sidebarDrag.isActive
        let listAside = aside && !split.folded
        let height = projectsHeight
        return VStack(spacing: 0) {
            SplitDivider(moved: dividerMoved, released: dividerReleased, doubleClicked: toggleProjectsFold)
                .frame(height: aside ? 0 : SidebarSplit.dividerHeight, alignment: .top)
                .opacity(aside ? 0 : 1)
            ProjectsList(actions: actions, ui: ui, folded: split.folded, toggle: toggleProjectsFold) {
                projectsListHeight = $0
            }
                .frame(height: height, alignment: .top)
                .offset(y: listAside && !reduceMotion ? height : 0)
                .opacity(listAside ? 0 : 1)
                .frame(height: listAside ? 0 : height, alignment: .top)
        }
        .allowsHitTesting(!aside)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : Motion.standard, value: aside)
        // Projects can't have the keys while its rows are folded away or stepped aside for a drag.
        .onChange(of: split.folded || aside) { _, hidden in
            if hidden, ui.listKeys == .projects { ui.releaseListKeys() }
        }
    }

    private var projectsHeight: CGFloat {
        splitLive ?? SidebarSplit.projectsHeight(stored: split.storedHeight, folded: split.folded, room: room,
                                                 listHeight: projectRowsHeight)
    }

    /// The rows' measured height; before they have ever shown (Projects folded since launch), a row each.
    private var projectRowsHeight: CGFloat {
        projectsListHeight > 0 ? projectsListHeight
            : CGFloat(model.listedProjects.count + 1) * SidebarSplit.rowHeight
    }

    /// The divider follows the pointer, within the heights `SidebarSplit` allows. Dragged while folded, Projects
    /// opens.
    private func dividerMoved(_ translation: CGFloat) {
        if splitStart == nil {
            splitStart = projectsHeight
            if split.folded { split.setFolded(false) }
        }
        let wanted = (splitStart ?? 0) - translation
        splitWanted = wanted
        splitLive = SidebarSplit.projectsHeight(stored: wanted, folded: false, room: room,
                                                listHeight: projectRowsHeight)
    }

    /// Let go well under the smallest height, Projects folds (keeping the height it had); otherwise the height
    /// is kept for next time.
    private func dividerReleased() {
        guard splitStart != nil else { return }
        let full = SidebarSplit.headerHeight + projectRowsHeight
        let least = min(full, SidebarSplit.headerHeight + 2 * SidebarSplit.rowHeight)
        let height = splitLive ?? projectsHeight
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : Motion.standard) {
            if splitWanted < least - SidebarSplit.foldOvershoot {
                split.setFolded(true)
            } else {
                split.save(height: height)
            }
            splitLive = nil
        }
        splitStart = nil
    }

    /// The Projects header's click and the divider's double-click. Not while the divider is held.
    private func toggleProjectsFold() {
        guard splitStart == nil else { return }
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : Motion.standard) { split.setFolded(!split.folded) }
    }

    // MARK: Toast

    /// "Moved to Release 2.0  Undo ⌘Z" after a move made here: at the bottom of the project's list, above
    /// the divider. With the sidebar folded the canvas shows it instead.
    @ViewBuilder
    private var toast: some View {
        if let toast = model.toast, toast.place == .sidebar, !ui.sidebarHidden {
            LayoutNotice(toast: toast, ui: ui, actions: actions, wraps: true) {
                if toast.undoesMove { actions.perform(.moveUndo) }
            }
            .onHover { actions.holdToast(toast.id, $0) }
            .padding(.horizontal, 4)
            .padding(.bottom, 14)
            .id(toast.id)
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// The project list's frames in window space, by project, so a list fading out on a switch can't mix its
/// frames into the new one's. Not state: they change on every scroll frame, and only what they add up to is.
@MainActor
private final class ListEdges {
    var viewport: [String: CGRect] = [:]
    var content: [String: CGRect] = [:]
    var rows: [String: CGRect] = [:]
    var headers: [String: CGRect] = [:]
    /// A `refresh()` is already asked for on the next main-queue turn.
    var refreshPending = false

    /// A project switch: only the new project's rows and headers stay.
    func keep(tabs: Set<String>, groups: Set<String>) {
        rows = rows.filter { tabs.contains($0.key) }
        headers = headers.filter { groups.contains($0.key) }
    }

    func forget(list: String) {
        viewport[list] = nil
        content[list] = nil
    }
}

/// The group pinned at the list's top, and how far the next header has pushed it up.
private struct PinnedHeader: Equatable {
    let id: String
    let offset: CGFloat
}

// MARK: - Pieces

/// One nav row: icon, label, and what sits at its end (a key, a count, a port).
private struct NavRow<Trailing: View>: View {
    let icon: HugeIcon
    let title: String
    let selected: Bool
    /// The tab list has the keys and they are on this row.
    let hasKeys: Bool
    let selection: Namespace.ID
    let action: () -> Void
    @ViewBuilder let trailing: () -> Trailing

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Icon(icon, size: 17)
                    .frame(width: 16)
                    .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
                Text(title)
                    .font(TypeScale.rowTitle)
                    .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
                Spacer(minLength: 6)
                trailing()
            }
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .padding(.vertical, 7)
            .background {
                if selected {
                    SelectedBackground(cornerRadius: 9)
                        .matchedGeometryEffect(id: "selection", in: selection)
                } else if hovering {
                    RoundedRectangle(cornerRadius: 9).fill(Theme.overlay(0.04)).transition(.opacity)
                }
            }
            .overlay { KeysRing(shown: hasKeys, cornerRadius: 9) }
            .contentShape(.rect(cornerRadius: 9))
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
    }
}

/// A group's header: chevron, the group's dot, name, count, and one small dot per tab doing something. A
/// click folds it; while a tab is held over it closed, it lights up coral (U.5). Its name turns into a text
/// field while it is renamed (a new group, "Rename group"). On hover its "+ ⌄" comes in at the line's end; a
/// click there never folds the group.
private struct GroupHeader: View {
    let group: TabGroup
    let tabs: [TabItem]
    let collapsed: Bool
    let highlighted: Bool
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    let starter: TabStarter
    let toggle: () -> Void

    @State private var hovering = false
    @State private var menuOpen = false
    @State private var frameOwner = UUID()
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private var renaming: Bool { model.renamingGroupID == group.id }

    /// The "+ ⌄" shows on hover and while its menu is open (always with VoiceOver, which can't hover), never
    /// while renaming or dragging.
    private var quickAddShown: Bool {
        (hovering || menuOpen || voiceOver) && !renaming && !ui.sidebarDrag.isActive
    }

    var body: some View {
        let project = model.projects.first { $0.id == group.projectID }
        let shown = quickAddShown && project != nil
        GroupHeaderLabel(group: group, tabs: tabs, collapsed: collapsed) { name }
            // The dots step aside for the button rather than going under it.
            .padding(.trailing, shown ? GroupQuickAdd.width + 6 : 0)
            .padding(.top, 14)
            .padding(.bottom, 5)
            .padding(.leading, 10)
            .padding(.trailing, 10)
            .contentShape(.rect)
            .onTapGesture {
                guard !renaming else { return }
                toggle()
            }
            .accessibilityElement(children: renaming ? .contain : .ignore)
            .accessibilityLabel("\(group.name), \(tabs.count) tabs")
            .accessibilityHint(collapsed ? "Show its tabs" : "Hide its tabs")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { toggle() }
            // Outside the tap above, so its clicks never fold the group.
            .overlay(alignment: .bottomTrailing) {
                if let project {
                    GroupQuickAdd(group: group, project: project, model: model, ui: ui, starter: starter, shown: shown)
                        .padding(.trailing, 6)
                        .padding(.bottom, 1)
                }
            }
            .background {
                if highlighted {
                    // Around the header's line, not its top spacing.
                    CoralWash(cornerRadius: 9)
                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.coral, lineWidth: 1.5))
                        .padding(.top, 5)
                        .padding(.bottom, -4)
                        .transition(.opacity)
                }
            }
            .onHover { over in
                withAnimation(Motion.hover) { hovering = over }
                if over { starter.catalog.refresh() }
            }
            .animation(Motion.hover, value: shown)
            // Any menu that opens while the pointer is on this header is its own (the "⌄" or the "+" right-click):
            // the button stays until it closes.
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
                if hovering { withAnimation(Motion.hover) { menuOpen = true } }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
                if menuOpen { withAnimation(Motion.hover) { menuOpen = false } }
            }
            // Outlined while its right-click menu shows (T2.5), like a tab row.
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(Theme.hairline(0.3), lineWidth: 1)
                    .padding(.top, 5)
                    .padding(.bottom, -4)
                    .opacity(ui.menuTabID == group.id ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                ui.groupHeaderFrames.set(group.id, $0, owner: frameOwner)
            }
            .onDisappear { ui.groupHeaderFrames.clear(group.id, owner: frameOwner) }
    }

    @ViewBuilder
    private var name: some View {
        if renaming {
            RenameField(placeholder: "Group name", initial: group.name, font: .system(size: 12, weight: .medium),
                        ui: ui, isOpen: { model.renamingGroupID == group.id },
                        save: { actions.renameGroup(group.id, to: $0) }, cancel: { actions.cancelGroupRename() })
        } else {
            Text(group.name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.chromeTertiary)
                .lineLimit(1)
                .contentTransition(.opacity)
        }
    }
}

/// A group's "+ ⌄" (Quick add, C1 and C2): "+" opens a Terminal last in the group, in the project's folder;
/// "⌄" lists Terminal, each agent on this Mac with what it reuses, and New agent… (the composer, on this
/// group). Both halves share one rounded wash with a hairline between them. Hidden, they stay in the
/// accessibility tree as buttons.
private struct GroupQuickAdd: View {
    let group: TabGroup
    let project: Project
    let model: any WorkspaceReading
    let ui: WorkspaceUI
    let starter: TabStarter
    let shown: Bool

    @State private var hoveringPlus = false
    @State private var hoveringMenu = false

    static let width: CGFloat = 22 + 1 + 18

    var body: some View {
        HStack(spacing: 0) {
            Button(action: openNew) {
                Icon(.plus, size: 13, lineWidth: 1.75)
                    .frame(width: 22, height: 22)
                    .background(Theme.overlay(hoveringPlus ? 0.06 : 0))
                    .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .onHover { over in withAnimation(Motion.hover) { hoveringPlus = over } }
            .contextMenu { items }
            .tip(plusTitle)
            .accessibilityLabel(plusTitle)
            Rectangle()
                .fill(Theme.hairline(0.1))
                .frame(width: 1, height: 22)
            Menu { items } label: {
                Icon(.arrowDown, size: 11, lineWidth: 1.75)
                    .frame(width: 18, height: 22)
                    .background(Theme.overlay(hoveringMenu ? 0.06 : 0))
                    .contentShape(.rect)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .onHover { over in withAnimation(Motion.hover) { hoveringMenu = over } }
            .tip("New agent in \(group.name)")
            .accessibilityLabel("New agent in \(group.name), menu")
        }
        .foregroundStyle(Theme.chromeTertiary)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.overlay(0.08)))
        .clipShape(.rect(cornerRadius: 6))
        .opacity(shown ? 1 : 0)
        .scaleEffect(shown ? 1 : 0.92, anchor: .trailing)
        .allowsHitTesting(shown)
        .accessibilityElement(children: .contain)
        .accessibilityHidden(false)
    }

    /// The "⌄" menu, and the "+" right-click: Terminal, the agents, New agent…. No keys shown: ⌘T and ⌘N place
    /// their tabs elsewhere (after the open tab, or loose at the top), not in this group.
    private var items: some View {
        StartMenuItems(project: project, starter: starter, onTerminal: openTerminal, onAgent: start) {
            GroupStart.newAgent(in: group.id, model: model, ui: ui)
        }
    }

    private func openTerminal() { GroupStart.terminal(in: group, ui: ui, starter: starter) }

    /// "+": a Terminal, or the agent Settings' "+ and ⌘T open" asks for.
    private func openNew() {
        ui.hideCard()
        starter.openNewTab(at: starter.placement(forGroup: group))
    }

    /// What "+" says it opens.
    private var plusTitle: String {
        starter.newTabIsTerminal
            ? "New Terminal in \(group.name)" : "New tab in \(group.name)"
    }

    private func start(_ kind: AgentKind) {
        ui.hideCard()
        let placement = starter.placement(forGroup: group)
        Task { await starter.startAgent(kind, at: placement) }
    }
}

/// New agent's "⌄" (Figma C5): the group "⌄"'s list, for the open tab's place: its tabs land where ⌘T puts
/// one (right after the open tab, else loose at the top), so its lines name ⌘T and ⌘N. A project with no
/// groups has no group "+ ⌄", so this is its way to a plain Terminal by mouse.
private struct NewAgentMenu: View {
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    let starter: TabStarter

    @State private var hovering = false

    var body: some View {
        Menu {
            if let project = model.selectedProject {
                // Keys as text, never as the items' key equivalents: those would fire whenever the window passes
                // ⌘T or ⌘N on (a sheet up), and a remapped key would still show the default.
                StartMenuItems(project: project, starter: starter,
                               terminalLine: starter.newTabIsTerminal
                                   ? "Plain shell · \(ShortcutMap.shown(.newTab))" : "Plain shell",
                               newAgentLine: "Task, agent, model · \(ShortcutMap.shown(.newAgent))",
                               onTerminal: openTerminal, onAgent: start) {
                    ui.releaseListKeys()
                    ui.hideCard()
                    actions.perform(.agentNew)
                }
                Divider()
                RecentlyClosedItems(list: ui.recentlyClosed, project: project.id,
                                    keyed: ui.recentlyClosed.next(in: model)?.id) { id in
                    ui.releaseListKeys()
                    ui.hideCard()
                    actions.perform(.tabReopen(id))
                }
            }
        } label: {
            Icon(.arrowDown, size: 12, lineWidth: 1.75)
                .frame(width: 28, height: 32)
                .background(Theme.overlay(hovering ? 0.06 : 0))
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { over in
            withAnimation(Motion.hover) { hovering = over }
            // Read before the click opens it, so its rows and their "closed 2m ago" are current.
            if over { ui.recentlyClosed.refresh() }
        }
        .tip("More ways to start")
        .accessibilityLabel("More ways to start, menu")
    }

    private func openTerminal() {
        ui.hideCard()
        guard let placement = starter.placementForNewTab() else { return }
        starter.openTerminal(at: placement)
    }

    /// An agent starts by the open tab, in its project, in All too (there only ⌘T's Terminal has no project).
    private func start(_ kind: AgentKind) {
        ui.hideCard()
        guard let placement = starter.placementForNewTab(beside: true) ?? starter.placementForNewTab() else { return }
        Task { await starter.startAgent(kind, at: placement) }
    }
}

/// New agent ⌄ › Recently closed (T4.3, Figma `1428:12805`): this project's newest closed tabs, each with its agent's
/// icon, title and "Claude 1 · closed 2m ago"; the row ⇧⌘T would reopen (`keyed`) names it. Keys as text, as above.
/// Nothing closed: the row is dimmed and says so.
private struct RecentlyClosedItems: View {
    let list: RecentlyClosed
    let project: String
    /// What ⇧⌘T reopens now: in All it can be another project's tab, and then no row here names the key.
    let keyed: String?
    let reopen: (String) -> Void

    var body: some View {
        let items = list.items(in: project)
        let now = list.readAt
        if let first = items.first {
            Menu {
                ForEach(items) { item in
                    let line = RecentlyClosed.line(item, now: now) + (item.id == keyed ? " · \(RecentlyClosed.key)" : "")
                    Button { reopen(item.id) } label: {
                        Label {
                            Text(item.title)
                            Text(line)
                        } icon: {
                            if let icon = RecentlyClosed.icon(item.kind) { Image(nsImage: icon) }
                        }
                    }
                    .accessibilityLabel(RecentlyClosed.spoken(item, now: now))
                }
            } label: {
                Text("Recently closed")
                Text(first.id == keyed ? "\(first.title) · \(RecentlyClosed.key)" : first.title)
            }
        } else {
            Button {} label: {
                Text("Recently closed")
                Text("Nothing closed yet")
            }
            .disabled(true)
        }
    }
}

/// The start list both "⌄" menus show: Terminal, each agent on this Mac with what it reuses, then New agent….
/// The lines under Terminal and New agent… are optional (a group's menu shows none).
private struct StartMenuItems: View {
    let project: Project
    let starter: TabStarter
    var terminalLine: String?
    var newAgentLine: String?
    let onTerminal: () -> Void
    let onAgent: (AgentKind) -> Void
    let onNewAgent: () -> Void

    var body: some View {
        let catalog = starter.catalog
        item("Terminal", line: terminalLine, action: onTerminal)
        Divider()
        if !catalog.hasLoaded {
            Button("Looking for agents…") {}
                .disabled(true)
            Divider()
        } else if !catalog.installed.isEmpty {
            ForEach(catalog.installed, id: \.kind) { agent in
                item(agent.kind.displayName, line: starter.reuseLine(for: agent.kind, project: project)) {
                    onAgent(agent.kind)
                }
            }
            Divider()
        }
        item("New agent…", line: newAgentLine, action: onNewAgent)
    }

    @ViewBuilder
    private func item(_ title: String, line: String?, action: @escaping () -> Void) -> some View {
        if let line {
            Button(action: action) {
                Text(title)
                Text(line)
            }
            .accessibilityLabel("\(title), \(line)")
        } else {
            Button(title, action: action)
        }
    }
}

/// A group header's line, shared by the header and its floating copy while dragged: chevron (turned while
/// closed), the group's dot, the name, the count, and one small dot per tab doing something.
struct GroupHeaderLabel<Name: View>: View {
    /// The dot's color: the group's tint, or a project's color for a section of All.
    let dot: Color
    let tabs: [TabItem]
    let collapsed: Bool
    @ViewBuilder let name: () -> Name

    init(group: TabGroup, tabs: [TabItem], collapsed: Bool, @ViewBuilder name: @escaping () -> Name) {
        self.init(dot: group.tint.rgb.map { Color(rgb: $0) } ?? Theme.neutralDot, tabs: tabs, collapsed: collapsed,
                  name: name)
    }

    init(dot: Color, tabs: [TabItem], collapsed: Bool, @ViewBuilder name: @escaping () -> Name) {
        self.dot = dot
        self.tabs = tabs
        self.collapsed = collapsed
        self.name = name
    }

    var body: some View {
        HStack(spacing: 7) {
            Icon(.arrowDown, size: 13, lineWidth: 1.75)
                .frame(width: 11, height: 11)
                .foregroundStyle(Theme.chromeTertiary)
                .rotationEffect(.degrees(collapsed ? -90 : 0))
            Circle()
                .fill(dot)
                .frame(width: 7, height: 7)
            name()
            Text("\(tabs.count)")
                .font(TypeScale.small)
                .foregroundStyle(Theme.chromeTertiary.opacity(0.7))
                .contentTransition(.numericText())
            Spacer(minLength: 8)
            StatusDots(tabs: tabs)
        }
    }
}

/// What a folded or grouped set of tabs is doing: one small dot per tab doing something. Past `most` of them, one dot
/// and a count per state instead, what needs you first, so many agents never make the line wider than the sidebar.
struct StatusDots: View {
    let tabs: [TabItem]

    static let most = 6

    struct Tally: Equatable, Identifiable {
        let status: AgentStatus
        let count: Int
        var id: AgentStatus { status }
    }

    /// The counts to show, or nil while there is room for a dot per tab.
    static func tallies(_ statuses: [AgentStatus]) -> [Tally]? {
        let busy = statuses.filter { $0 != .idle }
        guard busy.count > most else { return nil }
        return AgentStatus.allCases.sorted { $0.rank < $1.rank }.compactMap { status in
            let count = busy.count { $0 == status }
            return count > 0 ? Tally(status: status, count: count) : nil
        }
    }

    var body: some View {
        if let tallies = Self.tallies(tabs.map(\.status)) {
            // Short of room, the last states go first: what needs you stays.
            ViewThatFits(in: .horizontal) {
                ForEach((1...tallies.count).reversed(), id: \.self) { shown in
                    counts(Array(tallies.prefix(shown)))
                }
            }
            // The name gives way before the counts do.
            .layoutPriority(1)
            .transition(.opacity)
        } else {
            HStack(spacing: 5) {
                ForEach(tabs.filter { $0.status != .idle }) { tab in
                    dot(tab.status)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .transition(.opacity)
        }
    }

    private func counts(_ tallies: [Tally]) -> some View {
        HStack(spacing: 7) {
            ForEach(tallies) { tally in
                HStack(spacing: 3) {
                    dot(tally.status)
                    Text("\(tally.count)")
                        .font(TypeScale.small.monospacedDigit())
                        .foregroundStyle(Theme.chromeTertiary)
                        .contentTransition(.numericText())
                }
                .transition(.scale.combined(with: .opacity))
            }
        }
        .fixedSize()
    }

    private func dot(_ status: AgentStatus) -> some View {
        Circle()
            .fill(Theme.statusColor(status))
            .frame(width: 5, height: 5)
    }
}

/// A project's section of All by project (Figma "All · 1"): chevron, the project's color, its name, the count and one
/// small dot per tab doing something, like a group's header. A click folds it; a click on the name opens the project.
/// Home, the Terminals with no project, has nothing to open. On hover a "+" comes in at the line's end: a Terminal
/// last in the project; a click there never folds the section.
private struct AllSectionHeader: View {
    let section: AllSection
    let collapsed: Bool
    let home: Bool
    let dragging: Bool
    let toggle: () -> Void
    let open: () -> Void
    let add: () -> Void

    @State private var overName = false
    @State private var hovering = false
    @State private var hoveringPlus = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    /// Shows on hover (always with VoiceOver, which can't hover), never while dragging.
    private var addShown: Bool { (hovering || voiceOver) && !dragging }

    private var addTitle: String { "New Terminal in \(title)" }

    private var title: String { home ? Project.homeName : section.project.name }

    private var count: String { section.tabs.count == 1 ? "1 tab" : "\(section.tabs.count) tabs" }

    private var name: some View {
        Text(title)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(overName && !home ? AnyShapeStyle(Theme.textPrimary) : AnyShapeStyle(Theme.chromeTertiary))
            .lineLimit(1)
            .contentShape(.rect)
            .onHover { over in withAnimation(Motion.hover) { overName = over } }
            .onTapGesture { if home { toggle() } else { open() } }
            .tip(home ? "Terminals with no project" : "Open \(title)")
    }

    var body: some View {
        let dot: Color = home ? Theme.neutralDot : Color(rgb: section.project.color)
        GroupHeaderLabel(dot: dot, tabs: section.tabs, collapsed: collapsed) { name }
        // The dots step aside for the button rather than going under it.
        .padding(.trailing, addShown ? 22 + 6 : 0)
        .padding(.top, 14)
        .padding(.bottom, 5)
        .padding(.leading, 10)
        .padding(.trailing, 10)
        .contentShape(.rect)
        .onTapGesture(perform: toggle)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(count)")
        .accessibilityHint(collapsed ? "Show its tabs" : "Hide its tabs")
        .accessibilityAddTraits([.isButton, .isHeader])
        .accessibilityAction { toggle() }
        .accessibilityActions {
            if !home { Button("Open \(title)", action: open) }
            Button(addTitle, action: add)
        }
        // Outside the tap above, so its clicks never fold the section.
        .overlay(alignment: .bottomTrailing) { plus }
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .animation(Motion.hover, value: addShown)
    }

    private var plus: some View {
        Button(action: add) {
            Icon(.plus, size: 13, lineWidth: 1.75)
                .frame(width: 22, height: 22)
                .background(Theme.overlay(hoveringPlus ? 0.06 : 0))
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .foregroundStyle(Theme.chromeTertiary)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.overlay(0.08)))
        .clipShape(.rect(cornerRadius: 6))
        .onHover { over in withAnimation(Motion.hover) { hoveringPlus = over } }
        .tip(addTitle)
        .opacity(addShown ? 1 : 0)
        .scaleEffect(addShown ? 1 : 0.92, anchor: .trailing)
        .allowsHitTesting(addShown)
        .accessibilityHidden(true)
        .padding(.trailing, 6)
        .padding(.bottom, 1)
    }
}

/// All's header (Figma "All · 1"): its tile, "All", and how many tabs and projects it lists, with the menu that picks
/// how (`TabMenus.allMenu`).
struct AllHeader: View {
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let menus: TabMenus

    @State private var hovering = false
    @State private var frame: CGRect = .zero

    /// "6 tabs · 3 projects": the projects with a tab open; Home is no project.
    private var line: String {
        let tabs = model.tabs.count
        let projects = model.allSections().count { !model.isHome($0.project.id) }
        return [tabs == 1 ? "1 tab" : "\(tabs) tabs", projects == 1 ? "1 project" : "\(projects) projects"]
            .joined(separator: " · ")
    }

    var body: some View {
        Button { menus.popAllMenu(under: frame) } label: {
            HStack(spacing: 10) {
                AllTile(size: 28, radius: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text("All")
                        .font(TypeScale.name)
                        .tracking(-0.2)
                        .foregroundStyle(Theme.textPrimary)
                    Text(line)
                        .font(TypeScale.small)
                        .foregroundStyle(Theme.chromeTertiary)
                        .contentTransition(.numericText())
                }
                Spacer(minLength: 6)
                Icon(.unfoldMore, size: 14)
                    .foregroundStyle(Theme.chromeTertiary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(hovering ? Theme.overlay(0.05) : .clear, in: .rect(cornerRadius: 10))
            .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .tip("How All lists its tabs")
        .accessibilityLabel("All, \(line)")
        .accessibilityHint("How All lists its tabs")
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
    }
}

/// All's tile: three short lines on a neutral square, where a project shows its letters.
struct AllTile: View {
    var size: CGFloat = 28
    var radius: CGFloat = 8

    var body: some View {
        RoundedRectangle(cornerRadius: radius)
            .fill(Color(rgb: Palette.home))
            .frame(width: size, height: size)
            .overlay {
                VStack(spacing: size * 0.11) {
                    ForEach(0..<3, id: \.self) { _ in
                        Capsule().fill(Theme.onTile).frame(width: size * 0.46, height: max(1.5, size * 0.07))
                    }
                }
            }
            .accessibilityHidden(true)
    }
}

/// The current project, with a menu of its actions and how the list is grouped. Switching projects is the
/// Projects list's (and ⌃1 to ⌃9).
struct ProjectHeader: View {
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let menus: TabMenus

    let ui: WorkspaceUI

    @State private var hovering = false
    @State private var frame: CGRect = .zero

    var body: some View {
        if let project = model.selectedProject {
            let renaming = model.renamingProjectID == project.id && !model.renamingProjectInList
            Group {
                if renaming {
                    label(project) { nameField(project) }
                } else {
                    // A native menu, so it can hold the color row (R.8) that the tab menu has.
                    Button { menus.popProjectMenu(for: project.id, under: frame) } label: {
                        label(project) {
                            Text(project.name)
                                .font(TypeScale.name)
                                .tracking(-0.2)
                                .foregroundStyle(Theme.textPrimary)
                                .contentTransition(.opacity)
                        }
                    }
                    .buttonStyle(.plain)
                    .tip("Project actions")
                    .accessibilityLabel("\(project.name), \(project.path)")
                    .accessibilityHint("Project actions")
                }
            }
            .onHover { over in withAnimation(Motion.hover) { hovering = over } }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
        }
    }

    private func label(_ project: Project, @ViewBuilder name: () -> some View) -> some View {
        HStack(spacing: 10) {
            ProjectTile(project: project, size: 28, radius: 8)
                .animation(Motion.status, value: project.color)
            VStack(alignment: .leading, spacing: 1) {
                name()
                Text(project.path)
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.chromeTertiary)
            }
            // A long name wraps rather than losing its end.
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Icon(.unfoldMore, size: 14)
                .foregroundStyle(Theme.chromeTertiary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(hovering ? Theme.overlay(0.05) : .clear, in: .rect(cornerRadius: 10))
        .contentShape(.rect(cornerRadius: 10))
    }

    /// Rename… (R.8, Figma "Projects · A2"): the name turns into a field with the text selected. Return or a click
    /// away saves, Esc puts the old name back.
    private func nameField(_ project: Project) -> some View {
        RenameField(placeholder: "Project name", initial: project.name, font: TypeScale.name, tracking: -0.2, ui: ui,
                    isOpen: { model.renamingProjectID == project.id }, changed: { actions.setProjectDraft($0) },
                    save: { actions.renameProject(project.id, to: $0) }, cancel: { actions.cancelProjectRename() })
    }
}

/// A name edited in place (a group's, a project's): the old name selected, Return or a click away saves (as Finder
/// does), Esc keeps the old one; either way the terminal takes the keys back. While it shows, no list holds ↵ or the
/// arrows.
struct RenameField: View {
    let placeholder: String
    let initial: String
    let font: Font
    var tracking: CGFloat = 0
    let ui: WorkspaceUI
    /// Still being renamed: a click away after Return or Esc saves nothing.
    let isOpen: () -> Bool
    var changed: (String) -> Void = { _ in }
    let save: (String) -> Void
    let cancel: () -> Void

    @State private var draft = ""
    @FocusState private var editing: Bool

    var body: some View {
        TextField(placeholder, text: $draft)
            .textFieldStyle(.plain)
            .font(font)
            .tracking(tracking)
            .foregroundStyle(Theme.textPrimary)
            .focused($editing)
            .onAppear {
                draft = initial
                ui.hideCard()
                ui.releaseListKeys()
                DispatchQueue.main.async { editing = true }
            }
            .onChange(of: draft) { _, text in changed(text) }
            .onSubmit {
                save(draft)
                ui.focusTerminal()
            }
            .onExitCommand {
                cancel()
                ui.focusTerminal()
            }
            .onChange(of: editing) { _, now in
                if !now && isOpen() { save(draft) }
            }
    }
}

/// Starting something in a group: its "+ ⌄" and its header's menu.
@MainActor
enum GroupStart {
    static func terminal(in group: TabGroup, ui: WorkspaceUI, starter: TabStarter) {
        ui.hideCard()
        starter.openTerminal(at: starter.placement(forGroup: group))
    }

    static func newAgent(in group: String, model: any WorkspaceReading, ui: WorkspaceUI) {
        ui.releaseListKeys()
        ui.hideCard()
        ui.showComposer(model: model, group: group)
    }
}

/// Every project at the bottom of the sidebar, pinned first, the current one marked: one row each, with
/// what needs you or is running there. Its header folds it; it scrolls on its own when taller than its area.
private struct ProjectsList: View {
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    let folded: Bool
    let toggle: () -> Void
    /// The rows' own height, for the split.
    let measured: (CGFloat) -> Void

    @Namespace private var current
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func projectRow(_ project: Project, index: Int) -> some View {
        let id = project.id
        return ProjectRow(project: project, index: index, actions: actions, ui: ui,
                          current: !model.allShown && id == model.selectedProjectID,
                          needs: model.needsCount(id), activity: model.activity(id),
                          background: model.onlyInBackground(id),
                          finished: model.finishedUnseen(id),
                          hasKeys: ui.listKeys == .projects && ui.projectsHighlight == id,
                          selection: current, morph: !reduceMotion) {
            actions.perform(.projectSwitch(id))
            ui.takeListKeys(.projects, highlight: id)
        }
        .id(id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if !folded {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            // All first: every project's tabs in one list (⌃0).
                            AllRow(current: model.allShown,
                                   hasKeys: ui.listKeys == .projects && ui.projectsHighlight == WorkspaceUI.allRowID,
                                   selection: current, morph: !reduceMotion) {
                                actions.perform(.projectAll)
                                ui.takeListKeys(.projects, highlight: WorkspaceUI.allRowID)
                            }
                            .id(WorkspaceUI.allRowID)
                            // No project yet: where the projects will be, the way to add one.
                            if model.listedProjects.isEmpty {
                                AddProjectRow { actions.perform(.projectAdd) }
                                    .transition(.opacity)
                            }
                            // The current project first, then by last use; each keeps its own ⌃ key.
                            ForEach(model.projectsByRecent, id: \.project.id) { item in
                                projectRow(item.project, index: item.index)
                            }
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measured($0) }
                    }
                    .scrollIndicators(hovering ? .automatic : .never)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { ui.projectsViewport = $0 }
                    .onDisappear { ui.projectsViewport = .zero }
                    // ⌃n to a project out of sight brings its row in.
                    .onChange(of: model.selectedProjectID) { _, id in
                        guard !model.allShown else { return }
                        withAnimation(Motion.standard) { proxy.scrollTo(id) }
                    }
                    .onChange(of: model.allShown) { _, all in
                        withAnimation(Motion.standard) { proxy.scrollTo(all ? WorkspaceUI.allRowID : model.selectedProjectID) }
                    }
                    // ↑ ↓ move the keyboard highlight: its row comes into sight with the least scroll.
                    .onChange(of: ui.projectsHighlight) { _, id in
                        guard ui.listKeys == .projects, let id else { return }
                        if reduceMotion {
                            proxy.scrollTo(id)
                        } else {
                            withAnimation(Motion.standard) { proxy.scrollTo(id) }
                        }
                    }
                }
                .transition(.opacity)
            }
        }
        .onHover { hovering = $0 }
    }

    private var header: some View {
        let othersNeed = model.listedProjects.filter { $0.id != model.selectedProjectID }
            .reduce(0) { $0 + model.needsCount($1.id) }
        return HStack(spacing: 7) {
            Icon(.arrowDown, size: 13, lineWidth: 1.75)
                .frame(width: 11, height: 11)
                .foregroundStyle(Theme.chromeTertiary)
                .rotationEffect(.degrees(folded ? -90 : 0))
            HStack(spacing: 0) {
                Text("Projects")
                if folded {
                    Text(" · \(model.listedProjects.count)")
                        .contentTransition(.numericText())
                        .transition(.opacity)
                }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.chromeTertiary)
            Spacer(minLength: 6)
            if folded && othersNeed > 0 {
                NeedsPill(count: othersNeed)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .animation(Motion.status, value: othersNeed > 0)
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .frame(height: SidebarSplit.headerHeight)
        .contentShape(.rect)
        .onTapGesture(perform: toggle)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(folded ? "Projects, \(model.listedProjects.count)" : "Projects")
        .accessibilityHint(folded ? "Show the projects" : "Hide the projects")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { toggle() }
    }
}

private struct ProjectRow: View {
    let project: Project
    let index: Int
    let actions: CoralActions
    let ui: WorkspaceUI
    let current: Bool
    let needs: Int
    let activity: AgentStatus?
    /// Only work left running after its agents' turns.
    var background = false
    /// Every agent here finished since the project was last open: a green dot until it opens.
    let finished: Bool
    /// Projects has the keys and its highlight is on this row: a ring over its normal look.
    let hasKeys: Bool
    /// The current row's highlight slides from row to row.
    let selection: Namespace.ID
    let morph: Bool
    let open: () -> Void

    @State private var hovering = false
    @State private var frameOwner = UUID()

    /// Renamed in its row (R.8, Figma "A+C 2") when asked for here, or for a project the header doesn't show; the
    /// header's own Rename… renames there.
    private var renaming: Bool {
        let model = actions.workspace
        return model.renamingProjectID == project.id
            && (model.renamingProjectInList || !current || !ui.layout.sidebar.contains(.projectHeader))
    }

    var body: some View {
        Group {
            if renaming {
                row { nameField }
            } else {
                Button(action: open) { row { name } }
                    .buttonStyle(PressStyle())
                    .tip("Switch to \(project.name)", keys: index < 9 ? "⌃\(index + 1)" : nil)
            }
        }
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
            ui.projectRowFrames.set(project.id, $0, owner: frameOwner)
        }
        .onDisappear { ui.projectRowFrames.clear(project.id, owner: frameOwner) }
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityValue(needs > 0 ? "\(needs) need you" : activity == .working ? "Working" : finished ? "Done" : "")
    }

    private var name: some View {
        Text(project.name)
            .font(TypeScale.body)
            .foregroundStyle(current ? Theme.textPrimary : Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .contentTransition(.opacity)
    }

    private var nameField: some View {
        RenameField(placeholder: "Project name", initial: project.name, font: TypeScale.body, ui: ui,
                    isOpen: { actions.workspace.renamingProjectID == project.id },
                    changed: { actions.setProjectDraft($0) },
                    save: { actions.renameProject(project.id, to: $0) }, cancel: { actions.cancelProjectRename() })
    }

    private func row(@ViewBuilder _ title: () -> some View) -> some View {
        HStack(spacing: 10) {
            ProjectTile(project: project, size: 18, radius: 5, letters: 1)
                .animation(Motion.status, value: project.color)
            HStack(spacing: 5) {
                title()
                if project.pinned {
                    Icon(.pin, size: 11)
                        .foregroundStyle(Theme.chromeTertiary)
                }
            }
            Spacer(minLength: 6)
            ZStack {
                if needs > 0 {
                    NeedsPill(count: needs).transition(.scale(scale: 0.6).combined(with: .opacity))
                } else if activity == .working || finished {
                    ProjectActivityMark(working: activity == .working, background: background)
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                }
            }
            .animation(Motion.status, value: needs)
            .animation(Motion.status, value: activity)
            .animation(Motion.status, value: finished)
            if index < 9 { Keycap("⌃\(index + 1)") }
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .padding(.vertical, 5)
        .background {
            if current {
                SelectedBackground(cornerRadius: 8)
                    .matched("current", in: selection, enabled: morph)
                    .transition(.opacity)
            } else if hovering || renaming {
                RoundedRectangle(cornerRadius: 8).fill(Theme.overlay(0.04)).transition(.opacity)
            }
        }
        // Idle projects dim; the current one never does, nor one being renamed.
        .opacity(!current && !renaming && activity == nil ? 0.5 : 1)
        .animation(Motion.status, value: !current && activity == nil)
        // Over the dimming, so the ring reads on an idle row too; a thinner line while its menu shows.
        .overlay { KeysRing(shown: hasKeys, cornerRadius: 8) }
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Theme.hairline(0.3), lineWidth: 1)
                .opacity(ui.menuTabID == project.id ? 1 : 0)
        }
        .contentShape(.rect(cornerRadius: 8))
    }
}

/// All's row, first in Projects (Figma "All · 1"): its tile, "All" and ⌃0. Current while All shows.
private struct AllRow: View {
    let current: Bool
    let hasKeys: Bool
    let selection: Namespace.ID
    let morph: Bool
    let open: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                AllTile(size: 18, radius: 5)
                Text("All")
                    .font(TypeScale.body)
                    .foregroundStyle(current ? Theme.textPrimary : Theme.textSecondary)
                Spacer(minLength: 6)
                Keycap("⌃0")
            }
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .padding(.vertical, 5)
            .background {
                if current {
                    SelectedBackground(cornerRadius: 8)
                        .matched("current", in: selection, enabled: morph)
                        .transition(.opacity)
                } else if hovering {
                    RoundedRectangle(cornerRadius: 8).fill(Theme.overlay(0.04)).transition(.opacity)
                }
            }
            .overlay { KeysRing(shown: hasKeys, cornerRadius: 8) }
            .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(PressStyle())
        .tip("Every project's tabs", keys: "⌃0")
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityLabel("All, every project's tabs")
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}

/// The line between the project's list and Projects: drag it to share the column, double-click it to fold
/// Projects. The pointer turns into the up-down resize cursor over it.
private struct SplitDivider: View {
    let moved: (CGFloat) -> Void
    let released: () -> Void
    let doubleClicked: () -> Void

    @State private var hovering = false
    @State private var held = false
    @State private var cursorPushed = false

    var body: some View {
        Rectangle()
            .fill(Theme.hairline(hovering || held ? 0.16 : 0.08))
            .frame(height: 1)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity)
            .frame(height: SidebarSplit.dividerHeight)
            .contentShape(.rect)
            .animation(Motion.hover, value: hovering || held)
            .onHover { over in
                hovering = over
                if over { pushCursor() } else if !held { popCursor() }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        held = true
                        moved(value.translation.height)
                    }
                    .onEnded { _ in
                        held = false
                        released()
                        if !hovering { popCursor() }
                    })
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                guard !held else { return }
                doubleClicked()
            })
            .onDisappear {
                held = false
                popCursor()
            }
            .accessibilityElement()
            .accessibilityLabel("Projects divider")
            .accessibilityHint("Folds or opens Projects")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { doubleClicked() }
    }

    private func pushCursor() {
        guard !cursorPushed else { return }
        NSCursor.resizeUpDown.push()
        cursorPushed = true
    }

    private func popCursor() {
        guard cursorPushed else { return }
        NSCursor.pop()
        cursorPushed = false
    }
}

/// The copy of a group's header pinned at the top of the list while its rows still show, on the chrome
/// with a hairline under it. A click scrolls back to the header itself.
private struct PinnedGroupHeader: View {
    let group: TabGroup
    let tabs: [TabItem]
    let glass: Bool

    var body: some View {
        GroupHeaderLabel(group: group, tabs: tabs, collapsed: false) {
            Text(group.name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.chromeTertiary)
                .lineLimit(1)
        }
        .padding(.vertical, 7)
        .padding(.leading, 10)
        .padding(.trailing, 10)
        .frame(height: Sidebar.stickyHeight)
        .frame(maxWidth: .infinity)
        .background {
            if glass {
                Rectangle().fill(.ultraThinMaterial)
                Rectangle().fill(Theme.chromeGlassTint)
            } else {
                Rectangle().fill(Theme.chrome)
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.hairline(0.06)).frame(height: 1)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(group.name), \(tabs.count) tabs")
        .accessibilityHint("Scroll to the group")
        .accessibilityAddTraits(.isButton)
    }
}

/// "2 need you" with an arrow, at the list's edge while rows that need you are out of sight past it. A click
/// scrolls to the nearest.
private struct NeedsChip: View {
    let count: Int
    let up: Bool
    let glass: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(count == 1 ? "1 needs you" : "\(count) need you")
                    .font(TypeScale.small.weight(.bold))
                    .contentTransition(.numericText())
                    .animation(Motion.status, value: count)
                Icon(.arrowDown, size: 11, lineWidth: 1.75)
                    .rotationEffect(.degrees(up ? 180 : 0))
            }
            .foregroundStyle(Theme.needsText)
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background {
                // The chrome under the amber, so the rows behind don't show through.
                if glass {
                    Capsule().fill(.ultraThinMaterial)
                    Capsule().fill(Theme.chromeGlassTint)
                } else {
                    Capsule().fill(Theme.chrome)
                }
                Capsule().fill(Theme.needsPill)
            }
            .contentShape(.capsule)
        }
        .buttonStyle(PressStyle())
        .fixedSize()
        .tip(up ? "Scroll up to it" : "Scroll down to it")
    }
}

/// A square symbol button on the chrome: the search square, the rail's home square.
struct SquareButton: View {
    let icon: HugeIcon
    var size: CGFloat = 36
    var radius: CGFloat = 10
    var selected = false
    /// No fill or border at rest, only a soft fill on hover (the rail, A3).
    var plain = false
    let help: String
    var keys: String? = nil
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Icon(icon, size: plain ? 18 : 17)
                .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
                .frame(width: size, height: size)
                .background {
                    if selected {
                        SelectedBackground(cornerRadius: radius)
                    } else if plain {
                        RoundedRectangle(cornerRadius: radius).fill(Theme.overlay(hovering ? 0.06 : 0))
                    } else {
                        RoundedRectangle(cornerRadius: radius).fill(Theme.overlay(hovering ? 0.08 : 0.05))
                        RoundedRectangle(cornerRadius: radius).strokeBorder(Theme.hairline(0.08), lineWidth: 1)
                    }
                }
                .contentShape(.rect(cornerRadius: radius))
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip(help, keys: keys)
    }
}

/// Projects' only row while there is none (Figma "First launch · empty state"): a dashed tile, "Add project…" and
/// its key, opening the folder panel.
private struct AddProjectRow: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 4.5)
                    .strokeBorder(Theme.chromeTertiary, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                    .overlay { Icon(.plus, size: 11, lineWidth: 1.5).foregroundStyle(Theme.chromeTertiary) }
                    .frame(width: 18, height: 18)
                Text("Add project\u{2026}")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                Spacer(minLength: 6)
                Keycap("⇧⌘O")
            }
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .frame(height: 28)
            .background(Theme.overlay(hovering ? 0.05 : 0), in: .rect(cornerRadius: 8))
            .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityLabel("Add project")
    }
}

/// Screen 6 (Figma "New from + · A"): "These 3 share wt/search-p95. Group them?", the name to give the group (the
/// branch's last part, editable), Group (↵ in the name) and Not now. Group makes the group as one ⌘Z step; Not now
/// puts it off until another tab joins the branch. It never moves a tab on its own.
private struct GroupSuggestionCard: View {
    let suggestion: GroupSuggestion
    let actions: CoralActions
    let ui: WorkspaceUI

    @State private var name = ""
    @FocusState private var editing: Bool

    private var question: String {
        "These \(suggestion.tabIDs.count) share \(suggestion.branch). Group them?"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(question)
                .font(TypeScale.small)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 7) {
                Circle().fill(Theme.chromeTertiary).frame(width: 7, height: 7)
                TextField("Group name", text: $name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textPrimary)
                    .focused($editing)
                    .onSubmit(group)
                    // While the name is typed, ↵ and the arrows are the field's, not a list's.
                    .onChange(of: editing) { _, now in if now { ui.releaseListKeys() } }
                    .onExitCommand { ui.focusTerminal() }
                    .accessibilityLabel("Group name")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Theme.overlay(0.06), in: .rect(cornerRadius: 6))
            HStack(spacing: 6) {
                CTButton("Group", style: .primary, action: group)
                CTButton("Not now") { actions.dismissSuggestion(suggestion) }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.overlay(0.04), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline(0.08), lineWidth: 1))
        .padding(.horizontal, 4)
        .onAppear { name = suggestion.name }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Group suggestion. \(question)")
    }

    private func group() {
        guard let first = suggestion.tabIDs.first else { return }
        // A cleared name gets the branch's, as ⌘K's does.
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if actions.perform(.groupBranch(tab: first, name: typed.isEmpty ? nil : typed, announce: .sidebar)) {
            ui.focusTerminal()
        }
    }
}

/// T2.11 (Figma K2, Home A3): "You cloned web-app. Open it as a project?", where it is, then Open project and Not
/// now. Open project adds it and opens it with a Terminal inside; the Terminal it was found in stays where it is. Under a
/// Home agent that writes in a repo ("This agent works in ramcap."), Open project moves the agent into it. Not now puts
/// that repo off for good. Coral never moves a tab on its own.
private struct RepoOfferCard: View {
    let offer: RepoOffer
    let actions: CoralActions
    let ui: WorkspaceUI

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(offer.question)
                .font(TypeScale.small)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 7) {
                Circle().fill(Theme.chromeTertiary).frame(width: 7, height: 7)
                Text(Project.shownPath(offer.folder))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.overlay(0.06), in: .rect(cornerRadius: 6))
            .accessibilityElement(children: .combine)
            HStack(spacing: 6) {
                CTButton("Open project", style: .primary, action: open)
                CTButton("Not now", action: notNow)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.overlay(0.04), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline(0.08), lineWidth: 1))
        .padding(.horizontal, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(offer.question)
    }

    private func open() {
        let folder = Worktrees.canonical(offer.folder)
        // The folder may have gone since the card came up: then the card goes too.
        guard actions.perform(.projectAddFolder(folder)),
              let id = actions.workspace.projects.first(where: { $0.folder == folder })?.id else {
            actions.setRepoOffer(nil)
            return
        }
        actions.setRepoOffer(nil)
        guard offer.agent else {
            actions.perform(.tabNewIn(project: id, terminal: true))
            return
        }
        // An agent moves in with it, as "Move to" does: it goes on in its own session, under the new project's rules.
        // One that can't any more (moved, or in a worktree by now) leaves the project opened as a Terminal's is.
        guard actions.moveTab(offer.tabID, toProject: id, group: nil, at: 0, announce: .sidebar) else {
            actions.perform(.tabNewIn(project: id, terminal: true))
            return
        }
        ui.sidebarDrag.glow(offer.tabID)
    }

    private func notNow() {
        TerminalSettings.shared.putOffRepoOffer(offer.folder)
        actions.setRepoOffer(nil)
        ui.focusTerminal()
    }
}

/// A project's progress at the end of its row: a ring spins while an agent works there; with only work left
/// running after a turn a dot circles a faint ring, as on the tab (BG-A); when the work is done the ring closes, turns
/// green and fills into a dot. Spin timing matches the agent status ring (one turn per 1.1 s).
private struct ProjectActivityMark: View {
    let working: Bool
    var background = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Keeps the clock running while the arc closes, so the spin never freezes mid-turn.
    @State private var settling = false
    /// It has spun for a moment: Core Animation turns it from here (`LiveMotion`).
    @State private var steady = false

    private static let spinPeriod: TimeInterval = 1.1
    private static let orbitPeriod: TimeInterval = 2.4
    private static let dot: CGFloat = 3
    private static let sweep: CGFloat = 0.75
    private static let diameter: CGFloat = 9
    private static let line: CGFloat = 1.6
    /// The finished dot is 6 pt, like the old one.
    private static let doneScale: CGFloat = 6 / 9

    var body: some View {
        let handed = steady && working && !reduceMotion
        let running = !reduceMotion && !handed && (working || settling)
        let color = working ? Theme.working : Theme.done
        let orbits = working && background
        TimelineView(.animation(paused: !running)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let spin = running ? t.truncatingRemainder(dividingBy: Self.spinPeriod) / Self.spinPeriod * 360 : 0
            ZStack {
                Circle()
                    .inset(by: Self.line / 2)
                    .trim(from: 0, to: working && !background ? Self.sweep : 1)
                    .stroke(color, style: StrokeStyle(lineWidth: Self.line, lineCap: .round))
                    // The clock drives the angle frame by frame; never tween it with a state change.
                    .animation(nil) { $0.rotationEffect(.degrees(-90 + spin)) }
                    .opacity(orbits ? 0.35 : 1)
                Circle()
                    .fill(color)
                    .frame(width: Self.dot, height: Self.dot)
                    .offset(y: -(Self.diameter - Self.line) / 2)
                    .animation(nil) { $0.rotationEffect(.degrees(spin)) }
                    .opacity(orbits ? 1 : 0)
                Circle()
                    .fill(Theme.done)
                    .scaleEffect(working ? 0.2 : 1)
                    .opacity(working ? 0 : 1)
            }
        }
        .opacity(handed ? 0 : 1)
        .overlay {
            if handed {
                let radius = (Self.diameter - Self.line) / 2
                LiveMotion(shape: background
                    ? .orbit(radius: radius, line: Self.line, dot: Self.dot, ringOpacity: 0.35, period: Self.orbitPeriod)
                    : .arc(radius: radius, line: Self.line, sweep: Self.sweep, period: Self.spinPeriod), color: color)
            }
        }
        .transaction(value: handed) { $0.animation = nil }
        .frame(width: Self.diameter, height: Self.diameter)
        .scaleEffect(working ? 1 : Self.doneScale)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : Motion.status, value: working)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : Motion.status, value: background)
        .task(id: working) {
            steady = false
            settling = !working
            try? await Task.sleep(for: .seconds(0.6))
            guard !Task.isCancelled else { return }
            settling = false
            steady = working
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// How a sidebar row draws for Agents start agents: its second line and its place in a tree.
struct RowShape {
    var line: StartedRows.Line = .plain
    var underLead = false
    var leadsTree = false
}

/// A row an agent just started grows in from no height, clipped, as it fades in.
private struct SlideIn: ViewModifier {
    let shown: CGFloat

    func body(content: Content) -> some View {
        content
            .scaleEffect(x: 1, y: max(shown, 0.01), anchor: .top)
            .opacity(Double(shown))
    }
}

/// The trees of a group (Figma AS1): one continuous 1 pt line from just under each lead's mark (a 3 pt gap) down to
/// the middle of its last child's mark, and a 7 pt branch to each child's mark. Half the secondary text's color;
/// 80% with Increase Contrast.
struct StartedTreeLines: View {
    let trees: [(lead: String, children: [String])]
    let marks: [String: CGRect]
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Path { path in
            for tree in trees {
                guard let lead = marks[tree.lead] else { continue }
                let children = tree.children.compactMap { marks[$0] }
                guard let last = children.last else { continue }
                let x = lead.midX
                path.move(to: CGPoint(x: x, y: lead.maxY + 3))
                path.addLine(to: CGPoint(x: x, y: last.midY))
                for child in children {
                    path.move(to: CGPoint(x: x, y: child.midY))
                    path.addLine(to: CGPoint(x: max(child.minX, x), y: child.midY))
                }
            }
        }
        .stroke(Theme.textSecondary.opacity(contrast == .increased ? 0.8 : 0.5), lineWidth: 1)
        .accessibilityHidden(true)
    }
}
