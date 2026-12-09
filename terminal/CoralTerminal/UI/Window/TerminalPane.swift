import AppKit
import SwiftUI

/// The terminal for the selected tab: its Ghostty surface, or a calm note when its shell ended.
struct TerminalPane: View {
    let tabID: String?
    let store: SurfaceStore
    let ui: WorkspaceUI
    /// The surface reaches the canvas's bottom corners (a shell with no bar): round them to match.
    var roundBottom = false
    /// It reaches the top corners too: a side whose layout draws no header over it (L8).
    var roundTop = false
    /// The corners it follows: the canvas's own, or the ones a layout gives a side.
    var corner = MainPane.radius
    /// The open side of a split, or a tab on its own (T1.2). Only the active surface takes the keyboard by itself.
    var active = true
    /// A click into an inactive surface: its tab becomes the open one.
    var activate: (@MainActor () -> Void)?

    /// The look of the layout around it (L7): the terminal's colors, font, room and how much shows through it.
    @Environment(\.look) private var look
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let dress = TerminalDress(look, dark: scheme == .dark, contrasted: Theme.contrasted(increased: contrast == .increased))
        let live = tabID.map { store.hasEngine && !store.hasEnded($0) } ?? false
        ZStack {
            // Under a terminal that lets what is behind it show, the terminal draws its own background, once.
            UnevenRoundedRectangle(topLeadingRadius: roundTop ? corner : 0, bottomLeadingRadius: roundBottom ? corner : 0,
                                   bottomTrailingRadius: roundBottom ? corner : 0, topTrailingRadius: roundTop ? corner : 0)
                .fill(Theme.terminal.opacity(dress.opacity < 1 ? (live ? 0 : dress.opacity) : 1))
            if let tabID, live {
                // An inactive side never answers a focus request; once it becomes the open side the changed value
                // gives it the keyboard.
                SurfaceHost(tabID: tabID, store: store, focusRequest: active ? ui.terminalFocusRequest : -1,
                            roundBottom: roundBottom, roundTop: roundTop, corner: corner, active: active, activate: activate,
                            dress: dress)
                    .overlay(alignment: .topLeading) {
                        if let surface = store.surface(for: tabID) {
                            // One layer per surface, so the watch on a tab's images ends when another tab shows.
                            // The links are placed in the surface's own points, which start where the surface does.
                            LinkLayer(surface: surface, images: ui.imageMarksKey(for: tabID))
                                .id(ObjectIdentifier(surface))
                                .offset(x: dress.inset.width, y: dress.inset.height)
                        }
                    }
                    .transition(.opacity)
            } else if let tabID {
                ended(tabID)
                    .transition(.opacity)
            }
        }
        .animation(Motion.standard, value: tabID.map(store.hasEnded))
    }

    private func ended(_ tab: String) -> some View {
        VStack(spacing: 12) {
            Text(store.hasEngine ? "This terminal ended" : "No terminal engine")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.onTerminal)
            if store.hasEngine {
                CTButton("Start a new terminal") {
                    withAnimation(Motion.standard) { store.restart(tab) }
                    ui.focusTerminal()
                }
            }
        }
    }
}

/// Puts the selected tab's surface in the pane. Surfaces live in the store; this view only swaps which
/// one is attached, fading the new one in.
private struct SurfaceHost: NSViewRepresentable {
    let tabID: String
    let store: SurfaceStore
    let focusRequest: Int
    let roundBottom: Bool
    let roundTop: Bool
    let corner: CGFloat
    let active: Bool
    let activate: (@MainActor () -> Void)?
    let dress: TerminalDress

    func makeNSView(context: Context) -> SurfaceContainer {
        let view = SurfaceContainer()
        view.reduceMotion = context.environment.accessibilityReduceMotion
        return view
    }

    func updateNSView(_ view: SurfaceContainer, context: Context) {
        view.reduceMotion = context.environment.accessibilityReduceMotion
        view.round(corner, top: roundTop, bottom: roundBottom)
        view.dress = dress
        view.active = active
        view.activate = activate
        view.show(store.surface(for: tabID))
        if view.focusRequest != focusRequest {
            view.focusRequest = focusRequest
            view.focusSurface(force: true)
        }
    }

    static func dismantleNSView(_ view: SurfaceContainer, coordinator: ()) {
        view.show(nil)
    }
}

/// What a layout's look gives the terminal in one pane (L7, docs/36 §10.9), as the pane draws it.
struct TerminalDress: Equatable {
    /// The lines the look adds to the engine's own for this pane's surface; nil for none.
    var engine: String?
    /// How far the surface's edges are from the pane's: the room the look asks for less the engine's own, which a
    /// surface keeps whatever it is told later. Under zero the surface reaches past the pane and is cut there.
    var inset = CGSize.zero
    /// How much of what is behind the terminal its own background covers.
    var opacity = 1.0
    /// The terminal's own background in this look, in Light and in Dark; nil for Coral's own.
    var lightGround: LayoutContrast.Shade?
    var darkGround: LayoutContrast.Shade?

    init() {}

    init(_ look: ShownLook?, dark: Bool, contrasted: Bool) {
        guard let look else { return }
        engine = look.engineLines(dark: dark, contrasted: contrasted)
        if let padding = look.terminalPadding {
            inset = CGSize(width: padding.horizontal - SurfaceView.gridInset.width, height: padding.vertical - SurfaceView.gridInset.height)
        }
        opacity = look.opacity(dark: dark, contrasted: contrasted)
        // With Increase Contrast on a look's colors are off.
        guard !contrasted else { return }
        lightGround = look.light?.slots[.terminal]
        darkGround = look.dark?.slots[.terminal]
    }

    /// The terminal's background as AppKit draws it in `appearance`.
    func ground(in appearance: NSAppearance) -> NSColor {
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        guard let shade = dark ? darkGround : lightGround else { return Theme.terminalNS }
        return NSColor(srgbRed: shade.red, green: shade.green, blue: shade.blue, alpha: 1)
    }
}

final class SurfaceContainer: NSView {
    private(set) weak var current: SurfaceView?
    var focusRequest = 0
    var reduceMotion = false
    /// Only the active one focuses its surface on its own (T1.2).
    var active = true
    var activate: (@MainActor () -> Void)?
    /// An explicit ask that came before the view was in its window (a switch to Terminal makes a new pane): it
    /// still wins once the view gets there, over the leaving Chat face's message box.
    private var pendingForce = false

    /// The look's part of this pane: the surface's room, its engine lines, its background.
    var dress = TerminalDress() {
        didSet {
            guard dress != oldValue else { return }
            paint()
            place()
            if let current { GhosttyRuntime.shared?.setLook(dress.engine, for: current) }
        }
    }
    /// The terminal's background around a surface that sits inside the pane's edges and lets what is behind it
    /// show: the surface draws its own, so the pane fills only the room around it.
    private let ring = CAShapeLayer()
    /// The pane's own fill, opaque, over a surface whose layer holds no frame of how it looks now
    /// (`SurfaceView.staleInLayer`): one that never showed (its layer may hold anything), or one drawn in another look
    /// and covered since (moved to another window's pane, a theme or Light and Dark changed meanwhile). A pane in a
    /// covered window reads as its look's terminal color, never as an old frame. It fades once the engine has drawn.
    private let cover = CALayer()
    private let coverWatch = Watch()
    /// How long after the engine is told it shows before the fill gives way: its first frame comes at a vsync, and a
    /// few frames' room keeps an old layer from showing through, with Reduce Motion too.
    static let coverHold: TimeInterval = 0.05

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        ring.fillRule = .evenOdd
        ring.zPosition = -1
        layer?.addSublayer(ring)
        cover.zPosition = 1
        cover.isHidden = true
        layer?.addSublayer(cover)
        paint()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// A layer's color doesn't follow the theme by itself.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    override func layout() {
        super.layout()
        place()
    }

    /// The pane's own fill: the terminal's background, so its edges never flash. Under a terminal that lets what
    /// is behind it show, only the ring around the surface is filled, as strongly as the surface fills itself.
    private func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let ground = dress.ground(in: effectiveAppearance)
            layer?.backgroundColor = dress.opacity < 1 ? nil : ground.cgColor
            ring.fillColor = dress.opacity < 1 ? ground.withAlphaComponent(dress.opacity).cgColor : nil
            cover.backgroundColor = ground.cgColor
            CATransaction.commit()
        }
    }

    /// Where the surface sits in the pane: `dress.inset` from each edge. A surface made by the engine keeps the
    /// engine's own room around its text, so less than that is given by letting it reach past the pane.
    /// In a pane too small for the room asked for (a short window, the first pass before layout), the room gives
    /// way and the surface keeps 40 points each way, or all of a pane smaller than that.
    var surfaceFrame: CGRect {
        let across = min(dress.inset.width, max(0, bounds.width / 2 - 20)), down = min(dress.inset.height, max(0, bounds.height / 2 - 20))
        return bounds.insetBy(dx: across, dy: down)
    }

    private func place() {
        let frame = surfaceFrame
        let cut = dress.inset.width < 0 || dress.inset.height < 0
        if let layer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            ring.frame = bounds
            cover.frame = frame.intersection(bounds)
            let path = CGMutablePath()
            if dress.opacity < 1, dress.inset.width > 0 || dress.inset.height > 0 {
                path.addRect(bounds)
                path.addRect(frame.intersection(bounds))
            }
            ring.path = path
            layer.masksToBounds = layer.cornerRadius > 0 || cut
            CATransaction.commit()
        }
        guard let current, current.superview === self else { return }
        if current.frame != frame { current.frame = frame }
        current.cut = CGSize(width: max(0, -dress.inset.width), height: max(0, -dress.inset.height))
    }

    /// Rounds the corners the surface reaches so it follows the canvas's own, or a side's (AppKit views ignore SwiftUI
    /// clips).
    func round(_ radius: CGFloat, top: Bool, bottom: Bool) {
        guard let layer else { return }
        // Layer coordinates have their origin at the bottom left: the min-Y corners are the bottom ones.
        var corners: CACornerMask = []
        if bottom { corners.formUnion([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
        if top { corners.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
        let shown = corners.isEmpty ? 0 : radius
        guard layer.cornerRadius != shown || layer.maskedCorners != corners else { return }
        layer.cornerRadius = shown
        layer.maskedCorners = corners
        layer.masksToBounds = shown > 0 || dress.inset.width < 0 || dress.inset.height < 0
    }

    /// Who asked for each surface last. While the window swaps how it holds its pieces (a layout as stacks for one
    /// as frames, P4.2), the pane that is leaving and the one that replaces it are both alive and both show the same
    /// tab: without this the leaving one took the surface back on its last update and then left with it, and the
    /// terminal stayed blank.
    private static let owners = NSMapTable<SurfaceView, SurfaceContainer>.weakToWeakObjects()
    /// The surface this container was last asked to show.
    private weak var wanted: SurfaceView?

    func show(_ surface: SurfaceView?) {
        // A new ask claims the surface; the same ask again doesn't, so it never takes back what went elsewhere since.
        // Letting go frees it, and a surface nobody has is free to the next pane that still wants it.
        if surface !== wanted {
            if let old = wanted, Self.owners.object(forKey: old) === self { Self.owners.removeObject(forKey: old) }
            wanted = surface
            if let surface { Self.owners.setObject(self, forKey: surface) }
        } else if let surface, Self.owners.object(forKey: surface) == nil {
            Self.owners.setObject(self, forKey: surface)
        }
        if let surface, Self.owners.object(forKey: surface) !== self { return }
        guard surface !== current || surface?.superview !== self else { return }
        // A surface the other side of a split took over (Swap sides) is that container's now: leave it there.
        if let old = current, old.superview === self, old !== surface {
            // Resign first so the old surface tells Ghostty it lost focus (cursor stops blinking).
            if window?.firstResponder === old { window?.makeFirstResponder(nil) }
            old.onClick = nil
            old.removeFromSuperview()
        }
        current = surface
        guard let surface else { return }
        // The look first, so the surface's first frame here is drawn in it.
        GhosttyRuntime.shared?.setLook(dress.engine, for: surface)
        surface.frame = surfaceFrame
        surface.autoresizingMask = [.width, .height]
        surface.cut = CGSize(width: max(0, -dress.inset.width), height: max(0, -dress.inset.height))
        if !reduceMotion { surface.alphaValue = 0 }
        // Later than the click itself, so the tab changes outside AppKit's responder change and SwiftUI's update.
        surface.onClick = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.activate?() } }
        }
        addSubview(surface)
        covers(surface)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            surface.animator().alphaValue = 1
        }
        focusSurface(force: pendingForce)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusSurface(force: pendingForce)
    }

    /// The pane's fill over `surface` while its layer holds no frame of how it looks now, and the watch that takes
    /// it away or puts it back. Each pane watches its own surface, so two panes showing one never share a slot.
    private func covers(_ surface: SurfaceView) {
        coverWatch.token = NotificationCenter.default.addObserver(forName: SurfaceView.layerChanged, object: surface,
                                                            queue: .main) { [weak self, weak surface] _ in
            MainActor.assumeIsolated {
                guard let self, let surface, self.current === surface else { return }
                self.setCover(surface.staleInLayer, animated: true)
            }
        }
        setCover(surface.staleInLayer, animated: false)
    }

    /// Covered at once; uncovered `coverHold` later, as a short fade, unless it went stale again meanwhile.
    private func setCover(_ on: Bool, animated: Bool) {
        guard !on else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            cover.removeAllAnimations()
            cover.opacity = 1
            cover.isHidden = false
            CATransaction.commit()
            return
        }
        guard animated, !cover.isHidden else {
            cover.isHidden = true
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.coverHold) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.current?.staleInLayer == false else { return }
                CATransaction.begin()
                CATransaction.setAnimationDuration(self.reduceMotion ? 0 : 0.18)
                CATransaction.setCompletionBlock { [weak self] in
                    MainActor.assumeIsolated { if self?.current?.staleInLayer == false { self?.cover.isHidden = true } }
                }
                self.cover.opacity = 0
                CATransaction.commit()
            }
        }
    }

    /// Gives the keyboard to the terminal, unless someone is typing in a text field (the search box, a
    /// rename). `force` is an explicit ask (Esc in the search box, a click on the composer).
    func focusSurface(force: Bool) {
        guard active else { return }
        guard let window, let current else {
            if force { pendingForce = true }
            return
        }
        if force { pendingForce = false }
        // Not while the surface is somewhere else (taken by another pane, or not in the window yet).
        guard current.window === window else { return }
        guard window.isKeyWindow || force else { return }
        if !force, window.firstResponder is NSText { return }
        if window.firstResponder !== current { window.makeFirstResponder(current) }
    }
}

/// Links over the terminal (screen 11, MD5 and MD6): an underline under the hovered link (every link while ⌘ is
/// down) and, for the hovered one, its card: Open on the right (⌘-click), Open in editor, Reveal in Finder, Copy
/// path; for a web address, Open in browser and Copy link. A pasted image's "[Image #N]" (T5.7) is underlined in
/// dots all the time and, hovered, gets the same card with the picture: Quick Look (⌘-click), Reveal in Finder,
/// Copy image. Only ever a line under the text: the agent's own words are never covered. (The engine draws web
/// addresses in the theme's blue all the time, `link-url-color`; this layer adds nothing for that.)
private struct LinkLayer: View {
    let surface: SurfaceView
    /// Changes with the tab's pasted images (`WorkspaceUI.imageMarksKey`); nil while it has none, and then the
    /// screen is never read for placeholders.
    var images: Int? = nil
    /// Who asks the surface to keep its image underlines: this layer, while it shows.
    @State private var watcher = UUID()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let links = surface.links
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                // They follow the text as it scrolls, so they move with it at once: no animation here.
                ForEach(Array(links.marks.enumerated()), id: \.offset) { _, spot in
                    if spot.rect != links.hovered?.rect { underline(spot.rect, dotted: true) }
                }
                // A command the agent asked for (AC1), and once Run typed it, "✓ ran 8:32" after it (AC4).
                ForEach(Array(links.commands.enumerated()), id: \.offset) { _, spot in
                    if spot.rect != links.hovered?.rect { underline(spot.rect, dotted: true) }
                    if case .command(let command) = spot.link, let at = links.ranAt(command),
                       spot.rect.maxX + 140 < proxy.size.width {
                        RanTag(at: at)
                            .frame(height: spot.rect.height)
                            .offset(x: spot.rect.maxX + 16, y: spot.rect.minY)
                            .transition(.opacity)
                    }
                }
                // A rule the agent asked to allow (AL2), and once allowed, "✓ allowed" after it in green (AL3).
                ForEach(Array(links.rules.enumerated()), id: \.offset) { _, spot in
                    let allowed = isAllowed(spot)
                    if spot.rect != links.hovered?.rect { underline(spot.rect, dotted: true, done: allowed) }
                    if allowed, spot.rect.maxX + 100 < proxy.size.width {
                        AllowedTag()
                            .frame(height: spot.rect.height)
                            .offset(x: spot.rect.maxX + 16, y: spot.rect.minY)
                            .transition(.opacity)
                    }
                }
                // Lines the agent asked to put in a file (FE1).
                ForEach(Array(links.adds.enumerated()), id: \.offset) { _, spot in
                    if spot.rect != links.hovered?.rect { underline(spot.rect, dotted: true) }
                }
                // SQL the agent wrote (SQ1).
                // With its border and buttons (SB1), or where they don't fit the underline and card.
                if let sqlActions = surface.sqlActions {
                    ForEach(links.sqlBlocks, id: \.key) { block in
                        if let place = block.place(width: surface.bounds.width) {
                            SQLBlockOverlay(spot: block, place: place, surface: surface, actions: sqlActions)
                                // It moves with its rows at once, and leaves at once: never a ghost on other text.
                                .animation(nil, value: place)
                                .transition(.asymmetric(insertion: .opacity.animation(Motion.hover), removal: .identity))
                        } else {
                            ForEach(Array(block.rows.enumerated()), id: \.offset) { _, rect in
                                if rect != links.hovered?.rect { underline(rect, dotted: true) }
                            }
                        }
                    }
                }
                if let menu = links.sqlMenu {
                    Color.clear
                        .frame(width: menu.anchor.width, height: menu.anchor.height)
                        .popover(isPresented: Binding(get: { links.sqlMenu != nil }, set: { if !$0 { links.sqlMenu = nil } }),
                                 arrowEdge: .bottom) {
                            SQLBlockMenuView(model: menu.model, actions: menu.actions) { links.sqlMenu = nil }
                        }
                        .padding(.leading, menu.anchor.minX)
                        .padding(.top, menu.anchor.minY)
                        .allowsHitTesting(false)
                }
                ForEach(Array(links.all.enumerated()), id: \.offset) { _, spot in
                    underline(spot.rect)
                }
                if let hovered = links.hovered {
                    underline(hovered.rect)
                }
                if let hovered = links.hovered, links.showsCard {
                    let cardWidth: CGFloat = switch hovered.link {
                    case .command: AskedCommandCard.width
                    case .rule: AllowRulesCard.width
                    case .fileAdd: FileAddCard.width
                    case .sql: SQLCard.width
                    default: LinkCard.width
                    }
                    let origin = CGPoint(x: min(hovered.rect.minX, max(0, proxy.size.width - cardWidth - 8)),
                                         y: cardY(hovered, height: proxy.size.height))
                    Group {
                        if case .command(let command) = hovered.link {
                            AskedCommandCard(command: command, surface: surface)
                        } else if case .fileAdd(let add) = hovered.link, let host = surface.imageHost {
                            let done = {
                                links.overCard = false
                                surface.setHovered(nil)
                            }
                            FileAddCard(add: add, agent: surface.commandAgentName,
                                        addLines: { done(); host.window.addToFile(add, tab: host.tab) },
                                        open: { done(); host.window.openAddFile(add, tab: host.tab) },
                                        copy: { done(); TerminalLinkActions.run(.copyCommand, link: .fileAdd(add), from: surface) })
                        } else if case .sql(let sql) = hovered.link {
                            let done = {
                                links.overCard = false
                                surface.setHovered(nil)
                            }
                            SQLCard(sql: sql, agent: surface.commandAgentName,
                                    open: { done(); surface.openSQL(sql) },
                                    copy: { done(); TerminalLinkActions.run(.copyCommand, link: .sql(sql), from: surface) })
                        } else if case .rule(_, let id) = hovered.link {
                            if let host = surface.imageHost,
                               let ask = host.window.ui.allowAsks.asks(in: host.tab).last(where: { $0.id == id }) {
                                AllowRulesCard(ask: ask, asks: host.window.ui.allowAsks,
                                               agent: surface.commandAgentName) {
                                    links.overCard = false
                                    surface.setHovered(nil)
                                }
                            }
                        } else {
                            LinkCard(spot: hovered, surface: surface)
                        }
                    }
                        .fixedSize()
                        // The surface keeps the card open while the pointer is on it or on its way. An offset only
                        // moves the drawing, so the card's place is worked out here, its size measured.
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                            links.cardRect = CGRect(origin: origin, size: size)
                        }
                        .offset(x: origin.x, y: origin.y)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4)))
                        .id(hovered.rect.debugDescription)
                }
            }
            .animation(Motion.hover, value: links.hovered)
            .animation(Motion.hover, value: links.showsCard)
            .animation(Motion.hover, value: links.all)
            .animation(reduceMotion ? nil : Motion.hover, value: links.ran)
            .animation(reduceMotion ? nil : Motion.hover, value: surface.imageHost?.window.ui.allowAsks.allowedRules)
        }
        .onChange(of: images, initial: true) { _, images in
            if images == nil { surface.unwatchImages(watcher) } else { surface.watchImages(watcher) }
        }
        // The watch itself skips a tab that isn't an agent Coral reads (`readsAgentCommands`).
        .onAppear { surface.watchCommands(watcher) }
        .onDisappear {
            surface.unwatchImages(watcher)
            surface.unwatchCommands(watcher)
        }
    }

    private func isAllowed(_ spot: LinkHover.Spot) -> Bool {
        guard case .rule(let rule, let id) = spot.link, let host = surface.imageHost else { return false }
        let asks = host.window.ui.allowAsks
        guard let ask = asks.asks(in: host.tab).last(where: { $0.id == id }) else { return false }
        return asks.isAllowed(rule, in: ask)
    }

    /// Under the link, or above it when the link sits low in the pane. An image's card is the taller one.
    private func cardY(_ spot: LinkHover.Spot, height: CGFloat) -> CGFloat {
        let rect = spot.rect
        if case .fileAdd(let add) = spot.link {
            let tall = 120 + CGFloat(min(add.lines.count, 7)) * 17
            return rect.maxY + 4 + tall > height ? max(0, rect.minY - 6 - tall) : rect.maxY + 4
        }
        if case .rule(_, let id) = spot.link {
            let rules = surface.imageHost?.window.ui.allowAsks.asks(in: surface.imageHost?.tab ?? "")
                .last { $0.id == id }?.rules.count ?? 3
            let tall = 130 + CGFloat(rules) * 30
            return rect.maxY + 4 + tall > height ? max(0, rect.minY - 6 - tall) : rect.maxY + 4
        }
        if case .command(let command) = spot.link {
            let tall = AskedCommandCard.estimatedHeight(command)
            return rect.maxY + 4 + tall > height ? max(0, rect.minY - 6 - tall) : rect.maxY + 4
        }
        if case .image = spot.link {
            let tall = ImageCardHead.cardHeight
            return rect.maxY + 4 + tall > height ? max(0, rect.minY - 6 - tall) : rect.maxY + 4
        }
        return rect.maxY + 190 > height ? max(0, rect.minY - 6 - LinkCard.estimatedHeight) : rect.maxY + 4
    }

    /// A line under a link's cells, in the link color; `dotted` in the text's own gray, for a pasted image's
    /// placeholder that isn't hovered.
    @ViewBuilder
    private func underline(_ rect: CGRect, dotted: Bool = false, done: Bool = false) -> some View {
        if dotted {
            DottedLine()
                .stroke(done ? Theme.diffAdded : Theme.onTerminal, style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [0.01, 3]))
                .frame(width: rect.width, height: 1)
                .offset(x: rect.minX, y: rect.maxY - 2)
                .allowsHitTesting(false)
        } else {
            Rectangle()
                .fill(Theme.workingText)
                .frame(width: rect.width, height: 1)
                .offset(x: rect.minX, y: rect.maxY - 2)
                .allowsHitTesting(false)
        }
    }
}

/// "✓ allowed" after a rule the person allowed (AL3), in green: words too, so it isn't color alone.
private struct AllowedTag: View {
    var body: some View {
        Text("✓ allowed")
            .font(TypeScale.mono(12))
            .foregroundStyle(Theme.diffAdded)
            .fixedSize()
            .allowsHitTesting(false)
            .accessibilityLabel("Allowed")
    }
}

/// "✓ ran 8:32" after a command Run typed into the agent (AC4), in the terminal's own gray.
private struct RanTag: View {
    let at: Date

    var body: some View {
        Text("✓ ran \(at.formatted(date: .omitted, time: .shortened))")
            .font(TypeScale.mono(12))
            .foregroundStyle(Theme.onTerminal)
            .fixedSize()
            .allowsHitTesting(false)
            .accessibilityLabel("Ran at \(at.formatted(date: .omitted, time: .shortened))")
    }
}

/// A line along the middle of its frame, for a stroke with dots.
private struct DottedLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + 0.5, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

/// The card under a hovered link: its name, then one row per action, the first marked with ⌘ click.
private struct LinkCard: View {
    let spot: LinkHover.Spot
    let surface: SurfaceView

    static let width: CGFloat = 250
    static let estimatedHeight: CGFloat = 150

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if case .image(let image) = spot.link {
                ImageCardHead(image: image)
            } else {
                Text(title)
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 8)
                    .padding(.top, 4)
                    .padding(.bottom, 4)
            }
            ForEach(TerminalLinkActions.actions(for: spot.link), id: \.title) { action in
                LinkCardRow(action: action) {
                    surface.links.overCard = false
                    surface.setHovered(nil)
                    TerminalLinkActions.run(action.kind, link: spot.link, from: surface, at: spot.rect)
                }
            }
        }
        .padding(6)
        .frame(width: Self.width, alignment: .leading)
        .background(Theme.card, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardHairline, lineWidth: 1))
        .shadow(color: Theme.cardShadow, radius: 14, y: 6)
        // Leaving the card, the terminal's next pointer move decides: back on the link keeps it, anywhere else closes.
        .onHover { over in surface.links.overCard = over }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(spoken)
    }

    /// "migrations/long.sql", or the web address's host.
    private var title: String {
        if case .file(let path) = spot.link {
            return path.split(separator: "/").suffix(2).joined(separator: "/")
        }
        return spot.link.title
    }

    /// The card's name for VoiceOver: an image's says its size and when it was pasted.
    private var spoken: String {
        if case .image(let image) = spot.link { return ImageWords.spoken(image) }
        return spot.link.title
    }
}

private struct LinkCardRow: View {
    let action: TerminalLinkActions.Action
    let run: () -> Void
    @State private var hovering = false

    /// Quick Look on an image's card is the row ⌘-click runs: it stays lit, a touch more under the pointer.
    private var lit: Bool { action.kind == .quickLook }

    var body: some View {
        Button(action: run) {
            HStack(spacing: 12) {
                Text(action.title)
                    .font(TypeScale.chip)
                    .foregroundStyle(action.primary && (action.kind == .openRight || lit) ? Theme.coralText : Theme.textPrimary)
                Spacer(minLength: 8)
                if action.primary { Keycap("⌘ click") }
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(hovering ? Theme.overlay(lit ? 0.10 : 0.07) : lit ? Theme.overlay(0.06) : .clear,
                        in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .onHover { over in
            withAnimation(Motion.hover) { hovering = over }
            if over { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
        // A click closes the card under the pointer: give the pointer back.
        .onDisappear { if hovering { NSCursor.pop() } }
    }
}

/// One notification watch, ended when it is replaced or its owner goes.
private final class Watch {
    var token: NSObjectProtocol? {
        willSet { token.map(NotificationCenter.default.removeObserver) }
    }

    deinit { token.map(NotificationCenter.default.removeObserver) }
}
