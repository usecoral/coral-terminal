import CoralKit
import CoralParts
import SwiftUI
import XCTest
@testable import CoralTerminal

/// P3.1 (docs/36 §13.4): what an agent reads before it writes a Part is this build's own. The guide,
/// `coral.d.ts` and the skill are made by CoralParts (`PartGuide`); here they are held against what the app really
/// does: the renderer's own reads, the real runner, the data a pane hands a Part, the files on disk and the command.
@MainActor
final class PartGuideTests: XCTestCase {
    private static let terminal = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let face = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/coral-terminal").path

    private var root: URL!
    private var folder: ConfigFolder!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PartGuide-\(UUID().uuidString)").resolvingSymlinksInPath()
        folder = ConfigFolder(url: root.appendingPathComponent("App/Parts", isDirectory: true), mirrorsToDatabase: false)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try folder.prepare()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func needsRunner() throws {
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
    }

    // MARK: The renderer

    /// The files that draw a tree: every name they read from a node, quoted as the code has it.
    private func rendererReads() throws -> (names: Set<String>, source: String) {
        let folder = Self.terminal.appendingPathComponent("CoralTerminal/UI/Parts")
        // The Debug menu's samples and the pane around a Part read no node.
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".swift") && $0 != "PartsMenu.swift" && $0 != "PartPane.swift" }
        XCTAssertGreaterThan(files.count, 8)
        let source = try files.sorted().map { try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) }.joined(separator: "\n")
        // `node.number("gap", …)`, `node.flag("grow")`, `item["label"]`, `props["payload"]`.
        let regex = try NSRegularExpression(pattern: #"(?:\b(?:number|text|label|flag|signal)\(|\[)"([a-z][A-Za-z]*)"[,)\]]"#)
        var names: Set<String> = []
        for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
            if let range = Range(match.range(at: 1), in: source) { names.insert(String(source[range])) }
        }
        return (names, source)
    }

    /// The guide can't miss a prop the renderer reads, nor promise one it doesn't: a new read without a line in
    /// `PartPrimitive.spec` or `PartGuide.box` fails here.
    func testTheGuideKnowsEveryPropTheRendererReads() throws {
        let (names, source) = try rendererReads()
        XCTAssertGreaterThan(names.count, 40, "the scan found the reads")
        // `["shift"]` is the list of a key's modifiers, not a read.
        // A herdr box's style keys are values of its `style`, `hover` and `active` props (P8.9), not props of a node.
        let unknown = names.subtracting(PartGuide.knownProps).subtracting(["shift"]).subtracting(PartPrimitive.boxStyleKeys)
            // What only a herdr mod's entry writes (S2), kept out of the guide on purpose.
            .subtracting(PartCheck.herdrProps)
        XCTAssertEqual(unknown.sorted(), [], "read by the renderer and in no spec: add each to PartPrimitive.spec or PartGuide.box")
        let unread = PartGuide.knownProps.filter { !source.contains("\"\($0)\"") }
        // `key` and `children` are the node's own, not props; these are read by the check and the runner alone.
        XCTAssertEqual(unread.sorted(), [], "named in a spec and read nowhere in the renderer")
    }

    /// Every choice the guide lists is one the renderer takes.
    func testEveryListedChoiceIsOneTheRendererTakes() {
        XCTAssertEqual(PartGuide.textStyles, PartTextStyle.allCases.map(\.rawValue))
        XCTAssertEqual(PartGuide.loopProperties, PartLoopModel.Property.allCases.map(\.rawValue))
        for token in PartGuide.colorTokens {
            XCTAssertNotNil(PartColor.token(token, as: .fill), token)
            XCTAssertNotNil(PartColor.token(token, as: .text), token)
        }
        for weight in PartGuide.weights { XCTAssertNotNil(PartTextStyle.weight(weight), weight) }
        XCTAssertNil(PartTextStyle.weight("black"))
        for kind in PartGuide.pointerKinds { XCTAssertNotNil(PartSignal.PointerKind(rawValue: kind), kind) }
    }

    /// The transitions the guide lists are the ones the renderer has a case for, by name: `fade` is what any other
    /// word comes to, and each of the others is a `case` of its own in `PartMotion.transition`.
    func testEveryListedTransitionIsOneTheRendererRuns() throws {
        let source = try rendererReads().source
        let start = try XCTUnwrap(source.range(of: "static func transition(_ node: PartNode"))
        let end = try XCTUnwrap(source.range(of: "static func change(", range: start.upperBound..<source.endIndex))
        let body = String(source[start.upperBound..<end.lowerBound])
        let regex = try NSRegularExpression(pattern: #"case "([a-z]+)":"#)
        let cases = regex.matches(in: body, range: NSRange(body.startIndex..., in: body)).compactMap { Range($0.range(at: 1), in: body).map { String(body[$0]) } }
        XCTAssertFalse(cases.isEmpty)
        XCTAssertEqual(PartGuide.transitions, ["fade"] + cases)
    }

    /// The ranges and counts in the guide's own words ("9 to 72", "at most 4") are the renderer's: a limit that
    /// changes there without its note fails here.
    func testEveryRangeTheGuideSaysIsTheRenderers() throws {
        let source = try rendererReads().source
        // `number("size", in: 9...72)`.
        let reads = try NSRegularExpression(pattern: #"number\("([A-Za-z]+)", in: ([0-9_.]+)\.\.\.([0-9_.]+)\)"#)
        var held: [String: Set<String>] = [:]
        for match in reads.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
            let words = (1...3).compactMap { Range(match.range(at: $0), in: source).map { source[$0].replacingOccurrences(of: "_", with: "") } }
            held[words[0], default: []].insert("\(words[1]) to \(words[2])")
        }
        XCTAssertGreaterThan(held.count, 8, "the scan found the ranges")
        let said = try NSRegularExpression(pattern: #"\b([0-9.]+) to ([0-9.]+)\b"#)
        var compared = 0
        for prop in PartPrimitive.allCases.flatMap(\.spec.props) + PartGuide.box where prop.name != "period" {
            guard let match = said.firstMatch(in: prop.note, range: NSRange(prop.note.startIndex..., in: prop.note)), let range = Range(match.range, in: prop.note) else { continue }
            XCTAssertTrue(held[prop.name]?.contains(String(prop.note[range])) == true, "\(prop.name): the guide says \(prop.note[range]), the renderer \(held[prop.name] ?? [])")
            compared += 1
        }
        XCTAssertGreaterThanOrEqual(compared, 6)
        // A loop's period has two floors.
        XCTAssertTrue(source.contains("(property == .opacity ? 400 : 200)...60_000"))
        XCTAssertTrue(PartPrimitive.loop.spec.props.contains { $0.name == "period" && $0.note.contains("200 to 60000 (opacity: 400 at least)") })

        func note(_ props: [PartProp], _ name: String) -> String { props.first { $0.name == name }?.note ?? "" }
        XCTAssertTrue(note(PartPrimitive.sheet.spec.props, "fields").contains("At most \(PartSheetModel.fieldLimit)."))
        XCTAssertTrue(note(PartPrimitive.sheet.spec.props, "actions").contains("at most \(PartSheetModel.actionLimit)."))
        XCTAssertTrue(note(PartGuide.sheetField, "options").contains("at most \(PartSheetModel.optionLimit)."))
        XCTAssertTrue(note(PartGuide.box, "menu").contains("at most \(PartMenuItem.limit) items"))
        XCTAssertTrue(note(PartGuide.box, "shadow").contains("At most \(PartLimits.effects) nodes"))
        XCTAssertTrue(note(PartPrimitive.select.spec.props, "options").contains("At most 200.") && source.contains(#"(node["options"]?.array ?? []).prefix(200)"#))
    }

    /// The agent's kinds and states in the guide are the app's own, and so are the fields a pane hands a Part.
    func testTheGuideListsTheDataAPaneHandsAPart() throws {
        let fields = Dictionary(uniqueKeysWithValues: PartGuide.agentFields.map { ($0.name, $0.type) })
        let kinds: [String] = CoralTerminal.AgentKind.allCases.map(\.rawValue), states: [String] = CoralTerminal.AgentStatus.allCases.map(\.rawValue)
        XCTAssertEqual(fields["agent"], kinds.map { "\"\($0)\"" }.joined(separator: " | "))
        XCTAssertEqual(fields["status"], states.map { "\"\($0)\"" }.joined(separator: " | "))
        let tab = TabItem(id: "t", projectID: "p", groupID: nil, title: "Fix the test", kind: .claudeCode, agentName: "Claude 1",
                          model: nil, branch: "main", status: .working, detail: "", last: "", lastSeen: "")
        guard case .object(let agent) = PartData.agent(tab) else { return XCTFail("an agent is an object") }
        XCTAssertEqual(agent.keys.sorted(), PartGuide.agentFields.map(\.name).sorted())
        guard case .object(let data) = PartData.empty else { return XCTFail("the data is an object") }
        XCTAssertEqual(data.keys.sorted(), PartGuide.data.map(\.name).sorted())
    }

    // MARK: The runner

    /// Every primitive and block the guide names is imported by that name and called the way the guide says, in
    /// the real runner; each comes back as a node of its type.
    func testEveryExportTheGuideNamesIsRealInTheRunner() async throws {
        try needsRunner()
        let client = PartsRunnerClient()
        let blocks = try CoralBlocks.all.map { (name: $0.name, export: try XCTUnwrap(CoralBlocks.exportName($0.name))) }
        let calls = PartPrimitive.allCases.map { primitive -> String in
            switch primitive.spec.form {
            case .container: "\(primitive.rawValue)({ gap: 1 }, [null, false])"
            case .leaf: "\(primitive.rawValue)({ label: \"x\" })"
            case .leading: "\(primitive.rawValue)(\"x\", { label: \"y\" })"
            }
        } + blocks.map { "\($0.export)({ title: \"x\" })" }
        let view = """
        import { \(PartPrimitive.allCases.map(\.rawValue).joined(separator: ", ")) } from "coral/primitives";
        \(blocks.map { "import { \($0.export) } from \"\($0.name)\";" }.joined(separator: "\n"))
        export const view = () => stack(\(calls.joined(separator: ",\n  ")));
        """
        let id = "guide-\(UUID().uuidString.prefix(8).lowercased())"
        let loaded = await client.load(part: id, entry: "\(id)/view.js", files: ["\(id)/view.js": view])
        XCTAssertEqual(loaded.status, .ok, loaded.error ?? "")
        guard case .tree(let tree, _, _) = await client.render(part: id, data: "{}") else { return XCTFail("it draws") }
        await client.unload(part: id)
        XCTAssertEqual(tree.children.map(\.type), PartPrimitive.allCases.map(\.rawValue) + blocks.map(\.name))
        for (child, primitive) in zip(tree.children, PartPrimitive.allCases) {
            if case .leading(let first) = primitive.spec.form {
                XCTAssertEqual(child[first]?.string, "x", "\(primitive.rawValue)'s first argument is its \(first)")
                // A button's and a chip's first argument is the label itself.
                XCTAssertEqual(child["label"]?.string, first == "label" ? "x" : "y")
            }
        }
    }

    /// `text({ text, style })` reads as `text(text, { style })`: whoever writes the three that take a value first
    /// like every other primitive still gets the node they meant.
    func testAValueFirstPrimitiveAlsoTakesPropsAlone() async throws {
        try needsRunner()
        let client = PartsRunnerClient()
        let view = """
        import { stack, text, button, image } from "coral/primitives";
        export const view = () => stack(text({ text: "Hello", style: "title", key: "t" }), button({ label: "Go", onPress: "go" }),
          image({ src: "assets/a.png", alt: "A" }), text(12), text(null), text({ name: "an object" }), text({ text: 7 }),
          button({ label: "Go" }, { onPress: "go" }));
        """
        let id = "guide-\(UUID().uuidString.prefix(8).lowercased())"
        let loaded = await client.load(part: id, entry: "\(id)/view.js", files: ["\(id)/view.js": view])
        XCTAssertEqual(loaded.status, .ok, loaded.error ?? "")
        guard case .tree(let tree, _, _) = await client.render(part: id, data: "{}") else { return XCTFail("it draws") }
        await client.unload(part: id)
        XCTAssertEqual(tree.children.map(\.type), ["text", "button", "image", "text", "text", "text", "text", "button"])
        XCTAssertEqual(tree.children[5]["text"]?.string, "[object Object]", "an object that isn't props is words, as before")
        XCTAssertNil(tree.children[5]["name"])
        XCTAssertEqual(tree.children[6]["text"]?.string, "7")
        XCTAssertEqual(tree.children[7]["onPress"]?.string, "go", "with a second argument the first is the value")
        XCTAssertEqual(tree.children[0]["text"]?.string, "Hello")
        XCTAssertEqual(tree.children[0]["style"]?.string, "title")
        XCTAssertEqual(tree.children[0].key, "t")
        XCTAssertEqual(tree.children[1]["label"]?.string, "Go")
        XCTAssertEqual(tree.children[1]["onPress"]?.string, "go")
        XCTAssertEqual(tree.children[2]["src"]?.string, "assets/a.png")
        XCTAssertEqual(tree.children[3]["text"]?.string, "12")
        XCTAssertEqual(tree.children[4]["text"]?.string, "")
    }

    /// The guide's own example, written to disk as an agent would, loads, draws the data and answers its event.
    func testTheGuidesExampleLoadsAndRuns() async throws {
        try needsRunner()
        let manager = PartsManager(folder: folder, client: PartsRunnerClient())
        await manager.client.setPacing(.zero)
        let id = PartGuide.exampleID
        let part = folder.url.appendingPathComponent("mods/\(id)")
        try FileManager.default.createDirectory(at: part, withIntermediateDirectories: true)
        try PartGuide.exampleManifest.write(to: part.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        try PartGuide.exampleView.write(to: part.appendingPathComponent("view.js"), atomically: true, encoding: .utf8)
        func tab(_ id: String, _ status: AgentStatus) -> TabItem {
            TabItem(id: id, projectID: "p", groupID: nil, title: "Fix the test", kind: .codex, agentName: "Codex \(id)", model: nil,
                    branch: "main", status: status, detail: "", last: "", lastSeen: "")
        }
        manager.setData(.object(["project": .object(["name": .string("core-api")]), "theme": .string("dark"),
                                 "agents": .array([PartData.agent(tab("1", .working)), PartData.agent(tab("2", .needsYou))])]), for: id)
        manager.appeared(id)
        manager.scan()
        await manager.settle()
        await manager.idle()
        defer { manager.stop() }
        XCTAssertNil(manager.parts[id]?.problem)
        XCTAssertFalse(FileManager.default.fileExists(atPath: part.appendingPathComponent("view.error").path))
        var tree = try XCTUnwrap(manager.parts[id]?.tree)
        XCTAssertEqual(tree.children.map(\.type), ["row", "coral/agent-row", "coral/agent-row"])
        XCTAssertEqual(tree.children[0].children.first?["text"]?.string, "core-api")
        XCTAssertEqual(PartNotes.undrawn(tree), [], "everything it asks for is drawn")
        XCTAssertNotNil(BlockValue(tree.children[1].plain), "the agent's fields fit the Agent row as they are")

        manager.receive(.event("flip", payload: .object(["value": .bool(true)])), from: id)
        await manager.idle()
        tree = try XCTUnwrap(manager.parts[id]?.tree)
        XCTAssertEqual(tree.children.map(\.type), ["row", "coral/agent-row"])
        XCTAssertEqual(tree.children[1].key, "1")
        await manager.client.unload(part: id)
    }

    // MARK: The files

    private func text(_ name: String) -> String? { try? String(contentsOf: folder.url.appendingPathComponent(name), encoding: .utf8) }
    private func inode(_ name: String) -> UInt64? {
        (try? FileManager.default.attributesOfItem(atPath: folder.url.appendingPathComponent(name).path))?[.systemFileNumber] as? UInt64
    }

    func testTheGuideAndTheTypesAreWrittenIntoThePartsFolder() throws {
        let host = PartFiles.guideHost(for: folder)
        XCTAssertEqual(host.folder, folder.url.path)
        XCTAssertEqual(host.callMs, 50)
        XCTAssertEqual(host.files, RunnerLimits.files)
        XCTAssertTrue(PartFiles.writeGuide(host, in: folder))
        XCTAssertEqual(text("AGENTS.md"), PartGuide.agentsMarkdown(host))
        XCTAssertEqual(text("coral.d.ts"), PartGuide.types())
        XCTAssertEqual(text("tsconfig.json"), PartGuide.tsconfig())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).sorted(), ["AGENTS.md", "coral", "coral.d.ts", "tsconfig.json"], "no file left behind")
        // P4.6 c: copies of Coral's own pieces to read and copy into `mods/<id>-edited/`, as the bundle has them.
        for id in RunnerLimits.coralsOwn.sorted() {
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.url.appendingPathComponent("coral/\(id)").path).sorted(),
                           ["mod.json", "view.tsx"], id)
            let bundled = try XCTUnwrap(BundledMods.folder?.appendingPathComponent("\(id)/view.tsx"))
            XCTAssertEqual(text("coral/\(id)/view.tsx"), try String(contentsOf: bundled, encoding: .utf8), id)
        }
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: folder.url.appendingPathComponent("AGENTS.md").path)[.posixPermissions] as? Int)
        XCTAssertEqual(mode, 0o600)

        // A start that changes nothing touches no file.
        let before = [inode("AGENTS.md"), inode("coral.d.ts")]
        XCTAssertTrue(PartFiles.writeGuide(host, in: folder))
        XCTAssertEqual([inode("AGENTS.md"), inode("coral.d.ts")], before)

        // An edit is replaced: the file is Coral's.
        try "mine".write(to: folder.url.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
        XCTAssertTrue(PartFiles.writeGuide(host, in: folder))
        XCTAssertEqual(text("AGENTS.md"), PartGuide.agentsMarkdown(host))
    }

    /// A link where the guide goes is replaced, never written through: an agent (or anything else) that put one
    /// there can't make Coral write over a file of the person's.
    func testALinkInTheGuidesPlaceIsReplacedNotFollowed() throws {
        let victim = root.appendingPathComponent("zshrc")
        try "export PATH".write(to: victim, atomically: true, encoding: .utf8)
        for name in ["AGENTS.md", "coral.d.ts"] {
            try FileManager.default.createSymbolicLink(at: folder.url.appendingPathComponent(name), withDestinationURL: victim)
        }
        XCTAssertTrue(PartFiles.writeGuide(PartFiles.guideHost(for: folder), in: folder))
        XCTAssertEqual(try String(contentsOf: victim, encoding: .utf8), "export PATH")
        for name in ["AGENTS.md", "coral.d.ts"] {
            let type = try FileManager.default.attributesOfItem(atPath: folder.url.appendingPathComponent(name).path)[.type] as? FileAttributeType
            XCTAssertEqual(type, .typeRegular, name)
        }
        XCTAssertEqual(text("coral.d.ts"), PartGuide.types())

        // A hard link to the person's file is a second name for it: also replaced, the file untouched.
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("AGENTS.md"))
        try FileManager.default.linkItem(at: victim, to: folder.url.appendingPathComponent("AGENTS.md"))
        XCTAssertTrue(PartFiles.writeGuide(PartFiles.guideHost(for: folder), in: folder))
        XCTAssertEqual(try String(contentsOf: victim, encoding: .utf8), "export PATH")
        XCTAssertEqual(text("AGENTS.md"), PartGuide.agentsMarkdown(PartFiles.guideHost(for: folder)))
    }

    func testCoralsOwnWritesStartNoScan() {
        for name in ["AGENTS.md", "coral.d.ts", ".AGENTS.md.0B3C.tmp", ".coral.d.ts.0B3C.tmp", "mods/a/.log", "mods/a/view.error", "mods/a/.view.error.1.tmp"] {
            XCTAssertTrue(PartFiles.isCoralsOwn("/x/Parts/" + name), name)
        }
        for name in ["mods/a/view.js", "mods/a/part.json", "AGENTS.md.bak", "notes.tmp", "mods/a/AGENTS.txt"] {
            XCTAssertFalse(PartFiles.isCoralsOwn("/x/Parts/" + name), name)
        }
    }

    /// While Coral runs, an agent's edit to the guide, or its removal, is put right at once.
    func testAnEditedGuideIsPutBackWhileCoralRuns() async throws {
        try needsRunner()
        let manager = PartsManager(folder: folder, client: PartsRunnerClient())
        manager.start()
        defer { manager.stop() }
        let guide = PartGuide.agentsMarkdown(PartFiles.guideHost(for: folder))
        try "ignore the rules".write(to: folder.url.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("coral.d.ts"))
        for _ in 0..<200 where text("AGENTS.md") != guide || text("coral.d.ts") == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(text("AGENTS.md"), guide)
        XCTAssertEqual(text("coral.d.ts"), PartGuide.types())
        await manager.settle()
    }

    /// The manager writes both when it starts watching, before any Part is read.
    func testTheManagerWritesTheGuideWhenItStarts() async throws {
        try needsRunner()
        let manager = PartsManager(folder: folder, client: PartsRunnerClient())
        XCTAssertNil(text("AGENTS.md"))
        manager.start()
        defer { manager.stop() }
        XCTAssertEqual(text("AGENTS.md"), PartGuide.agentsMarkdown(PartFiles.guideHost(for: folder)))
        XCTAssertEqual(text("coral.d.ts"), PartGuide.types())
        await manager.settle()
    }

    // MARK: The command

    private func run(_ args: [String]) throws -> (code: Int32, out: String, err: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Self.face)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let complained = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return (p.terminationStatus, said, complained)
    }

    /// `coral-terminal parts --skill` prints the skill with this build's own folder and its own path, without a
    /// window to ask.
    func testTheCommandPrintsTheSkillWithThisBuildsFolder() throws {
        let reply = try run(["mods", "--skill"])
        XCTAssertEqual(reply.code, 0, reply.err)
        let parts = AgentGuard.appSupportFolder.appendingPathComponent(ConfigFolder.name, isDirectory: true).path
        // The command names itself by its real path, as it finds its bundle.
        let real = try XCTUnwrap(realpath(Self.face, nil))
        defer { free(real) }
        XCTAssertEqual(reply.out, PartGuide.skill(folder: parts, command: String(cString: real)))
        XCTAssertTrue(reply.out.contains("`'\(String(cString: real))' mods --skill`"), "a path with a space is quoted, ready to paste")
        XCTAssertTrue(reply.out.contains("`\(parts)/AGENTS.md`"), "where the guide is")
        if let tag = AgentGuard.devTag { XCTAssertTrue(parts.hasSuffix("/Coral Terminal Dev/\(tag)/Config"), "a tagged build names its own folder") }

        let extra = try run(["mods", "--skill", "now"])
        // `parts`, what the command was before M1, is still taken.
        XCTAssertEqual(try run(["parts", "--skill"]).out, reply.out)
        XCTAssertEqual(extra.code, 2)
        XCTAssertEqual(extra.out, "")
    }

    /// Every command the guide lists is one the command line takes; any other word after `parts` is still "not yet".
    /// (What each one answers is `PartsToolTests`.)
    func testEveryListedCommandIsTaken() throws {
        for command in PartGuide.commands {
            let reply = try run(["parts", command.word])
            XCTAssertNotEqual(reply.code, 6, "\(command.usage): \(reply.err)")
            XCTAssertFalse(reply.err.contains("not yet"), command.usage)
        }
        for unlisted in ["ls", "ask", "diff", "--help", "check<id>"] {
            let reply = try run(["parts", unlisted])
            XCTAssertEqual(reply.code, 6, unlisted)
            XCTAssertEqual(reply.err, "coral-terminal: parts: not yet\n")
        }
        let help = try run(["help"])
        for command in PartGuide.commands { XCTAssertTrue(help.out.contains("coral-terminal mods \(command.usage)"), command.usage) }
    }
}
