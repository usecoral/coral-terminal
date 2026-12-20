import AppKit
import CoralParts
import SwiftUI

/// Tabs on top (T2.8, Figma H1 and H2): the open project's tabs across the window under the bar. At its left
/// the project switcher and Overview, at its right "N more" and + (new agent). Groups become tab groups as in
/// Chrome and Safari: a colored label, then its tabs with a line under them; a click on the label folds it, and a
/// folded label shows its count and one dot per tab doing something, so a tab that needs you still shows amber.
/// Tabs shrink to 112 pt when they don't fit (the open one keeps its width), then the strip scrolls sideways with
/// a fade at the edge, and "N more" lists what is out of sight, needs you first.
struct TabStrip: View {
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    let menus: TabMenus
    /// Shared with the sidebar's rows: a mark flies between the two when the layout switches.
    let marks: Namespace.ID

    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The scroll area's width, and each group label's own width (they never change with the tabs').
    @State private var viewport: CGFloat = 0
    /// Set a turn after the first measure: the tabs' first fit lands at once, later ones slide.
    @State private var settled = false
    @State private var labelWidths: [String: CGFloat] = [:]
    /// What the strip can't show, worked out as it scrolls.
    @State private var overflow = Overflow()
    @State private var frames = FrameBox()

    static let height: CGFloat = 38
    static let tabHeight: CGFloat = 32
    static let tabWidth: CGFloat = 178
    static let compactWidth: CGFloat = 112
    static let spacing: CGFloat = 4
    static let fadeWidth: CGFloat = 60
    /// Tabs slide apart in 0.2 s when one moves or a group opens (Figma H1 note).
    static let slide = Animation.easeInOut(duration: 0.2)
    private static let space = "coral.tabStrip"

    var body: some View {
        let project = model.selectedProjectID
        let items = Self.items(project: project, model: model)
        let selected = ui.homeShown ? nil : model.selectedTabID
        // Before the strip has measured itself, a guess from the window: the chips, buttons and gaps take about
        // 420 pt. So a strip coming in (the switch from side) lands at its fit.
        let room = viewport > 0 ? viewport : max(ui.windowWidth - 420, 0)
        let compact = Self.compact(items: items, labelWidths: labelWidths, viewport: room)
        let away = model.putAway(in: project)
        row(items, selected: selected, compact: compact, away: away)
            .padding(.horizontal, 4)
            .frame(height: Self.height)
            .animation(reduceMotion ? nil : Motion.standard, value: ui.stripHidden.isEmpty)
            .animation(reduceMotion ? nil : Motion.standard, value: away.isEmpty)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { ui.stripFrame = $0 }
            // What is out of sight changes with the tabs too, not only as they move: a group folds, the last tab
            // closes, another project opens.
            .onChange(of: model.selectedProjectID) {
                frames = FrameBox()
                recount()
            }
            .onChange(of: items.map(\.id)) { recount() }
            // A rename needs its field on screen: a tab in a folded group opens the group.
            .onChange(of: model.renamingTabID) { _, id in
                guard let id, let group = model.tabs.first(where: { $0.id == id })?.groupID,
                      model.isCollapsed(group) else { return }
                actions.setCollapsed(group, false)
            }
            .onDisappear {
                ui.stripHidden = []
                ui.stripFrame = .zero
                ui.stripRowsViewport = .zero
                if ui.topMenu == .moreTabs || ui.topMenu == .switcher || ui.topMenu == .putAway { ui.closeTopMenu() }
            }
    }

    /// The row: drawn from Coral's own file (`TabStripPiece`, P4.6) once the file has drawn it, the native row until
    /// then and wherever the file can't draw. Either way every piece in it is the native one, in one row of the same
    /// views by the same ids: the file only says which pieces, in what order, with what gap and padding, and what a
    /// press runs. So the switch to the file is no new view (the tabs keep their scroll, a rename its field), and the
    /// row is the native one to the pixel. Not in a surface of its own: a surface would take the clicks between the
    /// pieces, which the strip leaves to what lies under it (the click catcher of an open list), and the strip never
    /// takes the keyboard.
    private func row(_ items: [Item], selected: String?, compact: Bool, away: [TabItem]) -> some View {
        let manager = PartsManager.shared
        let window = AnyHashable(ObjectIdentifier(ui))
        // One file at a time, held and fed alone (as Running servers' list): the person's edited copy when it runs
        // (P4.6 c), else Coral's own. Its tree draws the strip once it stands; until then, and for one that never does,
        // Coral's own native strip.
        let piece = TabStripPiece.edited.runs() ? TabStripPiece.edited : TabStripPiece.runs() ? TabStripPiece.copies : nil
        let place = (piece ?? TabStripPiece.copies).place(for: ui)
        let edited = piece === TabStripPiece.edited
        // Only an edited copy that declares it reads the workspace is given the window's words; worked out only then.
        let data = piece.map { TabStripPiece.data(for: $0, model: model) } ?? TabStripPiece.ownData
        let ready = piece != nil && TabStripPiece.stands(place, data: edited ? data : nil)
        let tree = ready ? manager.tree(at: place) : nil
        let host = tree.map { _ in manager.host(at: place, project: model.selectedProjectID, window: window) }
        let pieces = tree.map { Self.pieces($0, host: host, ownFile: !edited) } ?? Self.nativePieces
        let extra = TabStripPiece.extras(tree)
        // An edited copy's gap is held to the strip's look; Coral's own keeps its own.
        let gap = tree.map { edited ? min($0.gap, Self.trustedSpace) : $0.gap } ?? Self.spacing
        return HStack(spacing: gap) {
            ForEach(pieces) { piece in
                self.piece(piece, items: items, selected: selected, compact: compact, away: away, extra: extra)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tabs")
        .modifier(TabStripPieceShowing(active: piece != nil, place: place, data: data, project: model.selectedProjectID, window: window))
    }

    /// The most room an edited copy may put between the strip's pieces or beside one (P4.6 c review): enough to space
    /// them, never enough to push the tabs or "N more" out of the row.
    static let trustedSpace: CGFloat = 12
    /// The most room what a file adds after a tab's title takes (P4.6 c review): the title keeps the rest.
    static let extraMost: CGFloat = 64

    /// One piece of the row, by what it is.
    struct Piece: Identifiable {
        /// The native row's own ids for the strip's pieces, so the file's row is the same views.
        let id: String
        let block: TabStripPiece.Block
        var padding = SwiftUI.EdgeInsets()
        /// What the file's press runs; nil runs Coral's own click (the native row, or a button the file gave none).
        var press: (() -> Void)?
    }

    /// The native row: the project, Overview, the hairline and the tabs, "N more", put away (PA5: what is put away
    /// waits at the strip's end, still running), and + with 4 more before it.
    static let nativePieces: [Piece] = [
        Piece(id: "project", block: .button(.project)), Piece(id: "home", block: .button(.home)), Piece(id: "tabs", block: .tabs),
        Piece(id: "more", block: .button(.more)), Piece(id: "away", block: .button(.away)),
        Piece(id: "new", block: .button(.new), padding: SwiftUI.EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 0)),
    ]

    /// A file's row as pieces (`TabStripPiece.complete` has held it to the strip's own blocks, each once): each by its
    /// native id, with its padding and the press it gave it. `ownFile` false (the person's edited copy): every button
    /// runs Coral's own click, whatever the file says it presses, and its padding is held to `trustedSpace` beside a
    /// piece and none above or below it.
    static func pieces(_ tree: PartNode, host: PartHost?, ownFile: Bool = true) -> [Piece] {
        func padding(_ node: PartNode) -> SwiftUI.EdgeInsets {
            let given = node.padding
            guard !ownFile else { return given }
            return SwiftUI.EdgeInsets(top: 0, leading: min(given.leading, trustedSpace), bottom: 0, trailing: min(given.trailing, trustedSpace))
        }
        return tree.children.compactMap { node in
            switch TabStripPiece.block(node) {
            case .tabs?:
                return Piece(id: "tabs", block: .tabs, padding: padding(node))
            case .button(let kind)?:
                let signal = ownFile ? node.signal("onPress") : nil
                return Piece(id: kind.rawValue, block: .button(kind), padding: padding(node),
                             press: signal.map { signal in { host?.activate(signal, .press) } })
            case nil:
                return nil
            }
        }
    }

    @ViewBuilder
    private func piece(_ piece: Piece, items: [Item], selected: String?, compact: Bool, away: [TabItem], extra: [String: String]) -> some View {
        switch piece.block {
        case .tabs:
            StripTabsBlock(tabs: { tabs(items, selected: selected, compact: compact, extra: extra) })
                .modifier(StripPadding(insets: piece.padding))
        case .button(let kind):
            button(kind, away: away, run: piece.press)
                .modifier(StripPadding(insets: piece.padding))
        }
    }

    /// One of the strip's buttons as the native row draws it, with what it shows and whether its list is open read
    /// from the window now. `run`: the press the file gave it; nil runs Coral's own.
    @ViewBuilder
    private func button(_ kind: TabStripPiece.Press, away: [TabItem], run: (() -> Void)? = nil) -> some View {
        let click = run ?? { kind.run(actions: actions, ui: ui) }
        switch kind {
        case .project:
            if let project = model.selectedProject {
                StripButtonBlock(kind: .project(project), pressed: ui.topMenu == .switcher, action: click)
                    .modifier(AnchorRecorder(menu: .switcher, ui: ui))
            }
        case .home:
            StripButtonBlock(kind: .home(selected: ui.homeShown || model.selectedTabID == nil), action: click)
        case .more:
            if !ui.stripHidden.isEmpty {
                StripButtonBlock(kind: .more(Self.moreRows(hidden: ui.stripHidden, model: model)), pressed: ui.topMenu == .moreTabs,
                                 action: click)
                    .modifier(AnchorRecorder(menu: .moreTabs, ui: ui))
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .trailing)))
            }
        case .away:
            if !away.isEmpty {
                StripButtonBlock(kind: .away(away, snoozed: away.count { model.isSnoozed($0.id) }), pressed: ui.topMenu == .putAway, action: click)
                    .modifier(AnchorRecorder(menu: .putAway, ui: ui))
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .trailing)))
            }
        case .new:
            StripButtonBlock(kind: .new, action: click)
        }
    }

    // MARK: The tabs

    /// Split tabs (T1.2): one pill behind a pair's two tabs, as Chrome's tab strip joins them. Each tab draws its half;
    /// the left half reaches across the gap to the right tab.
    @ViewBuilder
    private func pairPill(_ id: String) -> some View {
        if let pair = model.split(of: id) {
            let first = pair.left == id
            UnevenRoundedRectangle(topLeadingRadius: first ? 10 : 0, bottomLeadingRadius: first ? 10 : 0,
                                   bottomTrailingRadius: first ? 0 : 10, topTrailingRadius: first ? 0 : 10)
                .fill(Theme.splitPair)
                .padding(.trailing, first ? -Self.spacing : 0)
                .padding(.vertical, -2)
                .transition(.opacity)
                .accessibilityHidden(true)
        }
    }

    /// `extra`: what a file says after each tab's title, by tab id (`TabStripPiece.extras`), already cut.
    private func tabs(_ items: [Item], selected: String?, compact: Bool, extra: [String: String] = [:]) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: Self.spacing) {
                    ForEach(items) { item in
                        switch item {
                        case .tab(let tab, let group):
                            StripTab(tab: tab, group: group, selected: tab.id == selected, extra: extra[tab.id],
                                     width: tab.id == selected || !compact ? Self.tabWidth : Self.compactWidth,
                                     actions: actions, ui: ui, marks: marks, selection: selection,
                                     morph: !reduceMotion,
                                     menu: { [menus] frame in menus.popTabMenu(for: tab.id, under: frame) })
                                .background { pairPill(tab.id) }
                                .id(item.id)
                                .transition(tabTransition)
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: {
                                    tabMoved(tab.id, $0)
                                }
                        case .group(let group, let tabs, let collapsed):
                            GroupLabel(group: group, tabs: tabs, collapsed: collapsed, actions: actions, ui: ui)
                                .id(item.id)
                                .transition(.opacity)
                                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
                                    labelWidths[group.id] = $0
                                }
                        }
                    }
                }
                .padding(.vertical, 3)
                .animation(reduceMotion ? nil : Self.slide, value: items.map(\.id))
                .animation(reduceMotion || !settled ? nil : Self.slide, value: compact)
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .coordinateSpace(.named(Self.space))
            .mask { fadeMask }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                viewport = width
                recount()
                if !settled, width > 0 { DispatchQueue.main.async { settled = true } }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { ui.stripRowsViewport = $0 }
            .onChange(of: selected, initial: true) { _, id in
                guard let id else { return }
                // A tab out of sight ("N more") comes to the middle; one at an edge just comes in.
                let anchor: UnitPoint? = ui.stripHidden.contains(id) ? .center : nil
                // Next turn, so a tab that only now comes in (its group opened) is there to scroll to.
                DispatchQueue.main.async {
                    withAnimation(reduceMotion ? nil : Motion.standard) {
                        proxy.scrollTo(Item.tabID(id), anchor: anchor)
                    }
                }
            }
            // The tab or group being renamed comes into sight with its field.
            .onChange(of: model.renamingTabID) { _, id in
                guard let id else { return }
                DispatchQueue.main.async {
                    withAnimation(reduceMotion ? nil : Motion.standard) {
                        proxy.scrollTo(Item.tabID(id), anchor: .center)
                    }
                }
            }
            .onChange(of: model.renamingGroupID) { _, id in
                guard let id else { return }
                withAnimation(reduceMotion ? nil : Motion.standard) { proxy.scrollTo("group-\(id)", anchor: .center) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var tabTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(x: -12))
    }

    /// The fade at each edge with more beyond it.
    private var fadeMask: some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [Theme.mask.opacity(overflow.leading ? 0 : 1), Theme.mask], startPoint: .leading,
                           endPoint: .trailing)
                .frame(width: Self.fadeWidth)
            Theme.mask
            LinearGradient(colors: [Theme.mask, Theme.mask.opacity(overflow.trailing ? 0 : 1)], startPoint: .leading,
                           endPoint: .trailing)
                .frame(width: Self.fadeWidth)
        }
        .animation(Motion.hover, value: overflow)
    }

    private func tabMoved(_ id: String, _ frame: CGRect) {
        frames.tabs[id] = frame
        recount()
    }

    /// What is out of sight now: "N more" and the edge fades follow it.
    private func recount() {
        let order = Self.items(project: model.selectedProjectID, model: model).compactMap(\.tabID)
        let next = Self.overflow(frames: frames.tabs, order: order, viewport: viewport)
        if next != overflow { overflow = next }
        if next.hidden != ui.stripHidden { ui.stripHidden = next.hidden }
    }

    // MARK: Pure parts (tested)

    /// One stop on the strip.
    enum Item: Identifiable, Equatable {
        case tab(TabItem, group: TabGroup?)
        case group(TabGroup, tabs: [TabItem], collapsed: Bool)

        var id: String {
            switch self {
            case .tab(let tab, _): Self.tabID(tab.id)
            case .group(let group, _, _): "group-\(group.id)"
            }
        }

        var tabID: String? {
            if case .tab(let tab, _) = self { tab.id } else { nil }
        }

        static func tabID(_ id: String) -> String { "tab-\(id)" }
    }

    /// The open project's stops in sidebar order: its loose tabs, then each group's label and, unless it is
    /// folded, its tabs. Put-away tabs aren't on the strip (PA5), nor a group they all are in.
    static func items(project: String, model: any WorkspaceReading) -> [Item] {
        var out = model.shown(model.looseTabs(in: project)).map { Item.tab($0, group: nil) }
        for group in model.groups(in: project) {
            let all = model.tabs(inGroup: group.id)
            let tabs = model.shown(all)
            if tabs.isEmpty && !all.isEmpty { continue }
            let collapsed = model.isCollapsed(group.id)
            out.append(.group(group, tabs: tabs, collapsed: collapsed))
            if !collapsed { out += tabs.map { Item.tab($0, group: group) } }
        }
        return out
    }

    /// Whether the tabs must shrink to 112 pt: their full widths, the labels and the gaps don't fit.
    static func compact(items: [Item], labelWidths: [String: CGFloat], viewport: CGFloat) -> Bool {
        guard viewport > 0 else { return false }
        var width = CGFloat(max(items.count - 1, 0)) * spacing
        for item in items {
            switch item {
            case .tab: width += tabWidth
            case .group(let group, _, _): width += labelWidths[group.id] ?? 0
            }
        }
        return width > viewport
    }

    struct Overflow: Equatable {
        /// Tabs out of sight, in strip order.
        var hidden: [String] = []
        /// More to scroll to on each side.
        var leading = false
        var trailing = false
    }

    /// A tab is out of sight when less than half of it shows in the scroll area, or it sits under the fade at
    /// an edge with more beyond it. `frames` are in the scroll area's space.
    static func overflow(frames: [String: CGRect], order: [String], viewport: CGFloat) -> Overflow {
        guard viewport > 0 else { return Overflow() }
        let known = order.compactMap { id in frames[id].map { (id, $0) } }
        var out = Overflow()
        out.leading = known.contains { $0.1.minX < -0.5 }
        out.trailing = known.contains { $0.1.maxX > viewport + 0.5 }
        let low: CGFloat = out.leading ? fadeWidth / 2 : 0
        let high: CGFloat = out.trailing ? viewport - fadeWidth / 2 : viewport
        out.hidden = known.filter { _, frame in
            let shown = min(frame.maxX, high) - max(frame.minX, low)
            return frame.width > 0 && shown < frame.width / 2
        }.map(\.0)
        return out
    }

    /// "N more"'s rows: the hidden tabs, those that need you first, each kind in strip order.
    static func moreRows(hidden: [String], model: any WorkspaceReading) -> [TabItem] {
        let tabs = hidden.compactMap { id in model.tabs.first { $0.id == id } }
        return tabs.filter { $0.status == .needsYou } + tabs.filter { $0.status != .needsYou }
    }

    /// Frames as the strip scrolls: kept out of view state, so a scroll doesn't redraw the strip.
    final class FrameBox {
        var tabs: [String: CGRect] = [:]
    }
}

/// A piece's padding from the file, and no padding view at all where it has none, as the native row draws it.
private struct StripPadding: ViewModifier {
    let insets: SwiftUI.EdgeInsets

    func body(content: Content) -> some View {
        if insets == SwiftUI.EdgeInsets() { content } else { content.padding(insets) }
    }
}

// MARK: - Pieces

/// One tab on the strip: its mark with the status ring, the title, and the time while it's full width. A line
/// in its group's color runs under it. The open tab sits on the canvas color with a hairline.
private struct StripTab: View {
    let tab: TabItem
    let group: TabGroup?
    let selected: Bool
    /// What the person's edited strip says after the title (`extra`, P4.6 c): a branch, say. Already cut and scrubbed.
    var extra: String? = nil
    let width: CGFloat
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    let marks: Namespace.ID
    let selection: Namespace.ID
    let morph: Bool
    /// Opens the tab menu under ⋯ (T2.12).
    let menu: (CGRect) -> Void

    @State private var hovering = false
    @State private var draft = ""
    @FocusState private var editing: Bool

    private var renaming: Bool { model.renamingTabID == tab.id }
    private var hasKeys: Bool { selected && ui.listKeys == .tabs && !ui.homeShown && ui.menuTabID != tab.id }
    private var narrow: Bool { width < TabStrip.tabWidth }
    /// ⋯ and × (T2.12, Figma HV4, HV6): under the pointer and while the tab's menu shows; a narrow tab has × only.
    private var showsControls: Bool { (hovering || ui.menuTabID == tab.id) && !renaming && !ui.sidebarDrag.isActive }

    /// The least room what a file adds after the title keeps: its own width when that is less than 40 points.
    private static func extraLeast(_ text: String) -> CGFloat {
        let width = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width
        return min(ceil(width), 40)
    }

    /// Renaming, the tab grows to fit the whole name (Figma HV7), so you never edit half a title; it settles back after.
    private var shownWidth: CGFloat {
        guard renaming else { return width }
        let text = (draft as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12.5, weight: .medium)]).width
        // The mark, the gaps and room for the caret.
        return min(max(width, ceil(text) + 60), 360)
    }

    var body: some View {
        HStack(spacing: 8) {
            AgentMark(kind: tab.kind, status: tab.status, background: tab.inBackground, size: 22)
                .matched("mark-\(tab.id)", in: marks, enabled: morph)
                // A narrow tab has no room for a mod's mark (I3): its state's dot, at the corner.
                .overlay(alignment: .bottomTrailing) { if width < TabStrip.tabWidth { TabMarkDot(tab: tab.id).offset(x: 2, y: 2) } }
            HStack(spacing: 6) {
                // The title first: what a file adds gives way before it.
                title
                    .layoutPriority(1)
                // Not while the name is typed (the field takes the room), and not on a narrow tab.
                if let extra, !renaming, !narrow {
                    Text(extra)
                        .font(TypeScale.small)
                        .foregroundStyle(Theme.chromeTertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        // Never less than a few letters of it (its own width when that is less), never more than a
                        // short word: the title keeps the rest, first.
                        .frame(minWidth: Self.extraLeast(extra), maxWidth: TabStrip.extraMost, alignment: .leading)
                        .clipped()
                        .contentTransition(.opacity)
                        .transition(.opacity)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if showsControls {
                // The time and a mod's mark step aside: nothing sits under the buttons.
                TabHoverButtons(more: narrow ? nil : menu, close: { actions.perform(.tabClose(tab.id)) }, side: 18,
                                menuOpen: ui.menuTabID == tab.id)
                    .transition(.opacity)
            } else {
                if !narrow { TabMarkView(tab: tab.id) }
                if let time = tab.time, !narrow {
                    Text(time)
                        .font(TypeScale.small)
                        .foregroundStyle(Theme.chromeTertiary)
                        .contentTransition(.numericText())
                        .transition(.opacity)
                }
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, showsControls ? 6 : 10)
        .frame(width: shownWidth, height: TabStrip.tabHeight)
        .animation(TabStrip.slide, value: renaming)
        .opacity(tab.handedOffTo == nil ? 1 : 0.55)
        .background { background }
        .overlay(alignment: .bottom) {
            if let group {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Theme.groupLine(group.tint))
                    .frame(height: 2)
                    .padding(.horizontal, 8)
            }
        }
        .overlay {
            if ui.menuTabID == tab.id {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Theme.textSecondary, lineWidth: 1.5)
                    .transition(.opacity)
            }
        }
        .overlay { KeysRing(shown: hasKeys, cornerRadius: 8) }
        .overlay { DropGlow().opacity(ui.sidebarDrag.glowingTab == tab.id ? 1 : 0) }
        .opacity(ui.launchFlight?.tab?.id == tab.id ? 0 : 1)
        .contentShape(.rect(cornerRadius: 8))
        // A double-click renames (T2.12, Figma HV7), beside the single click so opening never waits.
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            guard !renaming else { return }
            actions.perform(.tabRename(tab.id))
        })
        .onTapGesture { open() }
        .onHover { inside in
            withAnimation(Motion.hover) { hovering = inside }
            // About and Last, with the branch the strip has no room for (Figma HV6).
            if !renaming { ui.rowHover(tab.id, inside) }
        }
        .anchorPreference(key: RowAnchorKey.self, value: .bounds) { [tab.id: $0] }
        // Drag onto a group's label to move it there (T2.5 builds the full drag and saves it).
        .draggable(tab.id) {
            AgentMark(kind: tab.kind, status: tab.status, background: tab.inBackground, size: 22)
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
            ui.setRowFrame(tab.id, $0, from: .strip)
        }
        .onDisappear { ui.setRowFrame(tab.id, nil, from: .strip) }
        .accessibilityElement(children: renaming ? .contain : .ignore)
        .accessibilityLabel(accessibilityLabel)
        // What a file adds is never part of the tab's name or state: it is read after them, as the value.
        .accessibilityValue(narrow ? "" : extra ?? "")
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityHint(tab.status == .needsYou ? "Needs you. Press Return to answer." : "")
        .accessibilityAction { open() }
        .accessibilityAction(named: "Rename") { actions.perform(.tabRename(tab.id)) }
        .accessibilityAction(named: "Close tab") { actions.perform(.tabClose(tab.id)) }
    }

    /// "Search p95 under 200 ms, Claude 1, needs you for 4 minutes, on search-p95": name, agent, state, how long and
    /// the branch.
    private var accessibilityLabel: String {
        let state = tab.isAgent ? tab.status.sectionTitle.lowercased() : tab.detail
        let timed = [state, tab.spokenTime].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        return [tab.title, tab.agentName, group.map { "in \($0.name)" }, timed.isEmpty ? nil : timed,
                tab.branch.isEmpty ? nil : "on \(tab.branch)"]
            .compactMap { $0 }.joined(separator: ", ")
    }

    private func open() {
        guard !renaming else { return }
        ui.closeOverlays(refocus: false)
        ui.hideCard()
        ui.hideHome()
        actions.perform(.tabFocus(tab.id))
        if model.ask(for: tab.id) != nil {
            ui.giveKeysToPicker(of: tab, model: model)
        } else {
            ui.focusTerminal()
            ui.takeListKeys(.tabs)
        }
    }

    @ViewBuilder
    private var title: some View {
        if renaming {
            TextField("Tab name", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .focused($editing)
                .onAppear {
                    draft = tab.title
                    DispatchQueue.main.async { editing = true }
                }
                .onSubmit {
                    actions.renameTab(tab.id, to: draft)
                    ui.focusTerminal()
                }
                .onExitCommand {
                    actions.cancelRename()
                    ui.focusTerminal()
                }
                .onChange(of: editing) { _, now in
                    // While the name is typed, ↵, Esc and the arrows are the field's, not the strip's.
                    if now { ui.releaseListKeys() }
                    // Clicking away keeps what was typed, as Finder does.
                    if !now && model.renamingTabID == tab.id { actions.renameTab(tab.id, to: draft) }
                }
        } else {
            Text(tab.title)
                .font(.system(size: 12.5, weight: selected ? .medium : .regular))
                .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .contentTransition(.opacity)
        }
    }

    @ViewBuilder
    private var background: some View {
        if selected {
            RoundedRectangle(cornerRadius: 8)
                .fill(Theme.canvas)
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.1), lineWidth: 1))
                .matchedGeometryEffect(id: "selection", in: selection)
        } else if hovering {
            RoundedRectangle(cornerRadius: 8)
                .fill(Theme.overlay(0.04))
                .transition(.opacity)
        }
    }
}

/// A group's label: its dot and name on a wash of its color. Folded, it adds the count and one dot per tab
/// doing something. A click folds or opens it; a tab dropped on it moves into the group.
private struct GroupLabel: View {
    let group: TabGroup
    let tabs: [TabItem]
    let collapsed: Bool
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI

    @State private var targeted = false
    @State private var hovering = false
    @State private var draft = ""
    @FocusState private var editing: Bool

    private var renaming: Bool { model.renamingGroupID == group.id }

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(group.tint.rgb.map { Color(rgb: $0) } ?? Theme.neutralDot)
                .frame(width: 7, height: 7)
            name
            if collapsed {
                Text("\(tabs.count)")
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textSecondary)
                    .contentTransition(.numericText())
                    .transition(.opacity)
                ForEach(tabs.filter { $0.status != .idle }) { tab in
                    Circle()
                        .fill(Theme.statusColor(tab.status))
                        .frame(width: 5, height: 5)
                        .transition(.scale.combined(with: .opacity))
                }
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 9)
        .padding(.vertical, 4)
        .background(Theme.groupWash(group.tint), in: .rect(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(targeted ? Theme.coral : hovering ? Theme.hairline(0.14) : .clear, lineWidth: 1.5)
        }
        .animation(Motion.hover, value: targeted)
        .animation(Motion.status, value: collapsed)
        .contentShape(.rect(cornerRadius: 7))
        .onTapGesture { toggle() }
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .dropDestination(for: String.self) { ids, _ in
            var moved = false
            for id in ids where model.tabs.contains(where: { $0.id == id }) {
                moved = actions.moveTab(id, toGroup: group.id, announce: .canvas) || moved
            }
            return moved
        } isTargeted: { targeted = $0 }
        .contextMenu {
            Button(collapsed ? "Open group" : "Fold group") { toggle() }
            Button("Rename group…") { actions.perform(.groupRename(group.id)) }
            Divider()
            Button("Ungroup") { actions.perform(.groupUngroup(group.id, announce: .canvas)) }
            Button(tabs.count == 1 ? "Close 1 tab…" : "Close \(tabs.count) tabs…") { actions.perform(.groupClose(group.id)) }
        }
        .tip(collapsed ? "Open \(group.name)" : "Fold \(group.name)")
        .accessibilityElement(children: renaming ? .contain : .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint(collapsed ? "Show its tabs" : "Hide its tabs")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { toggle() }
    }

    /// "Release 2.0, 2 tabs, folded, 1 needs you".
    private var accessibilityLabel: String {
        let needs = tabs.count { $0.status == .needsYou }
        return [group.name, "\(tabs.count) tabs", collapsed ? "folded" : nil, needs > 0 ? "\(needs) needs you" : nil]
            .compactMap { $0 }.joined(separator: ", ")
    }

    private func toggle() {
        guard !renaming else { return }
        ui.closeOverlays(refocus: false)
        actions.perform(.groupToggle(group.id))
    }

    @ViewBuilder
    private var name: some View {
        if renaming {
            TextField("Group name", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .frame(width: 110)
                .focused($editing)
                .onAppear {
                    draft = group.name
                    DispatchQueue.main.async { editing = true }
                }
                .onSubmit {
                    actions.renameGroup(group.id, to: draft)
                    ui.focusTerminal()
                }
                .onExitCommand {
                    actions.cancelGroupRename()
                    ui.focusTerminal()
                }
                .onChange(of: editing) { _, now in
                    if !now && model.renamingGroupID == group.id { actions.renameGroup(group.id, to: draft) }
                }
        } else {
            Text(group.name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .fixedSize()
        }
    }
}

// MARK: - The strip's dropdowns

/// Every project, to switch to (Figma H3): from the strip's project chip, or the bar's sidebar button on top.
/// Each row says what needs you there in words, and its ⌃ key.
struct ProjectsMenu: View {
    let menu: WorkspaceUI.TopMenu
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    let maxHeight: CGFloat

    var body: some View {
        // Home has no row: its Terminals show in All.
        let projects = model.listedProjects
        CappedList(maxHeight: max(maxHeight - 16, 120),
                   target: projects.isEmpty ? nil : projects[min(max(ui.topMenuSelection, 0), projects.count - 1)].id) {
            ForEach(Array(projects.enumerated()), id: \.element.id) { index, project in
                let needs = model.needsCount(project.id)
                let line = [needs > 0 ? "\(needs) needs you" : nil, index < 9 ? "⌃\(index + 1)" : nil]
                    .compactMap { $0 }.joined(separator: " · ")
                MenuRow(index: index, ui: ui) {
                    TopBar.open(project.id, in: menu, actions: actions, ui: ui)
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
                                    .foregroundStyle(needs > 0 ? AnyShapeStyle(Theme.needsText)
                                        : AnyShapeStyle(Theme.textTertiary))
                                    .lineLimit(1)
                                    .contentTransition(.opacity)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                .id(project.id)
                .accessibilityAddTraits(project.id == model.selectedProjectID ? .isSelected : [])
            }
        }
    }
}

/// "N more"'s list (Figma H2): the hidden tabs, those that need you first on an amber wash with the words.
struct MoreTabsMenu: View {
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    let maxHeight: CGFloat

    var body: some View {
        let rows = TabStrip.moreRows(hidden: ui.stripHidden, model: model)
        CappedList(maxHeight: max(maxHeight - 16, 120),
                   target: rows.isEmpty ? nil : rows[min(max(ui.topMenuSelection, 0), rows.count - 1)].id) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, tab in
                MenuRow(index: index, ui: ui) {
                    TopBar.open(tab.id, in: .moreTabs, actions: actions, ui: ui)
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
                .background {
                    if tab.status == .needsYou {
                        RoundedRectangle(cornerRadius: 8).fill(Theme.needsPill.opacity(0.6))
                    }
                }
                .id(tab.id)
                .transition(.opacity)
            }
        }
    }
}
