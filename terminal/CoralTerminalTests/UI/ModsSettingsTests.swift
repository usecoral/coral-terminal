import CoralParts
import XCTest
@testable import CoralTerminal

/// Settings › Mods (Figma D3.1, D3.2, D3.5, D3.6): what each row says, and "This week" from the power log.
@MainActor
final class ModsSettingsTests: XCTestCase {
    private func manifest(_ extra: String = "", author: String? = nil) throws -> PartManifest {
        let by = author.map { #", "author": { "name": "\#($0)" }"# } ?? ""
        return try PartManifest.read(Data(#"{ "id": "port-map", "name": "Port map", "kind": "mod", "version": "2.0.0", "api": 1\#(by)\#(extra) }"#.utf8))
    }

    private func gallery(changed: Bool = false, keptOver: String? = nil, before: String? = nil) -> ModEntry.Gallery {
        ModEntry.Gallery(repoID: 42, repo: "dacosta/coral-port-map", owner: "dacosta", version: "v2.0", commit: String(repeating: "9", count: 40),
                         at: Date(), changed: changed, keptOver: keptOver, before: before)
    }

    private func entry(_ manifest: PartManifest?, shown: PartShown? = nil, loaded: Bool = true, isOn: Bool = true, paused: Bool = false,
                       place: String? = "Right pane", gallery: ModEntry.Gallery? = nil, readProblem: String? = nil) -> ModEntry {
        ModsList.entry("port-map", manifest: manifest, readProblem: readProblem, shown: shown, loaded: loaded, isOn: isOn,
                       paused: paused, place: place, gallery: gallery)
    }

    func testARowSaysWhoMadeItItsVersionAndWhereItIs() throws {
        XCTAssertEqual(entry(try manifest()).subtitle.words, "Made here · 2.0.0 · Right pane")
        XCTAssertEqual(entry(try manifest(author: "mira"), place: nil).subtitle.words, "@mira · 2.0.0")
        XCTAssertEqual(entry(try manifest(), isOn: false).subtitle.words, "Made here · 2.0.0 · Right pane · off")
        XCTAssertEqual(entry(try manifest()).letter, "P")
    }

    func testAGalleryRowSaysWhereItCameFromAndWhyUpdatesStopped() throws {
        let plain = entry(try manifest(author: "someone"), gallery: gallery())
        XCTAssertEqual(plain.subtitle.words, "@dacosta · v2.0 · from the gallery · Right pane")
        XCTAssertEqual(plain.detailLine, "@dacosta · v2.0 · from the gallery · Right pane")
        let changed = entry(try manifest(), gallery: gallery(changed: true))
        XCTAssertEqual(changed.subtitle.words, "@dacosta · v2.0 · you changed it, so no updates")
        XCTAssertEqual(changed.subtitle.tone, .plain)
        let kept = entry(try manifest(), gallery: gallery(keptOver: "v2.1"))
        XCTAssertEqual(kept.subtitle.words, "@dacosta · v2.0 kept over v2.1")
        XCTAssertEqual(kept.subtitle.tone, .warning)
    }

    func testWhatIsWrongIsSaidOnlyWhileItIsOn() throws {
        let stopped = entry(try manifest(), shown: PartShown(name: "Port map", problem: .stopped("failed 3 times in a minute")))
        XCTAssertEqual(stopped.subtitle.words, "Stopped · failed 3 times in a minute")
        XCTAssertEqual(stopped.subtitle.tone, .error)
        let lastGood = entry(try manifest(), shown: PartShown(name: "Port map", problem: .edit("view.js:4: x is not defined")))
        XCTAssertEqual(lastGood.subtitle.tone, .warning)
        XCTAssertTrue(lastGood.subtitle.words.hasPrefix("Your last change didn't load"))
        let never = entry(nil, loaded: false, readProblem: "mod.json is missing")
        XCTAssertEqual(never.subtitle.words, "Didn't load · mod.json is missing")
        XCTAssertEqual(never.name, "port-map")
        XCTAssertEqual(entry(try manifest(), paused: true).subtitle.tone, .warning)
        // Off: nothing runs, so nothing is wrong.
        XCTAssertEqual(entry(try manifest(), shown: PartShown(name: "Port map", problem: .stopped("x")), isOn: false).subtitle.tone, .plain)
    }

    func testTheTagsSayWhatItReachesBeyondDrawing() throws {
        let runs = try manifest(#", "powers": { "runs": [{ "argv": ["lsof", "-iTCP"] }, { "argv": ["gh", "pr", "list"] }], "net": ["api.github.com"] }"#)
        XCTAssertEqual(ModsList.badges(runs), ["Runs lsof", "Runs gh", "Internet"])
        XCTAssertEqual(ModsList.badges(try manifest()), [])
    }

    func testCoralsOwnModsAreNotListed() {
        for id in PartFiles.coralsIDs.union(BundledMods.coralsOwn) { XCTAssertFalse(ModsList.isPersons(id), id) }
        XCTAssertTrue(ModsList.isPersons("port-map"))
    }

    func testThisWeekCountsEachKindOfUseAndRefusalsLast() {
        let now = Date()
        func use(_ power: String, _ summary: String, _ outcome: PowerUse.Outcome, ago: TimeInterval = 60, reason: String? = nil) -> PowerUse {
            PowerUse(mod: "port-map", power: power, summary: summary, outcome: outcome, reason: reason, bytes: 0, exitCode: nil,
                     time: now.addingTimeInterval(-ago))
        }
        let lines = ModWeek.lines([
            use("runs", "/usr/sbin/lsof -iTCP -sTCP:LISTEN -P", .ran),
            use("runs", "/usr/sbin/lsof -iTCP -sTCP:LISTEN -P", .ran, ago: 30, reason: "4 more like it"),
            use("opens.links", "https://example.com", .opened),
            use("runs", "lsof", .refused),
            use("runs", "/usr/sbin/lsof -iTCP -sTCP:LISTEN", .ran, ago: 8 * 24 * 3600),
        ], now: now)
        XCTAssertEqual(lines.map(\.label), ["Ran lsof -iTCP -sTCP:LISTEN", "Opened a link", "Refused"])
        XCTAssertEqual(lines.map(\.count), [6, 1, 1])
        XCTAssertEqual(lines.first?.last, now.addingTimeInterval(-30))
        XCTAssertEqual(ModWeek.lines([], now: now).map(\.label), ["Refused"])
    }

    func testTheSwitchIsKeptAndRemovalForgetsIt() {
        ModSwitch.override = []
        defer { ModSwitch.override = nil }
        let manager = PartsManager(folder: ConfigFolder(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                                                        mirrorsToDatabase: false), client: PartsRunnerClient())
        ModSwitch.setOn("port-map", false, manager: manager)
        XCTAssertFalse(ModSwitch.isOn("port-map"))
        ModSwitch.forget("port-map")
        XCTAssertTrue(ModSwitch.isOn("port-map"))
    }
}
