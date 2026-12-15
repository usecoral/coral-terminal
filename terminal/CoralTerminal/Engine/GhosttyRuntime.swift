// Adapted from Ghostty (MIT), macos/Sources/Ghostty/Ghostty.App.swift.
import AppKit
import GhosttyKit
import os

/// The one embedded Ghostty app per process: engine config, runtime callbacks, and a weak registry
/// that maps surface userdata back to live views.
@MainActor
final class GhosttyRuntime {
    nonisolated static let log = Logger(subsystem: "app.usecoral.Terminal", category: "engine")

    /// Set once by `start()`. C callbacks reach the runtime through this instead of userdata.
    private(set) static var shared: GhosttyRuntime?

    let app: ghostty_app_t
    private var surfaces: [UInt: WeakSurface] = [:]
    /// Each live surface's own exit flag (`SurfaceView.attachExit`), for the action callback to set on whatever
    /// thread it runs on. An entry lives exactly as long as the registration, and a new view brings a new flag,
    /// so a view at a reused address never inherits one.
    nonisolated private static let exitFlags = OSAllocatedUnfairLock<[UInt: AttachExitFlag]>(initialState: [:])
    private var observers: [NSObjectProtocol] = []

    static func start() -> GhosttyRuntime? {
        if let shared { return shared }
        shared = GhosttyRuntime()
        return shared
    }

    private init?() {
        // argv[0] only: Ghostty scans argv for "+action" commands and config flags, and neither applies to us.
        guard ghostty_init(1, CommandLine.unsafeArgv) == GHOSTTY_SUCCESS else {
            Self.log.fault("ghostty_init failed")
            return nil
        }
        guard let config = Self.loadConfig() else { return nil }
        // ghostty_app_new keeps its own clone.
        defer { ghostty_config_free(config) }

        var runtime = Self.runtimeConfig()
        guard let app = ghostty_app_new(&runtime, config) else {
            Self.log.fault("ghostty_app_new failed")
            return nil
        }
        self.app = app
        ghostty_app_set_focus(app, NSApp.isActive)

        let center = NotificationCenter.default
        let watch: [(Notification.Name, @MainActor (GhosttyRuntime) -> Void)] = [
            (NSApplication.didBecomeActiveNotification, { ghostty_app_set_focus($0.app, true) }),
            (NSApplication.didResignActiveNotification, { ghostty_app_set_focus($0.app, false) }),
            // Ghostty caches the keyboard layout for key translation.
            (NSTextInputContext.keyboardSelectionDidChangeNotification, { ghostty_app_keyboard_changed($0.app) }),
        ]
        for (name, handler) in watch {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    handler(self)
                }
            })
        }
    }

    /// Settings › Appearance (T1.6): Coral Terminal's own small config file (font, size, cursor), loaded after
    /// engine.conf. Nil: none. Set before `start()`; `reloadConfig()` reads it again.
    static var settingsFile: URL?
    /// The config the engine runs on since the last reload, kept until the next one replaces it.
    private var liveConfig: ghostty_config_t?

    /// Reads the config again and hands it to the engine, which passes it to every surface: a settings change
    /// shows in every open tab at once.
    func reloadConfig() {
        guard let config = Self.loadConfig() else { return }
        ghostty_app_update_config(app, config)
        configs += 1
        if let old = liveConfig { ghostty_config_free(old) }
        liveConfig = config
        // The engine just handed every surface the app's own config: the ones a look had get theirs again, made
        // from the new settings. The configs made before are let go one reload later, never while a surface may
        // still be reading one.
        retired.forEach { ghostty_config_free($0) }
        retired = Array(lookConfigs.values) + (plainConfig.map { [$0] } ?? [])
        lookConfigs = [:]
        plainConfig = nil
        for (key, lines) in surfaceLooks {
            if let view = view(key) { apply(lines, to: view) } else { surfaceLooks[key] = nil }
        }
        for (key, surface) in surfaces { surface.view?.lookChanged(lines: surfaceLooks[key], config: configs) }
    }

    /// How many times the app's config was read again: a surface's look is its lines over the config of that time.
    private(set) var configs = 0

    // MARK: A window's look (L7, docs/36 §10.9)

    /// The lines each surface's look adds to the engine's own, by surface: its colors, its font and size, how much
    /// of what is behind it shows. A surface with none runs on the app's config.
    private var surfaceLooks: [UInt: String] = [:]
    private var lookConfigs: [String: ghostty_config_t] = [:]
    /// The app's own config, for a surface whose look ended.
    private var plainConfig: ghostty_config_t?
    private var retired: [ghostty_config_t] = []

    /// Gives one surface the look of the window that shows it, or the app's own config back (`lines` nil). The
    /// engine's config is the app's, so a look is one surface's: another window, or a preview behind the list of
    /// layouts, shows its own.
    func setLook(_ lines: String?, for view: SurfaceView) {
        let key = UInt(bitPattern: Unmanaged.passUnretained(view).toOpaque())
        guard surfaceLooks[key] != lines else { return }
        surfaceLooks[key] = lines
        apply(lines, to: view)
        pruneLooks()
    }

    /// Lets go of the configs no surface has any more (a theme saved again makes new lines each time), one call
    /// after they were last used, as a reload does.
    private func pruneLooks() {
        retired.forEach { ghostty_config_free($0) }
        retired = []
        let used = Set(surfaceLooks.values)
        for (lines, config) in lookConfigs where !used.contains(lines) {
            retired.append(config)
            lookConfigs[lines] = nil
        }
    }

    private func apply(_ lines: String?, to view: SurfaceView) {
        guard let surface = view.surface else { return }
        if let lines {
            if lookConfigs[lines] == nil { lookConfigs[lines] = Self.loadConfig(look: lines) }
            if let config = lookConfigs[lines] { ghostty_surface_update_config(surface, config) }
        } else {
            if plainConfig == nil { plainConfig = Self.loadConfig() }
            if let plainConfig { ghostty_surface_update_config(surface, plainConfig) }
        }
        view.lookChanged(lines: lines, config: configs)
    }

    /// Where a look's lines are written for the engine to read, beside the settings' own file. Written and read in
    /// one go, so one file serves every look.
    private static var lookFile: URL? { settingsFile?.deletingLastPathComponent().appendingPathComponent("engine-look.conf") }

    /// The user's own Ghostty config is never read. Only the bundled engine.conf, Coral Terminal's settings
    /// file, a look's lines when a surface has one (`look`), then defaults.
    private static func loadConfig(look: String? = nil) -> ghostty_config_t? {
        guard let config = ghostty_config_new() else {
            log.fault("ghostty_config_new failed")
            return nil
        }
        if let path = Bundle.main.path(forResource: "engine", ofType: "conf") {
            ghostty_config_load_file(config, path)
        } else {
            log.error("engine.conf is missing from the bundle; using engine defaults")
        }
        if let settingsFile, FileManager.default.fileExists(atPath: settingsFile.path) {
            ghostty_config_load_file(config, settingsFile.path)
        }
        if let look, let lookFile {
            do {
                try Data(("# Written by Coral Terminal for a layout's look. Edits here are replaced.\n" + look).utf8).write(to: lookFile, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: lookFile.path)
                ghostty_config_load_file(config, lookFile.path)
            } catch {
                log.error("A look's engine lines: \(error.localizedDescription, privacy: .public)")
            }
        }
        #if DEBUG || CORAL_GATE
        // Benchmarks (T0.3) set the same font in every terminal they compare.
        if let path = LaunchArgument.string("CoralTerminalGateConfig") {
            ghostty_config_load_file(config, path)
        }
        #endif
        ghostty_config_finalize(config)
        for i in 0..<ghostty_config_diagnostics_count(config) {
            let message = String(cString: ghostty_config_get_diagnostic(config, i).message)
            log.error("engine.conf: \(message, privacy: .public)")
        }
        return config
    }

    // MARK: Surfaces

    private final class WeakSurface {
        weak var view: SurfaceView?
        init(_ view: SurfaceView) { self.view = view }
    }

    nonisolated static func key(_ userdata: UnsafeMutableRawPointer?) -> UInt? {
        userdata.map { UInt(bitPattern: $0) }
    }

    func register(_ view: SurfaceView) {
        let key = UInt(bitPattern: Unmanaged.passUnretained(view).toOpaque())
        surfaces[key] = WeakSurface(view)
        Self.exitFlags.withLock { $0[key] = view.attachExit }
    }

    func unregister(_ view: SurfaceView) {
        let key = UInt(bitPattern: Unmanaged.passUnretained(view).toOpaque())
        surfaces[key] = nil
        if surfaceLooks.removeValue(forKey: key) != nil { pruneLooks() }
        // The key is a pointer, which a later view may reuse.
        Self.exitFlags.withLock { flags in
            if flags[key] === view.attachExit { flags[key] = nil }
        }
    }

    /// Text one paste request reads in place of the clipboard, for one surface (`paste(_:into:)`).
    private var pasteOverride: (key: UInt, text: String)?

    /// Pastes `text` into the view's terminal through Ghostty's own paste, as ⌘V would, without touching the
    /// clipboard: bracketed when the program asked for it, and when it didn't and the text holds a line break (each
    /// line could run) Ghostty asks first with the window's "Paste N lines?". Ghostty reads the clipboard
    /// synchronously inside the binding, so the stand-in text never reaches another paste.
    func paste(_ text: String, into view: SurfaceView, binding: () -> Void) {
        let key = UInt(bitPattern: Unmanaged.passUnretained(view).toOpaque())
        pasteOverride = (key, text)
        defer { pasteOverride = nil }
        binding()
    }

    /// Callbacks hopped to the main queue may outlive their view, so they resolve through the registry
    /// instead of trusting the raw pointer.
    private func view(_ key: UInt) -> SurfaceView? {
        surfaces[key]?.view
    }

    // MARK: Runtime callbacks

    /// What the callbacks hand to the main actor, copied out of borrowed C memory first.
    private enum Event: Sendable {
        case tick
        case setTitle(UInt, String)
        case close(UInt)
        case mouseShape(UInt, UInt32)
        case cellSize(UInt, CGSize)
        case openURL(UInt?, String)
        case writeClipboard(String)
        case denyClipboard(UInt, state: UInt)
        case confirmPaste(UInt, text: String, available: [String], state: UInt)
        case secureInput(UInt, UInt32)
        case childExited(UInt)
        case pwd(UInt, String?)
        case search(UInt, SurfaceView.SearchNews)
    }

    /// Ghostty calls back from the main thread (app tick, surface API calls) except for wakeup,
    /// which can come from any thread. Either way the work runs on the main actor.
    nonisolated private static func deliver(_ event: Event) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { shared?.handle(event) }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { shared?.handle(event) }
            }
        }
    }

    /// True when the shell ended and the window is closing; false to show why the feed stopped.
    /// The caller has already set the view's `attachExit`.
    private func childExited(_ key: UInt) -> Bool {
        // The session is over here, or shown in another window: its prompts no longer concern this one.
        view(key)?.stopWatchingInput()
        guard let view = view(key), view.shellEnded else { return false }
        // Never free a surface inside its own callback; let the core unwind first.
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.view(key)?.closeWindow() }
        }
        return true
    }

    private func handle(_ event: Event) {
        switch event {
        case .tick:
            ghostty_app_tick(app)
        case .setTitle(let key, let title):
            view(key)?.window?.title = title.isEmpty ? "Coral Terminal" : title
        case .close(let key):
            // Never free a surface inside its own callback; let the core unwind first.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.view(key)?.closeWindow() }
            }
        case .mouseShape(let key, let shape):
            view(key)?.setMouseShape(ghostty_action_mouse_shape_e(rawValue: shape))
        case .cellSize(let key, let size):
            view(key)?.cellSize = size
        case .search(let key, let news):
            view(key)?.searchReported?(news)
        case .openURL(let key, let string):
            guard let url = URL(string: string) else { return }
            let scheme = url.scheme?.lowercased() ?? ""
            if scheme == "http" || scheme == "https" {
                NSWorkspace.shared.open(url)
            } else if scheme == "file", url.host() == nil || url.host() == "" || url.host() == "localhost",
                      let key, let view = view(key) {
                // A file the program linked (Claude Code links the paths it names): the window opens it its own way,
                // a Markdown file on the right and anything else as text, never as a program (`TextOpener`).
                NotificationCenter.default.post(name: .surfaceOpensFile, object: view,
                                                userInfo: ["session": view.session, "path": url.path])
            } else {
                Self.log.info("Ignored a link that isn't http(s) or a local file")
            }
        case .writeClipboard(let text):
            let pasteboard = NSPasteboard.general
            pasteboard.declareTypes([.string], owner: nil)
            pasteboard.setString(text, forType: .string)
        case .denyClipboard(let key, let state):
            guard let surface = view(key)?.surface else { return }
            ghostty_surface_deny_clipboard_request(surface, UnsafeMutableRawPointer(bitPattern: state))
        case .confirmPaste(let key, let text, let available, let state):
            guard let view = view(key), let surface = view.surface else { return }
            let request = UnsafeMutableRawPointer(bitPattern: state)
            guard let window = view.window else {
                ghostty_surface_deny_clipboard_request(surface, request)
                return
            }
            PasteConfirmation.ask(text, on: window) { [weak view] confirmed in
                // The window may have closed meanwhile; its surface took the request with it. Not looked up by key
                // again: a new view at the same address would get this freed surface's request.
                guard let view, view.surface == surface else { return }
                if confirmed {
                    Self.complete(surface, contents: [("text/plain", text)], available: available, state: request,
                                  confirmed: true)
                } else {
                    ghostty_surface_deny_clipboard_request(surface, request)
                }
            }
        case .secureInput(let key, let raw):
            view(key)?.secureInputAction(ghostty_action_secure_input_e(rawValue: raw))
        case .childExited(let key):
            _ = childExited(key)
        case .pwd(let key, let folder):
            view(key)?.shellReportedFolder(folder)
        }
    }

    nonisolated private static func runtimeConfig() -> ghostty_runtime_config_s {
        ghostty_runtime_config_s(
            userdata: nil,
            // macOS has no selection clipboard; Ghostty falls back to the standard one.
            supports_selection_clipboard: false,
            wakeup_cb: { _ in GhosttyRuntime.deliver(.tick) },
            action_cb: { _, target, action in GhosttyRuntime.action(target, action) },
            read_clipboard_cb: { userdata, location, state, mimes, count, list in
                GhosttyRuntime.readClipboard(userdata, location, state, mimes, count, list)
            },
            confirm_read_clipboard_cb: { userdata, confirm, state, request in
                GhosttyRuntime.confirmReadClipboard(userdata, confirm, state, request)
            },
            write_clipboard_cb: { _, location, content, count, confirm in
                GhosttyRuntime.writeClipboard(location, content, count, confirm)
            },
            close_surface_cb: { userdata, _ in
                guard let key = GhosttyRuntime.key(userdata) else { return }
                GhosttyRuntime.deliver(.close(key))
            })
    }

    nonisolated private static func action(_ target: ghostty_target_s, _ action: ghostty_action_s) -> Bool {
        var surface: UInt?
        if target.tag == GHOSTTY_TARGET_SURFACE, let s = target.target.surface {
            surface = key(ghostty_surface_userdata(s))
        }

        switch action.tag {
        case GHOSTTY_ACTION_RENDER:
            // Metal presents from the renderer thread straight into the view's layer.
            return true
        case GHOSTTY_ACTION_QUIT:
            // Quitting belongs to the app delegate (⌘Q), never to the engine.
            return true
        case GHOSTTY_ACTION_SET_TITLE:
            guard let surface, let title = action.action.set_title.title else { return false }
            deliver(.setTitle(surface, String(cString: title)))
        case GHOSTTY_ACTION_CLOSE_WINDOW:
            guard let surface else { return false }
            deliver(.close(surface))
        case GHOSTTY_ACTION_SHOW_CHILD_EXITED:
            // The surface has no child: its HostFeed reports the session's end (`ghostty_surface_process_exit`).
            // The core raises this only in Surface.childExited, which runs from App.drainMailbox in
            // ghostty_app_tick (vendor/ghostty src/Surface.zig, src/App.zig; the feed only queues the exit). This
            // runtime ticks on the main thread, so the answer comes now: true means handled (the window closes),
            // false makes the core print its own exited note under what the feed wrote, and close on the next key.
            // The surface is made with wait-after-command, so the core never closes it by itself. Off main (never seen) the flag is still recorded and
            // the window work hops to main.
            guard let surface else { return false }
            exitFlags.withLock { $0[surface] }?.set()
            guard Thread.isMainThread else {
                deliver(.childExited(surface))
                return false
            }
            return MainActor.assumeIsolated { shared?.childExited(surface) ?? false }
        case GHOSTTY_ACTION_SECURE_INPUT:
            // Ghostty's own password detection needs a PTY of its own, which a host-managed surface lacks; the
            // host's watch drives Secure Input instead. This keeps a binding's on, off or toggle working as an override.
            guard let surface else { return false }
            deliver(.secureInput(surface, action.action.secure_input.rawValue))
        case GHOSTTY_ACTION_PWD:
            // OSC 7: Coral's shell integration reports the folder before each prompt, so the shell is ready for input.
            guard let surface else { return false }
            deliver(.pwd(surface, action.action.pwd.pwd.map { String(cString: $0) }))
        case GHOSTTY_ACTION_MOUSE_SHAPE:
            guard let surface else { return false }
            deliver(.mouseShape(surface, action.action.mouse_shape.rawValue))
        case GHOSTTY_ACTION_CELL_SIZE:
            guard let surface else { return false }
            let size = action.action.cell_size
            deliver(.cellSize(surface, CGSize(width: Double(size.width), height: Double(size.height))))
        // The find bar (K3+++): what the engine found, as it searches. A needle Ghostty starts on its own (a binding of
        // its keys) opens the bar with it; the bar's own text goes in through `search:`.
        case GHOSTTY_ACTION_START_SEARCH:
            guard let surface else { return false }
            let needle = action.action.start_search.needle.map { String(cString: $0) }
            deliver(.search(surface, .started(needle)))
        case GHOSTTY_ACTION_END_SEARCH:
            guard let surface else { return false }
            deliver(.search(surface, .ended))
        case GHOSTTY_ACTION_SEARCH_TOTAL:
            guard let surface else { return false }
            let total = action.action.search_total.total
            deliver(.search(surface, .total(total < 0 ? nil : Int(total))))
        case GHOSTTY_ACTION_SEARCH_SELECTED:
            guard let surface else { return false }
            let selected = action.action.search_selected.selected
            deliver(.search(surface, .selected(selected < 0 ? nil : Int(selected))))
        case GHOSTTY_ACTION_OPEN_URL:
            // The core only asks after a click on a link. Always report it handled: false makes the core
            // retry with its own unrestricted opener.
            let v = action.action.open_url
            let fromClick = v.kind == GHOSTTY_ACTION_OPEN_URL_KIND_OSC8 || v.kind == GHOSTTY_ACTION_OPEN_URL_KIND_UNKNOWN
            if fromClick, let ptr = v.url {
                let bytes = UnsafeRawBufferPointer(start: UnsafeRawPointer(ptr), count: Int(v.len))
                deliver(.openURL(surface, String(decoding: bytes, as: UTF8.self)))
            }
            return true
        default:
            return false
        }
        return true
    }

    nonisolated private static func readClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        _ location: ghostty_clipboard_e,
        _ state: UnsafeMutableRawPointer?,
        _ mimes: UnsafePointer<UnsafePointer<CChar>?>?,
        _ count: Int,
        _ list: Bool
    ) -> ghostty_clipboard_read_result_e {
        // Completed synchronously, so the request state never outlives this call.
        guard Thread.isMainThread, location == GHOSTTY_CLIPBOARD_STANDARD,
              let key = key(userdata) else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }
        let wanted = (0..<count).compactMap { i in mimes?[i].map { String(cString: $0) } }
        let stateBits = UInt(bitPattern: state)
        let raw = MainActor.assumeIsolated {
            shared?.readClipboard(key, wanted: wanted, list: list,
                                  state: UnsafeMutableRawPointer(bitPattern: stateBits)).rawValue
                ?? GHOSTTY_CLIPBOARD_READ_UNSUPPORTED.rawValue
        }
        return ghostty_clipboard_read_result_e(rawValue: raw)
    }

    private func readClipboard(_ key: UInt, wanted: [String], list: Bool,
                               state: UnsafeMutableRawPointer?) -> ghostty_clipboard_read_result_e {
        guard let surface = view(key)?.surface else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }
        // Plain text only for now. A guarded paste (`pasteGuarded`) hands its own text instead of the clipboard's.
        let text = pasteOverride?.key == key ? pasteOverride?.text : NSPasteboard.general.string(forType: .string)
        let contents = wanted.contains("text/plain") ? text.map { [("text/plain", $0)] } ?? [] : []
        if contents.isEmpty && !list { return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE }
        Self.complete(surface, contents: contents, available: text == nil ? [] : ["text/plain"], state: state)
        return GHOSTTY_CLIPBOARD_READ_STARTED
    }

    private static func complete(_ surface: ghostty_surface_t, contents: [(mime: String, text: String)],
                                 available: [String], state: UnsafeMutableRawPointer?, confirmed: Bool = false) {
        // Every C buffer lives for the duration of the call. Data is copied by length, never strdup'd: a NUL in the
        // text must not cut the buffer short of the length Ghostty is told.
        var owned: [UnsafeMutablePointer<CChar>] = []
        defer { owned.forEach { free($0) } }
        func dup(_ s: String) -> UnsafeMutablePointer<CChar> {
            let bytes = Array(s.utf8)
            let p = malloc(bytes.count + 1)!.assumingMemoryBound(to: CChar.self)
            bytes.withUnsafeBufferPointer { src in
                if let base = src.baseAddress { memcpy(p, base, bytes.count) }
            }
            p[bytes.count] = 0
            owned.append(p)
            return p
        }
        let cContents = contents.map { item in
            ghostty_clipboard_content_s(mime: dup(item.mime), data: dup(item.text), len: item.text.utf8.count)
        }
        let cAvailable: [UnsafePointer<CChar>?] = available.map { UnsafePointer(dup($0)) }
        cContents.withUnsafeBufferPointer { contentsBuf in
            cAvailable.withUnsafeBufferPointer { availableBuf in
                var payload = ghostty_clipboard_complete_s(
                    contents: contentsBuf.baseAddress, contents_len: contentsBuf.count,
                    available: availableBuf.baseAddress, available_len: availableBuf.count,
                    confirmed: confirmed, remember: false)
                ghostty_surface_complete_clipboard_request(surface, &payload, state)
            }
        }
    }

    /// Reached only for reads the config says need a person's OK. A paste that trips paste protection (lines into
    /// a program without bracketed paste, or the bracket's end sequence) asks on the window and pastes exactly the
    /// text asked about. OSC 52 and kitty clipboard reads (a program reading the clipboard) stay denied: they need a
    /// consent design of their own.
    nonisolated private static func confirmReadClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        _ confirm: UnsafePointer<ghostty_clipboard_confirm_s>?,
        _ state: UnsafeMutableRawPointer?,
        _ request: ghostty_clipboard_request_e
    ) {
        guard let key = key(userdata) else { return }
        let stateBits = UInt(bitPattern: state)
        guard request == GHOSTTY_CLIPBOARD_REQUEST_PASTE, let confirm, let text = pasteText(confirm.pointee) else {
            let kind = switch request {
            case GHOSTTY_CLIPBOARD_REQUEST_PASTE: "paste with no text"
            case GHOSTTY_CLIPBOARD_REQUEST_OSC_52_READ: "OSC 52 read"
            case GHOSTTY_CLIPBOARD_REQUEST_KITTY_READ: "kitty clipboard read"
            default: "clipboard request \(request.rawValue)"
            }
            log.notice("Denied \(kind, privacy: .public)")
            deliver(.denyClipboard(key, state: stateBits))
            return
        }
        var available: [String] = []
        if let list = confirm.pointee.available {
            for i in 0..<confirm.pointee.available_len { if let p = list[i] { available.append(String(cString: p)) } }
        }
        deliver(.confirmPaste(key, text: text, available: available, state: stateBits))
    }

    /// The text/plain contents of a confirmation request, copied out of borrowed C memory.
    nonisolated private static func pasteText(_ confirm: ghostty_clipboard_confirm_s) -> String? {
        guard let contents = confirm.contents else { return nil }
        for i in 0..<confirm.contents_len {
            let item = contents[i]
            guard let mime = item.mime, String(cString: mime) == "text/plain" else { continue }
            guard let data = item.data, item.len > 0 else { return "" }
            return String(decoding: UnsafeRawBufferPointer(start: UnsafeRawPointer(data), count: item.len), as: UTF8.self)
        }
        return nil
    }

    nonisolated private static func writeClipboard(
        _ location: ghostty_clipboard_e,
        _ content: UnsafePointer<ghostty_clipboard_content_s>?,
        _ count: Int,
        _ confirm: Bool
    ) {
        guard location == GHOSTTY_CLIPBOARD_STANDARD, let content else { return }
        guard !confirm else {
            log.notice("Denied a clipboard write that needs confirmation: no prompt yet")
            return
        }
        for i in 0..<count {
            let item = content[i]
            guard let mime = item.mime, String(cString: mime) == "text/plain", let data = item.data else { continue }
            let bytes = UnsafeRawBufferPointer(start: UnsafeRawPointer(data), count: item.len)
            deliver(.writeClipboard(String(decoding: bytes, as: UTF8.self)))
            return
        }
    }
}

/// Set once a surface's feed reported its session gone. Ghostty may report it on any thread; the window reads it on main
/// when it closes, so it is never lost to a thread hop.
final class AttachExitFlag: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)

    var isSet: Bool { state.withLock { $0 } }

    func set() { state.withLock { $0 = true } }
}

extension Notification.Name {
    /// A ⌘-click on a link to a local file in a terminal: `object` is the SurfaceView, `userInfo` its "session" (UUID)
    /// and the file's "path".
    static let surfaceOpensFile = Notification.Name("CoralTerminal.surfaceOpensFile")
    static let surfaceOpensPreview = Notification.Name("CoralTerminal.surfaceOpensPreview")
    /// A note a terminal's action asks its window to show ("Path copied"): `object` is the SurfaceView, `userInfo`
    /// its "text".
    static let surfaceShowsToast = Notification.Name("CoralTerminal.surfaceShowsToast")
}
