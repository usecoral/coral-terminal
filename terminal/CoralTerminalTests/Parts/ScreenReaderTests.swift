import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// Lane F · screen reading (docs/39 section 7): the granted project's own tabs, as plain text, never while a password
/// is typed, never without a yes, every read in the power log with counts and no text. Every tab here is a test's own
/// (`Fake`): nothing reads a real terminal, and every folder and database is a temp one.
@MainActor
final class ScreenReaderTests: XCTestCase {
    /// Two projects' tabs as a window would list them, and what each one's terminal shows.
    @MainActor
    final class Fake {
        var tabs: [ScreenTab] = [
            ScreenTab(id: "t1", project: "p1", isAgent: true),
            ScreenTab(id: "t2", project: "p1", isAgent: false),
            ScreenTab(id: "u1", project: "p2", isAgent: true),
        ]
        var open: (id: String, project: String)? = ("t1", "p1")
        var screens: [String: ScreenText] = [
            "t1": .text("hello from t1\n"),
            "t2": .text("$ ls\nREADME.md\n"),
            "u1": .text("p2's secret plan\n"),
        ]
        /// A copy in no window lists nothing.
        var windowless = false
        /// Every tab whose terminal was looked at, in order.
        private(set) var looked: [String] = []

        var source: ScreenSource {
            ScreenSource(listing: { [unowned self] _, project in
                guard !self.windowless else { return nil }
                return ScreenListing(tabs: self.tabs.filter { $0.project == project }, open: self.open, screen: { [unowned self] tab in
                    self.looked.append(tab)
                    return self.screens[tab] ?? .notDrawn
                })
            })
        }
    }

    private var fake: Fake!
    private var store: MemoryPowerStore!
    private var reader: ScreenReader!
    private var yes = true
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws {
        fake = Fake()
        store = MemoryPowerStore()
        yes = true
        clock = Date(timeIntervalSince1970: 1_800_000_000)
        reader = ScreenReader(source: fake.source)
        reader.hasYes = { [unowned self] _, _ in self.yes }
        let store = store!
        reader.store = { store }
        reader.projectRoot = { "/Users/test/code/" + $0 }
        reader.home = { "/Users/test" }
        reader.now = { [unowned self] in self.clock }
        // Each test reads fresh unless it tests sharing; the budgets have their own test.
        reader.limits.shared = 0
        reader.limits.modReads = 10_000
        reader.limits.allReads = 10_000
    }

    private func manifest(reads: String = #"["screens"]"#) throws -> PartManifest {
        try PartManifest.read(Data(#"{ "id": "peek", "name": "Peek", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "reads": \#(reads) } }"#.utf8))
    }

    private func read(_ which: ScreenReader.Which, lines: Int = 40, project: String = "p1", mod: PartManifest? = nil) throws -> [String: JSONValue] {
        try XCTUnwrap(reader.read(mod: mod ?? manifest(), project: project, place: project, window: nil, which: which, lines: lines))
    }

    private func text(_ value: JSONValue?) -> String? { value?["text"]?.string }
    private func error(_ value: JSONValue?) -> String? { value?["error"]?.string }

    // MARK: Text only

    func testASampleTabsTextArrivesWithoutEscapes() throws {
        fake.screens["t1"] = .text("\u{1B}[1;31mred\u{1B}[0m\r\n\u{1B}]0;title\u{07}ok\u{200B}\u{202E}x\tTab\u{1B}P1;2q\u{1B}\\\u{1B}(B\u{9B}2Jend\u{0}\u{7F}\u{2028}!\n\n   \n")
        let out = try read(.tab("t1"))
        XCTAssertEqual(text(out["t1"]), "red\nokx\tTabend!")
        XCTAssertEqual(out["t1"]?["lines"], .number(2))
        XCTAssertEqual(out["t1"]?["cut"], .bool(false))
        XCTAssertNotNil(out["t1"]?["at"]?.string)
        for scalar in try XCTUnwrap(text(out["t1"])).unicodeScalars where scalar != "\n" && scalar != "\t" {
            XCTAssertFalse([.control, .format, .lineSeparator, .paragraphSeparator].contains(scalar.properties.generalCategory), "\(scalar.value)")
        }
        XCTAssertEqual(Set(out["t1"]?.objectKeys ?? []), ["text", "lines", "at", "cut"], "no colors, cursor, selection or pictures")
    }

    func testOnlyTheLastLinesAskedForComeBack() throws {
        fake.screens["t2"] = .text((1...50).map { "line \($0)" }.joined(separator: "\n"))
        let out = try read(.tab("t2"), lines: 3)
        XCTAssertEqual(text(out["t2"]), "line 48\nline 49\nline 50")
        XCTAssertEqual(out["t2"]?["lines"], .number(3))
        fake.screens["t2"] = .text((1...300).map { "l\($0)" }.joined(separator: "\n"))
        XCTAssertEqual(try read(.tab("t2"), lines: 5000)["t2"]?["lines"], .number(200))
    }

    // MARK: Only the project's own

    func testAnotherProjectsTabIsRefusedEvenWhenTheWindowShowsAll() throws {
        // All: the window's open tab is another project's. Its id is never named.
        fake.open = ("u1", "p2")
        let open = try read(.open)
        XCTAssertEqual(open, ["open": ScreenReader.error(ScreenReader.Words.otherProject)])
        XCTAssertEqual(error(try read(.tab("u1"))["u1"]), ScreenReader.Words.notInProject)
        XCTAssertEqual(Set(try read(.tabs).keys), ["t1", "t2"])
        XCTAssertEqual(Set(try read(.agents).keys), ["t1"])
        XCTAssertFalse(fake.looked.contains("u1"), "another project's terminal is never looked at")
        // Even a listing that names another project's tab under this one is held to the project.
        let leaky = fake.source
        reader.source = ScreenSource(listing: { window, project in
            var listing = leaky.listing(window, project)
            listing?.tabs.append(ScreenTab(id: "u1", project: "p2", isAgent: true))
            return listing
        })
        XCTAssertNil(try read(.tabs)["u1"])
        XCTAssertFalse(fake.looked.contains("u1"))
        reader.source = fake.source
        fake.open = ("t2", "p1")
        XCTAssertEqual(text(try read(.open)["t2"]), "$ ls\nREADME.md")
    }

    /// A copy no window holds reads nothing: no window in front stands in for it.
    func testACopyInNoWindowReadsNothing() throws {
        fake.windowless = true
        XCTAssertNil(reader.read(mod: try manifest(), project: "p1", place: "p1", window: nil, which: .open, lines: 40))
        XCTAssertEqual(fake.looked, [])
    }

    func testSecureInputHidesTheTab() throws {
        fake.screens["t1"] = .password
        let out = try read(.tabs)
        XCTAssertEqual(out["t1"], ScreenReader.error("hidden while a password is typed"))
        XCTAssertEqual(text(out["t2"]), "$ ls\nREADME.md", "the other tab still reads")
        reader.flush()
        XCTAssertTrue(store.uses(mod: "peek", limit: 10).contains { $0.summary.contains("1 hidden for a password") })
    }

    /// An agent's secret question (Coral's `.secret` ask) hides its tab while it is up and for 10 s after it went,
    /// even when it was answered between two reads.
    func testASecretAskHidesItsTabWhileUpAndAWhileAfter() {
        let asks = SecretAsks()
        var now = clock
        asks.now = { now }
        asks.update(asking: ["t1"])
        XCTAssertTrue(asks.hides("t1"))
        XCTAssertFalse(asks.hides("t2"))
        asks.update(asking: [])
        now += 9
        XCTAssertTrue(asks.hides("t1"), "answered a moment ago: what was typed may still show")
        now += 2
        XCTAssertFalse(asks.hides("t1"))
    }

    func testATabNotDrawnThisLaunchSaysSo() throws {
        fake.screens["t2"] = .notDrawn
        XCTAssertEqual(error(try read(.tab("t2"))["t2"]), "not drawn yet")
    }

    func testNoReadWithoutAYesOrThePower() throws {
        yes = false
        XCTAssertEqual(reader.admit(try manifest(), project: "p1", place: "p1"), ScreenReader.Words.noYes)
        yes = true
        XCTAssertEqual(reader.admit(try manifest(reads: #"["git"]"#), project: "p1", place: "p1"), ScreenReader.Words.noPower)
        XCTAssertNil(reader.read(mod: try manifest(reads: #"["git"]"#), project: "p1", place: "p1", window: nil, which: .tabs, lines: 40),
                     "a read holds the power again")
        XCTAssertNil(reader.admit(try manifest(), project: "p1", place: "p1"))
        XCTAssertEqual(fake.looked, [], "admitting looks at no terminal")
        XCTAssertEqual(store.uses(mod: "peek", limit: 10).map(\.outcome), [.refused, .refused])
        // No power log, no read.
        reader.store = { nil }
        XCTAssertEqual(reader.admit(try manifest(), project: "p1", place: "p1"), ScreenReader.Words.noLog)
        XCTAssertNil(reader.read(mod: try manifest(), project: "p1", place: "p1", window: nil, which: .tabs, lines: 40))
    }

    /// Lane E's rule for a project's root holds here too: a project that is the home folder, `~/Library` or a system
    /// folder is never read, and a project with no folder neither.
    func testABroadProjectRootIsNeverAdmitted() throws {
        for root in ["/Users/test", "/", "/Users/test/Library/Keys", "/System/Library", nil] {
            reader.projectRoot = { _ in root }
            XCTAssertNotNil(reader.admit(try manifest(), project: "p1", place: "p1"), root ?? "none")
        }
        reader.projectRoot = { _ in "/Users/test/code/app" }
        XCTAssertNil(reader.admit(try manifest(), project: "p1", place: "p1"))
    }

    /// The refusal's words go to the log as plain words, whatever the folder's name holds.
    func testARefusalsWordsArePlain() throws {
        yes = false
        _ = reader.admit(try manifest(), project: "p1", place: "evil\u{1B}[2J\u{202E}name\nx")
        let line = try XCTUnwrap(store.uses(mod: "peek", limit: 1).first)
        XCTAssertFalse(line.summary.unicodeScalars.contains { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format })
    }

    // MARK: Limits

    func testTheTextIsCutAt32KBKeepingTheEndFromALinesStart() throws {
        let long = (1...200).map { "\($0) " + String(repeating: "é", count: 200) }.joined(separator: "\n")
        fake.screens["t1"] = .text(long)
        let out = try read(.tab("t1"), lines: 200)
        let cut = try XCTUnwrap(text(out["t1"]))
        XCTAssertLessThanOrEqual(cut.utf8.count, 32 * 1024)
        XCTAssertGreaterThan(cut.utf8.count, 31 * 1024)
        XCTAssertEqual(out["t1"]?["cut"], .bool(true))
        XCTAssertTrue(cut.hasSuffix(String(repeating: "é", count: 200)) && cut.contains("200 "), "the end is kept")
        XCTAssertTrue(long.contains("\n" + cut.prefix(while: { $0 != "\n" }) + "\n"), "it starts at a whole line")
        fake.screens["t2"] = .text(String(repeating: "日本", count: 20_000))
        let one = try XCTUnwrap(text(try read(.tab("t2"))["t2"]))
        XCTAssertLessThanOrEqual(one.utf8.count, 32 * 1024)
        XCTAssertTrue(one.hasSuffix("日本"))
    }

    func testSixteenTabsARead() throws {
        fake.tabs = (1...20).map { ScreenTab(id: "t\($0)", project: "p1", isAgent: true) }
        for tab in fake.tabs { fake.screens[tab.id] = .text(tab.id) }
        XCTAssertEqual(try read(.tabs).count, 16)
        XCTAssertEqual(fake.looked.count, 16)
    }

    /// One tab is read once a second whatever asks, and every mod, and all of them, have a budget of reads.
    func testReadsAreSharedAndBudgeted() throws {
        reader.limits.shared = 1
        for _ in 0..<5 { _ = try read(.tabs) }
        XCTAssertEqual(fake.looked.count, 2, "copies and entries share one read a tab")
        clock += 1.5
        _ = try read(.agents)
        XCTAssertEqual(fake.looked.count, 3)
        // The budgets: past them a tab says so, and nothing is read.
        reader.limits.shared = 0
        reader.limits.modReads = 4
        reader.limits.allReads = 6
        clock += 10
        let first = try read(.tabs), second = try read(.tabs), third = try read(.tabs)
        XCTAssertNotNil(text(first["t1"]))
        XCTAssertNotNil(text(second["t2"]))
        XCTAssertEqual(third, ["t1": ScreenReader.error(ScreenReader.Words.busy), "t2": ScreenReader.error(ScreenReader.Words.busy)])
        let other = try manifest().with(id: "other")
        XCTAssertNotNil(text(try read(.tabs, mod: other)["t1"]), "another mod has its own budget")
        XCTAssertEqual(error(try read(.tabs, mod: other)["t1"]), ScreenReader.Words.busy, "and all mods share one")
        clock += 2
        XCTAssertNotNil(text(try read(.tabs)["t1"]), "the budget comes back")
    }

    func testTheEveryFloorAndTheEntrysFields() throws {
        let read = ModData.read(#"""
        { "a": { "screen": "agents", "lines": 40, "every": "1s" }, "b": { "screen": "open", "every": 5 },
          "c": { "screen": "everything" }, "d": { "screen": "tabs", "lines": 900, "every": "soon" } }
        """#)
        let (entries, problems) = ModScreenFeed.entries(read)
        XCTAssertEqual(entries, [
            .init(key: "a", which: .agents, lines: 40, every: 2),
            .init(key: "b", which: .open, lines: 40, every: 5),
            .init(key: "d", which: .tabs, lines: 40, every: nil),
        ])
        XCTAssertEqual(problems, [
            "data.a: every is 2s at least; it reads every 2s",
            #"data.c: screen is "agents", "tabs", "open" or a tab's id (a UUID)"#,
            "data.d: lines is a whole number from 1 to 200; it reads 40",
            #"data.d: every is a time, as "2s", "30s" or "5m"; it reads only when shown and on data.refresh"#,
        ])
        // 0 is under the floor like any other; a UUID is a tab; "t-9" is not.
        let id = "8F6B1E2A-3C4D-4E5F-8A9B-0C1D2E3F4A5B"
        let small = ModData.read(#"{ "e": { "screen": "\#(id)" }, "f": { "screen": "tabs", "every": "0s" }, "g": { "screen": "t-9" }, "h": { "screen": "open", "every": 0 } }"#)
        let (few, said) = ModScreenFeed.entries(small)
        XCTAssertEqual(few, [.init(key: "e", which: .tab(id), lines: 40, every: nil), .init(key: "f", which: .tabs, lines: 40, every: 2),
                             .init(key: "h", which: .open, lines: 40, every: 2)])
        XCTAssertEqual(said, ["data.f: every is 2s at least; it reads every 2s", #"data.g: screen is "agents", "tabs", "open" or a tab's id (a UUID)"#,
                              "data.h: every is 2s at least; it reads every 2s"])
    }

    // MARK: The power log

    func testThePowerLogHasCountsAndNoText() throws {
        let planted = "PLANTED-hunter2-\(UUID().uuidString)"
        fake.screens["t1"] = .text("token: \(planted)\n")
        fake.screens["t2"] = .text("echo \(planted)\n")
        for _ in 0..<3 { _ = try read(.tabs) }
        XCTAssertEqual(store.uses(mod: "peek", limit: 10).count, 1, "the reads after the first are counted, not written one by one")
        // A minute on, what was counted is written though the reads go on.
        clock += 61
        reader.flushDue()
        XCTAssertEqual(store.uses(mod: "peek", limit: 10).count, 2)
        _ = try read(.tabs)
        reader.flush(mod: "peek")
        let uses = store.uses(mod: "peek", limit: 10).reversed().map { $0 }
        XCTAssertEqual(uses.map(\.power), ["reads.screens", "reads.screens", "reads.screens"])
        XCTAssertEqual(uses.map(\.summary), ["screens tabs in p1 · 2 tabs", "screens tabs in p1 · 2 more reads · 4 tabs",
                                             "screens tabs in p1 · 1 more read · 2 tabs"])
        let each = "token: \(planted)".utf8.count + "echo \(planted)".utf8.count
        XCTAssertEqual(uses.map(\.bytes), [each, 2 * each, each])
        let written = String(decoding: try JSONEncoder().encode(uses), as: UTF8.self)
        XCTAssertFalse(written.contains(planted), "never the text")
        XCTAssertFalse(written.contains("hunter2"))
        XCTAssertFalse(written.contains("token"))
        reader.flush()
        XCTAssertEqual(store.uses(mod: "peek", limit: 10).count, 3, "every read is counted once")
    }

    /// Two projects whose folders have the same name are counted apart.
    func testTheLogIsKeyedByTheProjectNotItsFolderName() throws {
        _ = try XCTUnwrap(reader.read(mod: try manifest(), project: "p1", place: "app", window: nil, which: .tabs, lines: 40))
        _ = try XCTUnwrap(reader.read(mod: try manifest(), project: "p2", place: "app", window: nil, which: .tabs, lines: 40))
        XCTAssertEqual(store.uses(mod: "peek", limit: 10).count, 2, "each project's first read is its own line")
    }
}

private extension PartManifest {
    func with(id: String) throws -> PartManifest {
        try PartManifest.read(Data(#"{ "id": "\#(id)", "name": "Other", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "reads": ["screens"] } }"#.utf8))
    }
}

// MARK: The feed, with a real runner

/// A copy on screen with its project's yes reads; without the yes, hidden, or asleep it reads nothing and its data is
/// `{}`. Needs the runner (Debug builds).
@MainActor
final class ModScreenFeedTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!
    private var managers: [PartsManager] = []

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ScreenFeed-\(UUID().uuidString)").resolvingSymlinksInPath()
        folder = ConfigFolder(url: root.appendingPathComponent("App/Parts", isDirectory: true), mirrorsToDatabase: false)
        for project in ["p1", "p2"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(project), withIntermediateDirectories: true)
        }
        try folder.prepare()
    }

    override func tearDown() async throws {
        for manager in managers {
            manager.stop()
            for id in manager.parts.keys { await manager.client.unload(part: id) }
        }
        managers = []
        try? FileManager.default.removeItem(at: root)
    }

    private static let view = """
    import { text } from "coral/primitives";
    export const data = { s: { screen: "tabs", lines: 40, every: "1s" } };
    export function onEvent(name) { if (name === "keep") localStorage.setItem("seen", "something it read"); }
    export function view({ s, stored }) { return text(JSON.stringify(s ?? null) + " kept " + JSON.stringify(stored ?? {})); }
    """

    private func setUpMod(_ store: MemoryPowerStore) async throws -> (PartsManager, ModScreenFeed, ScreenReaderTests.Fake) {
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
        let manager = PartsManager(folder: folder, client: PartsRunnerClient())
        manager.broker = PartBroker(store: store)
        let root = root!
        manager.projectFolder = { root.appendingPathComponent($0).path }
        await manager.client.setPacing(.zero)
        managers.append(manager)
        let part = folder.url.appendingPathComponent("mods/peek")
        try FileManager.default.createDirectory(at: part, withIntermediateDirectories: true)
        try #"{ "id": "peek", "name": "Peek", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "reads": ["screens"] } }"#
            .write(to: part.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        try Self.view.write(to: part.appendingPathComponent("view.js"), atomically: true, encoding: .utf8)
        let feed = try XCTUnwrap(ModScreenFeed.of(manager))
        let fake = ScreenReaderTests.Fake()
        feed.reader.source = fake.source
        manager.scan()
        await manager.settle()
        await manager.idle()
        return (manager, feed, fake)
    }

    private func until(_ manager: PartsManager, _ holds: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !holds() {
            guard ContinuousClock.now < deadline else {
                XCTFail("did not hold within 5 s", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
            await manager.idle()
        }
    }

    private func shown(_ manager: PartsManager) -> String? { manager.tree(at: PartPlace(id: "peek"))?["text"]?.string }

    /// A project whose folder is the home folder never starts a clock, yes or not (Lane E's root rule).
    func testABroadRootStartsNoClock() async throws {
        let store = MemoryPowerStore()
        let (manager, feed, fake) = try await setUpMod(store)
        let home = root.appendingPathComponent("p2").path
        manager.broker?.home = home
        let manifest = try XCTUnwrap(manager.manifest(of: "peek"))
        guard case .success = manager.broker?.grant(manifest, project: home, programs: [:]) else { return XCTFail("no grant") }
        manager.setData(.object(["project": .object(["name": .string("p2")])]), at: PartPlace(id: "peek"), project: "p2")
        manager.appeared(PartPlace(id: "peek"))
        await manager.idle()
        XCTAssertNil(feed.specs["peek"])
        XCTAssertFalse(feed.ticking("peek"))
        XCTAssertEqual(fake.looked, [])
        XCTAssertTrue(PartFiles.logText(for: "peek", in: folder)?.contains("Your home folder is never handed to a mod") == true)
    }

    /// A clock that sees the same text again draws nothing: only `at` changed.
    func testTheSameTextAgainIsNoChange() {
        let a: JSONValue = .object(["t1": .object(["text": .string("x"), "lines": .number(1), "at": .string("1"), "cut": .bool(false)])])
        let b: JSONValue = .object(["t1": .object(["text": .string("x"), "lines": .number(1), "at": .string("2"), "cut": .bool(false)])])
        let c: JSONValue = .object(["t1": .object(["text": .string("y"), "lines": .number(1), "at": .string("2"), "cut": .bool(false)])])
        XCTAssertEqual(ModScreenFeed.withoutTimes(a), ModScreenFeed.withoutTimes(b))
        XCTAssertNotEqual(ModScreenFeed.withoutTimes(a), ModScreenFeed.withoutTimes(c))
    }

    func testNoReadWithoutAYesThenTheProjectsTabsWithOne() async throws {
        let store = MemoryPowerStore()
        let (manager, feed, fake) = try await setUpMod(store)
        var waits: [Double] = []
        feed.sleep = { seconds in
            waits.append(seconds)
            throw CancellationError()
        }
        manager.setData(.object(["project": .object(["name": .string("p1")])]), at: PartPlace(id: "peek"), project: "p1")
        manager.appeared(PartPlace(id: "peek"))
        try await until(manager) { self.shown(manager)?.hasPrefix(#"{} kept"#) == true }
        XCTAssertEqual(feed.reads["peek"], nil, "no read without a yes")
        XCTAssertEqual(fake.looked, [])
        XCTAssertFalse(feed.ticking("peek"))

        // The yes: it reads this project's tabs, and only them.
        let manifest = try XCTUnwrap(manager.manifest(of: "peek"))
        guard case .success = manager.broker?.grant(manifest, project: root.appendingPathComponent("p1").path, programs: [:]) else {
            return XCTFail("no grant")
        }
        try await until(manager) { self.shown(manager)?.contains("hello from t1") == true }
        XCTAssertTrue(shown(manager)?.contains("README.md") == true)
        XCTAssertFalse(shown(manager)?.contains("secret plan") == true)
        XCTAssertFalse(fake.looked.contains("u1"))
        // `every: "1s"` waits 2 s, the floor.
        XCTAssertEqual(try XCTUnwrap(waits.first), 2, accuracy: 0.1)
        XCTAssertTrue(PartFiles.logText(for: "peek", in: folder)?.contains("data.s: every is 2s at least") == true)
        XCTAssertEqual(store.uses(mod: "peek", limit: 10).first?.power, "reads.screens")

        // A refresh reads again; one right after it doesn't.
        XCTAssertTrue(feed.refresh("peek", key: "s"))
        XCTAssertFalse(feed.refresh("peek", key: "s"))
        try await until(manager) { (feed.reads["peek"] ?? 0) >= 2 }
        // What it read, kept.
        manager.receive(.event("keep", payload: .null), from: "peek")
        try await until(manager) { self.shown(manager)?.contains("something it read") == true }

        // Hidden: the clock stops and what it read is dropped.
        manager.disappeared(PartPlace(id: "peek"))
        XCTAssertNil(feed.specs["peek"])
        XCTAssertFalse(feed.ticking("peek"))
        let copy = try XCTUnwrap(manager.modCopy("peek"))
        XCTAssertEqual(feed.values(for: copy), ["s": .object([:])])

        // Shown again: what the last showing counted is gone, so a refresh reads at once.
        manager.appeared(PartPlace(id: "peek"))
        XCTAssertNil(feed.reads["peek"])
        XCTAssertTrue(feed.refresh("peek", key: "s"))
        manager.disappeared(PartPlace(id: "peek"))

        // Shown again but asleep: nothing.
        manager.feed.setAsleep(true)
        manager.appeared(PartPlace(id: "peek"))
        XCTAssertNil(feed.specs["peek"])
        manager.feed.setAsleep(false)
        XCTAssertNotNil(feed.specs["peek"])

        // The yes taken back: it stops, and what it kept is forgotten, since it may hold what it read.
        var takenBack: [String] = []
        manager.whenYesTakenBack { takenBack.append($0) }
        manager.broker?.revoke("peek", project: root.appendingPathComponent("p1").path)
        try await until(manager) { feed.specs["peek"] == nil }
        XCTAssertEqual(feed.values(for: copy), ["s": .object([:])])
        XCTAssertEqual(takenBack, ["peek"])
        try await until(manager) { self.shown(manager)?.hasSuffix("kept {}") == true }
    }
}

private extension JSONValue {
    var objectKeys: [String]? { if case .object(let o) = self { Array(o.keys) } else { nil } }
}
