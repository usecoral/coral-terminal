import AppKit
import SwiftUI

/// The Settings window (T1.6) on ⌘,: one instance, reused. A sidebar with a search box and pages, the page on
/// the right. Esc clears a search, else closes; ⌘F finds; ↓ and ↵ from the search box go to the first match.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()

    /// Opens a ↗ page (Connections, Terminal settings) in the main window. Set by the workspace later; until
    /// then those rows do nothing.
    var openElsewhere: ((SettingsPage) -> Void)?

    /// True while any agent works: Erase and Restore wait until they stop. Set by the workspace; nil reads as
    /// none working.
    var agentsWorking: (() -> Bool)?

    let state = SettingsWindowState()
    private var window: SettingsNSWindow?
    private var monitor: Any?

    /// The window once made, for sheets on it.
    var settingsWindow: NSWindow? { window }

    private override init() {
        super.init()
        state.openElsewhere = { [weak self] page in self?.openElsewhere?(page) }
    }

    /// Makes the window key, creating it the first time. `page` picks a page (a ↗ page is ignored). `activate`
    /// false only shows it (a Debug launch switch, so a test run never takes the person's focus).
    func show(page: SettingsPage? = nil, activate: Bool = true) {
        if let page, !page.opensElsewhere { state.select(page) }
        let window = self.window ?? makeWindow()
        if !window.isVisible { window.center() }
        if activate { NSApp.activate(ignoringOtherApps: true) }
        // A quiet Debug run (a capture) puts it under the person's windows, where a click meant for theirs can't land.
        if !activate, QuietRun.isOn {
            window.orderBack(nil)
        } else {
            window.makeKeyAndOrderFront(nil)
        }
        installMonitor()
    }

    private func makeWindow() -> SettingsNSWindow {
        let window = SettingsNSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.size.width, height: Self.size.height),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = "Settings"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.tabbingMode = .disallowed
        window.backgroundColor = Theme.chromeNS
        window.collectionBehavior.insert(.fullScreenNone)
        window.delegate = self
        window.onCancel = { [weak self] in self?.cancel() }
        let host = NSHostingView(rootView: SettingsRoot(state: state, settings: .shared))
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(Self.size)
        self.window = window
        return window
    }

    static let size = NSSize(width: 880, height: 640)

    func windowWillClose(_ notification: Notification) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        state.query = ""
        #if CORAL_MEMORY
        MemoryPageModel.shared.cancelConsent()
        MemoryPageModel.shared.stopTasks()
        #endif
        // A theme only tried goes back with the window (TG3).
        ThemeTrial.shared.back()
        ThemeTrial.shared.moreShown = false
    }

    /// Esc: a search with words is cleared, else the window closes.
    private func cancel() {
        if state.recordingShortcut { return }
        if !state.query.isEmpty {
            state.query = ""
            state.requestFocus(.search)
        } else {
            window?.performClose(nil)
        }
    }

    // MARK: Keys

    private func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            nonisolated(unsafe) let event = event
            let used = MainActor.assumeIsolated {
                guard let self, let window = self.window, event.window === window, window.isKeyWindow else {
                    return false
                }
                if event.type == .leftMouseDown {
                    #if CORAL_MEMORY
                    MemoryPageModel.shared.recordMouseDown()
                    #endif
                    return false
                }
                return self.handleKey(event)
            }
            return used ? nil : event
        }
    }

    /// The window's own keys. True when the key was used. While a shortcut records, its page takes every key.
    private func handleKey(_ event: NSEvent) -> Bool {
        if state.recordingShortcut { return false }
        if let intercept = state.interceptKey, intercept(event) {
            return true
        }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.numericPad, .function, .capsLock])
        if mods == .command, event.shortcutKey == "f" {
            state.requestFocus(.search)
            return true
        }
        guard mods.isEmpty else { return false }
        switch event.keyCode {
        case 53: // Esc
            if state.focus == .search, !state.query.isEmpty {
                state.query = ""
            } else if state.goBack?() != true {
                window?.performClose(nil)
            }
            return true
        case 125 where state.focus == .search: // ↓
            if let first = state.matchingPages.first(where: { !$0.opensElsewhere }) { state.select(first) }
            state.requestFocus(.sidebar)
            return true
        case 36 where state.focus == .search && !state.query.isEmpty, // ↵
             76 where state.focus == .search && !state.query.isEmpty:
            if let first = state.matchingPages.first { state.choose(first) }
            return true
        default:
            return false
        }
    }
}

/// The window: Esc that reaches it (no field took it) closes it, or clears a search.
final class SettingsNSWindow: NSWindow {
    var onCancel: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        if let onCancel { onCancel() } else { super.cancelOperation(sender) }
    }
}

/// The window's state: the page, the search, which rows pulse, and where the keyboard is.
@MainActor @Observable
final class SettingsWindowState {
    enum Focus: Hashable { case search, sidebar }

    private(set) var page: SettingsPage = .general
    var query = "" {
        didSet { if query != oldValue { queryChanged() } }
    }
    private(set) var pulse = SettingsPulse()
    /// Where the keyboard is, as the view last reported it.
    var focus: Focus?
    /// The shortcuts page is recording keys: the window's own keys stand aside.
    @ObservationIgnored var recordingShortcut = false
    /// A focus the view should move to; `generation` asks again for the same place.
    private(set) var focusRequest: (focus: Focus, generation: Int) = (.search, 0)

    @ObservationIgnored var openElsewhere: ((SettingsPage) -> Void)?
    /// T1.9: the → chip's Custom… asks Keyboard shortcuts to record the accept key. The page takes the ask once.
    private(set) var wantsAcceptKey = false

    func askForAcceptKey() {
        wantsAcceptKey = true
    }

    /// True once, after an ask.
    func takeAcceptKeyAsk() -> Bool {
        defer { wantsAcceptKey = false }
        return wantsAcceptKey
    }
    /// A page pushed inside a page (About › Acknowledgements) takes Esc to go back; true when it did.
    @ObservationIgnored private(set) var goBack: (() -> Bool)?
    @ObservationIgnored private var goBackOwner: SettingsPage?
    /// An armed trust card over a Settings page intercepts keys so Return/Space/repeats cannot bypass arming.
    @ObservationIgnored private(set) var interceptKey: ((NSEvent) -> Bool)?
    @ObservationIgnored private var interceptOwner: SettingsPage?
    @ObservationIgnored private var pulseTask: Task<Void, Never>?

    func setGoBack(for owner: SettingsPage, _ handler: @escaping () -> Bool) {
        goBackOwner = owner
        goBack = handler
    }

    func clearGoBack(for owner: SettingsPage) {
        guard goBackOwner == owner else { return }
        goBackOwner = nil
        goBack = nil
    }

    func setInterceptKey(for owner: SettingsPage, _ handler: @escaping (NSEvent) -> Bool) {
        interceptOwner = owner
        interceptKey = handler
    }

    func clearInterceptKey(for owner: SettingsPage) {
        guard interceptOwner == owner else { return }
        interceptOwner = nil
        interceptKey = nil
    }

    var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// The pages with a match while searching.
    var matchingPages: [SettingsPage] { SettingsIndex.pages(matching: query, hidden: SettingsIndex.hiddenNow()) }

    /// What the sidebar lists: every page, or the matching ones while searching.
    var visiblePages: [SettingsPage] { searching ? matchingPages : SettingsPage.shown }

    /// Shows a page here. A ↗ page isn't shown here.
    func select(_ page: SettingsPage) {
        guard !page.opensElsewhere, page != self.page else { return }
        #if CORAL_MEMORY
        if self.page == .memory {
            MemoryPageModel.shared.cancelConsent()
        }
        #endif
        self.page = page
    }

    /// Shows `page` and pulses its row `id`, as a search would: another page's line that points at it (Privacy ›
    /// Command history).
    func reveal(_ id: String, on page: SettingsPage) {
        select(page)
        pulseTask?.cancel()
        pulseTask = Task { [weak self] in
            // Once the page is drawn, so the row is there to pulse.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            self.pulse = SettingsPulse(ids: [id], generation: self.pulse.generation + 1)
        }
    }

    /// A click or ↵ on a nav row: a page shows here, a ↗ page opens in the main window.
    func choose(_ page: SettingsPage) {
        if page.opensElsewhere { openElsewhere?(page) } else { select(page) }
    }

    func requestFocus(_ focus: Focus) {
        focusRequest = (focus, focusRequest.generation + 1)
    }

    /// ↑ and ↓ in the sidebar: the next page here, skipping ↗ rows.
    func move(by step: Int) {
        let pages = visiblePages.filter { !$0.opensElsewhere }
        guard !pages.isEmpty else { return }
        guard let at = pages.firstIndex(of: page) else { select(pages[0]); return }
        select(pages[min(max(at + step, 0), pages.count - 1)])
    }

    /// Keeps the shown page among the matches, and pulses the matching rows once typing pauses.
    private func queryChanged() {
        pulseTask?.cancel()
        guard searching else {
            pulse = SettingsPulse(ids: [], generation: pulse.generation)
            return
        }
        let matches = SettingsIndex.matches(query, hidden: SettingsIndex.hiddenNow())
        let pages = matchingPages
        if !pages.contains(page), let first = pages.first(where: { !$0.opensElsewhere }) { select(first) }
        let ids = Set(matches.map(\.id))
        pulseTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            self.pulse = SettingsPulse(ids: ids, generation: self.pulse.generation + 1)
        }
    }
}

// MARK: Views

/// The window's content: the sidebar on the chrome, the page on the canvas.
struct SettingsRoot: View {
    @Bindable var state: SettingsWindowState
    let settings: TerminalSettings

    @FocusState private var focus: SettingsWindowState.Focus?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        #if CORAL_MEMORY
        let modalConsentOpen = state.page == .memory && MemoryPageModel.shared.askingConsent
        #else
        let modalConsentOpen = false
        #endif
        HStack(spacing: 0) {
            SettingsSidebar(state: state, focus: $focus)
                .frame(width: 224)
                .frame(maxHeight: .infinity)
                .background(Theme.chrome)
                .disabled(modalConsentOpen)
                .accessibilityHidden(modalConsentOpen)
            Rectangle().fill(Theme.canvasHairline).frame(width: 1)
                .accessibilityHidden(true)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Theme.canvas)
        }
        .ignoresSafeArea()
        .environment(\.settingsPulse, state.pulse)
        .onChange(of: state.focusRequest.generation) { _, _ in focus = state.focusRequest.focus }
        .onChange(of: focus) { _, now in state.focus = now }
    }

    private var content: some View {
        ZStack(alignment: .topLeading) {
            page(state.page)
                .id(state.page)
                .transition(.opacity)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: state.page)
    }

    @ViewBuilder
    private func page(_ page: SettingsPage) -> some View {
        switch page {
        case .general: GeneralPage(settings: settings)
        case .appearance: AppearancePage(settings: settings)
        case .mods: ModsPage()
        case .integrations: IntegrationsPage()
        case .agents: AgentsPage()
        #if MISSIONS
        case .missions: MissionsPage()
        #endif
        #if CORAL_MEMORY
        case .memory: MemoryPage()
        #endif
        case .notifications: NotificationsPage(settings: settings)
        case .keyboardShortcuts: KeyboardShortcutsPage(settings: settings, state: state)
        case .savedPrompts: SavedPromptsPage()
        case .savedCommands: SavedCommandsPage()
        case .coralAndiPhone: CoralAndiPhonePage()
        case .privacy: PrivacyPage(settings: settings)
        case .about: AboutPage()
        case .connections, .terminalSettings: EmptyView()
        }
    }
}

/// The sidebar: room for the traffic lights, the search box, the pages, the version.
private struct SettingsSidebar: View {
    @Bindable var state: SettingsWindowState
    var focus: FocusState<SettingsWindowState.Focus?>.Binding

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 46)
            SettingsSearchField(query: $state.query, focus: focus)
                .padding(.bottom, 10)
            nav
            Spacer(minLength: 12)
            Text("Coral Terminal \(Self.shortVersion) · Free")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
                .padding(.leading, 8)
                .padding(.bottom, 14)
        }
        .padding(.horizontal, 12)
    }

    private var nav: some View {
        let pages = state.visiblePages
        return VStack(alignment: .leading, spacing: 3) {
            if pages.isEmpty {
                Text("No settings match")
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .transition(.opacity)
            }
            ForEach(pages) { page in
                SettingsNavRow(page: page, selected: page == state.page,
                               keyboard: focus.wrappedValue == .sidebar) { state.choose(page) }
                    .transition(.opacity)
                if page.dividerAfter, !state.searching {
                    Rectangle().fill(Theme.hairline(0.06)).frame(width: 200, height: 1)
                        .padding(.vertical, 4)
                        .accessibilityHidden(true)
                }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused(focus, equals: .sidebar)
        .onMoveCommand { direction in
            switch direction {
            case .up: state.move(by: -1)
            case .down: state.move(by: 1)
            default: break
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: pages)
        .animation(reduceMotion ? nil : Motion.standard, value: state.page)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings pages")
    }

    /// "0.1": the bundle's short version.
    static var shortVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1"
    }
}

/// The search box: 200 by 27, a magnifier, "Search settings".
private struct SettingsSearchField: View {
    @Binding var query: String
    var focus: FocusState<SettingsWindowState.Focus?>.Binding

    var body: some View {
        HStack(spacing: 6) {
            Icon(.search, .small, .medium)
                .frame(width: 13, height: 13)
                .foregroundStyle(Theme.textTertiary)
                .accessibilityHidden(true)
            TextField("Search settings", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.textPrimary)
                .focused(focus, equals: .search)
                .accessibilityLabel("Search settings")
            if !query.isEmpty {
                Button { query = "" } label: {
                    Icon(.cancelCircle, .regular)
                        .foregroundStyle(Theme.textTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 8)
        .frame(width: 200, height: 27)
        .background(Theme.overlay(0.05), in: .rect(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.hairline(0.06), lineWidth: 1))
        .animation(Motion.hover, value: query.isEmpty)
    }
}

/// One page in the sidebar: 200 by 28, icon and label. Selected: a 10% wash and a medium label.
private struct SettingsNavRow: View {
    let page: SettingsPage
    let selected: Bool
    /// The sidebar has the keyboard: the selected row shows a ring.
    let keyboard: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Icon(page.icon, size: 16)
                    .frame(width: 16, height: 16)
                    .accessibilityHidden(true)
                Text(page.title)
                    .font(.system(size: 13, weight: selected ? .medium : .regular))
                Spacer(minLength: 4)
                if page.opensElsewhere {
                    Icon(.arrowUpRight, .small, .medium)
                        .foregroundStyle(Theme.textTertiary)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .frame(width: 200, height: 28)
            .background(fill, in: .rect(cornerRadius: 7))
            .overlay {
                if selected && keyboard {
                    RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.coralHairline, lineWidth: 1)
                }
            }
            .contentShape(.rect(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityLabel(page.opensElsewhere ? "\(page.title), opens in the main window" : page.title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var fill: Color {
        if selected { return Theme.overlay(0.10) }
        return hovering ? Theme.overlay(0.05) : .clear
    }
}
