import AppKit

/// Stopping a lead whose started tabs still work (Figma AS7): one sheet, "Stop Claude 4 and the 2 it started?", with
/// Cancel, Only Claude 4 and Stop all 3. Stop all is never the default; Esc is Cancel. Closing such a lead (⌘W) asks
/// the same, as "Close Claude 4 and stop the 2 it started?".
@MainActor
enum StopTree {
    /// What asks, per window (`WorkspaceUI.serial`): the started strip's Stop all reaches its window's controller here.
    static var askers: [Int: @MainActor (String) -> Void] = [:]

    /// How the tabs are stopped: Ctrl+C through the surface (the key for Grok), as the person's own stop.
    static var stop: @MainActor (WorkspaceWindowController, [String]) -> Void = { controller, ids in
        controller.stopTabs(ids)
    }

    static func ask(_ lead: String, in ui: WorkspaceUI) { askers[ui.serial]?(lead) }
}

extension WorkspaceWindowController {
    /// Asks before stopping (or closing) `leadID` when tabs it started still work. False when there is nothing to ask
    /// about: the caller goes on as before. True when it asked, or held off because another sheet is up.
    @discardableResult
    func askToStopTree(_ leadID: String, closing: Bool) -> Bool {
        guard let lead = model.tabs.first(where: { $0.id == leadID }),
              let ask = StartedRows.stopAsk(lead: lead, tabs: model.tabs, closing: closing) else { return false }
        guard window.attachedSheet == nil, starter.closing == nil else { return true }
        let alert = NSAlert()
        alert.messageText = ask.title
        alert.informativeText = ask.message
        // Right to left: Stop all, Only Claude 4, Cancel; read left to right as the frame has them.
        let all = alert.addButton(withTitle: ask.all)
        let only = alert.addButton(withTitle: ask.only)
        alert.addButton(withTitle: "Cancel")
        all.hasDestructiveAction = true
        all.keyEquivalent = ""
        only.keyEquivalent = "\r"
        Task { @MainActor [weak self] in
            guard let self else { return }
            let response = await TrustSheets.present(alert, on: self.window, escapeButton: 2)
            let open = Set(self.model.tabs.map(\.id))
            // Only what is still open: a tab may have closed while it asked.
            let tree = ask.tree.filter(open.contains)
            switch response {
            case .alertFirstButtonReturn:
                if closing {
                    StopTree.stop(self, tree)
                    if open.contains(leadID) { self.starter.requestClose(leadID) }
                } else {
                    StopTree.stop(self, ([leadID] + tree).filter(open.contains))
                }
            case .alertSecondButtonReturn:
                guard open.contains(leadID) else { return }
                if closing { self.starter.requestClose(leadID) } else { StopTree.stop(self, [leadID]) }
            default:
                break
            }
        }
        return true
    }
}
