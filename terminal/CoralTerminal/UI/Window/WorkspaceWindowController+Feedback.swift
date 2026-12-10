import AppKit

/// Help › Send Feedback… (K3+++, Figma FB1, FB2) and herdr's `app.feedback`: Coral's own sheet, opened empty. Only the
/// person's Send sends, and only what the sheet shows, to Coral's relay as crash reports go.
extension WorkspaceWindowController {
    func openFeedback() -> Bool {
        guard canOpenTerminal else { return false }
        ui.closeOverlays(refocus: false)
        let ask = FeedbackAsk(versions: FeedbackAsk.versionsLine())
        ask.cancel = { [weak self] in self?.closeFeedback(refocus: true) }
        ask.mail = { [weak ask] in
            guard let url = ask?.mailURL else { return }
            NSWorkspace.shared.open(url)
        }
        ask.send = { [weak self, weak ask] in
            guard let self, let ask else { return }
            self.sendFeedback(ask)
        }
        ui.feedbackAsk = ask
        ui.announce("\(FeedbackSheet.title). Type what happened, then press Command Return to send.")
        return true
    }

    private func closeFeedback(refocus: Bool) {
        ui.feedbackAsk = nil
        if refocus { ui.focusTerminal() }
    }

    private func sendFeedback(_ ask: FeedbackAsk) {
        guard ask.canSend else { return }
        guard let sender = CrashAsk.shared.makeFeedbackSender() else {
            ask.problem = "Sending isn't set up in this build."
            return
        }
        ask.sending = true
        ask.problem = nil
        let note = ask.note
        Task { [weak self, weak ask] in
            do {
                try await sender.send(note)
                guard let self else { return }
                // Said even when the sheet was closed while it went, so no one sends it twice thinking it failed.
                if let ask, self.ui.feedbackAsk === ask { self.closeFeedback(refocus: true) }
                self.actions.showToast(Toast(text: "Sent. Thank you.", dot: true, seconds: 3))
            } catch {
                ask?.sending = false
                ask?.problem = FeedbackAsk.words(for: error)
            }
        }
    }
}
