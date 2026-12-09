import AppKit
import SwiftUI

// Keys for the live card on a tab. The window sees every key first (its key monitor), turns it into an
// `AskKey` and asks `AskKeyRoute` whether the card may have it, so the card answers whatever view has focus.

/// Whether a key goes to the tab's ask card or on to whatever has the keyboard. Pure, so the rules are tested.
enum AskKeyRoute: Equatable, Sendable {
    /// The card sees it first; a key the card ignores still goes on.
    case card
    /// Not the card's: the composer, the agent's screen or the window get it as usual.
    case pass

    /// What holds the keyboard.
    enum Focus: Equatable, Sendable {
        /// The Chat face's message box.
        case composer
        /// Another text field: the search box, a tab being renamed.
        case otherText
        /// Nothing text-like: the agent's screen, the transcript, the window.
        case other
    }

    /// Keys a card answers with from anywhere: ⌘↵ Allow, ⌥⌘↵ Always, ⌘⌫ Deny, ⌘O the full plan.
    static func isAnswerKey(_ key: AskKey) -> Bool {
        key == .commandReturn || key == .optionCommandReturn || key == .commandDelete || key == .commandO
    }

    /// - Chat face, message box empty: the card first. Its typing (your own words, a note) starts here, so
    ///   only when the box has the keyboard or nothing text-like does.
    /// - Chat face, the box has text: only the answer keys (not ⌘⌫, which edits the line), ⌥D (the full diff)
    ///   and Esc; everything else types into the box.
    /// - Terminal face: only the answer keys; everything else goes to the agent's screen (⌥D is Meta-D there).
    /// - Another text field has the keyboard: nothing. The keys are being typed there.
    static func route(key: AskKey, face: TabFace, composerEmpty: Bool, focus: Focus) -> AskKeyRoute {
        if focus == .otherText { return .pass }
        switch face {
        case .terminal:
            return isAnswerKey(key) ? .card : .pass
        case .chat:
            if composerEmpty { return .card }
            // ⌘⌫ deletes back to the line's start in a message being typed; it never answers from there.
            if key == .commandDelete { return .pass }
            return isAnswerKey(key) || key == .escape || key == .optionD ? .card : .pass
        }
    }

    /// Whether the card has ↑ ↓ ↵ now, so it draws its keys ring (one visible focus in the window): the Chat
    /// face with an empty message box, no other text field typing, and no sidebar list holding the keys (the
    /// window hands those to the list before the card).
    static func cardHasArrowKeys(face: TabFace, composerEmpty: Bool, focus: Focus, listHasKeys: Bool) -> Bool {
        face == .chat && composerEmpty && focus != .otherText && !listHasKeys
    }

    /// Esc the card didn't use (no field to leave, no keep planning to back out of) gives the keys back to the
    /// sidebar's tab list: only in the Chat face (in Terminal it is the agent's own Esc), with the sidebar
    /// showing, the message box empty (a message being typed keeps its Esc) and no other text field typing.
    /// Esc never answers a card.
    static func escapeGoesToList(face: TabFace, sidebarShown: Bool, composerEmpty: Bool, focus: Focus) -> Bool {
        face == .chat && sidebarShown && composerEmpty && focus != .otherText
    }
}

extension AskKey {
    /// The card's view of an AppKit key event; nil for keys the cards never use (function keys, a dead key
    /// still composing).
    @MainActor
    init?(event: NSEvent) {
        let flags = event.modifierFlags
        let command = flags.contains(.command)
        let option = flags.contains(.option)
        let shift = flags.contains(.shift)
        let control = flags.contains(.control)
        let base: Base
        switch event.keyCode {
        case 36, 76: base = .returnKey
        case 53: base = .escape
        case 48: base = .tab
        case 126: base = .up
        case 125: base = .down
        case 123: base = .left
        case 124: base = .right
        case 49: base = .space
        case 51: base = .delete
        default:
            // With ⌘ or ⌃ the key's own letter ("o" for ⌘O, on a Hebrew layout too); otherwise what the key types,
            // Shift and Option included ("D", "é"). ⌥D is the one Option letter the cards use: the letter, not the
            // "∂" it types.
            let letter = event.shortcutKey
            let chars = command || control || (option && letter == "d") ? letter : event.characters
            guard let chars, chars.count == 1, let c = chars.first, Self.isPrintable(c) else { return nil }
            base = .character(c)
        }
        self.init(base: base, command: command, option: option, shift: shift, control: control)
    }
}

extension AskCardState {
    /// Feeds an AppKit key event, animating whatever it changes. ⌘V pastes into the card's text when it has
    /// somewhere to go. True when the card used the key.
    func handle(event: NSEvent, reduceMotion: Bool) -> Bool {
        let motion = AskStyle.motion(reduceMotion)
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           event.shortcutKey == "v", canType,
           let text = NSPasteboard.general.string(forType: .string), !text.isEmpty {
            withAnimation(motion) { insert(text) }
            return true
        }
        guard let key = AskKey(event: event) else { return false }
        var result = AskKeyResult.ignored
        withAnimation(motion) { result = handle(key) }
        return result.consumed
    }
}
