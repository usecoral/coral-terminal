import AppKit

/// How the window reads a key press with the person's own shortcuts (Settings › Keyboard shortcuts). The press is
/// turned into the default keys of the command it now runs, so the window's key handling stays written against the
/// defaults. Pure, so it is tested.
enum ShortcutKeys {
    enum Resolution: Equatable {
        /// Not a window shortcut: handled as it is.
        case untouched
        /// A default that was moved to other keys and that nothing took over: it does nothing (the window takes
        /// it, so a menu item with the same keys can't fire in its place).
        case freed
        /// Runs this command: handle it as the command's default keys.
        case command(ShortcutCommand)
    }

    static func resolve(_ combo: KeyCombo, overrides: [String: KeyCombo]) -> Resolution {
        guard !overrides.isEmpty else { return .untouched }
        if let command = ShortcutCommand.allCases.first(where: { ShortcutMap.combo($0, overrides: overrides) == combo }) {
            return .command(command)
        }
        if ShortcutCommand.allCases.contains(where: { $0.defaultCombo == combo }) { return .freed }
        return .untouched
    }

    static func modifiers(_ combo: KeyCombo) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if combo.command { flags.insert(.command) }
        if combo.shift { flags.insert(.shift) }
        if combo.option { flags.insert(.option) }
        if combo.control { flags.insert(.control) }
        return flags
    }

    /// A menu item's key equivalent for `combo`: its character, or AppKit's for a named key.
    static func menuKey(_ combo: KeyCombo) -> String {
        let named: [String: Int] = [
            "up": NSUpArrowFunctionKey, "down": NSDownArrowFunctionKey, "left": NSLeftArrowFunctionKey,
            "right": NSRightArrowFunctionKey, "return": 0x0D, "tab": 0x09, "space": 0x20, "delete": 0x08,
        ]
        guard let code = named[combo.key], let scalar = UnicodeScalar(code) else { return combo.key }
        return String(Character(scalar))
    }

    /// The character the window compares ("t"); empty for named keys, which it reads by key code.
    static func character(_ combo: KeyCombo) -> String { combo.key.count == 1 ? combo.key : "" }

    /// The ANSI key code for the keys the defaults use (the window reads arrows and 0 by code).
    static func keyCode(_ key: String) -> UInt16? {
        let codes: [String: UInt16] = [
            "up": 126, "down": 125, "left": 123, "right": 124, "return": 36, "tab": 48, "space": 49, "delete": 51,
            "0": 29, "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26, "8": 28, "9": 25,
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
            "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38,
            "k": 40, "n": 45, "m": 46, ",": 43, ".": 47, "[": 33, "]": 30, "=": 24, "-": 27,
        ]
        return codes[key]
    }
}

/// The way home (docs/36 §10.4): ⌃⌥⇧Esc puts Coral's own layout and shortcuts back. Nothing can take these keys. It is
/// no `ShortcutCommand`, so no page and no keys file lists it; Esc is no key a shortcut can name (`KeyCombo.keyName`,
/// `KeysFile.combo`); and the window reads this press before any shortcut of the person's (`matches`, on the press as
/// it came, not as `ShortcutKeys.resolve` turns it).
enum ResetKey {
    static func matches(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        keyCode == 53 && modifiers.intersection([.command, .control, .option, .shift]) == [.control, .option, .shift]
    }
}
