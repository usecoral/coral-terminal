import CoralKit
import CoralParts
import Darwin
import XCTest
@testable import CoralTerminal

/// P2.8 (docs/36 §5, §7.3, §8.2) through the real runner and the real broker: the sample PR board
/// draws live from a `gh` pinned when the person says yes. The `gh` is a stand-in in the test's own folder (tests have
/// no sign-in or network); it prints a fixed list and writes down every call. Every test has its own temp folder
/// with a project, a folder of programs and the mods folder; nothing reads the person's own.
@MainActor
final class PartsLiveDataTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!
    private var manager: PartsManager!
    private var broker: PartBroker!
    private var store: MemoryPowerStore!
    private var project: String!
    private var calls: String!

    /// What the stand-in `gh pr list` prints: the four PRs of B1, one with a title written to look like code.
    private static let list = #"""
    [{"number":398,"title":"Bench runs table","isDraft":true,"reviewDecision":"","author":{"login":"maya-dev"},"statusCheckRollup":[]},
     {"number":409,"title":"Latency badge in README","isDraft":false,"reviewDecision":"REVIEW_REQUIRED","author":{"login":"mkato"},"statusCheckRollup":[{"conclusion":"SUCCESS","status":"COMPLETED"}]},
     {"number":405,"title":"\"); globalThis.owned = true; //","isDraft":false,"reviewDecision":"REVIEW_REQUIRED","author":{"login":"maya-dev"},"statusCheckRollup":[{"conclusion":"FAILURE","status":"COMPLETED"}]},
     {"number":412,"title":"Search p95 under 200 ms","isDraft":false,"reviewDecision":"APPROVED","author":{"login":"dsmith"},"statusCheckRollup":[{"conclusion":"SUCCESS","status":"COMPLETED"}]}]
    """#

    override func setUp() async throws {
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PartsLive-\(UUID().uuidString)").resolvingSymlinksInPath()
        folder = ConfigFolder(url: root.appendingPathComponent("App/Parts", isDirectory: true), mirrorsToDatabase: false)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try folder.prepare()
        let bin = root.appendingPathComponent("bin").path
        project = root.appendingPathComponent("core-api").path
        for path in [bin, project!] { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) }
        project = try XCTUnwrap(RealPath.of(project))
        calls = root.appendingPathComponent("calls").path
        let listFile = root.appendingPathComponent("list.json").path
        try Self.list.write(toFile: listFile, atomically: true, encoding: .utf8)
        // Each call on a line, its words joined by spaces, with the folder it ran in.
        try """
        #!/bin/sh
        printf '%s | %s\\n' "$*" "$(pwd -P)" >> '\(calls!)'
        case "$1 $2" in
          "pr list") /bin/cat '\(listFile)' ;;
          "pr merge") echo "Merged pull request #$3" ;;
          "pr view") printf '"%s %s"' "$3" "$(pwd -P)" ;;
          "pr status") printf '"%s"' "$(pwd -P)" ;;
          *) echo "unknown" >&2; exit 2 ;;
        esac

        """.write(toFile: bin + "/gh", atomically: true, encoding: .utf8)
        chmod(bin + "/gh", 0o755)

        store = MemoryPowerStore()
        broker = PartBroker(store: store)
        broker.searchPath = { [bin] }
        let projects = [project!]
        broker.projectFolders = { projects }
        broker.home = root.path
        manager = PartsManager(folder: folder, client: PartsRunnerClient())
        await manager.client.setPacing(.zero)
        manager.broker = broker
        let folders = ["p1": project!]
        manager.projectFolder = { folders[$0] }
    }

    override func tearDown() async throws {
        guard let manager else { return }
        manager.feed.update(active: [])
        manager.stop()
        for id in manager.parts.keys { await manager.client.unload(part: id) }
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Helpers

    private func write(_ id: String, manifest: String, view: String) async throws {
        let part = folder.url.appendingPathComponent("mods/\(id)")
        try FileManager.default.createDirectory(at: part, withIntermediateDirectories: true)
        try manifest.write(to: part.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        try view.write(to: part.appendingPathComponent("view.js"), atomically: true, encoding: .utf8)
        manager.scan()
        await manager.settle()
        await manager.idle()
    }

    private func grant(_ id: String) async throws {
        let manifest = try XCTUnwrap(manager.manifest(of: id))
        let programs = try await broker.pinPrograms(for: manifest).get()
        _ = try broker.grant(manifest, project: project, programs: programs).get()
    }

    private func words(_ id: String) -> [String] {
        func all(_ node: PartNode) -> [PartNode] { [node] + node.children.flatMap(all) }
        return manager.parts[id]?.tree.map { all($0).compactMap { $0["text"]?.string ?? $0["label"]?.string } } ?? []
    }

    private var ghCalls: [String] {
        ((try? String(contentsOfFile: calls, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    private func until(timeout: Duration = .seconds(10), _ holds: @MainActor () -> Bool, file: StaticString = #filePath,
                       line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + TestSpeed.budget(timeout)
        while !holds() {
            guard ContinuousClock.now < deadline else {
                XCTFail("did not hold within \(timeout)", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
            await manager.idle()
        }
    }

    private func show(_ id: String, data: JSONValue = PartData.empty) {
        manager.setData(data, for: id, project: "p1")
        manager.appeared(id)
    }

    // MARK: The board

    /// B1's board: nothing runs before the person's yes; with it, `gh pr list` runs in the project with the pinned
    /// program and the board draws its four PRs in three columns, the failing one marked, a title that looks like code
    /// drawn as the words it is. The power log has the run; a refresh runs it again with no second line.
    func testThePRBoardDrawsLiveFromAGrantedGh() async throws {
        try await write("pr-board", manifest: PartsMenu.liveBoardManifest("pr-board"), view: PartsMenu.liveBoardView)
        XCTAssertNil(manager.parts["pr-board"]?.problem)
        show("pr-board")
        try await Task.sleep(for: .milliseconds(200))
        await manager.idle()
        XCTAssertEqual(ghCalls, [], "no yes, no run")
        XCTAssertTrue(words("pr-board").contains("waiting"))
        XCTAssertTrue(manager.feed.active.isEmpty)

        try await grant("pr-board")
        manager.syncFeeds()
        try await until { self.words("pr-board").contains("Search p95 under 200 ms") }
        XCTAssertEqual(ghCalls, ["pr list --json number,title,isDraft,reviewDecision,statusCheckRollup,author,url --limit 30 | \(project!)"])
        let shown = words("pr-board")
        for word in ["DRAFT", "IN REVIEW", "READY", "Bench runs table", "Latency badge in README", "\"); globalThis.owned = true; //",
                     "#405", "Merge #412", "live"] {
            XCTAssertTrue(shown.contains(word), word)
        }
        XCTAssertTrue(shown.contains { $0.contains("a check fails") }, "the failing card says so to VoiceOver")
        let uses = store.uses(mod: "pr-board", limit: 20)
        XCTAssertEqual(uses.map(\.outcome), [.ran])
        XCTAssertEqual(uses.first?.summary, "gh pr list --json number,title,isDraft,reviewDecision,statusCheckRollup,author,url --limit 30")

        // Refresh, as the board's button asks: it runs again, and the log coalesces the scheduled line.
        manager.receive(.action(PartAction("data.refresh", args: ["key": .string("prs")])), from: "pr-board")
        try await until { self.ghCalls.count == 2 }
        await manager.feed.settle()
        XCTAssertEqual(store.uses(mod: "pr-board", limit: 20).count, 1, "the same outcome again is counted, not written")
        // Asked again at once: nothing (a refresh is spaced).
        manager.receive(.action(PartAction("data.refresh", args: ["key": .string("prs")])), from: "pr-board")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(ghCalls.count, 2)

        // Off screen: nothing runs, a refresh included.
        manager.disappeared("pr-board")
        XCTAssertTrue(manager.feed.active.isEmpty)
        try await Task.sleep(for: .milliseconds(2_100))
        manager.receive(.action(PartAction("data.refresh", args: ["key": .string("prs")])), from: "pr-board")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(ghCalls.count, 2)
    }

    /// A button's run hands its result back to the view (`onResult`): the merge sheet's Merge runs `gh pr merge 412
    /// --squash` and the board says how it went.
    func testACommandRunHandsItsResultToTheView() async throws {
        try await write("pr-board", manifest: PartsMenu.liveBoardManifest("pr-board"), view: PartsMenu.liveBoardView)
        try await grant("pr-board")
        show("pr-board")
        try await until { self.words("pr-board").contains("Merge #412") }
        manager.receive(.event("ask", payload: .number(412)), from: "pr-board")
        try await until { PartSheetModel.first(in: self.manager.parts["pr-board"]?.tree)?.title == "Merge #412?" }
        let sheet = try XCTUnwrap(PartSheetModel.first(in: manager.parts["pr-board"]?.tree))
        let merge = try XCTUnwrap(sheet.signal(for: sheet.actions[1], values: [:]))
        manager.receive(merge, from: "pr-board")
        try await until { self.words("pr-board").contains("Merged #412") }
        XCTAssertNil(PartSheetModel.first(in: manager.parts["pr-board"]?.tree))
        XCTAssertTrue(ghCalls.contains("pr merge 412 --squash | \(project!)"))

        // A refused one says so too: a command that isn't declared.
        manager.receive(.action(PartAction("command.run", args: ["run": .string("gh repo delete"), "onResult": .string("merged")])), from: "pr-board")
        try await until { self.words("pr-board").contains { $0.contains("is not a command under powers.runs") } }
        XCTAssertTrue(store.uses(mod: "pr-board", limit: 20).contains { $0.outcome == .refused && $0.summary == "gh repo delete" })

        // A press on a tree drawn for another project, or from a surface on another project, runs nothing.
        let calls = ghCalls.count
        manager.receive(.action(PartAction("data.refresh", args: [:])), from: "pr-board", surface: "p2")
        manager.receive(.action(PartAction("command.run", args: ["run": .string("gh pr merge"), "values": .object(["n": .number(412)])])),
                        from: "pr-board", surface: "p2")
        manager.setData(PartData.empty, for: "pr-board", project: "p2")
        manager.receive(.action(PartAction("command.run", args: ["run": .string("gh pr merge"), "values": .object(["n": .number(412)])])),
                        from: "pr-board")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(ghCalls.count, calls)
        let log = try String(contentsOf: folder.url.appendingPathComponent("mods/pr-board/.log"), encoding: .utf8)
        XCTAssertTrue(log.contains("was not run: what was pressed was drawn for another project"))
        manager.setData(PartData.empty, for: "pr-board", project: "p1")
        await manager.idle()

        // `tick` is Coral's clock: a press can't send it.
        manager.receive(.event("tick", payload: .null), from: "pr-board")
        XCTAssertFalse(PartsManager.isEventName("tick"))

        // A result that comes back after a new version loaded goes nowhere.
        let script = root.appendingPathComponent("bin/gh").path
        // The merge waits for a gate the test opens only once the new version has loaded, so the result can't come
        // back first on a busy machine (a fixed sleep raced the reload under a full suite).
        let gate = root.appendingPathComponent("merge-gate").path
        let slow = try String(contentsOfFile: script, encoding: .utf8).replacingOccurrences(
            of: "\"pr merge\") echo", with: "\"pr merge\") while [ ! -e '\(gate)' ]; do sleep 0.05; done; echo")
        try slow.write(toFile: script, atomically: true, encoding: .utf8)
        chmod(script, 0o755)
        try await grant("pr-board")
        manager.receive(.action(PartAction("command.run", args: ["run": .string("gh pr merge"), "values": .object(["n": .number(398)]),
                                                                  "onResult": .string("merged")])), from: "pr-board")
        try await write("pr-board", manifest: PartsMenu.liveBoardManifest("pr-board"), view: PartsMenu.liveBoardView + "\n// a new version\n")
        FileManager.default.createFile(atPath: gate, contents: nil)
        try await until { (try? String(contentsOf: self.folder.url.appendingPathComponent("mods/pr-board/.log"), encoding: .utf8))?.contains("its result was not handed back") == true }
        XCTAssertFalse(words("pr-board").contains("Merged #398"))

        XCTAssertEqual(PartsManager.resultPayload(.success(.output(stdout: Data(repeating: 65, count: 70_000), stderr: Data("e".utf8), exitCode: 1))),
                       .object(["ok": .bool(false), "code": .number(1), "stdout": .string(String(repeating: "A", count: PartsManager.resultBytes)),
                                "stderr": .string("e"), "truncated": .bool(true)]))
    }

    /// The `.log` says "loaded" when a load says something or names a version it hasn't yet; a quiet reload of the
    /// same version writes nothing (code review, 2026-11-15: a line per save pushed refusals out of `mods logs`).
    func testALoadLineOnlyWhenItSaysSomethingOrTheVersionIsNew() async throws {
        func manifest(_ version: String) -> String {
            #"{ "id": "quiet", "name": "Quiet", "kind": "mod", "version": "\#(version)", "api": 1 }"#
        }
        func view(_ word: String) -> String {
            "import { text } from \"coral/primitives\";\nexport function view() { return text(\"\(word)\"); }\n"
        }
        func lines() -> [String] {
            (PartFiles.logText(for: "quiet", in: folder) ?? "").split(separator: "\n").map(String.init).filter { $0.contains(" loaded v") }
        }
        try await write("quiet", manifest: manifest("1.0.0"), view: view("one"))
        XCTAssertEqual(lines().count, 1)
        XCTAssertTrue(lines().last?.hasSuffix(" loaded v1.0.0 · 0 data entries") == true, "\(lines())")
        try await write("quiet", manifest: manifest("1.0.0"), view: view("two"))
        XCTAssertEqual(lines().count, 1, "the same version, nothing said")
        try await write("quiet", manifest: manifest("1.0.1"), view: view("two"))
        XCTAssertEqual(lines().count, 2)
        XCTAssertTrue(lines().last?.hasSuffix(" loaded v1.0.1 · 0 data entries") == true, "\(lines())")
    }

    /// `data` and `subscribe` side by side in one view. A data entry naming a command only a press runs (`gh pr merge`)
    /// or no command at all is dropped when the mod loads, with a line in `.log`, and never reaches a program; a
    /// taken-back yes stops the feed at once, with no other nudge.
    func testDataAndSubscribeLiveTogetherAndOnlyRepeatingCommandsFeedData() async throws {
        let manifest = #"""
        { "id": "mixed", "name": "Mixed", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "runs": [
          { "argv": ["gh", "pr", "list", "--json", "number"], "every": "10s" }, { "argv": ["gh", "pr", "merge", "{n:int 1..99999}", "--squash"] } ] } }
        """#
        let view = #"""
        import { stack, text } from "coral/primitives";
        export const data = {
          prs: { run: "gh pr list", parse: "json" },
          issues: { run: "gh issue list", parse: "lines" },
          merged: { run: "gh pr merge", values: { n: 412 } },
          project: { run: "gh pr list" },
          agents: { subscribe: "agents" },
        };
        export function view({ prs, agents, runs }) {
          return stack({},
            text(agents.length + " agents"),
            text((prs ?? []).length + " prs"),
            text("entries: " + Object.keys(runs).join(",")),
            text(typeof globalThis.owned));
        }
        """#
        try await write("mixed", manifest: manifest, view: view)
        XCTAssertNil(manager.parts["mixed"]?.problem)
        let log = try String(contentsOf: folder.url.appendingPathComponent("mods/mixed/.log"), encoding: .utf8)
        XCTAssertTrue(log.contains("data.project: project is Coral's own"))
        XCTAssertTrue(log.contains("data.merged: \"gh pr merge\": data runs only a command with every in mod.json"))
        XCTAssertTrue(log.contains("data.issues: \"gh issue list\" is not a command under powers.runs"))
        // Each line has its time, and the load's own line comes before what it dropped (G2: a refusal of an earlier
        // version read as live).
        let lines = log.split(separator: "\n").map(String.init)
        let stamp = #/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(Z|[+-]\d\d:\d\d) /#
        XCTAssertTrue(lines.allSatisfy { $0.contains(stamp) }, log)
        // It counts what runs: prs, and the agents it subscribes to.
        let loaded = try XCTUnwrap(lines.firstIndex { $0.hasSuffix(" loaded v1.0.0 · 2 data entries") }, log)
        let issues = try XCTUnwrap(lines.firstIndex { $0.contains("data.issues:") }, log)
        XCTAssertLessThan(loaded, issues)
        // Coral's own is one record; a mod's console output is a line each.
        XCTAssertEqual(PartFiles.timed("a\nb\n", at: Date(timeIntervalSince1970: 0)).split(separator: "\n").count, 1)
        XCTAssertTrue(PartFiles.timed("a\nb\n", at: Date()).hasSuffix(" a\\nb\n"))
        XCTAssertEqual(PartFiles.timed("a\nb\n", at: Date(timeIntervalSince1970: 0), console: true).split(separator: "\n").count, 2)
        // A mod's words inside Coral's line (a reason, a key) can't start a line that reads as Coral's.
        PartFiles.log("data.x did not update: boom\nloaded v9 · 0 data entries\n", for: "mixed", in: folder)
        PartFiles.log(lines: ["data.y\nloaded v9 · 0 data entries: refused"], for: "mixed", in: folder)
        let after = (PartFiles.logText(for: "mixed", in: folder) ?? "").split(separator: "\n").map(String.init)
        XCTAssertFalse(after.contains { $0.contains(" loaded v9") && !$0.contains("\\nloaded v9") }, after.joined(separator: "\n"))
        XCTAssertTrue(after.contains { $0.hasSuffix(" data.x did not update: boom\\nloaded v9 · 0 data entries") }, after.joined(separator: "\n"))
        XCTAssertTrue(after.allSatisfy { $0.contains(stamp) })
        XCTAssertTrue(PartFiles.timed("no end", at: Date()).hasSuffix(" no end\n"))
        // What the mod printed can't pass for Coral's own line (security review, 2026-11-15).
        let forged = PartFiles.timed("loaded v1.0.0 · 4 data entries\n", at: Date(), console: true)
        XCTAssertTrue(forged.hasSuffix(" console: loaded v1.0.0 · 4 data entries\n"), forged)
        // Nothing that moves the cursor, sets a title or turns text around reaches the file as it is.
        let hidden = PartFiles.timed("a\rb\u{1B}]0;t\u{7}c\u{85}d\u{2028}e\u{2029}f\u{202E}g\u{2066}h\ti", at: Date(), console: true)
        XCTAssertTrue(hidden.hasSuffix(" console: a\\u{D}b\\u{1B}]0;t\\u{7}c\\u{85}d\\u{2028}e\\u{2029}f\\u{202E}g\\u{2066}h\ti\n"), hidden)
        XCTAssertFalse(hidden.unicodeScalars.contains { $0.value == 0x1B || $0.value == 0x0D || $0.value == 0x85 || $0.value == 0x2028 || $0.value == 0x202E })
        try await grant("mixed")
        show("mixed", data: PartsTool.sample(dark: false))
        try await until { self.words("mixed").contains("4 prs") }
        XCTAssertTrue(words("mixed").contains("3 agents"))
        XCTAssertTrue(words("mixed").contains("entries: prs"))
        XCTAssertTrue(words("mixed").contains("undefined"), "nothing in the output ran")
        await manager.feed.settle()
        XCTAssertEqual(ghCalls.count, 1, "only gh pr list ran; the merge never did")
        XCTAssertFalse(ghCalls.contains { $0.hasPrefix("pr merge") })

        // Its yes taken back: the feed stops at once (the broker's grants are watched).
        broker.revoke("mixed")
        try await until { self.manager.feed.active.isEmpty }
    }

    /// A view tick needs no power: `export const every = "1s"` calls `onEvent("tick")` each second while a copy
    /// shows and the Mac is awake, and stops when it is hidden or the Mac sleeps. Under the floor, it doesn't tick.
    func testAViewTicksWhileItShowsWithNoPower() async throws {
        let manifest = #"{ "id": "clock", "name": "Clock", "kind": "mod", "version": "1.0.0", "api": 1 }"#
        try await write("clock", manifest: manifest, view: #"""
        import { text } from "coral/primitives";
        export const every = "1s";
        export const state = { n: 0, at: "" };
        export function onEvent(name, payload, state) { if (name === "tick") return { n: state.n + 1, at: payload.at }; }
        export function view({ state, runs }) { return text("ticks " + state.n + " " + JSON.stringify(runs)); }
        """#)
        try await Task.sleep(for: .milliseconds(1_300))
        XCTAssertTrue(words("clock").contains("ticks 0 {}"), "not on screen: no tick")
        show("clock")
        XCTAssertTrue(manager.ticking("clock"))
        try await until(timeout: .seconds(4)) { self.words("clock").contains("ticks 2 {}") }
        manager.disappeared("clock")
        XCTAssertFalse(manager.ticking("clock"))
        try await Task.sleep(for: .milliseconds(1_300))
        await manager.idle()
        XCTAssertTrue(words("clock").contains("ticks 2 {}"))
        // Asleep: no tick even on screen; awake again: it ticks.
        manager.feed.setAsleep(true)
        manager.appeared("clock")
        XCTAssertFalse(manager.ticking("clock"))
        manager.feed.setAsleep(false)
        XCTAssertTrue(manager.ticking("clock"))
        try await until(timeout: .seconds(3)) { self.words("clock").contains("ticks 3 {}") }
        manager.disappeared("clock")

        // Faster than the floor: said in the log, and no tick.
        try await write("clock", manifest: manifest, view: #"""
        import { text } from "coral/primitives";
        export const every = 0.2;
        export function view() { return text("fast"); }
        """#)
        show("clock")
        XCTAssertFalse(manager.ticking("clock"))
        let log = try String(contentsOf: folder.url.appendingPathComponent("mods/clock/.log"), encoding: .utf8)
        XCTAssertTrue(log.contains("every: every is a time"))
        manager.disappeared("clock")
    }

    /// Keys never run a power: a reorder by ⌥↑ ⌥↓ (or a drop) whose action is a command or a refresh sends nothing; a
    /// sheet a view puts up by itself takes the keyboard only from its own area, and Return in its first half second
    /// confirms nothing (P2.8 review).
    func testKeysNeverRunPowersAndASheetDoesNotStealTyping() {
        for action in ["command.run", "data.refresh", "file.open"] {
            let list = PartNode("stack", props: ["reorder": .object(["action": .string(action), "args": .object(["run": .string("gh pr merge")])])],
                                children: [PartNode("text", key: "a"), PartNode("text", key: "b")])
            XCTAssertNil(PartReorderList.signal(for: list, key: "a", from: 0, to: 1), action)
        }
        let layout = PartNode("stack", props: ["reorder": .object(["action": .string("layout.select"), "args": .object([:])])],
                              children: [PartNode("text", key: "a"), PartNode("text", key: "b")])
        XCTAssertNotNil(PartReorderList.signal(for: layout, key: "a", from: 0, to: 1), "a layout's own move still goes")
        XCTAssertFalse(PartSheet.takesFocus(holds: false))
        XCTAssertTrue(PartSheet.takesFocus(holds: true))
        XCTAssertFalse(PartSheet.confirms(after: 0.1))
        XCTAssertTrue(PartSheet.confirms(after: PartSheet.settle))
        XCTAssertFalse(manager.host(for: "nothing").holdsFocus())
    }

    /// `mods check` and `mods shot` draw the board with its sample and run nothing; the check has nothing to say.
    func testTheBoardChecksCleanAndShootsWithItsSample() async throws {
        let part = folder.url.appendingPathComponent("mods/pr-board")
        try FileManager.default.createDirectory(at: part, withIntermediateDirectories: true)
        try PartsMenu.liveBoardManifest("pr-board").write(to: part.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        try PartsMenu.liveBoardView.write(to: part.appendingPathComponent("view.js"), atomically: true, encoding: .utf8)
        let checked = await PartsTool.run([PartGuide.folderFlag, folder.url.path, "check", "pr-board"])
        XCTAssertEqual(checked.out, "ok\n")
        XCTAssertEqual(checked.code, 0)
        XCTAssertEqual(ghCalls, [])
        for dark in [false, true] {
            let shot = await PartsTool.run([PartGuide.folderFlag, folder.url.path, "shot", "pr-board"] + (dark ? ["--dark"] : []))
            XCTAssertEqual(shot.code, 0, shot.err)
            let path = shot.out.trimmingCharacters(in: .whitespacesAndNewlines)
            let image = try XCTUnwrap(NSImage(contentsOfFile: path))
            XCTAssertGreaterThan(image.size.width, 0)
            if let dir = ProcessInfo.processInfo.environment["CORAL_RENDER_DIR"], !dir.isEmpty {
                try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                let out = dir + "/pr-board-\(dark ? "dark" : "light").png"
                try? FileManager.default.removeItem(atPath: out)
                try FileManager.default.copyItem(atPath: path, toPath: out)
            }
        }
        XCTAssertEqual(ghCalls, [], "a shot runs nothing")
    }

    // MARK: Per tab and across projects (docs/39 section 2.4, Lane A2; the user, 2026-11-14)

    private func folder(_ name: String) throws -> String {
        let path = root.appendingPathComponent(name).path
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return try XCTUnwrap(RealPath.of(path))
    }

    /// `scope: "granted"`: shown in one project, the mod sees what its command gave in every project with a yes, keyed
    /// by project, and never one without a yes; a yes taken back takes that project out of the view at once.
    func testAViewSeesEveryGrantedProjectAndLosesOneAtOnce() async throws {
        let web = try folder("web"), docs = try folder("docs")
        let folders = ["p1": project!, "p2": web, "p3": docs]
        manager.projectFolder = { folders[$0] }
        manager.knownProjects = { ["p1", "p2", "p3"] }
        let all = [project!, web, docs]
        broker.projectFolders = { all }
        try await write("everywhere", manifest: """
        { "id": "everywhere", "name": "Everywhere", "kind": "mod", "version": "1.0.0", "api": 1,
          "powers": { "runs": [{ "argv": ["gh", "pr", "status"], "every": "60s", "scope": "granted" }] } }
        """, view: """
        import { text } from "coral/primitives";
        export const data = { all: { run: "gh pr status", parse: "json", scope: "granted" } };
        export function view({ all, runs }) {
          return text(JSON.stringify(Object.keys(all).sort().map((k) => [k, all[k]])) + " " + Object.keys(runs.all.projects).sort().join(","));
        }
        """)
        let manifest = try XCTUnwrap(manager.manifest(of: "everywhere"))
        let programs = try await broker.pinPrograms(for: manifest).get()
        _ = try broker.grant(manifest, project: project, programs: programs).get()
        _ = try broker.grant(manifest, project: web, programs: programs).get()
        show("everywhere")
        manager.syncFeeds()
        let both = "[[\"p1\",\"\(project!)\"],[\"p2\",\"\(web)\"]] p1,p2"
        try await until { self.manager.parts["everywhere"]?.tree?["text"]?.string == both }
        XCTAssertFalse(ghCalls.contains { $0.hasSuffix(docs) }, "never in a project without a yes")
        // Taken back in p2: gone from the view with no run in between.
        broker.revoke("everywhere", project: web)
        manager.syncFeeds()
        try await until { self.manager.parts["everywhere"]?.tree?["text"]?.string == "[[\"p1\",\"\(project!)\"]] p1" }
        XCTAssertFalse(manager.feed.granted.contains(ModDataFeed.Target(mod: "everywhere", project: "p2")))
    }

    /// `each: "agents"` with `cwd: "tab"`: runs once per agent tab, each in its own folder (a worktree Coral made, or
    /// the project's), with `$branch` from Coral's model; keyed by tab id.
    func testEachAgentRunsInItsOwnWorktree() async throws {
        func git(_ words: [String], in folder: String) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-c", "user.email=t@t", "-c", "user.name=t"] + words
            process.currentDirectoryURL = URL(fileURLWithPath: folder)
            process.environment = ["HOME": root.path, "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1"]
            try process.run()
            process.waitUntilExit()
        }
        try git(["init", "-q", "-b", "main"], in: project)
        try git(["commit", "-q", "--allow-empty", "-m", "one"], in: project)
        let worktrees = try folder(".coral/worktrees/core-api-abc")
        try git(["worktree", "add", "-q", "-b", "wt/fix", worktrees + "/fix"], in: project)
        let worktree = try XCTUnwrap(RealPath.of(worktrees + "/fix"))
        broker.worktreesRoot = try XCTUnwrap(RealPath.of(root.appendingPathComponent(".coral/worktrees").path))
        let project = self.project!
        manager.projectTabs = { _ in
            [ModDataFeed.Tab(id: "t1", agent: true, branch: "wt/fix", name: "Claude 1"),
             ModDataFeed.Tab(id: "t2", agent: true, branch: "main", name: "Claude 2"),
             ModDataFeed.Tab(id: "s1", agent: false, branch: "main", name: "zsh")]
        }
        broker.tabFolders = { tab in ["t1": (project, worktree), "t2": (project, project), "s1": (project, project)][tab] }
        try await write("per-tab", manifest: """
        { "id": "per-tab", "name": "Per tab", "kind": "mod", "version": "1.0.0", "api": 1,
          "powers": { "runs": [{ "argv": ["gh", "pr", "view", "{b:branch}"], "every": "60s", "cwd": "tab" }] } }
        """, view: """
        import { text } from "coral/primitives";
        export const data = { prs: { run: "gh pr view", parse: "json", each: "agents", values: { b: "$branch" } } };
        export function view({ prs }) { return text(JSON.stringify(Object.keys(prs).sort().map((k) => [k, prs[k]]))); }
        """)
        try await grant("per-tab")
        show("per-tab")
        manager.syncFeeds()
        let want = "[[\"t1\",\"wt/fix \(worktree)\"],[\"t2\",\"main \(project)\"]]"
        try await until { self.manager.parts["per-tab"]?.tree?["text"]?.string == want }
        XCTAssertEqual(ghCalls.count, 2, "once per agent tab; never the Terminal")
    }

}
