import AppKit
import CoralParts
import Foundation

/// Bring in from herdr (P8.8, decided 2026-11-24): the sheet's ways in, what Next does with
/// a share, the layout card with what it lacks, the recipe card, the closed-in tab's start, and Add to Coral.
extension WorkspaceUI {
    /// The window's controller, for the tab starter and the file panel.
    private var herdrController: WorkspaceWindowController? {
        WorkspaceWindowController.all.first { $0.ui === self }
    }

    /// The sheet (D17.1a), its field filled with `link` when one is given (`mods.bring <link>`). Nothing is fetched
    /// before Next. False when it didn't open (another card is up, or no Parts here).
    @discardableResult
    func openHerdr(link: String? = nil) -> Bool {
        #if MAKE_IT_YOURS
        // Never over another card (they take the keys); every way in comes through a window's controller.
        guard partsAvailable(), herdrAsk == nil, herdrController == nil || !trustSheetUp() else { return false }
        endPick()
        closeAsk(refocus: false)
        closeOverlays(refocus: false)
        closeLayoutList(refocus: false)
        let ask = HerdrAsk(text: link ?? "", inKeyWindow: herdrController?.window.isKeyWindow ?? true)
        wireEntry(ask)
        herdrAsk = ask
        return true
        #else
        showToast(Toast(text: "Bringing things in from herdr comes in a later version of Coral."))
        return false
        #endif
    }

    /// Settings' buttons (Appearance › Layout, Mods): the sheet over the window in front, which comes forward.
    static func openHerdrFromSettings() {
        guard let controller = WorkspaceWindowController.current ?? WorkspaceWindowController.all.first else { return }
        controller.window.makeKeyAndOrderFront(nil)
        controller.actions.perform(.herdrBring(nil))
    }

    /// The closed-in tab's Add to Coral (D17.3b): what the agent made is copied, checked, and shown on Coral's card.
    func addFromRoom(tab: String) {
        #if MAKE_IT_YOURS
        guard let controller = herdrController, let launch = controller.model.launches[tab], let room = launch.room, !room.leftOpen,
              !room.notAdded.isEmpty, partsAvailable(), !trustSheetUp() else { return }
        closeOverlays(refocus: false)
        if room.modIDs.count > 1 { return addSetFromRoom(room, tab: tab, agent: PreviewPolicy.agentWord(launch.agentName), inKeyWindow: controller.window.isKeyWindow) }
        let ask = HerdrAsk(inKeyWindow: controller.window.isKeyWindow)
        let line = "Made in a closed-in tab from \(room.whose)"
        ask.show(.checking(title: "Add \(room.title) to Coral?", line: line))
        var prepared: RoomInstall.Prepared?
        ask.cancel = { [weak self, weak ask] in
            prepared?.discard()
            prepared = nil
            self?.closeHerdr(ask)
        }
        ask.windowClosing = {
            prepared?.discard()
            prepared = nil
        }
        ask.add = { [weak self, weak ask] in
            guard let self, let ask, ask.canPress, let ready = prepared else {
                ask?.rearm()
                return
            }
            prepared = nil
            self.addRoomMod(ready, tab: tab, ask: ask)
        }
        herdrAsk = ask
        let agent = PreviewPolicy.agentWord(launch.agentName)
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        Task { [weak self, weak ask] in
            let result: Result<RoomInstall.Prepared, RoomInstall.Problem>
            do throws(RoomInstall.Problem) {
                result = .success(try await RoomInstall.prepare(room, dark: dark, pin: { manifest in
                    if case .success(let found) = await PartBroker.shared.pinPrograms(for: manifest) { return found }
                    return nil
                }))
            } catch {
                result = .failure(error)
            }
            guard let self, let ask, self.herdrAsk === ask, case .checking = ask.phase else {
                if case .success(let ready) = result { ready.discard() }
                return
            }
            switch result {
            case .success(let ready):
                prepared = ready
                ask.show(.adding(HerdrAsk.Adding(title: "Add \(ready.title) to Coral?", line: line, rows: ready.rows, cannot: ready.cannot)))
            case .failure(let problem):
                ask.copyFindings = { [weak self, weak ask] in
                    let text = ([problem.words] + problem.lines).joined(separator: "\n")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    self?.closeHerdr(ask)
                    self?.showToast(Toast(text: "Copied. Paste it in \(agent)'s tab to fix."))
                }
                ask.show(.unfixed(title: "\(room.title) isn't ready", words: problem.words, lines: problem.lines, agent: agent))
            }
        }
        #endif
    }

    #if MAKE_IT_YOURS
    /// Add to Coral for a room that built a layout's set: every listed mod that has a manifest is copied and checked,
    /// and one card lists each that passed with its powers and names each that didn't. One yes adds them all.
    private func addSetFromRoom(_ room: RoomTab, tab: String, agent: String, inKeyWindow: Bool) {
        let ask = HerdrAsk(inKeyWindow: inKeyWindow)
        let line = "Made in a closed-in tab from \(room.whose)"
        let made = room.notAdded.filter { RoomInstall.hasManifest(room, id: $0) }.count
        ask.show(.checking(title: made > 0 ? Self.addSetTitle(made) : "Add to Coral?", line: line))
        var prepared: RoomInstall.PreparedSet?
        ask.cancel = { [weak self, weak ask] in
            prepared?.discard()
            prepared = nil
            self?.closeHerdr(ask)
        }
        ask.windowClosing = {
            prepared?.discard()
            prepared = nil
        }
        ask.add = { [weak self, weak ask] in
            guard let self, let ask, ask.canPress, let ready = prepared else {
                ask?.rearm()
                return
            }
            prepared = nil
            self.addRoomSet(ready, tab: tab, ask: ask)
        }
        herdrAsk = ask
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        Task { [weak self, weak ask] in
            let result: Result<RoomInstall.PreparedSet, RoomInstall.Problem>
            do throws(RoomInstall.Problem) {
                result = .success(try await RoomInstall.prepareSet(room, dark: dark, pin: { manifest in
                    if case .success(let found) = await PartBroker.shared.pinPrograms(for: manifest) { return found }
                    return nil
                }))
            } catch {
                result = .failure(error)
            }
            guard let self, let ask, self.herdrAsk === ask, case .checking = ask.phase else {
                if case .success(let ready) = result { ready.discard() }
                return
            }
            switch result {
            case .success(let ready):
                prepared = ready
                ask.show(.adding(Self.addingSet(ready, line: line)))
            case .failure(let problem):
                ask.copyFindings = { [weak self, weak ask] in
                    let text = ([problem.words] + problem.lines).joined(separator: "\n")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    self?.closeHerdr(ask)
                    self?.showToast(Toast(text: "Copied. Paste it in \(agent)'s tab to fix."))
                }
                ask.show(.unfixed(title: "The mods aren't ready", words: problem.words, lines: problem.lines, agent: agent))
            }
        }
    }

    /// "Add 3 mods to Coral?": a set's Add card, by how many it adds.
    static func addSetTitle(_ count: Int) -> String {
        count == 1 ? "Add 1 mod to Coral?" : "Add \(count) mods to Coral?"
    }

    /// The Add card for a set as checked: each mod that passed with its powers in Coral's words, each that didn't with why.
    static func addingSet(_ set: RoomInstall.PreparedSet, line: String) -> HerdrAsk.Adding {
        let mods = set.mods.map { HerdrAsk.AddingMod(id: $0.modID, title: $0.title, rows: $0.rows, cannot: $0.cannot) }
        let notReady = set.notReady.map { HerdrAsk.NotReadyMod(id: $0.modID, words: $0.problem.words, lines: $0.problem.lines) }
        let title = set.mods.count == 1 ? "Add \(set.mods[0].title) to Coral?" : addSetTitle(set.mods.count)
        return HerdrAsk.Adding(title: title, line: line, rows: [], cannot: [], mods: mods, notReady: notReady,
                               alreadyAdded: set.alreadyAdded)
    }

    /// Writes onto the room's tab which of its mods are in Coral now (`adding`) or out again: an added one is never
    /// checked or offered again, and the banner's Add to Coral goes once all are.
    func markAdded(_ ids: [String], tab: String, adding: Bool = true) {
        guard let controller = herdrController, var launch = controller.model.launches[tab], var room = launch.room else { return }
        if adding { room.added.formUnion(ids) } else { room.added.subtract(ids) }
        launch.room = room
        controller.actions.setLaunch(launch, for: tab)
    }
    #endif

    /// Esc, Cancel, Not now, OK: the sheet goes and the tab has the keys again.
    func closeHerdr(_ ask: HerdrAsk?) {
        guard let ask, herdrAsk === ask else { return }
        herdrAsk = nil
        focusTerminal()
    }

    #if MAKE_IT_YOURS
    // MARK: Next

    private func wireEntry(_ ask: HerdrAsk) {
        ask.cancel = { [weak self, weak ask] in self?.closeHerdr(ask) }
        ask.next = { [weak self, weak ask] in
            guard let self, let ask else { return }
            self.herdrNext(ask)
        }
        ask.drop = { [weak self, weak ask] url in
            guard let self, let ask, case .entry = ask.phase, !ask.fetching else { return }
            ask.text = url.path
            self.herdrNext(ask)
        }
        ask.chooseFile = { [weak self, weak ask] in
            guard let self, let ask, !ask.fetching else { return }
            self.herdrController?.chooseHerdrSource { url in
                guard self.herdrAsk === ask, case .entry = ask.phase else { return }
                ask.text = url.path
                self.herdrNext(ask)
            }
        }
    }

    /// Next: what the field names, read (fetched the gallery's way, or copied from disk), then where it goes. Coral's
    /// private copy goes with the last card that may read a mod's code from it (`HerdrInstall.Copy`); layouts and recipes are read into memory.
    func herdrNext(_ ask: HerdrAsk) {
        guard herdrAsk === ask, case .entry = ask.phase, !ask.fetching else { return }
        guard let input = HerdrShare.input(ask.text) else {
            ask.problem = HerdrShare.whyNot(ask.text)
            return
        }
        let local: URL? = switch input {
        case .folder(let url), .file(let url): url
        case .github: nil
        }
        ask.problem = nil
        ask.fetching = true
        Task { [weak self, weak ask] in
            let result: Result<(read: HerdrShare.Read, copy: HerdrInstall.Copy?), HerdrShare.Problem>
            do throws(HerdrShare.Problem) {
                let fetched = try await HerdrShare.open(input, using: self?.herdrGitHub ?? GalleryGitHub())
                result = .success((fetched.read, fetched.staged.map(HerdrInstall.Copy.init)))
            } catch {
                result = .failure(error)
            }
            guard let self, let ask, self.herdrAsk === ask else { return }
            ask.fetching = false
            switch result {
            case .failure(let problem): ask.problem = PartFinding.plain(problem.words, limit: 200)
            case .success(let found): self.route(found.read, copy: found.copy, local: local, ask: ask)
            }
        }
    }

    private func route(_ read: HerdrShare.Read, copy: HerdrInstall.Copy?, local: URL?, ask: HerdrAsk) {
        // A Coral repo (a share from Coral's gallery, mods with Coral's own manifest) pasted here goes to Coral's install
        // card, as the gallery's Install in Coral opens it: the same check, card and yes, pinned to the commit read.
        if let (owner, name, commit) = HerdrBringIn.coralRepo(read) {
            ask.fetching = true
            let github = herdrGitHub
            Task { [weak self, weak ask] in
                let found: GalleryGitHub.Repo?
                do throws(GalleryGitHub.Problem) { found = try await github.repo(owner: owner, name: name) } catch { found = nil }
                guard let self, let ask, self.herdrAsk === ask else { return }
                ask.fetching = false
                guard let found else {
                    ask.problem = "GitHub can't be reached"
                    return
                }
                self.closeHerdr(ask)
                _ = self.openGalleryInstall(GalleryLink(owner: found.owner, name: found.name, repoID: found.id, commit: commit))
            }
            return
        }
        switch HerdrBringIn.route(read) {
        case .layout(let layout):
            closeHerdr(ask)
            showHerdrLayout(layout, read: read, copy: copy, local: local)
        case .pick(let rows):
            showPick(rows, read: read, copy: copy, local: local, ask: ask)
        case .mod(let mod):
            showMod(mod, read: read, copy: copy, local: local, ask: ask, back: nil)
        case .nothing(let title, let words):
            ask.cancel = { [weak self, weak ask] in self?.closeHerdr(ask) }
            ask.show(.refused(title: title, words: words))
        }
    }

    private func showPick(_ rows: [HerdrBringIn.Row], read: HerdrShare.Read, copy: HerdrInstall.Copy?, local: URL?, ask: HerdrAsk) {
        let shown = rows.map { HerdrAsk.PickRow(id: $0.id, title: $0.title, detail: $0.detail, verb: $0.verb) }
        ask.cancel = { [weak self, weak ask] in self?.closeHerdr(ask) }
        ask.show(.pick(title: read.origin.name, line: "Pick one to bring in.", rows: shown))
        ask.choose = { [weak self, weak ask] id in
            guard let self, let ask, let row = rows.first(where: { $0.id == id }), row.verb != nil else { return }
            switch row {
            case .layout(let layout):
                self.closeHerdr(ask)
                self.showHerdrLayout(layout, read: read, copy: copy, local: local)
            case .mod(let mod):
                self.showMod(mod, read: read, copy: copy, local: local, ask: ask, back: { [weak self, weak ask] in
                    guard let self, let ask else { return }
                    self.showPick(rows, read: read, copy: copy, local: local, ask: ask)
                })
            case .refused:
                break
            }
        }
    }

    /// The layout card (Z3, D17.2a) for one of the share's layouts.
    private func showHerdrLayout(_ layout: HerdrShare.Layout, read: HerdrShare.Read, copy: HerdrInstall.Copy?, local: URL?) {
        guard let coral = layout.layout else { return }
        let file: URL? = local.map { local in
            if case .folder = read.origin { return local.appendingPathComponent(layout.path) }
            return local
        }
        let source = HerdrLayoutSource(read: read, path: layout.path, local: file, copy: copy)
        askLayout(LayoutAsk(entry: LayoutEntry(coral, added: true), layout: coral, source: .herdr(source),
                            setAside: layout.setAside, added: layout.added))
    }

    // MARK: Run it (P8.9 S5c, D18.1a)

    /// One herdr mod: Coral reads its code and tries it, then its card. What can't run comes as its recipe, the card
    /// saying why, or is refused when it has none.
    private func showMod(_ mod: HerdrShare.Mod, read: HerdrShare.Read, copy: HerdrInstall.Copy?, local: URL?, ask: HerdrAsk, back: (() -> Void)?) {
        let leave: () -> Void = { [weak self, weak ask] in
            if let back { back() } else { self?.closeHerdr(ask) }
        }
        ask.cancel = leave
        let line = [read.origin.owner.map { "By @\($0)" }, Self.herdrFrom(read.origin)].compactMap { $0 }.joined(separator: " · ")
        let reading = UUID()
        ask.readingID = reading
        ask.show(.reading(title: HerdrRunCard.ask(mod.title), line: line))
        let folder = yoursLayout.folder
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        Task { [weak self, weak ask] in
            let result: Result<HerdrInstall.Prepared, HerdrInstall.Problem>
            do throws(HerdrInstall.Problem) {
                guard let copy else { throw HerdrInstall.Problem("its files are gone") }
                result = .success(try await HerdrInstall.prepare(mod, in: copy, folder: folder, dark: dark, client: PartsRunnerClient(),
                                                                 pin: { await PartBroker.shared.pinFound(for: $0) }))
            } catch {
                result = .failure(error)
            }
            // Cancelled, or another card took the sheet, while it was read.
            guard let self, let ask, self.herdrAsk === ask, case .reading = ask.phase, ask.readingID == reading else { return }
            switch result {
            case .success(let prepared): self.showRun(prepared, mod: mod, read: read, local: local, ask: ask, leave: leave)
            case .failure(let problem):
                let why = HerdrBringIn.cantRun(HerdrRunCard.quoted(mod.title), problem.words)
                if mod.recipe != nil {
                    self.showCantRun(mod, problem: problem.words, read: read, local: local, ask: ask, back: back)
                } else {
                    ask.show(.refused(title: "Can't run this one", words: why + " It has no recipe to build from."))
                }
            }
        }
    }

    /// D18.2b (S6b): one mod that can't run, why in Coral's words, and Build it, which opens its recipe card (D17.3a);
    /// Not now there comes back here.
    private func showCantRun(_ mod: HerdrShare.Mod, problem: String, read: HerdrShare.Read, local: URL?, ask: HerdrAsk, back: (() -> Void)?) {
        let code = HerdrBringIn.code(mod, local: local)
        let line = [read.origin.owner.map { "By @\($0)" }, Self.herdrFrom(read.origin)].compactMap { $0 }.joined(separator: " · ")
        ask.cancel = { [weak self, weak ask] in
            if let back { back() } else { self?.closeHerdr(ask) }
        }
        ask.readCode = {
            guard let code else { return }
            if code.isFileURL { NSWorkspace.shared.activateFileViewerSelecting([code]) } else { NSWorkspace.shared.open(code) }
        }
        ask.buildInstead = { [weak self, weak ask] in
            guard let self, let ask else { return }
            self.showRecipe([mod], read: read, ask: ask, back: { [weak self, weak ask] in
                guard let self, let ask else { return }
                self.showCantRun(mod, problem: problem, read: read, local: local, ask: ask, back: back)
            }, built: nil, why: HerdrBringIn.cantRun(HerdrRunCard.quoted(mod.title), problem))
        }
        ask.show(.cantRun(HerdrAsk.CantRun(title: HerdrBringIn.cantRunTitle(HerdrRunCard.quoted(mod.title)), line: line,
                                           why: HerdrBringIn.cantRunWhy(problem),
                                           codeWords: code.map { $0.isFileURL ? "Show its folder" : "Read its code" })))
    }

    private func showRun(_ prepared: HerdrInstall.Prepared, mod: HerdrShare.Mod, read: HerdrShare.Read, local: URL?, ask: HerdrAsk, leave: @escaping () -> Void) {
        let slot = Self.slot(for: prepared.manifest).title.lowercased()
        let code = HerdrBringIn.code(mod, local: local)
        let from = Self.herdrFrom(read.origin)
        let card = HerdrRunCard(title: prepared.title, owner: read.origin.owner, from: from, slot: slot, powers: prepared.powers,
                                places: herdrPlaces(), code: code, codeFiles: prepared.codeFiles, canBuild: mod.recipe != nil)
        ask.cancel = leave
        ask.readCode = {
            guard let code else { return }
            // Shown in Finder, never opened: opening a folder or a file of a stranger's could start something.
            if code.isFileURL { NSWorkspace.shared.activateFileViewerSelecting([code]) } else { NSWorkspace.shared.open(code) }
        }
        ask.buildInstead = { [weak self, weak ask] in
            guard let self, let ask else { return }
            self.showRecipe([mod], read: read, ask: ask, back: { [weak self, weak ask] in
                guard let self, let ask else { return }
                self.showRun(prepared, mod: mod, read: read, local: local, ask: ask, leave: leave)
            }, built: nil)
        }
        ask.run = { [weak self, weak ask] in
            guard let self, let ask, self.herdrAsk === ask, case .run = ask.phase, ask.canPress else {
                ask?.rearm()
                return
            }
            // Pressed once: nothing answers again, whatever the leaving card still takes.
            let projects = ask.chosen
            ask.building = true
            self.runHerdr(prepared, projects: projects, ask: ask)
        }
        ask.show(.run(card))
    }

    /// Where it came from, after its owner: the repo's name, or a folder's in quotes, so a folder's name never reads as
    /// Coral saying who made it.
    private static func herdrFrom(_ origin: HerdrShare.Origin) -> String {
        if case .github(_, let repo, _, _, _) = origin { return PartFinding.plain(repo, limit: 60) }
        return "From the folder \(HerdrRunCard.quoted(origin.name))"
    }

    /// The projects a yes can cover: every one Coral holds a folder of, the open one first, each once; never Home, the
    /// disk or a system folder, where no mod's command runs, nor one a mod's view added (each mod's card asks there). Two
    /// of one name say the folder they are in.
    /// Also the projects of SW2's card asked when a mod is added (`ModConsent.places`).
    func herdrPlaces() -> [HerdrRunCard.Place] {
        guard let controller = herdrController else { return [] }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let open = controller.model.selectedProject?.id
        let projects = controller.actions.workspace.projects
        var seen = Set<String>()
        let places = (projects.filter { $0.id == open } + projects.filter { $0.id != open }).compactMap { project -> HerdrRunCard.Place? in
            guard let real = project.folder.flatMap(RealPath.of), ModFileRules.rootRefusal(real, home: RealPath.of(home) ?? home) == nil,
                  !PartBroker.shared.isAddedByView(real), seen.insert(real).inserted else { return nil }
            return HerdrRunCard.Place(id: real, name: PartFinding.plain(project.name, limit: 60))
        }
        return HerdrRunCard.apart(places)
    }

    /// The card's yes: the checked copy in, its yes kept for `projects`, placed where it goes, one toast with Undo.
    private func runHerdr(_ prepared: HerdrInstall.Prepared, projects: [String], ask: HerdrAsk) {
        let folder = yoursLayout.folder
        let broker = PartBroker.shared
        let added: HerdrInstall.Added
        do {
            added = try HerdrInstall.install(prepared, projects: projects, folder: folder, broker: broker)
        } catch {
            ask.cancel = { [weak self, weak ask] in self?.closeHerdr(ask) }
            ask.building = false
            let kept = error.kept.isEmpty ? "" : ". Its files couldn't be taken back: \(error.kept.joined(separator: ", ")). It has no yes."
            ask.show(.refused(title: error.kept.isEmpty ? "\(prepared.title) wasn't added" : "Not all could be taken back", words: error.words + kept))
            PartsManager.shared.scan()
            return
        }
        closeHerdr(ask)
        let before = layoutAsFiled
        let name = prepared.title
        let slot = Self.slot(for: prepared.manifest)
        Task { [weak self] in
            PartsManager.shared.scan()
            await PartsManager.shared.settle()
            guard let self else { return }
            let written = try? self.yoursLayout.move(added.name, to: slot, in: self.layoutAsFiled)
            if written != nil { self.setLayout(self.yoursLayout.shown, keepingSteps: true, fade: false) }
            let words = "\(name) runs in Coral" + (written != nil ? ", in the \(slot.title.lowercased())" : "")
                + (added.granted.count < projects.count ? " · \(projects.count - added.granted.count) of \(projects.count) projects will ask" : "")
            self.announce(words)
            self.showToast(Toast(text: words, action: "Undo", key: "⌘Z", seconds: 10)) { [weak self] in
                guard let self else { return }
                if let written { _ = self.putLayoutBack(before, undoing: written) }
                // Undo takes the yes back whatever became of its files.
                ModConsent.shared.takeBack(added.name)
                let gone = !HerdrBringIn.hasMod(added.name, in: folder) || RoomInstall.undo(added.name, digest: added.digest, folder: folder, store: broker.store)
                if !gone { broker.markAsksInEach(added.name) }
                PartsManager.shared.scan()
                self.showToast(Toast(text: gone ? "Took \(name) out" : "\(name) changed since, so it stays, with no yes"))
            }
        }
    }

    // MARK: Run a layout's mods (P8.9 S6, D18.2a)

    /// NOT HERE YET's Run: every mod the layout places that the share has the code of is read and tried, one card for all
    /// of them (grouped by what they run, one yes), and back to the layout card after. What couldn't run is kept on the
    /// layout card's source, so its rows offer Build there instead of Run again.
    func runAllFromLayoutAsk() {
        guard let card = layoutAsk, case .herdr(let source) = card.source else { return }
        let mods = source.runnable(card.views)
        // herdr's own it places (P8.10): fetched from herdr-app, pinned, then read as the share's are.
        let own = source.own(card.views)
        guard !mods.isEmpty || !own.isEmpty else { return }
        layoutAsk = nil
        let ask = HerdrAsk(inKeyWindow: herdrController?.window.isKeyWindow ?? true)
        herdrAsk = ask
        ask.cancel = { [weak self, weak ask] in self?.backToLayout(card, source: source, ask: ask) }
        let name = card.entry.title
        // herdr's own aren't the share author's: the line says they come too (S6's security review, P8.10).
        let line = [source.read.origin.owner.map { "By @\($0)" }, Self.herdrFrom(source.read.origin), own.isEmpty ? nil : Self.withHerdrsOwn]
            .compactMap { $0 }.joined(separator: " · ")
        let reading = UUID()
        ask.readingID = reading
        let count = mods.count + own.count
        ask.show(.reading(title: "Reading \(count == 1 ? "1 mod" : "\(count) mods") for \(HerdrRunCard.quoted(name))", line: line))
        let folder = yoursLayout.folder
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let github = herdrGitHub
        let task = Task { [weak self, weak ask] in
            var prepared: [HerdrInstall.Prepared] = []
            var cant: [HerdrRunCard.CantRow] = []
            // Why GitHub couldn't give herdr's own: said on the sheet, never kept as "can't run" (a wait passes).
            var unfetched: Set<String> = []
            var queue: [(mod: HerdrShare.Mod, copy: HerdrInstall.Copy)] = source.copy.map { copy in mods.map { ($0, copy) } } ?? []
            if !own.isEmpty {
                ask?.readingStep = "Fetching herdr's own mods from GitHub\u{2026}"
                do throws(HerdrShare.Problem) {
                    let got = try await HerdrOwn.mods(own, using: github)
                    queue += got.mods.map { ($0, got.copy) }
                } catch {
                    cant += own.map { HerdrRunCard.CantRow(id: $0, title: $0, why: error.words, canBuild: false) }
                    unfetched = Set(own)
                }
            }
            let client = PartsRunnerClient()
            for (index, (mod, copy)) in queue.enumerated() {
                // Cancelled, or another card took the sheet: nothing more is read.
                guard let ask, self?.herdrAsk === ask, ask.readingID == reading else { return }
                ask.readingStep = "Reading \(mod.title) \u{00B7} \(index + 1) of \(queue.count)"
                do throws(HerdrInstall.Problem) {
                    // The layout names the mod by its folder: it goes in by that name or not at all.
                    guard HerdrBringIn.isModID(mod.id) else { throw HerdrInstall.Problem("its folder's name isn't one Coral takes") }
                    guard !HerdrBringIn.hasMod(mod.id, in: folder) else { throw HerdrInstall.Problem("you already have a mod called \(mod.id)") }
                    let one = try await HerdrInstall.prepare(mod, in: copy, folder: folder, dark: dark, client: client,
                                                             pin: { await PartBroker.shared.pinFound(for: $0) })
                    guard one.id == mod.id else { throw HerdrInstall.Problem("you already have a mod called \(mod.id)") }
                    prepared.append(one)
                } catch {
                    cant.append(HerdrRunCard.CantRow(id: mod.id, title: mod.title, why: error.words, canBuild: mod.recipe != nil))
                }
            }
            guard let self, let ask, self.herdrAsk === ask, case .reading = ask.phase, ask.readingID == reading else { return }
            var updated = source
            for row in cant where !unfetched.contains(row.id) { updated.cantRun[row.id] = row.why }
            guard !prepared.isEmpty else {
                // Nothing to say yes to: why, and back to the layout card, where they can be built.
                ask.cancel = { [weak self, weak ask] in self?.backToLayout(card, source: updated, ask: ask) }
                ask.show(.refused(title: cant.count == 1 ? "\(HerdrRunCard.quoted(cant[0].title)) can't run in Coral"
                                                         : "None of the \(cant.count) mods can run in Coral",
                                  words: HerdrBringIn.cantRunList(cant.map { ($0.title, $0.why) })))
                return
            }
            self.showRunSet(prepared, cant: cant, card: card, source: updated, ask: ask)
        }
        // Not now while it reads stops the fetch too.
        ask.cancel = { [weak self, weak ask] in
            task.cancel()
            self?.backToLayout(card, source: source, ask: ask)
        }
    }

    /// The line's words when herdr's own mods are in the set.
    static let withHerdrsOwn = "with herdr's own mods"

    /// Back to the layout card with what this sheet learned.
    private func backToLayout(_ card: LayoutAsk, source: HerdrLayoutSource, ask: HerdrAsk?) {
        guard let ask, herdrAsk === ask else { return }
        herdrAsk = nil
        var again = card
        again.source = .herdr(source)
        askLayout(again)
    }

    private func showRunSet(_ prepared: [HerdrInstall.Prepared], cant: [HerdrRunCard.CantRow], card layoutCard: LayoutAsk,
                            source: HerdrLayoutSource, ask: HerdrAsk) {
        let read = source.read
        let code = HerdrBringIn.code(read: read, local: source.local, path: source.path)
        let withOwn = prepared.contains { read.mod($0.id) == nil }
        let from = Self.herdrFrom(read.origin) + (withOwn ? " · \(Self.withHerdrsOwn)" : "")
        let card = HerdrRunCard.layout(layoutCard.entry.title, owner: read.origin.owner, from: from,
                                       mods: prepared.map { HerdrRunCard.SetMod(id: $0.id, title: $0.title, powers: $0.powers) },
                                       cant: cant, places: herdrPlaces(), code: code)
        ask.cancel = { [weak self, weak ask] in self?.backToLayout(layoutCard, source: source, ask: ask) }
        ask.readCode = {
            guard let code else { return }
            if code.isFileURL { NSWorkspace.shared.activateFileViewerSelecting([code]) } else { NSWorkspace.shared.open(code) }
        }
        // D18.2a's Build it for one that can't run: its recipe, closed in a tab. Not now comes back to this card; once
        // the tab started, the layout card, that row reading who builds it.
        ask.buildOne = { [weak self, weak ask] id in
            guard let self, let ask, let mod = read.mod(id), mod.recipe != nil else { return }
            let why = cant.first { $0.id == id }.map { HerdrBringIn.cantRun(HerdrRunCard.quoted($0.title), $0.why) }
            self.showRecipe([mod], read: read, ask: ask, back: { [weak self, weak ask] in
                guard let self, let ask else { return }
                self.showRunSet(prepared, cant: cant, card: layoutCard, source: source, ask: ask)
            }, built: { [weak self] agent in
                guard let self else { return }
                var updated = source
                updated.building[id] = agent
                var again = layoutCard
                again.source = .herdr(updated)
                self.askLayout(again)
            }, why: why)
        }
        ask.run = { [weak self, weak ask] in
            guard let self, let ask, self.herdrAsk === ask, case .run = ask.phase, ask.canPress else {
                ask?.rearm()
                return
            }
            ask.building = true
            self.runHerdrSet(prepared, projects: ask.chosen, card: layoutCard, source: source, ask: ask)
        }
        ask.show(.run(card))
    }

    /// The set card's yes: each checked copy in under the name the layout gives it, its yes kept for `projects`, then
    /// the layout card again with those rows gone, and one toast with Undo for all. One that fails, or that would go in
    /// under another name, takes back the ones before it, so the yes is all or nothing.
    private func runHerdrSet(_ prepared: [HerdrInstall.Prepared], projects: [String], card: LayoutAsk, source: HerdrLayoutSource, ask: HerdrAsk) {
        let folder = yoursLayout.folder
        let broker = PartBroker.shared
        var added: [HerdrInstall.Added] = []
        func rollBack(_ title: String, _ words: String, kept: [String]) {
            var kept = kept
            for done in added.reversed() {
                ModConsent.shared.takeBack(done.name)
                if !RoomInstall.takeBack(done.name, folder: folder, store: broker.store) { kept.append(done.name) }
            }
            for name in kept { broker.markAsksInEach(name) }
            PartsManager.shared.scan()
            ask.building = false
            ask.cancel = { [weak self, weak ask] in self?.backToLayout(card, source: source, ask: ask) }
            ask.show(.refused(title: kept.isEmpty ? "Nothing was added" : "Not all could be taken back",
                              words: "\(HerdrRunCard.quoted(title)): \(words)" + (kept.isEmpty ? "" : ". Still in Coral, with no yes: \(kept.joined(separator: ", "))")))
        }
        for one in prepared {
            let done: HerdrInstall.Added
            do {
                done = try HerdrInstall.install(one, projects: projects, folder: folder, broker: broker)
            } catch {
                return rollBack(one.title, error.words, kept: error.kept)
            }
            added.append(done)
            // Something took its name since the card: the layout's place would stay empty, so none goes in.
            guard done.name == one.id else { return rollBack(one.title, "you already have a mod called \(one.id)", kept: []) }
        }
        let words = added.count == 1 ? "\(HerdrRunCard.quoted(prepared[0].title)) runs in Coral" : "\(added.count) mods run in Coral"
        let fewer = added.contains { $0.granted.count < projects.count } ? " · some projects will ask" : ""
        Task { [weak self, weak ask] in
            PartsManager.shared.scan()
            await PartsManager.shared.settle()
            guard let self else { return }
            self.backToLayout(card, source: source, ask: ask)
            self.announce(words + fewer)
            self.showToast(Toast(text: words + fewer, action: "Undo", key: "⌘Z", seconds: 10)) { [weak self] in
                guard let self else { return }
                var stayed = 0
                for done in added {
                    ModConsent.shared.takeBack(done.name)
                    let gone = !HerdrBringIn.hasMod(done.name, in: folder) || RoomInstall.undo(done.name, digest: done.digest, folder: folder, store: broker.store)
                    if !gone { broker.markAsksInEach(done.name); stayed += 1 }
                }
                PartsManager.shared.scan()
                let text = stayed == 0 ? (added.count == 1 ? "Took \(HerdrRunCard.quoted(prepared[0].title)) out" : "Took the \(added.count) mods out")
                    : stayed == added.count ? "They changed since, so they stay, with no yes"
                    : "Took \(added.count - stayed) of \(added.count) out: the others changed since, so they stay, with no yes"
                self.showToast(Toast(text: text))
            }
        }
    }

    // MARK: Build it

    /// The layout card's one build button under NOT HERE YET (decided 2026-11-24): every mod there the share has a
    /// recipe for and no agent builds yet, on one recipe card ("Build it" for one, the mod's own card as before), and
    /// back to the layout card after, each of those rows reading "<Agent> is building it…" once the tab started.
    func buildAllFromLayoutAsk() {
        guard let card = layoutAsk, case .herdr(let source) = card.source else { return }
        // One room builds at most `BuildGuard.modLimit`: the rest stay on the card for the next press.
        let mods = Array(HerdrBringIn.buildable(source.missing(card.views), building: source.building).prefix(BuildGuard.modLimit))
        guard !mods.isEmpty else { return }
        layoutAsk = nil
        let ask = HerdrAsk(inKeyWindow: herdrController?.window.isKeyWindow ?? true)
        herdrAsk = ask
        showRecipe(mods, read: source.read, setTitle: card.entry.title, ask: ask, back: { [weak self, weak ask] in
            guard let self, self.herdrAsk === ask else { return }
            self.herdrAsk = nil
            self.askLayout(card)
        }, built: { [weak self] agent in
            guard let self else { return }
            var updated = source
            for mod in mods { updated.building[mod.id] = agent }
            var again = card
            again.source = .herdr(updated)
            self.askLayout(again)
        })
    }

    /// The recipe card (D17.3a), or D17.3c when no agent Coral can close in is on this Mac. `mods`: one, or a layout's
    /// set built together in one tab (`setTitle`, the layout's name, titles that tab). `back`: what Not now goes back to
    /// (the pick list, the layout card); nil closes the sheet. `built`: after the tab started, with its agent's name.
    private func showRecipe(_ mods: [HerdrShare.Mod], read: HerdrShare.Read, setTitle: String? = nil, ask: HerdrAsk,
                            back: (() -> Void)?, built: ((String) -> Void)?, why: String? = nil) {
        guard let mod = mods.first, mods.count <= BuildGuard.modLimit else { return }
        ask.cancel = { [weak self, weak ask] in
            if let back { back() } else { self?.closeHerdr(ask) }
        }
        // The folders it is built in, worked out once: the card's recipe names them and the room is made with them.
        guard let ids = freeIDs(mods) else {
            let folder = yoursLayout.folder
            let taken = mods.first { HerdrBringIn.freeID($0.id, taken: { HerdrBringIn.hasMod($0, in: folder) }) == nil }?.id ?? mod.id
            ask.show(.refused(title: "Can't build it here", words: "You already have mods called \(taken): rename one, then build it again."))
            return
        }
        guard let text = mods.count == 1 ? mod.recipe?.text : HerdrBringIn.setRecipe(mods, ids: ids) else { return }
        let starter = herdrController?.starter
        let agents = HerdrBringIn.closable.filter { starter?.catalog.installed($0) != nil }
        guard !agents.isEmpty else {
            let usual = starter?.defaultKind()?.displayName ?? "Your agent"
            ask.show(.noAgent(title: HerdrBringIn.noAgentTitle(usual), line: HerdrBringIn.noAgentLine))
            return
        }
        let usual = starter?.defaultKind()
        ask.agent = usual.flatMap { agents.contains($0) ? $0 : nil } ?? agents[0]
        ask.show(.recipe(HerdrAsk.Recipe(title: mod.title, line: [why, HerdrBringIn.recipeLine(read.origin)].compactMap { $0 }.joined(separator: "\n"), text: text,
                                         credit: HerdrBringIn.creditLine(read.origin), agents: agents,
                                         mods: mods.count > 1 ? mods.map(\.title) : [])))
        ask.build = { [weak self, weak ask] in
            guard let self, let ask, ask.canPress else {
                ask?.rearm()
                return
            }
            // Pressed once: nothing answers again (no rearm, no second room) until the tab has opened or failed.
            ask.building = true
            let kind = ask.agent
            Task { [weak self, weak ask] in
                guard let self, let ask else { return }
                let started = await self.startRoom(mods, ids: ids, recipe: text, read: read, setTitle: setTitle, kind: kind)
                ask.building = false
                guard self.herdrAsk === ask else { return }
                switch started {
                case .started(let agent):
                    self.herdrAsk = nil
                    built?(agent)
                case .failed(let title, let words):
                    // The tab is there with its own banner; the card says why too, and OK goes back where it came from.
                    ask.show(.refused(title: title, words: words))
                case .notMade:
                    break
                }
            }
        }
    }

    /// The folders `mods` are built in: each its own free name, none the person has and none another of the set took.
    private func freeIDs(_ mods: [HerdrShare.Mod]) -> [String]? {
        let folder = yoursLayout.folder
        var ids: [String] = []
        for mod in mods {
            guard let id = HerdrBringIn.freeID(mod.id, taken: { ids.contains($0) || HerdrBringIn.hasMod($0, in: folder) }) else { return nil }
            ids.append(id)
        }
        return ids
    }

    enum RoomStart: Equatable {
        /// The tab opened and its agent's start is on its way, by this name.
        case started(String)
        /// The tab opened, and its start failed at once: why, for the card.
        case failed(title: String, words: String)
        /// No room or no tab (said in a toast).
        case notMade
    }

    /// A build room for `mods` (made off the main actor) and a new tab closed in it, right after the open tab. A room
    /// made for a tab that didn't open is discarded.
    private func startRoom(_ mods: [HerdrShare.Mod], ids: [String], recipe: String, read: HerdrShare.Read, setTitle: String?,
                           kind: AgentKind) async -> RoomStart {
        guard let controller = herdrController, let mod = mods.first, ids.count == mods.count else { return .notMade }
        guard recipe.utf8.count <= BuildRoom.recipeBytes else {
            showToast(Toast(text: "The recipe is too long for one tab to build."))
            return .notMade
        }
        let credit = HerdrBringIn.credit(read.origin, modID: ids[0])
        guard let room = await BuildRoom.makeInBackground(modIDs: ids, recipe: recipe, credit: credit,
                                                          tool: controller.starter.seams.tool) else {
            showToast(Toast(text: mods.count == 1 ? "Coral couldn't make a folder to build it in." : "Coral couldn't make a folder to build them in."))
            return .notMade
        }
        let tab = RoomTab(room, title: mods.count == 1 ? mod.title : setTitle ?? "\(mods.count) mods", owner: read.origin.owner)
        guard let opened = await controller.starter.startInRoom(tab, kind: kind) else {
            room.discard()
            showToast(Toast(text: "Add a project first: the build tab opens in one."))
            return .notMade
        }
        let agent = controller.model.tabs.first { $0.id == opened }?.shortName ?? kind.displayName
        if let launch = controller.model.launches[opened], let failure = launch.failure {
            return .failed(title: "\(launch.kind.displayName) didn't start",
                           words: failure.line(folderShown: Project.shownPath(launch.workingFolder)))
        }
        announce("\(agent) is building \(mods.count == 1 ? mod.title : "\(mods.count) mods"), closed in its own folder")
        return .started(agent)
    }

    // MARK: Add to Coral

    /// The Add card's yes: the checked copy in, placed where it asks to go, one toast with Undo.
    private func addRoomMod(_ prepared: RoomInstall.Prepared, tab: String, ask: HerdrAsk) {
        let folder = yoursLayout.folder
        let added: (name: String, digest: String)
        do {
            added = try RoomInstall.install(prepared, folder: folder, store: PartBroker.shared.store)
        } catch {
            prepared.discard()
            ask.cancel = { [weak self, weak ask] in self?.closeHerdr(ask) }
            ask.show(.refused(title: "\(prepared.title) wasn't added", words: error.words))
            return
        }
        prepared.discard()
        markAdded([prepared.modID], tab: tab)
        closeHerdr(ask)
        let before = layoutAsFiled
        let name = prepared.title
        let slot = Self.slot(for: prepared.manifest)
        Task { [weak self] in
            PartsManager.shared.scan()
            await PartsManager.shared.settle()
            guard let self else { return }
            let written = try? self.yoursLayout.move(added.name, to: slot, in: self.layoutAsFiled)
            if written != nil { self.setLayout(self.yoursLayout.shown, keepingSteps: true, fade: false) }
            let words = "\(name) added to Coral" + (written != nil ? " in the \(slot.title.lowercased())" : "")
            self.announce(words)
            self.showToast(Toast(text: words, action: "Undo", key: "⌘Z", seconds: 10)) { [weak self] in
                guard let self else { return }
                if let written { _ = self.putLayoutBack(before, undoing: written) }
                let gone = RoomInstall.undo(added.name, digest: added.digest, folder: folder, store: PartBroker.shared.store)
                if gone { self.markAdded([prepared.modID], tab: tab, adding: false) }
                PartsManager.shared.scan()
                self.showToast(Toast(text: gone ? "Took \(name) out" : "\(name) changed since, so it stays"))
            }
        }
    }

    /// A set's Add card yes: every mod that passed in, each placed where it asks to go, one toast with Undo for all.
    private func addRoomSet(_ prepared: RoomInstall.PreparedSet, tab: String, ask: HerdrAsk) {
        let folder = yoursLayout.folder
        let added: [(name: String, digest: String)]
        do {
            added = try RoomInstall.installAll(prepared, folder: folder, store: PartBroker.shared.store)
        } catch {
            prepared.discard()
            ask.cancel = { [weak self, weak ask] in self?.closeHerdr(ask) }
            // "Nothing was added" only when the rollback took back every one it had added.
            ask.show(.refused(title: error.kept.isEmpty ? "Nothing was added" : "Not all could be taken back",
                              words: error.kept.isEmpty ? error.words : "\(error.words). Still in Coral: \(error.kept.joined(separator: ", "))."))
            return
        }
        prepared.discard()
        let roomIDs = prepared.mods.map(\.modID)
        markAdded(roomIDs, tab: tab)
        closeHerdr(ask)
        let before = layoutAsFiled
        let words = prepared.mods.count == 1 ? "\(prepared.mods[0].title) added to Coral" : "\(added.count) mods added to Coral"
        let slots = prepared.mods.map { Self.slot(for: $0.manifest) }
        Task { [weak self] in
            PartsManager.shared.scan()
            await PartsManager.shared.settle()
            guard let self else { return }
            let written = self.placeMods(zip(added, slots).map { ($0.0.name, $0.1) })
            self.announce(words)
            self.showToast(Toast(text: words, action: "Undo", key: "⌘Z", seconds: 10)) { [weak self] in
                guard let self else { return }
                if let written { _ = self.putLayoutBack(before, undoing: written) }
                let undone = zip(added, roomIDs).filter { RoomInstall.undo($0.0.name, digest: $0.0.digest, folder: folder, store: PartBroker.shared.store) }
                let gone = undone.map(\.0)
                self.markAdded(undone.map(\.1), tab: tab, adding: false)
                PartsManager.shared.scan()
                let all = gone.count == added.count
                self.showToast(Toast(text: added.count == 1 ? (all ? "Took \(prepared.mods[0].title) out" : "\(prepared.mods[0].title) changed since, so it stays")
                                     : all ? "Took the \(added.count) mods out" : "Took \(gone.count) of \(added.count) out: the others changed since, so they stay"))
            }
        }
    }

    /// Each mod moved to its place in the layout that shows, each move building on the one before (the file isn't
    /// followed until the end), and the window shown once. What the first move wrote, for Undo: `putLayoutBack` with
    /// the layout as filed before puts back all of them.
    @discardableResult
    func placeMods(_ items: [(name: String, slot: LayoutSlot)]) -> YoursLayout.Written? {
        var written: YoursLayout.Written?
        var current = layoutAsFiled
        for item in items {
            if let made = try? yoursLayout.move(item.name, to: item.slot, in: current) {
                if written == nil { written = made }
                current = yoursLayout.shown
            }
        }
        if written != nil { setLayout(yoursLayout.shown, keepingSteps: true, fade: false) }
        return written
    }
    #endif
}

#if MAKE_IT_YOURS
/// A herdr share's layout on Coral's card (P8.8, D17.2a): the share as read, which of its files this is, where it is
/// on disk when it came from there, and the views an agent is building now.
struct HerdrLayoutSource: Equatable {
    var read: HerdrShare.Read
    /// `layouts/<file>.json`, or the file's own name.
    var path: String
    /// The file on the person's disk (a folder or a file they picked); nil from GitHub.
    var local: URL?
    /// Coral's private copy of the share, which the mods it places are read from (D18.2a, S6); nil when it is gone.
    var copy: HerdrInstall.Copy?
    /// The views whose Build it started a tab, with that tab's agent's name.
    var building: [String: String] = [:]
    /// The views Run read that can't run in Coral, with why: offered Build on the layout card, never Run again.
    var cantRun: [String: String] = [:]

    static func == (a: Self, b: Self) -> Bool {
        a.read == b.read && a.path == b.path && a.local == b.local && a.copy === b.copy && a.building == b.building && a.cantRun == b.cantRun
    }

    /// herdr's own mods it places that aren't here and haven't failed to run (P8.10): Run fetches them from herdr-app.
    @MainActor
    func own(_ views: [String]) -> [String] {
        missing(views).compactMap { item in
            if case .herdrOwn(let name) = item, cantRun[name] == nil { name } else { nil }
        }
    }

    /// How many mods Run reads: the share's with their code here, and herdr's own.
    @MainActor
    func runCount(_ views: [String]) -> Int { runnable(views).count + own(views).count }

    /// The mods it places that aren't here and that the share has the code of: what Run reads (D18.2a).
    @MainActor
    func runnable(_ views: [String]) -> [HerdrShare.Mod] {
        guard copy != nil else { return [] }
        return missing(views).compactMap { item in
            switch item {
            case .buildable(let mod), .noRecipe(let mod): building[mod.id] == nil && cantRun[mod.id] == nil ? mod : nil
            default: nil
            }
        }
    }

    /// What it places that isn't here, in its order (`HerdrShare.missing`).
    @MainActor
    func missing(_ views: [String], have: (String) -> Bool = { PartsManager.shared.parts[$0] != nil }) -> [HerdrShare.Missing] {
        HerdrShare.missing(views: views, have: have, in: read)
    }
}
#endif

#if DEBUG
/// `-SampleHerdr sheet` (or `layout`, `recipe`, `run`, `runsome`, `room`): Bring in from herdr's sheet and cards for renders (Figma D17),
/// from a sample share Coral writes in its own temp folder. Nothing is fetched and no agent starts: `room` opens a
/// sample tab closed in a real, empty room, with a sample manifest so Add to Coral shows.
@MainActor
enum HerdrSample {
    static func show(_ kind: String, controller: WorkspaceWindowController) {
        let ui = controller.ui
        guard let share = writeShare(modsOnly: kind == "recipe") else { return }
        switch kind {
        case "sheet":
            ui.openHerdr(link: "github.com/mira/t3-dotfiles")
        case "layout", "recipe":
            guard ui.openHerdr(link: share.path), let ask = ui.herdrAsk else { return }
            ui.herdrNext(ask)
        case "run", "runsome":
            // D18.1's card for renders: nothing is behind it, and Run it adds nothing.
            let calls = [#"["git","branch","--show-current"],"every":5000"#, #"["git","status","--porcelain"],"every":5000"#, #"["gh","pr","list","--json","title"]"#, #"["sh","-c","x"]"#].map { call -> String in
                let end = call.firstIndex(of: "]")!
                let words = call[call.startIndex..<end].dropFirst().split(separator: ",").map { "{\"c\":\($0)}" }.joined(separator: ",")
                return #"{"api":"exec","words":[\#(words)],"file":"main.js","line":1\#(call[call.index(after: end)...])}"#
            }.joined(separator: ",")
            guard let powers = HerdrPowers(json: #"{"calls":[\#(calls),{"api":"readTextFile","words":[],"file":"main.js","line":2}],"unread":[],"cut":false,"files":[]}"#),
                  ui.openHerdr(), let ask = ui.herdrAsk else { return }
            let places = ["coral", "site", "herdr-notes", "client-acme", "scratch", "api", "docs"].map { HerdrRunCard.Place(id: "/sample/" + $0, name: $0) }
            ask.show(.run(HerdrRunCard(title: "Spaces", owner: "mira", from: "t3-dotfiles", slot: "sidebar", powers: powers, places: places,
                                       code: URL(string: "https://github.com/"), codeFiles: 3, canBuild: true)))
            if kind == "runsome" { ask.chooseSome(true); ask.tick("/sample/site") }
        case "room":
            openRoom(controller)
        default:
            break
        }
    }

    private static func writeShare(modsOnly: Bool) -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("coral-herdr-sample/t3-dotfiles", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        let layout = #"""
        { "id": "root", "type": "row", "children": [
            { "id": "side", "type": "column", "size": { "px": 260 }, "children": [
              { "id": "files", "type": "block", "content": { "mod": "t3-files" } },
              { "id": "tabs", "type": "block", "content": { "mod": "tabs" } } ] },
            { "id": "work", "type": "column", "children": [
              { "id": "bar", "type": "row", "size": { "px": 40 }, "children": [
                { "id": "strip", "type": "block", "content": "coral/tab-strip" },
                { "id": "needs", "type": "block", "size": { "px": 64 }, "content": "coral/needs-you" } ] },
              { "id": "canvas", "type": "block", "content": "coral/canvas" } ] },
            { "id": "right", "type": "block", "size": { "px": 220 }, "content": { "mod": "port-map" } } ] }
        """#
        let recipe = """
        # Files

        A file tree of the open tab's folder, in the sidebar.
        Click a file to open it in the editor pane; folders fold.
        Show git's changed files in amber, and keep the tree to the folder the tab works in.
        """
        var files = [("mods/t3-files/mod.json", #"{ "place": "none", "title": "Files" }"#), ("mods/t3-files/main.js", "export default {}"),
                     ("mods/t3-files/RECIPE.md", recipe)]
        if !modsOnly { files.append(("layouts/t3.json", layout)) }
        for (path, text) in files {
            let url = folder.appendingPathComponent(path)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil else { return nil }
        }
        return folder
    }

    private static func openRoom(_ controller: WorkspaceWindowController) {
        guard let room = BuildRoom.make(modID: "t3-files", recipe: "# Files\n\nA file tree.\n", credit: "mira/t3-dotfiles",
                                        tool: controller.starter.seams.tool) else { return }
        // The open project, a sample one too: nothing runs in this tab.
        guard let project = controller.model.selectedProject,
              let tab = controller.actions.openLaunchedTab(title: "Files", kind: .claudeCode, modelName: nil, branch: "",
                                                           in: project.id, group: controller.model.selectedTab?.groupID,
                                                           after: controller.model.selectedTabID) else {
            room.discard()
            return
        }
        let folder = project.folder ?? room.url.path
        // What the agent would have written, so Add to Coral shows.
        let manifest = #"{ "id": "t3-files", "name": "Files", "kind": "mod", "version": "1.0.0", "api": 1, "remixedFrom": "mira/t3-dotfiles" }"#
        try? manifest.write(to: room.url.appendingPathComponent("mods/t3-files/mod.json"), atomically: true, encoding: .utf8)
        let agent = controller.model.tabs.first { $0.id == tab }?.agentName ?? "Claude"
        controller.actions.setLaunch(TabLaunch(kind: .claudeCode, agentName: agent, projectFolder: folder, workingFolder: room.url.path,
                                               task: "", state: .started, isSample: true,
                                               room: RoomTab(room, title: "Files", owner: "mira")), for: tab)
        controller.actions.perform(.tabFocus(tab))
    }
}
#endif
