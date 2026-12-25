import AppKit
import SwiftUI

/// The canvas (A1, O1): Overview, the Connections page (C1), or the open tab with its header, its
/// face (Chat or Terminal), the ask card when it waits on you (U.4, in both faces), and the floating bar for
/// that face; the changes pane beside them or over them (U.6). The toast floats at its bottom.
struct MainPane: View {
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    let store: SurfaceStore
    let menus: TabMenus
    let starter: TabStarter
    /// The window's solved tree, where it is drawn from one: what the layout paints behind the canvas (L6) is what a
    /// see-through pane background is measured over (L8).
    var frames: LayoutFrames?
    /// A layout's block that holds one tab apart from the open one (L12): only that tab's page is drawn, by the same
    /// code as the canvas's, so its name row, its face and its ask card are Coral's own.
    var held: Held?

    struct Held: Equatable {
        /// The block's key (`LayoutFrames.Holder.key`).
        var key: String
        var tab: String
        /// Room for the changes chip beside the name and the face switch.
        var wide = false
    }

    @State private var barHeight: CGFloat = 0
    /// The canvas in window points, so a toast can center on the column it belongs to.
    @State private var canvasFrame: CGRect = .zero
    /// The open tab's page height, which caps the ask card's.
    @State private var pageHeight: CGFloat = 760
    /// The left side's width when a drag of a split's gap began (T1.2).
    @State private var gapDragStart: CGFloat?
    /// The side the pointer is on, for a layout's header that shows only then (L8).
    @State private var hoveredSide: PaneSide?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.self) private var environment

    static let radius: CGFloat = 12

    var body: some View {
        if let held {
            heldPage(held)
        } else {
            canvas
        }
    }

    /// A block's tab (L12): its page in a card as the canvas's own, never the keys' unless clicked into. No toast,
    /// no page of the window's: those are the canvas's.
    @ViewBuilder
    private func heldPage(_ held: Held) -> some View {
        if let tab = model.tabs.first(where: { $0.id == held.tab }) {
            tabPage(tab, compact: true, inBlock: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.canvas)
                .clipShape(.rect(cornerRadius: Self.radius))
                .overlay(RoundedRectangle(cornerRadius: Self.radius).strokeBorder(Theme.canvasHairline, lineWidth: 1))
        }
    }

    @ViewBuilder
    private var canvas: some View {
        let tab = model.selectedTab
        let connections = ui.connectionsShown && model.selectedProject != nil
        // The Connections page takes the canvas like the home: no tab bar under a toast.
        // A view of the person's own that is a whole tab (P4.1, Figma P3) takes the canvas like a page.
        let yours = ui.yoursTab
        let home = yours == nil && (ui.homeShown || tab == nil || connections)
        // Two tabs side by side (T1.2): each side draws its own card, so the canvas's own fill and edge fade away.
        let paired = !home && yours == nil && tab.flatMap { model.split(of: $0.id) } != nil
        // A layout that frames a tab on its own too (L8, `lone`): its one side draws its own card the same way.
        let framed = !home && yours == nil && tab != nil ? paneFrame(paired: paired) : nil
        let carded = paired || framed != nil
        // The canvas's own corners give way to a framed side's: sharper ones would be cut to Coral's 12 points.
        let corners = framed?.radius.map { CGFloat($0) } ?? Self.radius
        // A header at a side's foot and the file's line are under the message box: a toast clears them too.
        let foot = framed.map { CGFloat(($0.header?.position == .bottom ? $0.header?.room ?? 0 : 0) + ($0.line ?? 0)) } ?? 0
        VStack(spacing: 0) {
            // A tab shows the Login Items card under its header; every other page at its top.
            if home { loginItemsCard.padding(.top, 12) }
            ZStack {
                if let yours {
                    PartPane(id: yours, data: PartData.snapshot(model, project: model.selectedProjectID, dark: colorScheme == .dark, slot: .tab),
                             tab: nil, project: model.selectedProjectID, ui: ui, onClose: {})
                        .id("yours-\(yours)")
                        .transition(pageTransition)
                } else if connections, let project = model.selectedProject {
                    ZStack {
                        if let detail = ui.connectionsDetail, detail == TerminalSettingsPageModel.pageID {
                            // The terminal settings (T1 to T3): pushed like a permissions page, from C1 or C2d.
                            TerminalSettingsPage(ui: ui)
                                .id("terminal-settings")
                                .transition(pushTransition(front: true))
                                .zIndex(1)
                        } else if let detail = ui.connectionsDetail {
                            PermissionsPage(model: model, ui: ui, project: project, itemID: detail)
                                .id("permissions-\(project.id)-\(detail)")
                                .transition(pushTransition(front: true))
                                .zIndex(1)
                        } else {
                            ConnectionsPage(model: model, ui: ui, project: project)
                                .id("connections-\(project.id)")
                                .transition(pushTransition(front: false))
                        }
                    }
                    .transition(pageTransition)
                } else if home, model.listedProjects.isEmpty {
                    // No project yet (the saved workspace's first launch): the agents' folders to start from.
                    FirstLaunch(actions: actions, ui: ui, starter: starter)
                        .id("first-launch")
                        .transition(pageTransition)
                } else if home, let project = model.selectedProject {
                    ProjectHome(actions: actions, ui: ui, project: project, menus: menus, starter: starter)
                        // All's Overview is one page whichever project is selected under it.
                        .id(model.allShown ? "home-all" : "home-\(project.id)")
                        .transition(pageTransition)
                } else if let tab, ui.holding(frames, model: model).lent == tab.id {
                    // Show here moved it into a layout's block (L12): one tab, one place.
                    LentTabNote(tab: tab, ui: ui)
                        .id("lent-\(tab.id)")
                        .transition(pageTransition)
                } else if let tab {
                    tabArea(tab)
                        .transition(pageTransition)
                }
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.2) : Motion.standard, value: HostStop.shared.phase == nil)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas.opacity(carded ? 0 : 1))
        .clipShape(.rect(cornerRadius: corners))
        .overlay(RoundedRectangle(cornerRadius: Self.radius).strokeBorder(Theme.canvasHairline, lineWidth: 1)
            .opacity(carded ? 0 : 1))
        .animation(reduceMotion ? .easeOut(duration: 0.2) : Motion.standard, value: carded)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
            canvasFrame = $0
            setBesideZone(home || yours != nil ? nil : tab?.id)
        }
        .onChange(of: home || yours != nil ? nil : tab?.id) { _, open in setBesideZone(open) }
        // T3.5: the first project is in (first launch's Add, or Open a folder): Coral's hooks are asked about once.
        .onChange(of: model.listedProjects.isEmpty) { was, now in
            if was && !now { ui.askAgentHooksOnce() }
        }
        // A tab dragged from the sidebar over the right half shows beside the open one (T1.2).
        .overlay(alignment: .trailing) {
            if ui.sidebarDrag.dropsBeside {
                BesideDropZone()
                    .frame(width: canvasFrame.width / 2)
                    .transition(.opacity)
            }
        }
        .animation(Motion.hover, value: ui.sidebarDrag.dropsBeside)
        .overlay(alignment: .bottom) { toast(above: home || yours != nil ? 0 : barHeight + foot, home: home) }
        // K3+++ (Figma FD1): the open tab's find bar at the terminal's top right, under its header.
        .overlay(alignment: .topTrailing) {
            if !home, yours == nil, let tab = model.selectedTab, ui.face(for: tab) == .terminal, let find = ui.finds[tab.id] {
                FindBar(state: find,
                        type: { FindBarSteps.type(tab.id, $0, ui: ui, store: store) },
                        step: { FindBarSteps.step(tab.id, back: $0, ui: ui, store: store) },
                        close: { FindBarSteps.close(tab.id, ui: ui, store: store) })
                    .padding(.top, Self.headerRowHeight + Self.headerPadding * 2 + 10)
                    .padding(.trailing, 12)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6)))
            }
        }
        .animation(.easeOut(duration: 0.14),
                   value: model.selectedTab.map { ui.finds[$0.id] != nil } ?? false)
        // K9: a mod's notice, at the top trailing corner under the tab's header, apart from Coral's own toast.
        .overlay(alignment: .topTrailing) {
            ModNoticeLayer(window: AnyHashable(ObjectIdentifier(ui)))
                .padding(.top, home || yours != nil ? 12 : Self.headerRowHeight + Self.headerPadding * 2)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        // A request for the terminal while Chat or the home shows goes to its text box (the search box's Esc,
        // the window becoming key).
        .onChange(of: ui.terminalFocusRequest) {
            // The Connections page has no text box: the page's closing asks again (below).
            guard !ui.connectionsShown, ui.yoursTab == nil else { return }
            if ui.homeShown || model.selectedTab == nil {
                ui.showHome(focus: true)
            } else if ui.face(for: model.selectedTab) == .chat {
                ui.focusComposer()
            }
        }
        // All code belongs to the tab it opened over.
        .onChange(of: model.selectedTabID) { ui.closeAllCode(refocus: false) }
        // However the page closes (Esc, the plug, ⌃Tab, a click on a tab), what shows next takes the keyboard.
        .onChange(of: ui.connectionsShown) { _, shown in
            if !shown { ui.focusTerminal() }
        }
    }

    /// Home and a tab crossfade; the one arriving grows from 0.98.
    private var pageTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.98)), removal: .opacity)
    }

    /// C1 to C2 and back, like a push: C2 slides in from the trailing edge and back out to it, C1 eases a little
    /// to the leading side under it. Reduce Motion: a crossfade.
    private func pushTransition(front: Bool) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        return front ? .move(edge: .trailing).combined(with: .opacity) : .offset(x: -40).combined(with: .opacity)
    }

    // MARK: Tab

    /// `active`: the open side of a split, or a tab on its own; only it takes the keyboard, sizes the toast and shows
    /// All code (T1.2). `compact`: a split side too narrow for every header button keeps the face switch and the changes
    /// chip; All code and Hand off stay on their keys. A side always shows the tab's own face: the window's keys and the
    /// held asks follow that face, so a face shown only here would leave a card answerable but unseen.
    /// `pane`: the layout's frame for this side, when it frames it (L8): its header takes the place of Coral's own row.
    /// `inBlock`: a layout's block holds it (L12): its terminal and message box take the keyboard only when clicked
    /// into, never on the canvas's focus requests, and All code stays the canvas's.
    private func tabPage(_ tab: TabItem, active: Bool = true, compact: Bool = false, pane: SidePane? = nil,
                         inBlock: Bool = false) -> some View {
        let face = ui.face(for: tab)
        let card = ui.askCard(for: tab, in: actions)
        // A secret is never shown: in the Terminal face the agent's own screen asks it.
        // Terminal is the terminal and Chat is chat: the agent's own prompt answers in Terminal, with no card and no
        // bar under it; the card and the message box live in Chat.
        let shown = face == .chat ? card : nil
        // A tab the start card started (T2.4) whose agent Chat can't follow live (T5.1) has its Terminal face only:
        // no switch, no bar under it.
        let launch = model.launches[tab.id]
        let bare = !tab.isAgent || ui.isTerminalOnly(tab.id)
        let bar = !bare && face == .chat
        // The layout's own header, when its view is there to draw one. A view that is missing or never loaded leaves
        // Coral's own row: a layout takes nothing away by naming a header it doesn't bring.
        let held = ui.layoutPreviewHoldsViews
        let said = pane?.frame.header
        // Its copy for this side runs whether or not it has drawn yet (`PaneHeaderFeed`); none of a layout that only
        // shows behind the list and was never kept (L9).
        let place = held ? nil : pane.flatMap { pane in said.map { ui.headerPlace(pane.side, of: $0.view) } }
        let custom = said.flatMap { held || PaneHeader.draws(place) ? $0 : nil }
        let facts = pane.flatMap { pane in
            said.map { said in
                PaneFacts(side: pane.side, paired: pane.paired, open: active, zoomed: model.split(of: tab.id)?.zoomed == true,
                          compact: compact, face: face, switches: !bare, changes: ui.changes(for: tab)?.session.sets[.thisTurn]?.counts,
                          position: said.position)
            }
        }
        // Always in room of its own, never over the tab. One that shows only under the pointer (`"reveal": "hover"`)
        // keeps its room and is drawn while the pointer is on its side; VoiceOver has no pointer to bring, so with
        // it on the header stays.
        let revealed = custom?.reveal != .hover || hoveredSide == pane?.side || voiceOver
        // What Coral itself still says on a side whose row a header took (`paneNotes`).
        let handingOff = tab.isAgent && starter.handoffs?.entry(for: tab.id) != nil
        let notes = custom != nil && !held && PaneNotes(asking: pane?.asking == true, zoomed: facts?.zoomed == true,
                                                        hookless: tab.isAgent && ui.hooklessKinds.contains(tab.kind) && model.launches[tab.id]?.room == nil,
                                                        handingOff: handingOff).any
        // The running app beside the tab (T5.21): its header shares the agent's line (S1).
        let previewHere = custom == nil && ui.previewShown[tab.id] != nil
        // What the terminal's own corners follow: the side's, less the line the file keeps around it.
        let corner = pane?.corner ?? Self.radius
        return VStack(spacing: 0) {
            if let custom, custom.position == .top, let facts {
                paneHeader(custom, tab: tab, facts: facts, held: held, revealed: revealed)
            } else if custom == nil, !previewHere {
                header(tab, face: face, switches: !bare, launched: launch != nil, compact: compact,
                       changes: !inBlock || self.held?.wide == true, inBlock: inBlock)
            }
            if notes { paneNotes(tab, asking: pane?.asking == true, zoomed: facts?.zoomed == true) }
            // Agents start agents (Figma AS5): the tabs this one started, under its header.
            if tab.isAgent, model.tabs.contains(where: { $0.startedBy == tab.id }) {
                StartedStrip(lead: tab, actions: actions, ui: ui)
                    .transition(.opacity)
            }
            loginItemsCard
            // The face and its bar are always the split's one child: opening the changes pane only narrows them.
            ChangesSplit(tab: tab, ui: ui, partData: ui.partShown[tab.id] == nil ? .null
                : PartData.snapshot(model, tab: tab, dark: colorScheme == .dark),
                // S1 (T5.21): with the preview open, the header moves over the chat's column, compact.
                header: previewHere ? AnyView(header(tab, face: face, switches: !bare, launched: launch != nil, compact: true,
                                                     changes: !inBlock || self.held?.wide == true, inBlock: inBlock)) : nil,
                servers: previewHere ? TopBar.serverGroups(model: model, ui: ui).first { $0.project.id == tab.projectID }?.servers ?? [] : []) {
                VStack(spacing: 0) {
                    ZStack {
                        if face == .chat {
                            ChatFace(tab: tab, session: ui.chats.session(for: tab, in: model.tabs), changes: ui.changes(for: tab))
                                // Emails and messages to paste elsewhere are edited in place, each kept with this chat.
                                .environment(\.chatDrafts, ui.chats.draftsKey(for: tab.id).map { chat in
                                    ChatDrafts(session: chat) { ui.showToast(Toast(text: $0)) }
                                })
                                .id(tab.id)
                                // A terminal is made when its pane first draws, and the agent starts in it: with Chat
                                // shown from the start, it is made here.
                                .onChange(of: launch?.state == .starting && launch?.isSample == false && !store.hasEnded(tab.id),
                                          initial: true) { _, needed in
                                    if needed { _ = store.surface(for: tab.id) }
                                }
                                .task(id: tab.id) { await ui.watchTerminalAsk(tab) }
                                .transition(faceTransition(.chat))
                        } else {
                            // The surface stays in the store while Chat shows: switching back never restarts it.
                            VStack(spacing: 0) {
                                if let launch, let failure = launch.failure {
                                    StartBanner(title: "\(launch.kind.displayName) didn't start",
                                                line: failure.line(folderShown: Project.shownPath(launch.workingFolder)),
                                                dismiss: {
                                                    starter.dismissFailure(tab.id)
                                                    ui.focusTerminal()
                                                },
                                                tryAgain: {
                                                    ui.focusTerminal()
                                                    Task { await starter.tryAgain(tab.id) }
                                                },
                                                announce: { ui.announce($0) })
                                        .padding(.horizontal, 16)
                                        .padding(.top, 4)
                                        .padding(.bottom, 10)
                                        .id("banner-\(tab.id)")
                                        .transition(bannerTransition)
                                }
                                // P8.8: a closed-in tab says what holds it, whose recipe it builds, and Add to Coral.
                                if let launch, let room = launch.room, launch.failure == nil {
                                    RoomBanner(room: room, tab: tab.id, ui: ui, closedIn: launch.isClosedIn,
                                               close: { starter.requestClose(tab.id) })
                                        .padding(.horizontal, 16)
                                        .padding(.top, 4)
                                        .padding(.bottom, 10)
                                        .id("room-\(tab.id)")
                                        .transition(bannerTransition)
                                }
                                TerminalPane(tabID: tab.id, store: store, ui: ui,
                                             roundBottom: !bar && shown == nil && custom?.position != .bottom,
                                             // No row of Coral's over it and no strip of the layout's: it reaches the
                                             // side's top corners too.
                                             roundTop: custom?.position == .bottom && !notes && launch?.failure == nil && launch?.room == nil
                                                 && HostStop.shared.phase == nil, corner: corner,
                                             active: active && !inBlock, activate: inBlock ? nil : { open(side: tab.id) })
                                // Talking into this tab's agent (Figma V1.4): the live words wait in a pill over the
                                // terminal's foot; nothing is typed until the key is let go.
                                .overlay(alignment: .bottomLeading) { TalkPillSpot(tabID: tab.id) }
                            }
                            .animation(reduceMotion ? .easeOut(duration: 0.2) : Motion.standard,
                                       value: launch?.failure)
                            .transition(faceTransition(.terminal))
                        }
                    }
                    .frame(maxHeight: .infinity)
                    // Always present (empty for a shell), so its height reads 0 when there is no bar.
                    VStack(spacing: 0) { bottom(tab, face: face, card: shown, bar: bar) }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if active { barHeight = $0 } }
                }
            }
            if let custom, custom.position == .bottom, let facts {
                paneHeader(custom, tab: tab, facts: facts, held: held, revealed: revealed)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if active { pageHeight = $0 } }
        .modifier(PaneHeaderFeed(place: place, project: tab.projectID, data: facts.flatMap { facts in
            said.map { PartData.header(model, tab: tab, dark: colorScheme == .dark, props: $0.view.props, facts: facts) }
        }))
        .onHover { over in
            guard let side = pane?.side, said?.reveal == .hover else { return }
            withAnimation(Motion.hover) { hoveredSide = over ? side : hoveredSide == side ? nil : hoveredSide }
        }
        .overlay(alignment: .top) {
            if active && !inBlock {
                allCode(tab, face: face, top: (custom == nil ? Self.headerRowHeight + Self.headerPadding * 2
                    : custom?.position == .top ? CGFloat(custom?.height ?? 0) : 0) + (notes ? CGFloat(LayoutPaneFrame.notesRoom) : 0))
            }
        }
        // Code blocks, step lines and the file pane act in this tab (T5.4).
        .environment(\.codeActions, codeActions(for: tab))
        .environment(\.allowContext, AllowContext(asks: ui.allowAsks, tab: tab.id, agent: tab.shortName))
        // A sent message's images come from this tab's own (T5.7).
        .environment(\.chatImages, ChatImages(ui: ui, tab: tab.id))
        .environment(\.chatMentions, ChatMentions(grants: ui.chats.mentions, tab: ui.mentionTab,
                                                 open: { [actions] in actions.perform(.tabFocus($0)) }, cancel: ui.cancelMention))
        .environment(\.splitSideActive, active && !inBlock)
    }

    // MARK: Split tabs (T1.2)

    /// The open tab, or the pair it is in: two whole tabs side by side, each its own card (Figma C1). The left side
    /// keeps the place a tab on its own has, so ⌘D narrows it while the new side slides in from the right, and
    /// Separate slides that side back out. ⇧⌘↩ grows the open side over the whole canvas.
    private func tabArea(_ tab: TabItem) -> some View {
        let found = model.split(of: tab.id)
        let pair = found.flatMap { pair -> (split: TabSplit, left: TabItem, right: TabItem)? in
            guard let left = model.tabs.first(where: { $0.id == pair.left }),
                  let right = model.tabs.first(where: { $0.id == pair.right }) else { return nil }
            return (pair, left, right)
        }
        // The room between the two sides: the layout's when it says one (L8), else Coral's own.
        let gap = CGFloat(paneFrame(paired: true)?.gap ?? Double(Self.splitGap))
        // A gap narrower than Coral's own keeps its width to drag by, over the sides' edges.
        let grab = max(gap, Self.splitGap)
        return GeometryReader { geo in
            let full = geo.size.width
            let total = max(full - gap, 1)
            let split = pair.map { Self.leftWidth(share: $0.split.share, total: total) }
            let zoomed = pair?.split.zoomed == true
            let openLeft = pair.map { tab.id == $0.left.id } ?? true
            // Showing one side (⇧⌘↩), the other keeps its width just out of view, so its program is never resized
            // down to nothing; the row slides over to the open side.
            let leftWidth: CGFloat = if let split { zoomed && openLeft ? full : split } else { full }
            HStack(spacing: 0) {
                // The first side is always this same view, so ⌘D narrows it rather than swapping it out.
                side(pair?.left ?? tab, width: leftWidth, open: tab.id, left: true, paired: pair != nil)
                if let pair, let split {
                    let rightWidth = zoomed && !openLeft ? full : total - split
                    SplitGap(share: pair.split.share,
                             moved: { dx in
                                 if gapDragStart == nil { gapDragStart = split }
                                 let width = Self.leftWidth(share: Double(((gapDragStart ?? split) + dx) / total),
                                                            total: total)
                                 actions.setSplitShare(Double(width / total), of: tab.id)
                             },
                             ended: { gapDragStart = nil },
                             step: { actions.setSplitShare(pair.split.share + $0, of: tab.id) })
                        .frame(width: zoomed ? 0 : grab)
                        .padding(.horizontal, zoomed ? 0 : (gap - grab) / 2)
                        .opacity(zoomed ? 0 : 1)
                        .zIndex(1)
                    side(pair.right, width: rightWidth, open: tab.id, left: false, paired: true)
                        .id("second")
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                }
            }
            .frame(width: full, height: geo.size.height, alignment: openLeft ? .leading : .trailing)
            .clipped()
        }
    }

    /// One side of the canvas: its tab's page. In a pair each side is its own card; the open side has a brighter
    /// edge, the other dims, and an agent there that needs you shows an amber edge (C3). A click anywhere on the other
    /// side opens it. A tab on its own draws no card: the canvas is its card, as before splits.
    ///
    /// A layout may frame the sides itself (L8, `pane`): its corners, its background, its line and the line of the
    /// open side, and a view of its own as every side's header. The dim over the side that isn't open and the amber
    /// edge of one that needs the person stay Coral's, over whatever the file says: which side takes the keys and
    /// which one waits are never a file's to hide, and never said by a color alone.
    private func side(_ tab: TabItem, width: CGFloat, open openID: String, left: Bool, paired: Bool) -> some View {
        let active = tab.id == openID
        let asking = paired && !active && tab.status == .needsYou
        // The side ⇧⌘↩ put out of view.
        let hidden = paired && !active && model.split(of: tab.id)?.zoomed == true
        let frame = paneFrame(paired: paired)
        let carded = paired || frame != nil
        let line = PaneLine(frame, open: active, paired: paired, asking: asking)
        // The file's line is inside the side's edge, at its widest whichever side is open: nothing the side holds is
        // under it, and nothing moves when the open side changes. Coral's own lies over the edge, as before.
        let inset = CGFloat(frame?.line ?? 0)
        let radius = min(CGFloat(frame?.radius ?? Double(Self.radius)), max(width, 0) / 2)
        let pane = frame.map {
            SidePane(frame: $0, side: left ? .first : .second, paired: paired, asking: asking, corner: max(0, radius - inset))
        }
        // A tab on its own beside a layout's block (L12) narrows its row too, as a pair's side does.
        let beside = frames?.shownHolders.isEmpty == false
        return tabPage(tab, active: active, compact: (paired || beside) && Double(width) < TabSplit.fullHeaderWidth, pane: pane)
            .padding(inset)
            .overlay { if paired && !active { Theme.splitDim.allowsHitTesting(false).transition(.opacity) } }
            .frame(width: max(width, 0))
            .background { sideBackground(frame?.background).opacity(carded ? 1 : 0) }
            .clipShape(.rect(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius)
                .strokeBorder(line.color, lineWidth: CGFloat(line.width))
                .opacity(carded ? 1 : 0)
                .animation(Motion.hover, value: line))
            .opacity(hidden ? 0 : 1)
            .allowsHitTesting(!hidden)
            // What it holds isn't seen: a mod's send waiting there doesn't count as shown (I3).
            .environment(\.splitSideHidden, hidden)
            .simultaneousGesture(TapGesture().onEnded { if !active { open(side: tab.id) } })
            .accessibilityElement(children: .contain)
            .accessibilityLabel(paired ? "\(left ? "Left" : "Right") side, \(tab.title)\(active ? ", open" : "")" : "")
    }

    /// The layout's frame for a side, when it frames it: every side of a pair, and a tab on its own only when the
    /// file says `lone`.
    private func paneFrame(paired: Bool) -> LayoutPaneFrame? {
        // The tab's block that shows (P8.11: a layout may say it several times, each framed its own way).
        (frames.map(\.canvasPane) ?? ui.layout.paneFrame).flatMap { $0.frames(paired: paired) ? $0 : nil }
    }

    /// What is behind a side's own pieces: Coral's card color, or the layout's `background` with Coral's color back
    /// over it at the least strength that keeps the tab's own words read (`LayoutContrast`, as under the bar in L6).
    @ViewBuilder
    private func sideBackground(_ background: LayoutPaint.Background?) -> some View {
        if let background {
            GeometryReader { geo in
                ZStack {
                    LayoutPaintView(paint: LayoutPaint(background: background), size: geo.size, radius: 0,
                                    pictures: !ui.layoutPreviewHoldsViews)
                    Theme.canvas.opacity(plate(over: background))
                }
            }
        } else {
            Theme.canvas
        }
    }

    /// How much of Coral's card color goes back over a side's `background`.
    private func plate(over background: LayoutPaint.Background) -> Double {
        // As every color of Coral's own decides it (`Theme.contrasted`); the environment's word redraws this when the
        // Mac's setting changes. With Increase Contrast on, no paint stays under a tab's own words.
        _ = contrast
        guard !Theme.contrasted(NSApp.effectiveAppearance) else { return 1 }
        func shade(_ color: Color) -> LayoutContrast.Shade { .init(color, in: environment) }
        // What a see-through color lets show: the window behind the canvas, with whatever the layout paints there.
        let window = ui.glassChrome ? LayoutContrast.Hull.anything.under(shade(Theme.chromeGlassTint)) : LayoutContrast.Hull(shade(Theme.chrome))
        let base = frames.flatMap { frames in
            frames[.canvas].flatMap { LayoutContrast.hull(behind: $0, of: frames.behind { shade($0.color) }, over: window) }
        } ?? window
        let words = [LayoutContrast.Words(shade: shade(Theme.textPrimary), least: LayoutContrast.wordsLeast),
                     .init(shade: shade(Theme.textSecondary), least: LayoutContrast.quietLeast),
                     .init(shade: shade(Theme.textTertiary), least: LayoutContrast.quietLeast),
                     .init(shade: shade(Theme.needsText), least: LayoutContrast.quietLeast)]
        return LayoutPaneFrame.plate(over: background, behind: base, card: shade(Theme.canvas), words: words) { shade($0.color) }
    }

    /// The layout's header on one side, or its empty room while a layout that was never kept only shows (L9).
    @ViewBuilder
    private func paneHeader(_ header: LayoutPaneFrame.Header, tab: TabItem, facts: PaneFacts, held: Bool, revealed: Bool) -> some View {
        if held {
            PaneHeaderHeld(height: CGFloat(header.height))
        } else {
            PaneHeader(header: header, tab: tab, facts: facts, ui: ui, actions: actions, revealed: revealed,
                       handingOff: tab.isAgent && starter.handoffs?.entry(for: tab.id) != nil)
        }
    }

    /// What Coral itself still says on a side whose row a layout's header took, each only while it is so: that the
    /// side's agent needs the person (in words: the amber edge alone is a color, and a file may paint every edge
    /// amber), that its hooks are off, so its asks won't show here, a hand-off under way, with its way to cancel,
    /// and the way back from a pair that shows one side.
    /// The rest of Coral's row is the header's to draw or leave to the keys and the menu; these three are not.
    private func paneNotes(_ tab: TabItem, asking: Bool, zoomed: Bool) -> some View {
        HStack(spacing: 10) {
            if asking {
                HStack(spacing: 6) {
                    Circle().fill(Theme.needs).frame(width: 7, height: 7).accessibilityHidden(true)
                    Text("Needs you")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.needsText)
                        .lineLimit(1)
                }
                .transition(.opacity)
            }
            if tab.isAgent && ui.hooklessKinds.contains(tab.kind) && model.launches[tab.id]?.room == nil {
                NoHooksLine { ui.askAgentHooks(for: tab.id) }
                    .transition(.opacity)
            }
            Spacer(minLength: 8)
            // A hand-off under way: "Handing off" cancels it, "Handoff ready" opens the note, as on Coral's row.
            if tab.isAgent, let handoffs = starter.handoffs, handoffs.entry(for: tab.id) != nil {
                handoffButton(tab, handoffs: handoffs)
                    .fixedSize()
                    .transition(.opacity)
            }
            if zoomed {
                CTButton("Show both", key: "⇧⌘↩") { actions.perform(.splitZoom(tab.id)) }
                    .fixedSize()
                    .transition(.opacity)
            }
        }
        .frame(height: CGFloat(LayoutPaneFrame.notesRoom))
        .padding(.horizontal, 12)
        .transition(.opacity)
    }

    /// Tells the sidebar's drag where a tab drops to show beside the open one: the canvas's right half.
    private func setBesideZone(_ open: String?) {
        let frame = canvasFrame
        ui.sidebarDrag.besideZone = open.map { open in
            (CGRect(x: frame.midX, y: frame.minY, width: frame.width / 2, height: frame.height), open)
        }
    }

    /// A click on the other side of a split: its tab becomes the open one, and its face takes the keyboard.
    private func open(side id: String) {
        guard model.selectedTabID != id else { return }
        ui.hideCard()
        actions.perform(.tabFocus(id))
        ui.focusTerminal()
    }

    /// The left side's width for `share` of `total`, never narrower than `TabSplit.minSide` on either side.
    static func leftWidth(share: Double, total: CGFloat) -> CGFloat {
        let minSide = min(CGFloat(TabSplit.minSide), total / 2)
        return min(max(total * CGFloat(share), minSide), total - minSide)
    }

    /// The gap between a pair's sides: the window's chrome shows through, as between the sidebar and the canvas.
    static let splitGap = CGFloat(LayoutFrames.splitGap)

    /// All code (⇧⌘C) over the chat, under the header, on a dimmed page; a click on the dim closes it.
    @ViewBuilder
    private func allCode(_ tab: TabItem, face: TabFace, top: CGFloat) -> some View {
        if ui.allCodeShown, face == .chat {
            ZStack(alignment: .top) {
                SlotDim(opacity: 0.28) { ui.closeAllCode() }
                AllCodePanel(ui: ui, session: ui.chats.session(for: tab, in: model.tabs),
                             maxHeight: max(240, pageHeight - top - 40))
                    .environment(\.tipInOverlay, true)
                    .padding(.top, 24)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
            .padding(.top, top)
            .transition(.opacity)
        }
    }

    /// What code blocks and named files can do in `tab`: its session's written files, the window's toast,
    /// a new Terminal beside it, the pane on the right.
    private func codeActions(for tab: TabItem) -> CodeActions {
        let session = ui.chats.session(for: tab, in: model.tabs)
        let folder = model.launches[tab.id]?.workingFolder ?? model.projects.first { $0.id == tab.projectID }?.folder
        return CodeActions(
            file: { session.codeFiles[$0.text] },
            copied: { lines in
                ui.showToast(Toast(text: lines == 1 ? "Copied 1 line, as written" : "Copied \(lines) lines, as written"))
            },
            open: { TextOpener.open($0) },
            runInShell: { command in
                starter.runInShell(command, beside: tab)
                ui.showToast(Toast(text: "Typed in from \(tab.shortName). Not run yet."))
            },
            showFile: { ui.toggleFile(TextOpener.resolve($0, folder: folder), for: tab) },
            isFileShown: { ui.fileShown[tab.id]?.path == TextOpener.resolve($0, folder: folder) },
            mention: { session.mentions[$0] },
            sql: tab.isAgent ? ui.sqlActions?(tab.id) : nil)
    }

    /// What the message box's saved prompts need from the tab (T5.12): its agent, project, folder and session.
    private func promptContext(for tab: TabItem) -> PromptContext {
        let project = model.projects.first { $0.id == tab.projectID }
        let folder = model.launches[tab.id]?.workingFolder ?? project?.folder
        let chats = ui.chats
        let tabs = model.tabs
        return PromptContext(
            agent: tab.kind, agentName: tab.shortName, projectKey: project.map { $0.folder ?? $0.id },
            projectName: project?.name, folder: folder, branch: tab.branch,
            lastMessage: {
                let items = chats.session(for: tab, in: tabs).items
                return items.last { $0.entry.kind == .prompt && $0.entry.origin != .coral }
                    .map { AgentMention.withoutNote(SentEdit.split($0.entry.text).words) }
            },
            changedFiles: { Array(Set(chats.session(for: tab, in: tabs).codeFiles.values)).sorted() })
    }

    /// The ask card over the face's bar, centered, up to 680 wide: it rises out of the bar and sinks back
    /// into it when answered. A tall one (an open plan) scrolls inside its own frame, so the face keeps room.
    @ViewBuilder
    private func bottom(_ tab: TabItem, face: TabFace, card: AskCardState?, bar: Bool) -> some View {
        let handoff = face == .chat ? starter.handoffs?.entry(for: tab.id).flatMap { $0.stage == .writing ? nil : $0 } : nil
        // Rules the agent was blocked from (AL1): in the Terminal face a pill here, under the terminal so it never
        // covers the agent's prompt; Chat shows the card in the reply.
        let allow = face == .terminal && card == nil && handoff == nil ? ui.allowAsks.current(in: tab.id) : nil
        // SZ4: its agent is out until its limit resets.
        let now = Date()
        let limit = card == nil && handoff == nil
            ? LimitCardRule.shown(for: tab, asking: model.ask(for: tab.id) != nil, notNow: ui.limitNotNow, now: now) : nil
        // In Chat the bar keeps to the conversation's width (`ChatWidth`).
        let wide = face == .chat ? ChatWidth.shared.bar : AskStyle.maxWidth
        if bar || card != nil || handoff != nil || allow != nil || limit != nil {
            VStack(spacing: 10) {
                if let limit {
                    LimitCard(tab: tab, reset: limit, now: now,
                              snooze: { actions.perform(.tabSnooze(tab.id, until: limit)) },
                              notNow: { withAnimation(.easeOut(duration: 0.18)) { ui.limitNotNow[tab.id] = limit } })
                        .id("limit-\(tab.id)")
                        .frame(maxWidth: wide)
                        .zIndex(0)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 12)))
                }
                if let allow {
                    AllowPill(ask: allow, asks: ui.allowAsks, agent: tab.shortName)
                        .id("allow-\(allow.id)")
                        .frame(maxWidth: wide)
                        .zIndex(0)
                        .askCardTransition()
                }
                if let handoff, card == nil, let handoffs = starter.handoffs {
                    HandoffCard(tab: tab, entry: handoff, handoffs: handoffs, kinds: handoffKindsInstalled(tab))
                        .id("handoff-\(handoff.id)")
                        // A card of Coral's own that asks for a yes: it shows no look (L7).
                        .environment(\.look, nil)
                        .frame(maxWidth: wide)
                        .zIndex(0)
                        .askCardTransition()
                }
                if let card {
                    AskDock(state: card, showsContext: face == .chat, maxHeight: max(220, pageHeight * 0.58))
                        // Who has the keys (5k): the ring while the card does, a gray pick while the tab list does.
                        .environment(\.askKeysRing, ui.cardHasArrowKeys(for: tab))
                        .environment(\.askCardActive, ui.listKeys == nil)
                        .environment(\.askEnterAnswers, ui.listKeys == .tabs)
                        .id(ObjectIdentifier(card))
                        .frame(maxWidth: wide)
                        .zIndex(0)
                        .askCardTransition()
                }
                if bar, card == nil, handoff == nil, let ask = ui.terminalAsks[tab.id] {
                    TerminalAskPill(ask: ask, agent: tab.shortName) { ui.setFace(.terminal, for: tab) }
                        .id("terminal-ask-\(tab.id)")
                        .zIndex(0)
                        .askCardTransition()
                }
                if bar {
                    ComposerBar(tab: tab, ui: ui, context: promptContext(for: tab), models: starter.catalog.models[tab.kind],
                                isOpen: { model.selectedTabID == tab.id },
                                send: {
                                    // A live tab (T5.1) sends into its agent; sample tabs have nothing to send to.
                                    // A real project's tab without a launch gets the window's own toast.
                                    let sample = model.launches[tab.id] == nil
                                        && model.projects.first { $0.id == tab.projectID }?.folder == nil
                                    if !sample, let sendMessage = ui.sendMessage {
                                        sendMessage(tab)
                                    } else {
                                        actions.showToast(Toast(text: Toast.sampleSendText))
                                    }
                                },
                                attach: { menus.notInBuild() })
                        .id(tab.id)
                        // What the agent can run on: a window that opens on a chat has not asked yet.
                        .onAppear { starter.catalog.refresh() }
                    .frame(maxWidth: wide)
                    .zIndex(1)
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 10)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity)
            .background(face == .terminal ? Theme.canvas : .clear)
            .animation(.easeOut(duration: 0.18), value: limit)
        }
    }

    /// T0.13: the Login Items card while it has something to say, the same on every tab (`HostStop`).
    @ViewBuilder
    private var loginItemsCard: some View {
        if let phase = HostStop.shared.phase {
            LoginItemsOffCard(phase: phase,
                              keep: { HostStop.shared.keep() },
                              stopNow: { HostStop.shared.stopNow() },
                              dismiss: {
                                  HostStop.shared.dismiss()
                                  ui.focusTerminal()
                              },
                              announce: { ui.announce($0) })
                // One of the trust layer's own cards: it shows no look (L7).
                .environment(\.look, nil)
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 10)
                .transition(bannerTransition)
        }
    }

    /// The start banner drops in from above the terminal: a fade and a 6 pt slide (a fade with Reduce Motion).
    private var bannerTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .opacity.combined(with: .offset(y: -6))
    }

    /// Crossfade with a 6 pt slide: Chat from the left, Terminal from the right, as the switch reads.
    private func faceTransition(_ face: TabFace) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .opacity.combined(with: .offset(x: face == .chat ? -6 : 6))
    }

    // MARK: Hand off (T5.14)

    /// "Hand off ⇧H", "Handing off" while the agent writes its note, "Handoff ready" while the card waits (a click
    /// brings Chat back, where the card is).
    private func handoffButton(_ tab: TabItem, handoffs: TerminalHandoffs) -> some View {
        let stage = handoffs.entry(for: tab.id)?.stage
        let title = switch stage {
        case .writing: "Handing off"
        case .ready, .starting: "Handoff ready"
        case nil: "Hand off"
        }
        return CTButton(title, key: stage == .writing ? "esc" : "⇧H") {
            switch stage {
            case .writing: handoffs.cancel(tab.id)
            case .ready, .starting: ui.setFace(.chat, for: tab)
            case nil: handoffs.request(tab)
            }
        }
        .contentTransition(.opacity)
        .animation(reduceMotion ? nil : Motion.standard, value: title)
        .accessibilityHint(stage == .writing ? "Cancels the hand off" : "Moves this work to a fresh session")
    }

    /// The agents Continue in offers: the tab's own first, then the other kinds a hand off can start that are on this
    /// Mac.
    private func handoffKindsInstalled(_ tab: TabItem) -> [AgentKind] {
        let others = TerminalHandoffs.kinds.subtracting([tab.kind]).sorted { $0.rawValue < $1.rawValue }
        return [tab.kind] + others.filter { starter.catalog.installed($0) != nil }
    }

    // MARK: Header

    /// `switches`: an agent tab with both faces shows the face switch. `launched`: a tab the start card started gets
    /// the real Hand off instead of the sample's.
    /// `changes`: the changes chip has room (a narrow block's row keeps the name and the face switch).
    private func header(_ tab: TabItem, face: TabFace, switches: Bool, launched: Bool, compact: Bool = false,
                        changes shown: Bool = true, inBlock: Bool = false) -> some View {
        let row = headerRow(tab, face: face, switches: switches, launched: launched, compact: compact, changes: shown,
                            inBlock: inBlock)
        // Figma PH2: the tab's name is the header's point. Short of room (the row's ideal width, its whole name,
        // doesn't fit), the buttons drop their keys first; only then is the name cut.
        return ViewThatFits(in: .horizontal) {
            row
            row.environment(\.showsKeycaps, false)
        }
    }

    private func headerRow(_ tab: TabItem, face: TabFace, switches: Bool, launched: Bool, compact: Bool,
                           changes shown: Bool, inBlock: Bool) -> some View {
        HStack(spacing: 10) {
            AgentMark(kind: tab.kind, status: tab.status, background: tab.inBackground, size: 30)
                .padding(.horizontal, 2)
                .help(HeaderBranchLine.tip(tab))
            VStack(alignment: .leading, spacing: 1) {
                // Figma PH2: the tab's name, the same words as its row (the logo already says which agent). "Claude 4"
                // stays on hover and in VoiceOver.
                Text(tab.title)
                    .font(TypeScale.name)
                    .tracking(-0.2)
                    .foregroundStyle(Theme.textPrimary)
                    .contentTransition(.opacity)
                    .help(HeaderBranchLine.tip(tab))
                    .accessibilityLabel(tab.isAgent && tab.shortName != tab.title ? "\(tab.title), \(tab.shortName)" : tab.title)
                HeaderBranchLine(tab: tab)
            }
            .lineLimit(1)
            // The name is longer than "Claude 4" was: the hooks line shortens before it, and the chips never do.
            .layoutPriority(1)
            // P8.8: a tab whose agent builds from someone else's recipe, closed in its own folder.
            if model.launches[tab.id]?.isClosedIn == true {
                ClosedInChip()
                    .transition(.opacity)
            }
            // T3.5: while Coral's hooks are off, an agent they'd reach has no asks here (and Copilot and OpenCode no
            // state); one quiet line offers to turn them on.
            if tab.isAgent && ui.hooklessKinds.contains(tab.kind) && model.launches[tab.id]?.room == nil {
                NoHooksLine { ui.askAgentHooks(for: tab.id) }
                    .transition(.opacity)
            }
            // K3+++ (Figma TS2): while the tab's text isn't Settings' size, how big it is; a click is Actual Size.
            if face == .terminal, tab.textStep != 0 {
                TextSizeChip(percent: TextSize.percent(base: TerminalSettings.shared.terminalFontSize, step: tab.textStep)) {
                    // The chip's own tab (a pair's other side opens first), as ⌘0 there would.
                    if model.selectedTabID != tab.id { actions.perform(.tabFocus(tab.id)) }
                    actions.perform(.appZoomReset)
                }
                .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : 4)))
            }
            Spacer(minLength: 12)
            // A pair showing one side (⇧⌘↩, T1.2): the way back, so the hidden side is never forgotten.
            if model.split(of: tab.id)?.zoomed == true {
                CTButton("Show both", key: "⇧⌘↩") { actions.perform(.splitZoom(tab.id)) }
                    .fixedSize()
                    .transition(.opacity)
            }
            if switches {
                // Its own size in a narrow split side: the title shortens first.
                FaceSwitch(face: face) { ui.setFace($0, for: tab, focus: !inBlock) }
                    .fixedSize()
                    .transition(.opacity)
            }
            if switches && !compact {
                // Every code block in the session (T5.4), over the chat.
                CTButton("All code", key: "⇧⌘C") { ui.toggleAllCode(for: tab) }
                    .fixedSize()
                    .transition(.opacity)
            }
            // A Terminal tab's saved commands on the right (T2.14, Figma SC2); the same button closes them.
            if tab.kind == .shell, !compact {
                CTButton("Commands") {
                    if model.selectedTabID != tab.id { actions.perform(.tabFocus(tab.id)) }
                    if ui.commandsShown[tab.id] != nil { ui.closeCommands(for: tab) } else { ui.openCommands?(tab.projectID, nil) }
                }
                .fixedSize()
                .transition(.opacity)
                .accessibilityLabel(ui.commandsShown[tab.id] != nil ? "Hide saved commands" : "Saved commands")
            }
            // A real tab's chip shows once git finds a change (R.3); a sample tab's at once.
            if tab.isAgent, shown, let changes = ui.changes(for: tab) {
                ChangesChip(value: changes.session.sets[.thisTurn]?.counts ?? "0",
                            pressed: ui.changesShown[tab.id] != nil) {
                    let opening = ui.changesShown[tab.id] == nil
                    ui.toggleChanges(for: tab)
                    // The pane's keys (J, K, N, P) need the keyboard, which the composer or terminal holds.
                    if opening { NSApp.keyWindow?.makeFirstResponder(nil) }
                }
                .fixedSize()
                .transition(.opacity)
            }
            if tab.isAgent && !launched && !compact {
                CTButton("Hand off", key: "⇧H") { menus.notInBuild() }
                    .fixedSize()
                    .transition(.opacity)
            }
            if tab.isAgent, launched, !compact, let handoffs = starter.handoffs,
               handoffs.entry(for: tab.id) != nil || handoffs.canHandOff(tab) {
                handoffButton(tab, handoffs: handoffs)
                    .fixedSize()
                    .transition(.opacity)
            }
        }
        // A set height, so the header keeps one size whatever its chips show.
        .frame(height: Self.headerRowHeight)
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .padding(.vertical, Self.headerPadding)
    }

    /// The header's row (mark, name and line, the chips) and the space above and below it.
    static let headerRowHeight: CGFloat = 34
    static let headerPadding: CGFloat = 12

    // MARK: Toast

    @ViewBuilder
    private func toast(above bar: CGFloat, home: Bool) -> some View {
        // A move made in the sidebar says so there, unless the sidebar is folded (U.5).
        if let toast = model.toast, toast.place == .canvas || ui.sidebarHidden,
           let place = toastPlace(toast, bar: bar, home: home) {
            LayoutNotice(toast: toast, ui: ui, actions: actions, onSecond: {
                guard let run = ui.toastSecondAction(for: toast.id) else { return }
                actions.dismissToast()
                run()
            }) {
                if toast.undoesMove {
                    actions.perform(.moveUndo)
                } else if let run = ui.toastAction(for: toast.id) {
                    // Put away first: what the action says in a toast of its own (Undid, or why it couldn't) stays.
                    actions.dismissToast()
                    run()
                } else if toast.opensTab, let tab = toast.tabID {
                    actions.dismissToast()
                    actions.perform(.tabFocus(tab))
                } else if let tab = toast.tabID {
                    menus.popMoveMenu(for: tab)
                }
            }
            .onHover { actions.holdToast(toast.id, $0) }
            .padding(.horizontal, 20)
            .padding(.bottom, place.bottom)
            .offset(x: place.x)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { ui.toastFrame = $0 }
            .id(toast.id)
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        }
    }
}

extension MainPane {
    /// Where a toast shows: at the bottom of the column where the action was. With the changes pane open,
    /// the changes' own toasts (Undid, Sending) center on the pane and the rest on the chat, above its bar;
    /// at full width all of them on the changes. Nil: the tab's changes window shows it instead.
    /// `x` is the offset from the canvas's center.
    fileprivate func toastPlace(_ toast: Toast, bar: CGFloat, home: Bool) -> (x: CGFloat, bottom: CGFloat)? {
        if let tab = toast.changesTab, ui.changesShown[tab] == .window { return nil }
        guard !home, let id = model.selectedTab?.id, let shown = ui.changesShown[id], shown != .window,
              canvasFrame.width > 0 else { return (0, 14 + bar) }
        let pane = ui.changesPaneFrame
        if shown == .full || toast.changesTab == id {
            return (pane.width > 0 ? pane.midX - canvasFrame.midX : 0, 14)
        }
        let chatX = (canvasFrame.minX + pane.minX) / 2 - canvasFrame.midX
        return (pane.width > 0 ? chatX : 0, 14 + bar)
    }
}

/// A side of the canvas that a layout frames (L8): the frame, which side, and the corners left inside its line.
struct SidePane {
    var frame: LayoutPaneFrame
    var side: PaneSide
    var paired: Bool
    /// A side of a pair that isn't open and whose agent needs the person.
    var asking: Bool
    var corner: CGFloat
}

/// What Coral still says on a side whose row a layout's header took (`MainPane.paneNotes`).
struct PaneNotes {
    var asking: Bool
    var zoomed: Bool
    var hookless: Bool
    var handingOff: Bool

    var any: Bool { asking || zoomed || hookless || handingOff }
}

extension PaneLine {
    var color: Color {
        switch ink {
        case .hairline: Theme.canvasHairline
        case .open: Theme.splitFocus
        case .needs: Theme.needs
        case .file(let color): color.color
        }
    }
}

extension EnvironmentValues {
    /// The open side of a split, or a tab on its own (T1.2): only it takes the keyboard on a focus request.
    @Entry var splitSideActive = true
    /// The side of a split ⇧⌘↩ put out of view: drawn, but not seen.
    @Entry var splitSideHidden = false
}

/// The canvas's right half while a tab from the sidebar is held over it (T1.2, Figma C1): let go to show it beside the
/// open tab.
private struct BesideDropZone: View {
    var body: some View {
        RoundedRectangle(cornerRadius: MainPane.radius)
            .fill(LinearGradient(colors: [Theme.coralWashTop, Theme.coralWashBottom], startPoint: .top, endPoint: .bottom))
            .overlay(RoundedRectangle(cornerRadius: MainPane.radius).strokeBorder(Theme.coralHairline, lineWidth: 1.5))
            .overlay {
                Text("Show beside")
                    .font(TypeScale.name)
                    .foregroundStyle(Theme.coralText)
            }
            .padding(6)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel("Drop to show beside the open tab")
    }
}

/// The gap between a pair's sides (T1.2): drag it to share the width, as the sidebar's divider moves. A short bar
/// shows on hover and while held. VoiceOver adjusts it in steps of 5%.
private struct SplitGap: View {
    let share: Double
    let moved: (CGFloat) -> Void
    let ended: () -> Void
    let step: (Double) -> Void

    @State private var hovering = false
    @State private var held = false
    @State private var cursorPushed = false

    var body: some View {
        Capsule()
            .fill(Theme.splitFocus)
            .frame(width: 3, height: 36)
            .opacity(hovering || held ? 1 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                        moved(value.translation.width)
                    }
                    .onEnded { _ in
                        held = false
                        ended()
                        if !hovering { popCursor() }
                    })
            .onDisappear {
                held = false
                popCursor()
            }
            .accessibilityElement()
            .accessibilityLabel("Split divider")
            .accessibilityValue("\(Int((share * 100).rounded())) percent on the left")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: step(0.05)
                case .decrement: step(-0.05)
                @unknown default: break
                }
            }
    }

    private func pushCursor() {
        guard !cursorPushed else { return }
        NSCursor.resizeLeftRight.push()
        cursorPushed = true
    }

    private func popCursor() {
        guard cursorPushed else { return }
        NSCursor.pop()
        cursorPushed = false
    }
}

/// "+38 −12 ⌥D": what the turn changed, green and red, with its key. Pressed (white, coral border) while the
/// changes show in any way.
private struct ChangesChip: View {
    let value: String
    let pressed: Bool
    let action: () -> Void

    @State private var hovering = false
    @Environment(\.showsKeycaps) private var showsKeycaps

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                ForEach(Array(value.split(separator: " ").enumerated()), id: \.offset) { _, part in
                    Text(part)
                        .font(TypeScale.chip)
                        .foregroundStyle(part.hasPrefix("+") ? Theme.diffAdded
                                         : part.hasPrefix("\u{2212}") ? Theme.diffRemoved : Theme.textTertiary)
                        .contentTransition(.numericText())
                }
                Keycap("\u{2325}D")
                    .padding(.leading, 2)
            }
            .padding(.leading, 10)
            .padding(.trailing, showsKeycaps ? 8 : 10)
            .padding(.vertical, 6)
            .background(pressed ? Theme.card : Theme.overlay(hovering ? 0.08 : 0.05), in: .rect(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9)
                .strokeBorder(pressed ? Theme.coral : Theme.hairline(0.06), lineWidth: pressed ? 1.5 : 1))
            .contentShape(.rect(cornerRadius: 9))
            .animation(Motion.standard, value: pressed)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip(pressed ? "Hide the changes" : "Review the changes")
        .accessibilityAddTraits(pressed ? .isSelected : [])
    }
}

/// The live ask card above the bar: as tall as the card, so the face above gives way; past `maxHeight` (an
/// open plan) it scrolls inside that height. The scroll view reaches `AskKeysRing.room` past the card on every
/// side, so the card's keys ring isn't clipped; the card itself sits where it did.
struct AskDock: View {
    let state: AskCardState
    let showsContext: Bool
    let maxHeight: CGFloat

    @State private var contentHeight: CGFloat = 0
    /// Renders draw it without the scroll view, which an image renderer leaves blank.
    @Environment(\.chatStaticRender) private var isStatic

    var body: some View {
        if isStatic {
            AskCardView(state: state, showsContext: showsContext)
        } else {
            scroller
        }
    }

    private var scroller: some View {
        let scrolls = contentHeight > maxHeight
        let room = AskKeysRing.room
        return ScrollView(.vertical) {
            AskCardView(state: state, showsContext: showsContext)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                .padding(room)
        }
        .scrollDisabled(!scrolls)
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: scrolls ? maxHeight + 2 * room : nil)
        .fixedSize(horizontal: false, vertical: !scrolls)
        .padding(-room)
    }
}

/// "Hooks are off · Turn on" (T0.15, T3.5): 12 secondary text and a small button, no banner. Turn on opens the
/// consent sheet (`AgentHooksSheet`); nothing is written before it.
private struct NoHooksLine: View {
    let turnOn: () -> Void
    @State private var hovering = false

    var body: some View {
        // A long tab name leaves the button alone: "Turn on hooks" says what the line said.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Text("Hooks are off")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                button("Turn on")
            }
            .fixedSize()
            button("Turn on hooks").fixedSize()
        }
        .accessibilityElement(children: .contain)
    }

    private func button(_ words: String) -> some View {
        Button(action: turnOn) {
            Text(words)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Theme.overlay(hovering ? 0.12 : 0.08), in: .rect(cornerRadius: 6))
                .contentShape(.rect(cornerRadius: 6))
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityLabel("Turn on hooks")
        .accessibilityHint("Asks before turning on Coral's hooks for agents run here")
    }
}

/// The line under a pane header's name (Figma PH2): the row's branch icon and the branch, then the model, as the tab's
/// row draws it. No branch: the model alone, with no icon.
struct HeaderBranchLine: View {
    let tab: TabItem

    var body: some View {
        let branch = tab.branch.isEmpty ? nil : tab.branch
        let model = tab.model.flatMap { $0.isEmpty ? nil : $0 }
        let words = [branch, model].compactMap { $0 }.joined(separator: " · ")
        HStack(spacing: 4) {
            if branch != nil {
                Icon(.gitBranch, size: 11).accessibilityHidden(true)
            }
            Text(words)
                .font(TypeScale.rowSubtitle)
                .lineLimit(1)
                .truncationMode(.middle)
                .contentTransition(.opacity)
        }
        .foregroundStyle(Theme.textTertiary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([branch.map { "branch \($0)" }, model].compactMap { $0 }.joined(separator: ", "))
        // Nothing to say (a Terminal outside a repo): no blank stop for VoiceOver.
        .accessibilityHidden(words.isEmpty)
    }

    /// The tooltip of the logo and the name: the whole name (the header may cut it), then the agent, its model and
    /// effort.
    static func tip(_ tab: TabItem) -> String {
        let model = tab.model.flatMap { $0.isEmpty ? nil : $0 }
        let agent = tab.isAgent ? [tab.shortName, model, tab.effort.map { "\($0) effort" }].compactMap { $0 }.joined(separator: " · ") : nil
        return [tab.title, agent].compactMap { $0 }.joined(separator: "\n")
    }
}
