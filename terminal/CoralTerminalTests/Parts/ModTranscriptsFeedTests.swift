import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// K8 through the real runner: a mod's `transcript` and `usage` entries read nothing before the yes, then this project's
/// agents' conversation and token use, and nothing again once the yes is taken back or the copy is hidden. Fixture
/// transcripts in a temp home only.
@MainActor
final class ModTranscriptsFeedTests: XCTestCase {
    private var fixtures: TranscriptFixtures!
    private var folder: ConfigFolder!
    private var manager: PartsManager?

    override func setUp() async throws {
        fixtures = try TranscriptFixtures()
        folder = ConfigFolder(url: fixtures.root.appendingPathComponent("App/Parts", isDirectory: true), mirrorsToDatabase: false)
        try folder.prepare()
    }

    override func tearDown() async throws {
        if let manager {
            manager.stop()
            for id in manager.parts.keys { await manager.client.unload(part: id) }
        }
        fixtures.remove()
    }

    private static let view = """
    import { stack, text } from "coral/primitives";
    export const data = { t: { transcript: "agents", entries: 3 }, u: { usage: "agents", every: "60s" } };
    export function view({ t, u }) {
      const tab = t?.["\(TranscriptReaderTests.t1)"];
      const use = u?.["\(TranscriptReaderTests.t1)"];
      return stack({}, text(tab?.entries ? tab.entries.map((e) => e.kind).join(",") : "none"), text(use?.output != null ? String(use.output) : "none"));
    }
    """

    private func setUp(_ store: MemoryPowerStore) async throws -> (PartsManager, ModTranscripts) {
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
        let manager = PartsManager(folder: folder, client: PartsRunnerClient())
        self.manager = manager
        manager.broker = PartBroker(store: store)
        let app = fixtures.app
        manager.projectFolder = { $0 == "p1" ? app : nil }
        await manager.client.setPacing(.zero)
        let reader = try XCTUnwrap(TranscriptReader.of(manager))
        reader.files = fixtures.files
        reader.source = TranscriptSource(listing: { _, project in
            TranscriptListing(tabs: [TranscriptTab(id: TranscriptReaderTests.t1, project: "p1", kind: .claudeCode, session: TranscriptFixtures.live,
                                                   folder: app, working: false)].filter { $0.project == project }, open: nil)
        })
        let part = folder.url.appendingPathComponent("mods/talk")
        try FileManager.default.createDirectory(at: part, withIntermediateDirectories: true)
        try #"{ "id": "talk", "name": "Talk", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "reads": ["transcripts"] } }"#
            .write(to: part.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        try Self.view.write(to: part.appendingPathComponent("view.js"), atomically: true, encoding: .utf8)
        manager.scan()
        await manager.settle()
        await manager.idle()
        return (manager, try XCTUnwrap(ModTranscripts.of(manager)))
    }

    private func until(_ manager: PartsManager, _ holds: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if holds() { return }
            try await Task.sleep(for: .milliseconds(10))  // lint: allow sleep-then-assert: polls until the feed came, 5 s at most
            await manager.idle()
        }
        XCTFail("did not hold within 5 s", file: file, line: line)
        throw CancellationError()
    }

    private func shown(_ manager: PartsManager) -> [String] {
        manager.tree(at: PartPlace(id: "talk"))?.children.compactMap { $0["text"]?.string } ?? []
    }

    func testEntriesReadOnlyAfterTheYesAndStopWhenItGoes() async throws {
        let store = MemoryPowerStore()
        let (manager, feed) = try await setUp(store)
        manager.setData(.object(["project": .object(["name": .string("app")])]), at: PartPlace(id: "talk"), project: "p1")
        manager.appeared(PartPlace(id: "talk"))
        try await until(manager) { self.shown(manager) == ["none", "none"] }
        XCTAssertNil(feed.specs["talk"], "no yes: no clock")
        XCTAssertTrue(store.uses(mod: "talk", limit: 20).allSatisfy { $0.outcome != .ran }, "nothing read before the yes")

        let manifest = try XCTUnwrap(manager.manifest(of: "talk"))
        guard case .success = manager.broker?.grant(manifest, project: fixtures.app, programs: [:]) else { return XCTFail("no grant") }
        try await until(manager) { self.shown(manager).first != "none" && self.shown(manager).last == "50" }
        XCTAssertTrue(shown(manager).first?.hasSuffix("prompt") ?? false, "the newest entries, oldest first: \(shown(manager))")
        XCTAssertTrue(feed.ticking("talk"))
        let uses = store.uses(mod: "talk", limit: 20)
        XCTAssertTrue(uses.contains { $0.power == "reads.transcripts" && $0.outcome == .ran })
        XCTAssertTrue(uses.contains { $0.power == "reads.usage" && $0.outcome == .ran })

        // The yes taken back: the clock stops at the next sync and what it read is no one's.
        manager.broker?.revoke("talk")
        feed.synced()
        try await until(manager) { self.shown(manager) == ["none", "none"] }
        XCTAssertNil(feed.specs["talk"])
        manager.disappeared(PartPlace(id: "talk"))
        XCTAssertEqual(feed.values(for: try XCTUnwrap(manager.modCopy("talk"))), ["t": .object([:]), "u": .object([:])])
    }

    func testAnEntrysFields() throws {
        let read = ModData.read(#"{ "a": { "transcript": "agents", "entries": 500, "every": "1s", "x": 1 }, "b": { "usage": "nope" }, "c": { "usage": "open", "every": "30s" } }"#)
        let (entries, problems) = ModTranscripts.entries(read)
        XCTAssertEqual(entries, [
            ModTranscripts.Entry(key: "a", kind: .transcript, which: .agents, entries: 20, every: 5),
            ModTranscripts.Entry(key: "c", kind: .usage, which: .open, entries: 20, every: 30),
        ])
        XCTAssertEqual(problems.count, 4, "\(problems)")
    }
}
