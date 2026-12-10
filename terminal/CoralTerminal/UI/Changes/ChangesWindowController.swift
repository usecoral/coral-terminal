import AppKit
import SwiftUI

/// Changes in their own window (C): the same pane, bound to the tab's same `ChangesState`, with a bottom bar
/// to send the comments. One window per tab; the workspace window controller keeps them and closes them with it.
/// The changes keys work here too, through this window's own key monitor.
@MainActor
final class ChangesWindowController: NSObject, NSWindowDelegate {
    let tabID: String
    let window: NSWindow
    private let state: ChangesState
    private let actions: CoralActions
    private let ui: WorkspaceUI
    private var monitors: [Any] = []
    /// Called once the window has closed, whoever closed it.
    var onClose: (() -> Void)?

    init(tab: TabItem, state: ChangesState, actions: CoralActions, ui: WorkspaceUI) {
        tabID = tab.id
        self.state = state
        self.actions = actions
        self.ui = ui
        let project = actions.workspace.projects.first { $0.id == tab.projectID }?.name
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 700),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = [tab.agentName, "changes", project].compactMap { $0 }.joined(separator: " · ")
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 640, height: 420)
        window.tabbingMode = .disallowed
        window.backgroundColor = Theme.canvasNS
        window.delegate = self
        let root = ChangesWindowRoot(tab: tab, actions: actions, state: state,
                                     toastAction: { [weak ui] id in ui?.toastAction(for: id) }) { [weak self] in
            self?.window.performClose(nil)
        }
        window.contentView = NSHostingView(rootView: root)
        window.center()
        installMonitors()
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
    }

    /// Closes it from elsewhere (⌥D, the main window closing). `onClose` still runs.
    func close() {
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        let done = onClose
        onClose = nil
        done?()
    }

    // MARK: Keys and clicks

    private func installMonitors() {
        if let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            nonisolated(unsafe) let event = event
            let used = MainActor.assumeIsolated {
                guard let self, event.window === self.window, self.window.isKeyWindow else { return false }
                return self.handleKey(event)
            }
            return used ? nil : event
        }) { monitors.append(keys) }
        if let clicks = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] event in
            nonisolated(unsafe) let event = event
            MainActor.assumeIsolated {
                guard let self, event.window === self.window else { return }
                ChangesClicks.release(self.window, for: event)
            }
            return event
        }) { monitors.append(clicks) }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard !(window.firstResponder is NSText) else { return false }
        return ChangesKeys.handle(event, state: state, escape: { false }, send: { [actions, tabID = tabID] in
            actions.showToast(Toast(text: Toast.sampleSendText, changesTab: tabID))
        })
    }
}

/// A click in the changes view takes the keyboard back from a text field (so J, K, N and P work), unless it
/// lands in a text field itself.
@MainActor
enum ChangesClicks {
    static func release(_ window: NSWindow, for event: NSEvent) {
        guard let content = window.contentView, let frame = content.superview else { return }
        let hit = frame.hitTest(frame.convert(event.locationInWindow, from: nil))
        var view = hit
        while let v = view {
            if v is NSText || v is NSTextField || v is NSScroller { return }
            view = v.superview
        }
        // After the click is delivered, so a button in the pane still gets it first.
        DispatchQueue.main.async { [weak window] in
            guard let window, !(window.firstResponder is NSText) || window.firstResponder is ComposerTextView
            else { return }
            window.makeFirstResponder(nil)
        }
    }
}

/// Window C's content: the pane, then "2 comments on query.ts · Mark all viewed · Send to Codex 1 ⌘↵".
private struct ChangesWindowRoot: View {
    /// The tab as it was when the window opened; the live one is read from the model while it exists.
    let tab: TabItem
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let state: ChangesState
    /// The toast pill's action (Redo), kept by the workspace window's UI.
    let toastAction: (UUID) -> (() -> Void)?
    let close: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let live = model.tabs.first { $0.id == tab.id } ?? tab
        VStack(spacing: 0) {
            ChangesPane(state: state, tab: live, inWindow: true, onClose: close)
                // This tab's changes toasts show here, where the action was, above the bar.
                .overlay(alignment: .bottom) { toast }
            Rectangle().fill(Theme.canvasHairline).frame(height: 1)
            ChangesWindowBar(state: state) {
                actions.showToast(Toast(text: Toast.sampleSendText, changesTab: tab.id))
            }
        }
        .background(Theme.canvas)
        .frame(minWidth: 640, minHeight: 420)
    }

    @ViewBuilder
    private var toast: some View {
        if let toast = model.toast, toast.changesTab == tab.id {
            ToastView(toast: toast) {
                if let run = toastAction(toast.id) {
                    run()
                    actions.dismissToast()
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 14)
            .id(toast.id)
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// "2 comments on query.ts", Mark all viewed, Send to the agent.
struct ChangesWindowBar: View {
    let state: ChangesState
    let send: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(Self.summary(state.session.comments))
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .contentTransition(.opacity)
            Spacer(minLength: 12)
            CTButton("Mark all viewed") { state.markAllViewed() }
            CTButton("Send to \(state.agentName)", key: "⌘↵", style: .primary, action: send)
        }
        .padding(.horizontal, 14)
        .frame(height: 52)
        .background(Theme.canvas)
    }

    /// "2 comments on query.ts", "3 comments on 2 files"; nothing when there are none.
    static func summary(_ comments: [LineComment]) -> String {
        guard !comments.isEmpty else { return "" }
        let files = Set(comments.map(\.path))
        let count = comments.count == 1 ? "1 comment" : "\(comments.count) comments"
        let on = files.count == 1 ? (files.first! as NSString).lastPathComponent : "\(files.count) files"
        return "\(count) on \(on)"
    }
}
