// Adapted from Ghostty (MIT), macos/Sources/Ghostty/Surface View/SurfaceView_AppKit.swift.
import AppKit
import Carbon
import GhosttyKit
import TerminalKit

/// One Ghostty surface. The engine renders with Metal into this view's layer. It has no PTY or child of its own
/// (host-managed, vendor patch 0002): its `HostFeed` links it to a shell that coral-pty-host owns, so the shell can
/// outlive the window and the app.
final class SurfaceView: NSView, @preconcurrency NSTextInputClient, CoolableSurface {
    private let runtime: GhosttyRuntime
    private(set) var surface: ghostty_surface_t?

    /// The coral-pty-host session this surface shows.
    let session: UUID
    /// The folder the shell started in, and the one it last reported (OSC 7): where a relative path on screen is.
    let startFolder: String
    private(set) var shellFolder: String?
    /// The link under the pointer and, while ⌘ is down, every link on screen (`SurfaceView+Links`).
    let links = LinkHover()
    var hoverWork: DispatchWorkItem?
    /// Keeps `links.marks` where the pasted images' placeholders are while the tab shows and has images (T5.7).
    var imageWatch: ImageMarkWatch?
    /// Keeps `links.commands` under the "! command" lines the agent asked for while its tab shows (AC1).
    var commandWatch: AskedCommandWatch?

    /// True once the feed reported its session gone (Ghostty's child exited). The session is then over, or its host
    /// is, so closing this one must not end it. The runtime sets it, from whichever thread Ghostty reports on.
    var attachExited: Bool { attachExit.isSet }
    let attachExit = AttachExitFlag()

    /// The surface's link to its session, asking for the shared ring.
    private let feed: HostFeed

    /// Cell size in pixels, from GHOSTTY_ACTION_CELL_SIZE. Places the IME candidate window.
    var cellSize: CGSize = .zero

    /// How far each of the view's edges lies outside what its pane shows of it. A look that gives the terminal less
    /// room than the engine's own (L7, `terminal_padding`) is shown by a pane that cuts the view's edges off; what
    /// sits in a corner keeps clear of the cut.
    var cut = CGSize.zero {
        didSet {
            if cut != oldValue { secureBadge.place(in: shownBounds, scale: window?.backingScaleFactor ?? 2) }
        }
    }

    private var shownBounds: CGRect { bounds.insetBy(dx: cut.width, dy: cut.height) }

    private var focused = false
    private var visible: Bool?
    /// How it looks now (its look's engine lines, the app config they go over) and how it looked when the engine
    /// last drew it on screen. While they differ and it doesn't show, its layer holds no frame of this look (none at
    /// all before it first shows, which may be anything), so the pane covers it with its own fill (`SurfaceContainer`).
    private var look = Look()
    private var drawnLook: Look?

    struct Look: Equatable {
        var lines: String?
        var config = 0
    }

    /// Posted with the surface when `staleInLayer` may have changed. Any pane showing it reads it again.
    static let layerChanged = Notification.Name("SurfaceView.layerChanged")

    /// Whether its layer holds no frame of how it looks now: never drawn on screen, or drawn in another look.
    var staleInLayer: Bool { drawnLook != look }
    /// T1.5: off screen past `HiddenSurfaces.warmFor`, so the engine treats it as hidden.
    private var cold = false
    /// A size for the engine waits for the next turn of the run loop (`setFrameSize`).
    private var sizePending = false
    #if DEBUG || CORAL_GATE
    /// Render hook (`showSampleOutput`): a render is taken of a window that sits under every other one, so from the
    /// sample lines on this surface is drawn whatever covers its window.
    private var drawsWhileCovered = false
    /// The gate's `drawAlways`: drawn however covered its window is, minimized too, while it is in one.
    private var drawsInAnyWindow = false
    #endif
    /// Gate runs (`-CoralTerminalGateBefore 1`): output is never paced, as before T1.5.
    static var pacing = true
    private var cursor: NSCursor = .iBeam
    private var markedText = NSMutableAttributedString()
    private var surrogates = SurrogateJoiner()
    private var pressedKeys = PressedKeys()

    /// Non-nil only while keyDown runs interpretKeyEvents, to collect what the input method commits.
    private var keyTextAccumulator: [String]?
    /// Set when the input method handed this keyDown's key back as a command (`doCommand`). Korean commits on
    /// Return and then passes the Return on; Japanese consumes it, and never calls doCommand.
    private var inputMethodPassedKeyOn = false

    /// Watches this surface's session for password prompts (`PTYHostClient.watch`) while the feed runs.
    private var inputWatch: SessionWatch?
    /// The host's word: the session's terminal waits for a password and this window is attached to it.
    private var hostPassword = false
    /// Set by Ghostty's secure-input action; cleared when the host reports a new prompt state or the watch stops.
    private var secureOverride: Bool?
    private let secureBadge = SecureInputBadge()
    /// T1.9: a command suggestion's grey text and its chip (`SurfaceView+Suggestions`).
    let suggestionOverlay = SuggestionOverlay()
    var suggestionTooltip: NSView.ToolTipTag?
    /// T1.9 (AC3): zsh's Tab choices, in a list under the cursor.
    let choiceList = ChoiceListController()

    /// Timestamp of a ⌘/⌃ event performKeyEquivalent passed on, so doCommand can send it back to keyDown
    /// when AppKit turns it into a command instead (⌘. becomes cancelOperation:, for example).
    private var lastPerformKeyEvent: TimeInterval?

    /// `restored`: `session` is one a host still runs (T0.5 reattach), so the surface opens it where it lives.
    /// `command`: a mod's command tab (P2.4), started with no shell; nil starts the login shell.
    init?(runtime: GhosttyRuntime, frame: NSRect, session: UUID, cwd: String, restored: Bool = false,
          command: OpenRequest.Create.Command? = nil) {
        self.runtime = runtime
        self.session = session
        startFolder = cwd
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        guard let feed = HostFeed(session: session, cwd: cwd, socketPath: PTYHostClient.socketPath,
                                  hostExecutable: PTYHostClient.hostExecutable, termProgramVersion: version,
                                  lang: PTYHostClient.shellLanguage(),
                                  route: PTYHostClient.feedRoute(for: session, restored: restored), command: command)
        else { return nil }
        self.feed = feed
        super.init(frame: frame)

        var config = ghostty_surface_config_new()
        config.platform_tag = GHOSTTY_PLATFORM_MACOS
        config.platform = ghostty_platform_u(
            macos: ghostty_platform_macos_s(nsview: Unmanaged.passUnretained(self).toOpaque()))
        // Unretained: the runtime's registry is weak and the surface is freed before the view goes away.
        config.userdata = Unmanaged.passUnretained(self).toOpaque()
        config.scale_factor = Double(NSScreen.main?.backingScaleFactor ?? 2)
        config.context = GHOSTTY_SURFACE_CONTEXT_WINDOW
        // No command: the surface has no child of its own and waits for the host's output (vendor patch 0002).
        feed.configure(&config)
        config.wait_after_command = true
        let created = cwd.withCString { cwd in
            config.working_directory = cwd
            return ghostty_surface_new(runtime.app, &config)
        }
        guard let created else {
            GhosttyRuntime.log.error("ghostty_surface_new failed")
            return nil
        }
        surface = created
        // Nothing is drawn before it is in a window: a frame drawn now would be in the colors of this moment, before
        // the pane's look reaches it, and a covered window would keep it (G2: a white terminal in Dark). Its window
        // says whether it shows (`windowOcclusionChanged`); a covered pane shows its own fill until then (`staleInLayer`).
        ghostty_surface_set_occlusion(created, false)
        feed.start(surface: created)
        runtime.register(self)
        updateTrackingAreas()
        registerForDraggedTypes(Array(Self.dropTypes))
        // Ghostty has made this a layer-hosting view by now; the lock rides on its layer.
        layer?.addSublayer(secureBadge.layer)
        layer?.addSublayer(suggestionOverlay.layer)
        secureBadge.place(in: shownBounds, scale: window?.backingScaleFactor ?? 2)
        inputWatch = PTYHostClient.watch(session: session) { [weak self] password in
            self?.hostPasswordChanged(password)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Frees the surface, which hangs up its shell. Safe to call more than once.
    func teardown() {
        stopWatchingInput()
        HiddenSurfaces.shared.gone(self)
        guard let surface else { return }
        self.surface = nil
        updateSecureInput()
        runtime.unregister(self)
        // The feed calls into the surface from its own thread: it must be gone first. One stuck past its timeout
        // keeps the surface, and the feed with it (`stopFeed`): a leak, never a use after free.
        guard stopFeed() else { return }
        ghostty_surface_free(surface)
    }

    isolated deinit {
        inputWatch?.cancel()
        SecureInput.shared.set(false, for: self)
        // Normally teardown() already ran when the window closed. If not, the surface still holds this
        // view's unretained pointer, so free it now. Isolated so the free always runs on the main actor.
        if let surface {
            runtime.unregister(self)
            if stopFeed() { ghostty_surface_free(surface) }
        }
    }

    /// Stops the feed before its surface is freed. False when it didn't stop in time: the surface then stays, and so
    /// must the feed, because the surface's termio thread still calls it (its callbacks hold it unretained).
    private func stopFeed() -> Bool {
        if feed.stop() { return true }
        _ = Unmanaged.passRetained(feed)
        return false
    }

    func closeWindow() {
        if let window { window.close() } else { teardown() }
    }

    /// After the feed reported its session gone (the shell ended, or something failed: host gone, session closed):
    /// true only when the shell ended, the one case whose window should close. The host's exit frame says so.
    var shellEnded: Bool { feed.ended }

    /// Runs `seen` once, on the feed's thread, after the next output is on the screen; nil takes the ask back
    /// (`HostFeed.onNextOutput`). The engine draws with Metal from its own thread and never says a frame changed.
    func onNextOutput(_ seen: (@Sendable () -> Void)?) { feed.onNextOutput(seen) }
    func onNextCommandOutput(_ seen: (@Sendable () -> Void)?) { feed.onNextCommandOutput(seen) }

    // MARK: Window, size, scale, occlusion, focus

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        updatePace()
        guard let window else {
            choiceList.hide(animated: false)
            HiddenSurfaces.shared.left(self)
            return
        }
        cold = false
        HiddenSurfaces.shared.shown(self)
        center.addObserver(self, selector: #selector(windowOcclusionChanged),
                           name: NSWindow.didChangeOcclusionStateNotification, object: window)
        center.addObserver(self, selector: #selector(windowKeyChanged),
                           name: NSWindow.didBecomeKeyNotification, object: window)
        center.addObserver(self, selector: #selector(windowKeyChanged),
                           name: NSWindow.didResignKeyNotification, object: window)
        center.addObserver(self, selector: #selector(windowScreenChanged),
                           name: NSWindow.didChangeScreenNotification, object: window)
        windowScreenChanged()
        windowOcclusionChanged()
    }

    override func setFrameSize(_ newSize: NSSize) {
        // T1.9: the cursor moves with a resize; the host reads the line again after the shell redraws it.
        if newSize != frame.size {
            hideSuggestion()
            choiceList.hide(animated: false)
        }
        super.setFrameSize(newSize)
        // Never inside a layout pass (T1.5, from cmux): the engine hears the size on the next turn of the run loop,
        // once however many times the frame moved (a live window resize sets it on every pass).
        if !sizePending {
            sizePending = true
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.flushSize() }
            }
        }
        secureBadge.place(in: shownBounds, scale: window?.backingScaleFactor ?? 2)
    }

    /// Tells the engine a size still waiting (`setFrameSize`) now, for code that reads the grid right after a resize.
    func flushSize() {
        guard sizePending else { return }
        sizePending = false
        updateSurfaceSize()
        imageWatch?.screenChanged()
    }

    private func updateSurfaceSize() {
        guard let surface else { return }
        // Ghostty wants framebuffer pixels, not points.
        let px = convertToBacking(NSRect(origin: .zero, size: bounds.size)).size
        // An empty view first, the usual case of no room: nothing is asked of the engine for it.
        guard px.width >= 1, px.height >= 1 else { return }
        let grid = ghostty_surface_size(surface)
        let around = convertToBacking(NSRect(origin: .zero, size: Self.gridInset)).size
        guard Self.hasRoom(px, cell: CGSize(width: CGFloat(grid.cell_width_px), height: CGFloat(grid.cell_height_px)),
                           around: around) else { return }
        ghostty_surface_set_size(surface, UInt32(max(px.width, 0)), UInt32(max(px.height, 0)))
    }

    /// Whether a view of `px` pixels is a size to tell the engine: room for one cell at least, inside the engine's
    /// own room around its text (`around`, on each side). A pane that takes a surface before its own first layout
    /// gives it an empty frame for a moment. The engine makes a grid of one cell of anything smaller than a cell and
    /// tells the shell, and zsh, told a moment later that its terminal grew back, goes up one row for each letter of
    /// its prompt and erases from there down: the lines above the prompt are gone. With no room the grid stays as it
    /// was, as a tab's does while another tab shows.
    nonisolated static func hasRoom(_ px: CGSize, cell: CGSize, around: CGSize) -> Bool {
        px.width >= max(cell.width, 1) + 2 * around.width && px.height >= max(cell.height, 1) + 2 * around.height
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let window {
            // We scale the content ourselves, so stop Core Animation from scaling the layer too.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.contentsScale = window.backingScaleFactor
            CATransaction.commit()
            secureBadge.place(in: shownBounds, scale: window.backingScaleFactor)
        }
        guard let surface else { return }
        let fallback = window?.backingScaleFactor ?? 1
        let fb = convertToBacking(bounds)
        let xScale = bounds.width > 0 ? fb.width / bounds.width : fallback
        let yScale = bounds.height > 0 ? fb.height / bounds.height : fallback
        ghostty_surface_set_content_scale(surface, xScale, yScale)
        updateSurfaceSize()
    }

    @objc private func windowScreenChanged() {
        guard let surface, let screen = window?.screen else { return }
        // Drives the display link, so vsync follows the screen the window is on.
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        ghostty_surface_set_display_id(surface, number?.uint32Value ?? 0)
        // The new screen may have another scale; backing-change callbacks don't always fire for it.
        viewDidChangeBackingProperties()
    }

    /// Cooled after a while off screen (`HiddenSurfaces`).
    func cool() {
        guard window == nil, !cold else { return }
        cold = true
        windowOcclusionChanged()
    }

    /// Whether the engine should draw: on screen in a window macOS shows (a minimized or covered window doesn't
    /// count), or off screen but still warm.
    @objc private func windowOcclusionChanged() {
        guard let surface else { return }
        let onScreen: Bool
        if let window { onScreen = window.occlusionState.contains(.visible) } else if cold { onScreen = false } else { return }
        #if DEBUG || CORAL_GATE
        let isVisible = drawsWhileCovered || (drawsInAnyWindow && window != nil) || onScreen
        #else
        let isVisible = onScreen
        #endif
        guard isVisible != visible else { return }
        tellShows(isVisible)
    }

    /// Tells the engine whether it draws, and the panes whether its layer is of its look now.
    private func tellShows(_ isVisible: Bool) {
        guard let surface else { return }
        visible = isVisible
        updatePace()
        GhosttyRuntime.log.debug("Surface \(isVisible ? "visible" : "occluded", privacy: .public)")
        // Lets the renderer stop drawing for hidden windows.
        ghostty_surface_set_occlusion(surface, isVisible)
        if isVisible { drewInLook() }
    }

    /// The engine was given new lines or a new config (`GhosttyRuntime`): drawn in them at once while it shows;
    /// covered, its layer keeps the old look until it shows again.
    func lookChanged(lines: String?, config: Int) {
        let now = Look(lines: lines, config: config)
        guard now != look else { return }
        look = now
        if visible == true { drewInLook() } else { NotificationCenter.default.post(name: Self.layerChanged, object: self) }
    }

    private func drewInLook() {
        guard drawnLook != look else { return }
        drawnLook = look
        NotificationCenter.default.post(name: Self.layerChanged, object: self)
    }

    @objc private func windowKeyChanged() {
        if window?.isKeyWindow != true { choiceList.hide() }
        setFocused(window?.isKeyWindow == true && window?.firstResponder === self)
        updateSecureInput()
    }

    /// Told when a click lands in the surface: a split's other side becomes the open tab (T1.2). Only a click, never
    /// the keyboard moving here on its own: the window moving it back to the open side would flip the open tab,
    /// which moves it again, a loop (the cursors flickered, and a click on another tab bounced back).
    var onClick: (@MainActor () -> Void)?

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result { setFocused(window?.isKeyWindow ?? false) }
        return result
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result {
            choiceList.hide()
            setFocused(false)
        }
        return result
    }

    private func setFocused(_ value: Bool) {
        guard let surface, value != focused else { return }
        focused = value
        // Releases of keys held as focus left may never come here.
        if !value { pressedKeys.reset() }
        // Ghostty reports focus in/out (mode 1004) and stops the cursor blink.
        ghostty_surface_set_focus(surface, value)
        updatePace()
        updateSecureInput()
    }

    /// T1.5: drawn but not focused (the other side of a split, every tab while another app is in front), its output
    /// goes in about 30 times a second at most. Not drawn (off screen, a covered or minimized window), pacing would
    /// only add wakeups (measured: 462 against 278 a second for 10 hidden tabs streaming).
    private func updatePace() {
        feed.pace(Self.pacing && !focused && window != nil && visible == true)
    }

    #if DEBUG || CORAL_GATE
    /// Gate hook (`-CoralTerminalGateDraw 1`): the engine draws this surface as if it were on screen, however covered
    /// its window is, so a run in the background measures a visible tab's drawing.
    func drawAlways() {
        drawsInAnyWindow = true
        windowOcclusionChanged()
    }
    #endif

    // MARK: Secure Input

    /// The feed ended, or the surface is going: stop watching, and let go of Secure Input.
    func stopWatchingInput() {
        inputWatch?.cancel()
        inputWatch = nil
        // A binding's forced on belonged to that session; it must not outlive it.
        secureOverride = nil
        hostPasswordChanged(false)
    }

    private func hostPasswordChanged(_ password: Bool) {
        if password != hostPassword { secureOverride = nil }
        hostPassword = password
        updateSecureInput()
    }

    /// A password is being typed here, focused or not: the session's terminal waits for one, or a binding turned
    /// secure input on for it. A mod's screen read hides the tab then (docs/39 section 7.2); a binding's off never
    /// clears the host's word.
    var waitsForPassword: Bool { hostPassword || secureOverride == true }

    /// Ghostty's secure-input action (a binding): on, off or toggle, for this surface until the prompt state changes.
    func secureInputAction(_ action: ghostty_action_secure_input_e) {
        secureOverride = SecureInputPolicy.override(after: action, inEffect: secureOverride ?? hostPassword)
        updateSecureInput()
    }

    /// On only while typing goes here and the session waits for a password; the lock shows while it's on.
    private func updateSecureInput() {
        let on = surface != nil && SecureInputPolicy.wanted(
            focused: focused, windowIsKey: window?.isKeyWindow == true, password: hostPassword, override: secureOverride)
        SecureInput.shared.set(on, for: self)
        secureBadge.show(on)
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, .activeAlways],
            owner: self, userInfo: nil))
        super.updateTrackingAreas()
    }

    override func resetCursorRects() {
        // Faded out under a pane (a file, Changes, a preview at full width): the pane's own cursor wins.
        guard !isFadedOut else { return }
        addCursorRect(bounds, cursor: cursor)
        // A link under the pointer (`SurfaceView+Links`) takes the hand.
        if let link = hoveredLinkRect { addCursorRect(link, cursor: .pointingHand) }
    }

    func setMouseShape(_ shape: ghostty_action_mouse_shape_e) {
        cursor = switch shape {
        case GHOSTTY_MOUSE_SHAPE_TEXT: .iBeam
        case GHOSTTY_MOUSE_SHAPE_VERTICAL_TEXT: .iBeamCursorForVerticalLayout
        case GHOSTTY_MOUSE_SHAPE_POINTER: .pointingHand
        case GHOSTTY_MOUSE_SHAPE_CROSSHAIR: .crosshair
        case GHOSTTY_MOUSE_SHAPE_GRAB: .openHand
        case GHOSTTY_MOUSE_SHAPE_GRABBING: .closedHand
        case GHOSTTY_MOUSE_SHAPE_CONTEXT_MENU: .contextualMenu
        case GHOSTTY_MOUSE_SHAPE_COPY: .dragCopy
        case GHOSTTY_MOUSE_SHAPE_ALIAS: .dragLink
        case GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED, GHOSTTY_MOUSE_SHAPE_NO_DROP: .operationNotAllowed
        case GHOSTTY_MOUSE_SHAPE_EW_RESIZE, GHOSTTY_MOUSE_SHAPE_COL_RESIZE: .resizeLeftRight
        case GHOSTTY_MOUSE_SHAPE_NS_RESIZE, GHOSTTY_MOUSE_SHAPE_ROW_RESIZE: .resizeUpDown
        default: .arrow
        }
        window?.invalidateCursorRects(for: self)
    }

    private func sendButton(_ state: ghostty_input_mouse_state_e, _ button: ghostty_input_mouse_button_e,
                            _ event: NSEvent) -> Bool {
        guard let surface else { return false }
        return ghostty_surface_mouse_button(surface, state, button, GhosttyInput.mods(event.modifierFlags))
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
        // T1.9: the suggestion's chip opens its menu, and the click goes no further.
        choiceList.hide()
        if suggestionMouseDown(event) { return }
        // ⌘-click on a file name opens it on the right, as a link the program drew does (Ghostty's own ⌘-click
        // covers those and web addresses). On a pasted image's "[Image #N]" it opens Quick Look (T5.7); on a command
        // the agent asked for, it pastes it (AC1) and the click goes no further.
        if event.modifierFlags.contains(.command), let spot = link(at: convert(event.locationInWindow, from: nil)) {
            switch spot.link {
            case .file: openOnRight(spot.link)
            case .web(let url) where TerminalSettings.shared.previewOpensLinks && PreviewPolicy.isLocal(url):
                // Settings › General › Preview: a localhost link opens beside the tab, not in the browser.
                setHovered(nil)
                openPreview(url)
                return
            case .image(let image):
                setHovered(nil)
                quickLook(image, from: spot.rect)
            case .command(let command):
                // Paste, never Run: the quick way puts the command in the prompt for the person to send (AC1).
                setHovered(nil)
                pasteCommand(command)
                return
            case .sql(let sql):
                // Opens the editor; nothing runs from here (SQ1).
                setHovered(nil)
                openSQL(sql)
                return
            case .web, .rule, .fileAdd: break
            }
        }
        _ = sendButton(GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, event)
    }

    override func mouseUp(with event: NSEvent) {
        _ = sendButton(GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, event)
        if let surface { ghostty_surface_mouse_pressure(surface, 0, 0) }
    }

    /// Who answers a right-click (L11): the window shows Coral's own menu, or the one its layout's mod draws. Set once
    /// by the app; without it only a link has a menu.
    static var rightClicked: (@MainActor (SurfaceView, NSEvent, TerminalLink?) -> Void)?
    /// A right-click goes to the program while it takes the mouse: ticked for this terminal from its menu (herdr's
    /// `terminal.right_click`). ⇧ right-click opens the menu still.
    var rightClicksToProgram = false
    /// The last right press went to the program, so its release does too.
    private var rightPressSent = false

    /// The menu first, even over a program that takes the mouse (the user, 2026-11-14, herdr's way): an agent's
    /// screen may take it, and then its tab would have no menu at all.
    static func menuOpens(toProgram: Bool, captured: Bool, shift: Bool) -> Bool {
        !(toProgram && captured && !shift)
    }

    override func rightMouseDown(with event: NSEvent) {
        onClick?()
        let captured = surface.map { ghostty_surface_mouse_captured($0) } ?? false
        guard Self.menuOpens(toProgram: rightClicksToProgram, captured: captured, shift: event.modifierFlags.contains(.shift)) else {
            rightPressSent = sendButton(GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT, event)
            if !rightPressSent { super.rightMouseDown(with: event) }
            return
        }
        rightPressSent = false
        // A link under the pointer puts its own items first, unless the program takes the mouse.
        let spot = captured ? nil : link(at: convert(event.locationInWindow, from: nil))
        if spot != nil { setHovered(nil) }
        if let answer = Self.rightClicked {
            answer(self, event, spot?.link)
        } else if let spot {
            NSMenu.popUpContextMenu(linkMenu(spot.link), with: event, for: self)
        }
    }

    override func rightMouseUp(with event: NSEvent) {
        guard rightPressSent else { return }
        rightPressSent = false
        if !sendButton(GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT, event) { super.rightMouseUp(with: event) }
    }

    /// Whether text is selected: Copy is offered then.
    var hasSelection: Bool { surface.map { ghostty_surface_has_selection($0) } ?? false }

    /// Clears what shows, as Ghostty's own Clear does; the shell keeps its line.
    func clearScreen() { performBinding("clear_screen") }

    override func otherMouseDown(with event: NSEvent) {
        _ = sendButton(GHOSTTY_MOUSE_PRESS, GhosttyInput.mouseButton(event.buttonNumber), event)
    }

    override func otherMouseUp(with event: NSEvent) {
        _ = sendButton(GHOSTTY_MOUSE_RELEASE, GhosttyInput.mouseButton(event.buttonNumber), event)
    }

    /// Drawn at no opacity: a pane covers the tab (`ChangesSplit` fades the chat out at full width). Tracking areas
    /// and cursor rects don't care what's on top, so the terminal would still take the pointer under the pane: its
    /// hover and I-beam fought a video's controls there and hid them.
    private var isFadedOut: Bool {
        var view: NSView? = self
        while let current = view {
            if current.isHidden || current.alphaValue < 0.01 { return true }
            view = current.superview
        }
        return false
    }
    private var wasFadedOut = false

    override func mouseMoved(with event: NSEvent) {
        guard let surface else { return }
        let faded = isFadedOut
        if faded != wasFadedOut {
            wasFadedOut = faded
            window?.invalidateCursorRects(for: self)
            // Gone under the pane: as if the pointer left.
            if faded { ghostty_surface_mouse_pos(surface, -1, -1, GhosttyInput.mods(event.modifierFlags)); pointerLeft() }
        }
        if faded, NSEvent.pressedMouseButtons == 0 { return }
        // AppKit's origin is bottom-left; Ghostty's is top-left.
        let pos = convert(event.locationInWindow, from: nil)
        ghostty_surface_mouse_pos(surface, pos.x, bounds.height - pos.y, GhosttyInput.mods(event.modifierFlags))
        pointerMoved(to: pos)
    }

    override func mouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    override func rightMouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    override func otherMouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseExited(with event: NSEvent) {
        // Drags keep reporting through mouseDragged after the pointer leaves.
        guard let surface, NSEvent.pressedMouseButtons == 0 else { return }
        ghostty_surface_mouse_pos(surface, -1, -1, GhosttyInput.mods(event.modifierFlags))
        pointerLeft()
    }

    override func scrollWheel(with event: NSEvent) {
        choiceList.hide()
        guard let surface else { return }
        var x = event.scrollingDeltaX
        var y = event.scrollingDeltaY
        let precise = event.hasPreciseScrollingDeltas
        if precise {
            // Ghostty's own multiplier: trackpad deltas feel slow 1:1.
            x *= 2
            y *= 2
        }
        ghostty_surface_mouse_scroll(surface, x, y,
                                     GhosttyInput.scrollMods(precise: precise, momentum: event.momentumPhase))
        imageWatch?.screenChanged()
        // The SQL's border and buttons go with the rows they are on.
        commandWatch?.sqlScrolled(byProgram: ghostty_surface_mouse_captured(surface))
    }

    override func pressureChange(with event: NSEvent) {
        guard let surface else { return }
        ghostty_surface_mouse_pressure(surface, UInt32(event.stage), Double(event.pressure))
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        guard let surface else {
            interpretKeyEvents([event])
            return
        }
        // T1.9: an open Tab list takes ↑ ↓ ↵ and esc; the accept key takes a suggestion's grey text.
        if choicesKeyDown(event) { return }
        if suggestionKeyDown(event) { return }
        // Return may send a pasted image: read from the screen as it is before the key goes in (T5.7).
        if event.keyCode == 36 || event.keyCode == 76 { returnPressed(event) }
        // ⌘V that no menu took would reach the engine's own paste binding, which knows only text: it goes the
        // way Edit › Paste does, so an image alone on the clipboard is pasted as its path here too.
        if event.charactersIgnoringModifiers == "v", !event.isARepeat,
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command {
            paste(nil)
            return
        }

        // Settings like macos-option-as-alt change which modifiers take part in translating the key.
        let translationMods = KeyText.translationFlags(
            event: event.modifierFlags,
            ghostty: GhosttyInput.flags(ghostty_surface_key_translation_mods(surface, GhosttyInput.mods(event.modifierFlags))))
        // Reuse the original event when nothing changed: Korean input breaks on a copy.
        let translationEvent: NSEvent
        if translationMods == event.modifierFlags {
            translationEvent = event
        } else {
            translationEvent = NSEvent.keyEvent(
                with: event.type, location: event.locationInWindow, modifierFlags: translationMods,
                timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
                characters: event.characters(byApplyingModifiers: translationMods) ?? "",
                charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
                isARepeat: event.isARepeat, keyCode: event.keyCode) ?? event
        }

        let action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
        keyTextAccumulator = []
        inputMethodPassedKeyOn = false
        defer { keyTextAccumulator = nil }

        let markedTextBefore = markedText.length > 0
        let layoutBefore = markedTextBefore ? nil : Self.keyboardLayoutID
        lastPerformKeyEvent = nil

        interpretKeyEvents([translationEvent])

        let layoutChanged = !markedTextBefore && layoutBefore != Self.keyboardLayoutID
        if !layoutChanged { syncPreedit(clearIfNeeded: markedTextBefore) }
        let steps = KeyText.plan(
            markedBefore: markedTextBefore, markedAfter: markedText.length > 0, layoutChanged: layoutChanged,
            committed: keyTextAccumulator ?? [], keyCharacters: translationEvent.ghosttyCharacters,
            eventCharacters: event.characters,
            replaysAfterCommit: KeyText.replaysAfterCommit(keyCode: event.keyCode, flags: event.modifierFlags)
                || inputMethodPassedKeyOn)
        for step in steps {
            switch step {
            case .committed(let text):
                sendCommittedText(text)
            case .key(let text, let composing):
                pressedKeys.pressed(event.keyCode)
                _ = keyAction(action, event: event, translationEvent: translationEvent, text: text, composing: composing)
            }
        }
    }

    override func keyUp(with event: NSEvent) {
        // Only keys whose press Ghostty saw: a menu shortcut's lone release would reach kitty-protocol programs.
        guard pressedKeys.released(event.keyCode) else { return }
        _ = keyAction(GHOSTTY_ACTION_RELEASE, event: event)
    }

    override func flagsChanged(with event: NSEvent) {
        commandChanged(event.modifierFlags.contains(.command))
        let mod: UInt32
        switch event.keyCode {
        case 0x39: mod = GHOSTTY_MODS_CAPS.rawValue
        case 0x38, 0x3C: mod = GHOSTTY_MODS_SHIFT.rawValue
        case 0x3B, 0x3E: mod = GHOSTTY_MODS_CTRL.rawValue
        case 0x3A, 0x3D: mod = GHOSTTY_MODS_ALT.rawValue
        case 0x37, 0x36: mod = GHOSTTY_MODS_SUPER.rawValue
        default: return
        }
        if hasMarkedText() { return }

        // A press only if this side's key is the one down; otherwise it's the release of this side.
        var action = GHOSTTY_ACTION_RELEASE
        if GhosttyInput.mods(event.modifierFlags).rawValue & mod != 0 {
            let raw = event.modifierFlags.rawValue
            let sidePressed = switch event.keyCode {
            case 0x3C: raw & UInt(NX_DEVICERSHIFTKEYMASK) != 0
            case 0x3E: raw & UInt(NX_DEVICERCTLKEYMASK) != 0
            case 0x3D: raw & UInt(NX_DEVICERALTKEYMASK) != 0
            case 0x36: raw & UInt(NX_DEVICERCMDKEYMASK) != 0
            default: true
            }
            if sidePressed { action = GHOSTTY_ACTION_PRESS }
        }
        _ = keyAction(action, event: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, focused else { return false }
        let equivalent: String
        switch event.charactersIgnoringModifiers {
        case "\r":
            // ⌃Return goes to the shell, not to a default button.
            guard event.modifierFlags.contains(.control) else { return false }
            equivalent = "\r"
        case "/":
            // ⌃/ beeps in AppKit; terminals treat it as ⌃_.
            guard event.modifierFlags.contains(.control),
                  event.modifierFlags.isDisjoint(with: [.shift, .command, .option]) else { return false }
            equivalent = "_"
        default:
            // Synthetic events (timestamp 0) are AppKit re-dispatching something it already handled.
            if event.timestamp == 0 { return false }
            if !event.modifierFlags.contains(.command) && !event.modifierFlags.contains(.control) {
                lastPerformKeyEvent = nil
                return false
            }
            // ⌘ shortcuts go to the menu first (Copy, Paste, New Window, Quit). AppKit sends the ones
            // nobody claims to keyDown, where Ghostty's own bindings still apply.
            if let last = lastPerformKeyEvent, last == event.timestamp {
                lastPerformKeyEvent = nil
                equivalent = event.characters ?? ""
                break
            }
            lastPerformKeyEvent = event.timestamp
            return false
        }
        guard let finalEvent = NSEvent.keyEvent(
            with: .keyDown, location: event.locationInWindow, modifierFlags: event.modifierFlags,
            timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
            characters: equivalent, charactersIgnoringModifiers: equivalent,
            isARepeat: event.isARepeat, keyCode: event.keyCode) else { return false }
        keyDown(with: finalEvent)
        return true
    }

    private func keyAction(_ action: ghostty_input_action_e, event: NSEvent, translationEvent: NSEvent? = nil,
                           text: String? = nil, composing: Bool = false) -> Bool {
        guard let surface else { return false }
        var ev = event.ghosttyKeyEvent(action, translationMods: translationEvent?.modifierFlags)
        ev.composing = composing
        guard let text = text?.ghosttyKeyText else { return ghostty_surface_key(surface, ev) }
        return text.withCString { ptr in
            ev.text = ptr
            return ghostty_surface_key(surface, ev)
        }
    }

    /// Text an input method committed (or dictation, or the character viewer). Sent as a key event with no key,
    /// never as a paste, so programs see it as typed.
    /// Always a press: committed text has no key behind it, so it never repeats or releases.
    private func sendCommittedText(_ text: String) {
        guard let surface, !text.isEmpty else { return }
        var ev = ghostty_input_key_s()
        ev.action = GHOSTTY_ACTION_PRESS
        ev.mods = GHOSTTY_MODS_NONE
        ev.consumed_mods = GHOSTTY_MODS_NONE
        text.withCString { ptr in
            ev.text = ptr
            _ = ghostty_surface_key(surface, ev)
        }
    }

    private func syncPreedit(clearIfNeeded: Bool = true) {
        guard let surface else { return }
        if markedText.length > 0 {
            let str = markedText.string
            str.withCString { ghostty_surface_preedit(surface, $0, UInt(str.utf8.count)) }
        } else if clearIfNeeded {
            ghostty_surface_preedit(surface, nil, 0)
        }
    }

    private static var keyboardLayoutID: String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let id = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(id).takeUnretainedValue() as String
    }

    // MARK: NSTextInputClient

    func hasMarkedText() -> Bool { markedText.length > 0 }

    func markedRange() -> NSRange {
        markedText.length > 0 ? NSRange(location: 0, length: markedText.length) : NSRange()
    }

    func selectedRange() -> NSRange {
        guard let surface else { return NSRange() }
        var text = ghostty_text_s()
        guard ghostty_surface_read_selection(surface, &text) else { return NSRange() }
        defer { ghostty_surface_free_text(surface, &text) }
        return NSRange(location: Int(text.offset_start), length: Int(text.offset_len))
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        switch string {
        case let v as NSAttributedString: markedText = NSMutableAttributedString(attributedString: v)
        case let v as String: markedText = NSMutableAttributedString(string: v)
        default: return
        }
        // Outside keyDown (a layout switch mid-composition, say) nobody else will sync it.
        if keyTextAccumulator == nil { syncPreedit() }
    }

    func unmarkText() {
        guard markedText.length > 0 else { return }
        markedText.mutableString.setString("")
        syncPreedit()
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        nil
    }

    func characterIndex(for point: NSPoint) -> Int { 0 }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let surface else { return NSRect(origin: frame.origin, size: .zero) }
        // Ghostty knows where the cursor is, in top-left-origin view points.
        var x = 0.0, y = 0.0, width = Double(cellSize.width), height = Double(cellSize.height)
        ghostty_surface_ime_point(surface, &x, &y, &width, &height)
        if range.length == 0, width > 0 {
            // An empty range is a caret: dictation's microphone sits at it, so give it no width (Ghostty #8493).
            // ime_point gives the cursor cell's midpoint; the caret sits at the cell's left edge.
            width = 0
            x += -cellSize.width / 2 + cellSize.width * Double(KeyText.columns(markedText.string, utf16Prefix: range.location))
        }
        let viewRect = NSRect(x: x, y: bounds.height - y, width: width, height: max(height, cellSize.height))
        let windowRect = convert(viewRect, to: nil)
        return window?.convertToScreen(windowRect) ?? windowRect
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        guard NSApp.currentEvent != nil else { return }
        let chars: String
        switch string {
        case let v as NSAttributedString: chars = surrogates.join(v.string as NSString)
        case let v as String: chars = surrogates.join(v as NSString)
        default: return
        }
        unmarkText()
        if keyTextAccumulator != nil {
            if !chars.isEmpty { keyTextAccumulator?.append(chars) }
        } else {
            sendCommittedText(chars)
        }
    }

    /// Swallows unbound selectors (no beep) and returns a ⌘/⌃ key AppKit turned into a command
    /// back to keyDown so it still reaches the shell. During keyDown it notes that the input method passed the key
    /// on, so a key that also committed text still reaches the shell (`KeyText.plan`).
    override func doCommand(by selector: Selector) {
        if keyTextAccumulator != nil { inputMethodPassedKeyOn = true }
        if let last = lastPerformKeyEvent, let current = NSApp.currentEvent, last == current.timestamp {
            NSApp.sendEvent(current)
        }
    }

    // MARK: Edit menu

    /// Pastes `text` as a ⌘V of it would, leaving the clipboard alone (`GhosttyRuntime.paste`): a shell at its
    /// prompt keeps it in the line to edit or run, and text that could run on its own asks first.
    func pasteGuarded(_ text: String) {
        guard surface != nil, !text.isEmpty else { return }
        runtime.paste(text, into: self) { performBinding("paste_from_clipboard") }
    }

    /// Set once the shell reported its folder (OSC 7), which Coral's shell integration does just before each prompt.
    private(set) var shellReported = false
    /// Told the folder each time the shell reports one, before each prompt (T2.11 watches for a cloned repo).
    var folderReported: ((String) -> Void)?

    /// Told when ⌘V puts in what Copy mention copied (T5.24).
    var mentionPasted: ((AgentMention) -> Void)?

    func shellReportedFolder(_ folder: String?) {
        shellReported = true
        if let folder, !folder.isEmpty {
            // Ghostty hands the path, or a file URL when the report was one.
            shellFolder = folder.hasPrefix("file://") ? (URL(string: folder)?.path ?? folder) : folder
            if let shellFolder { folderReported?(shellFolder) }
        }
    }

    @objc func copy(_ sender: Any?) { performBinding("copy_to_clipboard") }
    /// An image alone on the clipboard goes in as its saved file's path (T5.7, `pasteImage`); all else as ever.
    @objc func paste(_ sender: Any?) {
        if pasteImage(from: NSPasteboard.general) { return }
        if let mention = MentionPasteboard.read() { mentionPasted?(mention) }
        performBinding("paste_from_clipboard")
    }
    @objc override func selectAll(_ sender: Any?) { performBinding("select_all") }

    // MARK: Drop

    /// What a drop takes: files (Finder, a screenshot's thumbnail), an image with no file (a browser's), and text.
    static let dropTypes: Set<NSPasteboard.PasteboardType> = [.fileURL, .png, .tiff, .string]

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard surface != nil, let types = sender.draggingPasteboard.types,
              !Set(types).isDisjoint(with: Self.dropTypes) else { return [] }
        // A drag from Coral's own window (a tab from the strip carries its id as text) is no drop here, but a file.
        if sender.draggingSource != nil, !types.contains(.fileURL) { return [] }
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }

    /// A drop goes in as a ⌘V of it would (`pasteGuarded`), as Terminal and Ghostty take one: files as their
    /// paths (`dropFiles`, which saves a picture as a pasted one is); an image with no file is saved first, as a
    /// pasted one is (`pasteImage`); else the text.
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard surface != nil, draggingEntered(sender) == .copy else { return false }
        let board = sender.draggingPasteboard
        let files = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if !files.isEmpty { return dropFiles(files) }
        if pasteImage(from: board) { return true }
        guard let text = board.string(forType: .string), !text.isEmpty else { return false }
        pasteGuarded(text)
        return true
    }

    /// Coral's view of the history moved (`terminal.scroll`, K3+): to the top, the bottom, or by pages (up is
    /// negative). The program sees nothing of it; on the alternate screen (vim, less) there is no history to move.
    @discardableResult
    func scrollHistory(_ how: CoralAction.TerminalScroll) -> Bool {
        guard surface != nil else { return false }
        switch how {
        case .top: performBinding("scroll_to_top")
        case .bottom: performBinding("scroll_to_bottom")
        case .pages(let n): performBinding("scroll_page_fractional:\(Double(n))")
        }
        return true
    }

    /// What the engine says of a find in this terminal (K3+++, Figma FD1).
    enum SearchNews: Equatable, Sendable {
        /// A find began, with its text when the engine began it.
        case started(String?)
        case ended
        /// How many matches; nil while it doesn't know yet.
        case total(Int?)
        /// Which match is the current one, from 0; nil for none.
        case selected(Int?)
    }

    /// Told what the engine finds while the find bar shows.
    var searchReported: ((SearchNews) -> Void)?

    /// Looks for `text` in the whole history, as typed (an empty text clears the matches, the bar stays).
    func search(_ text: String) { performBinding("search:" + text) }

    /// The next match, or the one before (up the screen).
    func stepSearch(back: Bool) { performBinding(back ? "navigate_search:previous" : "navigate_search:next") }

    /// The find is over: the matches go and the engine stops looking.
    func endSearch() { performBinding("end_search") }

    /// The tab's own text size (⌘+ ⌘−, K3+++): these points, or nil for the engine's own size from Settings.
    func setTextSize(_ points: Double?) {
        guard let points else {
            performBinding("reset_font_size")
            return
        }
        let size = TerminalSettings.clampedSize(points)
        performBinding("set_font_size:\(size == size.rounded() ? String(Int(size)) : String(size))")
    }

    private func performBinding(_ action: String) {
        guard let surface else { return }
        if !ghostty_surface_binding_action(surface, action, UInt(action.utf8.count)) {
            // The name only: a search's text is the person's.
            let name = action.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
            GhosttyRuntime.log.warning("Binding action failed: \(name, privacy: .public)")
        }
    }
}

#if DEBUG
extension SurfaceView {
    /// Render hook (`-SampleTerminalText 1`): draws `text` on the screen as if a program had printed it. Nothing is
    /// typed and nothing reaches the shell.
    func showSampleOutput(_ text: String) {
        guard let surface else { return }
        // A render is taken of a window that sits under every other one, where the engine has stopped drawing: for
        // this surface it draws on, through a move to another pane too (a layout switched to after these lines).
        drawsWhileCovered = true
        tellShows(true)
        let bytes = Array(text.utf8)
        bytes.withUnsafeBufferPointer { ghostty_surface_write_buffer(surface, $0.baseAddress, UInt($0.count)) }
    }

    /// Check hook (`-SampleTerminalDump PATH`): the terminal's size in cells, then every line it holds, scrollback
    /// first, then the screen alone. Each is the engine's own read: what is above the screen is what the first has
    /// before the second begins (a wrapped line is one line in both).
    func sampleDump() -> String {
        guard let surface else { return "no surface\n" }
        func text(_ tag: ghostty_point_tag_e) -> String {
            let selection = ghostty_selection_s(
                top_left: ghostty_point_s(tag: tag, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
                bottom_right: ghostty_point_s(tag: tag, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0),
                rectangle: false)
            var text = ghostty_text_s()
            guard ghostty_surface_read_text(surface, selection, &text) else { return "(not read)" }
            defer { ghostty_surface_free_text(surface, &text) }
            guard let bytes = text.text else { return "" }
            return String(decoding: UnsafeRawBufferPointer(start: bytes, count: Int(text.text_len)), as: UTF8.self)
        }
        let size = ghostty_surface_size(surface)
        return "\(size.columns)x\(size.rows)\n---- every line, scrollback first ----\n\(text(GHOSTTY_POINT_SCREEN))\n"
            + "---- the screen ----\n\(text(GHOSTTY_POINT_ACTIVE))\n"
    }

    /// What a look's terminal colors are for: a prompt, a command's output in the 16 colors, a diff.
    static let sampleOutput: String = {
        let esc = "\u{1B}["
        var lines = ["\(esc)1;34m~/code/core-api\(esc)0m \(esc)35mwt/search-p95\(esc)0m \(esc)32m❯\(esc)0m npm test -- search",
                     "", "\(esc)1m PASS \(esc)0m src/search/query.test.ts \(esc)90m(1.82 s)\(esc)0m",
                     "  \(esc)32m✓\(esc)0m ranks an exact title first \(esc)90m(12 ms)\(esc)0m",
                     "  \(esc)32m✓\(esc)0m p95 stays under 200 ms \(esc)90m(214 ms)\(esc)0m",
                     "  \(esc)31m✕\(esc)0m falls back when the index is cold \(esc)90m(31 ms)\(esc)0m",
                     "", "\(esc)36m@@ -41,7 +41,9 @@\(esc)0m export function rank(hits)",
                     "\(esc)31m-  return hits.sort(byScore)\(esc)0m", "\(esc)32m+  const warm = index.isWarm()\(esc)0m",
                     "\(esc)32m+  return warm ? hits.sort(byScore) : hits.sort(byTitle)\(esc)0m", "",
                     "\(esc)33mwarning\(esc)0m 1 test failed, 2 passed", ""]
        lines.append((0..<8).map { "\(esc)4\($0)m    \(esc)0m" }.joined() + "  " + (0..<8).map { "\(esc)3\($0)m ab \(esc)0m" }.joined())
        lines.append((0..<8).map { "\(esc)10\($0)m    \(esc)0m" }.joined() + "  " + (0..<8).map { "\(esc)9\($0)m ab \(esc)0m" }.joined())
        // The mark a shell gives as a command starts (OSC 133 C), after the prompt's line: what follows is a
        // command's output to the engine. Without it every line here is part of the prompt, and the engine clears a
        // prompt when the terminal's size changes (a layout with other room or another font size) for the shell to
        // draw again.
        lines[0] += "\u{1B}]133;C\u{1B}\\"
        // The screen and its scrollback cleared first, so what the person's own shell printed as it started (its last
        // login, its mail) is never in a render.
        return "\(esc)H\(esc)2J\(esc)3J" + lines.joined(separator: "\r\n") + "\r\n"
    }()
}
#endif

#if DEBUG || CORAL_GATE
extension SurfaceView {
    /// Smoke-test hook: pastes `text` the way a confirmed ⌘V does (`ghostty_surface_text`, bracketed when the
    /// program asked for it).
    func sendSmokePaste(_ text: String) {
        guard let surface else { return }
        let bytes = Array(text.utf8)
        bytes.withUnsafeBufferPointer { buf in
            buf.baseAddress!.withMemoryRebound(to: CChar.self, capacity: buf.count) {
                ghostty_surface_text(surface, $0, UInt(buf.count))
            }
        }
    }

    /// Smoke-test hook: types `text` through the key path, each "\n" as a Return key press.
    /// ghostty_surface_text would arrive as a bracketed paste, which zsh keeps in the buffer without running it.
    func sendSmokeInput(_ text: String) {
        guard let surface else { return }
        for (i, line) in text.components(separatedBy: "\n").enumerated() {
            if i > 0 {
                var ev = ghostty_input_key_s()
                ev.keycode = UInt32(kVK_Return)
                ev.action = GHOSTTY_ACTION_PRESS
                _ = ghostty_surface_key(surface, ev)
                ev.action = GHOSTTY_ACTION_RELEASE
                _ = ghostty_surface_key(surface, ev)
            }
            if !line.isEmpty { sendCommittedText(line) }
        }
    }
}
#endif
