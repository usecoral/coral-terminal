import SwiftUI

/// The title row: the top bar's center line, shared by the traffic lights and the bar's buttons. In window
/// points from the top-left.
@MainActor
enum TitleRow {
    /// The row's center: half the top bar.
    static let centerY = TopBar.height / 2
    /// The close button's left edge.
    static let lightsLeft: CGFloat = 16
}

/// The look of the layout the window draws (L7, docs/36 §10.9): every color of Coral's that has a name reads it from
/// the environment. It is read again when a theme or a font of the folder changes, when a font was loaded, and when a
/// layout that only showed is kept; and the fonts the layout brings stay loaded while the window is there.
private struct WindowLook: ViewModifier {
    let ui: WorkspaceUI

    private struct Inputs: Equatable {
        var themes: Int
        var fonts: Int
        var held: Bool
        /// The theme the person picked or is trying in ⌘K, and whether they picked a font.
        var picked: LayoutLook.ThemeChoice?
        var ownFont: Bool
    }

    func body(content: Content) -> some View {
        let fonts = ui.lookFontAsk
        content
            .environment(\.look, ui.shownLook)
            .onChange(of: Inputs(themes: LookThemes.shared.looks, fonts: LookFonts.shared.changes, held: ui.layoutPreviewHoldsViews,
                                 picked: ui.shownTheme, ownFont: TerminalSettings.shared.terminalFont != nil), initial: true) {
                ui.refreshLook()
            }
            .task(id: LookFonts.Wanted(ask: fonts, looks: LookThemes.shared.looks, retries: LookFonts.shared.retries)) {
                await LookFonts.shared.hold(fonts, for: ObjectIdentifier(ui), in: ui.yoursLayout.folder)
            }
            .onDisappear {
                LookFonts.shared.release(ObjectIdentifier(ui))
                LookThemes.shared.say(nil, by: ObjectIdentifier(ui), in: ui.yoursLayout.folder)
            }
    }
}

/// What the window does as a rename begins and ends: the field takes the keyboard, and a folded sidebar comes out
/// for it. Its own modifier, so the window's body stays one the compiler reads.
private struct RenameWatch: ViewModifier {
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI

    func body(content: Content) -> some View {
        content
            // Renaming needs the row's title: a folded sidebar comes out for it and folds again after.
            .onChange(of: model.renamingTabID) { _, id in
                // A tab's name is typed in its sidebar row or its tab on the strip. A look whose way to switch is the
                // strip's chip, square or marks (L5) has neither: the rename ends, as a group's does with no header.
                if id != nil, !ui.showsTabNames {
                    actions.cancelRename()
                    return
                }
                began(id != nil)
            }
            // So does a group's name (a new group made from a menu while the sidebar is folded, U.5). A new group
            // of a project not on screen (the toast's Move menu) keeps its first name: its header isn't there to
            // edit it, and a rename left open would never end.
            .onChange(of: model.renamingGroupID) { _, id in
                if let id, model.group(id)?.projectID != model.selectedProjectID {
                    actions.cancelGroupRename()
                    return
                }
                began(id != nil)
            }
            // A project's name (R.8) too: the current one's header, or its Projects row when the layout has no header.
            // With neither in the layout there's nowhere to type it.
            .onChange(of: model.renamingProjectID) { _, id in
                let sidebar = ui.layout.sidebar
                if id != nil, !ui.layout.columns.contains(.sidebar)
                    || !(sidebar.contains(.projectHeader) || sidebar.contains(.projects)) {
                    actions.cancelProjectRename()
                    return
                }
                began(id != nil)
            }
    }

    /// The title's field takes the keyboard: an open search box steps aside for it.
    private func began(_ renaming: Bool) {
        if renaming {
            ui.closeSearch(refocus: false)
            ui.releaseListKeys()
        }
        ui.peekForRename(renaming)
    }
}

/// The whole window (v2 look): the top bar across the top, then the layout's columns (F.3; Coral's own puts the
/// sidebar or its agent rail on the window chrome, then the canvas and the inspector as inset cards). The bar's
/// dropdowns, the search box and the hover card float above them all. No divider lines: spacing separates.
struct WorkspaceView: View {
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    let store: SurfaceStore
    let menus: TabMenus
    let starter: TabStarter

    /// Each tab's mark, shared by the sidebar's rows and the rail's squares so it travels between them.
    @Namespace private var marks
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The open real agent tab's context, read with This turn (R.2).
    @State private var context: (tab: String, reading: ContextUse.Reading)?
    /// The window's width as last laid out: what a side that was given a width gives way to (L4).
    @State private var windowWidth: CGFloat = 0

    static let gap: CGFloat = 8
    static let inspectorWidth: CGFloat = 248

    /// HO4's link in the inspector: Hand off on the open tab, when it can (T5.14).
    private func handOff(_ tab: TabItem?) -> (() -> Void)? {
        guard let tab, let handoffs = starter.handoffs, handoffs.canHandOff(tab) else { return nil }
        return { handoffs.request(tab) }
    }

    var body: some View {
        // The Connections page takes the canvas like Overview: the inspector steps aside for both.
        let homeShown = self.homeShown
        let inspectorOpen = self.inspectorOpen
        // A ZStack rather than a VStack, so a click outside an open dropdown lands on the catcher while the
        // bar, drawn above it, keeps its own clicks (its button toggles the dropdown closed).
        ZStack(alignment: .top) {
            if ui.layout.isLists {
                columns(homeShown: homeShown, inspectorOpen: inspectorOpen)
                    .padding(.top, ui.columnsTop)
                // The lines beside the sidebar and the inspector, which drag (L4): where the tree's own rules put them.
                GeometryReader { proxy in
                    LayoutLines(frames: layoutFrames(in: proxy.size, inspectorOpen: inspectorOpen), ui: ui,
                                measures: measures(inspectorOpen: inspectorOpen), size: proxy.size)
                }
                catcher
                // Above the catcher like the bar: its clicks land, and each closes what is open itself.
                if !ui.layout.tabbar.isEmpty {
                    LayoutTabBar(elements: ui.layout.tabbar, actions: actions, ui: ui, menus: menus, marks: marks)
                        .padding(.top, TopBar.height)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -10)))
                }
                TopBar(actions: actions, ui: ui)
                    .frame(height: TopBar.height)
            } else {
                // Any other tree (P4.2 L2, Figma T1, T2, P5): every piece at the frame the tree gives it.
                GeometryReader { proxy in
                    let frames = layoutFrames(in: proxy.size, inspectorOpen: inspectorOpen)
                    // A closed inspector keeps the width it opens to and slides out at it, and a sidebar that folds
                    // keeps its own while it fades: each as wide as the tree has it when it is there, with everything
                    // else of the window as it is now.
                    let wide = ui.sidebarWide ? frames
                        : LayoutFrames(ui.layout.root, size: proxy.size, measures: measures(inspectorOpen: inspectorOpen, sidebarWide: true))
                    let open = inspectorOpen ? frames : layoutFrames(in: proxy.size, inspectorOpen: true)
                    ZStack(alignment: .topLeading) {
                        cards(frames, homeShown: homeShown, inspectorOpen: inspectorOpen,
                              sidebarWidth: wide[.sidebar].flatMap { $0.width > 0 ? $0.width : nil } ?? Sidebar.width,
                              inspectorWidth: open[.inspector].flatMap { $0.width > 0 ? $0.width : nil } ?? Self.inspectorWidth)
                        LayoutLines(frames: frames, ui: ui, measures: measures(inspectorOpen: inspectorOpen), size: proxy.size)
                        catcher
                        bars(frames)
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                    // Where a press moves the window (P8.11), for the window's own press handling.
                    .onChange(of: frames, initial: true) { _, shown in ui.shownFrames = shown }
                    .onDisappear { ui.shownFrames = nil }
                }
            }
        }
        // A layout swapped under Reduce Motion fades out and back in (`WorkspaceUI.setLayout`).
        .opacity(ui.layoutOpacity)
        .background(ui.glassChrome ? Theme.chromeGlassTint : Theme.chrome)
        .environment(\.onGlass, ui.glassChrome)
        // Mods floating over the tree's nodes (L10), each over its node: under the ⌘N composer, so a mod never lies
        // over Coral's own field (docs/36 §11.2), and under the person's P4.1 panels.
        .overlay { floats(inspectorOpen: inspectorOpen) }
        // The ⌘N composer over the canvas and inspector: above the canvas, under the bar's dropdowns, the
        // search box and the flying copy.
        .overlay {
            GeometryReader { proxy in
                composer(in: proxy.size, inspectorOpen: inspectorOpen)
            }
        }
        // The person's floating panels (P4.1): above the columns and the composer, under Coral's own search box and
        // dropdowns, so no panel ever covers Needs you or a search.
        // K10: while a mod's start fills the composer, Coral's surface is above every mod's: the panels step away.
        .overlay {
            GeometryReader { proxy in
                LayoutFloating(elements: ui.layout.floating, actions: actions, ui: ui, window: proxy.size)
            }
            .opacity(ui.composerHoldsOffer ? 0 : 1)
            .allowsHitTesting(!ui.composerHoldsOffer)
            .animation(Motion.hover, value: ui.composerHoldsOffer)
        }
        // The bar's own items where a tree places them as blocks (L5): above the person's floating panels, as Coral's
        // bar is clear of them, so no panel ever covers needs you, search or the way to switch wherever a layout
        // puts them. Above the click catcher too: their clicks land, and each closes what is open itself.
        .overlay { pieces(inspectorOpen: inspectorOpen) }
        .overlay { GeometryReader { proxy in searchPanel(in: proxy); commandsLayer(in: proxy) } }
        .overlayPreferenceValue(TopMenuAnchorKey.self) { anchors in
            GeometryReader { proxy in topMenuCard(anchors, in: proxy) }
        }
        .overlayPreferenceValue(RowAnchorKey.self) { anchors in
            GeometryReader { proxy in hoverCard(anchors, in: proxy) }
        }
        .overlay {
            GeometryReader { proxy in
                if let flight = ui.launchFlight {
                    LaunchGhost(flight: flight, origin: proxy.frame(in: .global).origin)
                }
            }
            .allowsHitTesting(false)
        }
        // Make it yours (P3.3): pick mode's outlines, the request box and the skill offer, over everything above but
        // under the trust layer. None of them dims anything.
        .modifier(YoursLayers(ui: ui, actions: actions))
        // Peek (K3+): another tab's terminal over the canvas, under the trust layer, so it never covers an ask.
        .overlay { PeekLayer(ui: ui, actions: actions, store: store) }
        // A view of the person's own being carried (D16): the places it can go, lit, and the view under the pointer.
        .overlay {
            GeometryReader { proxy in
                let frames = layoutFrames(in: proxy.size, inspectorOpen: inspectorOpen)
                YoursDropLayer(ui: ui, window: proxy.size, canvas: frames[.canvas] ?? CGRect(origin: .zero, size: proxy.size),
                               bar: frames[.topBar]?.origin ?? .zero, strip: frames[.statusBar])
            }
        }
        .overlay { TipLayer(center: ui.tips) }
        // A layout's menu on a terminal (L11): over everything of the layout, under the trust layer, so no menu
        // covers an ask. An ask coming up, another tab or another layout closes it.
        .modifier(TerminalMenuOverlay(ui: ui, closes: menuCloses))
        // The trust layer shows no look (L7): its cards are Coral's own colors, whatever the layout says.
        // The first run covers the window under it, in Coral's own colours too.
        .overlay { topLayers }
        .environment(\.tips, ui.tips)
        .modifier(WindowLook(ui: ui))
        // Tips outside an open dropdown or the search box would land on it, and under the trust layer's dim
        // nobody could read them: they wait until it closes.
        .onChange(of: tipsBlocked, initial: true) { _, open in
            ui.tips.blocked = open
        }
        // A mod's tips and wheel also wait while any tab has an ask waiting (K6).
        .onChange(of: tipsBlocked || model.tabs.contains { model.ask(for: $0.id) != nil }, initial: true) { _, held in
            ui.tips.modsBlocked = held
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
            ui.windowWidthChanged($0)
            windowWidth = $0
        }
        .onChange(of: model.tabs.map(\.id)) { _, ids in store.keepOnly(Set(ids)) }
        // The open tab's changes follow its folder while it shows (R.3): a write there reads them again.
        .task(id: model.selectedTab.flatMap { tab in ui.changesFolder(tab).map { tab.id + "\u{0}" + $0 } }) {
            guard let tab = model.selectedTab else { return }
            await ui.followChanges(of: tab)
        }
        .onChange(of: model.selectedTabID) {
            // Another tab opened on the canvas: one Show here moved into a block goes back to following the rules.
            ui.movedToBlock = nil
            ui.hideCard()
            ui.endPick()
            ui.askFollowsTab()
            // Another tab opened from the sidebar: the composer goes, the tab takes the keyboard. A start's own
            // tab (the composer lifted) lands first.
            if ui.composerShown, !ui.composerLifted { ui.hideComposer() }
        }
        .modifier(RenameWatch(actions: actions, ui: ui))
        // A view that is a block of the tree runs a copy for each block while the layout holds it (L3).
        // None while a layout that was never kept only shows behind the list (L9): its views stay off.
        .onChange(of: ui.heldBlockPlaces, initial: true) { _, held in PartsManager.shared.holdBlocks(held, for: ObjectIdentifier(ui)) }
        .onDisappear { PartsManager.shared.holdBlocks([:], for: ObjectIdentifier(ui)) }
        // All lives in the sidebar's list: a layout without one shows the open project instead.
        .onChange(of: ui.listsTabs, initial: true) { _, listed in
            actions.setAllAvailable(listed)
        }
        // Switching projects mid-rename takes the header away too.
        .onChange(of: model.selectedProjectID) { _, project in
            if let id = model.renamingGroupID, model.group(id)?.projectID != project { actions.cancelGroupRename() }
            ui.projectChanged()
            ui.endPick()
            ui.askFollowsTab()
            if ui.composerShown, !ui.composerLifted { ui.hideComposer() }
        }
        .ignoresSafeArea()
    }

    /// The mods floating over the tree's nodes (L10), each over its node.
    @ViewBuilder
    private func floats(inspectorOpen: Bool) -> some View {
        if !ui.layout.isLists, !ui.layoutPreviewHoldsViews, !ui.layout.root.floats.isEmpty {
            GeometryReader { proxy in
                LayoutFloats(frames: layoutFrames(in: proxy.size, inspectorOpen: inspectorOpen), ui: ui, actions: actions)
            }
            .opacity(ui.layoutOpacity)
        }
    }

    /// The bar's own items where a tree places them as blocks (L5), each at its frame.
    @ViewBuilder
    private func pieces(inspectorOpen: Bool) -> some View {
        if !ui.layout.isLists {
            GeometryReader { proxy in
                ZStack(alignment: .topLeading) {
                    LayoutPieces(frames: layoutFrames(in: proxy.size, inspectorOpen: inspectorOpen), window: proxy.size,
                                 actions: actions, ui: ui, menus: menus, marks: marks)
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            }
            .opacity(ui.layoutOpacity)
        }
    }

    /// What closes a layout's menu when it changes: the open tab and its face, an ask on any tab, the layout drawn,
    /// Home, Connections or a mod's tab coming over the canvas.
    private var menuCloses: [String] {
        [model.selectedTabID ?? "", ui.face(for: model.selectedTab).rawValue, ui.layout.name,
         String(model.tabs.filter { model.ask(for: $0.id) != nil }.count),
         "\(ui.homeShown) \(ui.connectionsShown) \(ui.yoursTab ?? "")"]
    }

    /// Whether something is open that a tip would land on or sit unread under: a dropdown, the search box, the list
    /// of layouts, one of the trust layer's sheets.
    private var tipsBlocked: Bool {
        ui.topMenu != nil || ui.searchShown || ui.onboarding != nil || starter.closing != nil || ui.hooksAsk != nil || ui.layoutList != nil
            || ui.layoutAsk != nil || ui.shareAsk != nil || ui.galleryAsk != nil || ui.herdrAsk != nil || ModConsent.shared.asking(in: ObjectIdentifier(ui)) != nil
            || ModActionAsks.shared.asking(in: AnyHashable(ObjectIdentifier(ui))) != nil
    }

    /// What takes a click outside an open dropdown or the search box, and closes it.
    @ViewBuilder
    private var catcher: some View {
        if ui.topMenu != nil || ui.searchShown {
            Color.clear
                .contentShape(.rect)
                .onTapGesture {
                    // A view of the person's own had the keyboard under its chip: it goes back to the tab.
                    let yours = ui.yoursMenu != nil
                    ui.closeTopMenu()
                    ui.closeSearch()
                    if yours { ui.focusTerminal() }
                }
                .accessibilityHidden(true)
        }
    }

    /// A tree's cards and its status strip, each at its frame (`LayoutFrames`).
    @ViewBuilder
    private func cards(_ frames: LayoutFrames, homeShown: Bool, inspectorOpen: Bool, sidebarWidth: CGFloat,
                       inspectorWidth: CGFloat) -> some View {
        // What the nodes paint (L6), under everything: no paint is over a piece. A layout that only shows behind the
        // list and was never kept has its pictures held, as its views are.
        LayoutPaintLayer(frames: frames, pictures: !ui.layoutPreviewHoldsViews, glass: ui.glassChrome)
        // The lines rows and columns draw between their children (L4), in the room between them.
        ForEach(Array(frames.dividers.enumerated()), id: \.offset) { _, divider in
            Rectangle()
                .fill(divider.line.color.color)
                .frame(width: divider.rect.width, height: divider.rect.height)
                .offset(x: divider.rect.minX, y: divider.rect.minY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        // Over paint Coral's own pieces draw their faint words in the stronger set, as over glass.
        let painted = frames.painted(gap: Self.gap)
        // The person's views that are blocks (L3), first: whatever a file says, Coral's own pieces are drawn over them.
        ForEach(frames.blocks, id: \.place) { block in
            Group {
                if ui.layoutPreviewHoldsViews {
                    YoursBlockHeld(block: block)
                } else {
                    YoursBlock(block: block, ui: ui, actions: actions)
                }
            }
            .offset(x: block.frame.minX, y: block.frame.minY)
            .transition(.opacity)
        }
        // A stack's plain strip of tabs (K6): Coral's own, over the views.
        ForEach(frames.strips, id: \.stack) { strip in
            LayoutStackTabs(strip: strip) { child in ui.changeLayout(.select(stack: strip.stack, child: child)) }
                .offset(x: strip.frame.minX, y: strip.frame.minY)
                .transition(.opacity)
        }
        if let frame = frames[.sidebar] {
            sidebarColumn(width: frame.width, wide: sidebarWidth)
                .frame(width: frame.width, height: frame.height, alignment: .topLeading)
                .offset(x: frame.minX, y: frame.minY)
                .transition(reduceMotion ? .opacity : .opacity.combined(
                    with: .move(edge: ui.layout.sidebarLeads ? .leading : .trailing)))
                .environment(\.onGlass, ui.glassChrome || painted.contains(.sidebar))
        }
        if let frame = frames[.canvas] {
            MainPane(actions: actions, ui: ui, store: store, menus: menus, starter: starter, frames: frames)
                .frame(width: frame.width, height: frame.height)
                .offset(x: frame.minX, y: frame.minY)
        }
        // Blocks that hold a tab apart from the open one (L12), each at its frame, as the canvas is drawn.
        let holding = ui.holding(frames, model: model)
        // The window's keys read it (an ask card's in a block), and a tab that leaves a block takes the keyboard with
        // it back to the canvas.
        let cardless = Set(frames.shownHolders.filter { !HeldTab.drawsCard($0.frame.size) }.compactMap { holder -> String? in
            if case .tab(let id)? = holding.shows[holder.key] { id } else { nil }
        })
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: holding, initial: true) { old, new in
                ui.blockHolding = new
                // A Show here no block holds any more (another pick, another layout, a pair) is over: it never
                // moves the open tab later without a click.
                if let moved = ui.movedToBlock, new.lent != moved { ui.movedToBlock = nil }
                let gone = old.heldTabs.subtracting(new.heldTabs)
                if !gone.isEmpty { ui.blockTabsChanged?(gone) }
            }
            .onChange(of: cardless, initial: true) { ui.cardlessHeld = $1 }
            .accessibilityHidden(true)
        ForEach(frames.shownHolders, id: \.key) { holder in
            HeldTab(holder: holder, shows: holding.shows[holder.key] ?? .nothing, actions: actions, ui: ui, store: store,
                    menus: menus, starter: starter)
                .offset(x: holder.frame.minX, y: holder.frame.minY)
                .transition(.opacity)
        }
        if let frame = frames[.inspector] {
            // It closes to no width, as in a row; the tree gives it its place, its height and the width it opens to.
            inspector(lead: 0, width: inspectorWidth, homeShown: homeShown, inspectorOpen: inspectorOpen)
                .frame(height: frame.height, alignment: .top)
                .offset(x: frame.minX, y: frame.minY)
        }
        if let frame = frames[.statusBar], frame.height > 0 {
            // The strip brings the gap above it.
            LayoutStrip(elements: ui.layout.statusbar, actions: actions, ui: ui)
                .frame(width: frame.width)
                .offset(x: frame.minX, y: frame.minY - Self.gap)
                .environment(\.onGlass, ui.glassChrome || painted.contains(.statusBar))
        }
    }

    /// A tree's tab strip and bar, above the catcher: their clicks land, and each closes what is open itself.
    @ViewBuilder
    private func bars(_ frames: LayoutFrames) -> some View {
        let painted = frames.painted(gap: Self.gap)
        if let frame = frames[.tabBar], frame.height > 0 {
            // The strip keeps the gap on either side of it.
            LayoutTabBar(elements: ui.layout.tabbar, actions: actions, ui: ui, menus: menus, marks: marks)
                .frame(width: frame.width + 2 * Self.gap)
                .offset(x: frame.minX - Self.gap, y: frame.minY)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -10)))
                .environment(\.onGlass, ui.glassChrome || painted.contains(.tabBar))
        }
        if let frame = frames[.topBar] {
            // The window buttons are over the bar only where it reaches into their corner.
            TopBar(actions: actions, ui: ui, leadingRoom: TopBar.leadingRoom(for: frame))
                .frame(width: frame.width, height: TopBar.height)
                .offset(x: frame.minX, y: frame.minY)
                .environment(\.onGlass, ui.glassChrome || painted.contains(.topBar))
        }
    }

    /// The layout's columns under the bar, then its status strip. The bar's height is the gap above the cards.
    private func columns(homeShown: Bool, inspectorOpen: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                let order = ui.layout.columns
                let open = order.map { $0 != .inspector || inspectorOpen }
                // Solved once a pass, for both.
                let widths = listsWidths
                ForEach(Array(order.enumerated()), id: \.element) { i, element in
                    column(element, lead: LayoutColumns.lead(i, open: open, gap: Self.gap), widths: widths, homeShown: homeShown,
                           inspectorOpen: inspectorOpen)
                }
            }
            LayoutStrip(elements: ui.layout.statusbar, actions: actions, ui: ui)
        }
        .padding(.horizontal, Self.gap)
        .padding(.bottom, Self.gap)
    }

    @ViewBuilder
    private func column(_ element: LayoutElement, lead: CGFloat, widths: (sidebar: CGFloat, inspector: CGFloat), homeShown: Bool,
                        inspectorOpen: Bool) -> some View {
        switch element {
        case .sidebar:
            sidebarColumn(width: ui.sidebarWide ? widths.sidebar : AgentRail.width, wide: widths.sidebar)
                .padding(.leading, lead)
                // Tabs on top (T2.8): the sidebar folds away toward its edge while its marks fly up to the strip.
                .transition(reduceMotion ? .opacity : .opacity.combined(
                    with: .move(edge: ui.layout.sidebarLeads ? .leading : .trailing)))
        case .canvas:
            MainPane(actions: actions, ui: ui, store: store, menus: menus, starter: starter)
                .padding(.leading, lead)
                .frame(maxWidth: .infinity)
        case .inspector:
            inspector(lead: lead, width: widths.inspector, homeShown: homeShown, inspectorOpen: inspectorOpen)
        default:
            EmptyView()
        }
    }

    /// The chat session behind a real agent tab's This turn; nil for a shell or a tab with sample inspector data.
    private func turnSession(_ tab: TabItem?) -> ChatSession? {
        guard let tab, tab.isAgent, model.inspector(for: tab.id) == nil else { return nil }
        return ui.chats.session(for: tab, in: model.tabs)
    }

    private func thisTurn(_ tab: TabItem?) -> (Date) -> [TabInspector.Row] {
        guard let tab, let session = turnSession(tab) else { return { _ in [] } }
        let working = tab.status == .working
        return { now in
            ThisTurn.rows(session.items.map(\.entry), working: working, partial: session.hasOlder, now: now)
        }
    }

    /// The right pane. It keeps its width and slides out under its neighbor's edge, fading.
    private func inspector(lead: CGFloat, width: CGFloat, homeShown: Bool, inspectorOpen: Bool) -> some View {
        Inspector(inspector: model.inspector(for: model.selectedTabID), canReach: canReach,
                  checking: model.selectedProject.map { ui.connections.phase(for: $0.path) == .checking } ?? false,
                  seeAll: { if let id = model.selectedTabID { ui.showConnections(agent: id) } },
                  openItem: { ui.showConnectionDetail($0, clearAgent: true) },
                  handOff: handOff(model.selectedTab),
                  thisTurn: inspectorOpen && !homeShown ? thisTurn(model.selectedTab) : { _ in [] },
                  ticking: model.selectedTab?.status == .working,
                  context: context.flatMap { $0.tab == model.selectedTabID ? $0.reading : nil },
                  changes: inspectorOpen && !homeShown ? ui.changeRows(for: model.selectedTab) : [],
                  openChange: { path in
                      if let tab = model.selectedTab { ui.openChange(path, for: tab) }
                      // The pane's keys (J, K, N, P) need the keyboard, which the composer or terminal holds.
                      NSApp.keyWindow?.makeFirstResponder(nil)
                  },
                  images: model.selectedTabID.map { InspectorImages(ui: ui, tab: $0, onScreen: inspectorOpen && !homeShown) },
                  servers: model.selectedTabID.map(model.serverItems(for:)) ?? [],
                  started: model.selectedTabID.map { id in
                      StartedRows.chips(of: id, in: model.tabs) { StartedPR.shared.number(for: $0) }
                  } ?? [],
                  serverAction: { server in
                      actions.perform(server.stopped ? .serverStart(server.id) : .serverStop(server.id))
                  },
                  serverPreview: { server in actions.perform(.serverPreview(server.id)) })
            .frame(width: width)
            .padding(.leading, lead)
            .opacity(ui.inspector.opaque && !homeShown ? 1 : 0)
            .frame(width: inspectorOpen ? width + lead : 0, alignment: .leading)
            .clipped()
            .allowsHitTesting(ui.inspectorShown && !homeShown)
            // This turn reads the agent's file every 2 s while the inspector shows it, as Chat does (R.2).
            .task(id: inspectorOpen && !homeShown ? turnSession(model.selectedTab)?.tabID : nil) {
                guard inspectorOpen, !homeShown, let session = turnSession(model.selectedTab) else { return }
                let id = session.tabID
                // The reader ends a turn only once the agent stops: the session must know, as Chat tells it.
                let kind = model.selectedTab?.kind ?? .shell
                var read: (file: URL, stamp: ContextUse.Stamp)?
                var fromFile: ContextUse.Reading?
                var claude = ContextUse.ClaudeShare()
                @MainActor func check() async {
                    session.setWorking(model.tabs.first { $0.id == id }?.status == .working)
                    await session.refreshIfChanged()
                    // A tab switch cancels this task; a read finishing late must not touch the next tab's meter.
                    guard !Task.isCancelled, model.selectedTabID == id else { return }
                    // Read again only when the file moved on; a value found stays until a newer one replaces it.
                    if let file = session.file, let stamp = ContextUse.stamp(file),
                       read?.file != file || read?.stamp != stamp {
                        let found = await ContextUse.read(file, kind: kind)
                        guard !Task.isCancelled, model.selectedTabID == id else { return }
                        // Another session in the tab (/clear): nothing of the last one's stays.
                        if read?.file != file { fromFile = nil }
                        read = (file, stamp)
                        if let found { fromFile = found }
                    }
                    guard var reading = fromFile else {
                        if context?.tab == id { withAnimation(Motion.status) { context = nil } }
                        return
                    }
                    if kind == .claudeCode {
                        reading.used = claude.next(file: read?.file, tokens: reading.tokens, screen: ui.contextOnScreen(id))
                    }
                    guard context?.tab != id || context?.reading != reading else { return }
                    withAnimation(Motion.status) { context = (id, reading) }
                }
                await check()
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled else { break }
                    await check()
                }
            }
            // The open project is checked once its inspector shows, when the user allows it.
            .task(id: inspectorOpen ? checkKey : nil) {
                guard let path = model.selectedProject?.path, inspectorOpen else { return }
                let store = ui.connections
                if store.mayCheck, store.report(for: path) == nil { store.check(path) }
            }
    }

    /// Where each piece of the layout sits, for a tree's own drawing and for what floats over the window. For the
    /// window an `api: 1` file means these are the frames its stacks give (`LayoutFramesTests`).
    private func layoutFrames(in size: CGSize, inspectorOpen: Bool) -> LayoutFrames {
        LayoutFrames(ui.layout.root, size: size, measures: measures(inspectorOpen: inspectorOpen))
    }

    /// The window's own measures as it is now: what a tree is solved with, and a line dragged is held by. The
    /// sidebar's and the inspector's are Coral's own widths: a block that says points has those (`LayoutFrames`).
    private func measures(inspectorOpen: Bool, sidebarWide: Bool? = nil) -> LayoutFrames.Measures {
        let layout = ui.layout, wide = sidebarWide ?? ui.sidebarWide
        return .init(
            gap: Self.gap, bar: TopBar.height, tabBar: layout.tabbar.isEmpty ? 0 : TabStrip.height,
            statusBar: layout.statusbar.isEmpty ? 0 : LayoutStrip.height(layout.statusbar),
            sidebar: wide ? Sidebar.width : AgentRail.width, inspector: inspectorOpen ? Self.inspectorWidth : 0,
            windowButtons: !ui.fullScreen, sidebarWide: wide)
    }

    /// The Connections page takes the canvas like Overview: the inspector steps aside for both.
    private var homeShown: Bool { ui.homeShown || ui.connectionsShown || model.selectedTab == nil }
    private var inspectorOpen: Bool { ui.inspector.open && !homeShown }

    /// What the open tab can reach, from its project's last check; nil before one.
    private var canReach: [ConnectionItem]? {
        guard let tab = model.selectedTab, let project = model.selectedProject,
              let report = ui.connections.report(for: project.path) else { return nil }
        return report.items.filter { $0.reachable(by: tab) }
    }

    /// Changes when the open project, the user's yes or the report's presence does: the inspector's check
    /// runs again then.
    private var checkKey: String? {
        model.selectedProject.map { "\($0.path)|\(ui.connections.mayCheck)|\(canReach == nil)" }
    }

    /// The sidebar, or the rail when folded. Titles fade out first while each mark travels to its square.
    /// `width`: the column's, as it is now. `wide`: the sidebar's own when it is not folded, which it keeps while it
    /// fades out over the rail.
    private func sidebarColumn(width: CGFloat, wide: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            if ui.sidebarShown {
                Sidebar(actions: actions, ui: ui, menus: menus, starter: starter, marks: marks, width: wide)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .opacity.animation(Motion.standard.delay(0.08)),
                        removal: .opacity.animation(.easeOut(duration: 0.12))))
            } else {
                AgentRail(actions: actions, ui: ui, menus: menus, marks: marks)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .opacity.animation(Motion.standard.delay(0.06)),
                        removal: .opacity.animation(.easeOut(duration: 0.12))))
            }
        }
        .frame(width: width, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .clipped()
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { ui.sidebarFrame = $0 }
    }

    /// The sidebar's width while it is wide and the inspector's while it is open, in the window an `api: 1` file
    /// means: Coral's own, or what was dragged or said (L4) as far as this window's width lets it be, by the rules
    /// the tree's own frames follow. Each as it is when it shows, whatever shows now.
    private var listsWidths: (sidebar: CGFloat, inspector: CGFloat) {
        let root = ui.layout.root
        // Coral's own widths need no solving.
        guard root.sideWidth(of: .sidebar) != nil || root.sideWidth(of: .inspector) != nil else {
            return (ui.sidebarWidth, ui.inspectorWidth)
        }
        // Before the first layout says how wide the window is, as for the smallest one: never the bare wishes,
        // which could leave the terminal a sliver for a pass and its shell told so.
        let size = CGSize(width: max(windowWidth, LayoutRoom.smallest.width), height: 10_000)
        let inspectorOpen = self.inspectorOpen
        let wide = LayoutFrames(root, size: size, measures: measures(inspectorOpen: inspectorOpen, sidebarWide: true))[.sidebar]?.width
        let open = LayoutFrames(root, size: size, measures: measures(inspectorOpen: true))[.inspector]?.width
        return (wide.flatMap { $0 > 0 ? $0 : nil } ?? ui.sidebarWidth, open.flatMap { $0 > 0 ? $0 : nil } ?? ui.inspectorWidth)
    }

    /// The floating composer (B1) over the canvas and the inspector, which the window's geometry places.
    private func composer(in size: CGSize, inspectorOpen: Bool) -> some View {
        let columns = layoutFrames(in: size, inspectorOpen: inspectorOpen)
        // No block of the open tab on screen (P8.11): the composer opens over the window's middle.
        let canvas = columns[.canvas] ?? CGRect(origin: .zero, size: size).insetBy(dx: size.width / 6, dy: size.height / 6)
        let covered = columns.canvasAndInspector ?? canvas
        return ZStack {
            QuickComposer(actions: actions, ui: ui, menus: menus, starter: starter, canvas: canvas, covered: covered)
            // MS3.5: a mission's plan in the reading pane, over this window when it holds the lead.
            missionPlan
        }
    }

    @ViewBuilder
    private var missionPlan: some View {
        #if MISSIONS
        MissionPlanLayer(tabs: Set(model.tabs.map(\.id)))
        #endif
    }

    /// The first run (`OnboardingFlow`) while it shows, the rating card, and the trust layer over them: an ask or a
    /// consent card that comes up during the first run is never hidden under it. The 🥰 rain falls over all of it.
    private var topLayers: some View {
        ZStack {
            if let flow = ui.onboarding {
                OnboardingLayer(flow: flow)
                    .transition(.opacity)
            }
            // The "Rate Coral Terminal" card (Figma RV1 to RV4): top right under the bar, under the trust layer, so no
            // ask is ever covered.
            RatingLayer(ui: ui)
            trustLayer
            // 🥰 over everything while it falls (RV3a); it never takes a click.
            RatingRainLayer(ui: ui)
        }
        .environment(\.look, nil)
    }

    /// The trust layer on top of everything (docs/36 §11): only it dims the window.
    private var trustLayer: some View {
        GeometryReader { proxy in
            TrustWindowLayer(starter: starter, ui: ui,
                             covered: layoutFrames(in: proxy.size, inspectorOpen: inspectorOpen).canvasAndInspector
                                 ?? .zero,
                             size: proxy.size)
        }
    }

    /// The open dropdown, 4pt under the bar, its right edge on its button's and kept 8pt inside the window. From one
    /// of the bar's items that a tree places elsewhere (L5) it opens where the room is: over a button in the window's
    /// lower half, beside one in a rail (`TopBar.menuPlace`).
    @ViewBuilder
    private func topMenuCard(_ anchors: [WorkspaceUI.TopMenu: Anchor<CGRect>], in proxy: GeometryProxy) -> some View {
        if let menu = ui.topMenu {
            // A list whose button is not on screen (⌘0 in a look with no button for it) opens at the window's top
            // middle, never nowhere: an open list takes the keys.
            let button = anchors[menu].map { proxy[$0] } ?? ui.topMenuAnchors[menu]
                ?? CGRect(x: proxy.size.width / 2 - 14, y: 8, width: 28, height: 28)
            let width = TopBar.menuWidth(menu, in: ui.layout)
            let railed = ui.layout.isLists ? false : TopBar.piece(of: menu).map {
                layoutFrames(in: proxy.size, inspectorOpen: inspectorOpen).railed.contains($0)
            } ?? false
            let place = TopBar.menuPlace(anchor: button, width: width, window: proxy.size, railed: railed)
            // The corner of the card nearest its button, where it grows from, in the card's unmoved frame: a transition
            // works on the whole view, frame and offset too, so a corner of that frame would sit at the window's left.
            // The card's top (or, rising, its bottom) is at `place.y`; its sides at `place.x` and `place.x + width`.
            let corner = CGPoint(x: place.x + (place.leads ? 0 : width), y: place.y)
            TopMenuCard(menu: menu, actions: actions, ui: ui, maxHeight: place.maxHeight)
                .environment(\.tipInOverlay, true)
                .fixedSize(horizontal: false, vertical: true)
                // A card that rises keeps its bottom edge where its button is, whatever its rows come to.
                .frame(height: place.rises ? max(place.y, 0) : nil, alignment: .bottom)
                .offset(x: place.x, y: place.rises ? 0 : place.y)
                .transition(reduceMotion ? .opacity : .opacity
                    .combined(with: .modifier(active: GrowFrom(point: corner, scale: 0.97),
                                              identity: GrowFrom(point: corner, scale: 1)))
                    .combined(with: .offset(x: place.beside ? (place.leads ? -4 : 4) : 0,
                                            y: place.beside ? 0 : place.rises ? 4 : -4)))
                .id(menu)
        }
    }

    /// The search box, its top where the bar's field's is and centered on the window like it, so the field
    /// reads as growing into it.
    @ViewBuilder
    private func searchPanel(in proxy: GeometryProxy) -> some View {
        if ui.searchShown {
            // Over the bar, which a tree may put over the work area only (Figma T1): the field grows into the box.
            let bar = ui.layout.isLists ? nil : layoutFrames(in: proxy.size, inspectorOpen: inspectorOpen)[.topBar]
            SearchPanel(actions: actions, ui: ui, menus: menus, windowWidth: bar?.width ?? proxy.size.width,
                        maxHeight: min(SearchPanel.maxHeight, proxy.size.height - SearchPanel.top - 8))
                .environment(\.tipInOverlay, true)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, SearchPanel.top)
                .frame(maxWidth: bar?.width ?? .infinity, alignment: .top)
                .offset(x: bar?.minX ?? 0)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
        }
    }

    /// Saved commands over the window (T2.14): the Run box and the offer to save a line.
    private func commandsLayer(in proxy: GeometryProxy) -> some View {
        ZStack(alignment: .bottom) {
            runPanel(in: proxy)
            commandOfferBar
        }
        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottom)
    }

    /// Run a saved command (⇧⌘R, Figma SC1): where the search box opens, over a dimmed window.
    @ViewBuilder
    private func runPanel(in proxy: GeometryProxy) -> some View {
        if ui.runShown {
            let project = model.selectedProject.flatMap { p in !model.isHome(p.id) && p.folder != nil ? p : nil }
            ZStack(alignment: .top) {
                // A click outside closes it, as with the search box: nothing dims.
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture { ui.closeRun() }
                    .transition(.opacity)
                RunPanel(ui: ui, project: project?.folder, projectName: project?.name ?? "Home",
                         windowWidth: proxy.size.width, maxHeight: min(480, proxy.size.height - 120),
                         tabs: model.tabs.filter { $0.kind == .shell }.map(\.id)) { row, here in
                    ui.runPick?(row, here)
                }
                .padding(.top, 72)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    /// The offer to save a line run 3 times in a week (Figma SC4), over the tab it ran in.
    @ViewBuilder
    private var commandOfferBar: some View {
        if let offer = ui.commandOffer, offer.tab == model.selectedTabID {
            CommandOfferBar(text: offer.text, count: offer.count) {
                ui.commandOffer = nil
                ui.openCommands?(nil, offer.text)
            } notNow: {
                SavedCommandsStore.shared.notNow(offer.text, project: offer.project)
                withAnimation(Motion.standard) { ui.commandOffer = nil }
            } neverAgain: {
                SavedCommandsStore.shared.neverOffer()
            }
            .padding(.bottom, 28)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 10)))
        }
    }

    @ViewBuilder
    private func hoverCard(_ anchors: [String: Anchor<CGRect>], in proxy: GeometryProxy) -> some View {
        if let id = ui.hoverCardTabID, let anchor = anchors[id], let tab = model.tabs.first(where: { $0.id == id }) {
            let row = proxy[anchor]
            // From the sidebar's (or rail's) edge toward the canvas, over it; top a little above the row's, never
            // over the top bar. A mark of the tab strip's column form (L5) opens it from that block's edge, toward
            // the window's middle.
            let frames = layoutFrames(in: proxy.size, inspectorOpen: inspectorOpen)
            let strip = ui.layout.isLists ? nil : frames[.tabStrip].flatMap { $0.contains(CGPoint(x: row.midX, y: row.midY)) ? $0 : nil }
            let sidebar = strip ?? frames[.sidebar] ?? .zero
            // The strip across the top (T2.12, Figma HV6): under the tab, from its left edge, kept in the window.
            // The built-in Tabs on top is a lists layout: its strip has no frame here, so a wide, short row in its tab
            // bar is a strip tab (the rail's squares and the sidebar's rows aren't).
            let under = strip.map { $0.width > $0.height * 3 }
                ?? (ui.layout.isLists && ui.layout.tabbar.contains(.tabStrip) && row.height <= TabStrip.height
                    && row.width > row.height * 2)
            let leads = under || (strip.map { $0.midX < proxy.size.width / 2 } ?? ui.layout.sidebarLeads)
            let x = under ? min(max(row.minX, 6), max(proxy.size.width - 346, 6)) : sidebar.maxX + 6
            let y = under ? row.maxY + 6 : min(max(row.minY - 10, TopBar.height), proxy.size.height - 220)
            HoverCard(tab: tab, project: model.projects.first { $0.id == tab.projectID },
                      story: ui.stories.stories[tab.id],
                      started: StartedRows.hover(tab, tabs: model.tabs, seen: StartedLog.shared.seen[tab.id],
                                                 remembered: StartedLog.shared.leadNames[tab.id], now: Date()),
                      ask: model.ask(for: tab.id)?.content.summary,
                      changes: ui.changes(for: tab)?.session.sets[.thisTurn],
                      stoppable: Set(model.serverItems(for: tab.id).filter { !$0.stopped }.compactMap(\.portNumber)),
                      stop: { actions.perform(.serverStop("\(tab.id):\($0)")) },
                      openLeft: { ui.openLeft($0, by: tab, actions: actions) }) {
                ui.hideCard()
                ui.hideHome()
                actions.perform(.tabFocus(tab.id))
                ui.focusOpened(tab.id, model: model)
            } rename: {
                ui.hideCard()
                ui.hideHome()
                actions.perform(.tabRename(tab.id))
            }
            .onHover { ui.cardHover($0) }
            .fixedSize()
            .frame(width: leads ? nil : max(sidebar.minX - 6, 0), alignment: .trailing)
            .offset(x: leads ? x : 0, y: y)
            .transition(reduceMotion ? .opacity : .opacity.combined(
                with: .scale(scale: 0.97, anchor: leads ? .topLeading : .topTrailing)))
            .id(id)
        }
    }
}

/// Scales a view around one point of its own space, for a transition: a card that grows out of its button.
private struct GrowFrom: ViewModifier, @MainActor Animatable {
    let point: CGPoint
    var scale: CGFloat

    var animatableData: CGFloat {
        get { scale }
        set { scale = newValue }
    }

    func body(content: Content) -> some View {
        content.transformEffect(CGAffineTransform(translationX: point.x, y: point.y)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -point.x, y: -point.y))
    }
}
