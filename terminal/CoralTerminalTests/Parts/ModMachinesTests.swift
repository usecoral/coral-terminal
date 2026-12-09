import CoralKit
import CoralParts
import Darwin
import XCTest
@testable import CoralTerminal

/// K12a (docs/39 "As built (K12a)"): herdr's machine shape with only this Mac. A view reads
/// `ws.machines` and each project's `machine: null`; every place a mod may name a machine takes this Mac (left out,
/// null or "") and refuses any other with "No other machines yet". Every test has its own temp folder; nothing reads
/// the person's own.
@MainActor
final class ModMachinesTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!
    private var manager: PartsManager!
    private var window: TestModWindow!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ModMachines-\(UUID().uuidString)").resolvingSymlinksInPath()
        folder = ConfigFolder(url: root.appendingPathComponent("App/Parts", isDirectory: true), mirrorsToDatabase: false)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try folder.prepare()
        try FileManager.default.createDirectory(at: folder.url.appendingPathComponent("mods/orrery"), withIntermediateDirectories: true)
        manager = PartsManager(folder: folder, client: PartsRunnerClient())
        window = try TestModWindow("w1")
        let windows: [any ModActionWindow] = [window]
        ModWindowActions.windows = { windows }
        ModWindowActions.stillMay = { _ in nil }
        ModWindowActions.resetRates()
        ModActionAsks.shared.reset()
    }

    override func tearDown() async throws {
        ModWindowActions.windows = { WorkspaceWindowController.all }
        ModActionAsks.shared.reset()
        ModWindowActions.stillMay = ModWindowActions.liveStillMay
        manager.stop()
        try? FileManager.default.removeItem(at: root)
    }

    private func manifest() throws -> PartManifest {
        try PartManifest.read(Data(#"{ "id": "orrery", "name": "Orrery", "kind": "mod", "version": "1.0.0", "api": 1 }"#.utf8))
    }

    private func context() throws -> ModEffectContext {
        ModEffectContext(mod: "orrery", copy: "orrery", event: "go", activation: ModActivationGrant(.press), project: "core-api",
                         window: AnyHashable("w1"), manifest: try manifest(), stale: false, answer: { _, _ in false })
    }

    private func run(_ name: String, _ args: [String: JSONValue]) -> ModEffect {
        ModEffect(kind: "run", args: ["name": .string(name), "args": .object(args)])
    }

    private func log() -> String { PartFiles.logText(for: "orrery", in: folder) ?? "" }

    // MARK: The shape

    /// `ws.machines` is herdr's `machines()` with this Mac alone, and every project's `machine` is null, in the whole
    /// workspace and in one project's (`where`).
    func testTheWorkspaceHasThisMacAndEveryProjectIsOnIt() throws {
        let data = ModWorkspaceData()
        let model = WorkspaceModel(source: SampleWorkspace())
        data.windows = { [.init(id: "w", model: model)] }
        data.sleep = { _ in }
        var manifest = try manifest()
        manifest.powers.reads = ["workspace"]
        for filter in [[:], ["ws": "open"]] as [[String: String]] {
            var read = ModData.Read(subscribes: ["ws": "workspace"])
            read.projectFilter = filter
            let copy = ModCopy(name: "orrery", mod: "orrery", block: nil, project: model.selectedProjectID, window: AnyHashable("w"), read: read,
                               manifest: manifest)
            let ws = data.values(copy)["ws"]
            XCTAssertEqual(ws?["machines"], .array([.object(["name": .null, "layout": .string("ready")])]))
            guard case .array(let projects)? = ws?["projects"] else { return XCTFail("projects") }
            XCTAssertFalse(projects.isEmpty)
            for project in projects { XCTAssertEqual(project["machine"], .null) }
        }
    }

    // MARK: Commands

    /// `on` on a command: this Mac when left out, null or ""; any name is refused by the broker before it looks at the
    /// project, in plain words, and doesn't count toward the pause.
    func testACommandOnAnotherMachineIsRefusedAndThisMacRuns() async throws {
        let base = root.appendingPathComponent("broker").path
        let project = base + "/project", bin = base + "/bin"
        for path in [project, bin, base + "/home"] { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) }
        try "#!/bin/sh\nprintf 'here\\n'\n".write(toFile: bin + "/show", atomically: true, encoding: .utf8)
        chmod(bin + "/show", 0o755)
        let broker = PartBroker(store: MemoryPowerStore())
        broker.searchPath = { [bin, "/usr/bin", "/bin"] }
        broker.projectFolders = { [project] }
        broker.home = base + "/home"
        let mod = try PartManifest.read(Data(#"{ "id": "board", "name": "B", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "runs": [{ "argv": ["show"] }] } }"#.utf8))
        let programs = try await broker.pinPrograms(for: mod).get()
        _ = try broker.grant(mod, project: project, programs: programs).get()
        for here: JSONValue? in [nil, .null, .string("")] {
            var args: [String: JSONValue] = ["run": .string("show")]
            if let here { args["on"] = here }
            let request = try XCTUnwrap(CommandRequest(args))
            XCTAssertNil(request.otherMachine)
            guard case .success(.output(let out, _, 0, _)) = await broker.run(request, for: mod, project: project) else { return XCTFail("\(String(describing: here))") }
            XCTAssertEqual(String(decoding: out, as: UTF8.self), "here\n")
        }
        for other: JSONValue in [.string("dev-box"), .number(2), .bool(true)] {
            let request = try XCTUnwrap(CommandRequest(["run": .string("show"), "on": other]))
            guard case .failure(let refusal) = await broker.run(request, for: mod, project: project) else { return XCTFail("\(other) ran") }
            XCTAssertFalse(refusal.counts)
            if other == .string("dev-box") {
                XCTAssertTrue(refusal.reason.hasPrefix("No other machines yet"), refusal.reason)
            } else {
                XCTAssertEqual(refusal.reason, "on is a machine's name or null")
            }
        }
    }

    /// A data entry's `on`: null runs here, a name is dropped with the words, never run elsewhere or here.
    func testADataEntryOnAnotherMachineIsDropped() {
        let here = ModData.read(#"{ "prs": { "run": "gh pr list", "on": null }, "mine": { "run": "gh pr view", "on": "" } }"#)
        XCTAssertEqual(here.runs.map(\.key).sorted(), ["mine", "prs"])
        XCTAssertTrue(here.problems.isEmpty, "\(here.problems)")
        let other = ModData.read(#"{ "prs": { "run": "gh pr list", "on": "dev-box" } }"#)
        XCTAssertTrue(other.runs.isEmpty)
        XCTAssertTrue(other.problems.first?.contains("No other machines yet") == true, "\(other.problems)")
    }

    // MARK: Files

    /// `readFile(path, { on })`, `writeFile` and `watchFolder`: the act's shape takes `on` as a name or null; the handler
    /// refuses another machine, and a read or a write answers its `onResult` with the words (the review round: a
    /// refusal before the handler left the view waiting forever).
    func testAFileActOnAnotherMachineIsRefusedAndAnswered() throws {
        func act(_ kind: String, _ on: JSONValue?) -> ModEffect {
            var args: [String: JSONValue]
            switch kind {
            case "file.write": args = ["path": .string("a.md"), "text": .string("b"), "in": .string("data"), "onResult": .string("got")]
            case "file.watch": args = ["id": .string("w1"), "path": .string("."), "in": .string("data"), "onChange": .string("changed")]
            default: args = ["path": .string("README.md"), "in": .string("project"), "parse": .string("text"), "onResult": .string("got")]
            }
            if let on { args["on"] = on }
            return ModEffect(kind: kind, args: args)
        }
        for kind in ["file.read", "file.write", "file.watch"] {
            for here: JSONValue? in [nil, .null, .string(""), .string("dev-box")] { XCTAssertNil(ModEffectShape.problem(act(kind, here)), kind) }
            XCTAssertEqual(ModEffectShape.problem(act(kind, .object([:]))), "on is a machine's name or null", kind)
        }
        XCTAssertEqual(ModEffectShape.problem(ModEffect(kind: "copy", args: ["text": .string("a"), "on": .null])), "on is not one of its values")
        var heard: [JSONValue] = []
        let answering = ModEffectContext(mod: "orrery", copy: "orrery", event: "go", activation: ModActivationGrant(.press), project: "core-api",
                                         window: AnyHashable("w1"), manifest: try manifest(), stale: false,
                                         answer: { _, payload in heard.append(payload); return true })
        for kind in ["file.read", "file.write"] {
            XCTAssertNotEqual(manager.dispatch([act(kind, .string("dev-box"))], answering), [.done], kind)
        }
        XCTAssertEqual(heard.count, 2)
        for payload in heard {
            XCTAssertEqual(payload["ok"], .bool(false))
            XCTAssertTrue(payload["error"]?.string?.hasPrefix("No other machines yet") == true, "\(payload)")
        }
        guard case .refused(let why)? = manager.dispatch([act("file.watch", .string("dev-box"))], answering).first else { return XCTFail("watched") }
        XCTAssertTrue(why.hasPrefix("No other machines yet"), why)
    }

    // MARK: New tabs, projects and agents

    /// herdr's `tab.new { machine }` and `space.new { machine }` (Coral's `project.add`): this Mac runs as it would with
    /// no machine; another is refused in plain words and asks nothing.
    func testANewTabOrProjectOnAnotherMachineIsRefused() throws {
        XCTAssertEqual(manager.dispatch([run("tab.new", ["machine": .null])], try context()), [.done])
        XCTAssertEqual(manager.dispatch([run("tab.new", ["machine": .string("")])], try context()), [.done])
        XCTAssertNotEqual(manager.dispatch([run("tab.new", ["machine": .string("dev-box")])], try context()), [.done])
        XCTAssertNotEqual(manager.dispatch([run("project.add", ["folder": .string(root.path + "/added"), "machine": .string("vps")])], try context()), [.done])
        XCTAssertTrue(log().contains("No other machines yet: machine \"vps\" isn't this Mac"), log())
        XCTAssertTrue(log().contains("No other machines yet: machine \"dev-box\" isn't this Mac"), log())
        XCTAssertNil(ModActionAsks.shared.asking, "nothing asks for another machine")
    }

    /// `agent.start { machine }`: null is this Mac, a name is refused with the same words.
    func testAnAgentStartOnAnotherMachineIsRefused() {
        guard case .success = ModStartRequest.read(["kind": .string("claudeCode"), "machine": .null]) else { return XCTFail("this Mac") }
        guard case .failure(let failure) = ModStartRequest.read(["kind": .string("claudeCode"), "machine": .string("dev-box")]) else {
            return XCTFail("another machine started")
        }
        XCTAssertTrue(failure.reason.hasPrefix("No other machines yet"), failure.reason)
    }
}
