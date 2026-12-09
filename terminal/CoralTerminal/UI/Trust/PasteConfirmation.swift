import AppKit

/// The question shown when a paste trips Ghostty's paste protection: several lines into a program that didn't ask
/// for bracketed paste (each line may run as a command), or text holding the bracketed-paste end sequence (which
/// would let the rest escape the bracket and run). Programs reading the clipboard (OSC 52, kitty) never get here:
/// those reads stay denied until they have a consent design of their own.
enum PasteConfirmation {
    static let bracketEnd = "\u{1b}[201~"
    static let message = "It may run as commands."
    static let pasteButton = "Paste"
    static let cancelButton = "Cancel"

    static func title(for text: String) -> String {
        if text.contains(bracketEnd) { return "Paste text with control codes?" }
        let count = lines(in: text)
        return count == 1 ? "Paste 1 line?" : "Paste \(count) lines?"
    }

    /// Lines as a shell would run them: CR, LF and CRLF each end one; a last line without an ending still counts.
    static func lines(in text: String) -> Int {
        var count = 0
        var open = false
        var afterCR = false
        for unit in text.utf8 {
            switch unit {
            case 0x0D:
                count += 1
                open = false
                afterCR = true
            case 0x0A:
                if !afterCR { count += 1 }
                open = false
                afterCR = false
            default:
                open = true
                afterCR = false
            }
        }
        return count + (open ? 1 : 0)
    }

    /// Asks on `window` as a sheet; Paste is the default (Return), Cancel answers Escape.
    @MainActor
    static func ask(_ text: String, on window: NSWindow, completion: @escaping @MainActor (Bool) -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title(for: text)
        alert.informativeText = message
        alert.addButton(withTitle: pasteButton)
        alert.addButton(withTitle: cancelButton)
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated { completion(response == .alertFirstButtonReturn) }
        }
    }
}
