import AppKit

/// The trust layer's AppKit side: every alert and open or save panel goes up from here, as a sheet on a window
/// or, with no window on screen to hold it, as its own. One rule for both: a window that isn't visible (closed,
/// minimized) would hold a sheet nobody sees. `TrustLayerTests` lists the files that may call it.
@MainActor
enum TrustSheets {
    /// Shows `alert` as a sheet on `window` when it is on screen, else as its own window. Esc presses
    /// `escapeButton` even when that button has Return.
    static func present(_ alert: NSAlert, on window: NSWindow?,
                        escapeButton: Int? = nil) async -> NSApplication.ModalResponse {
        var monitor: Any?
        if let escapeButton, alert.buttons.indices.contains(escapeButton) {
            let button = alert.buttons[escapeButton]
            let alertWindow = alert.window
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                nonisolated(unsafe) let event = event
                let used = MainActor.assumeIsolated { () -> Bool in
                    guard event.window === alertWindow, event.keyCode == 53,
                          event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty
                    else { return false }
                    button.performClick(nil)
                    return true
                }
                return used ? nil : event
            }
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        if let window, window.isVisible {
            return await alert.beginSheetModal(for: window)
        }
        return alert.runModal()
    }

    /// `alert` as its own window, before anything else goes on (quitting).
    static func runAlone(_ alert: NSAlert) -> NSApplication.ModalResponse {
        alert.runModal()
    }

    /// `panel` as a sheet on `window` when it is on screen, else as its own window.
    static func run(_ panel: NSSavePanel, on window: NSWindow?) async -> NSApplication.ModalResponse {
        if let window, window.isVisible {
            return await panel.beginSheetModal(for: window)
        }
        return panel.runModal()
    }

    /// `panel` as a sheet on `window` when it is on screen, else as its own window; `completion` gets the answer.
    static func run(_ panel: NSSavePanel, on window: NSWindow?,
                    completion: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window, window.isVisible {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }
}
