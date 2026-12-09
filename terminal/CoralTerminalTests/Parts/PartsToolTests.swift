import AppKit
import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// P3.2 (docs/36 §8.5, §12.5): the loop an agent runs by itself. `coral-terminal parts status | check |
/// logs | shot`, each run as an agent runs it: the real command, which starts the app's own executable, which uses
/// the real runner and the real renderer. Every test has its own Parts folder in a temp place.
@MainActor
final class PartsToolTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!

    override func setUp() async throws {
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PartsTool-\(UUID().uuidString)").resolvingSymlinksInPath()
        folder = ConfigFolder(url: root.appendingPathComponent("App/Parts", isDirectory: true), mirrorsToDatabase: false)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try folder.prepare()
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private var parts: URL { folder.url.appendingPathComponent("mods") }

    private func write(_ id: String, view: String = PartGuide.exampleView, name: String = "Sample") throws {
        let part = parts.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: part, withIntermediateDirectories: true)
        try #"{ "id": "\#(id)", "name": "\#(name)", "kind": "mod", "version": "1.0.0", "api": 1 }"#
            .write(to: part.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        try view.write(to: part.appendingPathComponent("view.js"), atomically: true, encoding: .utf8)
    }

    /// The command as an agent types it, in this test's folder.
    private func run(_ words: String...) async throws -> (code: Int32, out: String, err: String) {
        try await Self.run(words, in: folder.url.path)
    }

    private nonisolated static func run(_ words: [String], in folder: String?) async throws -> (code: Int32, out: String, err: String) {
        let face = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/coral-terminal").path
        let arguments = ["parts"] + (folder.map { ["--folder", $0] } ?? []) + words
        // Off the main actor: `status` waits on what the manager here does meanwhile.
        return try await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: face)
            p.arguments = arguments
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            try p.run()
            let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let complained = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            return (p.terminationStatus, said, complained)
        }.value
    }

    // MARK: validate (P8.1)

    /// A repo as it is shared: the files of `ShareRepoTests`' good one, beside this test's own folder.
    private func repo(view: String = PartGuide.exampleView) throws -> URL {
        let repo = root.appendingPathComponent("repo", isDirectory: true)
        func put(_ path: String, _ text: String) throws {
            let url = repo.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try put(ShareRepo.recipe, "# Quiet\n\nA plain menu and plain notices, in a dusk theme.\n")
        try put("mods/quiet/mod.json", #"{ "id": "quiet", "name": "Quiet", "kind": "mod", "version": "1.0.0", "api": 1 }"#)
        try put("mods/quiet/view.js", view)
        try put("layouts/quiet.json", ShareRepoTests.layout())
        try put("themes/dusk.json", ShareRepoTests.theme)
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 400, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: repo.appendingPathComponent(ShareRepo.preview))
        return repo
    }

    func testValidateSaysOkForARepoTheGalleryWouldList() async throws {
        let repo = try repo()
        let reply = try await Self.run(["validate", repo.path], in: nil)
        XCTAssertEqual(reply.out, "ok: 1 mod, 1 layout, 1 theme\n", reply.err)
        XCTAssertEqual(reply.code, 0)
        // Nothing is written into the repo: what it holds is what gets pushed.
        let files = try FileManager.default.subpathsOfDirectory(atPath: repo.path).filter { !$0.hasSuffix("/") }.sorted()
        XCTAssertEqual(files, ["RECIPE.md", "layouts", "layouts/quiet.json", "mods", "mods/quiet", "mods/quiet/mod.json",
                               "mods/quiet/view.js", "preview.png", "themes", "themes/dusk.json"])
    }

    func testValidateNamesAModsLineByItsPathInTheRepo() async throws {
        let repo = try repo(view: """
        import { stack, text } from "coral/primitives";

        export function view({ agents }) {
          const names = agents.map(a => a.nam.toUpperCase());
          return stack({}, names.map(n => text(n)));
        }
        """)
        try FileManager.default.removeItem(at: repo.appendingPathComponent(ShareRepo.recipe))
        let reply = try await Self.run(["validate", repo.path], in: nil)
        XCTAssertEqual(reply.out, """
        RECIPE.md: error: is missing
        mods/quiet/view.js:4: error: render: Its code said: TypeError: cannot read property 'toUpperCase' of undefined

        """, reply.err)
        XCTAssertEqual(reply.code, 1)
    }

    func testValidateTakesAFullPathOnly() async throws {
        let reply = try await Self.run(["validate", "repo"], in: nil)
        XCTAssertEqual(reply.code, 2)
        XCTAssertEqual(reply.err, "coral-terminal: mods validate takes a repo's folder, by its full path\n")
        // A repo is checked as the gallery checks it: no folder or place of this machine's is taken.
        let repo = try repo()
        for words in [["validate", repo.path, "--slot", "sidebar"]] {
            let named = try await Self.run(words, in: nil)
            XCTAssertEqual(named.code, 2, named.out)
            XCTAssertEqual(named.err, "coral-terminal: mods validate takes no --folder or --slot\n")
        }
        let folder = try await run("validate", repo.path)
        XCTAssertEqual(folder.err, "coral-terminal: mods validate takes no --folder or --slot\n")
    }

    // MARK: share (P8.2)

    func testPrepareShareDrawsTheModsPictureFromTheCopyAndPassesTheGallerysCheck() async throws {
        try write("quiet")
        try "# Quiet\n\nA plain view.\n".write(to: parts.appendingPathComponent("quiet/RECIPE.md"), atomically: true, encoding: .utf8)
        let maybe = await PartsTool.prepareShare(.mod("quiet"), from: folder, dark: true)
        let prepared = try XCTUnwrap(maybe)
        defer { prepared.draft.staged.discard() }
        XCTAssertEqual(prepared.fixes, [])
        XCTAssertTrue(prepared.ready)
        // What the sheet shows agrees: a mod drawn with sample data is ready.
        XCTAssertTrue(PartsTool.summary(of: prepared).ready)
        XCTAssertEqual(prepared.check.read.contents, ShareRepo.Contents(mods: ["quiet"]))
        XCTAssertEqual(prepared.draft.files, ["RECIPE.md", "mods/quiet/mod.json", "mods/quiet/view.js", "preview.png"])
        let png = try Data(contentsOf: prepared.draft.url.appendingPathComponent(ShareRepo.preview))
        let size = try XCTUnwrap(ShareRepo.pngSize(png))
        XCTAssertTrue(ShareRepo.previewSide.contains(size.0) && ShareRepo.previewSide.contains(size.1), "\(size)")
        // Nothing of Coral's picture lands in the person's mod.
        XCTAssertFalse(FileManager.default.fileExists(atPath: parts.appendingPathComponent("quiet/\(PartFiles.shotName)").path))
    }

    /// A mod that only changes Claude's working words has no view to draw: its picture is Claude's line with one of its
    /// cleaned words, and the share is ready (Dad jokes, 2026-12-04). `CORAL_SHARE_SHOTS` keeps the picture.
    func testPrepareShareDrawsAWordsOnlyModsPicture() async throws {
        let mod = parts.appendingPathComponent("jokes")
        try FileManager.default.createDirectory(at: mod, withIntermediateDirectories: true)
        try #"{ "id": "jokes", "name": "Jokes", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "agents": ["spinner"] }, "spinner": { "words": ["Sorting socks with bubble sort. Slow, but sure", "Trying to catch fog. Mist", "Asking the calendar out. Its days are numbered"] } }"#
            .write(to: mod.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        try "# Jokes\n\nClaude's working words as jokes.\n".write(to: mod.appendingPathComponent("RECIPE.md"), atomically: true, encoding: .utf8)
        let maybe = await PartsTool.prepareShare(.mod("jokes"), from: folder, dark: true)
        let prepared = try XCTUnwrap(maybe)
        defer { prepared.draft.staged.discard() }
        XCTAssertEqual(prepared.fixes, [])
        XCTAssertTrue(prepared.ready)
        XCTAssertTrue(prepared.drawn)
        let png = try Data(contentsOf: prepared.draft.url.appendingPathComponent(ShareRepo.preview))
        let size = try XCTUnwrap(ShareRepo.pngSize(png))
        XCTAssertTrue(ShareRepo.previewSide.contains(size.0) && ShareRepo.previewSide.contains(size.1), "\(size)")
        if let out = ProcessInfo.processInfo.environment["CORAL_SHARE_SHOTS"] {
            try png.write(to: URL(fileURLWithPath: out).appendingPathComponent("words-only.png"))
        }
    }

    func testTheSheetShowsThePowersAPartJsonAsksFor() async throws {
        try write("old")
        let mod = parts.appendingPathComponent("old")
        try FileManager.default.removeItem(at: mod.appendingPathComponent("mod.json"))
        try #"{ "id": "old", "name": "Old", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "reads": ["git"] } }"#
            .write(to: mod.appendingPathComponent("part.json"), atomically: true, encoding: .utf8)
        try "# Old\n\nA plain view.\n".write(to: mod.appendingPathComponent("RECIPE.md"), atomically: true, encoding: .utf8)
        let maybe = await PartsTool.prepareShare(.mod("old"), from: folder, dark: true)
        let prepared = try XCTUnwrap(maybe)
        defer { prepared.draft.staged.discard() }
        // Coral loads part.json when there is no mod.json, so the sheet says what it asks for, never "nothing more".
        let powers = PartsTool.summary(of: prepared).powers
        XCTAssertFalse(powers.isEmpty)
        XCTAssertTrue(powers.contains { $0.text.localizedCaseInsensitiveContains("git") }, "\(powers.map(\.text))")
    }

    func testPrepareShareSaysAModALayoutNamesAndLacksOnce() async throws {
        let layouts = folder.url.appendingPathComponent("layouts")
        try FileManager.default.createDirectory(at: layouts, withIntermediateDirectories: true)
        try ShareRepoTests.layout(mod: "loud", theme: nil).write(to: layouts.appendingPathComponent("loud.json"), atomically: true, encoding: .utf8)
        try "# Loud\n".write(to: layouts.appendingPathComponent("loud.RECIPE.md"), atomically: true, encoding: .utf8)
        let maybe = await PartsTool.prepareShare(.layout("loud"), from: folder, dark: false)
        let prepared = try XCTUnwrap(maybe)
        defer { prepared.draft.staged.discard() }
        XCTAssertFalse(prepared.ready)
        XCTAssertEqual(prepared.lines.filter { $0.contains("loud") && !$0.contains("preview") }, ["mods/loud: error: is missing"])
    }

    /// A layout's and a theme's picture are Coral's to draw from the copy, as a mod's is (P8.2): each is the
    /// gallery's size, a PNG the check passes, and the share is ready with the recipe alone. With
    /// `CORAL_SHARE_SHOTS` naming a folder, the pictures are kept there to be looked at.
    func testPrepareShareDrawsALayoutsAndAThemesPicture() async throws {
        try write("quiet")
        try "# Quiet\n".write(to: parts.appendingPathComponent("quiet/RECIPE.md"), atomically: true, encoding: .utf8)
        let layouts = folder.url.appendingPathComponent("layouts"), themes = folder.url.appendingPathComponent("themes")
        for url in [layouts, themes] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        try ShareRepoTests.layout().write(to: layouts.appendingPathComponent("calm.json"), atomically: true, encoding: .utf8)
        try "# Calm\n".write(to: layouts.appendingPathComponent("calm.RECIPE.md"), atomically: true, encoding: .utf8)
        // A theme with colors of its own, so the kept pictures show what a person's would.
        let ansi = ["#1d1b2c", "#f0727d", "#8bd49c", "#f2c97d", "#7aa7f5", "#c79bf2", "#6fd3d6", "#d8d6e8",
                    "#3a3752", "#ff8f99", "#a5e6b4", "#ffd99a", "#9cbcff", "#dcb6ff", "#94e6e8", "#f4f2ff"]
        let dusk = ##"{ "background": "#15131f", "foreground": "#e6e3f5", "selection": "#3a3560", "cursor": "#ff8f7a", "ansi": ["##
            + ansi.map { "\"\($0)\"" }.joined(separator: ", ") + "] }"
        try dusk.write(to: themes.appendingPathComponent("dusk.json"), atomically: true, encoding: .utf8)
        try "# Dusk\n".write(to: themes.appendingPathComponent("dusk.RECIPE.md"), atomically: true, encoding: .utf8)
        let shots = ProcessInfo.processInfo.environment["CORAL_SHARE_SHOTS"]
        for thing in [ShareDraft.Thing.layout("calm"), .theme("dusk")] {
            let maybe = await PartsTool.prepareShare(thing, from: folder, dark: true)
            let prepared = try XCTUnwrap(maybe)
            defer { prepared.draft.staged.discard() }
            XCTAssertTrue(prepared.drawn, "\(thing)")
            XCTAssertTrue(prepared.ready, "\(thing): \(prepared.lines)")
            XCTAssertTrue(prepared.draft.files.contains(ShareRepo.preview))
            let png = try Data(contentsOf: prepared.draft.url.appendingPathComponent(ShareRepo.preview))
            let rep = try XCTUnwrap(NSBitmapImageRep(data: png))
            XCTAssertTrue(ShareRepo.previewSide.contains(rep.pixelsWide) && ShareRepo.previewSide.contains(rep.pixelsHigh),
                          "\(rep.pixelsWide)×\(rep.pixelsHigh)")
            XCTAssertLessThanOrEqual(png.count, ShareRepo.previewBytes)
            if let shots { try png.write(to: URL(fileURLWithPath: shots).appendingPathComponent("share-\(thing.kindWord).png")) }
        }
    }

    /// A layout's picture draws each block of a mod the copy holds as that mod draws it there, with the block's own
    /// props and size (P8.7: before, every one was a coral box). The crew sample's three shown blocks are three roles
    /// of one view, so they draw three different pictures; the stack's hidden face draws none.
    func testALayoutsPictureDrawsItsModsBlocks() async throws {
        try write("crew-board", view: PartsMenu.crewView, name: "Crew Board")
        let layout = try CoralLayout.load(Data(PartsMenu.crewLayout.utf8))
        let drawn = await SharePicture.blocks(of: layout, in: folder, dark: true)
        XCTAssertEqual(drawn.count, LayoutThumb.frames(of: layout).blocks.count)
        XCTAssertEqual(drawn.count, 3)
        let pictures = drawn.map { $0.image.tiffRepresentation }
        XCTAssertEqual(Set(pictures).count, 3, "each block draws its own role")
        // Drawn at the shape it is shown in: the block less the piece's inset, never wider than the block.
        let inset = ShareLayoutPicture.gap / 4 / ShareLayoutPicture.scale(in: SharePicture.layoutInside)
        for block in drawn {
            let shown = block.frame.insetBy(dx: inset, dy: inset)
            XCTAssertLessThan(block.image.size.width, block.frame.width)
            XCTAssertEqual(block.image.size.width, shown.width.rounded(), accuracy: 1)
            XCTAssertEqual(block.image.size.height, shown.height.rounded(), accuracy: 1)
        }
    }

    /// Blocks alike (the same mod, props and size) are run and drawn once, and that picture is shown in each.
    func testALayoutsPictureRunsBlocksAlikeOnce() async throws {
        try write("crew-board", view: PartsMenu.crewView, name: "Crew Board")
        let text = """
        { "name": "twins", "api": 2, "root": { "id": "root", "type": "row", "children": [
          { "id": "sidebar", "type": "block", "content": "coral/sidebar" },
          { "id": "work", "type": "column", "children": [
            { "id": "bar", "type": "block", "content": "coral/topbar" },
            { "id": "body", "type": "row", "children": [
              { "id": "a", "type": "block", "size": { "px": 260 }, "content": { "mod": "crew-board", "props": { "role": "wall" } } },
              { "id": "b", "type": "block", "size": { "px": 260 }, "content": { "mod": "crew-board", "props": { "role": "wall" } } },
              { "id": "main", "type": "block", "content": "coral/canvas" } ] } ] } ] },
          "sidebar": ["coral/project-header", "coral/new-agent", "coral/overview", "coral/tabs", "coral/projects"],
          "topbar": { "leading": ["coral/sidebar-toggle"], "center": ["coral/search"],
                      "trailing": ["coral/pick", "coral/needs-you", "coral/servers", "coral/connections"] } }
        """
        let layout = try CoralLayout.load(Data(text.utf8))
        let drawn = await SharePicture.blocks(of: layout, in: folder, dark: true)
        XCTAssertEqual(drawn.count, 2)
        XCTAssertTrue(drawn[0].image === drawn[1].image, "one run, shown twice")
    }

    /// A block whose mod doesn't pass its check keeps the coral box: nothing is drawn for it.
    func testALayoutsPictureKeepsTheBoxForAModThatFails() async throws {
        try write("crew-board", view: "export function view() { throw new Error('no') }", name: "Crew Board")
        let layout = try CoralLayout.load(Data(PartsMenu.crewLayout.utf8))
        let drawn = await SharePicture.blocks(of: layout, in: folder, dark: false)
        XCTAssertTrue(drawn.isEmpty)
    }

    /// A picture Coral can't draw is said, the one thing to fix, never an empty list under Can't share yet.
    func testPrepareShareSaysWhenThePictureCantBeDrawn() async throws {
        let themes = folder.url.appendingPathComponent("themes")
        try FileManager.default.createDirectory(at: themes, withIntermediateDirectories: true)
        try ShareRepoTests.theme.write(to: themes.appendingPathComponent("dusk.json"), atomically: true, encoding: .utf8)
        try "# Dusk\n".write(to: themes.appendingPathComponent("dusk.RECIPE.md"), atomically: true, encoding: .utf8)
        SharePicture.drawnInstead = { _ in nil }
        defer { SharePicture.drawnInstead = nil }
        let maybe = await PartsTool.prepareShare(.theme("dusk"), from: folder, dark: false)
        let prepared = try XCTUnwrap(maybe)
        defer { prepared.draft.staged.discard() }
        XCTAssertFalse(prepared.ready)
        XCTAssertEqual(prepared.fixes, ["preview.png: error: Coral couldn't draw the theme's picture"])
    }

    func testPrepareShareIsNotReadyWithATokenOrWithoutARecipe() async throws {
        try write("quiet", view: PartGuide.exampleView + "\n// \(ShareDraftTests.token)\n")
        let maybe = await PartsTool.prepareShare(.mod("quiet"), from: folder, dark: false)
        let prepared = try XCTUnwrap(maybe)
        defer { prepared.draft.staged.discard() }
        XCTAssertFalse(prepared.ready)
        let lines = prepared.lines.joined(separator: "\n")
        XCTAssertTrue(lines.contains("mods/quiet/RECIPE.md: error: is missing"), lines)
        XCTAssertTrue(lines.contains("GitHub token ghp_•••3f9a: error: looks like a key"), lines)
        // Said once, where the agent writes it, not again as the repo's.
        XCTAssertFalse(prepared.lines.contains("RECIPE.md: error: is missing"), lines)
        // A mod's picture is Coral's to draw: never asked of the person.
        XCTAssertFalse(lines.contains("preview.png"), lines)
        XCTAssertFalse(lines.contains(ShareDraftTests.token))
    }

    /// The repo is a stranger's: validate reads a private copy, so the repo is left exactly as it was, modes too,
    /// and a clone reached through a link above it (`/tmp` is one) is read like any other.
    func testValidateLeavesTheRepoAsItWasWhereverItIs() async throws {
        let repo = try repo()
        for path in [repo.path, repo.appendingPathComponent("layouts").path] {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        }
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
        let reply = try await Self.run(["validate", alias.appendingPathComponent("repo").path], in: nil)
        XCTAssertEqual(reply.out, "ok: 1 mod, 1 layout, 1 theme\n", reply.err)
        for path in [repo.path, repo.appendingPathComponent("layouts").path] {
            let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int)
            XCTAssertEqual(mode, 0o755, path)
        }
    }

    // MARK: check

    func testCheckSaysOkOrNamesTheFileAndTheLine() async throws {
        try write("fine")
        var reply = try await run("check", "fine")
        XCTAssertEqual(reply.out, "ok\n", reply.err)
        XCTAssertEqual(reply.code, 0)
        XCTAssertEqual(reply.err, "")

        // The planted mistake of the done-when: a property that isn't there, three lines down.
        try write("slip", view: """
        import { stack, text } from "coral/primitives";

        export function view({ agents }) {
          const names = agents.map(a => a.nam.toUpperCase());
          return stack({}, names.map(n => text(n)));
        }
        """)
        reply = try await run("check", "slip")
        XCTAssertEqual(reply.out, "view.js:4: error: render: Its code said: TypeError: cannot read property 'toUpperCase' of undefined\n1 error\n")
        XCTAssertEqual(reply.code, 1)

        // The same findings the window would leave in `view.error`, warnings too.
        try write("quiet", view: """
        import { stack, toggle } from "coral/primitives";
        export function view() { return stack({}, toggle({ value: true })); }
        """)
        reply = try await run("check", "quiet")
        XCTAssertEqual(reply.code, 0, "a warning is no failure")
        XCTAssertTrue(reply.out.hasPrefix("view.js: warning: a11y: ") && reply.out.hasSuffix("\n1 warning\n"), reply.out)

        // The sample data has an agent in each state, so a filter has something to keep and something to drop.
        try write("needs", view: """
        import { stack, text } from "coral/primitives";
        export function view({ project, agents, theme }) {
          console.log(project.name, theme, agents.map(a => a.status).join(","));
          if (agents.filter(a => a.status === "needsYou").length !== 1) throw new Error("no one waits");
          return stack({}, text("x"));
        }
        """)
        reply = try await run("check", "needs")
        XCTAssertEqual(reply.out, "ok\n")

        // No folder, no manifest, a link: said, never followed.
        reply = try await run("check", "ghost")
        XCTAssertEqual(reply.out, "ghost/: error: manifest: mods/ghost is missing\n1 error\n")
        XCTAssertEqual(reply.code, 1)
        let secret = root.appendingPathComponent("secret.js")
        try "export function view() {}".write(to: secret, atomically: true, encoding: .utf8)
        try write("linked")
        try FileManager.default.removeItem(at: parts.appendingPathComponent("linked/view.js"))
        try FileManager.default.createSymbolicLink(at: parts.appendingPathComponent("linked/view.js"), withDestinationURL: secret)
        reply = try await run("check", "linked")
        XCTAssertEqual(reply.out, "linked/: error: manifest: view.js is a link: plain files only\n1 error\n")
    }

    /// `check` changes nothing in the folder and asks the open window nothing: no `view.error`, no `.log`, no status.
    func testCheckLeavesTheFolderAsItWas() async throws {
        try write("slip", view: "export function view( {")
        let before = try FileManager.default.contentsOfDirectory(atPath: parts.appendingPathComponent("slip").path).sorted()
        let reply = try await run("check", "slip")
        XCTAssertEqual(reply.code, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: parts.appendingPathComponent("slip").path).sorted(), before)
        XCTAssertNil(PartFiles.status(in: folder))
    }

    // MARK: shot

    func testShotDrawsThePartIntoItsFolder() async throws {
        try write("fine")
        let reply = try await run("shot", "fine")
        XCTAssertEqual(reply.code, 0, reply.err)
        let path = parts.appendingPathComponent("fine/.shot.png").path
        XCTAssertEqual(reply.out, path + "\n")
        let light = try XCTUnwrap(NSBitmapImageRep(data: try Data(contentsOf: URL(fileURLWithPath: path))))
        XCTAssertEqual(light.pixelsWide, Int(PartsTool.shotSize.width))
        XCTAssertEqual(light.pixelsHigh, Int(PartsTool.shotSize.height))
        // Something is drawn: the sample's three agents are rows of ink on the canvas.
        func ink(_ image: NSBitmapImageRep) -> (background: NSColor, other: Int) {
            let background = image.colorAt(x: image.pixelsWide - 2, y: image.pixelsHigh - 2)!
            var other = 0
            for y in stride(from: 0, to: image.pixelsHigh, by: 4) {
                for x in stride(from: 0, to: image.pixelsWide, by: 4) where image.colorAt(x: x, y: y) != background { other += 1 }
            }
            return (background, other)
        }
        XCTAssertGreaterThan(ink(light).other, 150, "the view is in the picture")
        XCTAssertGreaterThan(ink(light).background.usingColorSpace(.deviceRGB)!.brightnessComponent, 0.8, "Light")

        let dark = try await run("shot", "fine", "--dark")
        XCTAssertEqual(dark.code, 0, dark.err)
        let night = try XCTUnwrap(NSBitmapImageRep(data: try Data(contentsOf: URL(fileURLWithPath: path))))
        XCTAssertLessThan(ink(night).background.usingColorSpace(.deviceRGB)!.brightnessComponent, 0.3, "Dark")
        XCTAssertGreaterThan(ink(night).other, 150)

        // The picture is Coral's own file: no load reads it, so it starts nothing and changes no fingerprint.
        XCTAssertNil(try PartFiles.read("fine", in: folder).assets[".shot.png"])
        XCTAssertEqual(try PartFiles.read("fine", in: folder).files.keys.sorted(), ["view.js"])

        // A folder that doesn't load has no picture: the findings are the answer.
        try write("slip", view: "export function view( {")
        let none = try await run("shot", "slip")
        XCTAssertEqual(none.code, 1)
        XCTAssertTrue(none.out.hasPrefix("view.js:1: error: render: "), none.out)
        XCTAssertFalse(FileManager.default.fileExists(atPath: parts.appendingPathComponent("slip/.shot.png").path))
    }

    /// A link where the picture goes is replaced, never written through.
    func testShotNeverWritesThroughALink() async throws {
        try write("fine")
        let secret = root.appendingPathComponent("secret.txt")
        try "mine".write(to: secret, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: parts.appendingPathComponent("fine/.shot.png"), withDestinationURL: secret)
        let reply = try await run("shot", "fine")
        XCTAssertEqual(reply.code, 0, reply.err)
        XCTAssertEqual(try String(contentsOf: secret, encoding: .utf8), "mine")
        XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: parts.appendingPathComponent("fine/.shot.png").path))
    }

    // MARK: status and logs

    /// With no window watching, `status` says so and exits 3: a status file left by an app that ended, or one that
    /// names some other process, is not news.
    func testStatusSaysWhenCoralIsNotRunning() async throws {
        try write("fine")
        var reply = try await run("status")
        XCTAssertEqual(reply.code, 3)
        XCTAssertEqual(reply.out, "")
        XCTAssertEqual(reply.err, "coral-terminal: Coral Terminal isn't running, so nothing is loaded. `mods check <id>` tries a folder without it.\n")
        // launchd is running, and is not Coral.
        PartFiles.setStatus(PartsStatus(pid: 1, parts: ["fine": .init(state: .loaded, fingerprint: "x")]), in: folder)
        reply = try await run("status", "fine")
        XCTAssertEqual(reply.code, 3)
        XCTAssertFalse(PartsTool.isThisApp(1))
        XCTAssertFalse(PartsTool.isThisApp(0))
        XCTAssertFalse(PartsTool.isThisApp(-1))
        XCTAssertTrue(PartsTool.isThisApp(getpid()))
    }

    func testStatusFollowsTheWindowAndLogsPrintTheLog() async throws {
        let manager = PartsManager(folder: folder, client: PartsRunnerClient())
        defer { manager.stop() }
        func scan() async {
            manager.scan()
            await manager.settle()
            await manager.idle()
        }
        try write("fine", view: PartGuide.exampleView.replacingOccurrences(of: "const shown", with: "console.log(\"drew \\u001b]0;title\\u0007\" + agents.length);\n  const shown"))
        try write("never", view: "export function view( {")
        await scan()
        manager.appeared("fine")
        await manager.idle()

        var reply = try await run("status")
        XCTAssertEqual(reply.out, "fine loaded\nnever error view.js:1: Its code said: SyntaxError: invalid property name\n")
        XCTAssertEqual(reply.code, 1, "something is not loaded")
        reply = try await run("status", "fine")
        XCTAssertEqual(reply.out, "fine loaded\n")
        XCTAssertEqual(reply.code, 0)

        // The log, as plain text: what a view printed can't move a terminal's cursor or set its title.
        reply = try await run("logs", "fine")
        XCTAssertEqual(reply.code, 0)
        XCTAssertTrue(reply.out.contains("console: drew \\u{1B}]0;title\\u{7}"), reply.out)
        XCTAssertFalse(reply.out.unicodeScalars.contains { $0.value == 0x1B || $0.value == 0x07 })
        reply = try await run("logs", "never")
        XCTAssertEqual(reply.out, "")

        // A refused save: the version before it still shows, and the line says why and where.
        try write("fine", view: PartGuide.exampleView + "\nnull.x;\n")
        // Coral hasn't read it yet: `status` waits a moment for it, and here nobody scans.
        let clock = ContinuousClock()
        let start = clock.now
        reply = try await run("status", "fine")
        XCTAssertEqual(reply.out, "fine unread\n")
        XCTAssertEqual(reply.code, 1)
        XCTAssertGreaterThan(clock.now - start, .seconds(1))
        // It reads it while the command waits: the answer is the real one.
        let path = folder.url.path
        async let asked = Self.run(["status", "fine"], in: path)
        try await Task.sleep(for: .milliseconds(400))
        await scan()
        reply = try await asked
        XCTAssertTrue(reply.out.hasPrefix("fine last-good view.js:"), reply.out)
        XCTAssertTrue(reply.out.contains("Its code said: TypeError"), reply.out)
        XCTAssertEqual(reply.code, 1)

        // Fixed, with a warning left.
        try write("fine", view: """
        import { stack, toggle } from "coral/primitives";
        export function view() { return stack({}, toggle({ value: true })); }
        """)
        await scan()
        reply = try await run("status", "fine")
        // The window's own finding is said under it, as it found it: an agent can't see the window.
        XCTAssertTrue(reply.out.hasPrefix("fine loaded (1 finding, as the window drew it)\n  view.js"), reply.out)
        XCTAssertEqual(reply.out.split(separator: "\n").count, 2, reply.out)
        XCTAssertEqual(reply.code, 0)
        // Taken away.
        try FileManager.default.removeItem(at: parts.appendingPathComponent("never"))
        reply = try await run("status", "never")
        XCTAssertEqual(reply.out, "never gone\n")
        XCTAssertEqual(reply.code, 1)

        // What the status file says is the Part's words in part, and anyone's who can write the folder: one plain
        // line each, whatever is in it.
        // A Part whose block isn't written yet is there, with its reason: "gone" is only a folder that is gone.
        try write("card")
        try #"{ "id": "card", "name": "Card", "kind": "mod", "version": "1.0.0", "api": 1, "blocks": { "you/card": "^1" } }"#
            .write(to: parts.appendingPathComponent("card/mod.json"), atomically: true, encoding: .utf8)
        await scan()
        reply = try await run("status", "card")
        XCTAssertEqual(reply.out, "card error blocks is missing\n")

        var forged = try XCTUnwrap(PartFiles.status(in: folder))
        // A key that could be no folder's name is never printed.
        forged.parts["x\nfine loaded\u{1B}[2J"] = .init(state: .loaded, fingerprint: "problem:x")
        PartFiles.setStatus(forged, in: folder)
        reply = try await run("status")
        XCTAssertFalse(reply.out.unicodeScalars.contains { $0.value == 0x1B }, reply.out)
        XCTAssertEqual(reply.out.split(separator: "\n").filter { $0.hasSuffix("loaded") || $0.contains(" loaded ") }.count, 1, reply.out)
        forged.parts["fine"]?.state = .stopped
        forged.parts["fine"]?.problem = "x\nother loaded\u{1B}[2J" + String(repeating: "y", count: 5_000)
        PartFiles.setStatus(forged, in: folder)
        reply = try await run("status", "fine")
        XCTAssertEqual(reply.out.split(separator: "\n").count, 1)
        XCTAssertTrue(reply.out.hasPrefix("fine stopped x other loaded [2Jyyy"), String(reply.out.prefix(60)))
        XCTAssertLessThan(reply.out.count, 400)
    }

    // MARK: The words

    func testWhatIsNotACommandIsSaidSo() async throws {
        for (words, message) in [
            (["check"], "mods check needs an id: the folder's name in mods/"),
            (["shot"], "mods shot needs an id: the folder's name in mods/"),
            (["logs"], "mods logs needs an id: the folder's name in mods/"),
            (["check", "../../etc"], "mods check takes one id: the folder's name in mods/"),
            (["check", "a", "b"], "mods check takes one id: the folder's name in mods/"),
            (["logs", "Fine"], "mods logs takes one id: the folder's name in mods/"),
        ] {
            let reply = await PartsTool.run(["--folder", folder.url.path] + words)
            XCTAssertEqual(reply, PartsTool.Reply(code: 2, err: "coral-terminal: \(message)\n"), words.joined(separator: " "))
        }
        let reply = await PartsTool.run(["--folder", "relative", "check", "a"])
        XCTAssertEqual(reply.code, 2)
        // A folder named by hand that isn't there is a slip: nothing is made.
        let typo = root.appendingPathComponent("typo/Parts").path
        let slip = await PartsTool.run(["--folder", typo, "status"])
        XCTAssertEqual(slip, PartsTool.Reply(code: 2, err: "coral-terminal: --folder: no folder at that path\n"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: typo))
        // Through the command too, with its exit code.
        let typed = try await run("check")
        XCTAssertEqual(typed.code, 2)
        XCTAssertEqual(typed.err, "coral-terminal: mods check needs an id: the folder's name in mods/\n")
        XCTAssertEqual(typed.out, "")
    }

    /// The app started for a command is no second Coral Terminal: it opens no window, takes no Dock place and is
    /// gone when it has answered.
    func testTheCommandLeavesNoAppBehind() async throws {
        try write("fine")
        let before = Set(NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }.map(\.processIdentifier))
        _ = try await run("shot", "fine")
        let after = Set(NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }.map(\.processIdentifier))
        XCTAssertEqual(after, before)
    }
}
