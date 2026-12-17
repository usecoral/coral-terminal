import AppKit
import CoralCrash

/// The "Rate Coral Terminal" card (Figma RV1 to RV5) in this window: opened after an update by `RatingFlow`, or at the
/// stars by Help › Rate Coral Terminal… and ⌘K. Only Send sends, to Coral's relay as Send Feedback does.
extension WorkspaceWindowController {
    /// Opens the card at `stage` (`.updated` or `.stars`). `previousSince` is the update's, for the stars after RV1.
    @discardableResult
    func openRating(at stage: RatingAsk.Stage, previousSince: Date? = nil, crashedThisLaunch: Bool = false) -> Bool {
        guard canOpenTerminal else { return false }
        // A card that had the keys gives them back before the new one comes.
        if let old = ui.ratingAsk {
            old.stop()
            if old.hasKeys { ui.focusTerminal() }
        }
        let version = AppVersion.running?.version ?? "?"
        var highlights = WhatsNewHighlights.lines(for: version)
        #if DEBUG
        // A dev build's version has no /log entry: the sample shows Figma RV1's lines.
        if RatingFlow.sample != nil, highlights.isEmpty { highlights = ["Undo a split", "What Coral learned", "Faster Missions"] }
        #endif
        let ask = RatingAsk(stage: stage, version: version, highlights: highlights, versions: FeedbackAsk.versionsLine())
        wireRating(ask, previousSince: previousSince, crashedThisLaunch: crashedThisLaunch)
        ui.ratingAsk = ask
        if stage == .stars { RatingStore.shared.update { $0.asked(now: Date()) } }
        ui.announce(stage == .updated ? "Coral Terminal updated to \(version)" : "Rate Coral Terminal")
        return true
    }

    func wireRating(_ ask: RatingAsk, previousSince: Date?, crashedThisLaunch: Bool) {
        ask.announce = { [weak self] in self?.ui.announce($0) }
        ask.giveBackKeys = { [weak self] in self?.ui.focusTerminal() }
        ask.closed = { [weak self, weak ask] by in
            guard let self, let ask else { return }
            switch by {
            case .notNow, .closed: break
            case .never: RatingStore.shared.update { $0.stopAsking() }
            }
            self.closeRating(ask)
        }
        ask.openLog = {
            if let url = URL(string: CoralAction.whatsNewPage) { NSWorkspace.shared.open(url) }
        }
        ask.shareOnX = {
            var parts = URLComponents(string: "https://x.com/intent/post")
            parts?.queryItems = [URLQueryItem(name: "text", value: RatingAsk.tweetText)]
            if let url = parts?.url { NSWorkspace.shared.open(url) }
        }
        ask.rain = { [weak self] in
            self?.ui.ratingRain = (start: Date(), seed: UInt64.random(in: 0...UInt64.max))
        }
        ask.asksAfterWhatsNew = {
            #if DEBUG
            // A sample's RV1 always turns into the stars, to see the morph.
            if RatingFlow.sample != nil { return true }
            #endif
            let crashed = await MainActor.run { crashedThisLaunch || CrashAsk.shared.askedThisLaunch }
            let pending = crashed ? true : await CrashAsk.shared.hasCrashWaiting()
            let due = RatingStore.shared.schedule.asksAfterUpdate(now: Date(), previousSince: previousSince, crashed: pending)
            if due { RatingStore.shared.update { $0.asked(now: Date()) } }
            return due
        }
        ask.send = { [weak self, weak ask] in
            guard let self, let ask else { return }
            self.sendRating(ask)
        }
    }

    private func closeRating(_ ask: RatingAsk) {
        guard ui.ratingAsk === ask else { return }
        ask.stop()
        let hadKeys = ask.hasKeys
        ui.ratingAsk = nil
        // Only when the card had the keys: otherwise the terminal never lost them.
        if hadKeys { ui.focusTerminal() }
    }

    private func sendRating(_ ask: RatingAsk) {
        guard ask.canSend else { return }
        #if DEBUG
        // Sample runs never send: the card goes on as if it had.
        if RatingFlow.sample != nil {
            ask.sendingStarted()
            Task { @MainActor [weak ask] in
                try? await Task.sleep(for: .milliseconds(600))
                ask?.sent()
            }
            return
        }
        #endif
        guard let sender = CrashAsk.shared.makeFeedbackSender() else {
            ask.failed("Sending isn't set up in this build.")
            return
        }
        ask.sendingStarted()
        let note = ask.note
        Task { [weak ask] in
            do {
                try await sender.send(note)
                ask?.sent()
            } catch {
                ask?.failed(RatingAsk.words(for: error))
            }
        }
    }

    // MARK: Keys and clicks

    /// A click in the card gives it the keys; a click anywhere else gives them back to where they were going.
    func ratingClick(at point: CGPoint) {
        guard let ask = ui.ratingAsk else { return }
        if ui.ratingFrame.contains(point) {
            if !ask.hasKeys {
                ask.clickedIn()
                // Whatever had the keys lets go (the terminal, a list), so a key after the click reaches the card. A
                // click on one of the card's fields then makes the field take them.
                window.makeFirstResponder(nil)
            }
        } else if ask.hasKeys {
            releaseRatingKeys(ask)
        }
    }

    /// The card's keys while it has them (`RatingAsk.key`): only while nothing else does, or one of its own fields does.
    /// A key with anything else holding them (⌘K's field, the find bar, a rename, the terminal) is theirs: the card
    /// lets go.
    func ratingTakes(_ event: NSEvent, mods: NSEvent.ModifierFlags) -> Bool {
        guard let ask = ui.ratingAsk, ask.hasKeys else { return false }
        let responder = window.firstResponder
        let inField = responder is NSText && ask.fieldFocused
        guard inField || responder == nil || responder === window else {
            releaseRatingKeys(ask)
            return false
        }
        let used = ask.key(code: event.keyCode, characters: event.charactersIgnoringModifiers ?? "",
                           command: mods.contains(.command), shift: mods.contains(.shift), isRepeat: event.isARepeat,
                           typing: inField)
        // Tab from a field to a star or a button: the field lets go, and the card keeps the keys.
        if inField, ask.field == nil, ui.ratingAsk === ask { window.makeFirstResponder(nil) }
        return used
    }

    private func releaseRatingKeys(_ ask: RatingAsk) {
        ask.hasKeys = false
        ask.ring = nil
    }

    /// A key went to a terminal of this window (RV1 goes 12 s after the typing starts).
    func ratingNoticesTyping() {
        ui.ratingAsk?.terminalTyped()
    }
}
