import AppKit
import CoralParts
import Darwin
import SwiftUI
import XCTest
@testable import CoralTerminal

/// V1.2 (docs/36 §14): seeing what changed. History's list (`PartHistory.rows`), the History panel's
/// model (Figma H2), its ways in (the toast's History pill, ⌘K, Settings › Mods), the changed bar's marks and Undo
/// (Figma X2), and an old version of a mod drawn read-only (`ModVersion`). Every test has its own temp folder for the
/// Config folder and History beside it, never the person's.
@MainActor
final class SeeChangesTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!
    private var history: PartHistory!
    private var toasts: [Toast] = []

    override func setUp() async throws {
        var template = Array((NSTemporaryDirectory() + "seechanges.XXXXXX").utf8CString)
        let base = try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) })
        root = URL(fileURLWithPath: try XCTUnwrap(RealPath.of(base)))
        folder = ConfigFolder(url: root.appendingPathComponent("App/Config", isDirectory: true), mirrorsToDatabase: false)
        try folder.prepare()
        history = make()
    }

    override func tearDown() async throws {
        history.stop()
        await history.settle()
        try? FileManager.default.removeItem(at: root)
    }

    private func make() -> PartHistory {
        let history = PartHistory(folder: folder, quiet: .milliseconds(300))
        history.launchWait = .seconds(10)
        history.viewName = { $0 }
        let folder = folder!
        history.chooseCoralsOwn = { try? folder.write(LayoutFile.encode(.own(.side)), .layout) }
        return history
    }

    // MARK: Helpers

    private func url(_ path: String) -> URL { folder.url.appendingPathComponent(path) }

    private func put(_ text: String, _ path: String) throws {
        let file = url(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    private func text(_ path: String) -> String? { try? String(contentsOf: url(path), encoding: .utf8) }

    private func mod(_ id: String, name: String = "Clock", view: String = "export const view = () => null;", file: String = "view.js") throws {
        try put(#"{ "id": "\#(id)", "name": "\#(name)", "kind": "mod", "version": "1.0.0", "api": 1 }"#, "mods/\(id)/mod.json")
        try put(view, "mods/\(id)/\(file)")
    }

    private func log() async throws -> [GitStore.Entry] {
        guard let store = history.store else { return [] }
        return try await store.log()
    }

    private func start() async throws {
        history.start()
        for _ in 0..<200 where history.store == nil { try await Task.sleep(for: .milliseconds(10)) }
        await history.settle()
        XCTAssertNotNil(history.store)
    }

    /// Kept now, as the quiet time would: the newest commit.
    private func commit(_ change: () throws -> Void) async throws -> GitStore.Entry {
        try change()
        await history.flush()
        let entries = try await log()
        return try XCTUnwrap(entries.first)
    }

    private func window() throws -> (WorkspaceUI, WorkspaceModel) {
        let suite = "SeeChangesTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let ui = WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), layout: .coral)
        let model = WorkspaceModel(source: SampleWorkspace())
        ui.actions = model.actions
        ui.partsAvailable = { true }
        ui.announce = { _ in }
        ui.toastSink = { [weak self, weak model] in
            self?.toasts.append($0)
            model?.actions.showToast($0)
        }
        ui.history = history
        return (ui, model)
    }

    private func row(_ subject: String = "Kanban added", who: PartHistory.Who = .outside, kind: PartHistory.Kind = .mod,
                     files: Int = 4, parent: String? = "p", date: Date = Date()) -> PartHistory.Row {
        PartHistory.Row(id: UUID().uuidString, subject: subject, who: who, action: .change, of: nil, date: date,
                        changes: GitStore.Changes(modified: (0..<files).map { "mods/kanban/f\($0).js" }), kind: kind,
                        parent: parent, mod: nil)
    }

    private func panel() async -> HistoryPanelModel {
        let panel = HistoryPanelModel(history: history)
        await panel.start()
        return panel
    }

    // MARK: The list

    /// Each row carries who, what, which kind, when and how many files; the first can't be undone.
    func testRowsCarryWhoActionKindDateAndFiles() async throws {
        try mod("clock")
        try await start()
        _ = try await commit { try mod("clock", view: "export const view = () => 1;") }
        _ = try await commit { try put("{}", "themes/sunset.json") }
        _ = try await commit {
            try put("{}", "themes/dawn.json")
            try put(#"{"api":1,"keys":{}}"#, "keys.json")
        }
        let firstEntries = try await log()
        let first = try XCTUnwrap(firstEntries.last)
        let restored = await history.restore(first.id)
        XCTAssertEqual(restored, .success("Back to: Your Coral as it was"))

        let rowsRead = await history.rows()
        let rows = try XCTUnwrap(rowsRead)
        XCTAssertEqual(rows.map(\.subject), ["Back to: Your Coral as it was", "2 things changed", "Theme sunset changed", "Clock changed",
                                             "Your Coral as it was"])
        XCTAssertEqual(rows.map(\.who), [.you, .outside, .outside, .outside, .coral])
        XCTAssertEqual(rows.map(\.action), [.restore, .change, .change, .change, .change])
        XCTAssertEqual(rows.map(\.kind), [.several, .several, .theme, .mod, .coral])
        XCTAssertEqual(rows.map(\.files), [4, 2, 1, 1, 2])
        XCTAssertEqual(rows.first?.of, first.id)
        XCTAssertEqual(rows.map(\.isFirst), [false, false, false, false, true])
        XCTAssertEqual(rows[3].mod, "clock", "a change to one mod alone is drawn")
        XCTAssertNil(rows[1].mod)
        for row in rows { XCTAssertLessThan(abs(row.date.timeIntervalSinceNow), 60) }
        let olderRead = await history.rows(limit: 2, after: rows[1].id)
        let older = try XCTUnwrap(olderRead)
        XCTAssertEqual(older.map(\.subject), ["Theme sunset changed", "Clock changed"], "Show older reads on from a row")
    }

    /// A Restore and an Undo from the panel are one commit each, and the list's tip is it, selected.
    func testARestoreAndAnUndoFromThePanelAreOneCommitEach() async throws {
        try mod("clock")
        try await start()
        _ = try await commit { try mod("clock", view: "export const view = () => 1;") }
        _ = try await commit { try put("{}", "themes/sunset.json") }
        let panel = await panel()
        var said: [Result<String, PartHistory.Refusal>] = []
        panel.say = { said.append($0) }
        XCTAssertEqual(panel.rows.count, 3)
        XCTAssertEqual(panel.selected, panel.tip)

        // The tip, selected: Undo 1 change.
        let tip = try XCTUnwrap(panel.selectedRow)
        XCTAssertEqual(panel.action(for: tip), .undo)
        await panel.run(tip)
        XCTAssertEqual(said.last, .success("Undid: Theme sunset changed"))
        XCTAssertEqual(panel.rows.count, 4, "one commit")
        XCTAssertEqual(panel.rows.first?.subject, "Undid: Theme sunset changed")
        XCTAssertEqual(panel.selected, panel.tip, "the new commit is the tip, selected")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url("themes/sunset.json").path))

        // Another row's Restore.
        let first = try XCTUnwrap(panel.rows.last)
        XCTAssertEqual(panel.action(for: first), .restore)
        await panel.run(first)
        XCTAssertEqual(panel.rows.count, 5)
        XCTAssertEqual(panel.rows.first?.subject, "Back to: Your Coral as it was")
        XCTAssertEqual(text("mods/clock/view.js"), "export const view = () => null;")
        XCTAssertEqual(panel.rows.first?.action, .restore)
        XCTAssertEqual(panel.selected, panel.tip)

        // Live: a commit kept while it shows reloads the list.
        _ = try await commit { try put("{}", "themes/dusk.json") }
        for _ in 0..<100 where panel.rows.count < 6 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(panel.rows.first?.subject, "Theme dusk changed")
        panel.stop()
    }

    /// History not running: the panel says so, with no list and no buttons.
    func testThePanelSaysWhenHistoryIsntRunning() async {
        let off = HistoryPanelModel(history: nil)
        await off.start()
        XCTAssertTrue(off.isOff)
        XCTAssertTrue(off.rows.isEmpty)
        let notStarted = HistoryPanelModel(history: history)
        await notStarted.start()
        XCTAssertTrue(notStarted.isOff)
    }

    // MARK: The panel's words

    func testRowWordsForEachKindAndWho() {
        XCTAssertEqual(PartHistory.Kind.allCases.map(HistoryPanelModel.letter), ["L", "M", "T", "B", "F", "K", "C", "·"])
        XCTAssertEqual(PartHistory.Kind.allCases.map(HistoryPanelModel.kindWord),
                       ["Layout", "A mod", "Theme", "Background", "Font", "Keys", "Coral", "Several"])
        XCTAssertEqual(HistoryPanelModel.subtitle(row()), "A mod · changed outside Coral · 4 files")
        XCTAssertEqual(HistoryPanelModel.subtitle(row(who: .you, kind: .layout, files: 1)), "Layout · you · 1 file")
        XCTAssertEqual(HistoryPanelModel.subtitle(row("Back to Coral's default", who: .coral, kind: .coral, files: 3)), "Coral · Coral · 3 files")
        XCTAssertEqual(HistoryPanelModel.subtitle(row("Your Coral as it was", who: .coral, kind: .coral, parent: nil)),
                       "Kept by Coral the first time it ran")
        let changes = GitStore.Changes(added: ["mods/clock/view.js"], modified: ["layouts/mine.json"])
        XCTAssertEqual(PartHistory.kind(of: changes, who: .outside), .several)
        XCTAssertEqual(PartHistory.kind(of: GitStore.Changes(modified: ["layout.json", "layouts/mine.json"]), who: .you), .layout)
        XCTAssertEqual(PartHistory.kind(of: GitStore.Changes(modified: ["keys.json"]), who: .outside), .keys)
        XCTAssertEqual(PartHistory.kind(of: GitStore.Changes(modified: ["fonts/a.ttf"]), who: .outside), .font)
        XCTAssertEqual(PartHistory.kind(of: GitStore.Changes(modified: ["backgrounds/a.png"]), who: .outside), .background)
        XCTAssertEqual(PartHistory.kind(of: changes, who: .coral), .coral)
        XCTAssertEqual(PartHistory.onlyMod(GitStore.Changes(added: ["mods/clock.previous/view.js"], deleted: ["mods/clock/view.js"])), "clock")
        XCTAssertNil(PartHistory.onlyMod(changes))
    }

    func testTimeWordsTodayYesterdayAndOlder() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Jerusalem"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 18, hour: 14, minute: 0)))
        let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 18, hour: 10, minute: 31)))
        let yesterday = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 17, hour: 23, minute: 59)))
        let older = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 14, hour: 9, minute: 0)))
        let british = Locale(identifier: "en_GB")
        XCTAssertEqual(HistoryPanelModel.timeWords(today, now: now, calendar: calendar, locale: british), "10:31")
        XCTAssertEqual(HistoryPanelModel.timeWords(yesterday, now: now, calendar: calendar, locale: british), "Yesterday")
        XCTAssertEqual(HistoryPanelModel.timeWords(older, now: now, calendar: calendar, locale: Locale(identifier: "en_US")), "Nov 14")
        let american = HistoryPanelModel.timeWords(today, now: now, calendar: calendar, locale: Locale(identifier: "en_US"))
        XCTAssertTrue(american.hasPrefix("10:31"), "12 hours where the Mac's locale says so: \(american)")
    }

    func testTheSelectedRowsButtonWords() {
        let middle = row(), first = row("Your Coral as it was", who: .coral, kind: .coral, parent: nil)
        XCTAssertEqual(HistoryPanelModel.buttonWords(middle, selected: true, isTip: false), "Undo 1 change")
        XCTAssertEqual(HistoryPanelModel.buttonWords(middle, selected: false, isTip: false), "Restore")
        XCTAssertEqual(HistoryPanelModel.buttonWords(first, selected: true, isTip: false), "Restore", "the first can't be undone")
        XCTAssertEqual(HistoryPanelModel.buttonWords(first, selected: false, isTip: false), "Restore")
        XCTAssertNil(HistoryPanelModel.buttonWords(middle, selected: false, isTip: true), "the tip shows Now")
        XCTAssertEqual(HistoryPanelModel.buttonWords(middle, selected: true, isTip: true), "Undo 1 change")
        let spoken = HistoryPanelModel.spoken(middle, selected: true, isTip: false, now: middle.date, calendar: .current, locale: Locale(identifier: "en_GB"))
        XCTAssertTrue(spoken.hasPrefix("Kanban added, a mod, changed outside Coral, 4 files, "), spoken)
    }

    func testKeysMoveRunAndClose() async throws {
        try mod("clock")
        try await start()
        _ = try await commit { try mod("clock", view: "export const view = () => 1;") }
        _ = try await commit { try put("{}", "themes/sunset.json") }
        let panel = await panel()
        var closed = false, heard: [String] = []
        panel.close = { closed = true }
        panel.announce = { heard.append($0) }
        XCTAssertEqual(panel.selected, panel.rows[0].id)
        panel.key(.down)
        XCTAssertEqual(panel.selected, panel.rows[1].id)
        panel.key(.down)
        panel.key(.down)
        XCTAssertEqual(panel.selected, panel.rows[2].id, "stops at the end")
        panel.key(.up)
        XCTAssertEqual(panel.selected, panel.rows[1].id)
        XCTAssertTrue(heard.last?.hasPrefix("Clock changed") == true)
        for _ in 0..<100 where panel.boxes?.after == .loading { try await Task.sleep(for: .milliseconds(20)) }
        panel.key(.space)
        XCTAssertTrue(heard.last?.hasPrefix("Before: ") == true, heard.last ?? "")
        XCTAssertTrue(heard.last?.contains("After: ") == true)

        panel.key(.enter)
        for _ in 0..<100 where panel.rows.count < 4 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(panel.rows.first?.subject, "Undid: Clock changed", "Return runs the selected row's button")
        panel.key(.escape)
        XCTAssertTrue(closed)
        panel.stop()
    }

    func testBeforeAndAfterFallBackToTheFiles() async throws {
        XCTAssertEqual(HistoryPanelModel.short("mods/kanban/view.tsx"), "kanban/view.tsx")
        XCTAssertEqual(HistoryPanelModel.fileWords("mods/kanban/view.tsx", data: Data("a\nb\n".utf8), size: nil), "kanban/view.tsx · 2 lines")
        XCTAssertEqual(HistoryPanelModel.fileWords("keys.json", data: Data("{}".utf8), size: nil), "keys.json · 1 line")
        XCTAssertEqual(HistoryPanelModel.fileWords("backgrounds/sea.png", data: Data([0xFF, 0xFE, 0xFD]), size: 3), "backgrounds/sea.png · 3 bytes")
        XCTAssertEqual(HistoryPanelModel.fileWords("backgrounds/big.png", data: nil, size: 12 * 1024), "backgrounds/big.png · 12 KB",
                       "too large to read: its size")
        XCTAssertEqual(HistoryPanelModel.fileWords("mods/a/b.js", gone: "not there"), "a/b.js · not there")
        XCTAssertEqual(HistoryPanelModel.short("mods/x/\n\t"), "a file", "a name that can't be said")
        XCTAssertEqual(HistoryPanelModel.short("mods/x/" + String(repeating: "a", count: 90) + ".js").count, "x/".count + 30)
        XCTAssertEqual(PartHistory.plainName("mods/x/\u{7}"), "a file")

        try await start()
        let entry = try await commit {
            try put("one\ntwo\nthree", "themes/a.json")
            for name in ["b", "c", "d", "e"] { try put("{}", "themes/\(name).json") }
        }
        _ = try await commit {
            try put("one", "themes/a.json")
            try FileManager.default.removeItem(at: url("themes/b.json"))
        }
        let rowsRead = await history.rows()
        let rows = try XCTUnwrap(rowsRead)
        let store = try XCTUnwrap(history.store)
        let added = try XCTUnwrap(rows.first { $0.id == entry.id })
        let sides = await HistoryPanelModel.fileSides(added, store: store)
        XCTAssertEqual(sides.before, .files(["themes/a.json · not there", "themes/b.json · not there", "themes/c.json · not there",
                                             "themes/d.json · not there"], more: 1))
        XCTAssertEqual(sides.after, .files(["themes/a.json · 3 lines", "themes/b.json · 1 line", "themes/c.json · 1 line",
                                            "themes/d.json · 1 line"], more: 1))
        let changed = await HistoryPanelModel.fileSides(rows[0], store: store)
        XCTAssertEqual(changed.before, .files(["themes/a.json · 3 lines", "themes/b.json · 1 line"], more: 0))
        XCTAssertEqual(changed.after, .files(["themes/a.json · 1 line", "themes/b.json · removed"], more: 0))
    }

    // MARK: The changed bar's marks

    /// A mod's mark: set at the commit before the first change from outside, unmoved by the second, gone with Keep;
    /// kept in a file beside History, across a new History on the same folder; N counts the changes since.
    func testAModIsMarkedOnItsFirstOutsideChangeAndKeepClearsIt() async throws {
        try mod("clock")
        try await start()
        let keptEntries = try await log()
        let kept = try XCTUnwrap(keptEntries.first)
        _ = try await commit { try mod("clock", view: "export const view = () => 1;") }
        XCTAssertEqual(history.baseline(of: "clock"), kept.id)
        _ = try await commit { try mod("clock", view: "export const view = () => 2;") }
        XCTAssertEqual(history.baseline(of: "clock"), kept.id, "however many saves the agent makes")
        let count = await history.changesSinceBaseline(of: "clock")
        XCTAssertEqual(count, 2)

        // Kept beside History, 0600, never in the Config folder.
        let file = root.appendingPathComponent("App/\(HistoryBaselines.fileName)")
        var info = stat()
        XCTAssertEqual(lstat(file.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        history.stop()
        await history.settle()
        history = make()
        XCTAssertEqual(history.baseline(of: "clock"), kept.id, "read again by a new History")
        try await start()
        XCTAssertEqual(history.baseline(of: "clock"), kept.id, "its commit is known")

        history.keep("clock")
        XCTAssertNil(history.baseline(of: "clock"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(text("mods/clock/view.js"), "export const view = () => 2;", "Keep commits nothing and changes nothing")

        // The person's own change sets no mark.
        HistoryOwnWrites.wrote(folder, "mods/clock/view.js", data: Data("export const view = () => 3;".utf8))
        _ = try await commit { try mod("clock", view: "export const view = () => 3;") }
        XCTAssertNil(history.baseline(of: "clock"))
    }

    func testAMarkOfAnUnknownCommitIsDropped() async throws {
        try mod("clock")
        let file = root.appendingPathComponent("App/\(HistoryBaselines.fileName)")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"clock":"\#(String(repeating: "a", count: 40))","../x":"\#(String(repeating: "b", count: 40))"}"#.utf8).write(to: file)
        history = make()
        XCTAssertEqual(history.baselines.all.keys.sorted(), ["clock"], "only a mod's id")
        try await start()
        for _ in 0..<100 where history.baseline(of: "clock") != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(history.baseline(of: "clock"), "History holds no such commit")
    }

    /// The bar's Undo: one commit putting the mod's files back as they were kept, `Action: restore`, `Of:` it, who
    /// you; the mark goes. Other files stay.
    func testTheBarsUndoPutsTheModBackAsItWasKept() async throws {
        try mod("clock")
        try put("lib", "mods/clock/lib/a.js")
        try await start()
        let keptEntries = try await log()
        let kept = try XCTUnwrap(keptEntries.first)
        _ = try await commit {
            try mod("clock", view: "export const view = () => 1;")
            try put("new", "mods/clock/new.js")
        }
        _ = try await commit { try FileManager.default.removeItem(at: url("mods/clock/lib")) }
        try put("{}", "themes/sunset.json")

        let result = await history.putBackMod("clock", to: kept.id)
        XCTAssertEqual(result, .success("Clock put back as you kept it"))
        XCTAssertEqual(text("mods/clock/view.js"), "export const view = () => null;")
        XCTAssertEqual(text("mods/clock/lib/a.js"), "lib")
        XCTAssertNil(text("mods/clock/new.js"))
        XCTAssertEqual(text("themes/sunset.json"), "{}", "nothing outside the mod changes")
        XCTAssertNil(history.baseline(of: "clock"))
        let entries = try await log()
        XCTAssertEqual(entries.first?.subject, "Clock put back as you kept it")
        XCTAssertEqual(entries.first?.trailers["Action"], "restore")
        XCTAssertEqual(entries.first?.trailers["Of"], kept.id)
        XCTAssertEqual(entries.first?.trailers["Who"], "you")
        XCTAssertEqual(entries[1].subject, "Theme sunset changed", "what changed first is kept first")
    }

    /// A Restore or Undo from History that leaves the mod as it was kept clears the mark; so does removing it.
    func testAnUndoBackToTheKeptVersionClearsTheMarkAndARemovalKeepsIt() async throws {
        try mod("clock")
        try mod("meter", name: "Meter")
        try await start()
        let changed = try await commit { try mod("clock", view: "export const view = () => 1;") }
        XCTAssertNotNil(history.baseline(of: "clock"))
        let undone = await history.undo(changed.id)
        XCTAssertEqual(undone, .success("Undid: Clock changed"))
        XCTAssertNil(history.baseline(of: "clock"), "its files are as they were kept")

        _ = try await commit { try mod("meter", name: "Meter", view: "export const view = () => 1;") }
        XCTAssertNotNil(history.baseline(of: "meter"))
        let meterMark = history.baseline(of: "meter")
        _ = try await commit { try FileManager.default.removeItem(at: url("mods/meter")) }
        XCTAssertEqual(history.baseline(of: "meter"), meterMark, "a mod that vanishes keeps its mark")
    }

    /// An agent deletes a mod, then adds a hostile one under its id: the mark stays at the version kept, Before draws
    /// that version's files and the bar's Undo puts them back.
    func testADeleteThenAReAddKeepsTheKeptVersion() async throws {
        try mod("clock", view: "export const view = () => 'kept';")
        try await start()
        let keptEntries = try await log()
        let kept = try XCTUnwrap(keptEntries.first)
        _ = try await commit { try mod("clock", view: "export const view = () => 'edit';") }
        XCTAssertEqual(history.baseline(of: "clock"), kept.id)
        _ = try await commit { try FileManager.default.removeItem(at: url("mods/clock")) }
        XCTAssertEqual(history.baseline(of: "clock"), kept.id)
        _ = try await commit { try mod("clock", name: "Clock", view: "export const view = () => 'hostile';") }
        XCTAssertEqual(history.baseline(of: "clock"), kept.id, "the re-add doesn't move it")
        let store = try XCTUnwrap(history.store)
        let before = try await store.files(under: "mods/clock", at: kept.id)
        XCTAssertEqual(before["view.js"].map { String(decoding: $0, as: UTF8.self) }, "export const view = () => 'kept';")
        let result = await history.putBackMod("clock", to: kept.id)
        XCTAssertEqual(result, .success("Clock put back as you kept it"))
        XCTAssertEqual(text("mods/clock/view.js"), "export const view = () => 'kept';")
        XCTAssertNil(history.baseline(of: "clock"))
    }

    /// What an older version was read from is gone once History starts.
    func testTheScratchFolderGoesAtLaunch() async throws {
        let left = ModVersion.scratch(beside: folder).appendingPathComponent("old/Config")
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
        try await start()
        for _ in 0..<100 where FileManager.default.fileExists(atPath: left.path) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: ModVersion.scratch(beside: folder).path))
    }

    /// Marks: only a mod's id whose folder is there, at most 64 (the old ones kept), a bad or oversized file keeps
    /// every good entry, and History's own start over at its cap clears them.
    func testMarksAreCappedReadLooselyAndClearedByAStartOver() async throws {
        let marks = HistoryBaselines(url: root.appendingPathComponent("marks.json"))
        let version = String(repeating: "c", count: 40)
        for n in 0..<70 { marks.set(String(format: "m%02d", n), version) }
        XCTAssertEqual(marks.all.count, HistoryBaselines.cap)
        XCTAssertNotNil(marks.all["m00"], "the old ones stay")
        XCTAssertNil(marks.all["m69"], "past the cap no new one")
        marks.set("../x", version)
        XCTAssertNil(marks.all["../x"])

        let file = root.appendingPathComponent("loose.json")
        let good = (0..<3).map { #""g\#($0)":"\#(version)""# }.joined(separator: ",")
        let junk = String(repeating: "x", count: 70 * 1024)
        try Data((#"{"bad":"nope",\#(good),"broken":"# + junk).utf8).write(to: file)
        XCTAssertEqual(HistoryBaselines.read(file).keys.sorted(), ["g0", "g1", "g2"], "every valid entry, past a bad one and the size")

        try mod("clock")
        try await start()
        _ = try await commit { try mod("clock", view: "export const view = () => 1;") }
        XCTAssertNotNil(history.baseline(of: "clock"))
        history.sizeCap = 1
        _ = try await commit { try put("{}", "themes/sunset.json") }
        XCTAssertTrue(history.baselines.all.isEmpty, "History started over: no older version to go back to")
    }

    /// The bar's Undo refused (something History never held is in the way) leaves the files and the mark.
    func testARefusedBarUndoLeavesTheFilesAndTheMark() async throws {
        try mod("clock")
        try put("lib", "mods/clock/lib/a.js")
        try await start()
        let keptEntries = try await log()
        let kept = try XCTUnwrap(keptEntries.first)
        _ = try await commit { try mod("clock", view: "export const view = () => 1;") }
        try FileManager.default.removeItem(at: url("mods/clock/lib"))
        XCTAssertEqual(mkfifo(url("mods/clock/lib").path, 0o600), 0)
        let result = await history.putBackMod("clock", to: kept.id)
        guard case .failure(let refusal) = result else { return XCTFail("put back over a pipe") }
        XCTAssertEqual(refusal.words, "lib is in the way and History never held it: nothing was put back.")
        XCTAssertEqual(text("mods/clock/view.js"), "export const view = () => 1;")
        XCTAssertEqual(history.baseline(of: "clock"), kept.id)
    }

    // MARK: Ways in

    func testAChangesToastHasTheHistoryPillAndAPlainNoticeDoesnt() async throws {
        try mod("clock")
        try await start()
        let (ui, _) = try window()
        let kept = try await commit { try mod("clock", view: "export const view = () => 2;") }
        ui.historyKept(PartHistory.Kept(id: kept.id, subject: kept.subject, who: .outside, action: .change,
                                        changes: GitStore.Changes(modified: ["mods/clock/view.js"]), mods: ["clock"]))
        let toast = try XCTUnwrap(toasts.last)
        XCTAssertEqual(toast.action, "Undo")
        XCTAssertEqual(toast.second, "History")
        XCTAssertTrue(ui.newestStepIsHistory(of: "clock"))
        XCTAssertGreaterThan(ui.changesSeen, 0, "the list's changes are observed")
        XCTAssertFalse(ui.newestStepIsHistory(of: "meter"))

        // Its pill opens the panel with that change picked.
        let open = try XCTUnwrap(ui.toastSecondAction(for: toast.id))
        open()
        let panel = try XCTUnwrap(ui.historyPanel)
        for _ in 0..<100 where !panel.loaded { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(panel.selected, kept.id)
        ui.closeHistory(refocus: false)
        XCTAssertNil(ui.historyPanel)

        ui.sayHistory(.success("Undid: Clock changed"))
        XCTAssertNil(toasts.last?.second, "a plain notice has no pill")
        XCTAssertNil(ui.toastSecondAction(for: try XCTUnwrap(toasts.last).id))

        ui.history = nil
        ui.showChange("Layout reset to default") { true }
        XCTAssertNil(toasts.last?.second, "where History isn't running, no pill")
    }

    func testCommandKListsHistoryWhereItRuns() throws {
        let parts = CommandList.partsAvailable, runs = CommandList.historyRuns
        defer {
            CommandList.partsAvailable = parts
            CommandList.historyRuns = runs
        }
        let item = try XCTUnwrap(CommandList.entry(for: .historyOpen))
        XCTAssertEqual(item.title, "History")
        XCTAssertEqual(item.section, "Mods")
        XCTAssertEqual(CoralAction.Name.historyOpen.rawValue, "history.open")
        XCTAssertEqual(CoralAction.Name.historyOpen.fromViews, .never)
        XCTAssertTrue(CoralAction.Name.historyOpen.shortcuts.isEmpty, "no default key")
        let model = WorkspaceModel(source: SampleWorkspace())
        CommandList.partsAvailable = { true }
        CommandList.historyRuns = { true }
        XCTAssertTrue(CommandList.available(item, in: model))
        XCTAssertEqual(CommandList.action(item, in: model), .historyOpen)
        CommandList.historyRuns = { false }
        XCTAssertFalse(CommandList.available(item, in: model))
        XCTAssertEqual(try? CoralAction(name: "history.open"), .historyOpen)
    }

    func testSettingsFindsTheModsPageAndItsRows() throws {
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "Settings › Mods shows only where Parts run")
        XCTAssertTrue(SettingsPage.shown.contains(.mods))
        XCTAssertEqual(SettingsPage.mods.title, "Mods")
        XCTAssertEqual(SettingsPage.mods.subtitle, "Turn one off, or take back what it can do.")
        XCTAssertEqual(SettingsIndex.row(ModsPage.listRow)?.page, .mods)
        XCTAssertTrue(SettingsIndex.matches("uninstall").map(\.id).contains(ModsPage.listRow))
        XCTAssertEqual(SettingsIndex.row(ModsPage.historyRow)?.page, .mods)
        XCTAssertEqual(SettingsIndex.row(ModsPage.historyRow)?.detail, "Every change to your Coral, kept. Undo or restore any of them.")
        XCTAssertEqual(SettingsIndex.row(ModsPage.backRow)?.label, "Back to Coral's own")
        XCTAssertTrue(SettingsIndex.matches("history").map(\.id).contains(ModsPage.historyRow))
        XCTAssertTrue(SettingsIndex.matches("Back to Coral's own").map(\.id).contains(ModsPage.backRow))
        XCTAssertTrue(SettingsIndex.pages(matching: "restore any").contains(.mods))
        let order = SettingsPage.shown
        XCTAssertEqual(order.firstIndex(of: .mods), (order.firstIndex(of: .appearance) ?? 0) + 1, "under Appearance")
    }

    // MARK: Drawing a version

    /// An old version of a mod draws through the runner, read-only: its tree, no copy left in the runner, a host that
    /// sends nothing, nothing written under the Config folder. One that doesn't compile didn't load; one that isn't
    /// there is missing.
    func testAnOldVersionDrawsReadOnlyThroughTheRunner() async throws {
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
        let client = PartsRunnerClient()
        await client.setPacing(.zero)
        try mod("clock", view: #"import { text } from "coral/primitives"; export const view = () => text("old");"#, file: "view.tsx")
        try await start()
        let oldEntries = try await log()
        let old = try XCTUnwrap(oldEntries.first)
        let broken = try await commit {
            try mod("clock", view: #"import { text } from "coral/primitives"; export const view = ( => text("new";"#, file: "view.tsx")
        }
        _ = try await commit { try mod("clock", view: #"import { text } from "coral/primitives"; export const view = () => text("new");"#, file: "view.tsx") }
        let store = try XCTUnwrap(history.store)
        let scratch = ModVersion.scratch(beside: folder)
        let config = files(under: folder.url)

        let name = ModVersion.copyName("clock", at: old.id)
        XCTAssertNotEqual(ModVersion.copyName("clock", at: old.id), name, "every draw its own copy")
        let drawn = await ModVersion.draw("clock", at: old.id, store: store, data: PartData.empty, client: client, scratch: scratch,
                                          name: name)
        guard case .drawn(let tree, _) = drawn else { return XCTFail("drew \(drawn)") }
        XCTAssertEqual(tree["text"]?.string, "old")
        let left = await client.lastTree(of: name)
        XCTAssertNil(left, "no copy stays in the runner")
        XCTAssertEqual(files(under: folder.url), config, "nothing is written under the Config folder")
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: scratch.path)) ?? [], [], "the read folder is gone")

        // A tap on it sends nothing: the host drops it, and no copy is there to take it.
        ModVersion.host(assets: [:]).send(.event("tap", payload: .null))
        let tapped = await client.event(part: name, .named("tap"))
        XCTAssertNotEqual(tapped.status, .ok)
        XCTAssertTrue(ModVersion.copyName("clock", at: old.id).contains(".at."))
        XCTAssertFalse(PartFiles.isID(ModVersion.copyName("clock", at: old.id)), "never a mod's id")

        // Two at once (Before and After) each draw their own.
        async let one = ModVersion.draw("clock", at: old.id, store: store, data: PartData.empty, client: client, scratch: scratch)
        async let two = ModVersion.draw("clock", at: old.id, store: store, data: PartData.empty, client: client, scratch: scratch)
        let (first, second) = await (one, two)
        XCTAssertEqual(first, drawn)
        XCTAssertEqual(second, drawn)
        // A draw stopped before it starts reads, writes and runs nothing.
        let stopped = Task { await ModVersion.draw("clock", at: old.id, store: store, data: PartData.empty, client: client, scratch: scratch) }
        stopped.cancel()
        let cancelled = await stopped.value
        XCTAssertTrue(cancelled == .couldntDraw || cancelled == drawn)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: scratch.path)) ?? [], [])

        let failed = await ModVersion.draw("clock", at: broken.id, store: store, data: PartData.empty, client: client, scratch: scratch)
        XCTAssertEqual(failed, .didntLoad)
        let missing = await ModVersion.draw("meter", at: old.id, store: store, data: PartData.empty, client: client, scratch: scratch)
        XCTAssertEqual(missing, .missing)
        XCTAssertEqual(text("mods/clock/view.tsx"), #"import { text } from "coral/primitives"; export const view = () => text("new");"#)
    }

    /// Every file under a folder, by path, with its bytes.
    private func files(under base: URL) -> [String: Data] {
        var found: [String: Data] = [:]
        guard let walk = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey]) else { return [:] }
        for case let url as URL in walk where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            found[url.path] = try? Data(contentsOf: url)
        }
        return found
    }

    // MARK: Renders

    /// Draws the panel, the change toast and the changed bar, light and dark, when `CORAL_RENDER_DIR` is set.
    func testRenders() async throws {
        guard let dir = ProcessInfo.processInfo.environment["CORAL_RENDER_DIR"], !dir.isEmpty else {
            throw XCTSkip("set CORAL_RENDER_DIR to draw the History panel")
        }
        let out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try mod("kanban", name: "Kanban")
        try await start()
        _ = try await commit { try put("{}", "themes/harbor.json") }
        HistoryOwnWrites.wrote(folder, "layouts/crew.json", data: Data(CoralLayout.coral.fileText.utf8))
        _ = try await commit { XCTAssertTrue(PartFiles.setLayout(CoralLayout.coral.fileText, name: "crew", in: folder)) }
        _ = try await commit { try mod("kanban", name: "Kanban", view: "export const view = () => 1;") }
        _ = try await commit { try put(#"{"api":1,"keys":{}}"#, "keys.json") }
        let panel = await panel()
        panel.drawVersion = nil
        panel.select(panel.rows[1].id)
        for _ in 0..<100 where panel.boxes?.after == .loading { try await Task.sleep(for: .milliseconds(20)) }

        let toast = Toast(text: "Tabs show each agent's branch", action: "Undo", key: "⌘Z", seconds: 10, second: "History")
        let shots: [(String, AnyView)] = [
            ("history-panel", AnyView(HistoryPanel(panel: panel, ui: nil).frame(width: HistoryPanelLayer.width).padding(30).background(Theme.canvas))),
            ("history-toast", AnyView(ToastView(toast: toast).padding(30).background(Theme.canvas))),
            ("history-bar", AnyView(ChangedBar(who: ChangedBar.outside, before: false, undoKey: true, changes: 2, running: false,
                                               show: { _ in }, undo: {}, keep: {})
                .frame(width: 470).padding(30).background(Theme.canvas))),
            ("history-bar-before", AnyView(ChangedBar(who: ChangedBar.outside, before: true, undoKey: false, changes: 1, running: false,
                                                      show: { _ in }, undo: {}, keep: {})
                .frame(width: 470).padding(30).background(Theme.canvas))),
        ]
        for (name, view) in shots {
            for dark in [false, true] {
                try render(view.environment(\.colorScheme, dark ? .dark : .light), dark: dark,
                           to: out.appending(path: "\(name)-\(dark ? "dark" : "light").png"))
            }
        }
        panel.stop()
    }

    private func render(_ view: some View, dark: Bool, to url: URL) throws {
        var image: NSImage?
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            image = renderer.nsImage
        }
        let drawn = try XCTUnwrap(image)
        let tiff = try XCTUnwrap(drawn.tiffRepresentation)
        let png = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        try png.write(to: url)
    }
}
