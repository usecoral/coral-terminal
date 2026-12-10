import AppKit

/// T1.9: the key that accepts a suggestion's grey text. → by default, as in fish and Warp; the → chip's menu offers
/// Tab and ⇧→ too, and Settings › Keyboard shortcuts takes any other (Figma AC2b, AC2c). End always accepts as well.
enum SuggestionKeys {
    static let defaultAccept = KeyCombo(key: "right")
    /// The chip menu's choices, in order.
    static let menuChoices = [defaultAccept, KeyCombo(key: "tab"), KeyCombo(key: "right", shift: true)]
    /// The End key's code.
    static let endKeyCode: UInt16 = 119

    /// A key that may accept: one that types nothing on its own (an arrow, Tab, End) with any modifiers, or anything
    /// with ⌃ or ⌘. Never a plain letter, Space, Return or Delete, which would take typing away.
    static func canAccept(_ combo: KeyCombo) -> Bool {
        if ["return", "delete", "space"].contains(combo.key) { return false }
        if ["right", "left", "up", "down", "tab", "end"].contains(combo.key) { return true }
        return combo.command || combo.control
    }

    /// The combo `event` makes, with or without ⌘ and ⌃ (unlike `KeyCombo(event:)`, which wants one of them).
    @MainActor
    static func combo(of event: NSEvent) -> KeyCombo? {
        guard event.type == .keyDown else { return nil }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let name = event.keyCode == endKeyCode ? "end" : KeyCombo.keyName(code: event.keyCode, layout: event.shortcutKey)
        guard let name else { return nil }
        return KeyCombo(key: name, command: mods.contains(.command), shift: mods.contains(.shift),
                        option: mods.contains(.option), control: mods.contains(.control))
    }

    /// True when `event` accepts: the chosen key, or End alone.
    @MainActor
    static func accepts(_ event: NSEvent, chosen: KeyCombo) -> Bool {
        guard let combo = combo(of: event) else { return false }
        return combo == chosen || combo == KeyCombo(key: "end")
    }

    /// Text that can go into the shell as typed keys: no control characters, no line breaks.
    static func isTypeable(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { s in
            !(s.value < 0x20 || s.value == 0x7f || (0x80..<0xa0).contains(s.value)) && !s.properties.isBidiControl
        }
    }

    /// True when `text` holds a character a terminal draws two cells wide (CJK, Hangul, fullwidth forms, most
    /// emoji): grey text is drawn a cell per character, so such a suggestion isn't shown.
    static func hasWide(_ text: String) -> Bool {
        text.unicodeScalars.contains { s in
            switch s.value {
            case 0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60,
                 0xFFE0...0xFFE6, 0x1F300...0x1FAFF, 0x20000...0x3FFFD: true
            default: false
            }
        }
    }

    /// The chip's label for `combo`: "→", "Tab", "⇧→", "⌃F".
    static func label(_ combo: KeyCombo) -> String {
        switch (combo.key, combo.command || combo.control || combo.option || combo.shift) {
        case ("tab", false): "Tab"
        case ("end", false): "End"
        default: combo.shown
        }
    }
}
