import AppKit

/// The changes view's keys, the same in the tab's pane and in its own window: J K files, N P changes,
/// C comment, U undo, V viewed, ⌘Z redo, ⌘↵ send the comments, esc. Each window's key monitor calls
/// `handle` only while nothing text-like (the composer, a comment box, the agent's screen) has the keyboard.
@MainActor
enum ChangesKeys {
    enum Command: Equatable, Sendable {
        case nextFile, previousFile, nextChange, previousChange, comment, undo, viewed, redo, send, escape
    }

    /// Which command a key is; nil when it isn't one. Pure, so the map is tested.
    static func command(keyCode: UInt16, key: String, mods: NSEvent.ModifierFlags) -> Command? {
        let mods = mods.intersection([.command, .control, .option, .shift])
        if keyCode == 53, mods.isEmpty { return .escape }
        if mods == .command {
            if keyCode == 36 || keyCode == 76 { return .send }
            if key == "z" { return .redo }
            return nil
        }
        guard mods.isEmpty else { return nil }
        switch key {
        case "j": return .nextFile
        case "k": return .previousFile
        case "n": return .nextChange
        case "p": return .previousChange
        case "c": return .comment
        case "u": return .undo
        case "v": return .viewed
        default: return nil
        }
    }

    /// Runs the key's command. `escape` is the window's own Esc once no comment box is open (back to the
    /// pane, to the chat); `send` sends the comments. True when the key was used.
    static func handle(_ event: NSEvent, state: ChangesState, escape: () -> Bool, send: () -> Void) -> Bool {
        // By the key's name on the layout, so J and K are the keys marked J and K on a Hebrew layout too.
        guard let command = command(keyCode: event.keyCode, key: event.shortcutKey, mods: event.modifierFlags) else {
            return false
        }
        return perform(command, state: state, escape: escape, send: send)
    }

    static func perform(_ command: Command, state: ChangesState, escape: () -> Bool, send: () -> Void) -> Bool {
        switch command {
        case .nextFile: state.moveFile(1)
        case .previousFile: state.moveFile(-1)
        case .nextChange: state.moveChange(1)
        case .previousChange: state.moveChange(-1)
        case .comment: state.startComment()
        case .undo: state.undoFocused()
        case .viewed: state.toggleViewed()
        case .redo: return state.redo()
        case .send: send()
        case .escape:
            if state.draft != nil {
                state.cancelComment()
                return true
            }
            return escape()
        }
        return true
    }
}
