import AppKit
import CoralParts
import Foundation
import TerminalKit

/// Share… (P8.2, Figma D16.1): the sheet opens checking, fills in what goes public as the private copy is put together
/// and checked, and pushes with the person's own `gh` only on their Share. Close, Esc or a key in the files ends it
/// with nothing pushed; the copy is removed as the sheet goes.
extension WorkspaceUI {
    /// Whether a right-click on the mod `id` offers Share…: one of the person's own, never one Coral ships.
    func canShare(mod id: String) -> Bool {
        #if MAKE_IT_YOURS
        partsAvailable() && PartFiles.isID(id) && !PartFiles.coralsIDs.contains(id) && !PartsManager.shared.isBundled(id)
        #else
        // Share needs the runner's check, which a Release build doesn't carry yet.
        false
        #endif
    }

    /// Whether a right-click on a layout of the list offers Share…: one made here, never Coral's own or one from
    /// someone else (sharing theirs again is a remix, P8.6).
    func canShare(layout entry: LayoutEntry) -> Bool {
        #if MAKE_IT_YOURS
        guard let name = entry.name, !entry.fromOutside else { return false }
        return partsAvailable() && ShareDraft.Thing("layouts/\(name)") != nil
        #else
        false
        #endif
    }

    /// Whether a right-click on a theme offers Share…: a theme file of the person's, never one of Coral's own.
    func canShare(theme pick: LayoutLook.ThemeChoice?) -> Bool {
        #if MAKE_IT_YOURS
        guard case .one(let name)? = pick, CoralTheme(name: name) == nil else { return false }
        return partsAvailable() && ShareDraft.Thing("themes/\(name)") != nil
        #else
        false
        #endif
    }

    /// Share… from Settings: in the window in front, brought forward, since the sheet is that window's.
    static func shareFromSettings(_ thing: ShareDraft.Thing, name: String) {
        guard let controller = WorkspaceWindowController.current else { return }
        controller.window.makeKeyAndOrderFront(nil)
        controller.ui.openShare(thing, name: name)
    }

    /// Opens the share sheet for one of the person's mods, layouts or themes. `asker` and `outside` when an agent
    /// outside Coral asked (`OutsideShares`): who, shown on top, and where the answer goes. False when it didn't open.
    @discardableResult
    func openShare(_ thing: ShareDraft.Thing, name: String, asker: String? = nil,
                   outside: (id: UUID, reply: (ShareReply) -> Void)? = nil, inKeyWindow: Bool = true) -> Bool {
        guard partsAvailable(), shareAsk == nil, galleryAsk == nil else { return false }
        // The person's own Share… closes what was open; an outside ask never closes anything of theirs (it waits
        // until nothing is open, `OutsideShares`).
        if outside == nil {
            endPick()
            closeAsk(refocus: false)
            closeOverlays(refocus: false)
        }
        Self.sweepOldCopies()
        let ask = ShareAsk(thing: thing, name: name)
        ask.asker = asker
        ask.outside = outside
        ask.inKeyWindow = inKeyWindow
        ask.cancel = { [weak self, weak ask] in
            guard let self, let ask else { return }
            self.closeShare(ask)
        }
        ask.share = { [weak self, weak ask] in
            guard let self, let ask, ask.canShare else { return }
            self.pushShare(ask)
        }
        ask.askToFix = { [weak self, weak ask] in
            guard let self, let ask else { return }
            let words = ask.fixRequest
            self.closeShare(ask, refocus: false)
            // The request box, with what Coral found typed in: the person's ↵ sends it, to the agent they pick.
            let target: PartRequest.Target = ask.thing.isMod ? .part(id: ask.thing.name, name: ask.name) : .new
            self.openAsk(target, anchor: nil, words: words)
        }
        shareAsk = ask
        announce("Share \(name). Checking it before anything goes public.")
        #if MAKE_IT_YOURS
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        Task { [weak self, weak ask] in
            guard let prepared = await PartsTool.prepareShare(thing, from: PartsManager.shared.folder, dark: dark) else {
                guard let ask else { return }
                ask.phase = .failed("Coral couldn't make a private copy to check.")
                Self.answerOutside(ask)
                return
            }
            // Closed while it was being checked: the copy goes too.
            guard let self, let ask, self.shareAsk === ask else { return prepared.draft.staged.discard() }
            ask.draft = prepared.draft
            ask.phase = .checked(PartsTool.summary(of: prepared))
            self.announce(prepared.ready
                ? (ask.asker == nil ? "Ready to share. Press Return to share." : "Ready to share. Press Command Return to share.")
                : "Can't share yet. Press Return to ask your agent to fix it.")
            // The agent that asked hears what to fix now, without waiting for the person to close the sheet.
            if !prepared.ready { Self.answerOutside(ask) }
        }
        Task { [weak ask] in
            guard let ask else { return }
            await Self.findRepo(for: ask)
        }
        #else
        ask.phase = .failed("Sharing comes with Make it yours, in a later version.")
        #endif
        return true
    }

    /// Who `gh` is signed in as, and what is at `<login>/coral-<name>` now.
    private static func findRepo(for ask: ShareAsk) async {
        let setup = GitHubSetup.shared
        let path = await setup.searchPath()
        let projects = setup.projects()
        guard let found = ProgramPin.find("gh", searchPath: path, projects: projects),
              let gh = ProgramPin.runnable(found, outside: projects),
              let foundGit = ProgramPin.find("git", searchPath: path + ["/usr/bin"], projects: projects),
              let git = ProgramPin.runnable(foundGit, outside: projects),
              // gh goes into git's credential helper, which git runs through a shell: plain paths only.
              SharePush.isPlainPath(gh) else {
            ask.repoProblem = "Share needs GitHub's gh. Install it, run gh auth login, then share again."
            return
        }
        let home = RealPath.of(FileManager.default.homeDirectoryForCurrentUser.path) ?? NSHomeDirectory()
        var environment = PartBroker.environment(program: "git", searchPath: path, projects: projects, home: home)
        // gh reads its own sign-in from its config folder; git reads the person's name nowhere (it is given).
        environment["GH_CONFIG_DIR"] = setup.ghConfigFolder()
        let tools = SharePush.Tools(gh: gh, git: git, run: SharePush.process(environment: SharePush.gitEnvironment(environment)))
        ask.tools = tools
        do throws(SharePush.Failure) {
            let who = try await SharePush.who(tools)
            let repo = "\(who.login)/\(ask.thing.repoName)"
            let place = try await SharePush.place(of: repo, topic: ask.thing.topic, tools)
            ask.who = who
            ask.place = place
            ask.updates = place != .new
            ask.repo = repo
        } catch {
            ask.repoProblem = error.words
        }
    }

    /// Share, on the person's own press once the sheet has armed: the push, then what happened.
    private func pushShare(_ ask: ShareAsk) {
        guard case .checked(let summary) = ask.phase, summary.ready, let draft = ask.draft, let repo = ask.repo,
              let who = ask.who, let place = ask.place, let tools = ask.tools else { return }
        ask.phase = .pushing(summary)
        let recipe = try? Data(contentsOf: draft.url.appendingPathComponent(ShareRepo.recipe))
        Task { [weak self, weak ask] in
            let phase: ShareAsk.Phase
            do throws(SharePush.Failure) {
                let url = try await SharePush.push(draft, as: repo, place: place, who: who,
                                                   description: SharePush.description(recipe: recipe), tools)
                phase = .shared(url)
            } catch {
                phase = .failed(error.words)
            }
            // The copy goes whatever became of the sheet.
            draft.staged.discard()
            guard let ask else { return }
            ask.phase = phase
            ask.draft = nil
            if case .shared = phase { self?.announce("Shared. It shows in Coral's gallery within the hour.") }
            // The agent that asked hears it now, not when the sheet is closed.
            Self.answerOutside(ask)
        }
    }

    /// Private copies a share left behind when its window or Coral closed mid-way: older than a day, removed.
    private static func sweepOldCopies() {
        let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: temp.path) else { return }
        let dayAgo = Date().addingTimeInterval(-86_400)
        for name in names where name.hasPrefix("coral-share-") {
            let url = temp.appendingPathComponent(name)
            guard let made = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date, made < dayAgo else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// The sheet goes, and the copy with it unless a push is still using it.
    func closeShare(_ ask: ShareAsk, refocus: Bool = true) {
        guard shareAsk === ask else { return }
        if case .pushing = ask.phase { return }
        Self.answerOutside(ask)
        ask.draft?.staged.discard()
        ask.draft = nil
        shareAsk = nil
        if refocus { focusTerminal() }
    }

    /// Tells the agent outside Coral that asked what became of it, once: shared with the URL, can't share with what to
    /// fix, failed with why, or declined. Nothing for the app's own Share….
    static func answerOutside(_ ask: ShareAsk) {
        guard let outside = ask.outside else { return }
        ask.outside = nil
        let reply: ShareReply
        switch ask.phase {
        case .shared(let url):
            reply = ShareReply(id: outside.id, outcome: .shared, detail: url)
        case .failed(let words):
            reply = ShareReply(id: outside.id, outcome: .failed, detail: words)
        case .checked(let summary) where !summary.ready:
            // Where each key is and its kind, never any of its characters: the asker can open the file itself.
            let keys = summary.secrets.map { "\($0.path):\($0.line): a \($0.kind): take it out" }
            reply = ShareReply(id: outside.id, outcome: .cantShare, detail: (keys + summary.fixes).joined(separator: "\n"))
        default:
            reply = ShareReply(id: outside.id, outcome: .declined)
        }
        outside.reply(reply)
        OutsideShares.answered(outside.id)
    }
}
