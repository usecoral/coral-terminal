import AppKit
import Carbon

/// Names a pressed key for shortcuts the way the menu bar does. With ⌘ held it is what the keyboard layout gives
/// with ⌘: a Hebrew, Russian, Arabic or Greek layout types its own letters and answers ⌘ with Latin ones, so ⌘K is
/// the key marked K on each of them, and "Dvorak – QWERTY ⌘" moves its letters under ⌘ on purpose. Without ⌘ it is
/// what the key types, as the terminal reads ⌃C, and the ⌘ letter only where the key types none of ours ("ל").
@MainActor
enum KeyLayout {
    /// The name of the key in a key event: one lowercased character ("k" for ⌘K and ⇧⌘K), or "" for a key that
    /// has none. Shift, Option and Control never change it.
    static func shortcutKey(_ event: NSEvent) -> String {
        guard event.type == .keyDown || event.type == .keyUp else { return "" }
        let code = event.keyCode
        return shortcutKey(commandHeld: event.modifierFlags.contains(.command),
                           command: event.characters(byApplyingModifiers: .command),
                           plain: event.characters(byApplyingModifiers: []),
                           latin: { latinCharacter(code: code) }) ?? ""
    }

    /// The rule, pure so it is tested with each layout's own letters. Of what the key gives with ⌘ (`command`) and
    /// what it types alone (`plain`), the one that goes with the press when it is ASCII, else the other when it is,
    /// else what the key gives on the Latin layout macOS keeps beside a layout with no Latin letters at all
    /// (`latin`, asked only then). A key that is ASCII nowhere keeps its own character ("ü" on German). Nil for a
    /// key that types nothing, a space or a control character.
    nonisolated static func shortcutKey(commandHeld: Bool, command: String?, plain: String?,
                                        latin: () -> String?) -> String? {
        let own = (commandHeld ? [command, plain] : [plain, command]).compactMap(key)
        if let ascii = own.first(where: \.isASCII) { return String(ascii) }
        if let other = key(latin()), other.isASCII { return String(other) }
        return own.first.map { String($0) }
    }

    /// The name of the key that types `typed` on one of `layouts` (the keyboard layouts turned on, when nil), when
    /// that name is another, ASCII one ("k" for "ל" with a Hebrew layout on); nil otherwise. For shortcuts stored by
    /// what their key types, as they were before keys had these names, and as someone may write them in `keys.json`.
    static func name(ofKeyTyping typed: Character, commandHeld: Bool, in layouts: [TISInputSource]? = nil) -> String? {
        let filter = [kTISPropertyInputSourceType as String: kTISTypeKeyboardLayout as String] as CFDictionary
        let turnedOn = { TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] ?? [] }
        for layout in layouts ?? turnedOn() {
            for code in UInt16(0)..<128 where key(character(code: code, command: false, layout: layout)) == typed {
                let name = shortcutKey(commandHeld: commandHeld,
                                       command: character(code: code, command: true, layout: layout),
                                       plain: String(typed), latin: { nil })
                if let name, name.first?.isASCII == true, name != String(typed) { return name }
            }
        }
        return nil
    }

    /// One level's character as a key name: lowercased; nil for nothing, a space or a control character.
    private nonisolated static func key(_ level: String?) -> Character? {
        guard let first = level?.lowercased().first, !first.isWhitespace,
              first.unicodeScalars.first?.properties.generalCategory != .control else { return nil }
        return first
    }

    /// What the key gives with ⌘ on the Latin layout in use, or last used: the one macOS itself falls back to.
    private static func latinCharacter(code: UInt16) -> String? {
        guard let layout = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
        return character(code: code, command: true, layout: layout)
    }

    /// What `layout` gives for a key, alone or with ⌘; nil when it gives nothing or isn't a keyboard layout.
    /// A dead key gives its own character.
    static func character(code: UInt16, command: Bool, layout: TISInputSource) -> String? {
        guard let property = TISGetInputSourceProperty(layout, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var length = 0
        var units = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { bytes -> OSStatus in
            guard let base = bytes.baseAddress else { return OSStatus(paramErr) }
            return UCKeyTranslate(base.assumingMemoryBound(to: UCKeyboardLayout.self), code, UInt16(kUCKeyActionDown),
                                  command ? UInt32(cmdKey >> 8) & 0xFF : 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys, units.count, &length, &units)
        }
        guard status == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: units, count: length)
    }
}

extension NSEvent {
    /// The key's name for shortcuts ("k" for ⌘K on every layout); see `KeyLayout`.
    @MainActor var shortcutKey: String { KeyLayout.shortcutKey(self) }
}
