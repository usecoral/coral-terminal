import CoralParts
import SwiftUI

/// The window-wide top bar (Figma E, "Global in a top bar"): the traffic lights, then the layout's items (F.3).
/// Coral's own puts the sidebar toggle at the left, the search field centered on the window, and at the right
/// Needs you, Servers, Connections and the inspector toggle. It stays while the sidebar is folded or hidden, so
/// nothing global goes away.
struct TopBar: View {
    let actions: CoralActions
    let ui: WorkspaceUI
    /// The room the bar keeps at its start for the window buttons, when a tree places it (Figma T1: none, the
    /// buttons are over the sidebar's column). Nil: the bar spans the window's top, as in Coral's own.
    var leadingRoom: CGFloat?

    @State private var width: CGFloat = 0

    static let height: CGFloat = 44
    /// The traffic lights' slot: the close button at 16, three buttons on the macOS step, plus room.
    static let lightsWidth: CGFloat = 84
    /// Full screen hides the lights: only a small inset is left.
    static let fullScreenLeading: CGFloat = 8

    /// What a bar at `frame` keeps clear at its start: the part of the window buttons' slot that reaches into it, when
    /// it is along the window's top; the small inset anywhere else.
    static func leadingRoom(for frame: CGRect) -> CGFloat {
        frame.minY < height ? max(lightsWidth - frame.minX, fullScreenLeading) : fullScreenLeading
    }
    static let trailingPadding: CGFloat = 12
    /// The dropdowns' width.
    static let menuWidth: CGFloat = 320

    /// The search field's width: a third of the window, between 240 and 420.
    static func searchWidth(windowWidth: CGFloat) -> CGFloat {
        min(420, max(240, windowWidth * 0.32))
    }

    /// A dropdown's left edge: its right edge on the button's (its left edge on a button in the window's left
    /// half), kept 8pt inside the window.
    static func menuX(anchor: CGRect, width: CGFloat, windowWidth: CGFloat) -> CGFloat {
        let x = anchor.midX < windowWidth / 2 ? anchor.minX : anchor.maxX - width
        return min(max(x, 8), windowWidth - width - 8)
    }

    /// Where a dropdown opens from its button (L5): under it, as from Coral's bar; over it when the button is in the
    /// window's lower half (a strip along the bottom, Figma Q4); beside it, toward the window's middle, when the
    /// button sits in a rail (Figma Q3). `y` is the card's top edge, or its bottom edge when it `rises`.
    struct MenuPlace: Equatable {
        var x: CGFloat
        var y: CGFloat
        /// The card grows upward from `y`.
        var rises: Bool
        /// The most the card may be tall and stay 8pt inside the window.
        var maxHeight: CGFloat
        /// Beside its button, and on which side of it.
        var beside: Bool = false
        var leads: Bool
    }

    static func menuPlace(anchor: CGRect, width: CGFloat, window: CGSize, railed: Bool) -> MenuPlace {
        let leads = anchor.midX < window.width / 2, upper = anchor.midY < window.height / 2
        if railed {
            let x = leads ? anchor.maxX + 6 : anchor.minX - 6 - width
            let y = upper ? max(anchor.minY, 8) : min(anchor.maxY, window.height - 8)
            return MenuPlace(x: min(max(x, 8), max(window.width - width - 8, 8)), y: y, rises: !upper,
                             maxHeight: upper ? window.height - y - 8 : y - 8, beside: true, leads: leads)
        }
        let x = menuX(anchor: anchor, width: width, windowWidth: window.width)
        if upper {
            // 4pt under the bar where the button is in it, else under the button itself.
            let y = (anchor.minY < height ? max(height, anchor.maxY) : anchor.maxY) + 4
            return MenuPlace(x: x, y: y, rises: false, maxHeight: window.height - y - 8, leads: leads)
        }
        let y = anchor.minY - 4
        return MenuPlace(x: x, y: y, rises: true, maxHeight: y - 8, leads: leads)
    }

    /// The piece of the layout a dropdown's button is part of when the bar's items are blocks of their own (L5).
    static func piece(of menu: WorkspaceUI.TopMenu) -> LayoutElement? {
        switch menu {
        case .needs: .needsYou
        case .servers: .servers
        case .usage: .usage
        case .updates: .updates
        case .projects: .sidebarToggle
        case .switcher, .moreTabs, .switchList, .putAway: .tabStrip
        case .yours: nil
        }
    }

    /// A dropdown's width: the strip's lists are narrower than the bar's.
    /// A view of the person's own opens as wide as the layout asks (`width`), within what a dropdown may be.
    static func menuWidth(_ menu: WorkspaceUI.TopMenu, in layout: CoralLayout) -> CGFloat {
        switch menu {
        case .needs, .servers: menuWidth
        case .usage: UsageMenu.width
        case .updates: UpdatesMenu.width
        case .projects, .switcher, .moreTabs, .putAway: 264
        case .switchList: 280
        case .yours(let id):
            layout.views(in: .topbar).first { $0.part == id }?.width(YoursPopover.width, in: YoursPopover.widths) ?? YoursPopover.width
        }
    }

    /// The room the center group may use: between the leading group's end and the trailing group's start, as last
    /// laid out, in the bar's own space.
    @State private var leadingEnd: CGFloat = 0
    @State private var trailingStart: CGFloat?

    private static let space = "TopBar"
    /// The room kept for the center group between the two beside it, whatever they hold: the search field never
    /// goes under this, a chip of the person's shortens first.
    static let centerLeast: CGFloat = 150
    static let centerMargin: CGFloat = 12

    /// Where the bar's center group goes (P4.1): centered on the window while the room between the groups beside it
    /// lets it; else moved into that room; else narrowed to it, never under `centerLeast`. `x` is its leading edge.
    static func centerPlace(window: CGFloat, wanted: CGFloat, leadingEnd: CGFloat, trailingStart: CGFloat) -> (x: CGFloat, width: CGFloat) {
        let low = leadingEnd + centerMargin, high = max(trailingStart - centerMargin, low)
        let width = min(wanted, max(high - low, centerLeast))
        let centered = (window - width) / 2
        return (min(max(centered, low), max(high - width, low)), width)
    }

    var body: some View {
        let items = ui.layout.topbar
        let place = Self.centerPlace(window: width, wanted: Self.searchWidth(windowWidth: width), leadingEnd: leadingEnd,
                                     trailingStart: trailingStart ?? width)
        HStack(spacing: 0) {
            Color.clear.frame(width: ui.fullScreen ? Self.fullScreenLeading : leadingRoom ?? Self.lightsWidth)
            HStack(spacing: 4) {
                ForEach(items.leading, id: \.self) { BarItem(element: $0, actions: actions, ui: ui) }
            }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.space)).maxX } action: { leadingEnd = $0 }
            // The center group's room: the groups beside it give way to it (a chip's words shorten), never it to them.
            Spacer(minLength: items.center.isEmpty ? 12 : Self.centerLeast + Self.centerMargin * 2)
            HStack(spacing: 4) {
                ForEach(items.trailing, id: \.self) { BarItem(element: $0, actions: actions, ui: ui) }
            }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.space)).minX } action: { trailingStart = $0 }
            .padding(.trailing, Self.trailingPadding)
        }
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        // Centered on the window, not on the room left between the two groups, as long as that room has it: with
        // more in the bar (a view of the person's own) it moves into the room and then narrows, so nothing in the
        // bar is ever drawn over anything else in it.
        .overlay(alignment: .leading) {
            HStack(spacing: 4) {
                ForEach(items.center, id: \.self) {
                    BarItem(element: $0, actions: actions, ui: ui, windowWidth: width, centerWidth: items.center.count == 1 ? place.width : nil)
                }
            }
            .frame(width: place.width)
            .offset(x: place.x)
        }
        .coordinateSpace(.named(Self.space))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        // Where a carried view can be dropped in the bar (D16): the room on either side of the center group.
        .onChange(of: BarRooms(leadingEnd: leadingEnd, centerStart: items.center.isEmpty ? width / 2 : place.x,
                               centerEnd: items.center.isEmpty ? width / 2 : place.x + place.width, trailingStart: trailingStart ?? width),
                  initial: true) { _, rooms in ui.barRooms = rooms }
    }
}

/// How a bar item is drawn where it is a block of its own (L5, Figma Q1): by the room its block has. In Coral's bar
/// every item has its full form.
struct BarForm: Equatable {
    /// A count beside the icon. False: none beside it, and needs you wears its count on the bell's corner.
    var counts = true
    /// 24 points tall, for a block under 28.
    var small = false
    /// Search as the field, with or without its key hint, or as a button.
    var search = LayoutPiece.Search.field(keys: true)
    /// A block of its own: a button is `LayoutPiece.button` wide to the point, where the bar's own has a point more.
    var block = false
    /// The count on the bell's corner stays inside the button's square (`LayoutPiece.cornerInside`).
    var cornerInside = false

    /// What a button keeps on either side of its glyph.
    var inset: CGFloat { small ? 4 : block ? 4.5 : 5 }
}

/// One element of a bar (F.3): the top bar's, or a status strip's once Parts may go there.
struct BarItem: View {
    let element: LayoutElement
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    /// The window's width, which the search field takes a third of.
    var windowWidth: CGFloat = 0
    /// The width the bar gives the center group when this is all of it: the search field fills it.
    var centerWidth: CGFloat?
    var form = BarForm()

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        switch element {
        case .sidebarToggle: sidebarToggle
        case .search: search
        case .pick: if PartsManager.shared.isAvailable { pick }
        case .updates: UpdatesBarButton(ui: ui, form: form)
        case .usage: UsageBarButton(actions: actions, ui: ui, form: form)
        case .needsYou: needsYou
        case .servers: servers
        case .connections: connections
        case .inspectorToggle: inspectorToggle
        case .yours(let view): YoursChip(view: view, ui: ui, actions: actions)
        default: EmptyView()
        }
    }

    @ViewBuilder
    private var sidebarToggle: some View {
        if ui.layout.columns.contains(.sidebar) {
            IconButton(icon: ui.layout.sidebarLeads ? .sidebarLeft : .sidebarRight, help: ui.sidebarHidden ? "Show sidebar" : "Hide sidebar", keys: ShortcutMap.shown(.toggleSidebar),
                       size: form.small ? 13 : 16, frame: form.small ? LayoutPiece.smallButton : IconButton.frameSize) {
                ui.closeOverlays()
                actions.perform(.sidebarToggle)
            }
        } else {
            // Tabs on top (T2.8): no sidebar to show; the button lists the projects.
            BarButton(icon: .sidebarLeft, help: "Projects", keys: ShortcutMap.shown(.toggleSidebar), pressed: ui.topMenu == .projects, small: form.small, inset: form.inset) {
                ui.toggleTopMenu(.projects, selection: TopBar.projectRow(model))
            } count: {
                EmptyView()
            }
            .modifier(AnchorRecorder(menu: .projects, ui: ui))
        }
    }

    /// The search box opens over the field; while it shows it covers the field. In a block too narrow for the field
    /// (L5) it is a button that opens the same box.
    @ViewBuilder
    private var search: some View {
        switch form.search {
        case .field(let keys):
            SearchField(keys: keys, small: form.small) {
                actions.perform(.searchOpen)
            }
            .frame(width: min(centerWidth ?? .infinity, TopBar.searchWidth(windowWidth: windowWidth)))
        case .button:
            BarButton(icon: .search, help: SearchField.title, keys: "⇧⌘F", pressed: ui.searchShown, small: form.small, inset: form.inset) {
                actions.perform(.searchOpen)
            } count: {
                EmptyView()
            }
        }
    }

    /// Pick mode (P3.3): pressed while it is on, in the violet that says "yours".
    private var pick: some View {
        BarButton(icon: .pick, help: "Pick what to change", keys: "⇧⌘E", pressed: ui.pickMode,
                  tint: ui.pickMode ? Theme.yoursText : nil, small: form.small, inset: form.inset) {
            actions.perform(.yoursPick)
        } count: {
            EmptyView()
        }
    }

    private var needsYou: some View {
        let needs = model.totalNeedsCount
        // A new Coral Terminal waiting: a coral dot, while no count is there to say something is in the card.
        let update = Updater.shared.ready != nil
        return BarButton(icon: .notification, help: "Needs you", pressed: ui.topMenu == .needs,
                         accessibilityValue: update ? "\(needs), update ready" : "\(needs)", small: form.small, inset: form.inset) {
            ui.toggleTopMenu(.needs)
        } count: {
            if needs > 0, form.counts {
                NeedsPill(count: needs)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
            }
        }
        // With no room beside the bell the count sits on its corner, as a project's does on the folded sidebar.
        .overlay(alignment: .topTrailing) {
            if needs > 0, !form.counts {
                NeedsBadge(count: needs)
                    .offset(x: form.cornerInside ? 1 : 4, y: form.cornerInside ? -1 : -4)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.5).combined(with: .opacity))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } else if update, needs == 0 {
                Circle()
                    .fill(Theme.coral)
                    .frame(width: 7, height: 7)
                    .offset(x: form.cornerInside ? -3 : -2, y: form.cornerInside ? 3 : 2)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.3).combined(with: .opacity))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .animation(Motion.status, value: needs > 0)
        .animation(Motion.status, value: update)
        .modifier(AnchorRecorder(menu: .needs, ui: ui))
    }

    private var servers: some View {
        let servers = model.serverCount
        return BarButton(icon: .server, help: "Servers", pressed: ui.topMenu == .servers,
                         accessibilityValue: "\(servers)", small: form.small, inset: form.inset) {
            ui.toggleTopMenu(.servers)
        } count: {
            if servers > 0, form.counts {
                Text("\(servers)")
                    .font(TypeScale.mono(11))
                    .foregroundStyle(Theme.chromeTertiary)
                    .contentTransition(.numericText())
                    .transition(.opacity)
            }
        }
        .animation(Motion.status, value: servers)
        .modifier(AnchorRecorder(menu: .servers, ui: ui))
    }

    private var connections: some View {
        // The open project's last check, if any: the plug's count.
        let reached = model.selectedProject.flatMap { ui.connections.report(for: $0.path) }?.items.count
        return BarButton(icon: .plug, help: "Connections", pressed: ui.connectionsShown,
                         accessibilityValue: reached.map { "\($0)" } ?? "", small: form.small, inset: form.inset) {
            ui.closeOverlays(refocus: false)
            ui.toggleConnections()
            if !ui.connectionsShown { ui.focusTerminal() }
        } count: {
            if let reached, form.counts {
                Text("\(reached)")
                    .font(TypeScale.mono(11))
                    .foregroundStyle(Theme.chromeTertiary)
                    .contentTransition(.numericText())
                    .transition(.opacity)
            }
        }
        .animation(Motion.status, value: reached)
    }

    private var inspectorToggle: some View {
        // The inspector shows only beside an open tab: on Overview its toggle has nothing to show.
        let noTab = ui.homeShown || ui.connectionsShown || model.selectedTab == nil
        return IconButton(icon: .sidebarRight, help: "\(ui.inspectorShown ? "Hide" : "Show") inspector", keys: "⌥⌘0",
                          size: form.small ? 13 : 16, frame: form.small ? LayoutPiece.smallButton : IconButton.frameSize) {
            ui.closeOverlays()
            actions.perform(.inspectorToggle)
        }
        .opacity(noTab ? 0.35 : 1)
        .allowsHitTesting(!noTab)
        .disabled(noTab)
        // Off, the button takes no pointer: this square under it still says why.
        .background {
            if noTab {
                Color.clear.contentShape(.rect).tip("Inspector shows with an open tab")
            }
        }
        .animation(Motion.hover, value: noTab)
        .accessibilityHint(noTab ? "Inspector shows with an open tab" : "")
    }
}

/// Keeps a bar button's frame in window points, for its dropdown: live through a preference, and in
/// `WorkspaceUI.topMenuAnchors` for anything outside the view tree.
struct AnchorRecorder: ViewModifier {
    let menu: WorkspaceUI.TopMenu
    let ui: WorkspaceUI

    /// What this button last recorded: when it goes it takes its own frame with it, and no other button's of the
    /// same list (one form of an item fades out as another fades in, L5).
    @State private var recorded: CGRect?

    func body(content: Content) -> some View {
        content
            .anchorPreference(key: TopMenuAnchorKey.self, value: .bounds) { [menu: $0] }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                ui.topMenuAnchors[menu] = $0
                recorded = $0
            }
            .onDisappear {
                if ui.topMenuAnchors[menu] == recorded { ui.topMenuAnchors[menu] = nil }
            }
    }
}

/// Each bar button's bounds, so its dropdown sits right under it, even mid-resize.
struct TopMenuAnchorKey: PreferenceKey {
    static let defaultValue: [WorkspaceUI.TopMenu: Anchor<CGRect>] = [:]
    static func reduce(value: inout [WorkspaceUI.TopMenu: Anchor<CGRect>],
                       nextValue: () -> [WorkspaceUI.TopMenu: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

/// A 28pt-high bar button: a faint glyph (secondary on hover) and an optional count. Pressed while its
/// dropdown is open.
struct BarButton<Count: View>: View {
    let icon: HugeIcon
    let help: String
    var keys: String? = nil
    let pressed: Bool
    var accessibilityValue: String = ""
    /// A color of its own while pressed (pick mode's violet): the icon in it, on a tile of it. nil: the usual look.
    var tint: Color? = nil
    /// 24 points tall with a smaller glyph, for a block under 28 (L5).
    var small = false
    /// What it keeps on either side of its glyph.
    var inset: CGFloat = 5
    let action: () -> Void
    @ViewBuilder let count: () -> Count

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Icon(icon, size: small ? 16 : 19)
                    .foregroundStyle(tint.map(AnyShapeStyle.init)
                        ?? (hovering || pressed ? AnyShapeStyle(Theme.textSecondary) : AnyShapeStyle(Theme.chromeTertiary)))
                count()
            }
            .padding(.horizontal, inset)
            .frame(minWidth: small ? LayoutPiece.smallButton : LayoutPiece.button, minHeight: small ? LayoutPiece.smallButton : LayoutPiece.button)
            .background(fill, in: .rect(cornerRadius: 7))
            .contentShape(.rect(cornerRadius: 7))
            .animation(Motion.hover, value: pressed)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip(help, keys: keys)
        .accessibilityLabel(help)
        .accessibilityValue(accessibilityValue)
        .accessibilityAddTraits(pressed ? .isSelected : [])
    }

    private var fill: Color {
        if let tint { return tint.opacity(0.18) }
        if pressed { return Theme.overlay(0.08) }
        return hovering ? Theme.overlay(0.06) : .clear
    }
}

/// Looks like a field, works as a button: "Search every session ⇧⌘F" ("Search tabs and projects" while sessions
/// aren't searched, S.2).
private struct SearchField: View {
    /// Its key hint: left out in a block too narrow for it (L5).
    var keys = true
    /// 24 points tall, for a block under 28.
    var small = false
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Icon(.search, .body)
                    .foregroundStyle(Theme.chromeTertiary)
                Text(keys ? Self.title : "Search")
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.chromeTertiary)
                    .lineLimit(1)
                Spacer(minLength: keys ? 8 : 0)
                if keys { Keycap("⇧⌘F") }
            }
            .padding(.leading, 10)
            .padding(.trailing, 6)
            .frame(height: small ? LayoutPiece.smallButton : LayoutPiece.button)
            .background(Theme.overlay(hovering ? 0.08 : 0.05), in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.08), lineWidth: 1))
            .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityLabel(Self.title)
    }

    static var title: String { Unfinished.searchTitle }
}

// MARK: Rows (shared by clicks and keys)

extension TopBar {
    /// The Servers dropdown's groups: every project's, or only the open project's with the filter on.
    static func serverGroups(model: any WorkspaceReading, ui: WorkspaceUI) -> [ServerGroup] {
        let groups = model.serverGroups()
        return ui.serversThisProjectOnly ? groups.filter { $0.project.id == model.selectedProjectID } : groups
    }

    /// The open project's row in the project list, which the list starts on.
    static func projectRow(_ model: any WorkspaceReading) -> Int {
        model.listedProjects.firstIndex { $0.id == model.selectedProjectID } ?? 0
    }

    /// The open dropdown's rows in order, by id: tab ids for Needs you, server ids for Servers. ↑ ↓ and ↵
    /// walk this list.
    static func rows(for menu: WorkspaceUI.TopMenu, model: any WorkspaceReading, ui: WorkspaceUI) -> [String] {
        switch menu {
        case .needs: model.needsYouItems().map(\.id) + (Updater.shared.ready == nil ? [] : [appUpdateRow])
        case .servers: serverGroups(model: model, ui: ui).flatMap { $0.servers.map(\.id) }
        case .projects, .switcher: model.listedProjects.map(\.id)
        case .moreTabs: TabStrip.moreRows(hidden: ui.stripHidden, model: model).map(\.id)
        case .putAway: model.putAway(in: model.selectedProjectID).map(\.id)
        case .switchList: SwitchList.rows(model).map(\.id)
        // Usage has no rows to walk; a view of the person's own has no rows of Coral's: its keys are its own.
        case .usage, .updates, .yours: []
        }
    }

    /// The bell's row for a new Coral Terminal, last in its card while there is one: ↵ still opens the first agent, and
    /// an update found while the card is open moves no agent's row.
    static let appUpdateRow = "@app-update"

    /// Opens a row: the menu closes and the row's tab (a server's owner) opens, like a click on its row.
    static func open(_ id: String, in menu: WorkspaceUI.TopMenu, actions: CoralActions, ui: WorkspaceUI) {
        if menu == .needs, id == appUpdateRow {
            ui.closeTopMenu()
            Updater.shared.showReady()
            return
        }
        let model = actions.workspace
        let tabID: String?
        switch menu {
        case .needs, .moreTabs, .putAway: tabID = id
        case .switchList:
            // A row is a tab of the open project or a project: each id says which.
            guard let row = SwitchList.Row(id: id) else { return }
            if case .project(let project) = row { return open(project, in: .switcher, actions: actions, ui: ui) }
            tabID = row.target
        case .usage, .updates, .yours: return
        case .servers:
            let server = model.serverGroups().lazy.flatMap(\.servers).first { $0.id == id }
            // A mod's job has no tab to open: its row is its Stop (click, ↵, VoiceOver), and the menu stays open on
            // the rest of the list.
            if let job = server?.job {
                PartBroker.shared.stop(job)
                return
            }
            tabID = server?.tabID
        case .projects, .switcher:
            ui.closeTopMenu()
            actions.perform(.projectSwitch(id))
            ui.focusTerminal()
            return
        }
        ui.closeTopMenu()
        guard let tabID else { return }
        ui.hideHome()
        ui.hideCard()
        actions.perform(.tabFocus(tabID))
        ui.focusOpened(tabID, model: model)
    }
}

// MARK: Dropdowns

/// The open dropdown under its bar button: the Needs you list or the Servers list, as a floating card.
struct TopMenuCard: View {
    /// The strip's lists (Figma H2, H3): no header, a tighter edge.
    private static let compactMenus: Set<WorkspaceUI.TopMenu> = [.projects, .switcher, .moreTabs, .switchList, .putAway]

    let menu: WorkspaceUI.TopMenu
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    /// The tallest the card may be; a long list scrolls inside it.
    let maxHeight: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch menu {
            case .needs: NeedsMenu(actions: actions, ui: ui, maxHeight: maxHeight)
            case .servers: ServersMenu(actions: actions, ui: ui, maxHeight: maxHeight)
            case .usage: UsageMenu(ui: ui)
            case .updates: UpdatesMenu(ui: ui)
            case .projects, .switcher: ProjectsMenu(menu: menu, actions: actions, ui: ui, maxHeight: maxHeight)
            case .moreTabs: MoreTabsMenu(actions: actions, ui: ui, maxHeight: maxHeight)
            case .putAway: PutAwayMenu(actions: actions, ui: ui, maxHeight: maxHeight)
            case .switchList: SwitchMenu(actions: actions, ui: ui, maxHeight: maxHeight)
            case .yours(let id): YoursPopover(id: id, maxHeight: maxHeight)
            }
        }
        .padding(.horizontal, Self.compactMenus.contains(menu) ? 6 : 8)
        .padding(.vertical, Self.compactMenus.contains(menu) ? 6 : 8)
        .frame(width: TopBar.menuWidth(menu, in: ui.layout), alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 12).fill(Theme.card)
                .shadow(color: Theme.popoverShadow, radius: 18, y: 6)
        }
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .onChange(of: TopBar.rows(for: menu, model: model, ui: ui).count) { _, count in
            // A row that leaves takes the highlight with it to the last one still there.
            if ui.topMenuSelection > max(count - 1, 0) { ui.topMenuSelection = max(count - 1, 0) }
        }
    }
}

/// One row of a dropdown: highlighted while it's the selection, and moving the pointer over it makes it the
/// selection. A row that only slides under a still pointer (the list scrolling for ↑ ↓) leaves it alone.
struct MenuRow<Content: View>: View {
    let index: Int
    let ui: WorkspaceUI
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        MenuRowBlock(selected: ui.topMenuSelection == index, action: action, hovered: {
            guard ui.hoverMaySelect, ui.topMenuSelection != index else { return }
            withAnimation(Motion.hover) { ui.topMenuSelection = index }
        }, content: content)
    }
}

/// A list that grows with its rows up to `maxHeight`, then scrolls. The highlighted row, by its own id,
/// stays in view.
struct CappedList<Content: View>: View {
    let maxHeight: CGFloat
    let target: String?
    @ViewBuilder let content: () -> Content

    @State private var contentHeight: CGFloat = 0

    var body: some View {
        let scrolls = contentHeight > maxHeight
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 2) { content() }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollDisabled(!scrolls)
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.never)
            .frame(height: scrolls ? maxHeight : nil)
            .fixedSize(horizontal: false, vertical: !scrolls)
            .onChange(of: target) { _, target in
                guard scrolls, let target else { return }
                withAnimation(Motion.hover) { proxy.scrollTo(target) }
            }
        }
    }
}

/// Needs you (screen 3): every tab waiting on you, the open project's first. ↵ opens the highlighted one. Drawn from
/// `NeedsSource`'s tree; the menu adds only its rows' highlight and the scrolling list.
private struct NeedsMenu: View {
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    let maxHeight: CGFloat

    var body: some View {
        let tree = NeedsSource.tree(model, selection: ui.topMenuSelection)
        let rows = tree.pickable
        // A new Coral Terminal goes after the agents (`TopBar.appUpdateRow`).
        let update = Updater.shared.ready
        if let header = tree.node("@header") {
            BlockView(header.value)
        }
        if let empty = tree.node("@empty") {
            // With the update's row there, the row says it all.
            if let update {
                updateRow(update, index: 0)
            } else {
                BlockView(empty.value)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .transition(.opacity)
            }
        } else {
            CappedList(maxHeight: max(maxHeight - 72, 120),
                       target: rows[min(max(ui.topMenuSelection, 0), rows.count - 1)].id) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    MenuRow(index: index, ui: ui) {
                        TopBar.open(row.id, in: .needs, actions: actions, ui: ui)
                    } content: {
                        BlockView(row.value)
                    }
                    .id(row.id)
                    .transition(.opacity)
                }
            }
            if let update {
                updateRow(update, index: rows.count)
            }
            if let hint = tree.node("@hint") {
                BlockView(hint.value)
                    .padding(.horizontal, 8)
                    .padding(.top, 8)
                    .padding(.bottom, 2)
                    .transition(.opacity)
            }
        }
    }
}

extension NeedsMenu {
    fileprivate func updateRow(_ version: String, index: Int) -> some View {
        MenuRow(index: index, ui: ui) {
            TopBar.open(TopBar.appUpdateRow, in: .needs, actions: actions, ui: ui)
        } content: {
            AppUpdateRow(version: version)
        }
        .transition(.opacity)
    }
}

/// The bell's row for a new Coral Terminal: Coral's mark, the version, and what a restart keeps. It opens Sparkle's
/// window with the notes and Install.
private struct AppUpdateRow: View {
    let version: String

    var body: some View {
        HStack(spacing: 9) {
            CoralMark(size: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text("Coral Terminal \(version) is ready")
                    .font(TypeScale.rowTitle)
                    .foregroundStyle(Theme.textPrimary)
                Text("Restart to update. Agents keep running.")
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows what's new and Install")
    }
}

/// Servers: what runs, project by project, the open one first. "core-api only" narrows it to the open project. Drawn
/// from Coral's own file (`ServersPiece`, P4.6) once the file has drawn this list's data; the native list until then
/// and wherever the file can't draw. The card, ↑ ↓ ↵ and Esc are the menu's either way.
private struct ServersMenu: View {
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    let maxHeight: CGFloat

    /// The file drew this list once since it opened: from then on it stays, a redraw at most a frame behind.
    @State private var fromFile = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let groups = TopBar.serverGroups(model: model, ui: ui)
        // The person's edited copy when it runs (P4.6 c), else Coral's own file.
        if let piece = ServersPiece.source() {
            let place = ServersPiece.place(for: ui, of: piece)
            let data = ServersPiece.data(for: piece, model: model, ui: ui, dark: colorScheme == .dark)
            // A copy that changed (an edited copy came or went while the list is open) waits for its own first draw.
            let ready = (fromFile && PartsManager.shared.tree(at: place) != nil) || PartsManager.shared.drew(place, with: data)
            // One view, so what tells the manager it shows is said once.
            VStack(alignment: .leading, spacing: 0) {
                if ready { file(groups, place: place) } else { native(groups) }
            }
            .modifier(ServersPieceShowing(place: place, data: data, project: model.selectedProjectID, window: AnyHashable(ObjectIdentifier(ui))))
            .onChange(of: ready, initial: true) { _, now in if now { fromFile = true } }
        } else {
            native(groups)
        }
    }

    /// The window's own copy's tree in the card, its header pinned over the rows as the native one is. Keys stay the
    /// menu's (the areas never take the keyboard). The lit row, the pointer over a row, the scroll target and ↵ all go
    /// by the rows' ids in the list ↑ ↓ walk (`TopBar.rows`), straight from Coral's own state: nothing waits on a
    /// redraw, and a row a newer list no longer has is never lit, hovered into or opened.
    @ViewBuilder
    private func file(_ groups: [ServerGroup], place: PartPlace) -> some View {
        let ids = groups.flatMap { $0.servers.map(\.id) }
        let lit = ids.isEmpty ? nil : ids[min(max(ui.topMenuSelection, 0), ids.count - 1)]
        let manager = PartsManager.shared
        let tree = manager.tree(at: place)
        let host = manager.host(at: place, project: model.selectedProjectID, window: AnyHashable(ObjectIdentifier(ui)))
        let rows = PartRowList(selected: lit) { key in
            guard ui.hoverMaySelect, let index = ids.firstIndex(of: key), ui.topMenuSelection != index else { return }
            withAnimation(Motion.hover) { ui.topMenuSelection = index }
        }
        Group {
            PartSurface(tree: tree?.children.first { $0.key == "header" }, host: host, name: "Running servers", keyboard: false)
                .fixedSize(horizontal: false, vertical: true)
            CappedList(maxHeight: max(maxHeight - 52, 120), target: lit) {
                PartSurface(tree: tree.map(Self.rows), host: host, name: "Running servers", keyboard: false)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .environment(\.partRowList, rows)
    }

    /// The tree without its header: what scrolls.
    private static func rows(_ tree: PartNode) -> PartNode {
        var rows = tree
        rows.children = tree.children.filter { $0.key != "header" }
        return rows
    }

    @ViewBuilder
    private func native(_ groups: [ServerGroup]) -> some View {
        let projectName = model.selectedProject?.name ?? ""
        HeaderBlock(title: "Running servers") {
            FilterChipBlock(title: "\(projectName) only", on: ui.serversThisProjectOnly,
                            tip: ui.serversThisProjectOnly ? "Show every project's servers" : "Show only this project's servers") {
                withAnimation(Motion.standard) {
                    ui.serversThisProjectOnly.toggle()
                    ui.topMenuSelection = 0
                }
            }
        }
        if groups.isEmpty {
            Text(ui.serversThisProjectOnly ? "Nothing running in \(projectName)" : "Nothing running")
                .font(TypeScale.body)
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .transition(.opacity)
        } else {
            let ids = groups.flatMap { $0.servers.map(\.id) }
            CappedList(maxHeight: max(maxHeight - 52, 120),
                       target: ids.isEmpty ? nil : ids[min(max(ui.topMenuSelection, 0), ids.count - 1)]) {
                let offsets = Self.offsets(groups)
                ForEach(Array(groups.enumerated()), id: \.element.id) { groupIndex, group in
                    VStack(alignment: .leading, spacing: 2) {
                        ProjectTitleBlock(name: group.project.name, color: Color(rgb: group.project.color))
                            .padding(.horizontal, 8)
                            .padding(.top, groupIndex == 0 ? 0 : 8)
                            .padding(.bottom, 2)
                        ForEach(Array(group.servers.enumerated()), id: \.element.id) { i, server in
                            let index = offsets[groupIndex] + i
                            MenuRow(index: index, ui: ui) {
                                TopBar.open(server.id, in: .servers, actions: actions, ui: ui)
                            } content: {
                                ServerRow(server: server, actions: actions)
                            }
                            .contextMenu {
                                if let job = server.job {
                                    Button("Stop") { PartBroker.shared.stop(job) }
                                }
                            }
                            .id(server.id)
                        }
                    }
                    .transition(.opacity)
                }
            }
        }
    }

    /// Each group's first row index in the flat list ↑ ↓ walk.
    private static func offsets(_ groups: [ServerGroup]) -> [Int] {
        var out: [Int] = []
        var next = 0
        for group in groups {
            out.append(next)
            next += group.servers.count
        }
        return out
    }
}

/// Figma `1269:12841`: ":3000" over "vite dev · started by Claude 1", then Open and Stop; a stopped one dims, says
/// so, and offers Start. A sample row (no process) shows the words alone. A mod's job (P2.4)
/// reads "serve · started by PR board" with Stop.
struct ServerRow: View {
    let server: ServerItem
    let actions: CoralActions

    var body: some View {
        HStack(spacing: 8) {
            // The list row block (`coral/list-row`), as the panels moved back to v1 are built.
            ListRowBlock(value: server.port, label: Self.line(server))
                .opacity(server.stopped ? 0.6 : 1)
                .contentTransition(.opacity)
            if let job = server.job {
                SmallButtonBlock(title: "Stop", tip: "Stop \(server.label)") { PartBroker.shared.stop(job) }
                    .transition(.opacity)
            } else if server.pid != nil || server.stopped {
                if !server.stopped {
                    SmallButtonBlock(title: "Preview", tip: "Open localhost\(server.port) beside its agent") { actions.perform(.serverPreview(server.id)) }
                        .transition(.opacity)
                    SmallButtonBlock(title: "Open", tip: "Open localhost\(server.port) in your browser") { actions.perform(.serverOpen(server.id)) }
                        .transition(.opacity)
                }
                SmallButtonBlock(title: server.stopped ? "Start" : "Stop",
                                 tip: server.stopped ? "Start \(server.port) again" : "Stop \(server.port)") {
                    actions.perform(server.stopped ? .serverStart(server.id) : .serverStop(server.id))
                }
                .contentTransition(.opacity)
            }
        }
        .animation(Motion.standard, value: server.stopped)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(server.port), \(Self.line(server))")
        .accessibilityActions {
            if let job = server.job {
                Button("Stop") { PartBroker.shared.stop(job) }
            } else if server.pid != nil || server.stopped {
                Button(server.stopped ? "Start" : "Stop") {
                    actions.perform(server.stopped ? .serverStart(server.id) : .serverStop(server.id))
                }
                if !server.stopped {
                    Button("Preview") { actions.perform(.serverPreview(server.id)) }
                    Button("Open") { actions.perform(.serverOpen(server.id)) }
                }
            }
        }
    }

    /// "vite dev · started by Claude 1", "next dev · started in Cursor", or "vite dev · stopped".
    static func line(_ server: ServerItem) -> String {
        let label = server.label.isEmpty ? "server" : server.label
        if server.stopped { return "\(label) · stopped" }
        if server.job != nil { return "\(label) · started by \(server.owner)" }
        if server.tabID.isEmpty {
            return server.owner.isEmpty ? "\(label) · started outside Coral" : "\(label) · started in \(server.owner)"
        }
        return "\(label) · started by \(server.owner)"
    }
}
