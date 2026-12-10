import AppKit
import CoralParts
import Foundation

/// Install from the gallery (P8.4, docs/36 §17.4, Figma D16.8): the site's Install opens Coral with
/// `coral-terminal://install?…`; the card opens checking, fills in from the files once Coral has fetched and checked
/// the commit, and installs only on the person's Install. One toast after, with Undo.
extension WorkspaceUI {
    /// The window the link opens in: the one in front, else the first; nil with none (a window is opened first).
    static func openGallery(_ link: GalleryLink) {
        #if MAKE_IT_YOURS
        let controller = WorkspaceWindowController.current ?? WorkspaceWindowController.all.first
        guard let controller else {
            WorkspaceWindowController.open()
            DispatchQueue.main.async { WorkspaceWindowController.current.map { _ = $0.ui.openGalleryInstall(link) } }
            return
        }
        controller.window.makeKeyAndOrderFront(nil)
        if !controller.ui.openGalleryInstall(link) {
            controller.ui.showToast(Toast(text: "Close what is open in Coral, then press Install on the page again."))
        }
        #else
        WorkspaceWindowController.current?.ui.showToast(Toast(text: "Installing from the gallery comes in a later version of Coral."))
        #endif
    }

    /// Any sheet or card of the trust layer is up, or the first run: the install card waits (it would draw under one
    /// while taking the keys).
    func trustSheetUp() -> Bool {
        guard let controller = WorkspaceWindowController.all.first(where: { $0.ui === self }) else { return true }
        return controller.trustSheetIsUp || galleryAsk != nil || herdrAsk != nil || onboarding != nil
            || ModActionAsks.shared.asking(in: AnyHashable(ObjectIdentifier(self))) != nil
    }

    /// Opens the install card for one gallery link. False when it didn't open (another card is up, or no runner).
    @discardableResult
    func openGalleryInstall(_ link: GalleryLink) -> Bool {
        #if MAKE_IT_YOURS
        guard partsAvailable(), !trustSheetUp() else { return false }
        endPick()
        closeAsk(refocus: false)
        closeOverlays(refocus: false)
        let ask = GalleryAsk(link: link)
        var prepared: GalleryInstall.Prepared?
        ask.cancel = { [weak self, weak ask] in
            guard let self, let ask, self.galleryAsk === ask else { return }
            if case .installing = ask.phase { return }
            prepared?.discard()
            prepared = nil
            self.galleryAsk = nil
            self.focusTerminal()
        }
        ask.install = { [weak self, weak ask] in
            guard let self, let ask, ask.canInstall, let ready = prepared else { return }
            self.installFromGallery(ready, ask: ask) { prepared = nil }
        }
        galleryAsk = ask
        let folder = yoursLayout.folder
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        Task { [weak self, weak ask] in
            let result: Result<GalleryInstall.Prepared, GalleryInstall.Problem>
            do {
                result = .success(try await GalleryInstall.prepare(link, fetch: GalleryGitHub(), folder: folder, records: .app, dark: dark,
                                                                    pin: { manifest in
                    if case .success(let found) = await PartBroker.shared.pinPrograms(for: manifest) { return found }
                    return nil
                }))
            } catch let problem as GalleryInstall.Problem {
                result = .failure(problem)
            } catch {
                result = .failure(GalleryInstall.Problem("Coral couldn't check it"))
            }
            guard let self, let ask, self.galleryAsk === ask else {
                if case .success(let ready) = result { ready.discard() }
                return
            }
            switch result {
            case .success(let ready):
                prepared = ready
                ask.phase = .ready(GalleryAsk.summary(of: ready, places: Self.places(ready)))
            case .failure(let problem):
                ask.phase = .refused(words: problem.words, lines: problem.lines)
            }
        }
        return true
        #else
        return false
        #endif
    }

    #if MAKE_IT_YOURS
    /// A newer version of an install (`GalleryUpdates`): fetched and checked as an install is, then, with the same
    /// powers, installed quietly with Restore in its toast; with new powers, Coral's card with only those in amber
    /// (Figma S3). Nothing happens while another card is up: the next round asks again.
    func offerGalleryUpdate(_ link: GalleryLink, from install: GalleryRecords.Install, fetch: any GalleryFetching,
                            records: GalleryRecords) async {
        guard partsAvailable(), !trustSheetUp() else { return }
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let prepared: GalleryInstall.Prepared
        do {
            prepared = try await GalleryInstall.prepare(link, fetch: fetch, folder: yoursLayout.folder, records: records, dark: dark,
                                                        pin: { manifest in
                if case .success(let found) = await PartBroker.shared.pinPrograms(for: manifest) { return found }
                return nil
            })
        } catch {
            // The newer version doesn't pass (or GitHub didn't answer): the one installed stays, and nothing is said.
            return
        }
        // Only the same things, under the same names: anything else is a new install the person asks for themselves.
        guard prepared.replacing?.repoID == install.repoID, prepared.things.allSatisfy({ thing in
            install.things.contains { $0.kind == thing.kind && $0.name == thing.name && $0.installedAs == thing.installedAs } }),
            !trustSheetUp() else {
            prepared.discard()
            return
        }
        let from = install.tag ?? "commit " + String(install.commit.prefix(7))
        let to = prepared.tag ?? "commit " + link.shortCommit
        let fresh = GalleryInstall.newPowers(prepared, store: PartBroker.shared.store)
        if fresh?.isEmpty == true {
            let ask = GalleryAsk(link: link)
            let summary = GalleryAsk.summary(of: prepared, places: [:])
            ask.phase = .ready(summary)
            installFromGallery(prepared, ask: ask, quietly: (from, to)) {}
            return
        }
        let ask = GalleryAsk(link: link)
        var summary = GalleryAsk.summary(of: prepared, places: [:])
        summary.rows = GalleryInstall.rows(prepared, fresh: fresh ?? Set(summary.rows.map(\.id)))
        summary.update = (from, to)
        ask.phase = .ready(summary)
        var held: GalleryInstall.Prepared? = prepared
        ask.cancel = { [weak self, weak ask] in
            guard let self, let ask, self.galleryAsk === ask else { return }
            if case .installing = ask.phase { return }
            held?.discard()
            held = nil
            GalleryRecords.app.decline(link.repoID, commit: link.commit, tag: prepared.tag)
            self.galleryAsk = nil
            self.focusTerminal()
        }
        ask.install = { [weak self, weak ask] in
            guard let self, let ask, ask.canInstall, let ready = held else { return }
            self.installFromGallery(ready, ask: ask) { held = nil }
        }
        galleryAsk = ask
        announce("\(summary.title) \(to) asks for more")
    }

    /// Where each mod goes in the window: the first place its manifest names that a view of the person's can take,
    /// else the right pane, in "Move to"'s words ("the sidebar").
    static func places(_ prepared: GalleryInstall.Prepared) -> [String: String] {
        var places: [String: String] = [:]
        for (name, manifest) in prepared.manifests { places[name] = "the \(slot(for: manifest).title.lowercased())" }
        return places
    }

    static func slot(for manifest: PartManifest) -> LayoutSlot {
        manifest.slots.compactMap(LayoutSlot.init(rawValue:)).first { LayoutSlot.forViews.contains($0) } ?? .pane
    }

    /// The card's yes: the files in, the powers' yes kept, each mod placed where it goes, the card away, one toast.
    /// `quietly`: a same-powers update (Figma D16.8f), with no card up: its toast names both versions and Restores.
    private func installFromGallery(_ prepared: GalleryInstall.Prepared, ask: GalleryAsk, quietly: (from: String, to: String)? = nil,
                                    done: @escaping () -> Void) {
        guard let summary = ask.summary else { return }
        ask.phase = .installing(summary)
        let folder = yoursLayout.folder
        let installed: GalleryInstall.Installed
        do {
            installed = try GalleryInstall.install(prepared, folder: folder, records: .app, store: PartBroker.shared.store)
        } catch {
            // A quiet update has no card to say it or to discard its copy on Close.
            if quietly != nil { prepared.discard() } else { ask.phase = .refused(words: error.words, lines: []) }
            return
        }
        prepared.discard()
        done()
        GalleryCount.installed(prepared.repo.id, commit: prepared.link.commit, update: prepared.replacing != nil)
        if quietly == nil { galleryAsk = nil }
        let before = layoutAsFiled
        // Only mods new to this install are placed: one the same repo put here before stays where the person has it.
        let mods = installed.install.things.filter { thing in
            thing.kind == .mod && prepared.replacing?.things.contains { $0.kind == .mod && $0.installedAs == thing.installedAs } != true
        }
        Task { [weak self] in
            PartsManager.shared.scan()
            await PartsManager.shared.settle()
            guard let self else { return }
            // Each move builds on the one before (the file isn't followed until the end); Undo puts back the layout
            // as it was before the first, in the copy the first made if Coral's own showed.
            var written: YoursLayout.Written?
            var place = ""
            var current = self.layoutAsFiled
            for mod in mods {
                guard let manifest = PartsManager.shared.manifest(of: mod.installedAs) else { continue }
                let slot = Self.slot(for: manifest)
                if let made = try? self.yoursLayout.move(mod.installedAs, to: slot, in: current) {
                    if written == nil { written = made }
                    current = self.yoursLayout.shown
                    place = " in the \(slot.title.lowercased())"
                }
            }
            if written != nil { self.setLayout(self.yoursLayout.shown, keepingSteps: true, fade: false) }
            let name = summary.title
            let words = quietly.map { "\(name) updated to \($0.to) · same powers as \($0.from)" }
                ?? (prepared.replacing == nil ? "\(name) installed\(mods.count == 1 ? place : "")" : "\(name) updated")
            self.announce(words)
            self.showToast(Toast(text: words, action: quietly.map { "Restore \($0.from)" } ?? "Undo", key: quietly == nil ? "⌘Z" : nil,
                                 seconds: 10)) { [weak self] in
                guard let self else { return }
                if let written { _ = self.putLayoutBack(before, undoing: written) }
                let all = GalleryInstall.undo(installed, before: prepared.replacing, folder: folder, records: .app,
                                              store: PartBroker.shared.store)
                // Restore is the person keeping the older version: this one isn't offered again (`GalleryRecords`).
                if quietly != nil { GalleryRecords.app.decline(prepared.repo.id, commit: prepared.link.commit, tag: prepared.tag) }
                PartsManager.shared.scan()
                let back = quietly.map { "Put back \(name) \($0.from)" } ?? "Took \(name) out"
                self.showToast(Toast(text: all ? back : "\(back), but kept what you changed in it", plain: true))
            }
        }
    }
    #endif
}

/// The gallery's install count (decided 2026-11-23): one request after Install, with only the repo's id and the
/// commit, to usecoral.app. No id of the person, no cookie; the server keeps no address. An update isn't counted.
enum GalleryCount {
    static let endpoint = URL(string: "https://usecoral.app/api/gallery/installs")!

    static func installed(_ repoID: Int64, commit: String, update: Bool) {
        guard !update, GalleryLink.isCommit(commit) else { return }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpShouldHandleCookies = false
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["repo_id": repoID, "commit": commit])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        URLSession(configuration: configuration).dataTask(with: request) { _, _, _ in }.resume()
    }
}
