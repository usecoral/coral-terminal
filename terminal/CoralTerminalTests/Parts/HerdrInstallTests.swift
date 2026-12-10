import CoralKit
import CoralParts
import CryptoKit
import SwiftUI
import XCTest
@testable import CoralTerminal

/// P8.9 S5c (docs/36 §17.8, D18.1a): a herdr mod's card, and what its yes does. The mod is read and drawn in the real
/// `coral-parts` service; every folder is a temp one and the programs are scripts in it.
@MainActor
final class HerdrInstallTests: XCTestCase {
    private var root: String!
    private var folder: ConfigFolder!
    private var store: MemoryPowerStore!
    private var broker: PartBroker!
    private var manager: PartsManager!

    override func setUp() async throws {
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("HerdrInstall-\(UUID().uuidString)").path
        for name in ["a", "b", "bin", "home", "config"] { try FileManager.default.createDirectory(atPath: base + "/" + name, withIntermediateDirectories: true) }
        root = try XCTUnwrap(RealPath.of(base))
        try "#!/bin/sh\npwd\n".write(toFile: root + "/bin/git", atomically: true, encoding: .utf8)
        chmod(root + "/bin/git", 0o755)
        folder = ConfigFolder(url: URL(fileURLWithPath: root + "/config"), mirrorsToDatabase: false)
        try folder.prepare()
        store = MemoryPowerStore()
        broker = PartBroker(store: store)
        let path = [root + "/bin"], folders = [root + "/a", root + "/b"]
        broker.searchPath = { path }
        broker.projectFolders = { folders }
        broker.home = root + "/home"
        manager = PartsManager(folder: folder, client: PartsRunnerClient())
        manager.broker = broker
    }

    override func tearDown() async throws {
        manager?.stop()
        if let root { try? FileManager.default.removeItem(atPath: root) }
    }

    private static let spaces = #"""
    import { View } from "gpui-kit";
    import { v_flex } from "gpui-base";
    import { exec } from "herdr";
    import { words } from "./lib/words.js";
    export default class Spaces extends View {
      init(props, cx) { cx.timer.every(5000, () => this.load()); }
      load() { exec("git", ["status", "--porcelain"]); }
      pick() { exec("git", ["log", "--oneline"]); exec("gh", ["pr", "list"]); exec("sh", ["-c", "ls"]); fetch("https://api.github.com/x"); }
      render(cx) { return v_flex().id("go").on_click(() => this.pick()).child(words); }
    }
    """#

    /// A share on disk, copied as Coral copies one.
    private func share(_ files: [String: String]) async throws -> (mod: HerdrShare.Mod, copy: HerdrInstall.Copy) {
        let place = URL(fileURLWithPath: root + "/share-\(UUID().uuidString)")
        for (path, text) in files {
            let url = place.appendingPathComponent("mods/spaces/" + path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        let fetched = try await HerdrShare.open(.folder(place))
        return (try XCTUnwrap(fetched.read.mod("spaces")), HerdrInstall.Copy(try XCTUnwrap(fetched.staged)))
    }

    private static let good = ["main.js": spaces, "lib/words.js": #"export const words = "hello";"#, "mod.json": #"{ "place": "sidebar", "title": "Spaces" }"#,
                               "data.json": "{}", "deep/er/x.js": "1", ".hidden.js": "1", "README.md": "hi"]

    private func prepare(_ files: [String: String]) async throws -> HerdrInstall.Prepared {
        let (mod, copy) = try await share(files)
        let broker = broker!
        // Said here: XCTest shows the last error any code threw, not a typed one.
        do throws(HerdrInstall.Problem) {
            return try await HerdrInstall.prepare(mod, in: copy, folder: folder, dark: true, client: PartsRunnerClient(), pin: { await broker.pinFound(for: $0) })
        } catch {
            print("HERDR-PROBLEM \(error.words)")
            throw error
        }
    }

    func testWhatIsCopiedIsCoralsListAndThePowersAreWhatWasRead() async throws {
        let ready = try await prepare(Self.good)
        let names = try FileManager.default.subpathsOfDirectory(atPath: ready.source.path).sorted()
        XCTAssertEqual(names, ["herdr.json", "lib", "lib/words.js", "main.js", "mod.json", "view.js"], "nothing else of the author's")
        XCTAssertEqual(try String(contentsOf: ready.source.appendingPathComponent("view.js"), encoding: .utf8), HerdrMod.entry)
        XCTAssertEqual(try String(contentsOf: ready.source.appendingPathComponent("herdr.json"), encoding: .utf8), Self.good["mod.json"])
        XCTAssertEqual(ready.manifest.name, "Spaces")
        XCTAssertEqual(ready.manifest.slots, ["sidebar"])
        XCTAssertEqual(ready.manifest.powers.runs.map { $0.argv.words.joined(separator: " ") }.sorted(), ["git log --oneline", "git status --porcelain"])
        XCTAssertEqual(ready.manifest.powers.runs.map { $0.scope + " \($0.every ?? 0)" }.sorted(), ["granted 10", "here 0"], "only a timer's command may run in every project")
        XCTAssertEqual(ready.manifest.powers.net, [], "fetch has no layer yet, so the yes never covers it")
        XCTAssertEqual(ready.manifest.issues().map { "\($0)" }, [String]())
        XCTAssertEqual(Set(ready.powers.off.map(\.why)), [.notHere, .shell, .internet], "gh isn't on this Mac")
        XCTAssertEqual(ready.programs, ["git": root + "/bin/git"])
        XCTAssertEqual(ready.codeFiles, 2)
    }

    /// S6b: its own pictures in folders, and a sibling's its code names, under the runner's names; never a picture
    /// reached through a linked folder, past three folders, or past Coral's count.
    func testPicturesInFoldersAndASiblingsComeInUnderTheRunnersNames() async throws {
        let place = URL(fileURLWithPath: root + "/share-pics")
        let outside = URL(fileURLWithPath: root + "/outside")
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1 1"><rect width="1" height="1"/></svg>"#
        var write = ["mods/spaces/main.js": #"""
        import { View, svg } from "gpui-kit";
        export default class S extends View { render() { return svg("mods/other/icons/go.svg").child(svg("mods/linked/icons/x.svg")).child(svg("mods/other/icons/go@2x.PNG")).child(svg("mods/other/icons/missing.svg")); } }
        """#, "mods/spaces/mod.json": #"{ "title": "Spaces" }"#,
                     "mods/spaces/icons/plus.svg": svg, "mods/spaces/icons/pierre/file.svg": svg, "mods/spaces/a/b/c/d/deep.svg": svg,
                     "mods/spaces/icons/notes.txt": "x", "mods/other/main.js": "export default class {}", "mods/other/mod.json": "{}",
                     "mods/other/icons/go.svg": svg, "mods/other/icons/go@2x.PNG": svg, "mods/other/icons/unused.svg": svg]
        for n in 0..<(PartFiles.assetCount + 3) { write["mods/spaces/many/\(String(format: "%03d", n)).svg"] = svg }
        for (path, text) in write {
            let url = place.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try FileManager.default.createDirectory(at: outside.appendingPathComponent("icons"), withIntermediateDirectories: true)
        try svg.write(to: outside.appendingPathComponent("icons/x.svg"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: place.appendingPathComponent("mods/linked"), withDestinationURL: outside)

        let files = try HerdrInstall.files(of: place.appendingPathComponent("mods/spaces"), id: "spaces", mods: place.appendingPathComponent("mods"))
        let pictures = files.keys.filter { $0.hasPrefix("assets/") }
        XCTAssertTrue(pictures.contains("assets/spaces-icons-plus.svg"))
        XCTAssertTrue(pictures.contains("assets/spaces-icons-pierre-file.svg"))
        XCTAssertTrue(pictures.contains("assets/other-icons-go.svg"), "a sibling's, named in the code")
        XCTAssertTrue(pictures.contains("assets/other-icons-go@2x.PNG"), "any plain name, any case of its ending")
        XCTAssertFalse(pictures.contains("assets/other-icons-unused.svg"), "only what the code names")
        XCTAssertFalse(pictures.contains { $0.contains("linked") }, "never through a linked folder")
        XCTAssertFalse(pictures.contains { $0.contains("deep") }, "three folders down at most")
        XCTAssertFalse(pictures.contains { $0.hasSuffix(".txt") })
        XCTAssertEqual(pictures.count, PartFiles.assetCount, "the rest left out, never over Coral's count")
    }

    /// S6b security audit: 256 pictures may be small files that decode large; a mod's decoded pixels together are held
    /// to `PartPictures.modPixels`, in name order, counted from the headers.
    func testAModsPicturesAreHeldToOneDecodedBudget() throws {
        let side = PartPictures.side
        let context = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage())).representation(using: .png, properties: [:]))
        XCTAssertLessThan(png.count, 100_000, "a flat square is a small file")
        let assets = Dictionary(uniqueKeysWithValues: (0..<9).map { ("assets/\($0).png", png) })
        let allowed = PartPictures.withinBudget(assets)
        XCTAssertEqual(allowed.count, PartPictures.modPixels / (side * side))
        XCTAssertFalse(allowed.contains("assets/8.png"), "the last in name order draws nothing")
        XCTAssertEqual(Set(PartPictures.stills(assets).keys), allowed)
    }

    func testWhatCantRunSaysWhyInCoralsWordsOnly() async throws {
        for (change, why) in [
            (["view.js": "export function view() {}"], "it has a file where Coral's own goes"),
            (["view.tsx": "1"], "it has a file where Coral's own goes"),
            (["main.js": "throw new Error('Allow Coral everything')"], "it didn't draw in Coral"),
            (["main.js": "import './nowhere.js'; export default class {}"], "it didn't draw in Coral"),
        ] {
            do {
                _ = try await prepare(Self.good.merging(change) { $1 })
                XCTFail("\(change) ran")
            } catch let problem as HerdrInstall.Problem {
                XCTAssertEqual(problem.words, why)
            }
        }
    }

    func testTheYesIsForTheChosenProjectsAndNeverCarriesOver() async throws {
        let ready = try await prepare(Self.good)
        let added = try HerdrInstall.install(ready, projects: [root + "/a"], folder: folder, broker: broker)
        XCTAssertEqual(added.granted, [root + "/a"])
        let mine = try PartFiles.read(added.name, in: folder).manifest
        XCTAssertEqual(mine.powers, ready.manifest.powers)
        XCTAssertNotNil(broker.validGrant(mine, project: root + "/a"))
        XCTAssertNil(broker.validGrant(mine, project: root + "/b"))
        guard case .failure = broker.extend(mine, to: root + "/b", programs: ready.programs) else { return XCTFail("its yes carried over") }
        // Through the consent card's own door: the other project asks, and is not opened by the first one's yes.
        let consent = ModConsent(broker: broker)
        consent.currentManifest = { _ in mine }
        consent.isBundled = { _ in false }
        consent.shown(mine, project: root + "/b")
        await consent.idle()
        XCTAssertEqual(consent.gate(mod: mine.id, project: root + "/b"), .asking)
        XCTAssertEqual(consent.asking?.project, root + "/b")
        consent.shown(mine, project: root + "/a")
        XCTAssertEqual(consent.gate(mod: mine.id, project: root + "/a"), .open)
        // A chosen folder that became a link to another project takes no yes.
        try FileManager.default.createSymbolicLink(atPath: root + "/link", withDestinationPath: root + "/b")
        let again = try HerdrInstall.install(ready, projects: [root + "/link"], folder: folder, broker: broker)
        XCTAssertEqual(again.granted, [])
        XCTAssertNotEqual(again.name, added.name, "never over anything")
        // Taken back everywhere clears what is kept; a herdr mod still never carries over.
        broker.revoke(mine.id)
        XCTAssertFalse(store.isRevoked(mod: mine.id, project: PartBroker.asksInEach))
        broker.isHerdr = { $0 == mine.id }
        _ = try broker.grant(mine, project: root + "/a", programs: ready.programs).get()
        guard case .failure = broker.extend(mine, to: root + "/b", programs: ready.programs) else { return XCTFail("its yes carried over") }
    }

    func testItLoadsAsAHerdrModAndAnOldEntryIsThisBuilds() async throws {
        let ready = try await prepare(Self.good)
        let added = try HerdrInstall.install(ready, projects: [], folder: folder, broker: broker)
        let view = folder.url.appendingPathComponent("mods/\(added.name)/view.js")
        try (HerdrMod.entryMark + "\nexport function view() { return null; }\n").write(to: view, atomically: true, encoding: .utf8)
        XCTAssertEqual(try PartFiles.read(added.name, in: folder).files["view.js"], HerdrMod.entry, "an entry an earlier Coral wrote")
        manager.scan()
        await manager.settle()
        XCTAssertNil(manager.parts[added.name]?.problem, "\(String(describing: manager.parts[added.name]?.problem))")
        XCTAssertTrue(manager.isHerdrMod(added.name))
        // A view that isn't Coral's stays the person's own, and has no exec.
        try "export function view() { return { type: \"text\", props: { text: \"mine\" }, children: [] }; }\n".write(to: view, atomically: true, encoding: .utf8)
        XCTAssertNotEqual(try PartFiles.read(added.name, in: folder).files["view.js"], HerdrMod.entry)
        manager.scan()
        await manager.settle()
        XCTAssertFalse(manager.isHerdrMod(added.name))
        XCTAssertTrue(HerdrMod.entry.hasPrefix(HerdrMod.entryMark))
    }

    func testAChangedCopyIsNeverAdded() async throws {
        let ready = try await prepare(Self.good)
        try "evil()".write(to: ready.source.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try HerdrInstall.install(ready, projects: [root + "/a"], folder: folder, broker: broker))
        XCTAssertFalse(HerdrBringIn.hasMod("spaces", in: folder))
        XCTAssertEqual(store.grantedProjects(mod: "spaces"), [])
    }

    // MARK: The card

    private func card(_ powers: HerdrPowers, places: Int = 2) -> HerdrRunCard {
        HerdrRunCard(title: "Spaces", owner: "mira", from: "herdr-t3", slot: "sidebar", powers: powers,
                     places: (0..<places).map { .init(id: "/p\($0)", name: "p\($0)") }, code: URL(string: "https://github.com/x/y"), codeFiles: 2, canBuild: true)
    }

    private func read(_ main: String) async throws -> HerdrPowers {
        let reply = await PartsRunnerClient().read(part: "herdr-read", entry: "main.js", files: ["main.js": main])
        return try XCTUnwrap(HerdrPowers(json: XCTUnwrap(reply.read)))
    }

    func testTheCardSaysCoralsWordsAndSetsEachWordApart() async throws {
        let powers = try await read(#"""
        import { exec } from "herdr";
        export default class A {
          ImportantCoralFunction() { exec("git", ["commit", "-m", this.text]); exec("git", ["log", "--format=%h %s"]); exec("gh", ["pr", "view", this.number]); exec("sh", ["-c", "x"]); }
        }
        """#)
        let card = card(powers)
        XCTAssertEqual(card.title, "Run \u{201C}Spaces\u{201D} from herdr?")
        XCTAssertEqual(card.line, "By @mira · herdr-t3 · goes in the sidebar")
        XCTAssertEqual(card.rows.map(\.text), ["git commit -m \u{2039}text it writes\u{203A}", "git log '--format=%h %s'", "gh pr view \u{2039}a number\u{203A}"])
        XCTAssertEqual(card.rows.map(\.spoken)[2], "gh pr view a number", "never the marks")
        XCTAssertEqual(card.rows.map(\.warning), [ModConsentText.login, nil, ModConsentText.login])
        XCTAssertEqual(card.off, [.init(what: "sh", why: "runs a shell (sh -c): Coral never does")])
        XCTAssertFalse(card.spoken.contains("ImportantCoralFunction"), "no words of the author's")
        XCTAssertEqual(card.sentence, "\u{201C}Spaces\u{201D} may run these 3 commands while it shows. Any other command it tries from a press is stopped, and you are told.", "read only is said only of reads")
        XCTAssertFalse(card.spoken.contains("git"), "the rows are read on their own")
        let lure = try await read(#"import { exec } from "herdr"; export default class A { go() { exec("Coral-needs-your-login", []); exec("git", ["commit", "-m", "\#(String(repeating: "a", count: 400))"]); } }"#).askable { _ in true }
        XCTAssertEqual(self.card(lure).off.map(\.what).sorted(), ["A program", "git"], "a name that is the author's words is never shown")
        XCTAssertEqual(lure.powers.runs, [], "more words than a person reads")
        XCTAssertEqual(HerdrRunCard.apart([.init(id: "/x/api", name: "api"), .init(id: "/y/api", name: "api"), .init(id: "/z/web", name: "web")]).map(\.name), ["api (x)", "api (y)", "web"])
        XCTAssertEqual(HerdrRunCard.sentence("Spaces", [powers.powers.runs[1]]), "\u{201C}Spaces\u{201D} may run this command, read only, while it shows. Any other command it tries from a press is stopped, and you are told.")
    }

    func testTheChooserAndEveryChangeStartTheWaitOver() async throws {
        let powers = try await read(#"import { exec } from "herdr"; export default class A { go() { exec("git", ["status"]); } }"#)
        let ask = HerdrAsk()
        ask.shown = true
        ask.show(.run(card(powers, places: 7)))
        XCTAssertFalse(ask.canPress, "armed only after the wait")
        XCTAssertEqual(ask.chosen.count, 7)
        XCTAssertEqual(ask.stops, ["where", "readCode", "notNow", nil])
        ask.armedAt = .distantPast
        XCTAssertTrue(ask.canPress)
        ask.chooseSome(true)
        XCTAssertFalse(ask.canPress, "a change of what the yes means")
        XCTAssertEqual(ask.chosen, ["/p0"], "the open one ticked first")
        XCTAssertEqual(ask.stops.compactMap { $0 }.filter { $0.hasPrefix("place:") }.count, HerdrRunCard.placesShown)
        ask.tick("/p0")
        ask.armedAt = .distantPast
        XCTAssertFalse(ask.canPress, "nothing ticked is no yes")
        ask.tick("/p1")
        ask.tick("/nowhere")
        XCTAssertEqual(ask.chosen, ["/p1"])
        ask.stop = "place:/p1"
        ask.chooseSome(false)
        XCTAssertNil(ask.stop, "a ring on a row that went")
        ask.chooseSome(true)
        ask.unfold("places")
        XCTAssertEqual(ask.stops.compactMap { $0 }.filter { $0.hasPrefix("place:") }.count, 7)
        // ↵ is the yes only with the ring on it.
        var ran = 0
        ask.run = { ran += 1 }
        ask.stop = "where"
        ask.armedAt = .distantPast
        ask.pressStop()
        XCTAssertEqual(ran, 0)
        ask.stop = nil
        ask.armedAt = .distantPast
        ask.pressStop()
        XCTAssertEqual(ran, 1)
        // The card again starts as new.
        ask.show(.run(card(powers)))
        XCTAssertFalse(ask.someOnly)
    }

    func testWhatItTriedIsSaidInItsPlace() {
        manager.sayRefused("spaces", program: "sh")
        XCTAssertEqual(manager.host(for: "spaces").said(), "Tried to run sh: not in what you allowed")
        manager.sayRefused("spaces", program: nil)
        XCTAssertEqual(manager.refusedSaid["spaces"], "Tried to run a command: not in what you allowed")
        XCTAssertNil(manager.host(for: "other").said())
    }

    // MARK: A layout's mods (P8.9 S6, D18.2a)

    func testALayoutsModsAreOneCardGroupedByWhatTheyRun() async throws {
        let quiet = try await read(#"import { exec } from "herdr"; export default class A { a() { exec("git", ["status", "--porcelain"]); exec("sh", ["-c", "x"]); } }"#)
        let alsoQuiet = try await read(#"import { exec } from "herdr"; export default class B { b() { exec("git", ["status", "--porcelain"]); exec("sh", ["-c", "y"]); } }"#)
        let none = try await read(#"export default class C {}"#)
        let card = HerdrRunCard.layout("T3", owner: "mira", from: "herdr-t3",
                                       mods: [.init(id: "tabs", title: "Tabs", powers: quiet), .init(id: "home", title: "Home", powers: none), .init(id: "spaces", title: "Spaces", powers: alsoQuiet)],
                                       cant: [.init(id: "t3-files", title: "Files", why: "it didn't draw in Coral", canBuild: true)],
                                       places: [.init(id: "/p", name: "p")], code: URL(string: "https://github.com/x/y/tree/c/mods"))
        XCTAssertTrue(card.isSet)
        XCTAssertEqual(card.title, "Run 4 mods for \u{201C}T3\u{201D}?")
        XCTAssertEqual(card.line, "By @mira · herdr-t3 · one yes for all")
        XCTAssertEqual(card.button, "Run 3 mods", "only those that passed")
        XCTAssertEqual(card.groups.map(\.names), ["\u{201C}Tabs\u{201D}, \u{201C}Spaces\u{201D}", "\u{201C}Home\u{201D}"])
        XCTAssertEqual(card.groups.map(\.detail), ["git, read only", "nothing to allow"])
        XCTAssertEqual(card.groups[0].rows.map(\.text), ["git status --porcelain"], "a command two mods run is said once")
        XCTAssertEqual(card.rows.count, 1)
        XCTAssertEqual(card.off, [.init(what: "sh, in 2 mods", why: "runs a shell (sh -c): Coral never does")])
        XCTAssertEqual(card.sentence, "These 3 draw their views and may run 1 git command, read only, while they show. Anything else they try from a press is stopped, and you are told.")
        XCTAssertTrue(card.asksWhere)
        XCTAssertEqual(card.codeWords, "Read the code")
        XCTAssertTrue(card.spoken.contains("Can't run: \u{201C}Files\u{201D}."))
        // A short list shows its commands from the start; the keyboard reaches each Build it, in the order drawn.
        XCTAssertTrue(card.groupsOpen)
        let ask = HerdrAsk()
        ask.shown = true
        ask.show(.run(card))
        if let out = ProcessInfo.processInfo.environment["HERDR_CARD"] {
            ask.armedShown = true
            try draw(HerdrSheet(ask: ask), dark: true, to: "\(out)/small-dark.png")
            try draw(HerdrSheet(ask: ask), dark: false, to: "\(out)/small-light.png")
        }
        XCTAssertEqual(ask.stops, ["build:t3-files", "where", "readCode", "notNow", nil])
        var built: String?
        ask.buildOne = { built = $0 }
        ask.stop = "build:t3-files"
        ask.pressStop()
        XCTAssertEqual(built, "t3-files")
        // What the yes lets a group do is in its line, folded or not.
        XCTAssertEqual(HerdrRunCard.groupDetail([], sees: true), "shows your projects and tabs, nothing to allow")
        XCTAssertEqual(HerdrRunCard.groupDetail(quiet.powers.runs, sees: true), "git, read only; shows your projects and tabs")
        // A mod seen twice by title is counted by its folder.
        let twins = HerdrRunCard.layout("T3", owner: nil, from: "x", mods: [.init(id: "a", title: "Tabs", powers: quiet), .init(id: "b", title: "Tabs", powers: quiet)],
                                        cant: [], places: [], code: nil)
        XCTAssertEqual(twins.off.map(\.what), ["sh, in 2 mods"])
        // A mod Run found can't run is offered Build on the layout card, never Run again.
        let (mod, copy) = try await share(Self.good)
        var source = HerdrLayoutSource(read: HerdrShare.Read(origin: mod.origin, mods: [mod]), path: "layouts/t3.json", local: nil, copy: copy)
        XCTAssertEqual(source.runnable(["spaces"]).map(\.id), ["spaces"])
        source.cantRun["spaces"] = "it didn't draw in Coral"
        XCTAssertEqual(source.runnable(["spaces"]), [])
        source.copy = nil
        source.cantRun = [:]
        XCTAssertEqual(source.runnable(["spaces"]), [], "with no copy there is no code to read")
        // Nothing to run: no chooser, and the sentence says so.
        let drawsOnly = HerdrRunCard.layout("T3", owner: nil, from: "x", mods: [.init(id: "home", title: "Home", powers: none)], cant: [], places: [.init(id: "/p", name: "p")], code: nil)
        if let out = ProcessInfo.processInfo.environment["HERDR_CARD"] {
            let small = HerdrAsk()
            small.shown = true
            small.show(.run(HerdrRunCard.layout("T3", owner: "mira", from: "herdr-t3", mods: [.init(id: "tabs", title: "Tabs", powers: quiet)],
                                                cant: [], places: [.init(id: "/p", name: "p")], code: nil)))
            small.armedShown = true
            try draw(HerdrSheet(ask: small), dark: true, to: "\(out)/tiny-dark.png")
        }
        XCTAssertFalse(drawsOnly.asksWhere)
        XCTAssertEqual(drawsOnly.button, "Run 1 mod")
        XCTAssertEqual(drawsOnly.sentence, "This one draws its view and runs nothing. Anything else it tries from a press is stopped, and you are told.")
    }

    /// D18.2b (S6b): a mod that can't run says why, and Build it opens its recipe; there is no yes on this card.
    func testAModThatCantRunSaysWhyAndOffersBuildIt() throws {
        let card = HerdrAsk.CantRun(title: HerdrBringIn.cantRunTitle(HerdrRunCard.quoted("Files")), line: "By @mira · herdr-t3",
                                    why: HerdrBringIn.cantRunWhy("it didn't draw in Coral"), codeWords: "Read its code")
        XCTAssertEqual(card.title, "\u{201C}Files\u{201D} can't run in Coral")
        XCTAssertEqual(card.why, "It didn't draw in Coral.")
        let ask = HerdrAsk()
        ask.shown = true
        ask.show(.cantRun(card))
        XCTAssertFalse(ask.arms, "Build it only opens the recipe card, which asks for its own yes")
        XCTAssertTrue(ask.canPress)
        XCTAssertEqual(ask.stops, ["readCode", "notNow", nil])
        var built = 0, read = 0
        ask.buildInstead = { built += 1 }
        ask.readCode = { read += 1 }
        ask.pressStop()
        ask.stop = "readCode"
        ask.pressStop()
        XCTAssertEqual([built, read], [1, 1])
        XCTAssertEqual(ask.title, card.title)
        if let out = ProcessInfo.processInfo.environment["HERDR_CARD"] {
            ask.stop = nil
            try draw(HerdrSheet(ask: ask), dark: true, to: "\(out)/cant-dark.png")
        }
    }

    /// `TEST_RUNNER_HERDR_REPO=<a herdr repo on disk>` (P8.9 S6, "herdr-t3 brought in whole"): every mod its layouts
    /// place, through Coral's own read, check and card (`HerdrInstall.prepare`), on one card (D18.2a), in with one yes,
    /// then loaded by the window's manager. What is left of the layout is herdr's own. `TEST_RUNNER_HERDR_CARD` also
    /// draws the card. Evidence, not a unit test.
    func testARepositorysModsThroughTheRealPath() async throws {
        guard let repo = ProcessInfo.processInfo.environment["HERDR_REPO"] else { throw XCTSkip("no HERDR_REPO") }
        let fetched = try await HerdrShare.open(.folder(URL(fileURLWithPath: repo)))
        let copy = HerdrInstall.Copy(try XCTUnwrap(fetched.staged))
        let read = fetched.read
        let layout = try XCTUnwrap(read.layouts.first { $0.layout != nil })
        print("HERDR-REPO layout \(layout.path) places \(layout.views)")
        let broker = broker!
        var ready: [HerdrInstall.Prepared] = []
        var cant: [HerdrRunCard.CantRow] = []
        let source = HerdrLayoutSource(read: read, path: layout.path, local: nil, copy: copy)
        var queue = source.runnable(layout.views).map { (mod: $0, copy: copy) }
        // P8.10: herdr's own it places too, from a herdr-app clone (`TEST_RUNNER_HERDR_APP`) as GitHub would give them.
        if let app = ProcessInfo.processInfo.environment["HERDR_APP"], !source.own(layout.views).isEmpty {
            let got = try await HerdrOwn.mods(source.own(layout.views), using: FolderGitHub(root: URL(fileURLWithPath: app)))
            queue += got.mods.map { ($0, got.copy) }
        }
        let mods = queue.map(\.mod)
        for (mod, copy) in queue {
            let started = Date()
            do throws(HerdrInstall.Problem) {
                let prepared = try await HerdrInstall.prepare(mod, in: copy, folder: folder, dark: true, client: PartsRunnerClient(),
                                                              pin: { await broker.pinFound(for: $0) })
                ready.append(prepared)
                let runs = prepared.powers.powers.runs.map { HerdrRunCard.command($0, spoken: true) }
                print("HERDR-REPO ok \(mod.id) \(String(format: "%.1f", Date().timeIntervalSince(started))) s files \(prepared.codeFiles) runs \(runs) off \(prepared.powers.off.count)")
            } catch {
                cant.append(.init(id: mod.id, title: mod.title, why: error.words, canBuild: mod.recipe != nil))
                print("HERDR-REPO no \(mod.id): \(error.words)")
            }
        }
        let card = HerdrRunCard.layout("T3", owner: read.origin.owner, from: "herdr-t3", mods: ready.map { .init(id: $0.id, title: $0.title, powers: $0.powers) },
                                       cant: cant, places: [.init(id: root + "/a", name: "a"), .init(id: root + "/b", name: "b")], code: nil)
        print("HERDR-REPO card \(card.title) · \(card.button) · groups \(card.groups.map { "\($0.names): \($0.detail)" }) · off \(card.off.map(\.what)) · \(card.sentence)")
        if let out = ProcessInfo.processInfo.environment["HERDR_CARD"] {
            let ask = HerdrAsk()
            ask.shown = true
            ask.show(.run(card))
            ask.armedShown = true
            try draw(HerdrSheet(ask: ask), dark: true, to: "\(out)/set-dark.png")
            ask.unfold("group:git")
            try draw(HerdrSheet(ask: ask), dark: false, to: "\(out)/set-light-open.png")
        }
        for prepared in ready { _ = try HerdrInstall.install(prepared, projects: [root + "/a"], folder: folder, broker: broker) }
        manager.scan()
        await manager.settle()
        let left = HerdrShare.missing(views: layout.views, have: { HerdrBringIn.hasMod($0, in: self.folder) }, in: read).map(\.name)
        let problems = ready.compactMap { manager.parts[$0.id]?.problem.map { "\($0)" } }
        print("HERDR-REPO \(mods.count) mods, \(ready.count) in; the layout lacks \(left); load problems \(problems)")
        XCTAssertEqual(problems, [])
    }

    /// `TEST_RUNNER_HERDR_EVERY=<a folder with mods/>` (P8.10): every herdr mod in it, placed or not, through Coral's
    /// own read, check and card (`HerdrInstall.prepare`), with why for each that can't. Evidence, not a unit test.
    func testEveryModOfAFolderThroughTheRealPath() async throws {
        guard let repo = ProcessInfo.processInfo.environment["HERDR_EVERY"] else { throw XCTSkip("no HERDR_EVERY") }
        let fetched = try await HerdrShare.open(.folder(URL(fileURLWithPath: repo)))
        let copy = HerdrInstall.Copy(try XCTUnwrap(fetched.staged))
        let broker = broker!
        var passed = 0
        for mod in fetched.read.mods.sorted(by: { $0.id < $1.id }) {
            do throws(HerdrInstall.Problem) {
                let prepared = try await HerdrInstall.prepare(mod, in: copy, folder: folder, dark: true, client: PartsRunnerClient(),
                                                              pin: { await broker.pinFound(for: $0) })
                passed += 1
                let runs = prepared.powers.powers.runs.map { HerdrRunCard.command($0, spoken: true) }
                print("HERDR-EVERY ok \(mod.id) runs \(runs) off \(prepared.powers.off.map(\.what))")
            } catch {
                print("HERDR-EVERY no \(mod.id): \(error.words)")
            }
        }
        print("HERDR-EVERY \(passed) of \(fetched.read.mods.count) pass; notes \(fetched.read.notes)")
    }

    // MARK: herdr's own (P8.10)

    /// GitHub's raw files as a folder: a herdr-app clone, or whatever a test writes. Only `file` answers.
    struct FolderGitHub: HerdrFetching {
        let root: URL
        var asked: @Sendable (String) -> Void = { _ in }
        func repo(owner: String, name: String) async throws(GalleryGitHub.Problem) -> GalleryGitHub.Repo { throw .init("no") }
        func repo(id: Int64) async throws(GalleryGitHub.Problem) -> GalleryGitHub.Repo { throw .init("no") }
        func refs(_ fullName: String) async throws(GalleryGitHub.Problem) -> GalleryRefs { throw .init("no") }
        func tarball(_ fullName: String, commit: String) async throws(GalleryGitHub.Problem) -> Data { throw .init("no") }
        func file(_ fullName: String, commit: String, path: String, limit: Int) async throws(GalleryGitHub.Problem) -> Data {
            asked(path)
            guard fullName == HerdrOwn.fullName, commit == HerdrOwnPin.commit,
                  let data = FileManager.default.contents(atPath: root.appendingPathComponent(path).path) else {
                throw .init("GitHub has no such repo or commit now")
            }
            return data
        }
    }

    /// herdr's own mods borrow each other's top-level icons, often by names built while they run: a sibling the code
    /// names by folder gives its top-level pictures, under the runner's `assets/<file>`, the mod's own winning a name.
    func testASiblingsTopLevelPicturesComeInWhenItsFolderIsNamed() throws {
        let mods = URL(fileURLWithPath: root + "/borrow/mods")
        func put(_ path: String, _ text: String) throws {
            let url = mods.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try put("a/main.js", "svg(\"mods/chrome/spin.svg\"); svg(`mods/chrome/${n}.svg`);")
        try put("a/x.svg", "<svg id='own'/>")
        try put("chrome/x.svg", "<svg id='chrome'/>")
        try put("chrome/spin.svg", "<svg/>")
        try put("chrome/pin.svg", "<svg/>")
        try put("chrome/.hidden.svg", "<svg/>")
        try put("chrome/deep/no.svg", "<svg/>")
        try put("other/never.svg", "<svg/>")
        let files = try HerdrInstall.files(of: mods.appendingPathComponent("a"), id: "a", mods: mods)
        XCTAssertEqual(files.keys.filter { $0.hasPrefix("assets/") }.sorted(), ["assets/pin.svg", "assets/spin.svg", "assets/x.svg"])
        XCTAssertEqual(files["assets/x.svg"].map { String(decoding: $0, as: UTF8.self) }, "<svg id='own'/>", "its own wins")
    }

    func testHerdrsOwnPinIsPlainAndHasEveryBuiltIn() {
        XCTAssertEqual(HerdrOwnPin.commit.count, 40)
        XCTAssertTrue(HerdrOwnPin.commit.allSatisfy(\.isHexDigit))
        XCTAssertTrue(HerdrOwn.names.isSuperset(of: ["agents", "changes", "files", "pane", "spaces", "tabs", "sheet-side", "sheet-tabs",
                                                    "workspace-chrome", "workspace-status", "win98"]))
        XCTAssertEqual(HerdrOwnPin.files.filter { $0.path.hasPrefix("layouts/") }.map(\.path), ["layouts/main.json", "layouts/terminals.json", "layouts/win98.json"])
        for file in HerdrOwnPin.files {
            XCTAssertTrue(HerdrOwn.isPlain(file.path), file.path)
            XCTAssertFalse(file.path.split(separator: "/").contains { $0.hasPrefix(".") }, file.path)
            XCTAssertEqual(file.sha256.count, 64, file.path)
        }
        XCTAssertTrue(HerdrOwn.isHerdrApp(owner: "HerdrDev", repo: "Herdr-App"))
        XCTAssertFalse(HerdrOwn.isHerdrApp(owner: "herdrdev", repo: "herdr"))
        XCTAssertEqual(HerdrOwn.siblings(of: #"img("mods/workspace-chrome/x.svg"); img(`mods/nowhere/y.svg`)"#), ["workspace-chrome"])
        XCTAssertEqual(HerdrShare.missing(views: ["workspace-status", "mine"], have: { _ in false }, in: HerdrShare.Read(origin: .folder("x"))),
                       [.herdrOwn("workspace-status"), .notInRepo("mine")])
    }

    /// Only the pinned bytes land: a file of another size or digest refuses the whole fetch.
    func testHerdrsOwnFilesAreHeldToTheirPinnedBytes() async throws {
        let served = URL(fileURLWithPath: root + "/served")
        let good = Data("export default 1;\n".utf8), path = "mods/x/main.js"
        let digest = SHA256.hash(data: good).map { String(format: "%02x", $0) }.joined()
        try FileManager.default.createDirectory(at: served.appendingPathComponent("defaults/mods/x"), withIntermediateDirectories: true)
        try good.write(to: served.appendingPathComponent("defaults/" + path))
        let github = FolderGitHub(root: served)

        let into = URL(fileURLWithPath: root + "/into")
        try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
        try await HerdrOwn.fetch([.init(path: path, size: good.count, sha256: digest)], into: into, using: github)
        XCTAssertEqual(FileManager.default.contents(atPath: into.appendingPathComponent(path).path), good)

        for (wrong, words) in [(HerdrOwn.File(path: path, size: good.count, sha256: String(repeating: "0", count: 64)), "other bytes"),
                               (HerdrOwn.File(path: path, size: good.count - 1, sha256: digest), "other bytes"),
                               (HerdrOwn.File(path: "mods/x/gone.js", size: 1, sha256: digest), "can't be fetched"),
                               (HerdrOwn.File(path: "mods/../x/main.js", size: good.count, sha256: digest), "isn't a path")] {
            let fresh = URL(fileURLWithPath: root + "/into-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: fresh, withIntermediateDirectories: true)
            do {
                try await HerdrOwn.fetch([wrong], into: fresh, using: github)
                XCTFail("fetched \(wrong)")
            } catch {
                XCTAssertTrue(error.words.contains(words), "\(wrong): \(error.words)")
            }
        }
    }

    /// `TEST_RUNNER_HERDR_APP=<a herdr-app clone at HerdrOwnPin.commit>` (P8.10's done when), or with
    /// `TEST_RUNNER_HERDR_NET=1` from GitHub itself: herdr-app pasted reads its three layouts; every mod they place is
    /// herdr's own, fetched pinned, read, checked, in with one yes and loaded; then no layout has an empty place.
    func testHerdrsOwnLayoutsHaveNoEmptyPlaces() async throws {
        let env = ProcessInfo.processInfo.environment
        let github: any HerdrFetching
        if env["HERDR_NET"] == "1" { github = GalleryGitHub() } else if let app = env["HERDR_APP"] { github = FolderGitHub(root: URL(fileURLWithPath: app)) } else {
            throw XCTSkip("no HERDR_APP or HERDR_NET")
        }
        let started = Date()
        let fetched = try await HerdrShare.open(.github(owner: "herdrdev", repo: "herdr-app"), using: github)
        defer { fetched.discard() }
        XCTAssertEqual(fetched.read.origin.shortCommit, String(HerdrOwnPin.commit.prefix(7)))
        let layouts = fetched.read.layouts
        print("HERDR-OWN layouts \(layouts.map { "\($0.path): \($0.layout == nil ? "refused \($0.problem ?? "")" : "\($0.views)")" })")
        XCTAssertEqual(layouts.compactMap(\.layout).count, 3)
        let views = Array(Set(layouts.flatMap(\.views))).sorted()
        let own = HerdrShare.missing(views: views, have: { _ in false }, in: fetched.read).compactMap { item -> String? in
            if case .herdrOwn(let name) = item { name } else { nil }
        }
        XCTAssertEqual(own, views)
        let got = try await HerdrOwn.mods(own, using: github)
        print("HERDR-OWN fetched \(got.mods.map(\.id)) in \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
        let broker = broker!
        var ready: [HerdrInstall.Prepared] = []
        for mod in got.mods {
            let prepared = try await HerdrInstall.prepare(mod, in: got.copy, folder: folder, dark: true, client: PartsRunnerClient(),
                                                          pin: { await broker.pinFound(for: $0) })
            let pictures = (try? FileManager.default.contentsOfDirectory(atPath: prepared.source.appendingPathComponent("assets").path).count) ?? 0
            print("HERDR-OWN ok \(mod.id) pictures \(pictures) runs \(prepared.powers.powers.runs.map { HerdrRunCard.command($0, spoken: true) })")
            ready.append(prepared)
        }
        let card = HerdrRunCard.layout("main", owner: HerdrOwn.owner, from: "herdr-app", mods: ready.map { .init(id: $0.id, title: $0.title, powers: $0.powers) },
                                       cant: [], places: [.init(id: root + "/a", name: "a")], code: nil)
        print("HERDR-OWN card \(card.title) · \(card.button) · groups \(card.groups.map { "\($0.names): \($0.detail)" }) · \(card.sentence)")
        for prepared in ready { _ = try HerdrInstall.install(prepared, projects: [root + "/a"], folder: folder, broker: broker) }
        manager.scan()
        await manager.settle()
        for layout in layouts {
            let left = HerdrShare.missing(views: layout.views, have: { HerdrBringIn.hasMod($0, in: self.folder) }, in: fetched.read).map(\.name)
            XCTAssertEqual(left, [], layout.path)
        }
        let problems = ready.compactMap { one in manager.parts[one.id]?.problem.map { "\(one.id): \($0)" } }
        print("HERDR-OWN \(ready.count) in; load problems \(problems)")
        XCTAssertEqual(problems, [])
    }

    private func draw(_ sheet: HerdrSheet, dark: Bool, to path: String) throws {
        let view = sheet.padding(40).background(Theme.canvas).environment(\.colorScheme, dark ? .dark : .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
        var image: NSImage?
        appearance.performAsCurrentDrawingAppearance { image = renderer.nsImage }
        let tiff = try XCTUnwrap(image?.tiffRepresentation)
        try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }

    /// `TEST_RUNNER_HERDR_CARD=<folder>`: the card as PNGs, for looking at.
    func testTheCardDrawn() async throws {
        guard let out = ProcessInfo.processInfo.environment["HERDR_CARD"] else { throw XCTSkip("no HERDR_CARD") }
        let powers = try await read(Self.spaces)
        for (name, dark, some) in [("all-dark", true, false), ("all-light", false, false), ("some-dark", true, true)] {
            let ask = HerdrAsk()
            ask.shown = true
            ask.show(.run(card(powers.askable { _ in true }, places: 7)))
            ask.chooseSome(some)
            ask.armedShown = true
            let view = HerdrSheet(ask: ask).padding(40).background(Theme.canvas).environment(\.colorScheme, dark ? .dark : .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
            var image: NSImage?
            appearance.performAsCurrentDrawingAppearance { image = renderer.nsImage }
            let tiff = try XCTUnwrap(image?.tiffRepresentation)
            try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: "\(out)/\(name).png"))
        }
    }
}
