import CoralParts
import Darwin
import XCTest
@testable import CoralTerminal

/// V1.1 (docs/36 §14): History, wired. Every change to the Config folder is kept as one commit, worded
/// from what changed, with who made it; Undo, Redo, Restore and Back to default are commits too. Every test has its
/// own temp folder for the Config folder and History beside it, never the person's.
@MainActor
final class PartHistoryTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!
    private var history: PartHistory!
    private var toasts: [Toast] = []

    override func setUp() async throws {
        var template = Array((NSTemporaryDirectory() + "history.XXXXXX").utf8CString)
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

    private func mod(_ id: String, name: String = "Clock", view: String = "export const view = () => null;", powers: String = "") throws {
        let extra = powers.isEmpty ? "" : #", "powers": \#(powers)"#
        try put(#"{ "id": "\#(id)", "name": "\#(name)", "kind": "mod", "version": "1.0.0", "api": 1\#(extra) }"#, "mods/\(id)/mod.json")
        try put(view, "mods/\(id)/view.js")
    }

    private func log() async throws -> [GitStore.Entry] {
        guard let store = history.store else { return [] }
        return try await store.log()
    }

    /// Starts History and waits for the store and its first commit.
    private func start() async throws {
        history.start()
        for _ in 0..<200 where history.store == nil { try await Task.sleep(for: .milliseconds(10)) }
        await history.settle()
        XCTAssertNotNil(history.store)
    }

    /// Waits, through the folder's events and the quiet time, until History holds `count` commits, then for one more
    /// quiet time to show no more come.
    private func waitFor(_ count: Int, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<100 {
            await history.settle()
            if try await log().count >= count { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        try await Task.sleep(for: .milliseconds(700))
        await history.settle()
        let found = try await log().count
        XCTAssertEqual(found, count, "commits", file: file, line: line)
    }

    private func commit(_ change: () throws -> Void) async throws -> GitStore.Entry {
        try change()
        await history.flush()
        let entries = try await log()
        return try XCTUnwrap(entries.first)
    }

    // MARK: When a change is kept

    func testTheFirstLaunchKeepsYourCoralAsItWas() async throws {
        try mod("clock")
        try put(#"{"api":1,"keys":{}}"#, "keys.json")
        try await start()
        let entries = try await log()
        XCTAssertEqual(entries.map(\.subject), ["Your Coral as it was"])
        XCTAssertEqual(entries.first?.trailers["Who"], "coral")
        XCTAssertEqual(entries.first?.trailers["Action"], "change")
        // History is Coral's own, beside the Config folder, never inside it.
        let git = root.appendingPathComponent("App/History")
        var info = stat()
        XCTAssertEqual(lstat(git.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o700)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url(".git").path))
    }

    func testAChangeMadeWhileClosedIsOneCommitAtLaunch() async throws {
        try mod("clock")
        try await start()
        history.stop()
        await history.settle()

        try mod("clock", view: "export const view = () => 1;")
        try put("{}", "themes/sunset.json")
        history = make()
        try await start()
        let entries = try await log()
        XCTAssertEqual(entries.map(\.subject), ["Changed while Coral was closed", "Your Coral as it was"])
        XCTAssertEqual(entries.first?.trailers["Who"], "outside")

        // Started again with nothing changed: nothing kept.
        history.stop()
        await history.settle()
        history = make()
        try await start()
        let again = try await log().count
        XCTAssertEqual(again, 2)
    }

    func testASaveIsKeptOnceAfterTheQuietTimeAndTenSavesAreOne() async throws {
        try mod("clock")
        try await start()
        try mod("clock", view: "export const view = () => 1;")
        try await waitFor(2)

        for n in 0..<10 {
            try mod("clock", view: "export const view = () => \(n + 2);")
            try await Task.sleep(for: .milliseconds(80))
        }
        try await waitFor(3)
        let firstNow = try await log().first
        XCTAssertEqual(firstNow?.subject, "Clock changed")
    }

    func testWhatCoralWritesBesideAModOrALayoutIsNeverKept() async throws {
        try mod("clock")
        try await start()
        for path in ["mods/clock/view.error", "mods/clock/.log", "mods/clock/.shot.png", "mods/clock/.status.json",
                     "mods/clock/node_modules/x/index.js", "mods/clock/view.js.previous", "layouts/.state/a.json",
                     "layouts/.own.json", "layouts/mine.error", "layouts/mine.json.previous", "themes/sunset.error",
                     "notes.txt", "coral/x.js", "AGENTS.md", "layouts/.mine.json.123.tmp", "mods/clock/.env",
                     "mods/clock/lib/.npmrc", "mods/.secrets/key.txt", "themes/.env"] {
            try put("x", path)
        }
        try await waitFor(1)
        await history.flush()
        let countNow = try await log().count
        XCTAssertEqual(countNow, 1, "nothing History keeps changed")
        for path in ["mods/clock/view.error", "mods/clock/node_modules/x/index.js", "layouts/.state/a.json", "themes/sunset.error"] {
            XCTAssertTrue(PartHistory.except(path), path)
        }
        XCTAssertFalse(PartHistory.except("mods/clock/view.tsx"))
        for path in ["mods/clock/.env", "mods/clock/lib/.npmrc", "mods/.secrets/key.txt", "layouts/.x.json", "fonts/.f.ttf"] {
            XCTAssertTrue(PartHistory.except(path), "no dot file enters git: \(path)")
        }
        XCTAssertFalse(PartHistory.except("mods/clock.previous/mod.json"), "a mod set aside is still the person's")
        XCTAssertFalse(PartHistory.keeps("coral/clock/view.js"))
        XCTAssertTrue(PartHistory.keeps("keys.json"))
    }

    // MARK: Words and who

    func testSubjectsSayWhatChanged() async throws {
        try put(#"{"api":1,"keys":{}}"#, "keys.json")
        try await start()

        var entry = try await commit { try mod("clock", name: #"Big\u0007\nclock"#) }
        XCTAssertEqual(entry.subject, "Big clock added", "the name held to one plain line")
        XCTAssertEqual(entry.trailers["Who"], "outside")
        XCTAssertEqual(entry.trailers["Action"], "change")
        XCTAssertNil(entry.trailers["Of"])
        entry = try await commit { try put("export const view = () => 2;", "mods/clock/view.js") }
        XCTAssertEqual(entry.subject, "Big clock changed")
        entry = try await commit { try FileManager.default.removeItem(at: url("mods/clock")) }
        XCTAssertEqual(entry.subject, "Big clock removed")
        entry = try await commit { try mod("nameless", name: String(repeating: "n", count: 90)) }
        XCTAssertEqual(entry.subject, String(repeating: "n", count: 60) + " added")
        entry = try await commit { try mod("asks", name: "Allow") }
        XCTAssertFalse(entry.subject.hasPrefix("Allow"), "none of the words of Coral's asks: \(entry.subject)")

        // A layout: the words the window's toast uses when both versions read.
        try put(CoralLayout.coral.fileText, "layouts/mine.json")
        await history.flush()
        let mine = try CoralLayout.load(Data(contentsOf: url("layouts/mine.json")))
        let moved = try mine.moving("deploys", to: .sidebar)
        entry = try await commit { try put(moved.fileText, "layouts/mine.json") }
        XCTAssertEqual(entry.subject, LayoutChange.words(from: mine, to: try CoralLayout.load(Data(moved.fileText.utf8)), name: { $0 }))
        XCTAssertTrue(entry.subject.hasPrefix("deploys "), entry.subject)
        entry = try await commit { try put("not a layout", "layouts/mine.json") }
        XCTAssertTrue(entry.subject.hasPrefix("Layout "), entry.subject)

        entry = try await commit { try put("{}", "themes/sunset.json") }
        XCTAssertEqual(entry.subject, "Theme sunset changed")
        entry = try await commit { try put(#"{"api":1,"keys":{"newTab":"cmd+t"}}"#, "keys.json") }
        XCTAssertEqual(entry.subject, "Keys changed")
        entry = try await commit {
            try put("{\"a\":1}", "themes/sunset.json")
            try mod("clock")
        }
        XCTAssertEqual(entry.subject, "2 things changed")
    }

    func testAWindowsOwnWriteIsYoursAndAnythingElseIsOutside() async throws {
        try await start()
        var entry = try await commit { XCTAssertTrue(PartFiles.setLayout(CoralLayout.coral.fileText, name: "mine", in: folder)) }
        XCTAssertEqual(entry.trailers["Who"], "you", "a window's write")
        entry = try await commit { try folder.write(LayoutFile.encode(.named("mine")), .layout) }
        XCTAssertEqual(entry.trailers["Who"], "you", "the settings' write")
        XCTAssertEqual(entry.subject, "Layout in use changed")
        entry = try await commit { try put(CoralLayout.coral.moving("deploys", to: .sidebar).fileText, "layouts/mine.json") }
        XCTAssertEqual(entry.trailers["Who"], "outside", "an agent's save")
        // The window's write and an agent's in one quiet time: not the window's alone.
        entry = try await commit {
            XCTAssertTrue(PartFiles.setLayout(CoralLayout.coral.fileText, name: "mine", in: folder))
            try mod("clock")
        }
        XCTAssertEqual(entry.trailers["Who"], "outside")
    }

    // MARK: Undo, Redo, Restore, Back to default

    func testUndoOfTheNewestPutsTheOneBeforeBackAsANewCommit() async throws {
        try mod("clock")
        try await start()
        let change = try await commit { try mod("clock", view: "export const view = () => 2;") }
        let undone = await history.undo(change.id)
        XCTAssertEqual(undone, .success("Undid: Clock changed"))
        XCTAssertEqual(text("mods/clock/view.js"), "export const view = () => null;")
        let entries = try await log()
        XCTAssertEqual(entries.count, 3, "nothing is lost: the undo is a commit")
        XCTAssertEqual(entries[0].trailers["Action"], "undo")
        XCTAssertEqual(entries[0].trailers["Of"], change.id)
        XCTAssertEqual(entries[0].trailers["Who"], "you")
    }

    /// A file of the commit changed again since: refused by its name, nothing changed.
    func testUndoWithTheSameFileChangedSinceChangesNothing() async throws {
        try mod("clock")
        try await start()
        let older = try await commit { try mod("clock", view: "export const view = () => 2;") }
        _ = try await commit { try mod("clock", view: "export const view = () => 3;") }
        // Not kept yet: kept first, before the answer.
        try mod("clock", view: "export const view = () => 4;")
        let refused = await history.undo(older.id)
        XCTAssertEqual(refused, .failure(PartHistory.Refusal(words: "view.js changed again since. Open History to restore a version.")))
        XCTAssertEqual(text("mods/clock/view.js"), "export const view = () => 4;")
        let countNow = try await log().count
        XCTAssertEqual(countNow, 4, "the pending change was kept, nothing else")
    }

    func testRedoAfterUndoAndANewChangeClearsIt() async throws {
        try mod("clock")
        try await start()
        let change = try await commit { try mod("clock", view: "export const view = () => 2;") }
        _ = await history.undo(change.id)
        XCTAssertTrue(history.canRedo)
        let redone = await history.redo()
        XCTAssertEqual(redone, .success("Redid: Clock changed"))
        XCTAssertEqual(text("mods/clock/view.js"), "export const view = () => 2;")
        let entries = try await log()
        XCTAssertEqual(entries[0].trailers["Action"], "redo")
        XCTAssertEqual(entries[0].trailers["Of"], change.id)
        XCTAssertFalse(history.canRedo)

        // Undo again, then a change of someone's: nothing to redo.
        _ = await history.undo(entries[0].id)
        XCTAssertTrue(history.canRedo)
        _ = try await commit { try mod("clock", view: "export const view = () => 9;") }
        XCTAssertFalse(history.canRedo)
        let nothing = await history.redo()
        XCTAssertEqual(nothing, .failure(PartHistory.Refusal(words: "Nothing to redo.")))
        XCTAssertEqual(text("mods/clock/view.js"), "export const view = () => 9;")
    }

    // MARK: A run of saves is one change

    /// An agent saves a mod again and again while it works: the panel lists one row, and its Undo takes the whole run
    /// back to before the first save. Redo puts the run's last save back. Every save stays a commit.
    func testAnAgentsRunOfSavesIsOneRowWithOneUndo() async throws {
        try mod("clock")
        try await start()
        let first = try await commit { try mod("clock", view: "export const view = () => 2;") }
        _ = try await commit { try mod("clock", view: "export const view = () => 3;") }
        let last = try await commit { try mod("clock", view: "export const view = () => 4;") }
        let read = await history.rows()
        let rows = try XCTUnwrap(read)
        XCTAssertEqual(rows.count, 4, "every save is kept")
        let runs = PartHistory.runs(rows)
        XCTAssertEqual(runs.count, 2, "the run, then Your Coral as it was")
        let run = runs[0]
        XCTAssertEqual(run.id, last.id)
        XCTAssertEqual(run.saves, 3)
        XCTAssertEqual(run.parent, first.parent)
        XCTAssertEqual(run.subject, "Clock changed")
        XCTAssertEqual(run.changes.modified, ["mods/clock/view.js"])
        XCTAssertEqual(HistoryPanelModel.subtitle(run), "A mod · changed outside Coral · 1 file · 3 saves")

        let undone = await history.undo(run)
        XCTAssertEqual(undone, .success("Undid: Clock changed"))
        XCTAssertEqual(text("mods/clock/view.js"), "export const view = () => null;")
        let entries = try await log()
        XCTAssertEqual(entries.count, 5)
        XCTAssertEqual(entries[0].trailers["Action"], "undo")
        XCTAssertEqual(entries[0].trailers["Of"], last.id)
        XCTAssertEqual(entries[0].trailers["Who"], "you")
        let after = await history.rows()
        XCTAssertEqual(PartHistory.runs(try XCTUnwrap(after)).count, 3, "the undo stands alone")

        let redone = await history.redo()
        XCTAssertEqual(redone, .success("Redid: Clock changed"))
        XCTAssertEqual(text("mods/clock/view.js"), "export const view = () => 4;")
    }

    /// The mod changed after the run was read: refused, nothing written.
    func testUndoOfARunChangedSinceChangesNothing() async throws {
        try mod("clock")
        try await start()
        _ = try await commit { try mod("clock", view: "export const view = () => 2;") }
        _ = try await commit { try mod("clock", view: "export const view = () => 3;") }
        let read = await history.rows()
        let run = try XCTUnwrap(PartHistory.runs(try XCTUnwrap(read)).first)
        XCTAssertEqual(run.saves, 2)
        try mod("clock", view: "export const view = () => 9;")
        let refused = await history.undo(run)
        XCTAssertEqual(refused, .failure(PartHistory.Refusal(words: "Clock changed again since. Open History to restore a version.")))
        XCTAssertEqual(text("mods/clock/view.js"), "export const view = () => 9;")
    }

    /// A mod made over several saves reads "added"; the toast's Undo for the last save takes the run back, so the
    /// mod is gone again.
    func testAModMadeOverSeveralSavesIsAddedAndTheToastUndoesTheRun() async throws {
        try mod("other", name: "Other")
        try await start()
        _ = try await commit { try mod("clock") }
        let last = try await commit { try mod("clock", view: "export const view = () => 2;") }
        let read = await history.rows()
        let run = try XCTUnwrap(PartHistory.runs(try XCTUnwrap(read)).first)
        XCTAssertEqual(run.subject, "Clock added")
        XCTAssertEqual(run.changes.added, ["mods/clock/mod.json", "mods/clock/view.js"])
        XCTAssertEqual(run.changes.modified, [])
        let undone = await history.undoRun(endingAt: last.id)
        XCTAssertEqual(undone, .success("Undid: Clock added"))
        XCTAssertNil(text("mods/clock/view.js"))
        XCTAssertNil(text("mods/clock/mod.json"))
    }

    /// ⌘Z after an agent's run: one step takes the whole run back, and no step is left for its earlier saves.
    func testCommandZTakesBackTheRunOnce() async throws {
        try mod("clock")
        try await start()
        let (ui, _) = try window()
        history.onKept = { [weak ui] in ui?.historyKept($0) }
        _ = try await commit { try mod("clock", view: "export const view = () => 2;") }
        _ = try await commit { try mod("clock", view: "export const view = () => 3;") }
        _ = try await commit { try mod("clock", view: "export const view = () => 4;") }
        XCTAssertTrue(ui.undoLastChange())
        try await waitForToast { $0 == "Undid: Clock changed" }
        XCTAssertEqual(text("mods/clock/view.js"), "export const view = () => null;")
        XCTAssertFalse(ui.undoLastChange(), "the run's earlier saves left no steps behind")
    }

    /// A run longer than a page is read back to its first save, and the panel's row for part of it undoes all of it.
    func testALongRunIsReadBackWhole() async throws {
        try mod("clock")
        try await start()
        for n in 2...26 { _ = try await commit { try mod("clock", view: "export const view = () => \(n);") } }
        let read = await history.rows(limit: 10)
        let partial = try XCTUnwrap(PartHistory.runs(try XCTUnwrap(read)).first)
        XCTAssertEqual(partial.saves, 10, "the panel's page ends inside the run")
        let whole = await history.run(endingAt: partial.id)
        XCTAssertEqual(whole?.saves, 25)
        let undone = await history.undo(partial)
        XCTAssertEqual(undone, .success("Undid: Clock changed"))
        XCTAssertEqual(text("mods/clock/view.js"), "export const view = () => null;")
    }

    /// The panel keeps the row picked when a new save joins its run.
    func testThePickedRunStaysPickedAsItGrows() async throws {
        try mod("clock")
        try await start()
        _ = try await commit { try mod("clock", view: "export const view = () => 2;") }
        let older = try await commit { try mod("clock", view: "export const view = () => 3;") }
        let panel = HistoryPanelModel(history: history)
        await panel.start()
        defer { panel.stop() }
        panel.select(older.id)
        _ = try await commit { try mod("clock", view: "export const view = () => 4;") }
        await panel.reloadNewest()
        // History's own word reloads it too, at the same time.
        for _ in 0..<100 where panel.rows.first?.saves != 3 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(panel.rows.count, 2, "the run and Your Coral as it was, each once")
        XCTAssertEqual(panel.selectedRow?.saves, 3)
        XCTAssertEqual(panel.row(holding: older.id)?.id, panel.selected)
    }

    /// What joins a run and what doesn't, on rows as History lists them.
    func testWhatJoinsARun() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        func row(_ id: String, _ parent: String?, at seconds: TimeInterval, mod: String? = "clock", who: PartHistory.Who = .outside,
                 action: PartHistory.Action = .change, changes: GitStore.Changes = GitStore.Changes(modified: ["mods/clock/view.js"])) -> PartHistory.Row {
            PartHistory.Row(id: id, subject: "Clock changed", who: who, action: action, of: nil, date: t0.addingTimeInterval(seconds),
                            changes: changes, kind: .mod, parent: parent, mod: mod)
        }
        let first = row("a", nil, at: 0, who: .coral)
        // Newest first, as History lists them.
        let rows = [
            row("g", "f", at: 900),                    // after a gap of more than two minutes
            row("f", "e", at: 500, mod: "kanban"),     // another mod
            row("e", "d", at: 400, who: .you),         // the person's own
            row("d", "c", at: 300, action: .undo),     // an undo
            row("c", "b", at: 220),
            row("b", "a", at: 100),
            first,
        ]
        let runs = PartHistory.runs(rows)
        XCTAssertEqual(runs.map(\.id), ["g", "f", "e", "d", "c", "a"])
        XCTAssertEqual(runs[4].steps, ["c", "b"])
        XCTAssertEqual(runs[4].parent, "a")
        XCTAssertEqual(runs[4].started, t0.addingTimeInterval(100))
        // A mod made and taken away again: two rows, never one row of no change.
        let made = row("m", "a", at: 10, changes: GitStore.Changes(added: ["mods/clock/view.js"]))
        let gone = row("r", "m", at: 20, changes: GitStore.Changes(deleted: ["mods/clock/view.js"]))
        XCTAssertEqual(PartHistory.runs([gone, made, first]).count, 3)
        // Each save within two minutes of the one before, however long the run.
        let long = (1...6).reversed().map { row("s\($0)", $0 == 1 ? "a" : "s\($0 - 1)", at: Double($0) * 110) } + [first]
        XCTAssertEqual(PartHistory.runs(long).first?.saves, 6)
    }

    func testARunsChangesAreWhatItChangedInAll() {
        let net = PartHistory.net(older: GitStore.Changes(added: ["a", "b"], modified: ["c"], deleted: ["d"]),
                                  newer: GitStore.Changes(added: ["d"], modified: ["a", "c"], deleted: ["b"]))
        XCTAssertEqual(net, GitStore.Changes(added: ["a"], modified: ["c", "d"], deleted: []))
    }

    func testRestoreOfAnOldCommit() async throws {
        try mod("clock")
        try await start()
        let newestfirst = try await log()
        let first = try XCTUnwrap(newestfirst.first)
        _ = try await commit { try mod("clock", view: "export const view = () => 2;") }
        _ = try await commit { try mod("weather", name: "Weather") }
        let restored = await history.restore(first.id)
        XCTAssertEqual(restored, .success("Back to: Your Coral as it was"))
        XCTAssertEqual(text("mods/clock/view.js"), "export const view = () => null;")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url("mods/weather").path))
        let entries = try await log()
        XCTAssertEqual(entries.count, 4)
        XCTAssertEqual(entries[0].trailers["Action"], "restore")
        XCTAssertEqual(entries[0].trailers["Of"], first.id)
    }

    func testBackToDefaultAndItsUndo() async throws {
        try mod("clock")
        try mod("weather", name: "Weather")
        try put(CoralLayout.coral.fileText, "layouts/mine.json")
        try folder.write(LayoutFile.encode(.named("mine")), .layout)
        try await start()
        let newestbefore = try await log()
        let before = try XCTUnwrap(newestbefore.first)

        let done = await history.backToDefault()
        XCTAssertEqual(done, .success("Back to Coral's default"))
        XCTAssertEqual(PartFiles.ids(in: folder), [], "every mod of the person's is off")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url("mods/clock.previous/view.js").path), "its files stay")
        XCTAssertEqual(try folder.read(.layout).flatMap(LayoutFile.decode), .own(.side))
        var entries = try await log()
        XCTAssertEqual(entries.count, 2, "one commit")
        XCTAssertEqual(entries[0].trailers["Action"], "default")
        XCTAssertEqual(entries[0].trailers["Who"], "coral")

        let undone = await history.undo(entries[0].id)
        XCTAssertEqual(undone, .success("Undid: Back to Coral's default"))
        XCTAssertEqual(PartFiles.ids(in: folder), ["clock", "weather"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url("mods/clock.previous").path))
        XCTAssertEqual(try folder.read(.layout).flatMap(LayoutFile.decode), .named("mine"))
        entries = try await log()
        XCTAssertEqual(entries[0].trailers["Of"], entries[1].id)
        _ = before
    }

    func testOneRestoreAtATime() async throws {
        try mod("clock")
        try await start()
        let newestfirst = try await log()
        let first = try XCTUnwrap(newestfirst.first)
        _ = try await commit { try mod("clock", view: "export const view = () => 2;") }
        let history = self.history!
        async let one = history.restore(first.id)
        async let two = history.restore(first.id)
        let results = await [one, two]
        XCTAssertTrue(results.contains(.failure(PartHistory.Refusal(words: "Another change is being put back."))), "\(results)")
        XCTAssertTrue(results.contains { if case .success = $0 { true } else { false } })
    }

    // MARK: The toast

    /// An agent's edit of a mod's `view.tsx` ends in a toast with Undo; Undo puts the old file back through History
    /// (and, where the runner is, the mod loads it again).
    func testAnAgentsEditOfAViewEndsInAToastWithUndo() async throws {
        let manager = PartsManager(folder: folder, client: PartsRunnerClient())
        await manager.client.setPacing(.zero)
        defer { manager.stop() }
        let old = #"import { text } from "coral/primitives"; export const view = () => text("old");"#
        try put(#"{ "id": "clock", "name": "Clock", "kind": "mod", "version": "1.0.0", "api": 1 }"#, "mods/clock/mod.json")
        try put(old, "mods/clock/view.tsx")
        try await start()

        let suite = "PartHistoryTests-\(UUID().uuidString)"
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
        history.onKept = { [weak ui] in ui?.historyKept($0) }

        try put(#"import { text } from "coral/primitives"; export const view = () => text("new");"#, "mods/clock/view.tsx")
        try await waitFor(2)
        let toast = try XCTUnwrap(toasts.last)
        XCTAssertEqual(toast.text, "Clock changed")
        XCTAssertEqual(toast.action, "Undo")
        XCTAssertTrue(ui.changeToastShows)

        XCTAssertTrue(ui.undoLastChange())
        for _ in 0..<100 where toasts.last?.text != "Undid: Clock changed" { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(toasts.last?.text, "Undid: Clock changed")
        XCTAssertEqual(text("mods/clock/view.tsx"), old)
        let firstNow = try await log().first
        XCTAssertEqual(firstNow?.trailers["Action"], "undo")
        XCTAssertNil(ui.lastChangeAt, "taken back once")

        // A window's own change of a layout gets no toast from History: the window says it (P3.7).
        let count = toasts.count
        _ = try await commit { XCTAssertTrue(PartFiles.setLayout(CoralLayout.coral.fileText, name: "mine", in: folder)) }
        XCTAssertEqual(toasts.count, count)

        guard PartsRunnerClient.isAvailable else { return }
        manager.scan()
        await manager.settle()
        await manager.idle()
        XCTAssertEqual(manager.parts["clock"]?.tree?["text"]?.string, "old", "the mod loads the file Undo put back")
    }

    // MARK: Powers

    /// Grants are never in git: a restored `mod.json` that asks for more than was granted asks again, through the
    /// card, before the new power is used.
    func testARestoredManifestWithMorePowersAsksAgain() async throws {
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
        let bin = root.appendingPathComponent("bin")
        let project = root.appendingPathComponent("core-api")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try "#!/bin/sh\necho\n".write(to: bin.appendingPathComponent("gh"), atomically: true, encoding: .utf8)
        chmod(bin.appendingPathComponent("gh").path, 0o755)
        let manager = PartsManager(folder: folder, client: PartsRunnerClient())
        await manager.client.setPacing(.zero)
        defer { manager.stop() }
        let broker = PartBroker(store: MemoryPowerStore())
        let path = [bin.path]
        broker.searchPath = { path }
        let consent = ModConsent(broker: broker)
        consent.armDelay = 0
        consent.frontWindow = { ObjectIdentifier(NSObject.self) }
        consent.currentManifest = { [weak manager] in manager?.manifest(of: $0) }
        manager.broker = broker
        manager.consent = consent
        let projectFolder = try XCTUnwrap(RealPath.of(project.path))
        manager.projectFolder = { $0 == "p1" ? projectFolder : nil }
        func scan() async {
            manager.scan()
            await manager.settle()
            await manager.idle()
        }
        let view = #"import { text } from "coral/primitives"; export const view = () => text("prs");"#
        let more = #"{ "runs": [ { "argv": ["gh", "pr", "list"] }, { "argv": ["gh", "pr", "view"] } ] }"#
        let less = #"{ "runs": [ { "argv": ["gh", "pr", "list"] } ] }"#

        try mod("gh", name: "PRs", view: view, powers: more)
        try await start()
        let newestwide = try await log()
        let wide = try XCTUnwrap(newestwide.first)
        _ = try await commit { try mod("gh", name: "PRs", view: view, powers: less) }
        await scan()
        manager.surfaceShown("gh", project: "p1")
        await consent.idle()
        XCTAssertEqual(consent.asking?.mod, "gh")
        if let ask = consent.asking { consent.appeared(ask.id) }
        consent.answer(allow: true, by: .key)
        XCTAssertEqual(manager.gate(of: "gh", project: "p1"), .open)

        // History puts the wider version back: its files, never a grant.
        let restored = await history.restore(wide.id)
        XCTAssertEqual(restored, .success("Back to: Your Coral as it was"))
        await scan()
        let manifest = try XCTUnwrap(manager.manifest(of: "gh"))
        XCTAssertEqual(manifest, try PartManifest.read(Data(contentsOf: url("mods/gh/mod.json"))), "the restored version loaded")
        XCTAssertNil(broker.validGrant(manifest, project: projectFolder), "the yes for less doesn't cover more")
        manager.surfaceShown("gh", project: "p1")
        await consent.idle()
        XCTAssertEqual(consent.asking?.mod, "gh", "the card asks again")
        XCTAssertNotEqual(manager.gate(of: "gh", project: "p1"), .open, "nothing new is used before the answer")
    }

    // MARK: The review round (V1.1)

    /// 1. An older change is undone file by file while later changes to other files stay; redo puts it back the same
    /// way.
    func testUndoOfAnOlderChangeKeepsLaterChangesToOtherFiles() async throws {
        try mod("clock")
        try await start()
        let older = try await commit { try mod("clock", view: "export const view = () => 2;") }
        _ = try await commit { try mod("weather", name: "Weather") }
        let undone = await history.undo(older.id)
        XCTAssertEqual(undone, .success("Undid: Clock changed"))
        XCTAssertEqual(text("mods/clock/view.js"), "export const view = () => null;")
        XCTAssertNotNil(text("mods/weather/view.js"), "a later change to other files stays")
        var entries = try await log()
        XCTAssertEqual(entries[0].trailers["Action"], "undo")
        XCTAssertEqual(entries[0].trailers["Of"], older.id)

        let redone = await history.redo()
        XCTAssertEqual(redone, .success("Redid: Clock changed"))
        XCTAssertEqual(text("mods/clock/view.js"), "export const view = () => 2;")
        XCTAssertNotNil(text("mods/weather/view.js"))
        entries = try await log()
        XCTAssertEqual(entries[0].trailers["Action"], "redo")

        // An added mod undone is taken away, folders and all; the first commit can't be undone.
        let added = try XCTUnwrap(entries.first { $0.subject == "Weather added" })
        let gone = await history.undo(added.id)
        XCTAssertEqual(gone, .success("Undid: Weather added"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url("mods/weather").path))
        let all = try await log()
        let first = try XCTUnwrap(all.last)
        if case .success = await history.undo(first.id) { XCTFail("nothing came before the first") }
    }

    /// 2. ⌘Z keeps a History step on the list while History works and when it is refused.
    func testCommandZNeverLosesAHistoryStep() async throws {
        try mod("clock")
        try await start()
        let (ui, _) = try window()
        let kept = try await commit { try mod("clock", view: "export const view = () => 2;") }
        ui.historyKept(PartHistory.Kept(id: kept.id, subject: kept.subject, who: .outside, action: .change,
                                        changes: GitStore.Changes(modified: ["mods/clock/view.js"]), mods: ["clock"]))
        // Changed again since: refused, and the step stays the newest.
        try mod("clock", view: "export const view = () => 3;")
        XCTAssertTrue(ui.undoLastChange())
        XCTAssertTrue(ui.undoLastChange(), "a second ⌘Z while one is on its way asks nothing more")
        try await waitForToast { $0.contains("changed again since") }
        XCTAssertNotNil(ui.lastChangeAt, "a refused step stays on the list")
        XCTAssertEqual(text("mods/clock/view.js"), "export const view = () => 3;")
        XCTAssertEqual(toasts.filter { $0.text.contains("changed again since") }.count, 1, "History was asked once")
    }

    /// 3. "You" only by content: a window's write that an agent overwrote before the commit is the agent's; a write
    /// that failed notes nothing.
    func testWhoIsYouOnlyWhenTheFileHoldsWhatCoralWrote() async throws {
        try await start()
        var entry = try await commit {
            XCTAssertTrue(PartFiles.setLayout(CoralLayout.coral.fileText, name: "mine", in: folder))
            try put(try CoralLayout.coral.moving("deploys", to: .sidebar).fileText, "layouts/mine.json")
        }
        XCTAssertEqual(entry.trailers["Who"], "outside")
        entry = try await commit {
            XCTAssertFalse(PartFiles.setModAside("never-there", in: folder))
            try mod("never-there")
        }
        XCTAssertEqual(entry.trailers["Who"], "outside", "a failed write notes nothing")
        entry = try await commit { XCTAssertTrue(PartFiles.setModAside("never-there", in: folder)) }
        XCTAssertEqual(entry.trailers["Who"], "you", "a mod set aside, by every file it moved")
        XCTAssertEqual(entry.subject, "Clock removed")
        // A note lasts 30 seconds.
        let clock = HistoryOwnWrites.now
        defer { HistoryOwnWrites.now = clock }
        XCTAssertTrue(PartFiles.setLayout(CoralLayout.coral.fileText, name: "late", in: folder))
        HistoryOwnWrites.now = { Date().addingTimeInterval(31) }
        entry = try await commit {}
        XCTAssertEqual(entry.trailers["Who"], "outside")
    }

    /// 4. A way back that keeps no commit is refused with its reason, and Redo stays as it was.
    func testAPutBackThatKeepsNothingIsRefused() async throws {
        try mod("clock")
        try await start()
        let change = try await commit { try mod("clock", view: "export const view = () => 2;") }
        _ = await history.undo(change.id)
        XCTAssertTrue(history.canRedo)
        let newest = try await log()
        let tip = try XCTUnwrap(newest.first)
        let same = await history.restore(tip.id)
        XCTAssertEqual(same, .failure(PartHistory.Refusal(words: "Nothing to put back: it is as it was then.")))
        XCTAssertTrue(history.canRedo, "Redo stays as it was")
        let count = try await log().count
        XCTAssertEqual(count, 3)
    }

    /// 5. A layout History wrote is known by its bytes, not by a time: an agent's save right after is not History's.
    func testHistorysOwnLayoutWriteIsKnownByItsBytes() async throws {
        try put(CoralLayout.coral.fileText, "layouts/mine.json")
        try folder.write(LayoutFile.encode(.named("mine")), .layout)
        try await start()
        let moved = try await commit { try put(try CoralLayout.coral.moving("deploys", to: .sidebar).fileText, "layouts/mine.json") }
        XCTAssertFalse(history.wrote(layout: "mine"))
        _ = await history.undo(moved.id)
        XCTAssertTrue(history.wrote(layout: "mine"), "the bytes History put back")
        XCTAssertFalse(history.wroteChoice(), "History didn't write layout.json")
        try put(try CoralLayout.coral.moving("deploys", to: .topbar).fileText, "layouts/mine.json")
        XCTAssertFalse(history.wrote(layout: "mine"), "an agent's save a moment later gets the window's toast")
    }

    /// 6. History starts over: only the folder as it is now is kept; past its cap it starts over first, said once.
    func testStartOverAndTheCap() async throws {
        try mod("clock")
        try await start()
        _ = try await commit { try mod("clock", view: "export const view = () => 2;") }
        let done = await history.startOver()
        XCTAssertEqual(done, .success("History started over"))
        var entries = try await log()
        XCTAssertEqual(entries.map(\.subject), ["History started over"])
        let kept = await history.store?.data("mods/clock/view.js", at: entries[0].id)
        XCTAssertEqual(kept, Data("export const view = () => 2;".utf8))

        var said = 0
        history.onStartedOver = { said += 1 }
        history.sizeCap = 1
        _ = try await commit { try mod("clock", view: "export const view = () => 3;") }
        _ = try await commit { try mod("clock", view: "export const view = () => 4;") }
        entries = try await log()
        XCTAssertEqual(entries.count, 1, "started over before each commit")
        let keptNow = await history.store?.data("mods/clock/view.js", at: entries[0].id)
        XCTAssertEqual(keptNow, Data("export const view = () => 4;".utf8))
        XCTAssertEqual(said, 1, "said once")
    }

    /// 7. Every name is plain: one line, no control or bidi characters, 60 characters, and one with the words of
    /// Coral's asks is the kind's.
    func testEveryNameIsPlain() async throws {
        XCTAssertEqual(PartHistory.plain("a\u{202E}b\u{2066}c\n\u{7}d"), "a b c d")
        XCTAssertNil(PartHistory.plain("Allow"))
        XCTAssertNil(PartHistory.plain(" \u{200F} "))
        try await start()
        var entry = try await commit { try put("{}", "themes/Allow.json") }
        XCTAssertEqual(entry.subject, "A theme changed")
        entry = try await commit { try put("x", "fonts/odd\u{202E}name.ttf") }
        XCTAssertEqual(entry.subject, "Font odd name changed")
        entry = try await commit { try mod("allow", name: "Allow") }
        XCTAssertEqual(entry.subject, "A mod added", "neither its name nor its id can be said")
    }

    /// 8. A large change is worded and kept without walking it twice; a draft is never committed over a newer commit.
    func testALargeChangeIsKeptQuicklyAndADraftNeverSkipsANewerCommit() async throws {
        try await start()
        let started = ContinuousClock.now
        let entry = try await commit {
            try mod("big", name: "Big")
            for n in 0..<3000 { try put("\(n)", "mods/big/data/\(n / 100)/\(n).txt") }
        }
        XCTAssertEqual(entry.subject, "Big added")
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(20))

        let store = try XCTUnwrap(history.store)
        try put("y", "mods/big/data/extra.txt")
        let drafted = try await store.draft().draft
        let draft = try XCTUnwrap(drafted)
        try put("z", "mods/big/data/extra.txt")
        try await store.commit(message: "Newer")
        do {
            try await store.commit(draft, message: "Old draft")
            XCTFail("a draft over a newer commit")
        } catch {}
    }

    /// 9. The launch commit is made before `start` returns (within `launchWait`), before Coral's own launch writes.
    func testTheLaunchCommitComesBeforeStartReturns() async throws {
        try mod("clock")
        history.start()
        XCTAssertTrue(history.launchedInTime)
        // Coral's own write right after start: not in the launch commit.
        try mod("clock", view: "export const view = () => 9;")
        await history.settle()
        let entries = try await log()
        let first = try XCTUnwrap(entries.last)
        XCTAssertEqual(first.subject, "Your Coral as it was")
        let kept = await history.store?.data("mods/clock/view.js", at: first.id)
        XCTAssertEqual(kept, Data("export const view = () => null;".utf8))
    }

    private func window() throws -> (WorkspaceUI, WorkspaceModel) {
        let suite = "PartHistoryTests-\(UUID().uuidString)"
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

    private func waitForToast(_ matching: (String) -> Bool) async throws {
        for _ in 0..<200 where !toasts.contains(where: { matching($0.text) }) { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(toasts.contains { matching($0.text) })
    }
}
