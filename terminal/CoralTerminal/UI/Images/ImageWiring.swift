import AppKit

// Where pasted images (T5.7) meet the window: ⌘V in a terminal, Claude Code's own files, and which image a number
// on a tab's screen names.

extension SurfaceView {
    /// The window this surface is in and its tab there. nil in a window of another kind, or once its tab is gone.
    var imageHost: (window: WorkspaceWindowController, tab: String)? {
        guard let controller = window?.delegate as? WorkspaceWindowController,
              let tab = controller.store.tab(forSession: session) else { return nil }
        return (controller, tab)
    }

    /// ⌘V with an image alone on the clipboard: saves it for this tab and pastes the saved file's path, escaped,
    /// as a ⌘V of that text would go in (`pasteGuarded`). False when there is no such image: the paste then goes
    /// on as it always did. A PNG (what a screenshot puts there) is kept as it is and pasted at once, in order
    /// with whatever is typed next. Anything else (a TIFF) has to be made into a PNG first, which decodes the
    /// whole picture: that runs off the main actor, and its path goes in when it is done, if this terminal is
    /// still the tab's.
    func pasteImage(from clipboard: some PasteClipboard) -> Bool {
        guard surface != nil, let host = imageHost, let data = ImagePaste.image(on: clipboard) else { return false }
        let store = host.window.ui.images
        if PastedImageStore.isPNG(data) {
            do {
                pasteSaved(try store.save(data, tab: host.tab), in: host.tab)
            } catch {
                ImagePaste.log.error("Couldn't save the pasted image: \(PastedImageStore.brief(error), privacy: .public)")
            }
            return true
        }
        Task { @MainActor [weak self] in
            do {
                let image = try await store.saveConverted(data, tab: host.tab)
                self?.pasteSaved(image, in: host.tab)
            } catch {
                ImagePaste.log.error("Couldn't save the pasted image: \(PastedImageStore.brief(error), privacy: .public)")
            }
        }
        return true
    }

    /// Pastes a saved image's path into this terminal, when it is still `tab`'s. Just before, what the agent
    /// already has is noted (`PastedImageStore.handed`): the numbers of Claude Code's own image files, so a file
    /// that was there is never taken for its copy of this paste, and how many placeholders the bottom of the
    /// screen shows, for the Return that sends it (`SentImages.sentAtReturn`).
    private func pasteSaved(_ image: PastedImage, in tab: String) {
        pasteSaved([image], paths: [image.file.path], in: tab)
    }

    /// `pasteSaved` for several paths in one paste, `images` the saved ones among them.
    private func pasteSaved(_ images: [PastedImage], paths: [String], in tab: String) {
        guard surface != nil, let host = imageHost, host.tab == tab,
              let text = ImagePaste.text(forPaths: paths) else { return }
        if !images.isEmpty {
            let present = host.window.claudeSession(of: tab).map { ClaudeImageFiles().numbers(session: $0) } ?? []
            host.window.ui.images.handed(images, present: present,
                                         placeholders: viewportText().map { SentImages.placeholders(atBottomOf: $0) })
        }
        pasteGuarded(text)
        if !images.isEmpty { host.window.imagePathPasted(in: tab) }
    }

    /// The Screenshot card's Add to message (T5.21 phase 4, Figma LP10): the note goes into the agent's prompt on one
    /// line, then the saved screenshot as a ⌘V of it would ("[Image #1]" in Claude Code), each its own paste, so the
    /// agent takes the picture in after the words, with nothing to wait for. Nothing is sent: Return stays the
    /// person's. False when this terminal isn't the tab's now, and nothing went in.
    func pasteScreenshot(_ image: PastedImage, note: String, in tab: String) -> Bool {
        guard surface != nil, imageHost?.tab == tab, ImagePaste.text(forPaths: [image.file.path]) != nil else { return false }
        let words = note.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        if !words.isEmpty { pasteGuarded(words + " ") }
        pasteSaved([image], paths: [image.file.path], in: tab)
        return true
    }

    /// Files dropped on this terminal: their paths go in, escaped, a space between, as Terminal takes a drop. A
    /// picture among them goes as a pasted one does: saved for this tab and its copy's path given, so its
    /// "[Image #N]" opens like a pasted one's. One that can't be kept goes as its own path. The paths go in once
    /// every picture is saved, if this terminal is still the tab's. False when there is nothing to drop.
    func dropFiles(_ files: [URL]) -> Bool {
        guard surface != nil, !files.isEmpty else { return false }
        guard let host = imageHost else {
            guard let text = ImagePaste.text(forPaths: files.map(\.path)) else { return false }
            pasteGuarded(text)
            return true
        }
        let store = host.window.ui.images
        Task { @MainActor [weak self] in
            var images: [PastedImage] = []
            var paths: [String] = []
            for file in files {
                if let image = await store.saveDropped(file, tab: host.tab) {
                    images.append(image)
                    paths.append(image.file.path)
                } else {
                    paths.append(file.path)
                }
            }
            self?.pasteSaved(images, paths: paths, in: host.tab)
        }
        return true
    }
}

extension SurfaceView {
    /// Return was pressed in this terminal, about to go in. Where nothing else says when a pasted image is sent
    /// (everywhere but a Claude Code whose session Coral knows), this is the moment: the line that holds its path
    /// is run, or the program that took the path sends it (`SentImages.sentAtReturn`). Nothing is read while the
    /// tab has no pasted image waiting. Not for ⇧↵ and the like (a new line in an agent's box), a held key, or a
    /// Return that only confirms an input method's text.
    func returnPressed(_ event: NSEvent) {
        guard !event.isARepeat, !hasMarkedText(),
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
              let host = imageHost else { return }
        let ui = host.window.ui
        guard !ui.imagesWaitingForReturn(in: host.tab, decides: host.window.returnSendsImages(in: host.tab)).isEmpty,
              let screen = viewportText() else { return }
        ui.images.markSent(ui.imagesSentByReturn(in: host.tab, screen: screen, decides: true))
    }
}

extension WorkspaceWindowController {
    /// The session id of the Claude Code running in `tab`; nil for any other tab. As Copy resume command picks
    /// it (`menus.resumeSession`): the id Chat follows, else the newest one the tab's hooks reported, else the one
    /// it was started with.
    func claudeSession(of tabID: String) -> String? {
        guard let tab = model.tabs.first(where: { $0.id == tabID }), tab.kind == .claudeCode,
              let launch = model.launches[tabID], launch.kind == .claudeCode, !launch.isSample else { return nil }
        let followed = ui.chats.liveTab(tabID).flatMap { ui.chats.sessionID(for: tabID, $0) }
        let started = launch.state == .started ? launch.sessionID : nil
        let id = followed ?? typedAgents.sessionID(of: tab, launch: launch) ?? started
        return id.flatMap { ClaudeImageFiles.isSessionID($0) ? $0 : nil }
    }

    /// How long after an image's path went in Claude Code's files are read: it loads the image first ("Pasting…"),
    /// then writes its own copy under the number it shows. Once more for a slow one.
    static let claudeImageWaits: [Duration] = [.milliseconds(700), .milliseconds(1800)]

    /// An image's path went into `tab`. In a Claude Code tab its own copy says which number it gave the image.
    func imagePathPasted(in tab: String) {
        guard claudeSession(of: tab) != nil else { return }
        Task { @MainActor [weak self] in
            for wait in Self.claudeImageWaits {
                try? await Task.sleep(for: wait)
                guard let self, let session = self.claudeSession(of: tab) else { return }
                await self.ui.images.refreshClaude(tab: tab, session: session)
                guard self.ui.images.images(for: tab).contains(where: { $0.number == nil }) else { return }
            }
        }
    }
}

extension WorkspaceUI {
    /// Looks for Claude Code's own copies of the tab's images now, when Claude Code runs there: for the pointer
    /// over a number the tab has no image for, and the inspector coming on screen. At most once a second per tab.
    func refreshImages(for tab: String) {
        guard let session = claudeSession(tab) else { return }
        images.refreshClaudeIfDue(tab: tab, session: session)
    }

    /// The image behind "[Image #number]" on the tab's screen, when Coral can be sure of it: only Claude Code's
    /// numbers name one image (the other agents start over at 1 in every message), counted in the session it runs
    /// now. With the sample images on (`SampleImages`), every tab finds those too.
    func pastedImage(number: Int, in tab: String) -> PastedImage? {
        if let session = claudeSession(tab), let image = images.image(tab: tab, number: number, session: session) {
            return image
        }
        let samples = SampleImages.State.shared.tabs
        guard !samples.isEmpty else { return nil }
        let own = samples.contains(tab) ? images.image(tab: tab, number: number) : nil
        return own ?? samples.sorted().lazy.compactMap { self.images.image(tab: $0, number: number) }.first
    }
}
