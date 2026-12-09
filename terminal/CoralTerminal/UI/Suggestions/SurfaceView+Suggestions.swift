import AppKit
import Carbon.HIToolbox
import GhosttyKit
import TerminalKit

/// T1.9: the grey text of a command suggestion over a Terminal tab's cursor (Figma AC2), the accept key, and the
/// chip's menu (AC2b). `TerminalSuggestions` decides what shows; this draws it and takes the keys.
extension SurfaceView {
    /// Shows `suggestion` after the cursor, or hides what shows (nil).
    func showSuggestion(_ suggestion: ShownSuggestion?) {
        // An open Tab list has the line.
        guard choiceList.shown == nil, let suggestion, let place = suggestionPlace(column: suggestion.column, row: suggestion.row) else {
            hideSuggestion()
            return
        }
        let settings = TerminalSettings.shared
        let announce = suggestionOverlay.shown.map { $0.typed + $0.rest } != suggestion.typed + suggestion.rest
        suggestionOverlay.show(suggestion, at: place, chipLabel: SuggestionKeys.label(settings.suggestAcceptKey),
                               viewHeight: bounds.height,
                               reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        updateSuggestionTooltip()
        // VoiceOver hears a suggestion once, not again on every letter typed into it.
        if announce, suggestionOverlay.shown?.rest != nil {
            let words = "Suggestion: \(suggestion.typed + suggestion.rest). \(SuggestionKeys.label(settings.suggestAcceptKey)) accepts."
            NSAccessibility.post(element: self, notification: .announcementRequested,
                                 userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.low.rawValue])
        }
    }

    func hideSuggestion() {
        suggestionOverlay.hide()
        updateSuggestionTooltip()
    }

    /// The cell at `column`, `row` of the grid and the font to draw in; nil when the engine can't say its cell size.
    private func suggestionPlace(column: UInt16, row: UInt16) -> SuggestionOverlay.Place? {
        guard let (cell, scale) = gridCell(column: column, row: row) else { return nil }
        return SuggestionOverlay.Place(cell: cell, maxX: bounds.maxX - cut.width, scale: scale,
                                       font: terminalFont, appearance: effectiveAppearance)
    }

    /// The cell at `column`, `row` of the grid in this view's coordinates (origin bottom-left), with the screen's
    /// scale; nil when the engine can't say its cell size. The grid starts at `gridInset` (the engine's padding, which
    /// Coral sets); the host's cursor says the cell, since this surface's own cursor may not have reached it yet.
    private func gridCell(column: UInt16, row: UInt16) -> (CGRect, CGFloat)? {
        guard let surface else { return nil }
        let size = ghostty_surface_size(surface)
        let scale = window?.backingScaleFactor ?? layer?.contentsScale ?? 2
        guard size.cell_width_px > 0, size.cell_height_px > 0, scale > 0, column < size.columns, row < size.rows
        else { return nil }
        let cellWidth = CGFloat(size.cell_width_px) / scale, cellHeight = CGFloat(size.cell_height_px) / scale
        let top = Self.gridInset.height + CGFloat(row) * cellHeight
        return (CGRect(x: Self.gridInset.width + CGFloat(column) * cellWidth, y: bounds.height - top - cellHeight,
                       width: cellWidth, height: cellHeight), scale)
    }

    /// The terminal's own font, which the grey text and the list's words are drawn in.
    private var terminalFont: NSFont {
        let settings = TerminalSettings.shared
        let points = CGFloat(settings.terminalFontSize)
        return settings.terminalFont.flatMap { NSFont(name: $0, size: points) }
            ?? NSFont.monospacedSystemFont(ofSize: points, weight: .regular)
    }

    /// Called first in `keyDown`. True when the key accepted the grey text, which then goes in as typed. Any other key
    /// goes on to the shell: one that types the next letter of the suggestion keeps it showing, one step on, so it
    /// doesn't blink; anything else hides it until the host reads the line again.
    func suggestionKeyDown(_ event: NSEvent) -> Bool {
        guard let shown = suggestionOverlay.shown else { return false }
        if SuggestionKeys.accepts(event, chosen: TerminalSettings.shared.suggestAcceptKey) {
            hideSuggestion()
            typeSuggestion(shown.rest)
            return true
        }
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        if mods.isEmpty, let typed = event.characters, typed.count == 1, shown.rest.hasPrefix(typed),
           shown.rest.count > typed.count {
            let next = ShownSuggestion(prompt: shown.prompt, typed: shown.typed + typed,
                                       rest: String(shown.rest.dropFirst(typed.count)),
                                       column: shown.column &+ 1, row: shown.row)
            // Drawn after the key goes in, where the cursor will be.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.suggestionOverlay.shown?.typed == shown.typed else { return }
                self.showSuggestion(next)
            }
            return false
        }
        hideSuggestion()
        return false
    }

    /// Types `text` into the shell, as keys with no key behind them (the way `typeLine` does), never as a paste.
    private func typeSuggestion(_ text: String) {
        guard let surface, SuggestionKeys.isTypeable(text) else { return }
        var ev = ghostty_input_key_s()
        ev.action = GHOSTTY_ACTION_PRESS
        ev.mods = GHOSTTY_MODS_NONE
        ev.consumed_mods = GHOSTTY_MODS_NONE
        text.withCString { ptr in
            ev.text = ptr
            _ = ghostty_surface_key(surface, ev)
        }
    }

    #if DEBUG
    /// `-SampleShellType`: types `text` into this shell as the keyboard would, for renders. A Tab at its end is a Tab
    /// key press, so the Tab list shows (AC3).
    func typeSample(_ text: String) {
        // A render is taken of a window under every other one: the engine draws this surface anyway.
        drawAlways()
        let tab = text.hasSuffix("\t")
        typeSuggestion(tab ? String(text.dropLast()) : text)
        guard tab, let surface else { return }
        var ev = ghostty_input_key_s()
        ev.keycode = UInt32(kVK_Tab)
        ev.action = GHOSTTY_ACTION_PRESS
        ev.text = nil
        _ = ghostty_surface_key(surface, ev)
        ev.action = GHOSTTY_ACTION_RELEASE
        _ = ghostty_surface_key(surface, ev)
    }
    #endif

    // MARK: The Tab list (AC3)

    /// Shows zsh's choices under the cursor, the first one selected; false when this surface can't (not in a window,
    /// no cell size yet).
    @discardableResult
    func showChoices(_ choices: ShownChoices) -> Bool {
        guard let window, let (cell, _) = gridCell(column: 0, row: choices.row) else { return false }
        hideSuggestion()
        let onScreen = window.convertToScreen(convert(cell, to: nil))
        let session = choices.session, list = choices.list
        choiceList.show(choices, lineStart: onScreen, in: window, font: terminalFont,
                        reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) { [weak self] index in
            self?.pickChoice(index, session: session, list: list)
        }
        let first = choices.items.first.map(ChoiceText.spoken) ?? ""
        announce("\(choices.items.count) choices. \(first), 1 of \(choices.items.count). Arrow keys move, Return fills it in.")
        return true
    }

    func hideChoices() {
        choiceList.hide()
    }

    /// Called first in `keyDown` while a list shows: ↑ ↓ (and Tab, ⇧Tab) move, ↵ fills in, esc closes. Any other key
    /// closes it and goes on to the shell.
    func choicesKeyDown(_ event: NSEvent) -> Bool {
        guard let shown = choiceList.shown else { return false }
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch (event.keyCode, mods) {
        case (125, []), (48, []):
            choiceList.move(by: 1)
        case (126, []), (48, .shift):
            choiceList.move(by: -1)
        case (36, []), (76, []):
            pickChoice(choiceList.state.selection, session: shown.session, list: shown.list)
            return true
        case (53, []):
            choiceList.hide()
            announce("Closed")
            return true
        default:
            choiceList.hide()
            return false
        }
        let state = choiceList.state
        if state.items.indices.contains(state.selection) {
            announce("\(ChoiceText.spoken(state.items[state.selection])), \(state.selection + 1) of \(state.items.count)")
        }
        return true
    }

    /// Asks the host to put choice `index` (from 0) in: it types the pick zsh's script reads, and zsh adds the choice.
    private func pickChoice(_ index: Int, session: UUID, list: UInt32) {
        choiceList.hide()
        AgentLink.shared?.pick(ShellPickRequest(session: session, list: list, index: index + 1))
    }

    private func announce(_ words: String) {
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: The chip (AC2b)

    /// Called first in `mouseDown`. True when the click was on the chip: its menu opens there.
    func suggestionMouseDown(_ event: NSEvent) -> Bool {
        guard let rect = suggestionOverlay.chipRect else { return false }
        let point = convert(event.locationInWindow, from: nil)
        let flipped = CGPoint(x: point.x, y: bounds.height - point.y)
        guard rect.contains(flipped) else { return false }
        showAcceptMenu(at: rect)
        return true
    }

    private func showAcceptMenu(at rect: CGRect) {
        let settings = TerminalSettings.shared
        let menu = NSMenu()
        menu.autoenablesItems = false
        for combo in SuggestionKeys.menuChoices {
            let item = NSMenuItem(title: SuggestionKeys.label(combo), action: #selector(pickAcceptKey(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = combo.shown
            item.state = settings.suggestAcceptKey == combo ? .on : .off
            menu.addItem(item)
        }
        if !SuggestionKeys.menuChoices.contains(settings.suggestAcceptKey) {
            let item = NSMenuItem(title: SuggestionKeys.label(settings.suggestAcceptKey), action: nil, keyEquivalent: "")
            item.state = .on
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let custom = NSMenuItem(title: "Custom…", action: #selector(customAcceptKey(_:)), keyEquivalent: "")
        custom.target = self
        menu.addItem(custom)
        suggestionOverlay.setPressed(true, appearance: effectiveAppearance)
        // Under the chip, its left edge lined up (view coordinates: origin bottom-left).
        menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: bounds.height - rect.maxY - 4), in: self)
        suggestionOverlay.setPressed(false, appearance: effectiveAppearance)
    }

    @objc private func pickAcceptKey(_ sender: NSMenuItem) {
        guard let shown = sender.representedObject as? String,
              let combo = SuggestionKeys.menuChoices.first(where: { $0.shown == shown }) else { return }
        TerminalSettings.shared.suggestAcceptKey = combo
        // The chip follows the pick.
        if let current = suggestionOverlay.shown { showSuggestion(current) }
    }

    @objc private func customAcceptKey(_ sender: Any?) {
        SettingsWindowController.shared.show(page: .keyboardShortcuts)
        SettingsWindowController.shared.state.askForAcceptKey()
    }

    /// "Change keybinding" over the chip while it shows (AC2b).
    private func updateSuggestionTooltip() {
        if let tag = suggestionTooltip {
            removeToolTip(tag)
            suggestionTooltip = nil
        }
        guard let rect = suggestionOverlay.chipRect else { return }
        suggestionTooltip = addToolTip(NSRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height),
                                       owner: "Change keybinding" as NSString, userData: nil)
    }
}
