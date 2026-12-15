import AppKit

/// Screenshot anywhere's consent (T5.21 phase 4, Figma LP8's weak spot): before macOS's own Screen Recording prompt,
/// Coral says in plain words what it will see and when, and goes on only on the person's yes. Once macOS has said no,
/// its prompt never shows again, so the second card sends them to the switch in System Settings instead.
@MainActor
enum ScreenshotConsent {
    /// Set once Coral's card was answered yes and macOS's prompt shown.
    static let askedKey = "screenshot.screenRecordingAsked"

    /// The card's words: the first time, and once macOS's prompt has been shown.
    static func words(asked: Bool, key: String) -> (title: String, body: String, yes: String) {
        if asked {
            return ("Turn on Screen Recording for Coral Terminal",
                    "macOS keeps it off until you turn it on in System Settings › Privacy & Security › Screen & System "
                        + "Audio Recording. Then quit and open Coral Terminal again.\n\nCoral looks at your screen only when "
                        + "you press \(key), and nothing leaves your Mac until you press Send, Add to message, Copy or Save.",
                    "Open System Settings")
        }
        return ("Let Coral Terminal take screenshots?",
                "To take a screenshot of any app, macOS has to let Coral Terminal see your screen (Screen Recording). "
                    + "That lets it see everything on screen, so here is what Coral does with it:\n\n"
                    + "• It looks only when you press \(key), never on its own.\n"
                    + "• Nothing leaves your Mac until you press Send, Add to message, Copy or Save.\n"
                    + "• You can turn it off any time in System Settings.\n\n"
                    + "macOS asks next. If it sends you to System Settings, turn on Coral Terminal there, then open it again.",
                "Continue")
    }

    /// True when Coral may read the screen now. Otherwise shows the card, and on yes asks macOS (or opens System
    /// Settings); false then, as macOS's answer only counts after Coral Terminal starts again.
    static func ensure(on window: NSWindow?) async -> Bool {
        if ScreenCapture.allowed { return true }
        let defaults = UserDefaults.standard
        let asked = defaults.bool(forKey: askedKey)
        let key = ShortcutMap.shown(.screenshot)
        let words = words(asked: asked, key: key)
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = words.title
        alert.informativeText = words.body
        alert.addButton(withTitle: words.yes)
        alert.addButton(withTitle: "Not now")
        let answer = await TrustSheets.present(alert, on: window, escapeButton: 1)
        guard answer == .alertFirstButtonReturn else { return false }
        if asked {
            NSWorkspace.shared.open(ScreenCapture.settingsURL)
            return false
        }
        defaults.set(true, forKey: askedKey)
        return ScreenCapture.request()
    }
}
