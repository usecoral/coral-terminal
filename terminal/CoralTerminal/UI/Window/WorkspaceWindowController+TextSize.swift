import AppKit

/// K3+++ text size (Figma TS1, TS2): View › Bigger, Smaller, Actual Size for the open tab, and herdr's `app.zoom_*`.
extension WorkspaceWindowController {
    /// ⌘+, ⌘− or ⌘0 on the open tab: its terminal's text a point bigger or smaller, or Settings' size again, said in
    /// a toast. On the Chat face, the chat's text (Settings › Chat text). False with no tab to change.
    func changeTextSize(_ how: CoralAction.TextStep) -> Bool {
        guard !ui.homeShown, !ui.connectionsShown, let tab = model.selectedTab else { return false }
        return changeTextSize(how, of: tab)
    }

    /// The same for `tab`: the toast's Actual Size resets the tab it spoke of, even after another one opened.
    private func changeTextSize(_ how: CoralAction.TextStep, of tab: TabItem) -> Bool {
        if ui.face(for: tab) == .chat { return changeChatText(how) }
        let base = TerminalSettings.shared.terminalFontSize
        let step = TextSize.step(after: tab.textStep, how, base: base)
        if how == .actual, step == tab.textStep, tellSidebarMoved() { return true }
        actions.updateTab(tab.id) { $0.textStep = step }
        store.existing(tab.id)?.setTextSize(step == 0 ? nil : TextSize.points(base: base, step: step))
        let percent = TextSize.percent(base: base, step: step)
        // One toast that updates while the keys are pressed; at 100% there is nothing to undo.
        let toast = Toast(text: "Text \(percent)%", action: step == 0 ? nil : "Actual Size",
                          key: step == 0 ? nil : ShortcutMap.shown(.textActualSize), seconds: 2, plain: true)
        let id = tab.id
        ui.showToast(toast) { [weak self] in
            guard let self, let tab = self.model.tabs.first(where: { $0.id == id }) else { return }
            _ = self.changeTextSize(.actual, of: tab)
        }
        return true
    }

    /// Every tab's own size again over Settings' size, after Settings changed it (the engine keeps the old points).
    func applyTextSizes() {
        let base = TerminalSettings.shared.terminalFontSize
        for tab in model.tabs where tab.textStep != 0 {
            store.existing(tab.id)?.setTextSize(TextSize.points(base: base, step: tab.textStep))
        }
    }

    private func changeChatText(_ how: CoralAction.TextStep) -> Bool {
        let settings = TerminalSettings.shared
        let next = TextSize.chatText(after: settings.chatText, how)
        settings.chatText = next
        let words = switch next {
        case .smaller: "Smaller"
        case .standard: "Standard"
        case .larger: "Larger"
        }
        actions.showToast(Toast(text: "Chat text: \(words)", seconds: 2, plain: true))
        return true
    }

    /// ⌘0 was Show the sidebar until K3+++. The first ⌘0 that changes nothing (the text is already Settings' size,
    /// so the person likely meant the sidebar) says where the sidebar went, once, and only while it is still ⌃⌘S.
    private func tellSidebarMoved() -> Bool {
        let key = "k3ppp.sidebarMovedTold"
        guard !UserDefaults.standard.bool(forKey: key), TerminalSettings.shared.shortcuts[ShortcutCommand.toggleSidebar.rawValue] == nil
        else { return false }
        UserDefaults.standard.set(true, forKey: key)
        actions.showToast(Toast(text: "⌘0 is Actual Size now. Sidebar: \(ShortcutMap.shown(.toggleSidebar))", seconds: 6))
        return true
    }
}
