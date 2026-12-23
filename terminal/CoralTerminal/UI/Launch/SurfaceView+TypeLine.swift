import AppKit
import Carbon
import GhosttyKit

extension SurfaceView {
    /// Types `line` as keystrokes (never a paste: zsh keeps a bracketed paste in its buffer without running it),
    /// then presses Return. The key path `sendSmokeInput` uses, in every build. A line break in `line` becomes a
    /// space, so only the one Return runs anything.
    func typeLine(_ line: String) {
        guard let surface else { return }
        let text = line.components(separatedBy: .newlines).joined(separator: " ")
        if !text.isEmpty {
            // Committed text: a key event with no key behind it, so programs see it as typed.
            var ev = ghostty_input_key_s()
            ev.action = GHOSTTY_ACTION_PRESS
            ev.mods = GHOSTTY_MODS_NONE
            ev.consumed_mods = GHOSTTY_MODS_NONE
            text.withCString { ptr in
                ev.text = ptr
                _ = ghostty_surface_key(surface, ev)
            }
        }
        var ev = ghostty_input_key_s()
        ev.keycode = UInt32(kVK_Return)
        ev.action = GHOSTTY_ACTION_PRESS
        _ = ghostty_surface_key(surface, ev)
        ev.action = GHOSTTY_ACTION_RELEASE
        _ = ghostty_surface_key(surface, ev)
    }

    /// One key into the agent's own picker (`ModelSwitch`), as if pressed.
    func press(_ key: ModelSwitch.Key) {
        guard let surface else { return }
        let code = switch key {
        case .up: kVK_UpArrow
        case .down: kVK_DownArrow
        case .left: kVK_LeftArrow
        case .right: kVK_RightArrow
        case .enter: kVK_Return
        case .escape: kVK_Escape
        case .session: kVK_ANSI_S
        case .space: kVK_Space
        case .backspace: kVK_Delete
        }
        var ev = ghostty_input_key_s()
        ev.keycode = UInt32(code)
        ev.mods = GHOSTTY_MODS_NONE
        ev.consumed_mods = GHOSTTY_MODS_NONE
        ev.action = GHOSTTY_ACTION_PRESS
        if let text = key == .session ? "s" : key == .space ? " " : nil {
            ev.unshifted_codepoint = text.unicodeScalars.first!.value
            text.withCString { ptr in
                ev.text = ptr
                _ = ghostty_surface_key(surface, ev)
            }
            ev.text = nil
        } else {
            _ = ghostty_surface_key(surface, ev)
        }
        ev.action = GHOSTTY_ACTION_RELEASE
        _ = ghostty_surface_key(surface, ev)
    }

    /// Ctrl-C, as if pressed: stops what runs in the terminal (a saved command's Stop).
    func interrupt() {
        guard let surface else { return }
        var ev = ghostty_input_key_s()
        ev.keycode = UInt32(kVK_ANSI_C)
        ev.mods = GHOSTTY_MODS_CTRL
        ev.consumed_mods = GHOSTTY_MODS_NONE
        ev.action = GHOSTTY_ACTION_PRESS
        "\u{3}".withCString { ptr in
            ev.text = ptr
            _ = ghostty_surface_key(surface, ev)
        }
        ev.text = nil
        ev.action = GHOSTTY_ACTION_RELEASE
        _ = ghostty_surface_key(surface, ev)
    }
}
