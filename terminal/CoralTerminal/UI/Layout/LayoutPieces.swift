import SwiftUI

/// The bar's own items where a tree places them as blocks (P4.2 step L5, `docs/36` §10.11; Figma Q1 to Q4): each at
/// its block's frame, in the form the frame has room for (`LayoutPiece`). Nothing of Coral's is drawn behind one: the
/// layout's paint shows, and Coral's own color comes back under a piece only where its marks would not be read
/// (`LayoutFrames.onWindow`). A piece sits in the middle of its block; the field and the strip fill its width.
struct LayoutPieces: View {
    let frames: LayoutFrames
    /// The window's size: where the person's floating panels rest in it.
    let window: CGSize
    let actions: CoralActions
    let ui: WorkspaceUI
    let menus: TabMenus
    /// Each tab's mark, shared with the sidebar's rows.
    let marks: Namespace.ID

    var body: some View {
        let painted = frames.painted(gap: WorkspaceView.gap)
        // An item is drawn over the person's floating panels, and a panel's own fill is under it then: Coral's own
        // color goes under any item a panel lies behind, whole, so its marks are read whatever the panel paints. While
        // a panel is carried, under every item: where it is going is not known.
        let panels = LayoutFloating.frames(ui.layout.floating, ui: ui, window: window) + ui.floatFrames.values
        let carried = ui.yoursDrag?.isPanel == true || ui.floatDragged != nil
        ForEach(frames.drawnPieces, id: \.piece) { piece, drawn in
            if LayoutPiece.isDrawn(piece), let frame = frames[piece] {
                let covered = carried || panels.contains { $0.intersects(drawn.insetBy(dx: -4, dy: -4)) }
                PieceCell(piece: piece, size: frame.size, actions: actions, ui: ui, menus: menus, marks: marks)
                    .frame(width: frame.width, height: frame.height)
                    .background {
                        if covered {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Theme.chrome)
                                .frame(width: drawn.width + 4, height: drawn.height + 4)
                                .transition(.opacity)
                        }
                    }
                    .animation(Motion.hover, value: covered)
                    .offset(x: frame.minX, y: frame.minY)
                    .environment(\.onGlass, !covered && (ui.glassChrome || painted.contains(piece)))
            }
        }
        // Pick mode's click catcher leaves the pieces their clicks, as it leaves Coral's bar its own.
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: frames.pieceRects, initial: true) { _, rects in ui.pieceRects = rects }
            .onDisappear { ui.pieceRects = [] }
            .accessibilityHidden(true)
    }
}

extension LayoutPiece {
    /// Whether this build draws the item at all: pick mode's button needs the runner. One that isn't drawn keeps its
    /// block's room and has no plate and no clicks.
    @MainActor static func isDrawn(_ piece: LayoutElement) -> Bool {
        switch piece {
        case .pick: PartsManager.shared.isAvailable
        default: true
        }
    }
}

extension LayoutFrames {
    /// Where each of the bar's items that is a block of its own draws: its own drawing's room, in the middle of its
    /// block (`LayoutPiece.drawn`). In the bar's order.
    var drawnPieces: [(piece: LayoutElement, rect: CGRect)] {
        LayoutPiece.all.compactMap { piece in
            guard let frame = frames[piece], frame.width > 0, frame.height > 0 else { return nil }
            let drawn = LayoutPiece.drawn(piece, in: frame.size)
            return (piece, CGRect(x: frame.midX - drawn.width / 2, y: frame.midY - drawn.height / 2, width: drawn.width, height: drawn.height))
        }
    }

    /// The same for the items this build draws: what pick mode's click catcher steps around.
    @MainActor var pieceRects: [CGRect] { drawnPieces.filter { LayoutPiece.isDrawn($0.piece) }.map(\.rect) }
}

/// One piece in its block: the form follows the block's size, and changes with a fade as a line is dragged or the
/// window resized past one of its widths.
private struct PieceCell: View {
    let piece: LayoutElement
    let size: CGSize
    let actions: CoralActions
    let ui: WorkspaceUI
    let menus: TabMenus
    let marks: Namespace.ID

    var body: some View {
        let small = LayoutPiece.isSmall(size)
        switch piece {
        case .tabStrip:
            let form = LayoutPiece.switching(size)
            ZStack {
                switch form {
                case .strip:
                    TabStrip(actions: actions, ui: ui, menus: menus, marks: marks)
                case .chip:
                    SwitchChip(actions: actions, ui: ui, small: small, named: true, height: min(LayoutPiece.chipHeight, size.height))
                        .frame(maxWidth: LayoutPiece.chipMost)
                case .square:
                    SwitchChip(actions: actions, ui: ui, small: small, named: false)
                case .column:
                    // Cut to its block: a short one scrolls its marks and never draws over what is under it.
                    AgentRail(actions: actions, ui: ui, menus: menus, marks: marks, piece: true,
                              width: min(size.width, LayoutPiece.columnMost))
                        .frame(width: size.width, height: size.height)
                        .clipped()
                }
            }
            .transition(.opacity)
            .id(form)
            .animation(Motion.standard, value: form)
        case .search:
            let form = BarForm(small: small, search: LayoutPiece.search(size), block: true)
            // The field fills its block, as wide as the bar's own gets at most.
            BarItem(element: .search, actions: actions, ui: ui, windowWidth: LayoutPiece.fieldMost / 0.32,
                    centerWidth: min(size.width, LayoutPiece.fieldMost), form: form)
                .animation(Motion.standard, value: form)
        case .needsYou:
            // By the count's own digits: "128" beside the bell needs more than "2" does.
            let form = BarForm(counts: LayoutPiece.needs(size, count: actions.workspace.totalNeedsCount) == .wide, small: small, block: true,
                               cornerInside: LayoutPiece.cornerInside(size))
            BarItem(element: piece, actions: actions, ui: ui, form: form)
                .animation(Motion.standard, value: form)
        case .updates:
            // The count beside the marks only where it fits; the marks alone under that.
            let form = BarForm(counts: size.width >= LayoutPiece.countWide, small: small, block: true)
            BarItem(element: piece, actions: actions, ui: ui, form: form)
                .animation(Motion.standard, value: form)
        case .usage:
            // The tool and its percent beside the ring only where they fit; the ring alone under that.
            let form = BarForm(counts: size.width >= LayoutPiece.usageWide, small: small, block: true)
            BarItem(element: piece, actions: actions, ui: ui, form: form)
                .animation(Motion.standard, value: form)
        default:
            let form = BarForm(counts: LayoutPiece.counts(size, count: count(piece)), small: small, block: true)
            BarItem(element: piece, actions: actions, ui: ui, form: form)
                .animation(Motion.standard, value: form)
        }
    }
}

extension PieceCell {
    /// The number servers or connections would draw beside its icon.
    fileprivate func count(_ piece: LayoutElement) -> Int {
        let model = actions.workspace
        switch piece {
        case .servers: return model.serverCount
        case .connections: return model.selectedProject.flatMap { ui.connections.report(for: $0.path) }?.items.count ?? 0
        default: return 0
        }
    }
}

// MARK: Switching, small

/// The open project's tabs, those that need you first, and then the projects: what the tab strip's chip and square
/// list (Figma Q4). It is the strip's two lists, "N more" (H2) and the projects (H3), under one button.
@MainActor
enum SwitchList {
    /// A row, which says by its id whether it is a tab or a project.
    enum Row: Equatable, Identifiable {
        case tab(String)
        case project(String)

        private static let tabPrefix = "tab:", projectPrefix = "project:"

        var id: String {
            switch self {
            case .tab(let id): Self.tabPrefix + id
            case .project(let id): Self.projectPrefix + id
            }
        }

        /// The tab's or the project's own id.
        var target: String {
            switch self {
            case .tab(let id), .project(let id): id
            }
        }

        init?(id: String) {
            if id.hasPrefix(Self.tabPrefix) {
                self = .tab(String(id.dropFirst(Self.tabPrefix.count)))
            } else if id.hasPrefix(Self.projectPrefix) {
                self = .project(String(id.dropFirst(Self.projectPrefix.count)))
            } else {
                return nil
            }
        }
    }

    /// The open project's tabs in the strip's order, a folded group's too, those that need you first.
    static func tabs(_ model: any WorkspaceReading) -> [TabItem] {
        let all = model.sidebarOrder(model.selectedProjectID)
        return all.filter { $0.status == .needsYou } + all.filter { $0.status != .needsYou }
    }

    static func rows(_ model: any WorkspaceReading) -> [Row] {
        tabs(model).map { .tab($0.id) } + model.listedProjects.map { .project($0.id) }
    }

    /// The row the list opens on: the open tab's, else the first.
    static func openRow(_ model: any WorkspaceReading, home: Bool) -> Int {
        guard !home, let open = model.selectedTabID else { return 0 }
        return rows(model).firstIndex(of: .tab(open)) ?? 0
    }

    /// How many tabs need the person besides the one that is open in front of them.
    static func othersNeeding(_ model: any WorkspaceReading, home: Bool) -> Int {
        max(model.totalNeedsCount - (!home && model.selectedTab?.status == .needsYou ? 1 : 0), 0)
    }
}

/// The tab strip in a block too small for tabs: the open project's square and, with room, the open tab's name. An
/// amber dot says another tab needs you. A press lists the open project's tabs and the projects.
private struct SwitchChip: View {
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    let small: Bool
    /// The open tab's name beside the square: the chip. False: the square alone.
    let named: Bool
    /// The chip's height: its own, or its block's where that is less.
    var height = LayoutPiece.chipHeight

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var home: Bool { ui.homeShown || model.selectedTab == nil }

    var body: some View {
        let pressed = ui.topMenu == .switchList
        let title = home ? model.selectedProject?.name ?? "Overview" : model.selectedTab?.title ?? ""
        let others = SwitchList.othersNeeding(model, home: home)
        let side = small ? LayoutPiece.smallButton : LayoutPiece.button
        Button {
            ui.toggleTopMenu(.switchList, selection: SwitchList.openRow(model, home: home))
        } label: {
            HStack(spacing: 8) {
                tile(others: others)
                if named {
                    Text(title)
                        .font(.system(size: small ? 12 : 13, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .contentTransition(.opacity)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Icon(.unfoldMore, size: 14)
                        .foregroundStyle(Theme.chromeTertiary)
                }
            }
            .padding(.leading, named ? (small ? 4 : 6) : 0)
            .padding(.trailing, named ? (small ? 8 : 10) : 0)
            .frame(minWidth: side, minHeight: side)
            .frame(height: named ? (small ? LayoutPiece.smallButton : height) : side)
            .background(Theme.overlay(pressed ? 0.1 : hovering ? 0.08 : named ? 0.06 : 0), in: .rect(cornerRadius: small ? 6 : 8))
            .contentShape(.rect(cornerRadius: small ? 6 : 8))
            .animation(Motion.hover, value: pressed)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip("Switch tab or project")
        .accessibilityLabel("Switch tab or project")
        .accessibilityValue([title, others > 0 ? "\(others) other \(others == 1 ? "needs" : "need") you" : nil]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(pressed ? .isSelected : [])
        .modifier(AnchorRecorder(menu: .switchList, ui: ui))
    }

    @ViewBuilder
    private func tile(others: Int) -> some View {
        let size: CGFloat = small ? 18 : 20
        Group {
            if let project = model.selectedProject {
                ProjectTile(project: project, size: size, radius: small ? 4.5 : 5, letters: 1)
            } else {
                Icon(.dashboardSquare, size: size - 2)
                    .foregroundStyle(Theme.chromeTertiary)
                    .frame(width: size, height: size)
            }
        }
        .overlay(alignment: .topTrailing) {
            if others > 0 {
                Circle()
                    .fill(Theme.needs)
                    .frame(width: 8, height: 8)
                    .offset(x: 3, y: -3)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.5).combined(with: .opacity))
                    .accessibilityHidden(true)
            }
        }
        .animation(Motion.status, value: others > 0)
    }
}

/// The chip's and the square's list: the open project's tabs, then "Projects". ↑ ↓ walk it and ↵ opens the
/// highlighted row, as in the strip's own two lists.
struct SwitchMenu: View {
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    let maxHeight: CGFloat

    var body: some View {
        let tabs = SwitchList.tabs(model)
        let projects = model.listedProjects
        let rows = SwitchList.rows(model)
        CappedList(maxHeight: max(maxHeight - 16, 120),
                   target: rows.isEmpty ? nil : rows[min(max(ui.topMenuSelection, 0), rows.count - 1)].id) {
            ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                let row = SwitchList.Row.tab(tab.id)
                MenuRow(index: index, ui: ui) {
                    TopBar.open(row.id, in: .switchList, actions: actions, ui: ui)
                } content: {
                    HStack(spacing: 10) {
                        AgentMark(kind: tab.kind, status: tab.status, background: tab.inBackground, size: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(tab.title)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Theme.textPrimary)
                                .lineLimit(1)
                            Text(tab.subtitle)
                                .font(TypeScale.small)
                                .foregroundStyle(tab.status == .needsYou ? AnyShapeStyle(Theme.needsText)
                                    : AnyShapeStyle(Theme.textTertiary))
                                .lineLimit(1)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                .id(row.id)
                .accessibilityAddTraits(tab.id == model.selectedTabID && !ui.homeShown ? .isSelected : [])
                .transition(.opacity)
            }
            if !tabs.isEmpty, !projects.isEmpty {
                Rectangle()
                    .fill(Theme.hairline(0.08))
                    .frame(height: 1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .accessibilityHidden(true)
            }
            if !projects.isEmpty {
                Text("Projects")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 8)
                    .padding(.top, 2)
                    .padding(.bottom, 3)
                    .accessibilityAddTraits(.isHeader)
            }
            ForEach(Array(projects.enumerated()), id: \.element.id) { index, project in
                let row = SwitchList.Row.project(project.id)
                let needs = model.needsCount(project.id)
                let line = [needs > 0 ? "\(needs) needs you" : nil, index < 9 ? "⌃\(index + 1)" : nil]
                    .compactMap { $0 }.joined(separator: " · ")
                MenuRow(index: tabs.count + index, ui: ui) {
                    TopBar.open(row.id, in: .switchList, actions: actions, ui: ui)
                } content: {
                    HStack(spacing: 10) {
                        ProjectTile(project: project, size: 20, radius: 5, letters: 1)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(project.name)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Theme.textPrimary)
                                .lineLimit(1)
                            if !line.isEmpty {
                                Text(line)
                                    .font(TypeScale.small)
                                    .foregroundStyle(needs > 0 ? AnyShapeStyle(Theme.needsText) : AnyShapeStyle(Theme.textTertiary))
                                    .lineLimit(1)
                                    .contentTransition(.opacity)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                .id(row.id)
                .accessibilityAddTraits(project.id == model.selectedProjectID ? .isSelected : [])
            }
        }
    }
}
