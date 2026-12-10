import AppKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// P8.2 (docs/36 §17.3): one thing of the person's put together as the repo it will be pushed as, in
/// a private folder, and read for keys before anything goes public. No runner: the picture and the gallery's check
/// are `PartsToolTests.testPrepareShare*`.
@MainActor
final class ShareDraftTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!
    private var drafts: [ShareDraft.Draft] = []

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ShareDraft-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        folder = ConfigFolder(url: root.appendingPathComponent("Config", isDirectory: true), mirrorsToDatabase: false)
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        drafts.forEach { $0.staged.discard() }
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    // MARK: Fixtures

    /// A real-looking GitHub token, built so this file holds none.
    static let token = "ghp_" + "Zx81Qm4vT7cR2pLk9WnB5yHs3dFj6Ag03f9a"

    private func write(_ path: String, _ text: String) throws {
        let url = folder.url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func mod(_ id: String, view: String = PartGuide.exampleView, recipe: Bool = true) throws {
        try write("mods/\(id)/mod.json", #"{ "id": "\#(id)", "name": "Quiet", "kind": "mod", "version": "1.0.0", "api": 1 }"#)
        try write("mods/\(id)/view.js", view)
        if recipe { try write("mods/\(id)/RECIPE.md", "# \(id)\n\nA plain view.\n") }
    }

    private func picture(at path: String) throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 400, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
        let url = folder.url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
    }

    private func prepare(_ thing: ShareDraft.Thing) throws -> ShareDraft.Draft {
        var draft = try XCTUnwrap(ShareDraft.prepare(thing, from: folder))
        drafts.append(draft)
        ShareDraft.scan(&draft)
        return draft
    }

    private func listing(_ url: URL) throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: url.path).sorted()
    }

    // MARK: Tests

    func testAModIsSharedWithItsRecipeAtTheRootAndNoneOfCoralsOwnFiles() throws {
        try mod("quiet")
        try write("mods/quiet/view.error", "view.js:1: error: old")
        try write("mods/quiet/.log", "a line")
        try write("mods/quiet/sample/data.json", "{}")
        try write("mods/other/mod.json", "{}")
        let draft = try prepare(.mod("quiet"))
        XCTAssertEqual(draft.findings, [])
        XCTAssertEqual(draft.secrets, [])
        XCTAssertEqual(draft.files, ["RECIPE.md", "mods/quiet/mod.json", "mods/quiet/sample/data.json", "mods/quiet/view.js"])
        XCTAssertEqual(try String(contentsOf: draft.url.appendingPathComponent("RECIPE.md"), encoding: .utf8), "# quiet\n\nA plain view.\n")
        XCTAssertEqual(ShareDraft.Thing.mod("quiet").repoName, "coral-quiet")
        XCTAssertEqual(ShareDraft.Thing.mod("coral-quiet").repoName, "coral-quiet")
        XCTAssertEqual(ShareDraft.Thing.mod("quiet").topic, "coral-mod")
    }

    func testThePrivateCopyIsCoralsAndTheConfigFolderIsLeftAsItWas() throws {
        try mod("quiet")
        let before = try listing(folder.url)
        let draft = try prepare(.mod("quiet"))
        XCTAssertEqual(try listing(folder.url), before)
        XCTAssertFalse(draft.url.path.hasPrefix(folder.url.path))
        let mode = try FileManager.default.attributesOfItem(atPath: draft.url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o700)
        draft.staged.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: draft.url.deletingLastPathComponent().path))
    }

    func testAMissingRecipeIsSaidWhereTheAgentWritesIt() throws {
        try mod("quiet", recipe: false)
        let draft = try prepare(.mod("quiet"))
        XCTAssertEqual(draft.findings.map(\.line), [
            "mods/quiet/RECIPE.md: error: is missing: ask your agent to write it, the brief another agent could build this from with an empty folder",
        ])
        XCTAssertEqual(try prepare(.layout("quiet")).findings.map(\.path).first, "layouts/quiet.json")
        XCTAssertEqual(ShareDraft.Thing.layout("quiet").recipePath, "layouts/quiet.RECIPE.md")
        XCTAssertEqual(ShareDraft.Thing.theme("dusk").recipePath, "themes/dusk.RECIPE.md")
    }

    func testALayoutBringsTheModsAndThemesItNamesButNotCoralsOwn() throws {
        try mod("quiet")
        try write("layouts/quiet.json", try ShareRepoTests.layout())
        try write("themes/dusk.json", ShareRepoTests.theme)
        try write("themes/unused.json", ShareRepoTests.theme)
        try write("layouts/quiet.RECIPE.md", "# Quiet\n")
        let draft = try prepare(.layout("quiet"))
        XCTAssertEqual(draft.findings, [])
        XCTAssertEqual(draft.files, ["RECIPE.md", "layouts/quiet.json", "mods/quiet/mod.json", "mods/quiet/view.js", "themes/dusk.json"])
        // What it brings is the gallery's whole repo: with Coral's picture, the same check passes it.
        try picture(at: "drawn.png")
        XCTAssertTrue(ShareDraft.setPreview(try Data(contentsOf: folder.url.appendingPathComponent("drawn.png")), in: draft))
        XCTAssertEqual(ShareRepo.read(draft.url).findings, [])

        try write("layouts/loud.json", try ShareRepoTests.layout(mod: "loud", theme: nil))
        try write("layouts/loud.RECIPE.md", "# Loud\n")
        XCTAssertEqual(try prepare(.layout("loud")).findings.map(\.line), ["mods/loud: error: is missing"])
    }

    /// Someone else's layout is refused from the copy itself, whatever a menu saw when it was opened, and Coral's own
    /// theme names are never a share (P8.2, security review 2026-11-20).
    func testSomeoneElsesLayoutAndCoralsOwnThemesAreNeverShared() throws {
        var theirs = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try ShareRepoTests.layout(theme: nil).utf8)) as? [String: Any])
        theirs["author"] = "mira"
        try write("layouts/theirs.json", String(decoding: try JSONSerialization.data(withJSONObject: theirs), as: UTF8.self))
        try write("layouts/theirs.RECIPE.md", "# Theirs\n")
        let lines = try prepare(.layout("theirs")).findings.map(\.line)
        XCTAssertEqual(lines, ["layouts/theirs.json: error: is @mira's layout: sharing someone else's comes with Remix"])
        XCTAssertNil(ShareDraft.Thing("themes/black"))
        XCTAssertNil(ShareDraft.Thing("themes/coral"))
        XCTAssertEqual(ShareDraft.Thing("themes/dusk"), .theme("dusk"))
    }

    /// The picture is Coral's to draw (`PartsTool.prepareShare`): one the person put beside a layout or a theme is
    /// never shared, and none there is nothing to fix.
    func testAPictureBesideALayoutOrAThemeIsNeverShared() throws {
        try write("themes/dusk.json", ShareRepoTests.theme)
        try write("themes/dusk.RECIPE.md", "# Dusk\n")
        try picture(at: "themes/dusk.preview.png")
        let draft = try prepare(.theme("dusk"))
        XCTAssertEqual(draft.findings, [])
        XCTAssertEqual(draft.files, ["RECIPE.md", "themes/dusk.json"])

        try write("layouts/calm.json", try ShareRepoTests.layout(mod: "quiet", theme: nil))
        try write("layouts/calm.RECIPE.md", "# Calm\n")
        try mod("quiet")
        try picture(at: "layouts/calm.preview.png")
        XCTAssertFalse(try prepare(.layout("calm")).files.contains(ShareRepo.preview))
    }

    func testATokenInAnyFileIsFoundWithItsLineAndNeverShownWhole() throws {
        try mod("quiet", view: "const a = 1;\nconst b = 2;\nconst key = \"\(Self.token)\";\n")
        try write("mods/quiet/sample/data.json", #"{ "aws": "AKIA\#("IOSFODNN7EXAMPLQ")" }"#)
        let draft = try prepare(.mod("quiet"))
        XCTAssertEqual(draft.secrets.map(\.text), [
            "mods/quiet/sample/data.json:1: AWS access key AKIA•••MPLQ",
            "mods/quiet/view.js:3: GitHub token ghp_•••3f9a",
        ])
        for secret in draft.secrets { XCTAssertFalse(secret.text.contains(Self.token)) }
    }

    func testAKeyInARecipeOrAPictureIsFoundToo() throws {
        try mod("quiet", recipe: false)
        try write("mods/quiet/RECIPE.md", "# Quiet\n\nUse sk_live_\("4eC39HqLyjWDarjtT1zdp7dc") to try it.\n")
        // Text can ride in a picture's bytes (a JPEG's comment).
        var jpeg = Data([0xFF, 0xD8, 0xFF, 0xFE, 0x00, 0x30])
        jpeg.append(Data(Self.token.utf8))
        try FileManager.default.createDirectory(at: folder.url.appendingPathComponent("mods/quiet/assets"), withIntermediateDirectories: true)
        try jpeg.write(to: folder.url.appendingPathComponent("mods/quiet/assets/icon.jpg"))
        let draft = try prepare(.mod("quiet"))
        XCTAssertEqual(draft.secrets.map(\.path), ["RECIPE.md", "mods/quiet/assets/icon.jpg"])
        XCTAssertEqual(draft.secrets.first?.kind, "Stripe live key")
    }

    func testAPicturesBytesInADataURLAreNoKey() throws {
        let bytes = Data((0..<600).map { UInt8(($0 * 37 + 11) % 256) }).base64EncodedString()
        try mod("quiet")
        try write("mods/quiet/assets/icon.svg", #"<svg xmlns="http://www.w3.org/2000/svg"><image href="data:image/png;base64,\#(bytes)"/></svg>"#)
        XCTAssertEqual(try prepare(.mod("quiet")).secrets, [])
        // A named key is a key wherever it is.
        try write("mods/quiet/assets/icon.svg", #"<svg><image href="data:image/png;base64,\#(Self.token)"/></svg>"#)
        XCTAssertEqual(try prepare(.mod("quiet")).secrets.map(\.kind), ["GitHub token"])
        // Only a data URL's own base64, on one line: a bare "base64," hides nothing.
        let random = "Zx81Qm4vT7cR2pLk9WnB5yHs3dFj6Ag0Xy"
        try write("mods/quiet/view.js", "const k = \"base64,\(random)\";\n")
        try write("mods/quiet/assets/icon.svg", "<svg/>")
        XCTAssertEqual(try prepare(.mod("quiet")).secrets.map(\.text), ["mods/quiet/view.js:1: key or token •••g0Xy"])
    }

    func testALinesNumberCountsWindowsLineEndingsAndAnIDIsNoKey() throws {
        try mod("quiet", view: "const a = 1;\r\nconst b = 2;\r\nconst key = \"\(Self.token)\";\r\n")
        // Sample records keyed by UUIDs: hex and dashes, about a quarter of which read as random.
        let ids = (0..<40).map { _ in "\"\(UUID().uuidString.lowercased())\"" }.joined(separator: ", ")
        try write("mods/quiet/sample/data.json", "[\(ids)]")
        XCTAssertEqual(try prepare(.mod("quiet")).secrets.map(\.text), ["mods/quiet/view.js:3: GitHub token ghp_•••3f9a"])
    }

    func testANameGoesPublicSoItIsReadForKeysToo() throws {
        try mod("quiet")
        try write("mods/quiet/sample/\(Self.token).json", "{}")
        XCTAssertEqual(try prepare(.mod("quiet")).secrets.map(\.kind), ["GitHub token"])
    }

    func testWhatTheScanCantReadAsTextIsRefusedAndAPNGKeepsNoText() throws {
        try mod("quiet")
        // UTF-16 hides a key from a UTF-8 read: such a file isn't shared.
        try FileManager.default.createDirectory(at: folder.url.appendingPathComponent("mods/quiet/sample"), withIntermediateDirectories: true)
        try XCTUnwrap(Self.token.data(using: .utf16)).write(to: folder.url.appendingPathComponent("mods/quiet/sample/notes.txt"))
        var draft = try prepare(.mod("quiet"))
        XCTAssertEqual(draft.findings.map(\.path), ["mods/quiet/sample/notes.txt"])
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("mods/quiet/sample/notes.txt"))

        // A compressed text chunk is left out of the copy; what draws the picture stays.
        try picture(at: "mods/quiet/assets/icon.png")
        let url = folder.url.appendingPathComponent("mods/quiet/assets/icon.png")
        var png = try Data(contentsOf: url)
        let iend = png.count - 12
        png.insert(contentsOf: Data([0, 0, 0, 4]) + Data("zTXt".utf8) + Data([1, 2, 3, 4]) + Data([0, 0, 0, 0]), at: iend)
        try png.write(to: url)
        draft = try prepare(.mod("quiet"))
        XCTAssertEqual(draft.findings, [])
        let copied = try Data(contentsOf: draft.url.appendingPathComponent("mods/quiet/assets/icon.png"))
        XCTAssertNil(copied.range(of: Data("zTXt".utf8)))
        XCTAssertNotNil(copied.range(of: Data("IDAT".utf8)))
        XCTAssertNotNil(NSImage(data: copied))
        XCTAssertNil(ShareDraft.pngWithoutText(png.prefix(40)))
    }

    func testALinkIsRefusedAndNothingItPointsAtIsCopied() throws {
        try mod("quiet")
        let outside = root.appendingPathComponent("secret.txt")
        try "private".write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: folder.url.appendingPathComponent("mods/quiet/notes.txt"), withDestinationURL: outside)
        let draft = try prepare(.mod("quiet"))
        XCTAssertEqual(draft.findings.map(\.line), ["mods/quiet/notes.txt: error: is a link: share the file itself"])
        XCTAssertFalse(draft.files.contains("mods/quiet/notes.txt"))
    }

    func testWhatShareTakesIsAModALayoutOrATheme() {
        XCTAssertEqual(ShareDraft.Thing("pr-board"), .mod("pr-board"))
        XCTAssertEqual(ShareDraft.Thing("layouts/quiet"), .layout("quiet"))
        XCTAssertEqual(ShareDraft.Thing("themes/Dusk_2"), .theme("Dusk_2"))
        XCTAssertNil(ShareDraft.Thing("../etc"))
        XCTAssertNil(ShareDraft.Thing("layouts/../x"))
        XCTAssertNil(ShareDraft.Thing("themes/a/b"))
    }

    func testAKeyIsShownByItsPrefixAndLastFourOnly() {
        XCTAssertEqual(ShareDraft.shown(Self.token, kind: "GitHub token"), "ghp_•••3f9a")
        XCTAssertEqual(ShareDraft.shown("sk-ant-api03-abcdefghijklmnopqrstuvwxyz", kind: "Anthropic key"), "sk-ant-•••wxyz")
        XCTAssertEqual(ShareDraft.shown("Zx81Qm4vT7cR2pLk9WnB5yHs3dFj6Ag0", kind: SecretScan.genericKind), "•••6Ag0")
        XCTAssertEqual(ShareDraft.shown("-----BEGIN RSA PRIVATE KEY-----", kind: "private key"), "-----BEGIN…")
        // Only a kind's fixed start, never a cut inside the random part.
        XCTAssertEqual(ShareDraft.shown("sk-AbCdEfGh_ijklmnopqrstuvwxyz0123", kind: "OpenAI key"), "sk-•••0123")
        // Too short for its last four to say little: none of it.
        XCTAssertEqual(ShareDraft.shown("sbp_efgh1234", kind: "Supabase key"), "sbp_•••")
    }
}
