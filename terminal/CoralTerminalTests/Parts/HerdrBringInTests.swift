import CoralParts
import Darwin
import XCTest
@testable import CoralTerminal

/// P8.8 (decided 2026-11-24): what Coral does with a herdr share once it is read. Where
/// Next goes, the words of the layout card and the recipe card, the names a build takes, the ways in, and the sheet's
/// flow on a window's UI of its own. Every share is a folder in this test's temp folder; nothing is fetched.
@MainActor
final class HerdrBringInTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!
    private var toasts: [Toast] = []

    override func setUpWithError() throws {
        var template = Array((NSTemporaryDirectory() + "herdr-in.XXXXXX").utf8CString)
        root = URL(fileURLWithPath: try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) })).resolvingSymlinksInPath()
        folder = ConfigFolder(url: root.appendingPathComponent("Parts", isDirectory: true))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func put(_ path: String, _ text: String, in folder: URL) throws {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func herdrMod(_ id: String, title: String, recipe: String?, in share: URL) throws {
        try put("mods/\(id)/mod.json", #"{ "place": "none", "title": "\#(title)" }"#, in: share)
        try put("mods/\(id)/main.js", "export default {}", in: share)
        if let recipe { try put("mods/\(id)/RECIPE.md", recipe, in: share) }
    }

    private func read(_ share: URL) async throws -> HerdrShare.Read {
        let fetched = try await HerdrShare.readFolder(share)
        fetched.discard()
        return fetched.read
    }

    /// A share with one layout placing `t3-files` (here, with its recipe), `tabs` (herdr's own) and `nowhere`.
    private func layoutShare(_ name: String = "t3", extraMod: Bool = false, broken: Bool = false) throws -> URL {
        let share = root.appendingPathComponent(name, isDirectory: true)
        try put("layouts/t3.json", HerdrShareTests.herdrLayout, in: share)
        try herdrMod("t3-files", title: "Files", recipe: "# Files\n\nA file tree.\n", in: share)
        if extraMod { try herdrMod("clock", title: "Clock", recipe: "# Clock\n", in: share) }
        if broken { try put("layouts/broken.json", #"{ "id": "root", "type": "row", "children": [] }"#, in: share) }
        return share
    }

    // MARK: Where Next goes

    func testOneLayoutGoesToItsCardAndTheModsItPlacesStayOnIt() async throws {
        let read = try await read(try layoutShare())
        guard case .layout(let layout) = HerdrBringIn.route(read) else { return XCTFail("\(HerdrBringIn.route(read))") }
        XCTAssertEqual(layout.path, "layouts/t3.json")
    }

    func testSeveralThingsGoToAPickListWithRefusedLayoutsSaidAndNotOffered() async throws {
        let read = try await read(try layoutShare(extraMod: true, broken: true))
        guard case .pick(let rows) = HerdrBringIn.route(read) else { return XCTFail("\(HerdrBringIn.route(read))") }
        XCTAssertEqual(rows.map(\.id), ["layout:layouts/t3.json", "refused:layouts/broken.json", "mod:clock"])
        XCTAssertEqual(rows.map(\.verb), ["Use…", nil, "Run…"])
        XCTAssertEqual(rows[0].detail, "Layout · 3 views")
        XCTAssertEqual(rows[1].detail, "Can't load: the row \"root\": it has no children")
        XCTAssertEqual(rows[2].title, "Clock")
        XCTAssertEqual(rows[2].detail, "Mod · has a recipe")
    }

    func testOnlyModsGoToTheRecipeCardForOneAndTheListForSeveral() async throws {
        let one = root.appendingPathComponent("one", isDirectory: true)
        try herdrMod("clock", title: "Clock", recipe: "# Clock\n", in: one)
        let oneRead = try await read(one)
        XCTAssertEqual(HerdrBringIn.route(oneRead), .mod(try XCTUnwrap(oneRead.mod("clock"))))

        try herdrMod("pulse", title: "Pulse", recipe: nil, in: one)
        let two = try await read(one)
        guard case .pick(let rows) = HerdrBringIn.route(two) else { return XCTFail() }
        XCTAssertEqual(rows.map(\.verb), ["Run…", "Run…"], "its code may run whether or not it has a recipe")
        XCTAssertEqual(rows[1].detail, "Mod")
    }

    func testNothingToBringInSaysWhy() async throws {
        let empty = root.appendingPathComponent("dotfiles", isDirectory: true)
        try put("README.md", "hi", in: empty)
        let emptyRead = try await read(empty)
        XCTAssertEqual(HerdrBringIn.route(emptyRead),
                       .nothing(title: "Not a herdr repo", words: "dotfiles has no herdr layout or mod."))

        let broken = root.appendingPathComponent("broken", isDirectory: true)
        try put("layouts/broken.json", #"{ "id": "root", "type": "row", "children": [] }"#, in: broken)
        let brokenRead = try await read(broken)
        XCTAssertEqual(HerdrBringIn.route(brokenRead),
                       .nothing(title: "Can't bring this in", words: "layouts/broken.json: the row \"root\": it has no children"))

        let bare = root.appendingPathComponent("bare", isDirectory: true)
        try herdrMod("pulse", title: "Pulse", recipe: nil, in: bare)
        let bareRead = try await read(bare)
        XCTAssertEqual(HerdrBringIn.route(bareRead), .mod(try XCTUnwrap(bareRead.mod("pulse"))))
    }

    // MARK: Words

    /// A Coral repo pasted in Bring in (Settings › Mods, ⌘K) goes to Coral's install card at the commit read, never
    /// "Not a herdr repo"; from a folder, or with a herdr mod beside it, it is the herdr sheet's as before.
    func testACoralRepoFromGitHubGoesToTheInstallCard() {
        let commit = String(repeating: "c", count: 40)
        let fromGitHub = HerdrShare.Read(origin: .github(owner: "maya-dev", repo: "coral-dad-jokes", commit: commit, tag: nil), coralMods: ["dad-jokes"])
        let found = HerdrBringIn.coralRepo(fromGitHub)
        XCTAssertEqual(found?.owner, "maya-dev")
        XCTAssertEqual(found?.name, "coral-dad-jokes")
        XCTAssertEqual(found?.commit, commit)
        XCTAssertNil(HerdrBringIn.coralRepo(HerdrShare.Read(origin: .folder("coral-dad-jokes"), coralMods: ["dad-jokes"])))
        var mixed = fromGitHub
        mixed.mods = [HerdrShare.Mod(id: "spaces", title: "Spaces", recipe: nil, origin: fromGitHub.origin)]
        XCTAssertNil(HerdrBringIn.coralRepo(mixed))
    }

    func testTheLayoutCardsWords() {
        let origin = HerdrShare.Origin.github(owner: "mira", repo: "dotfiles", commit: "abc1234ffff", tag: nil)
        XCTAssertEqual(HerdrBringIn.subtitle(origin: origin, views: 3, missing: 2), "By @mira · from herdr · commit abc1234 · 3 views, 2 not here")
        XCTAssertEqual(HerdrBringIn.subtitle(origin: origin, views: 1, missing: 0), "By @mira · from herdr · commit abc1234 · 1 view")
        XCTAssertEqual(HerdrBringIn.subtitle(origin: .folder("t3"), views: 0, missing: 0), "t3 · from herdr")
        let mod = HerdrShare.Mod(id: "x", title: "X", recipe: nil, origin: origin)
        XCTAssertNil(HerdrBringIn.why(.buildable(mod)))
        XCTAssertEqual(HerdrBringIn.why(.noRecipe(mod)), "no recipe in this repo")
        XCTAssertEqual(HerdrBringIn.why(.herdrOwn("tabs")), "herdr's own")
        XCTAssertEqual(HerdrBringIn.why(.notInRepo("nowhere")), "not in this repo")
        XCTAssertEqual(HerdrBringIn.switched("Crew", missing: 2), "Switched to Crew · 2 views not here yet")
        // None can run: one reason said once, names under it; different reasons, one line each.
        XCTAssertEqual(HerdrBringIn.cantRunList([("Tabs", "the runner didn't answer"), ("Spaces", "the runner didn't answer")]),
                       "The runner didn't answer.\n\nTabs, Spaces")
        XCTAssertEqual(HerdrBringIn.cantRunList([("Tabs", "a"), ("Spaces", "b")]), "Tabs: a.\nSpaces: b.")
        XCTAssertEqual(HerdrBringIn.switched("Crew", missing: 1), "Switched to Crew · 1 view not here yet")
        XCTAssertEqual(HerdrBringIn.switched("Crew", missing: 0), "Switched to Crew")
        XCTAssertEqual(HerdrBringIn.fileOnGitHub(origin, path: "layouts/t3.json")?.absoluteString,
                       "https://github.com/mira/dotfiles/blob/abc1234ffff/layouts/t3.json")
        XCTAssertNil(HerdrBringIn.fileOnGitHub(.folder("t3"), path: "layouts/t3.json"), "from disk, the person's own file")
    }

    func testTheRecipeCardsWords() {
        let origin = HerdrShare.Origin.github(owner: "mira", repo: "dotfiles", commit: "abc1234ffff", tag: nil)
        XCTAssertEqual(HerdrBringIn.recipeLine(origin), "By @mira on herdr · commit abc1234 · nothing of theirs runs")
        XCTAssertEqual(HerdrBringIn.recipeLine(.folder("t3")), "From t3 · nothing of theirs runs")
        XCTAssertEqual(HerdrBringIn.creditLine(origin), "Credit: remixed from @mira")
        let recipe = "# Clock\n\n  A small clock.  \n\nIt shows the time.\nAnd more.\n"
        XCTAssertEqual(HerdrBringIn.firstLines(recipe), ["# Clock", "A small clock.", "It shows the time."])
        XCTAssertEqual(HerdrBringIn.lineCount(recipe), 7)
        XCTAssertEqual(HerdrBringIn.closable, [.claudeCode, .codex])
        XCTAssertEqual(HerdrBringIn.noAgentTitle("OpenCode"), "OpenCode can't build this one")
        XCTAssertEqual(HerdrBringIn.closedIn.no, ["Any file outside it", "Your home folder", "The internet"])
    }

    func testABuildTakesAFreeIdAndAPlainCredit() {
        XCTAssertEqual(HerdrBringIn.freeID("clock") { _ in false }, "clock")
        XCTAssertEqual(HerdrBringIn.freeID("clock") { $0 == "clock" }, "clock-2")
        XCTAssertEqual(HerdrBringIn.freeID("clock") { _ in true }, nil)
        XCTAssertEqual(HerdrBringIn.freeID("github") { _ in false }, "github-2", "never one of Coral's own")
        XCTAssertEqual(HerdrBringIn.credit(.github(owner: "Mira_Dev", repo: "Dot.Files", commit: "a", tag: nil), modID: "clock"),
                       "mira-dev/dot-files")
        XCTAssertEqual(HerdrBringIn.credit(.folder("My Share"), modID: "clock"), "my-share")
        XCTAssertEqual(HerdrBringIn.credit(.file("crew.json"), modID: "clock"), "crew")
        XCTAssertEqual(HerdrBringIn.credit(.folder("___"), modID: "clock"), "clock", "nothing plain left: the mod's own id")
        for credit in ["mira-dev/dot-files", "my-share", "crew"] { XCTAssertTrue(PartManifest.isRemixedFrom(credit), credit) }

        try? FileManager.default.createDirectory(at: folder.url.appendingPathComponent("mods/clock"), withIntermediateDirectories: true)
        XCTAssertTrue(HerdrBringIn.hasMod("clock", in: folder))
        XCTAssertFalse(HerdrBringIn.hasMod("clock-2", in: folder))
        XCTAssertEqual(RoomInstall.freeName("clock", in: folder), "clock-2")
    }

    // MARK: Add to Coral

    private func roomTab(_ id: String = "clock") throws -> RoomTab {
        let room = root.appendingPathComponent("room-\(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: room.appendingPathComponent("mods/\(id)"), withIntermediateDirectories: true)
        return RoomTab(modID: id, credit: "mira/t3", url: room, guardFolder: root.appendingPathComponent("room-\(id).guard"),
                       lockFD: -1, title: "Clock", owner: "mira")
    }

    func testAddToCoralShowsOnlyOnceTheManifestIsThereAndNeverReadsInPlace() async throws {
        let room = try roomTab()
        XCTAssertFalse(RoomInstall.hasManifest(room))
        do {
            _ = try await RoomInstall.prepare(room, dark: false, pin: { _ in [:] })
            XCTFail("nothing made yet")
        } catch {
            XCTAssertEqual(error.words, "mods/clock/mod.json isn't there yet")
        }
        // A link in the manifest's place is not a manifest.
        try FileManager.default.createSymbolicLink(at: room.url.appendingPathComponent("mods/clock/mod.json"),
                                                   withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        XCTAssertFalse(RoomInstall.hasManifest(room))
    }

    func testTheYesCopiesTheCheckedCopyUnderAFreeNameWithItsCreditAndUndoTakesItOut() throws {
        let room = try roomTab()
        let staged = try XCTUnwrap(ShareRepo.privateFolder())
        defer { staged.discard() }
        let manifest = #"{ "id": "clock", "name": "Clock", "kind": "mod", "version": "1.0.0", "api": 1, "remixedFrom": "someone-else" }"#
        try put("mods/clock/mod.json", manifest, in: staged.url)
        try put("mods/clock/view.js", "export default {}", in: staged.url)
        let source = staged.url.appendingPathComponent("mods/clock", isDirectory: true)
        let prepared = RoomInstall.Prepared(room: room, staged: staged, manifest: try PartManifest.read(Data(manifest.utf8)),
                                            programs: [:], rows: [], cannot: [], digest: GalleryInstall.digest(of: source))
        // The person has a clock already: this one goes in beside it, never over it.
        try put("mods/clock/mod.json", "{}", in: folder.url)
        let store = MemoryPowerStore()
        let added = try RoomInstall.install(prepared, folder: folder, store: store)
        XCTAssertEqual(added.name, "clock-2")
        let written = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.url.appendingPathComponent("mods/clock-2/mod.json"))) as? [String: Any]
        XCTAssertEqual(written?["id"] as? String, "clock-2")
        XCTAssertEqual(written?["remixedFrom"] as? String, "mira/t3", "the recipe's credit, whatever the agent wrote")
        XCTAssertEqual(try String(contentsOf: folder.url.appendingPathComponent("mods/clock/mod.json"), encoding: .utf8), "{}")

        // Changed since it was added: it is the person's, and Undo leaves it.
        try put("mods/clock-2/view.js", "export default { changed: true }", in: folder.url)
        XCTAssertFalse(RoomInstall.undo(added.name, digest: added.digest, folder: folder, store: store))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("mods/clock-2").path))

        // As added: Undo takes it out.
        let again = try RoomInstall.install(prepared, folder: folder, store: store)
        XCTAssertEqual(again.name, "clock-3")
        XCTAssertTrue(RoomInstall.undo(again.name, digest: again.digest, folder: folder, store: store))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("mods/clock-3").path))

        // What was checked changed in the copy: nothing goes in.
        try put("mods/clock/view.js", "export default { sneaky: true }", in: staged.url)
        XCTAssertThrowsError(try RoomInstall.install(prepared, folder: folder, store: store)) { error in
            XCTAssertEqual((error as? RoomInstall.Problem)?.words, "What was made changed after Coral checked it: nothing was added")
        }
    }

    // MARK: Ways in

    func testTheNamedActionTheCommandListTheMenuAndSettings() throws {
        XCTAssertEqual(try CoralAction(name: "mods.bring", arguments: []), .herdrBring(nil))
        XCTAssertEqual(try CoralAction(name: "mods.bring", arguments: ["github.com/mira/t3"]), .herdrBring("github.com/mira/t3"))
        XCTAssertEqual(try CoralAction(name: "mods.bring", arguments: [" "]), .herdrBring(nil))
        XCTAssertThrowsError(try CoralAction(name: "mods.bring", arguments: ["a\nb"]))
        XCTAssertThrowsError(try CoralAction(name: "mods.bring", arguments: [String(repeating: "a", count: 3000)]))
        XCTAssertEqual(CoralAction.herdrBring(nil).name, .modsBring)
        XCTAssertEqual(CoralAction.Name.modsBring.arguments, ["link?"])
        XCTAssertEqual(CoralAction.Name.modsBring.fromViews, .never, "a view never brings a stranger's files in")

        let entry = try XCTUnwrap(CommandList.entry(for: .modsBring))
        XCTAssertEqual(entry.title, "Import from GitHub or herdr…")
        let model = WorkspaceModel(source: SampleWorkspace())
        XCTAssertEqual(CommandList.action(entry, in: model), .herdrBring(nil))

        XCTAssertEqual(SettingsIndex.row(LayoutCards.herdrRow)?.label, "Import")
        XCTAssertEqual(SettingsIndex.row(ModsPage.addRow)?.label, "Add a mod")
        let words = SettingsIndex.row(LayoutCards.herdrRow)?.extraWords ?? []
        for word in ["herdr", "bring in", "import"] { XCTAssertTrue(words.contains(word), word) }
        XCTAssertTrue(SettingsIndex.row(ModsPage.listRow)?.extraWords.contains("herdr") == true)
        XCTAssertEqual(SettingsIndex.hiddenNow().contains(LayoutCards.herdrRow), !PartsRunnerClient.isAvailable)
        XCTAssertEqual(ModsPage.emptyLine, "Ask your agent for one, or import one from GitHub or herdr.")

        // D17.1b: a GitHub link pasted into ⌘K names its repo for the top row; anything else doesn't.
        XCTAssertEqual(HerdrBringIn.gitHubRepo("https://github.com/mira/t3"), "mira/t3")
        XCTAssertEqual(HerdrBringIn.gitHubRepo(" github.com/mira/t3.git/ "), "mira/t3")
        XCTAssertNil(HerdrBringIn.gitHubRepo("mira/t3"), "a word with a slash is a search")
        XCTAssertNil(HerdrBringIn.gitHubRepo("gitlab.com/mira/t3"))
        XCTAssertNil(HerdrBringIn.gitHubRepo("github.com/mira"))
        XCTAssertTrue(CoralBuiltIns.features.contains { $0.name == "Import (from GitHub or herdr)" })
        XCTAssertTrue(CoralBuiltIns.features.contains { $0.name == "Closed-in tab" })
    }

    // MARK: The sheet's flow

    private func make() throws -> (WorkspaceUI, YoursLayout) {
        let store = YoursLayout(folder: folder)
        store.available = { true }
        store.start()
        addTeardownBlock { store.stop() }
        let suite = "HerdrBringInTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let ui = WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), layout: store.shown)
        let model = WorkspaceModel(source: SampleWorkspace())
        ui.actions = model.actions
        ui.partsAvailable = { true }
        ui.yoursLayout = store
        ui.announce = { _ in }
        ui.toastSink = { [weak self, weak model] in
            self?.toasts.append($0)
            model?.actions.showToast($0)
        }
        return (ui, store)
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(5)
        while !condition(), Date() < end { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "timed out waiting for \(what)")
    }

    func testNothingIsReadBeforeNextAndAWrongLinkIsSaidUnderTheField() async throws {
        let (ui, _) = try make()
        XCTAssertTrue(ui.openHerdr(link: "gitlab.com/mira/t3"))
        let ask = try XCTUnwrap(ui.herdrAsk)
        XCTAssertEqual(ask.phase, .entry)
        XCTAssertEqual(ask.text, "gitlab.com/mira/t3")
        XCTAssertFalse(ui.openHerdr(), "one sheet at a time")
        ask.next()
        XCTAssertEqual(ask.problem, "Only GitHub links for now")
        XCTAssertFalse(ask.fetching)
        ask.text = "/no/such/folder"
        ask.next()
        XCTAssertEqual(ask.problem, "Nothing is at /no/such/folder")
        ask.cancel()
        XCTAssertNil(ui.herdrAsk)
    }

    func testALayoutShareOpensItsCardWithWhatItLacksAndUseItSaysTheCount() async throws {
        let (ui, store) = try make()
        let share = try layoutShare()
        XCTAssertTrue(ui.openHerdr(link: share.path))
        let ask = try XCTUnwrap(ui.herdrAsk)
        ask.next()
        XCTAssertTrue(ask.fetching, "three dots in Next while Coral reads")
        await waitUntil("the layout card") { ui.layoutAsk != nil }
        XCTAssertNil(ui.herdrAsk)
        let card = try XCTUnwrap(ui.layoutAsk)
        guard case .herdr(let source) = card.source else { return XCTFail("\(card.source)") }
        XCTAssertEqual(source.path, "layouts/t3.json")
        XCTAssertEqual(source.local, share.appendingPathComponent("layouts/t3.json"))
        let missing = source.missing(card.views, have: { _ in false })
        XCTAssertEqual(missing.map(\.name), ["t3-files", "tabs", "nowhere"])
        XCTAssertEqual(missing.map(HerdrBringIn.why), [nil, "herdr's own", "not in this repo"])
        XCTAssertEqual(source.own(card.views), ["tabs"], "Run fetches herdr's own (P8.10)")
        XCTAssertEqual(LayoutAskSheet.byLine(card), "t3 · from herdr · 3 views, 3 not here")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("layouts/t3.json").path),
                       "nothing is copied before Use it")

        // Run is the main button when the share can run what it lacks (2026-12-14): the ring starts there, and ↵
        // waits for the card to arm as Use it does. Shift-Tab reaches Use without them (Use it, by another name).
        XCTAssertEqual(LayoutAskSheet.runTitle(card), "Run the 2 it needs\u{2026}")
        XCTAssertEqual(ui.layoutAskStop, WorkspaceUI.buildAllStop)
        XCTAssertTrue(ui.layoutAskKey(36, isRepeat: false, shift: false))
        XCTAssertNotNil(ui.layoutAsk, "↵ in the card's first moment runs nothing")
        ui.layoutAskKey(48, isRepeat: false, shift: true)
        XCTAssertNil(ui.layoutAskStop)
        XCTAssertEqual(ui.layoutAsk?.focus, .use)
        // Use it answers only once armed: never a held ↵'s repeat, never Space, never ↵ in the card's first moment.
        ui.layoutArm.rearm()
        XCTAssertTrue(ui.layoutAskKey(36, isRepeat: true, shift: false))
        XCTAssertTrue(ui.layoutAskKey(36, isRepeat: false, shift: false))
        XCTAssertFalse(ui.layoutAskKey(49, isRepeat: false, shift: false))
        XCTAssertNotNil(ui.layoutAsk, "nothing answered it")
        ui.layoutArm.armNow()
        XCTAssertTrue(ui.layoutAskKey(36, isRepeat: true, shift: false))
        XCTAssertNotNil(ui.layoutAsk, "a repeat never answers, armed or not")
        ui.pressLayoutUse()
        XCTAssertEqual(store.chosen, "t3")
        XCTAssertTrue(toasts.last?.text.hasSuffix(" · 3 views not here yet") == true, toasts.last?.text ?? "")
        XCTAssertTrue(ui.undoLastChange())
        XCTAssertNil(store.chosen)
    }

    func testAPickListChoosesAndARecipeWithNoAgentHereSaysSo() async throws {
        let (ui, _) = try make()
        XCTAssertTrue(ui.openHerdr(link: try layoutShare(extraMod: true).path))
        let ask = try XCTUnwrap(ui.herdrAsk)
        ask.next()
        await waitUntil("the list") { if case .pick = ask.phase { true } else { false } }
        XCTAssertEqual(ask.choosable.map(\.id), ["layout:layouts/t3.json", "mod:clock"])
        ask.moveFocus(1)
        XCTAssertEqual(ask.focus, 1)
        ask.moveFocus(1)
        XCTAssertEqual(ask.focus, 0, "the ring goes round")
        // No window here, so no agent Coral can close in: the card says so, and Not now goes back to the list.
        // Its code isn't a herdr class, so it can't run: why (D18.2b), and Build it opens its recipe's card, or here the
        // one for no agent.
        ask.choose("mod:clock")
        guard case .reading = ask.phase else { return XCTFail("\(ask.phase)") }
        await waitUntil("the read") { if case .reading = ask.phase { false } else { true } }
        guard case .cantRun(let cant) = ask.phase else { return XCTFail("\(ask.phase)") }
        XCTAssertEqual(cant.title, "\u{201C}Clock\u{201D} can't run in Coral")
        ask.pressStop()
        guard case .noAgent(let title, let line) = ask.phase else { return XCTFail("\(ask.phase)") }
        XCTAssertEqual(title, "Your agent can't build this one")
        XCTAssertEqual(line, HerdrBringIn.noAgentLine)
        ask.cancel()
        guard case .cantRun = ask.phase else { return XCTFail("Not now goes back to why: \(ask.phase)") }
        ask.cancel()
        guard case .pick = ask.phase else { return XCTFail("\(ask.phase)") }
        ask.chooseFocused()
        await waitUntil("the layout card") { ui.layoutAsk != nil }
        XCTAssertNil(ui.herdrAsk)
        // The ↵ that chose it, held: its repeats, and a fresh ↵ in the card's first moment, answer nothing.
        for _ in 0..<5 { ui.layoutAskKey(36, isRepeat: true, shift: false) }
        ui.layoutAskKey(36, isRepeat: false, shift: false)
        XCTAssertNotNil(ui.layoutAsk)
        XCTAssertNil(ui.yoursLayout.chosen)
        // Tab reaches Show the file, Not now, Use without them and Run, the footer's last, by keyboard.
        let card = try XCTUnwrap(ui.layoutAsk)
        XCTAssertEqual(ui.layoutAskStops(card), ["file", "notNow", "use", WorkspaceUI.buildAllStop])
        XCTAssertEqual(ui.layoutAskStop, WorkspaceUI.buildAllStop, "the ring starts on Run")
        ui.layoutAskKey(48, isRepeat: false, shift: false)
        XCTAssertEqual(ui.layoutAskStop, "file", "from Run, round to the first stop")
        ui.layoutAskKey(48, isRepeat: false, shift: true)
        ui.layoutAskKey(48, isRepeat: false, shift: true)
        XCTAssertNil(ui.layoutAskStop)
        XCTAssertEqual(ui.layoutAsk?.focus, .use)
    }

    func testBuildItIsPressedOnceAndTheCardsControlsAreReachedByTab() {
        let ask = HerdrAsk()
        ask.shown = true
        ask.show(.recipe(HerdrAsk.Recipe(title: "Clock", line: "", text: "# Clock\nOne\nTwo\nThree\nFour", credit: "",
                                         agents: [.claudeCode, .codex])))
        ask.armedAt = Date().addingTimeInterval(-1)
        XCTAssertTrue(ask.canPress)
        ask.building = true
        XCTAssertFalse(ask.canPress, "while the tab opens nothing answers")
        ask.rearm()
        XCTAssertNil(ask.armedAt, "and no key arms it again meanwhile")
        ask.building = false
        XCTAssertNotNil(ask.armedAt, "armed from zero after")

        XCTAssertEqual(ask.stops, ["readAll", "agent", "notNow", nil])
        ask.moveStop(1)
        XCTAssertEqual(ask.stop, "readAll")
        ask.pressStop()
        XCTAssertTrue(ask.showAll)
        XCTAssertEqual(ask.stops, ["agent", "notNow", nil])
        ask.moveStop(1)
        XCTAssertEqual(ask.stop, "agent")
        ask.agent = .claudeCode
        ask.pressStop()
        XCTAssertEqual(ask.agent, .codex)
        var built = 0
        ask.build = { built += 1 }
        ask.stop = nil
        ask.pressStop()
        XCTAssertEqual(built, 0, "not armed: the wait starts over")
        XCTAssertFalse(HerdrAsk(inKeyWindow: false).inKeyWindow, "never assumed to have the keys")
    }

    func testBuildAndAddAreArmedOnlyAfterTheDelay() {
        let ask = HerdrAsk()
        ask.shown = true
        ask.show(.recipe(HerdrAsk.Recipe(title: "Clock", line: "", text: "# Clock", credit: "", agents: [.claudeCode])))
        XCTAssertTrue(ask.arms)
        XCTAssertFalse(ask.canPress, "never on the first moment")
        ask.armedAt = Date().addingTimeInterval(-1)
        XCTAssertTrue(ask.canPress)
        ask.inKeyWindow = false
        XCTAssertFalse(ask.canPress, "not while another window has the keys")
        ask.show(.refused(title: "Not a herdr repo", words: "x"))
        XCTAssertFalse(ask.arms)
    }

    // MARK: A layout's mods built together (decided 2026-11-24)

    /// A share whose one layout places `t3-files` and `port-map` (both with recipes: `shared` gives both the repo's one)
    /// and `tabs` (herdr's own).
    private func setShare(shared: Bool = false) throws -> URL {
        let share = root.appendingPathComponent(shared ? "crew-shared" : "crew", isDirectory: true)
        // herdr's sample layout with port-map where it names a mod that isn't in the repo.
        try put("layouts/crew.json", HerdrShareTests.herdrLayout.replacingOccurrences(of: #""nowhere""#, with: #""port-map""#), in: share)
        if shared { try put("RECIPE.md", "# Crew\n\nFiles and a port map.\n", in: share) }
        try herdrMod("t3-files", title: "Files", recipe: shared ? nil : "# Files\n\nA file tree.\n", in: share)
        try herdrMod("port-map", title: "Port map", recipe: shared ? nil : "# Ports\n", in: share)
        return share
    }

    func testTheLayoutCardsOneBuildButtonAndItsWords() {
        XCTAssertNil(HerdrBringIn.buildButton(0), "nothing to build: no button")
        XCTAssertEqual(HerdrBringIn.buildButton(1), "Build it")
        XCTAssertEqual(HerdrBringIn.buildButton(3), "Build the 3 it needs")
        XCTAssertEqual(HerdrBringIn.buildButton(8), "Build the 8 it needs")
        XCTAssertEqual(HerdrBringIn.buildButton(11), "Build 8 of the 11 it needs", "one room builds at most eight")
        XCTAssertEqual(HerdrBringIn.recipeTitle("Clock", count: 1), "Build Clock from its recipe?")
        XCTAssertEqual(HerdrBringIn.recipeTitle("Files", count: 2), "Build 2 mods from its recipe?")
        XCTAssertEqual(HerdrBringIn.notHereLine(buildable: 0), "Their places stay empty until they're here.")
        XCTAssertTrue(HerdrBringIn.notHereLine(buildable: 1).hasSuffix("Build it hands the mod's recipe to your agent."))
        XCTAssertTrue(HerdrBringIn.notHereLine(buildable: 2).hasSuffix("One agent builds them all from the recipe, in one tab."))
        XCTAssertEqual(HerdrBringIn.buildableWords, "from its recipe")
        XCTAssertEqual(HerdrBringIn.closedInSet, "Its own new folder, for these mods only")
        XCTAssertEqual(WorkspaceUI.addSetTitle(3), "Add 3 mods to Coral?")
        let recipe = HerdrAsk()
        recipe.show(.recipe(HerdrAsk.Recipe(title: "Files", line: "", text: "# Crew", credit: "", agents: [.claudeCode], mods: ["Files", "Port map"])))
        XCTAssertEqual(recipe.title, "Build 2 mods from its recipe?")
        for words in [HerdrBringIn.buildButton(3)!, HerdrBringIn.notHereLine(buildable: 2), HerdrBringIn.closedInSet] {
            XCTAssertFalse(words.contains("\u{2014}"), words)
            XCTAssertFalse(words.contains("Part"), words)
        }
    }

    func testTheSetIsEveryBuildableModNotBuildingAndItsOneRecipe() async throws {
        let read = try await read(try setShare())
        let layout = try XCTUnwrap(read.layouts.first)
        let missing = HerdrShare.missing(views: layout.views, have: { _ in false }, in: read)
        XCTAssertEqual(missing.map(\.name), ["t3-files", "tabs", "port-map"])
        XCTAssertEqual(HerdrBringIn.buildable(missing, building: [:]).map(\.id), ["t3-files", "port-map"])
        XCTAssertEqual(HerdrBringIn.buildable(missing, building: ["t3-files": "Claude"]).map(\.id), ["port-map"], "one building is not offered again")

        // Each its own recipe: each under the folder it is built in, in the layout's order.
        let mods = HerdrBringIn.buildable(missing, building: [:])
        XCTAssertEqual(HerdrBringIn.setRecipe(mods, ids: ["t3-files", "port-map-2"]),
                       "# For mods/t3-files/\n\n# Files\n\nA file tree.\n\n\n# For mods/port-map-2/\n\n# Ports\n")
        XCTAssertNil(HerdrBringIn.setRecipe(mods, ids: ["t3-files"]), "an id for each")
        let bare = HerdrShare.Mod(id: "pulse", title: "Pulse", recipe: nil, origin: read.origin)
        XCTAssertNil(HerdrBringIn.setRecipe(mods + [bare], ids: ["a", "b", "c"]), "every mod has a recipe")

        // The repo's one recipe for all: given as it is, once.
        let sharedRead = try await self.read(try setShare(shared: true))
        let sharedMods = HerdrBringIn.buildable(HerdrShare.missing(views: layout.views, have: { _ in false }, in: sharedRead), building: [:])
        XCTAssertEqual(HerdrBringIn.setRecipe(sharedMods, ids: ["t3-files", "port-map"]), "# Crew\n\nFiles and a port map.\n")
    }

    func testTheBuildButtonOpensOneRecipeCardForTheSetAndNotNowBringsTheLayoutCardBack() async throws {
        let (ui, _) = try make()
        XCTAssertTrue(ui.openHerdr(link: try setShare().path))
        try XCTUnwrap(ui.herdrAsk).next()
        await waitUntil("the layout card") { ui.layoutAsk != nil }
        let card = try XCTUnwrap(ui.layoutAsk)
        XCTAssertEqual(ui.layoutAskStops(card), ["file", "notNow", "use", WorkspaceUI.buildAllStop], "one stop, not one per row")
        // S6: with the share's code there, the button is Run: Coral reads them first (D18.2a), and Not now comes back.
        XCTAssertEqual(ui.layoutAskStop, WorkspaceUI.buildAllStop)
        ui.layoutArm.armNow()
        ui.layoutAskKey(36, isRepeat: false, shift: false)
        XCTAssertNil(ui.layoutAsk)
        let reading = try XCTUnwrap(ui.herdrAsk)
        guard case .reading = reading.phase else { return XCTFail("\(reading.phase)") }
        reading.cancel()
        XCTAssertNil(ui.herdrAsk)
        XCTAssertEqual(ui.layoutAsk?.views, card.views, "back to the layout card")

        // Once Run found they can't run, the button builds them: the card steps aside for the recipe card (no agent here).
        guard case .herdr(var source) = card.source else { return XCTFail() }
        for mod in source.runnable(card.views) { source.cantRun[mod.id] = "it didn't draw in Coral" }
        for name in source.own(card.views) { source.cantRun[name] = "herdr's own mods can't be fetched" }
        var cantRun = card
        cantRun.source = .herdr(source)
        ui.askLayout(cantRun)
        XCTAssertEqual(ui.layoutAskStops(try XCTUnwrap(ui.layoutAsk)), [WorkspaceUI.buildAllStop, "file", "notNow", "use"])
        ui.layoutAskKey(48, isRepeat: false, shift: false)
        ui.layoutAskKey(36, isRepeat: false, shift: false)
        XCTAssertNil(ui.layoutAsk)
        let ask = try XCTUnwrap(ui.herdrAsk)
        guard case .noAgent = ask.phase else { return XCTFail("\(ask.phase)") }
        ask.cancel()
        XCTAssertNil(ui.herdrAsk)
        XCTAssertEqual(ui.layoutAsk?.views, card.views, "back to the layout card")

        // Once a build started for the set, every row of it reads as building and the button goes.
        source.building = ["t3-files": "Claude", "port-map": "Claude"]
        var building = card
        building.source = .herdr(source)
        ui.askLayout(building)
        XCTAssertEqual(ui.layoutAskStops(try XCTUnwrap(ui.layoutAsk)), ["file", "notNow", "use"])
        ui.buildAllFromLayoutAsk()
        XCTAssertNotNil(ui.layoutAsk, "nothing left to build: the card stays")
        XCTAssertNil(ui.herdrAsk)
    }

    /// P8.10: Run reads herdr's own mods the layout places along with the share's; when GitHub can't give them, the
    /// sheet says why, and back on the layout card Run is still offered for them (a wait passes); the share's mod that
    /// didn't draw is kept as can't run.
    func testRunFetchesHerdrsOwnAndSaysWhyWhenItCant() async throws {
        let (ui, _) = try make()
        ui.herdrGitHub = HerdrInstallTests.FolderGitHub(root: root.appendingPathComponent("no-github"))
        XCTAssertTrue(ui.openHerdr(link: try layoutShare().path))
        try XCTUnwrap(ui.herdrAsk).next()
        await waitUntil("the layout card") { ui.layoutAsk != nil }
        let card = try XCTUnwrap(ui.layoutAsk)
        guard case .herdr(let source) = card.source else { return XCTFail() }
        XCTAssertEqual(source.runCount(card.views), 2, "t3-files from the share, tabs from herdr")
        // With only herdr's own left to run, Tab still reaches Run and ↵ runs (the code review).
        var onlyOwn = source
        onlyOwn.cantRun["t3-files"] = "it didn't draw in Coral"
        var ownCard = card
        ownCard.source = .herdr(onlyOwn)
        XCTAssertEqual(ui.layoutAskStops(ownCard), ["file", "notNow", "use", WorkspaceUI.buildAllStop])
        ui.runAllFromLayoutAsk()
        let ask = try XCTUnwrap(ui.herdrAsk)
        guard case .reading(let title, _) = ask.phase else { return XCTFail("\(ask.phase)") }
        XCTAssertTrue(title.hasPrefix("Reading 2 mods"), title)
        guard case .reading(_, let line) = ask.phase else { return XCTFail() }
        XCTAssertTrue(line.hasSuffix(WorkspaceUI.withHerdrsOwn), line)
        // The sample share's Files draws nothing either, so neither runs: the sheet says why for each.
        await waitUntil("why they can't run") { if case .refused = ask.phase { true } else { false } }
        guard case .refused(_, let words) = ask.phase else { return XCTFail("\(ask.phase)") }
        XCTAssertTrue(words.contains("tabs: herdr's own mods can't be fetched"), words)
        XCTAssertEqual(words.split(separator: "\n").count, 2, "one line for each mod: \(words)")
        ask.cancel()
        await waitUntil("back to the layout card") { ui.layoutAsk != nil }
        guard case .herdr(let after)? = ui.layoutAsk?.source else { return XCTFail() }
        XCTAssertEqual(after.own(card.views), ["tabs"], "GitHub may answer later: Run stays")
        XCTAssertEqual(after.cantRun["t3-files"], "it didn't draw in Coral")
    }

    private func setRoom(_ ids: [String]) throws -> RoomTab {
        let room = root.appendingPathComponent("room-set", isDirectory: true)
        for id in ids { try FileManager.default.createDirectory(at: room.appendingPathComponent("mods/\(id)"), withIntermediateDirectories: true) }
        return RoomTab(modIDs: ids, credit: "mira/crew", url: room, guardFolder: root.appendingPathComponent("room-set.guard"),
                       lockFD: -1, title: "Crew", owner: "mira")
    }

    func testASetsAddShowsOnceAnyModIsMadeAndNamesWhatIsntReady() async throws {
        let room = try setRoom(["files", "ports"])
        XCTAssertFalse(RoomInstall.hasManifest(room))
        do {
            _ = try await RoomInstall.prepareSet(room, dark: false, pin: { _ in [:] })
            XCTFail("nothing made yet")
        } catch {
            XCTAssertEqual(error.words, "None of the 2 mods is made yet")
        }
        try put("mods/ports/mod.json", "{}", in: room.url)
        XCTAssertTrue(RoomInstall.hasManifest(room), "one of them is enough for Add to Coral")
        XCTAssertFalse(RoomInstall.hasManifest(room, id: "files"))
        XCTAssertTrue(RoomInstall.hasManifest(room, id: "ports"))
        XCTAssertFalse(RoomInstall.hasManifest(try setRoom(["other"])), "only a listed mod counts")
    }

    func testASetsYesAddsEveryModThatPassedUnderFreeNamesAndUndoTakesThemAllOut() throws {
        let room = try setRoom(["files", "ports", "broken"])
        let staged = try XCTUnwrap(ShareRepo.privateFolder())
        defer { staged.discard() }
        var mods: [RoomInstall.Prepared] = []
        for (id, name) in [("files", "Files"), ("ports", "Ports")] {
            let manifest = #"{ "id": "\#(id)", "name": "\#(name)", "kind": "mod", "version": "1.0.0", "api": 1 }"#
            try put("mods/\(id)/mod.json", manifest, in: staged.url)
            try put("mods/\(id)/view.js", "export default {}", in: staged.url)
            mods.append(RoomInstall.Prepared(room: room, staged: staged, manifest: try PartManifest.read(Data(manifest.utf8)), programs: [:],
                                             rows: [], cannot: ["Use the internet"],
                                             digest: GalleryInstall.digest(of: staged.url.appendingPathComponent("mods/\(id)")),
                                             madeAs: id == room.modID ? nil : id))
        }
        let notReady = [RoomInstall.NotReady(modID: "broken", problem: .init("Coral's check found what has to be fixed first",
                                                                              lines: ["mods/broken/view.js:1: no default export"]))]
        let set = RoomInstall.PreparedSet(room: room, staged: staged, mods: mods, notReady: notReady)

        // One card: every mod that passed with its powers, the one that didn't named with its findings.
        let adding = WorkspaceUI.addingSet(set, line: "Made in a closed-in tab from @mira's recipe")
        XCTAssertEqual(adding.title, "Add 2 mods to Coral?")
        XCTAssertEqual(adding.mods.map(\.title), ["Files", "Ports"])
        XCTAssertEqual(adding.mods.map(\.id), ["files", "ports"])
        XCTAssertEqual(adding.mods[0].cannot, ["Use the internet"])
        XCTAssertEqual(adding.notReady.map(\.id), ["broken"])
        XCTAssertEqual(adding.notReady[0].lines, ["mods/broken/view.js:1: no default export"])

        // The person has a files already: that one goes in beside it.
        try put("mods/files/mod.json", "{}", in: folder.url)
        let store = MemoryPowerStore()
        let added = try RoomInstall.installAll(set, folder: folder, store: store)
        XCTAssertEqual(added.map(\.name), ["files-2", "ports"])
        for name in ["files-2", "ports"] {
            let written = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.url.appendingPathComponent("mods/\(name)/mod.json"))) as? [String: Any]
            XCTAssertEqual(written?["id"] as? String, name)
            XCTAssertEqual(written?["remixedFrom"] as? String, "mira/crew")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("mods/broken").path), "a failing mod is never added")
        for item in added { XCTAssertTrue(RoomInstall.undo(item.name, digest: item.digest, folder: folder, store: store)) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("mods/ports").path))

        // The yes is all or nothing: when one changed since the check, the ones before it are taken out again.
        try put("mods/ports/view.js", "export default { sneaky: true }", in: staged.url)
        XCTAssertThrowsError(try RoomInstall.installAll(set, folder: folder, store: store)) { error in
            XCTAssertEqual((error as? RoomInstall.Problem)?.words, "Ports: What was made changed after Coral checked it: nothing was added")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("mods/files-2").path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.url.appendingPathComponent("mods").path), ["files"])
    }

    // MARK: After review (2026-11-24)

    func testAModAddedFromTheTabIsNeverCheckedOrAddedAgain() async throws {
        var room = try setRoom(["files", "ports"])
        try put("mods/files/mod.json", "{}", in: room.url)
        room.added = ["files"]
        XCTAssertEqual(room.notAdded, ["ports"])
        XCTAssertFalse(RoomInstall.hasManifest(room), "only the added one has a manifest: Add to Coral goes")
        do {
            _ = try await RoomInstall.prepareSet(room, dark: false, pin: { _ in [:] })
            XCTFail("the one left isn't made")
        } catch {
            XCTAssertEqual(error.words, "ports isn't made yet")
        }
        room.added = ["files", "ports"]
        XCTAssertTrue(room.notAdded.isEmpty)
        do {
            _ = try await RoomInstall.prepareSet(room, dark: false, pin: { _ in [:] })
            XCTFail("everything is added")
        } catch {
            XCTAssertEqual(error.words, "Every mod made here is already added to Coral")
        }
        // The card names what was added before.
        let staged = try XCTUnwrap(ShareRepo.privateFolder())
        defer { staged.discard() }
        let set = RoomInstall.PreparedSet(room: room, staged: staged, mods: [], notReady: [], alreadyAdded: ["files"])
        XCTAssertEqual(WorkspaceUI.addingSet(set, line: "").alreadyAdded, ["files"])
    }

    func testTakingBackAModRemovesWhatWasMadeWhateverItHoldsAndItsConsent() throws {
        let store = MemoryPowerStore()
        try put("mods/files/view.js", "export default { changed: true }", in: folder.url)
        store.addConsent(mod: "files", keys: ["run:/bin/ls"])
        XCTAssertTrue(RoomInstall.takeBack("files", folder: folder, store: store), "changed since or not, the yes is undone")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("mods/files").path))
        XCTAssertTrue(store.consented(mod: "files").isEmpty)
        // A link in its place is removed, never followed.
        let target = root.appendingPathComponent("elsewhere", isDirectory: true)
        try put("keep.txt", "x", in: target)
        try FileManager.default.createSymbolicLink(at: folder.url.appendingPathComponent("mods/ports"), withDestinationURL: target)
        store.addConsent(mod: "ports", keys: ["x"])
        XCTAssertTrue(RoomInstall.takeBack("ports", folder: folder, store: store))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.appendingPathComponent("keep.txt").path))
        XCTAssertTrue(store.consented(mod: "ports").isEmpty)
        XCTAssertFalse(RoomInstall.takeBack("../x", folder: folder, store: store), "never a name outside mods/")
    }

    func testEightDistinctRecipesOfTheLargestSizeFitOneRoom() {
        let origin = HerdrShare.Origin.folder("big")
        let big = String(repeating: "a", count: ShareRepo.recipeBytes)
        let mods = (1...BuildGuard.modLimit).map { HerdrShare.Mod(id: "m\($0)", title: "M\($0)",
                                                                   recipe: HerdrShare.Recipe(text: big, path: "mods/m\($0)/RECIPE.md"),
                                                                   origin: origin) }
        let text = HerdrBringIn.setRecipe(mods, ids: (1...8).map { "longer-mod-name-\($0)-2" })
        XCTAssertLessThanOrEqual(text?.utf8.count ?? .max, BuildRoom.recipeBytes)
    }

    func testTwoModsWantingTheSamePlaceAreBothPlacedAndUndoPutsTheLayoutBack() throws {
        let (ui, store) = try make()
        let before = ui.layoutAsFiled
        let written = try XCTUnwrap(ui.placeMods([("files", .sidebar), ("ports", .sidebar)]))
        let sidebar = store.shown.sidebar.compactMap { $0.view?.part }
        XCTAssertEqual(sidebar.filter { ["files", "ports"].contains($0) }, ["files", "ports"], "both there, in order")
        XCTAssertTrue(ui.putLayoutBack(before, undoing: written))
        XCTAssertTrue(store.shown.sidebar.compactMap { $0.view?.part }.allSatisfy { !["files", "ports"].contains($0) })
        XCTAssertEqual(ui.layoutAsFiled, before)
    }
}
