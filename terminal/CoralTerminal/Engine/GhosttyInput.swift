// Adapted from Ghostty (MIT), macos/Sources/Ghostty/Ghostty.Input.swift and NSEvent+Extension.swift.
import AppKit
import Carbon
import Darwin
import GhosttyKit
import xlocale

enum GhosttyInput {
    static func mods(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
        var mods = GHOSTTY_MODS_NONE.rawValue
        if flags.contains(.shift) { mods |= GHOSTTY_MODS_SHIFT.rawValue }
        if flags.contains(.control) { mods |= GHOSTTY_MODS_CTRL.rawValue }
        if flags.contains(.option) { mods |= GHOSTTY_MODS_ALT.rawValue }
        if flags.contains(.command) { mods |= GHOSTTY_MODS_SUPER.rawValue }
        if flags.contains(.capsLock) { mods |= GHOSTTY_MODS_CAPS.rawValue }

        // Sided modifiers only exist in the device-dependent bits.
        let raw = flags.rawValue
        if raw & UInt(NX_DEVICERSHIFTKEYMASK) != 0 { mods |= GHOSTTY_MODS_SHIFT_RIGHT.rawValue }
        if raw & UInt(NX_DEVICERCTLKEYMASK) != 0 { mods |= GHOSTTY_MODS_CTRL_RIGHT.rawValue }
        if raw & UInt(NX_DEVICERALTKEYMASK) != 0 { mods |= GHOSTTY_MODS_ALT_RIGHT.rawValue }
        if raw & UInt(NX_DEVICERCMDKEYMASK) != 0 { mods |= GHOSTTY_MODS_SUPER_RIGHT.rawValue }
        return ghostty_input_mods_e(mods)
    }

    static func flags(_ mods: ghostty_input_mods_e) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if mods.rawValue & GHOSTTY_MODS_SHIFT.rawValue != 0 { flags.insert(.shift) }
        if mods.rawValue & GHOSTTY_MODS_CTRL.rawValue != 0 { flags.insert(.control) }
        if mods.rawValue & GHOSTTY_MODS_ALT.rawValue != 0 { flags.insert(.option) }
        if mods.rawValue & GHOSTTY_MODS_SUPER.rawValue != 0 { flags.insert(.command) }
        return flags
    }

    static func mouseButton(_ buttonNumber: Int) -> ghostty_input_mouse_button_e {
        switch buttonNumber {
        case 0: GHOSTTY_MOUSE_LEFT
        case 1: GHOSTTY_MOUSE_RIGHT
        case 2: GHOSTTY_MOUSE_MIDDLE
        case 3: GHOSTTY_MOUSE_EIGHT  // back
        case 4: GHOSTTY_MOUSE_NINE   // forward
        default: GHOSTTY_MOUSE_UNKNOWN
        }
    }

    /// Packed `ghostty_input_scroll_mods_t`: bit 0 is precision, bits 1-3 the momentum phase.
    static func scrollMods(precise: Bool, momentum: NSEvent.Phase) -> ghostty_input_scroll_mods_t {
        let phase: ghostty_input_mouse_momentum_e = switch momentum {
        case .began: GHOSTTY_MOUSE_MOMENTUM_BEGAN
        case .stationary: GHOSTTY_MOUSE_MOMENTUM_STATIONARY
        case .changed: GHOSTTY_MOUSE_MOMENTUM_CHANGED
        case .ended: GHOSTTY_MOUSE_MOMENTUM_ENDED
        case .cancelled: GHOSTTY_MOUSE_MOMENTUM_CANCELLED
        case .mayBegin: GHOSTTY_MOUSE_MOMENTUM_MAY_BEGIN
        default: GHOSTTY_MOUSE_MOMENTUM_NONE
        }
        return (precise ? 1 : 0) | (Int32(phase.rawValue) << 1)
    }
}

extension NSEvent {
    /// A key event without `text`: the caller owns that C string's lifetime.
    func ghosttyKeyEvent(_ action: ghostty_input_action_e,
                         translationMods: NSEvent.ModifierFlags? = nil) -> ghostty_input_key_s {
        var ev = ghostty_input_key_s()
        ev.action = action
        ev.keycode = UInt32(keyCode)
        ev.text = nil
        ev.composing = false
        ev.mods = GhosttyInput.mods(modifierFlags)
        // macOS doesn't say which modifiers produced the text. Control and command never do; assume the rest did.
        ev.consumed_mods = GhosttyInput.mods((translationMods ?? modifierFlags).subtracting([.control, .command]))
        ev.unshifted_codepoint = 0
        if type == .keyDown || type == .keyUp,
           let scalar = characters(byApplyingModifiers: [])?.unicodeScalars.first {
            ev.unshifted_codepoint = scalar.value
        }
        return ev
    }

    /// The text Ghostty should see (`KeyText.ghosttyCharacters`).
    var ghosttyCharacters: String? {
        KeyText.ghosttyCharacters(characters) { self.characters(byApplyingModifiers: self.modifierFlags.subtracting(.control)) }
    }
}

extension String {
    /// Nil when empty or starting with an ASCII control character, which Ghostty encodes from the key itself.
    var ghosttyKeyText: String? { KeyText.keyText(self) }
}

/// The decisions of the key path that don't need a window, kept apart so they can be tested.
enum KeyText {
    /// What a key event carries as text. Nil when empty or starting with an ASCII control character (C0 or DEL):
    /// Ghostty encodes those from the key and its modifiers, which the kitty keyboard protocol needs.
    static func keyText(_ text: String) -> String? {
        guard let scalar = text.unicodeScalars.first else { return nil }
        return scalar.value < 0x20 || scalar.value == 0x7F ? nil : text
    }

    /// The text Ghostty should see for an event's `characters`. A lone control character is replaced by the same key
    /// without control (Ghostty's encoder applies control itself), and the private-use range AppKit gives function
    /// keys is dropped.
    static func ghosttyCharacters(_ characters: String?, withoutControl: () -> String?) -> String? {
        guard let characters else { return nil }
        if characters.unicodeScalars.count == 1, let scalar = characters.unicodeScalars.first {
            if scalar.value < 0x20 { return withoutControl() }
            if scalar.value >= 0xF700 && scalar.value <= 0xF8FF { return nil }
        }
        return characters
    }

    /// A lone C0 control character typed while the IME composes belongs to the IME (Ctrl-H cancelling Japanese
    /// input, say), never to the shell.
    static func isComposingControl(_ text: String?, composing: Bool) -> Bool {
        guard composing, let text, text.unicodeScalars.count == 1,
              let scalar = text.unicodeScalars.first else { return false }
        return scalar.value < 0x20
    }

    /// The modifiers to translate a key with: the event's own flags (dead keys need their hidden bits) with only
    /// shift, control, option and command taken from what Ghostty says (`macos-option-as-alt` drops option).
    static func translationFlags(event: NSEvent.ModifierFlags,
                                 ghostty: NSEvent.ModifierFlags) -> NSEvent.ModifierFlags {
        var flags = event
        for flag in [NSEvent.ModifierFlags.shift, .control, .option, .command] {
            if ghostty.contains(flag) { flags.insert(flag) } else { flags.remove(flag) }
        }
        return flags
    }

    /// After an IME commits its text on a key, whether that key should still reach the shell. Cursor moves do (Korean
    /// commits on an arrow); plain Left doesn't, since AppKit already leaves the caret after the commit. keyDown also
    /// replays a key the input method passed on as a command (Korean's Return), which only it can see.
    static func replaysAfterCommit(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        switch Int(keyCode) {
        case kVK_DownArrow, kVK_RightArrow, kVK_UpArrow: true
        case kVK_LeftArrow: !flags.isDisjoint(with: [.shift, .control, .option, .command])
        default: false
        }
    }

    /// Display columns of the first `utf16Prefix` UTF-16 units of `text` (marked text, where the IME's caret sits):
    /// wide CJK counts 2, combining marks 0. A scalar counts once, only when the prefix holds all of it; `NSNotFound`
    /// is 0.
    static func columns(_ text: String, utf16Prefix: Int) -> Int {
        guard utf16Prefix != NSNotFound, utf16Prefix > 0 else { return 0 }
        let limit = min(utf16Prefix, text.utf16.count)
        // wcwidth answers -1 for anything past ASCII in the C locale, which an app runs in unless it asks.
        let previous = uselocale(utf8Locale)
        defer { uselocale(previous) }
        var units = 0, columns = 0
        for scalar in text.unicodeScalars {
            units += scalar.utf16.count
            guard units <= limit else { break }
            columns += max(0, Int(wcwidth(wchar_t(bitPattern: scalar.value))))
        }
        return columns
    }

    nonisolated(unsafe) private static let utf8Locale = newlocale(LC_CTYPE_MASK, "UTF-8", nil)

    /// What one key press sends, once the input method has seen it.
    enum Step: Equatable {
        /// Text the IME committed, sent as typed text with no key attached (so no protocol encodes it as a key).
        case committed(String)
        /// The key itself, with this text (nil: Ghostty encodes the key alone) and composing state.
        case key(text: String?, composing: Bool)
    }

    /// The steps for a keyDown, given the marked text before and after `interpretKeyEvents`, whether the key switched
    /// the input source, what the IME committed during it (`insertText`), and the key's own text.
    static func plan(markedBefore: Bool, markedAfter: Bool, layoutChanged: Bool, committed: [String],
                     keyCharacters: String?, eventCharacters: String?, replaysAfterCommit: Bool) -> [Step] {
        // A key that switched input sources (an IME toggle) was for the system, not the shell.
        if !markedBefore && layoutChanged { return [] }
        // A key that ended composition (Backspace cancelling Japanese input) isn't encoded either.
        let composing = markedAfter || markedBefore
        if markedBefore && !committed.isEmpty {
            var steps: [Step] = committed.filter { !isComposingControl($0, composing: composing) }.map { .committed($0) }
            if replaysAfterCommit { steps.append(.key(text: nil, composing: false)) }
            return steps
        }
        if !committed.isEmpty {
            return committed.filter { !isComposingControl($0, composing: composing) }.map { .key(text: $0, composing: false) }
        }
        if isComposingControl(eventCharacters, composing: composing) { return [] }
        return [.key(text: keyCharacters, composing: composing)]
    }
}

/// Joins UTF-16 halves some input methods commit one `insertText` at a time. A trail without a lead is dropped, as
/// Terminal.app does.
struct SurrogateJoiner {
    private var lead: UTF16.CodeUnit?

    mutating func join(_ text: NSString) -> String {
        if text.length == 1 {
            let unit = text.character(at: 0)
            if UTF16.isLeadSurrogate(unit) {
                lead = unit
                return ""
            }
            if UTF16.isTrailSurrogate(unit) {
                defer { lead = nil }
                guard let lead else { return "" }
                return String(decoding: [lead, unit], as: UTF16.self)
            }
        }
        lead = nil
        return text as String
    }
}

/// Keys whose press reached Ghostty. A release goes to Ghostty only for those: a ⌘ shortcut the menu took never
/// reached it, and with the kitty keyboard protocol's event types on (Codex asks for them) its lone release would
/// reach the program as a key.
struct PressedKeys {
    private var down: Set<UInt16> = []

    mutating func pressed(_ keyCode: UInt16) { down.insert(keyCode) }

    /// True when the release should be sent; forgets the key either way.
    mutating func released(_ keyCode: UInt16) -> Bool { down.remove(keyCode) != nil }

    /// Focus moved away: AppKit may never deliver those keys' releases here.
    mutating func reset() { down.removeAll() }
}
