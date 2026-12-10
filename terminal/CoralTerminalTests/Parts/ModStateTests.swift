import CoralKit
import CoralParts
import GRDB
import XCTest
@testable import CoralTerminal

/// Lane C · K4 (docs/39 section 4): `localStorage` kept per copy in `mod_store`, `shared` within one mod, channels
/// that belong to their publisher and stay in its project, their limits, forgetting, and the card's lines for channels.
/// Every test has its own temp folder and database; nothing reads the person's own.
@MainActor
final class ModStateTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!
    private var managers: [PartsManager] = []
    private let flushDelay = ModStore.flushDelay

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ModState-\(UUID().uuidString)").resolvingSymlinksInPath()
        folder = ConfigFolder(url: root.appendingPathComponent("App/Parts", isDirectory: true), mirrorsToDatabase: false)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for project in ["p1", "p2"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(project), withIntermediateDirectories: true)
        }
        try folder.prepare()
    }

    override func tearDown() async throws {
        ModStore.flushDelay = flushDelay
        for manager in managers {
            manager.stop()
            for id in manager.parts.keys { await manager.client.unload(part: id) }
        }
        managers = []
        try? FileManager.default.removeItem(at: root)
    }

    private func makeManager(store: ModPowerStore? = nil) async throws -> PartsManager {
        let made = PartsManager(folder: folder, client: PartsRunnerClient())
        if let store { made.broker = PartBroker(store: store) }
        let root = root!
        made.projectFolder = { root.appendingPathComponent($0).path }
        await made.client.setPacing(.zero)
        managers.append(made)
        return made
    }

    private func needsRunner() throws {
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
    }

    private func write(_ id: String, view: String = ModStateTests.keeper, manifest extra: String = "") throws {
        let part = folder.url.appendingPathComponent("mods/\(id)")
        try FileManager.default.createDirectory(at: part, withIntermediateDirectories: true)
        try #"{ "id": "\#(id)", "name": "State", "kind": "mod", "version": "1.0.0", "api": 1\#(extra) }"#
            .write(to: part.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        try view.write(to: part.appendingPathComponent("view.js"), atomically: true, encoding: .utf8)
    }

    private func scan(_ manager: PartsManager) async {
        manager.scan()
        await manager.settle()
        await manager.idle()
    }

    /// Shows a copy in a project.
    private func show(_ manager: PartsManager, _ place: PartPlace, in project: String = "p1") {
        manager.setData(.object(["project": .object(["name": .string(project)])]), at: place, project: project)
        manager.appeared(place)
    }

    private func grant(_ manager: PartsManager, _ id: String, in project: String = "p1") throws {
        let manifest = try XCTUnwrap(manager.manifest(of: id))
        guard case .success = manager.broker?.grant(manifest, project: root.appendingPathComponent(project).path, programs: [:]) else {
            return XCTFail("no grant for \(id)")
        }
    }

    private func shown(_ manager: PartsManager, _ place: PartPlace) -> String? {
        manager.tree(at: place)?["text"]?.string
    }

    private func shown(_ manager: PartsManager, _ id: String) -> String? { shown(manager, PartPlace(id: id)) }

    private func until(_ manager: PartsManager, timeout: Duration = .seconds(5), _ holds: @MainActor () -> Bool,
                       file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + timeout
        while !holds() {
            guard ContinuousClock.now < deadline else {
                XCTFail("did not hold within \(timeout)", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
            await manager.idle()
        }
    }

    private func log(_ id: String) -> String { PartFiles.logText(for: id, in: folder) ?? "" }

    private func flush() { NotificationCenter.default.post(name: ModStore.flushNow, object: nil) }

    /// Keeps on "keep", forgets on "forget", shares on "share", publishes on "publish", and on "echo" takes what it
    /// reads into its state; draws what it reads back.
    private static let keeper = """
    import { text } from "coral/primitives";
    import { setShared, shared, publish } from "coral/host";
    export const state = { echo: null };
    export function onEvent(name, payload, state) {
      if (name === "keep") localStorage.setItem("where", String(payload));
      if (name === "forget") localStorage.removeItem("where");
      if (name === "share") setShared("sel", payload);
      if (name === "publish") publish(payload.channel, payload.value);
      if (name === "echo") return { echo: [localStorage.getItem("where"), shared("sel") ?? null] };
    }
    export function view({ stored, channels, state }) {
      const sorted = channels ? Object.fromEntries(Object.keys(channels).sort().map((k) => [k, channels[k]])) : null;
      const seen = [localStorage.getItem("where"), shared("sel") ?? null, sorted, Object.keys(stored ?? {}).sort()];
      return text(JSON.stringify(state.echo ? [...seen, state.echo] : seen));
    }
    """

    private func context(_ mod: String, copy: String? = nil, project: String? = "p1", manifest: PartManifest? = nil,
                         channels: String = "") throws -> ModEffectContext {
        let manifest = try manifest
            ?? PartManifest.read(Data(#"{ "id": "\#(mod)", "name": "S", "kind": "mod", "version": "1.0.0", "api": 1\#(channels) }"#.utf8))
        return ModEffectContext(mod: mod, copy: copy ?? mod, event: "tick", activation: nil, project: project, window: nil, manifest: manifest,
                                stale: false, answer: { _, _ in false })
    }

    private func set(_ key: String, _ value: String) -> ModEffect {
        ModEffect(kind: "store.set", args: ["key": .string(key), "value": .string(value)])
    }

    private func publish(_ channel: String, _ value: JSONValue) -> ModEffect {
        ModEffect(kind: "channel.publish", args: ["channel": .string(channel), "value": value])
    }

    private func rows(_ db: TerminalDatabase) throws -> [String] {
        try db.writer.read { try String.fetchAll($0, sql: "SELECT mod || '/' || copy || '/' || key || '=' || value FROM mod_store ORDER BY 1") }
    }

    private func seed(_ db: TerminalDatabase, mods: [String]) throws {
        try db.writer.write { db in
            for mod in mods {
                try db.execute(sql: "INSERT INTO mod_store (mod, copy, key, value, updated) VALUES (?, '_', 'a', '1', 0)", arguments: [mod])
                try db.execute(sql: "INSERT INTO mod_consent (mod, power) VALUES (?, 'notify')", arguments: [mod])
            }
        }
    }

    // MARK: localStorage

    /// A value set in one launch is read in the next: a fresh manager over the same database file, the write having
    /// gone through on quit. `getItem` reads it in view() with no wait, from `stored`; removing it forgets it there too.
    func testAValueKeptInOneLaunchIsReadInTheNext() async throws {
        try needsRunner()
        let file = root.appendingPathComponent("terminal.sqlite")
        var db: TerminalDatabase? = try TerminalDatabase(fileURL: file)
        let first = try await makeManager(store: try XCTUnwrap(db))
        try write("keeps")
        await scan(first)
        first.appeared(PartPlace(id: "keeps"))
        await first.idle()
        XCTAssertEqual(shown(first, "keeps"), #"[null,null,{},[]]"#)
        first.receive(.event("keep", payload: .number(42)), from: "keeps")
        try await until(first) { self.shown(first, "keeps") == #"["42",null,{},["where"]]"# }
        // Coral quits: what waited is written.
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
        first.stop()
        await first.client.unload(part: "keeps")
        try db?.close()
        db = nil

        let reopened = try TerminalDatabase(fileURL: file)
        XCTAssertEqual(try rows(reopened), ["keeps/_/where=42"], "the view's own copy is _")
        let next = try await makeManager(store: reopened)
        await scan(next)
        next.appeared(PartPlace(id: "keeps"))
        await next.idle()
        XCTAssertEqual(shown(next, "keeps"), #"["42",null,{},["where"]]"#)
        next.receive(.event("forget", payload: .null), from: "keeps")
        try await until(next) { self.shown(next, "keeps") == #"[null,null,{},[]]"# }
        flush()
        XCTAssertEqual(try rows(reopened), [])
    }

    /// Each block keeps its own under a key that holds across launches and windows: its id; its place in the tree
    /// when it has none (the root's is never the view's own `_`); a menu, the notices and a header without the
    /// window's serial. Another mod's are never another's.
    func testEachCopyKeepsItsOwnUnderAStableKey() async throws {
        XCTAssertEqual(ModStore.copyKey(block: nil), "_")
        XCTAssertEqual(ModStore.copyKey(block: "minimap"), "minimap")
        XCTAssertEqual(ModStore.copyKey(block: "_"), "@_", "a root block with no id is not the view's own copy")
        XCTAssertEqual(ModStore.copyKey(block: "_0_1"), "@_0_1")
        XCTAssertEqual(ModStore.copyKey(block: "_m_3"), "@_m")
        XCTAssertEqual(ModStore.copyKey(block: "_n_12"), "@_n")
        XCTAssertEqual(ModStore.copyKey(block: "_h0_7"), "@_h0")
        XCTAssertEqual(ModStore.copyKey(block: "_h1_7"), "@_h1")
        XCTAssertEqual(ModStore.copyKey(block: "_m_x"), "@_m_x")
        let db = try TerminalDatabase.inMemory()
        let made = try await makeManager(store: db)
        XCTAssertEqual(made.dispatch([set("a", "1")], try context("map")), [.done])
        XCTAssertEqual(made.dispatch([set("a", "2")], try context("map", copy: "map.b.minimap")), [.done])
        XCTAssertEqual(made.dispatch([set("a", "3")], try context("map", copy: "map.b._m_1")), [.done])
        XCTAssertEqual(made.dispatch([set("a", "4")], try context("map", copy: "map.b._m_2")), [.done], "another window's menu: the same key")
        XCTAssertEqual(made.dispatch([set("a", "5")], try context("map", copy: "map.b._")), [.done])
        XCTAssertEqual(made.dispatch([set("a", "6")], try context("other")), [.done])
        flush()
        XCTAssertEqual(try rows(db), ["map/@_/a=5", "map/@_m/a=4", "map/_/a=1", "map/minimap/a=2", "other/_/a=6"])
        let remove = ModEffect(kind: "store.remove", args: ["key": .string("a")])
        XCTAssertEqual(made.dispatch([remove], try context("map", copy: "map.b.minimap")), [.done])
        flush()
        XCTAssertEqual(try rows(db), ["map/@_/a=5", "map/@_m/a=4", "map/_/a=1", "other/_/a=6"])
    }

    /// Writes wait in memory and go to the database together, within the flush delay or at once on quit; a key is
    /// kept as NFC, so the same key typed two ways is one row.
    func testWritesWaitAndGoTogether() async throws {
        ModStore.flushDelay = .seconds(600)
        let db = try TerminalDatabase.inMemory()
        let made = try await makeManager(store: db)
        let decomposed = "caf\u{65}\u{301}", composed = "caf\u{e9}"
        XCTAssertEqual(made.dispatch([set(decomposed, "1"), set(composed, "2"), set("b", "3")], try context("waits")), [.done, .done, .done])
        XCTAssertEqual(try rows(db), [], "nothing written yet")
        flush()
        XCTAssertEqual(try rows(db), ["waits/_/b=3", "waits/_/\(composed)=2"])
        // A short delay writes on its own.
        ModStore.flushDelay = .milliseconds(20)
        XCTAssertEqual(made.dispatch([set("b", "4")], try context("waits")), [.done])
        let deadline = ContinuousClock.now + .seconds(5)
        while try rows(db).contains("waits/_/b=3"), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(try rows(db), ["waits/_/b=4", "waits/_/\(composed)=2"])
    }

    /// A mod whose kept values can't be read keeps nothing new: the write is refused, never counted from zero.
    func testAStoreThatCantBeReadKeepsNothingNew() async throws {
        let db = try TerminalDatabase.inMemory()
        let made = try await makeManager(store: db)
        try FileManager.default.createDirectory(at: folder.url.appendingPathComponent("mods/blind"), withIntermediateDirectories: true)
        try db.close()
        XCTAssertEqual(made.dispatch([set("a", "1")], try context("blind")), [.refused("what it kept could not be read, so nothing new is kept")])
        XCTAssertTrue(log("blind").contains("store.set was not done: what it kept could not be read"))
    }

    /// 64 KB a value, a key of 1 to 1,024 bytes, 1 MB a mod in all (another mod's don't count); each write past one is
    /// refused and written to the mod's `.log`, and what was kept stays.
    func testWhatAModKeepsHasLimits() async throws {
        let db = try TerminalDatabase.inMemory()
        let made = try await makeManager(store: db)
        try FileManager.default.createDirectory(at: folder.url.appendingPathComponent("mods/big"), withIntermediateDirectories: true)
        let value = String(repeating: "x", count: ModStore.valueBytes)
        XCTAssertEqual(made.dispatch([set("v", value)], try context("big")), [.done])
        XCTAssertEqual(made.dispatch([set("v", value + "x")], try context("big")), [.refused("a kept value is at most 64 KB")])
        // A character of several bytes counts as its bytes.
        XCTAssertEqual(made.dispatch([set("v", String(repeating: "é", count: ModStore.valueBytes / 2 + 1))], try context("big")),
                       [.refused("a kept value is at most 64 KB")])
        XCTAssertEqual(made.dispatch([set("", "1")], try context("big")), [.refused("a key is 1 to 1024 bytes")])
        XCTAssertEqual(made.dispatch([set(String(repeating: "k", count: 1025), "1")], try context("big")), [.refused("a key is 1 to 1024 bytes")])
        // Fifteen values of 64 KB and their keys fit; the sixteenth is past 1 MB.
        for n in 1..<15 { XCTAssertEqual(made.dispatch([set("v\(n)", value)], try context("big", copy: "big.b.c\(n % 3)")), [.done], "\(n)") }
        XCTAssertEqual(made.dispatch([set("v15", value)], try context("big")), [.refused("a mod keeps at most 1 MB in all")])
        // Writing over a value counts what it replaces, not both; removing one frees its room.
        XCTAssertEqual(made.dispatch([set("v", String(value.dropLast(10)))], try context("big")), [.done])
        XCTAssertEqual(made.dispatch([set("v", value)], try context("big")), [.done])
        XCTAssertEqual(made.dispatch([set("v", value)], try context("small")), [.done], "another mod's are its own")
        XCTAssertEqual(made.dispatch([ModEffect(kind: "store.remove", args: ["key": .string("v")]), set("v15", value)], try context("big")),
                       [.done, .done])
        XCTAssertTrue(log("big").contains("store.set was not done: a mod keeps at most 1 MB in all"))
        XCTAssertTrue(log("big").contains("store.set was not done: a kept value is at most 64 KB"))
        flush()
        XCTAssertEqual(try rows(db).filter { $0.hasPrefix("big/") }.count, 15)
    }

    /// Removing the mod empties its rows in `mod_store` (a write still waiting is never written back), and what it
    /// shared and published goes with it; taking its yes back doesn't. Back under the same name, it starts from nothing.
    func testRemovingTheModForgetsWhatItKept() async throws {
        try needsRunner()
        ModStore.flushDelay = .seconds(600)
        let db = try TerminalDatabase.inMemory()
        let made = try await makeManager(store: db)
        try write("gone", manifest: #", "channels": { "publish": ["gone/selected"] }"#)
        try write("stays", manifest: #", "channels": { "subscribe": ["gone/selected"] }"#)
        await scan(made)
        for id in ["gone", "stays"] { show(made, PartPlace(id: id)) }
        try grant(made, "stays")
        made.receive(.event("keep", payload: .number(1)), from: "gone")
        made.receive(.event("keep", payload: .number(2)), from: "stays")
        made.receive(.event("share", payload: .string("a")), from: "gone")
        made.receive(.event("publish", payload: .object(["channel": .string("gone/selected"), "value": .number(412)])), from: "gone")
        try await until(made) { self.shown(made, "stays") == #"["2",null,{"gone/selected":412},["where"]]"# }
        flush()
        made.broker?.revoke("gone")
        XCTAssertEqual(try rows(db), ["gone/_/where=1", #"gone/~shared/sel="a""#, "stays/_/where=2"], "taking a yes back keeps them")
        // One more write that waits when the mod goes.
        made.receive(.event("keep", payload: .number(3)), from: "gone")
        await made.idle()
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("mods/gone"))
        await scan(made)
        flush()
        XCTAssertEqual(try rows(db), ["stays/_/where=2"])
        try await until(made) { self.shown(made, "stays") == #"["2",null,{"gone/selected":null},["where"]]"# }
        try write("gone")
        await scan(made)
        show(made, PartPlace(id: "gone"))
        await made.idle()
        XCTAssertEqual(shown(made, "gone"), #"[null,null,{},[]]"#)
    }

    /// The launch's first scan forgets what is kept for a mod whose folder went while Coral was closed: kept values,
    /// grants and consent; the mods still there keep theirs. Not when the mods folder can't be listed.
    func testAModGoneWhileClosedIsForgottenAtLaunch() async throws {
        let db = try TerminalDatabase.inMemory()
        try seed(db, mods: ["gone", "here"])
        try? FileManager.default.removeItem(at: folder.url.appendingPathComponent("mods"))
        let unlisted = try await makeManager(store: db)
        unlisted.forgetsMissingMods = true
        await scan(unlisted)
        XCTAssertEqual(try rows(db).count, 2, "no mods folder to list: nothing is forgotten")
        try write("here")
        let made = try await makeManager(store: db)
        XCTAssertFalse(made.forgetsMissingMods, "a test folder never forgets on its own")
        made.forgetsMissingMods = true
        await scan(made)
        XCTAssertEqual(try rows(db), ["here/_/a=1"])
        XCTAssertEqual(db.consented(mod: "gone"), [])
        XCTAssertEqual(db.consented(mod: "here"), ["notify"])
    }

    /// setItem in view() throws "view only draws", through the manager too: the view shows its problem, nothing is kept.
    func testSetItemInViewThrows() async throws {
        try needsRunner()
        let db = try TerminalDatabase.inMemory()
        let made = try await makeManager(store: db)
        try write("drawset", view: """
        import { text } from "coral/primitives";
        export function view() { localStorage.setItem("x", "1"); return text("x"); }
        """)
        await scan(made)
        made.appeared(PartPlace(id: "drawset"))
        await made.idle()
        XCTAssertNotNil(made.parts["drawset"]?.problem)
        XCTAssertTrue((PartFiles.errorText(for: "drawset", in: folder) ?? "").contains("view only draws"))
        flush()
        XCTAssertEqual(try rows(db), [])
    }

    /// An event that waited behind another reads what that one kept and shared, before any draw between them.
    func testAQueuedEventReadsWhatAnEarlierOneWrote() async throws {
        try needsRunner()
        let made = try await makeManager(store: try TerminalDatabase.inMemory())
        try write("queued")
        await scan(made)
        made.appeared(PartPlace(id: "queued"))
        await made.idle()
        made.receive(.event("keep", payload: .number(7)), from: "queued")
        made.receive(.event("share", payload: .number(8)), from: "queued")
        made.receive(.event("echo", payload: .null), from: "queued")
        await made.idle()
        XCTAssertEqual(shown(made, "queued"), #"["7",8,{},["where"],["7",8]]"#)
    }

    // MARK: shared

    /// Two blocks of one mod and its own copy see one `shared`; another mod doesn't. It is kept beside the copies'
    /// own, under `~shared`, and null forgets it there too.
    func testTheCopiesOfOneModShareAndNoOtherMod() async throws {
        try needsRunner()
        let db = try TerminalDatabase.inMemory()
        let made = try await makeManager(store: db)
        try write("minimap")
        try write("stranger")
        await scan(made)
        let one = PartPlace(id: "minimap", block: "map"), two = PartPlace(id: "minimap", block: "camera")
        made.holdBlocks([one: nil, two: nil])
        for place in [one, two, PartPlace(id: "minimap"), PartPlace(id: "stranger")] { made.appeared(place) }
        await made.idle()
        made.receive(.event("share", payload: .array([.number(3), .number(4)])), from: one.name)
        made.receive(.event("keep", payload: .string("a")), from: one.name)
        let both = #"[null,[3,4],{},[]]"#
        try await until(made) { self.shown(made, two) == both && self.shown(made, "minimap") == both }
        XCTAssertEqual(shown(made, one), #"["a",[3,4],{},["where"]]"#, "its own kept value is the block's alone")
        XCTAssertEqual(shown(made, "stranger"), #"[null,null,{},[]]"#)
        flush()
        XCTAssertEqual(try rows(db), ["minimap/map/where=a", "minimap/~shared/sel=[3,4]"])
        made.receive(.event("share", payload: .null), from: two.name)
        try await until(made) { self.shown(made, one) == #"["a",null,{},["where"]]"# }
        flush()
        XCTAssertEqual(try rows(db), ["minimap/map/where=a"])
    }

    /// What a mod shared in one launch every copy reads in the next, as herdr keeps it (a gallery watchlist), before
    /// anything is shared again.
    func testWhatAModSharedIsReadInTheNextLaunch() async throws {
        try needsRunner()
        let file = root.appendingPathComponent("terminal.sqlite")
        var db: TerminalDatabase? = try TerminalDatabase(fileURL: file)
        let first = try await makeManager(store: try XCTUnwrap(db))
        try write("watch")
        await scan(first)
        first.appeared(PartPlace(id: "watch"))
        await first.idle()
        first.receive(.event("share", payload: .object(["symbols": .array([.string("AAPL")])])), from: "watch")
        try await until(first) { self.shown(first, "watch") == #"[null,{"symbols":["AAPL"]},{},[]]"# }
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
        first.stop()
        await first.client.unload(part: "watch")
        try db?.close()
        db = nil

        let reopened = try TerminalDatabase(fileURL: file)
        let next = try await makeManager(store: reopened)
        await scan(next)
        let block = PartPlace(id: "watch", block: "side")
        next.holdBlocks([block: nil])
        for place in [PartPlace(id: "watch"), block] { next.appeared(place) }
        await next.idle()
        let kept = #"[null,{"symbols":["AAPL"]},{},[]]"#
        XCTAssertEqual(shown(next, "watch"), kept)
        XCTAssertEqual(shown(next, block), kept, "every copy reads it")
        XCTAssertEqual(try rows(reopened), [#"watch/~shared/sel={"symbols":["AAPL"]}"#])
    }

    /// 256 KB a mod in all, each key with its value's JSON; null forgets a key and frees its room.
    func testWhatAModSharesHasALimit() async throws {
        let made = try await makeManager()
        func share(_ key: String, _ value: JSONValue) -> ModEffect { ModEffect(kind: "shared.set", args: ["key": .string(key), "value": value]) }
        let big = JSONValue.string(String(repeating: "x", count: 100 * 1024))
        XCTAssertEqual(made.dispatch([share("a", big), share("b", big)], try context("sharer")), [.done, .done])
        XCTAssertEqual(made.dispatch([share("c", big)], try context("sharer")), [.refused("a mod shares at most 256 KB in all")])
        XCTAssertEqual(made.dispatch([share("c", big)], try context("another")), [.done], "another mod's room is its own")
        XCTAssertEqual(made.dispatch([share("a", .null), share("c", big)], try context("sharer")), [.done, .done])
        XCTAssertEqual(made.dispatch([share("b", .string("small")), share("a", big)], try context("sharer")), [.done, .done], "a smaller value frees room")
        XCTAssertEqual(made.dispatch([share(String(repeating: "k", count: 1025), .number(1))], try context("sharer")),
                       [.refused("a key is 1 to 1024 bytes")])
    }

    // MARK: Channels

    /// A value stays in the publisher's project: a subscriber's copy there reads it once it has its yes there (the card
    /// names the channel); a copy in another project, or without its yes, reads null. A mod that didn't subscribe
    /// reads nothing.
    func testAChannelStaysInItsProjectAndNeedsTheSubscribersYes() async throws {
        try needsRunner()
        let made = try await makeManager(store: try TerminalDatabase.inMemory())
        try write("prs", manifest: #", "channels": { "publish": ["prs/selected"] }"#)
        try write("detail", manifest: #", "channels": { "subscribe": ["prs/selected", "agents/picked"] }"#)
        try write("deaf")
        await scan(made)
        let elsewhere = PartPlace(id: "detail", block: "other")
        made.holdBlocks([elsewhere: nil])
        for id in ["prs", "detail", "deaf"] { show(made, PartPlace(id: id)) }
        show(made, elsewhere, in: "p2")
        await made.idle()
        XCTAssertTrue(try XCTUnwrap(made.manifest(of: "detail")).asksConsent, "subscribing is on the card")
        made.receive(.event("publish", payload: .object(["channel": .string("prs/selected"), "value": .number(412)])), from: "prs")
        await made.idle()
        let none = #"[null,null,{"agents/picked":null,"prs/selected":null},[]]"#
        XCTAssertEqual(shown(made, "detail"), none, "no yes yet")
        try grant(made, "detail", in: "p1")
        try grant(made, "detail", in: "p2")
        try await until(made) { self.shown(made, "detail") == #"[null,null,{"agents/picked":null,"prs/selected":412},[]]"# }
        XCTAssertEqual(shown(made, elsewhere), none, "another project's copy")
        XCTAssertEqual(shown(made, "deaf"), #"[null,null,{},[]]"#, "it didn't subscribe")
        // Its yes taken back here: it reads null again.
        made.broker?.revoke("detail", project: root.appendingPathComponent("p1").path)
        try await until(made) { self.shown(made, "detail") == none }
    }

    /// A channel is its publisher's: another mod can't publish on it even if its manifest says so, nor on one it
    /// doesn't declare; a copy with no project shares with none. Refusals go to the publisher's `.log`.
    func testOnlyAChannelsPublisherPublishesOnIt() async throws {
        try needsRunner()
        let made = try await makeManager(store: try TerminalDatabase.inMemory())
        try write("prs", manifest: #", "channels": { "publish": ["prs/selected"] }"#)
        try write("liar")
        await scan(made)
        show(made, PartPlace(id: "liar"))
        await made.idle()
        let forged = try PartManifest.read(Data(#"{ "id": "liar", "name": "L", "kind": "mod", "version": "1.0.0", "api": 1, "channels": { "subscribe": [] } }"#.utf8))
        var claims = forged
        claims.channels.publish = ["prs/selected"]
        XCTAssertEqual(made.dispatch([publish("prs/selected", .number(1))], try context("liar", manifest: claims)),
                       [.refused("prs/selected is another mod's channel")])
        XCTAssertEqual(made.dispatch([publish("liar/other", .number(1))], try context("liar", manifest: forged)),
                       [.refused("liar/other is not under channels.publish in mod.json")])
        let own = try XCTUnwrap(made.manifest(of: "prs"))
        XCTAssertEqual(made.dispatch([publish("prs/selected", .number(1))], try context("prs", project: nil, manifest: own)),
                       [.refused("this copy shows no project, so it shares with none")])
        made.receive(.event("publish", payload: .object(["channel": .string("prs/selected"), "value": .number(1)])), from: "liar")
        try await until(made) { self.log("liar").contains("prs/selected is another mod's channel") }
    }

    /// A publisher's values go when it loses its yes in that project, and when a new version no longer publishes on
    /// the channel; a publisher that reads anything asks before it shares (its card names the channel).
    func testAValueGoesWithItsPublishersYesAndChannel() async throws {
        try needsRunner()
        let made = try await makeManager(store: try TerminalDatabase.inMemory())
        try write("git-pub", manifest: #", "powers": { "reads": ["git"] }, "channels": { "publish": ["git-pub/branch"] }"#)
        try write("sub", manifest: #", "channels": { "subscribe": ["git-pub/branch"] }"#)
        await scan(made)
        for id in ["git-pub", "sub"] { show(made, PartPlace(id: id)) }
        try grant(made, "sub")
        await made.idle()
        let manifest = try XCTUnwrap(made.manifest(of: "git-pub"))
        XCTAssertTrue(manifest.asksConsent)
        XCTAssertEqual(made.dispatch([publish("git-pub/branch", .string("main"))], try context("git-pub", manifest: manifest)),
                       [.refused("it has no yes in this project yet")])
        try grant(made, "git-pub")
        XCTAssertEqual(made.dispatch([publish("git-pub/branch", .string("main"))], try context("git-pub", manifest: manifest)), [.done])
        try await until(made) { self.shown(made, "sub") == #"[null,null,{"git-pub/branch":"main"},[]]"# }
        made.broker?.revoke("git-pub")
        try await until(made) { self.shown(made, "sub") == #"[null,null,{"git-pub/branch":null},[]]"# }
        // A yes again, a value again; then a version that no longer publishes on it.
        try grant(made, "git-pub")
        await made.idle()
        XCTAssertEqual(made.dispatch([publish("git-pub/branch", .string("dev"))], try context("git-pub", manifest: manifest)), [.done])
        try await until(made) { self.shown(made, "sub") == #"[null,null,{"git-pub/branch":"dev"},[]]"# }
        try write("git-pub", manifest: #", "powers": { "reads": ["git"] }"#)
        await scan(made)
        try await until(made) { self.shown(made, "sub") == #"[null,null,{"git-pub/branch":null},[]]"# }
    }

    /// A value is at most 64 KB and a mod's values at most 256 KB in all; a channel takes 10 a second and a mod 20,
    /// the latest waiting one winning, even when the main actor was too busy to send the waiting one in time.
    func testAChannelHasLimitsAndTheLatestWins() async throws {
        try needsRunner()
        let made = try await makeManager(store: try TerminalDatabase.inMemory())
        let channels = (1...6).map { #""cam/c\#($0)""# }.joined(separator: ", ")
        try write("cam", manifest: #", "channels": { "publish": [\#(channels)] }"#)
        await scan(made)
        let manifest = try XCTUnwrap(made.manifest(of: "cam"))
        let ctx = try context("cam", manifest: manifest)
        let state = ModChannels.State(made)
        func seen(_ channel: String) -> JSONValue? { state.values[ModChannels.State.Slot(channel: channel, project: "p1")]?.value }
        XCTAssertEqual(state.publish(publish("cam/c1", .string(String(repeating: "x", count: 64 * 1024))), ctx),
                       .refused("a channel's value is at most 64 KB"))
        XCTAssertEqual(state.publish(publish("cam/c1", .number(1)), ctx), .done)
        XCTAssertEqual(seen("cam/c1"), .number(1))
        // Within the same tenth of a second: held, and only the last of them goes.
        for n in 2...6 { XCTAssertEqual(state.publish(publish("cam/c1", .number(Double(n))), ctx), .done) }
        XCTAssertEqual(seen("cam/c1"), .number(1))
        try await until(made) { seen("cam/c1") == .number(6) }
        // Another channel of the same mod waits for the mod's turn too.
        XCTAssertEqual(state.publish(publish("cam/c2", .number(1)), ctx), .done)
        XCTAssertNil(seen("cam/c2"), "the mod took a value under 50 ms ago")
        try await until(made) { seen("cam/c2") == .number(1) }
        // A busy main actor: the waiting value's turn passes before it can go, and a newer one goes first. The older
        // one never takes its place after.
        try await Task.sleep(for: .milliseconds(150)) // lint: allow sleep-then-assert: lets both turns pass before the busy spell
        XCTAssertEqual(state.publish(publish("cam/c3", .number(1)), ctx), .done)
        XCTAssertEqual(state.publish(publish("cam/c3", .number(2)), ctx), .done)
        let busy = ContinuousClock.now + .milliseconds(150)
        while ContinuousClock.now < busy {}
        XCTAssertEqual(state.publish(publish("cam/c3", .number(3)), ctx), .done)
        XCTAssertEqual(seen("cam/c3"), .number(3))
        try await Task.sleep(for: .milliseconds(200)) // lint: allow sleep-then-assert: the stale turn's task must have run
        XCTAssertEqual(seen("cam/c3"), .number(3), "the latest wins")
        // 256 KB a mod in all.
        let big = JSONValue.string(String(repeating: "y", count: 60 * 1024))
        for channel in ["cam/c1", "cam/c2", "cam/c3", "cam/c4"] {
            try await until(made) { state.publish(publish(channel, big), ctx) == .done && seen(channel) == big }
        }
        XCTAssertEqual(state.publish(publish("cam/c5", big), ctx), .refused("a mod publishes at most 256 KB in all"))
    }

    // MARK: The card (docs/39 section 4.3)

    /// A subscriber's card has an amber line per channel naming its publisher and the project, whatever else it may
    /// do (the clipboard is open to every mod); a publisher that reads anything has a line per channel it shares on.
    /// Each line is its own consent key. A mod with no channel keeps the grant it had; one more channel asks again.
    func testTheCardNamesChannels() throws {
        func mod(_ powers: String, channels: String = #", "channels": { "subscribe": ["pr-board/selected"] }"#) throws -> PartManifest {
            try PartManifest.read(Data(#"{ "id": "sub", "name": "Sub", "kind": "mod", "version": "1.0.0", "api": 1, "powers": \#(powers)\#(channels) }"#.utf8))
        }
        for powers in ["{}", #"{ "reads": ["git"] }"#, #"{ "runs": [{ "argv": ["gh", "pr", "view"] }] }"#] {
            let manifest = try mod(powers)
            let row = try XCTUnwrap(ModConsentText.rows(manifest, programs: ["gh": "/opt/homebrew/bin/gh"]).last, powers)
            XCTAssertEqual(row.text, "Read what pr-board shares in this project on selected")
            XCTAssertEqual(row.warning, ModConsentText.sendsOut)
            XCTAssertEqual(row.id, "subscribes\u{0}pr-board/selected")
            XCTAssertTrue(manifest.asksConsent)
            XCTAssertEqual(Set(ModConsentText.rows(manifest, programs: ["gh": "/opt/homebrew/bin/gh"]).map(\.id)),
                           ModGrant.powerKeys(of: manifest, programs: ["gh": "/opt/homebrew/bin/gh"]))
        }
        // A publisher: a line only when it reads something.
        let quiet = try mod("{}", channels: #", "channels": { "publish": ["sub/picked"] }"#)
        XCTAssertTrue(ModConsentText.rows(quiet, programs: [:]).isEmpty)
        XCTAssertFalse(quiet.asksConsent)
        let reader = try mod(#"{ "reads": ["workspace"] }"#, channels: #", "channels": { "publish": ["sub/picked"] }"#)
        XCTAssertEqual(ModConsentText.rows(reader, programs: [:]).map(\.text), ["Sees your projects and tabs", "Shares what it reads with other mods on picked"])
        XCTAssertNil(ModConsentText.rows(reader, programs: [:]).last?.warning)
        XCTAssertTrue(reader.asksConsent)
        // A file it writes is a way out for what it reads.
        XCTAssertTrue(ModConsentText.hasWayOut(try mod(#"{ "writes": ["files:notes/*"] }"#).powers))
        XCTAssertEqual(ModConsentText.rows(try mod(#"{ "reads": ["files"], "writes": ["files:notes/*"] }"#, channels: ""), programs: [:]).first?.warning,
                       ModConsentText.sendsOut)
        // No channel: hashes as before. One more channel: a new key and a new hash.
        let gh = #"{ "runs": [{ "argv": ["gh", "pr", "view"] }] }"#, programs = ["gh": "/opt/homebrew/bin/gh"]
        let plain = try mod(gh, channels: "")
        XCTAssertEqual(ModGrant.hash(of: plain, programs: programs), ModGrant.hash(of: plain.powers, programs: programs))
        let one = try mod(gh), two = try mod(gh, channels: #", "channels": { "subscribe": ["pr-board/selected", "agents/picked"] }"#)
        XCTAssertNotEqual(ModGrant.hash(of: one, programs: programs), ModGrant.hash(of: plain, programs: programs))
        XCTAssertNotEqual(ModGrant.hash(of: two, programs: programs), ModGrant.hash(of: one, programs: programs))
        XCTAssertEqual(ModGrant.powerKeys(of: two, programs: programs).subtracting(ModGrant.powerKeys(of: one, programs: programs)),
                       ["subscribes\u{0}agents/picked"])
    }

    /// The broker holds a grant to what the card showed: a version that subscribes to a channel since asks again, and
    /// lists only that channel as new.
    func testANewChannelAsksAgain() throws {
        let project = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let program = root.appendingPathComponent("bin/gh")
        try FileManager.default.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        func mod(_ channels: String) throws -> PartManifest {
            try PartManifest.read(Data(#"{ "id": "sub", "name": "Sub", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "runs": [{ "argv": ["gh", "pr", "view"] }] }\#(channels) }"#.utf8))
        }
        let broker = PartBroker(store: MemoryPowerStore())
        let programs = ["gh": program.path]
        let before = try mod("")
        guard case .success = broker.grant(before, project: project.path, programs: programs) else { return XCTFail("no grant") }
        let real = try XCTUnwrap(RealPath.of(project.path))
        XCTAssertNotNil(broker.validGrant(before, project: real))
        let after = try mod(#", "channels": { "subscribe": ["pr-board/selected"] }"#)
        XCTAssertNil(broker.validGrant(after, project: real), "the card asks again")
        XCTAssertEqual(broker.newPowers(after, programs: programs), ["subscribes\u{0}pr-board/selected"])
    }
}
