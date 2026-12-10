import AppKit
import CoralKit
import CoralParts
import SwiftUI
import XCTest
@testable import CoralTerminal

/// K9 · notices, sound, badge and window title from mods (docs/39 section 11). Every rule on its own, on a fresh
/// `ModNotices` whose macOS poster, sound player, clock, grant and workspace are stood in: no test posts a real
/// notification, plays a sound or reads the person's settings.
@MainActor
final class ModNoticesTests: XCTestCase {
    private var notices: ModNotices!
    private var clock = ContinuousClock.now
    private var posted: [ModNotices.MacNotice] = []
    private var removed: [String] = []
    private var played: [String] = []
    private var lines: [String] = []
    private var active = true
    private var yes: Set<String> = ["core-api"]
    private var events: [(String, String, String, String?)] = []
    private var runs: [(String, [String: JSONValue])] = []
    private var shownViews: [String] = []
    private var forward: [AnyHashable] = []
    private var saved: ModNotices.Muted?
    private var picked = "Submarine"
    private var systemSounds = true
    private var generation = 1
    private var projects: [String: String] = ["pr-board": "core-api", "deploys": "core-api"]
    private var paused: Set<String> = []
    private var names = ["Claude 1", "Refactor sidebar", "core-api", "web-app"]
    private var cards: Set<AnyHashable> = []

    override func setUp() async throws {
        notices = ModNotices()
        clock = .now
        notices.now = { [unowned self] in clock }
        notices.isAppActive = { [unowned self] in active }
        notices.macPoster = { [unowned self] in posted.append($0) }
        notices.macRemover = { [unowned self] in removed += $0 }
        notices.playSound = { [unowned self] in played.append($0) }
        notices.needsYouSound = { [unowned self] in picked }
        notices.systemPlaysSounds = { [unowned self] in systemSounds }
        notices.hasYes = { [unowned self] _, project in project.map { yes.contains($0) } ?? false }
        notices.isOff = { _ in false }
        notices.isPaused = { [unowned self] in paused.contains($0) }
        notices.generation = { [unowned self] _ in generation }
        notices.projectOfCopy = { [unowned self] in projects[$0] }
        notices.projectName = { $0 }
        notices.workspaceNames = { [unowned self] in names }
        notices.cardUp = { [unowned self] in cards.contains($0) }
        notices.log = { [unowned self] _, line in lines.append(line) }
        notices.saveMuted = { [unowned self] in saved = $0 }
        notices.sendEvent = { [unowned self] event, id, copy, project in
            events.append((event, id, copy, project))
            return true
        }
        notices.runAction = { [unowned self] name, args, _, _, _ in
            runs.append((name, args))
            return .done
        }
        notices.showView = { [unowned self] mod, _ in shownViews.append(mod) }
        notices.bringForward = { [unowned self] in forward.append($0) }
        notices.quietRun = { false }
    }

    // MARK: Helpers

    private func manifest(name: String = "PR board", notify: Bool = false) throws -> PartManifest {
        let powers = notify ? #", "powers": { "notify": true }"# : ""
        return try PartManifest.read(Data(#"{ "id": "pr-board", "name": "\#(name)", "kind": "mod", "version": "1.0.0", "api": 1\#(powers) }"#.utf8))
    }

    private func context(window: String? = "w1", project: String? = "core-api", copy: String = "pr-board", mod: String = "pr-board",
                         manifest: PartManifest? = nil) throws -> ModEffectContext {
        ModEffectContext(mod: mod, copy: copy, event: "tick", activation: nil, project: project, window: window.map(AnyHashable.init),
                         manifest: try manifest ?? self.manifest(), stale: false, answer: { _, _ in false })
    }

    private func note(_ title: String, body: String? = nil, level: String? = nil, timeout: Double? = nil, onClick: String? = nil,
                      action: JSONValue = .null) -> ModEffect {
        ModEffect(kind: "notify", args: ["id": .string("n1"), "title": .string(title), "body": body.map(JSONValue.string) ?? .null,
                                         "level": level.map(JSONValue.string) ?? .null, "timeout": timeout.map(JSONValue.number) ?? .null,
                                         "onClick": onClick.map(JSONValue.string) ?? .null, "action": action])
    }

    @discardableResult
    private func post(_ effect: ModEffect, _ context: ModEffectContext? = nil) throws -> ModEffectOutcome {
        notices.notify(effect, try context ?? self.context())
    }

    private func sound(_ name: String, mod: String = "pr-board") throws -> ModEffectOutcome {
        notices.sound(ModEffect(kind: "sound", args: ["name": .string(name)]), try context(copy: mod, mod: mod))
    }

    private func badge(_ text: JSONValue, project: String? = "core-api") throws -> ModEffectOutcome {
        notices.badge(ModEffect(kind: "badge", args: ["text": text]), try context(project: project))
    }

    private let w1 = AnyHashable("w1")

    // MARK: Where and how it shows

    /// In the window of the copy that posted it, never the one in front, named for the mod, with what it said.
    func testANoticeShowsInItsCopysWindowNamedForTheMod() throws {
        XCTAssertEqual(try post(note("CI failed on main", body: "build · 2 checks failed", level: "error"), try context(window: "w2")), .done)
        XCTAssertNil(notices.shown[w1])
        let shown = try XCTUnwrap(notices.shown[AnyHashable("w2")])
        XCTAssertEqual(shown.title, "CI failed on main")
        XCTAssertEqual(shown.body, "build · 2 checks failed")
        XCTAssertEqual(shown.level, .error)
        XCTAssertEqual(shown.fromLine, "from PR board")
        XCTAssertEqual(shown.spoken, "PR board: CI failed on main. build · 2 checks failed")
        XCTAssertEqual(shown.project, "core-api")
        XCTAssertEqual(shown.seconds, ModNotices.usual)
        XCTAssertNil(shown.pill, "no click, no pill")
        XCTAssertEqual(try post(note("x"), try context(window: nil)), .refused("the view is in no window now"))
        paused = ["pr-board"]
        XCTAssertEqual(try post(note("x")), .refused("the mod is paused"))
    }

    /// One line each, hidden characters and pictographs out, capped, secret-looking runs masked; 3 to 10 s.
    func testTextIsPlainCappedAndMasked() throws {
        try post(note("Deploy\u{202E}ed\u{200B} to\nprod 🔴⚠️", body: "token ghp_0123456789abcdefABCDEF0123456789abcd here", timeout: 60_000))
        let shown = try XCTUnwrap(notices.shown[w1])
        XCTAssertEqual(shown.title, "Deployed to prod")
        XCTAssertFalse(shown.body.contains("ghp_0123"), shown.body)
        XCTAssertEqual(shown.seconds, ModNotices.longest)
        let long = String(repeating: "word ", count: 40)
        XCTAssertLessThanOrEqual(ModNotices.clean(long, limit: ModNotices.titleLimit).count, ModNotices.titleLimit)
        XCTAssertTrue(ModNotices.clean(long, limit: ModNotices.titleLimit).hasSuffix("…"))
        XCTAssertEqual(try post(note(" \u{200B}\n 🔐")), .refused("notify takes a title"))
        for pictograph in ["🔴", "⚠️", "🟢", "✅", "⛔", "🔐"] { XCTAssertEqual(ModNotices.clean("a\(pictograph)b", limit: 10), "ab", pictograph) }
        XCTAssertEqual(ModNotices.clean("Сборка #12 · ok", limit: 40), "Сборка #12 · ok", "other scripts stay: the mod's name leads them")
        XCTAssertEqual(ModNotices.mostOnScreen, 30)
    }

    /// Never Coral's words: an ask's or a needs-you stem, spaced out or dressed in other letters; never speaking as
    /// Coral; never opening with an agent's, a tab's or a project's name.
    func testAskStemsCoralAndWorkspaceNamesAreRefused() throws {
        for title in ["Allow", "Claude needs you", "ＡＬＬＯＷ this", "Аllow", "A l l o w", "Deny the run", "PR approved", "Turn on sync",
                      "Grant permission", "Enter your password", "Sign in again", "Login expired", "Waiting on review", "Blocked by CI",
                      "Input required", "Reply to the agent", "Respond now", "N e e d s you"] {
            guard case .refused(let why) = try post(note(title)) else { return XCTFail("\(title) showed") }
            XCTAssertTrue(why.contains("Coral's own asks"), "\(title): \(why)")
        }
        guard case .refused = try post(note("Done", body: "Codex needs you now")) else { return XCTFail("a body is read too") }
        for (title, body) in [("Coral Terminal", ""), ("C0ral Terminal update", ""), ("From C o r a l", ""), ("Coral", ""),
                              ("coral#412 merged", ""), ("Heads up", "Your Coral update is required"), ("Heads up", "coral: restart")] {
            XCTAssertEqual(try post(note(title, body: body)), .refused("a notice never speaks as Coral: it reads as Coral's own"), title + body)
        }
        for title in ["Claude 1 finished", "core-api deployed", "Refactor sidebar done"] {
            XCTAssertEqual(try post(note(title)), .refused("a notice's title never opens with an agent's, a tab's or a project's name: it reads as Coral's alert"), title)
        }
        XCTAssertEqual(try post(note("Build green"), try context(manifest: try manifest(name: "Claude 1"))),
                       .refused("the mod's name is an agent's or a project's: its notices would read as Coral's"))
        XCTAssertNil(notices.shown[w1])
        // Ordinary news passes, and a mod whose name reads as Coral's is "a mod".
        XCTAssertEqual(try post(note("Build green", body: "3 checks ran on web")), .done)
        notices.dismiss(w1)
        try post(note("Deployed"), try context(manifest: try manifest(name: "Coral helper")))
        XCTAssertEqual(notices.shown[w1]?.fromLine, "from a mod")
        XCTAssertEqual(ModNotices.modName("Allow all"), "a mod")
        XCTAssertTrue(CoralLikeness.namesCoral("C 0 R A L"))
        XCTAssertEqual(ModKeyCommands.folded("Reset  layout…"), CoralLikeness.folded("Reset  layout…"), "one fold for both lanes")
    }

    /// Levels and sound names are one list with the guide's (`NoticeNames`).
    func testLevelsAndSoundsAreTheGuidesLists() {
        XCTAssertEqual(ModNotices.Level.allCases.map(\.rawValue), NoticeNames.levels)
        XCTAssertEqual(Set(ModNotices.sounds.keys), Set(NoticeNames.sounds))
        XCTAssertTrue(PartGuide.types().contains(#"playSound(sound: "done" | "success""#))
        XCTAssertEqual(ModNotices.Level("success"), .success)
        XCTAssertEqual(ModNotices.Level("warn"), .warning)
        for other in ["blocked", "needs", "attention", nil, "info"] { XCTAssertEqual(ModNotices.Level(other), .info) }
    }

    // MARK: Rate, bursts, holding and mute

    /// At most 3 a mod a minute, repeats included; past that held back, and the next one says how many.
    func testTheRateHoldsBackAndSaysHowMany() throws {
        for n in 1...3 { try post(note("Check \(n)")) }
        XCTAssertEqual(notices.shown[w1]?.title, "Check 3")
        try post(note("Check 4"))
        try post(note("Check 3"))
        XCTAssertEqual(notices.shown[w1]?.repeats, 1, "a repeat past the rate counts nothing")
        XCTAssertTrue(lines.contains { $0.contains("held back") })
        try post(note("Theirs"), try context(copy: "deploys", mod: "deploys"))
        XCTAssertEqual(notices.shown[w1]?.title, "Theirs", "another mod has its own minute")
        clock += .seconds(61)
        try post(note("Check 6"))
        let shown = try XCTUnwrap(notices.shown[w1])
        XCTAssertEqual(shown.heldBack, 2)
        XCTAssertEqual(shown.fromLine, "from PR board · 2 more held back")
    }

    /// The same words again count on the one showing (×2) and spend the minute as any notice does.
    func testRepeatsCountOnTheOneShowingAndTowardTheRate() throws {
        for _ in 1...3 { try post(note("CI failed", body: "main")) }
        XCTAssertEqual(notices.shown[w1]?.repeats, 3)
        try post(note("Other"))
        XCTAssertEqual(notices.shown[w1]?.title, "CI failed", "three repeats took the minute")
    }

    /// One that comes while the pointer is on the notice waits, and the pointer leaving shows it; one that comes while
    /// a card of Coral's is up waits for the card.
    func testANoticeIsNeverSwappedUnderThePointerOrBesideACard() throws {
        try post(note("First"))
        notices.hold(w1, true)
        try post(note("Second"), try context(copy: "deploys", mod: "deploys"))
        XCTAssertEqual(notices.shown[w1]?.title, "First", "not swapped under the pointer")
        notices.hold(w1, false)
        XCTAssertEqual(notices.shown[w1]?.title, "Second")
        notices.cover(w1, true)
        XCTAssertNil(notices.shown[w1], "a card came up: it steps back")
        cards = [w1]
        try post(note("Third"), try context(copy: "deploys", mod: "deploys"))
        XCTAssertNil(notices.shown[w1])
        cards = []
        notices.cover(w1, false)
        XCTAssertEqual(notices.shown[w1]?.title, "Third")
    }

    /// Muted per mod, notices and sounds apart, kept; muting puts away what shows and takes back macOS's.
    func testAMutedModShowsAndPlaysNothing() throws {
        active = false
        clock += .seconds(1)
        try post(note("One"), try context(manifest: try manifest(notify: true)))
        XCTAssertEqual(posted.count, 1)
        XCTAssertTrue(notices.offersMute("pr-board"))
        XCTAssertFalse(notices.offersMute("deploys"))
        notices.setMuted("pr-board", true)
        XCTAssertNil(notices.shown[w1])
        XCTAssertEqual(removed, posted.map(\.id), "Notification Center's copy is taken back")
        XCTAssertEqual(saved?.notices, ["pr-board"])
        XCTAssertEqual(try post(note("Two")), .done)
        XCTAssertNil(notices.shown[w1])
        XCTAssertTrue(lines.contains("notify was not shown: muted by the person"))
        XCTAssertEqual(try sound("done"), .done)
        XCTAssertEqual(played, ["Glass"], "muting notices leaves sounds")
        notices.setMuted("pr-board", sounds: true, true)
        clock += .seconds(5)
        XCTAssertEqual(try sound("done"), .done)
        XCTAssertEqual(played, ["Glass"])
        XCTAssertEqual(saved, ModNotices.Muted(notices: ["pr-board"], sounds: ["pr-board"]))
    }

    // MARK: A click

    /// The pill says what a click does; it brings the mod's view forward and sends its event; not in the first
    /// half second.
    func testAClickShowsTheViewAndSendsTheModsEvent() throws {
        try post(note("PR #412 merged", onClick: "openPR"))
        XCTAssertEqual(notices.shown[w1]?.pill, "Show PR board")
        notices.clicked(w1)
        XCTAssertTrue(events.isEmpty, "a click in the first half second is not counted")
        XCTAssertNotNil(notices.shown[w1])
        clock += .seconds(1)
        notices.clicked(w1)
        XCTAssertEqual(shownViews, ["pr-board"])
        XCTAssertEqual(events.first?.0, "openPR")
        XCTAssertEqual(events.first?.1, "n1")
        XCTAssertEqual(events.first?.2, "pr-board")
        XCTAssertEqual(events.first?.3, "core-api")
        XCTAssertNil(notices.shown[w1], "a click puts it away")
    }

    /// herdr's `action` runs only what opens, moves and powers nothing, and the pill names it.
    func testANoticesActionNeverOpensMovesOrPowers() throws {
        try post(note("Night", action: .object(["name": .string("look.appearance"), "args": .object(["appearance": .string("dark")])])))
        XCTAssertEqual(notices.shown[w1]?.pill, "Appearance")
        clock += .seconds(1)
        notices.clicked(w1)
        XCTAssertEqual(runs.first?.0, "look.appearance")
        for power in ["command.run", "file.open", "data.refresh", "url.open", "clipboard.write"] {
            XCTAssertEqual(try post(note("x", action: .object(["name": .string(power)]))), .refused("a notice's click runs no power: \(power)"))
        }
        for opening in ["agent.focus", "project.switch", "tab.close", "window.close", "settings.open"] {
            guard case .refused(let why) = try post(note("x", action: .object(["name": .string(opening)]))) else { return XCTFail(opening) }
            XCTAssertTrue(why.hasPrefix("a notice's click never opens or moves anything"), why)
        }
        XCTAssertEqual(try post(note("x", onClick: "tick")), .refused("onClick names one of the mod's events, 1 to 64 characters"))
    }

    /// A notice's click is an activation of its own that reaches no power and opens or moves nothing.
    func testANoticesActivationReachesNoPower() {
        func allowed(_ kind: String, _ args: [String: JSONValue]) -> Set<ModActivation>? { ModActivationRules.allowed(ModEffect(kind: kind, args: args)) }
        XCTAssertFalse(ModActivationRules.opening.contains(.notice))
        XCTAssertFalse(allowed("copy", ["text": .string("x")])?.contains(.notice) ?? true)
        XCTAssertFalse(allowed("file.write", ["in": .string("project")])?.contains(.notice) ?? true)
        XCTAssertFalse(allowed("folder.pick", [:])?.contains(.notice) ?? true)
        XCTAssertFalse(allowed("run", ["name": .string("url.open")])?.contains(.notice) ?? true)
        XCTAssertFalse(allowed("run", ["name": .string("tab.focus")])?.contains(.notice) ?? true)
        XCTAssertTrue(allowed("run", ["name": .string("look.appearance")])?.contains(.notice) ?? false)
        XCTAssertNil(allowed("store.set", ["key": .string("a"), "value": .string("1")]), "its own state needs nothing")
    }

    /// The manager's side: a click goes only to a copy on screen in its project; the window title is Coral's.
    func testTheManagerSendsAClickOnlyToACopyStillThere() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ModNotices-\(UUID().uuidString)")
        let folder = ConfigFolder(url: root.appendingPathComponent("App/Parts", isDirectory: true), mirrorsToDatabase: false)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try folder.prepare()
        let manager = PartsManager(folder: folder, client: PartsRunnerClient())
        defer {
            manager.stop()
            try? FileManager.default.removeItem(at: root)
        }
        XCTAssertFalse(manager.sendNoticeEvent("openPR", id: "n1", to: "pr-board", project: "core-api"))
        XCTAssertEqual(manager.runNoticeAction("look.appearance", args: [:], copy: "pr-board", project: "core-api", window: nil),
                       .refused("the mod that posted it isn't on screen in that project now"))
        let title = ModEffect(kind: "title", args: ["text": .string("Coral Terminal · PR board")])
        XCTAssertEqual(manager.dispatch([title], try context()), [.refused("the window's title stays Coral's")])
    }

    // MARK: macOS

    /// Only with the power, the yes in the copy's project, Coral away; once a minute; the mod's name leads the title;
    /// a click on an old one (a reload since) runs nothing.
    func testMacOSOnlyWithThePowerTheYesAndAway() throws {
        active = false
        try post(note("No power"))
        XCTAssertTrue(posted.isEmpty, "no notify power: the window only")
        let mod = try manifest(notify: true)
        active = true
        try post(note("In front"), try context(manifest: mod))
        XCTAssertTrue(posted.isEmpty, "Coral in front: the window only")
        active = false
        try post(note("Other project"), try context(project: "web-ap", manifest: mod))
        XCTAssertTrue(posted.isEmpty, "a yes in core-api is not one elsewhere")
        clock += .seconds(61)
        try post(note("CI failed on main", body: "2 checks", level: "error", onClick: "openPR"), try context(manifest: mod))
        let sent = try XCTUnwrap(posted.first)
        XCTAssertEqual(sent.title, "PR board: CI failed on main")
        XCTAssertEqual(sent.subtitle, "PR board · core-api")
        XCTAssertEqual(sent.body, "2 checks")
        XCTAssertEqual(sent.thread, "mod.pr-board")
        try post(note("Second"), try context(manifest: mod))
        XCTAssertEqual(posted.count, 1, "once a minute to macOS")
        notices.clickedMac(sent.id)
        XCTAssertEqual(forward, [w1])
        XCTAssertEqual(events.first?.0, "openPR")
        generation = 2
        notices.clickedMac(sent.id)
        XCTAssertEqual(events.count, 1, "a reload since: the old notification runs nothing")
        notices.recheck()
        XCTAssertEqual(removed, [sent.id], "and is taken back")
    }

    /// A quiet Debug run (a dev build started for captures, `QuietRun`): the notice shows in its window, but nothing
    /// goes to Notification Center, no sound plays and nothing is brought forward.
    func testAQuietRunSendsNothingToMacOSAndPlaysNothing() throws {
        notices.quietRun = { true }
        active = false
        let mod = try manifest(notify: true)
        try post(note("CI failed on main"), try context(manifest: mod))
        XCTAssertTrue(posted.isEmpty, "nothing to Notification Center")
        XCTAssertEqual(try sound("done"), .done)
        XCTAssertTrue(played.isEmpty, "no sound")
        XCTAssertTrue(lines.contains { $0.contains("a quiet Debug run") })
        XCTAssertTrue(forward.isEmpty)
    }

    /// The card says what macOS keeps; a notice in the window needs no power.
    func testTheCardSaysNotificationCenterKeepsThem() throws {
        let rows = ModConsentText.rows(try manifest(notify: true), programs: [:])
        let row = try XCTUnwrap(rows.first { $0.id == "notify" })
        XCTAssertEqual(row.text, "Post macOS notifications")
        XCTAssertEqual(row.detail, "Notification Center keeps what they say")
        XCTAssertNil(row.warning)
        XCTAssertFalse(ModConsentText.rows(try manifest(), programs: [:]).contains { $0.id == "notify" })
    }

    /// A notice goes when its copy's project changes or the mod is paused.
    func testANoticeGoesWhenItsProjectChangesOrTheModPauses() throws {
        try post(note("CI failed"))
        projects["pr-board"] = "web-app"
        notices.recheck()
        XCTAssertNil(notices.shown[w1])
        projects["pr-board"] = "core-api"
        try post(note("Again"))
        paused = ["pr-board"]
        notices.recheck()
        XCTAssertNil(notices.shown[w1])
    }

    // MARK: Sound

    /// Coral's set only, never the needs-you sound, quiet when Coral's or macOS's sounds are off, rate-limited per
    /// mod and across mods, not from a paused mod.
    func testSoundsAreCoralsAndRateLimited() throws {
        XCTAssertEqual(try sound("done"), .done)
        XCTAssertEqual(played, ["Glass"])
        XCTAssertEqual(try sound("blocked"), .refused("Coral plays its own sound when an agent needs you"))
        guard case .refused(let why) = try sound("mods/fh-hud/sounds/blip.mp3") else { return XCTFail("a file played") }
        XCTAssertTrue(why.hasPrefix("playSound takes one of Coral's sounds"))
        XCTAssertEqual(try sound("tick"), .refused("one sound every 2 s"))
        clock += .milliseconds(500)
        XCTAssertEqual(try sound("tick", mod: "deploys"), .refused("another mod's sound just played"))
        clock += .seconds(3)
        picked = "Glass"
        XCTAssertEqual(try sound("done"), .done)
        XCTAssertEqual(played.last, "Hero", "the person's needs-you sound is never a mod's")
        for _ in 0..<4 {
            clock += .seconds(3)
            XCTAssertEqual(try sound("pop"), .done)
        }
        clock += .seconds(3)
        XCTAssertEqual(try sound("pop"), .refused("more than \(ModNotices.soundsPerMinute) sounds a minute"))
        for n in 0..<6 {
            clock += .seconds(1)
            _ = try sound("pop", mod: "m\(n)")
        }
        clock += .seconds(1)
        XCTAssertEqual(try sound("pop", mod: "m9"), .refused("more than \(ModNotices.allSoundsPerMinute) sounds a minute from every mod"))
        let count = played.count
        clock += .seconds(61)
        picked = "None"
        XCTAssertEqual(try sound("pop"), .done)
        picked = "Submarine"
        systemSounds = false
        clock += .seconds(3)
        XCTAssertEqual(try sound("pop"), .done)
        XCTAssertEqual(played.count, count, "Coral's sounds off, or macOS's: nothing plays")
        paused = ["pr-board"]
        XCTAssertEqual(try sound("pop"), .refused("the mod is paused"))
    }

    // MARK: Badge

    /// Letters, digits or "+", on the copy's own chip in its project; gone on a reload, a project switch or a pause.
    func testABadgeIsTheCopysInItsProject() throws {
        XCTAssertEqual(try badge(.string("3")), .done)
        XCTAssertEqual(notices.badge(copy: "pr-board", project: "core-api"), "3")
        XCTAssertNil(notices.badge(copy: "pr-board", project: "web-app"), "per project")
        XCTAssertEqual(try badge(.string("99+")), .done)
        for bad in ["12345", "a-b", "!", "3 4"] {
            XCTAssertEqual(try badge(.string(bad)), .refused("a badge is 1 to 4 letters, digits or “+”, as “12” or “99+”"), bad)
        }
        XCTAssertEqual(try badge(.string("Deny")), .refused("a badge reads as one of Coral's own"))
        XCTAssertEqual(notices.badge(copy: "pr-board", project: "core-api"), "99+")
        XCTAssertEqual(try badge(.string("🔴")), .done, "a pictograph alone is nothing: it clears")
        XCTAssertNil(notices.badge(copy: "pr-board", project: "core-api"))
        try badge(.string("7"))
        generation = 2
        notices.recheck()
        XCTAssertNil(notices.badge(copy: "pr-board", project: "core-api"), "a new version starts with none")
        try badge(.string("7"))
        projects["pr-board"] = "web-app"
        notices.recheck()
        XCTAssertNil(notices.badge(copy: "pr-board", project: "core-api"), "the copy moved to another project")
        projects["pr-board"] = "core-api"
        try badge(.string("7"))
        notices.forget("pr-board")
        XCTAssertNil(notices.badge(copy: "pr-board", project: "core-api"))
        paused = ["pr-board"]
        XCTAssertEqual(try badge(.string("1")), .refused("the mod is paused"))
    }

    // MARK: Drawn

    /// The card in Light and Dark, each level, with a pill and repeats: it draws, follows the appearance, and has no
    /// pixel of needs-you's amber in it. With `CORAL_RENDER_DIR` set the PNGs are written there.
    func testTheCardDrawsWithNoNeedsYouLook() throws {
        let folder = ProcessInfo.processInfo.environment["CORAL_RENDER_DIR"]
        for level in ModNotices.Level.allCases {
            var notice = ModNotices.Notice(id: UUID(), modID: "n1", mod: "pr-board", from: "PR board", copy: "pr-board", project: "core-api",
                                           window: w1, generation: 1, title: "CI failed on main", body: "build · 2 checks failed · 4 min",
                                           level: level, seconds: 5, click: .event("openPR"))
            notice.repeats = 3
            notice.heldBack = 2
            var pngs: [Data] = []
            for scheme in [ColorScheme.light, .dark] {
                let view = ModNoticeCard(notice: notice, notices: notices).frame(width: 320).padding(30).background(Theme.canvas)
                    .environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.cgImage)
                XCTAssertGreaterThan(image.height, 100)
                let bitmap = NSBitmapImageRep(cgImage: image)
                XCTAssertEqual(Self.amberPixels(bitmap), 0, "\(level) \(scheme): no needs-you amber")
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                pngs.append(png)
                if let folder { try png.write(to: URL(fileURLWithPath: "\(folder)/notice-\(level)-\(scheme == .dark ? "dark" : "light").png")) }
            }
            XCTAssertNotEqual(pngs[0], pngs[1], "\(level) follows Light and Dark")
        }
    }

    /// Pixels near #FFB224 (needs-you's mark) or #B45309 (its words in Light).
    private static func amberPixels(_ bitmap: NSBitmapImageRep) -> Int {
        var count = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let (r, g, b) = (color.redComponent * 255, color.greenComponent * 255, color.blueComponent * 255)
                for (ar, ag, ab) in [(255.0, 178.0, 36.0), (180.0, 83.0, 9.0)] where abs(r - ar) < 28 && abs(g - ag) < 28 && abs(b - ab) < 28 {
                    count += 1
                }
            }
        }
        return count
    }
}
