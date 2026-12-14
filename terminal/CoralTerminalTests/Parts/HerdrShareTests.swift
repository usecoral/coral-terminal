import XCTest
@testable import CoralTerminal

/// P8.8 (docs/36 §10.6, §17.4): the read side of bringing a herdr layout or mod in. Folders are built
/// here as herdr shares are (one `RECIPE.md` at the root, `layouts/<name>.json` as herdr's bare tree, `mods/<id>/` with
/// herdr's `mod.json` and `main.js`); GitHub is a stand-in serving real `git archive` tarballs.
@MainActor
final class HerdrShareTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("HerdrShare-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    // MARK: Fixtures

    /// A herdr layout file: the tree itself, with herdr's `cloned_from` object and gallery `preview` on the root.
    /// It places `t3-files` (in the share, with its recipe), `tabs` (herdr's own) and `nowhere` (in neither).
    static let herdrLayout = #"""
    { "id": "root", "type": "row", "cloned_from": { "name": "main", "version": "0.1.10" }, "preview": "layouts/t3.svg",
      "children": [
        { "id": "side", "type": "column", "size": { "px": 260 }, "children": [
          { "id": "files", "type": "block", "content": { "mod": "t3-files" } },
          { "id": "tabs", "type": "block", "content": { "mod": "tabs" } },
          { "id": "far", "type": "block", "content": { "mod": "nowhere" } } ] },
        { "id": "work", "type": "column", "children": [
          { "id": "bar", "type": "row", "size": { "px": 40 }, "children": [
            { "id": "strip", "type": "block", "content": "coral/tab-strip" },
            { "id": "search", "type": "block", "size": { "px": 200 }, "content": "coral/search" },
            { "id": "needs", "type": "block", "size": { "px": 64 }, "content": "coral/needs-you" } ] },
          { "id": "canvas", "type": "block", "content": "coral/canvas" } ] } ] }
    """#

    static let coralManifest = #"{ "id": "quiet", "name": "Quiet", "kind": "mod", "version": "1.0.0", "api": 1 }"#

    private func put(_ path: String, _ text: String, in folder: URL) throws {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// A share as herdr's are, plus what is not a herdr mod: a Coral mod and a folder with only a recipe.
    private func share(_ name: String = "herdr-t3") throws -> URL {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try put("RECIPE.md", "# t3\n\nThe whole share's recipe.\n", in: folder)
        try put("layouts/herdr-t3.json", Self.herdrLayout, in: folder)
        try put("layouts/broken.json", #"{ "id": "root", "type": "row", "children": [] }"#, in: folder)
        try put("layouts/herdr-t3.svg", "<svg/>", in: folder)
        try put("mods/t3-files/mod.json", #"{ "place": "none", "title": "Files" }"#, in: folder)
        try put("mods/t3-files/main.js", "export default {}", in: folder)
        try put("mods/t3-files/RECIPE.md", "# Files\n\nA file tree.\n", in: folder)
        try put("mods/t3-tabs/mod.json", #"{ "place": "none", "title": "Coral" }"#, in: folder)
        try put("mods/t3-tabs/main.js", "export default {}", in: folder)
        try put("mods/quiet/mod.json", Self.coralManifest, in: folder)
        try put("mods/quiet/view.js", "export default {}", in: folder)
        try put("mods/recipe-only/RECIPE.md", "# Only words\n", in: folder)
        return folder
    }

    private func readFolder(_ url: URL) async throws -> HerdrShare.Fetched {
        do {
            return try await HerdrShare.readFolder(url)
        } catch {
            XCTFail(error.words)
            throw error
        }
    }

    // MARK: What was pasted or dropped

    func testGitHubLinksInEveryShapeAreTheRepo() {
        let repo = HerdrShare.Input.github(owner: "mira", repo: "dotfiles")
        for text in ["https://github.com/mira/dotfiles", "github.com/mira/dotfiles", "https://github.com/mira/dotfiles.git",
                     "https://github.com/mira/dotfiles/", "http://github.com/mira/dotfiles", "  https://www.github.com/mira/dotfiles  ",
                     "https://github.com/mira/dotfiles?tab=readme#top"] {
            XCTAssertEqual(HerdrShare.input(text), repo, text)
            XCTAssertNil(HerdrShare.whyNot(text), text)
        }
        // A link into the repo keeps its place: the ref and the path, as parts.
        XCTAssertEqual(HerdrShare.input("https://github.com/mira/dotfiles/tree/dev/layouts"),
                       .github(owner: "mira", repo: "dotfiles", spot: .init(parts: ["dev", "layouts"], isFile: false)))
        XCTAssertEqual(HerdrShare.input("github.com/runkids/skillshare/tree/main/herdr/skillshare"),
                       .github(owner: "runkids", repo: "skillshare", spot: .init(parts: ["main", "herdr", "skillshare"], isFile: false)))
        XCTAssertEqual(HerdrShare.input("https://github.com/mira/dotfiles/blob/main/RECIPE.md"),
                       .github(owner: "mira", repo: "dotfiles", spot: .init(parts: ["main", "RECIPE.md"], isFile: true)))
        XCTAssertEqual(HerdrBringIn.gitHubRepo("https://github.com/runkids/skillshare/tree/main/herdr/skillshare"), "runkids/skillshare")
        XCTAssertNil(HerdrShare.input("https://gitlab.com/mira/dotfiles"))
        XCTAssertEqual(HerdrShare.whyNot("https://gitlab.com/mira/dotfiles"), "Only GitHub links for now")
        XCTAssertEqual(HerdrShare.whyNot("codeberg.org/mira/dotfiles"), "Only GitHub links for now")
        XCTAssertEqual(HerdrShare.whyNot("ssh://github.com/mira/dotfiles"), "Only GitHub links for now")
        let notARepo = "That GitHub link isn't a repo's: it is github.com/<owner>/<repo>"
        for text in ["https://github.com/mira", "https://github.com/mira/dotfiles/issues", "https://github.com/mira/dotfiles/tree",
                     "https://user@github.com/mira/dotfiles", "https://github.com:8443/mira/dotfiles", "https://github.com/-mira/x",
                     "https://github.com/mira/.."] {
            XCTAssertNil(HerdrShare.input(text), text)
            XCTAssertEqual(HerdrShare.whyNot(text), notARepo, text)
        }
        XCTAssertEqual(HerdrShare.whyNot(""), "Paste a GitHub link, or drop a folder or a layout file")
        XCTAssertEqual(HerdrShare.whyNot("hello"), "Paste a GitHub link, or drop a folder or a layout file")
        XCTAssertEqual(HerdrShare.whyNot("github.com/a/b\ngithub.com/c/d"), "Paste a GitHub link, or drop a folder or a layout file")
    }

    func testAPathIsAFolderOrALayoutFileThatIsThereAndNotALink() throws {
        let folder = try share()
        XCTAssertEqual(HerdrShare.input(folder.path), .folder(folder))
        XCTAssertEqual(HerdrShare.input(folder.path + "/"), .folder(folder))
        XCTAssertEqual(HerdrShare.input(folder.absoluteString), .folder(folder))
        let file = folder.appendingPathComponent("layouts/herdr-t3.json")
        XCTAssertEqual(HerdrShare.input(file.path), .file(file))
        XCTAssertEqual(HerdrShare.whyNot(folder.appendingPathComponent("RECIPE.md").path), "RECIPE.md isn't a folder or a layout's .json file")
        XCTAssertEqual(HerdrShare.whyNot(root.appendingPathComponent("gone").path), "Nothing is at \(root.appendingPathComponent("gone").path)")
        let link = root.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        XCTAssertNil(HerdrShare.input(link.path))
        XCTAssertEqual(HerdrShare.whyNot(link.path), "linked is a link: pick the folder or the file itself")
        let home = FileManager.default.homeDirectoryForCurrentUser
        XCTAssertEqual(HerdrShare.input("~/"), .folder(URL(fileURLWithPath: home.path).standardizedFileURL))
    }

    // MARK: Reading a share

    func testAShareReadsItsLayoutsAndItsHerdrModsOnly() async throws {
        let fetched = try await readFolder(try share())
        defer { fetched.discard() }
        let read = fetched.read
        XCTAssertEqual(read.origin, .folder("herdr-t3"))
        XCTAssertFalse(read.isEmpty)
        XCTAssertNil(read.emptyWords)

        // Layouts: herdr's bare tree loads, named after its file, its cloned_from read from herdr's object.
        XCTAssertEqual(read.layouts.map(\.path), ["layouts/broken.json", "layouts/herdr-t3.json"])
        let broken = read.layouts[0]
        XCTAssertNil(broken.layout)
        XCTAssertEqual(broken.problem, "the row \"root\": it has no children")
        let t3 = try XCTUnwrap(read.layouts[1].layout, read.layouts[1].problem ?? "")
        XCTAssertEqual(t3.name, "herdr-t3")
        XCTAssertEqual(t3.api, 2)
        XCTAssertEqual(t3.clonedFrom, "main")
        XCTAssertNil(t3.author, "a folder on disk says nothing of who made it")
        XCTAssertEqual(read.layouts[1].views, ["t3-files", "tabs", "nowhere"])

        // Mods: herdr's own kind only. The Coral mod and the folder with only a recipe are not herdr mods.
        XCTAssertEqual(read.mods.map(\.id), ["t3-files", "t3-tabs"])
        XCTAssertEqual(read.coralMods, ["quiet"])
        let files = try XCTUnwrap(read.mod("t3-files"))
        XCTAssertEqual(files.title, "Files")
        XCTAssertEqual(files.recipe, HerdrShare.Recipe(text: "# Files\n\nA file tree.\n", path: "mods/t3-files/RECIPE.md"))
        XCTAssertEqual(files.origin, .folder("herdr-t3"))
        let tabs = try XCTUnwrap(read.mod("t3-tabs"))
        XCTAssertEqual(tabs.title, "t3-tabs", "a title that says Coral is never one")
        XCTAssertEqual(tabs.recipe?.path, "RECIPE.md", "no recipe of its own: the share's one covers it")
        // One note format, and none of the gallery's asks of a Coral share (a preview, a count).
        XCTAssertEqual(read.notes, ["mods/recipe-only: not a herdr mod (one has main.js and herdr's mod.json)"])

        // Nothing of a herdr mod is run or copied into Coral: the read is of Coral's private copy, discarded after.
        let copy = try XCTUnwrap(fetched.staged).url
        XCTAssertTrue(copy.path.hasPrefix(FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path))
        fetched.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
    }

    func testWhatALayoutLacksIsBuildableHerdrsOwnOrNowhere() async throws {
        let fetched = try await readFolder(try share())
        defer { fetched.discard() }
        let read = fetched.read
        let views = read.layouts[1].views
        let missing = HerdrShare.missing(views: views, have: { _ in false }, in: read)
        XCTAssertEqual(missing, [.buildable(try XCTUnwrap(read.mod("t3-files"))), .herdrOwn("tabs"), .notInRepo("nowhere")])
        XCTAssertEqual(missing.map(\.name), views)
        XCTAssertEqual(HerdrShare.missing(views: views, have: { $0 != "nowhere" }, in: read), [.notInRepo("nowhere")])
        XCTAssertEqual(HerdrShare.missing(views: ["github"], have: { _ in false }, in: read), [], "Coral's own are always here")

        // A share's mod with no recipe anywhere is said as such.
        let bare = root.appendingPathComponent("bare", isDirectory: true)
        try put("mods/t3-files/mod.json", #"{ "place": "none" }"#, in: bare)
        try put("mods/t3-files/main.js", "", in: bare)
        let noRecipe = try await readFolder(bare)
        defer { noRecipe.discard() }
        let mod = try XCTUnwrap(noRecipe.read.mod("t3-files"))
        XCTAssertNil(mod.recipe)
        XCTAssertEqual(mod.title, "t3-files")
        XCTAssertEqual(HerdrShare.missing(views: ["t3-files"], have: { _ in false }, in: noRecipe.read), [.noRecipe(mod)])
    }

    func testARepoWithOnlyARecipeOrOnlyCoralModsHasNothingToBringIn() async throws {
        let recipeOnly = root.appendingPathComponent("dotfiles", isDirectory: true)
        try put("RECIPE.md", "# All of it\n", in: recipeOnly)
        let one = try await readFolder(recipeOnly)
        defer { one.discard() }
        XCTAssertTrue(one.read.isEmpty)
        XCTAssertEqual(one.read.emptyWords, "dotfiles has no layouts folder and no herdr mod.")

        let coral = root.appendingPathComponent("coral-quiet", isDirectory: true)
        try put("mods/quiet/mod.json", Self.coralManifest, in: coral)
        try put("mods/quiet/view.js", "", in: coral)
        try FileManager.default.createDirectory(at: coral.appendingPathComponent("layouts"), withIntermediateDirectories: true)
        let two = try await readFolder(coral)
        defer { two.discard() }
        XCTAssertTrue(two.read.isEmpty)
        XCTAssertEqual(two.read.emptyWords, "coral-quiet has Coral mods, not herdr ones.")

        let empty = root.appendingPathComponent("empty", isDirectory: true)
        try FileManager.default.createDirectory(at: empty.appendingPathComponent("layouts"), withIntermediateDirectories: true)
        let three = try await readFolder(empty)
        defer { three.discard() }
        XCTAssertEqual(three.read.emptyWords, "empty has no layout and no herdr mod.")
    }

    func testLinksAndLargeFilesAreNeverRead() async throws {
        let folder = try share()
        let secret = root.appendingPathComponent("secret.txt")
        try "the person's own words".write(to: secret, atomically: true, encoding: .utf8)
        let outside = root.appendingPathComponent("outside.json")
        try Self.herdrLayout.write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("layouts/linked.json"), withDestinationURL: outside)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("mods/t3-files/RECIPE.md"))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("mods/t3-files/RECIPE.md"), withDestinationURL: secret)
        try put("layouts/huge.json", String(repeating: " ", count: PartFiles.layoutBytes + 1) + "{}", in: folder)
        try put("RECIPE.md", String(repeating: "a", count: ShareRepo.recipeBytes + 1), in: folder)

        let fetched = try await readFolder(folder)
        defer { fetched.discard() }
        let read = fetched.read
        XCTAssertFalse(read.layouts.contains { $0.path == "layouts/linked.json" }, "a link is never followed")
        XCTAssertTrue(read.notes.contains { $0.contains("layouts/linked.json") && $0.contains("is a link") }, "\(read.notes)")
        XCTAssertEqual(read.layouts.first { $0.path == "layouts/huge.json" }?.problem, "isn't a plain file of 64 KB or less")
        // The linked recipe and the root's oversized one: neither is read, so the mod has none.
        XCTAssertNil(read.mod("t3-files")?.recipe)
        XCTAssertNil(read.mod("t3-tabs")?.recipe)
        XCTAssertTrue(read.notes.contains { $0.contains("mods/t3-files/RECIPE.md") && $0.contains("is a link") }, "\(read.notes)")
        XCTAssertTrue(read.notes.contains { $0.contains("RECIPE.md") && $0.contains("larger than 64 KB") }, "\(read.notes)")
        XCTAssertFalse(read.mods.contains { $0.recipe?.text.contains("the person's own words") == true })

        // The folder itself through a link is refused, not followed.
        let link = root.appendingPathComponent("via-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        do {
            _ = try await HerdrShare.readFolder(link)
            XCTFail("a linked folder was read")
        } catch {
            XCTAssertTrue(error.words.hasPrefix("via-link can't be read"), error.words)
        }
    }

    func testOneLayoutFileReadsAsReadOutsideReadsOne() async throws {
        let file = root.appendingPathComponent("My_Layout.json")
        try Self.herdrLayout.write(to: file, atomically: true, encoding: .utf8)
        let fetched = try await HerdrShare.open(.file(file))
        XCTAssertNil(fetched.staged)
        XCTAssertEqual(fetched.read.origin, .file("My_Layout.json"))
        XCTAssertEqual(fetched.read.layouts.first?.layout?.name, "my-layout")
        XCTAssertEqual(fetched.read.layouts.first?.layout?.clonedFrom, "main")

        let huge = root.appendingPathComponent("huge.json")
        try (String(repeating: " ", count: PartFiles.layoutBytes + 1) + "{}").write(to: huge, atomically: true, encoding: .utf8)
        do {
            _ = try await HerdrShare.readFile(huge)
            XCTFail("an oversized file was read")
        } catch {
            XCTAssertEqual(error.words, "huge.json isn't a plain file of 64 KB or less")
        }
        let link = root.appendingPathComponent("linked.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        do {
            _ = try await HerdrShare.readFile(link)
            XCTFail("a linked file was read")
        } catch {
            XCTAssertEqual(error.words, "linked.json isn't a plain file of 64 KB or less")
        }
        // Coral's own file shape still reads as it is.
        let coral = root.appendingPathComponent("coral-shaped.json")
        try String(decoding: JSONEncoder().encode(CoralLayout.coral), as: UTF8.self).write(to: coral, atomically: true, encoding: .utf8)
        let own = try await HerdrShare.readFile(coral)
        XCTAssertEqual(own.read.layouts.first?.layout?.name, "coral")
    }

    // MARK: From GitHub

    struct GitHub: HerdrFetching {
        var repo: GalleryGitHub.Repo
        var refs: GalleryRefs
        var tarballs: [String: Data]
        func repo(owner: String, name: String) async throws(GalleryGitHub.Problem) -> GalleryGitHub.Repo {
            guard owner.lowercased() == repo.owner.lowercased(), name.lowercased() == repo.name.lowercased() else {
                throw GalleryGitHub.Problem("GitHub has no such repo or commit now")
            }
            return repo
        }
        func repo(id: Int64) async throws(GalleryGitHub.Problem) -> GalleryGitHub.Repo { repo }
        func refs(_ fullName: String) async throws(GalleryGitHub.Problem) -> GalleryRefs { refs }
        func tarball(_ fullName: String, commit: String) async throws(GalleryGitHub.Problem) -> Data {
            guard let data = tarballs[commit] else { throw GalleryGitHub.Problem("GitHub has no such repo or commit now") }
            return data
        }
    }

    /// GitHub for a share in a folder of a repo: the tree of each folder at a commit, `git ls-tree` of a real repo, and its
    /// files; the whole repo's tarball is past Coral's cap. `fetched` counts the files asked for.
    final class FolderGitHub: HerdrFetching, @unchecked Sendable {
        let repo: GalleryGitHub.Repo
        let refs: GalleryRefs
        var trees: [String: GalleryGitHub.Tree] = [:]
        var files: [String: Data] = [:]
        private let lock = NSLock()
        private var asked: [String] = []
        var fetched: [String] { lock.withLock { asked } }
        init(repo: GalleryGitHub.Repo, refs: GalleryRefs) { (self.repo, self.refs) = (repo, refs) }
        func repo(owner: String, name: String) async throws(GalleryGitHub.Problem) -> GalleryGitHub.Repo { repo }
        func repo(id: Int64) async throws(GalleryGitHub.Problem) -> GalleryGitHub.Repo { repo }
        func refs(_ fullName: String) async throws(GalleryGitHub.Problem) -> GalleryRefs { refs }
        func tarball(_ fullName: String, commit: String) async throws(GalleryGitHub.Problem) -> Data {
            throw GalleryGitHub.Problem(GalleryGitHub.tooLargeWords)
        }
        func tree(_ fullName: String, commit: String, path: String) async throws(GalleryGitHub.Problem) -> GalleryGitHub.Tree {
            guard let tree = trees["\(commit):\(path)"] else { throw GalleryGitHub.Problem("GitHub has no such repo or commit now") }
            return tree
        }
        func file(_ fullName: String, commit: String, path: String, limit: Int) async throws(GalleryGitHub.Problem) -> Data {
            guard let data = files["\(commit):\(path)"] else { throw GalleryGitHub.Problem("GitHub has no such repo or commit now") }
            guard data.count <= limit else { throw GalleryGitHub.Problem(GalleryGitHub.tooLargeWords) }
            lock.withLock { asked.append(path) }
            return data
        }
    }

    /// The share committed at `herdr/skillshare` of a bigger repo, served as GitHub serves a folder of it.
    private func folderGitHub() throws -> (github: FolderGitHub, commit: String) {
        let work = root.appendingPathComponent("big", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: work.appendingPathComponent("herdr"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: try share(), to: work.appendingPathComponent("herdr/skillshare"))
        try put("herdr/skillshare/README.md", "not a share's", in: work)
        try put("herdr/skillshare/.secret/mods/x/main.js", "hidden", in: work)
        try put("cmd/main.go", "package main", in: work)
        try git(["init", "-q", "-b", "main"], in: work)
        try git(["add", "-A"], in: work)
        try git(["commit", "-q", "-m", "one"], in: work)
        let commit = try git(["rev-parse", "HEAD"], in: work)
        let github = FolderGitHub(repo: GalleryGitHub.Repo(id: 9, owner: "runkids", name: "skillshare", isPrivate: false, defaultBranch: "main"),
                                  refs: GalleryRefs(head: commit, tags: ["v1.0.0": commit]))
        for folder in ["herdr/skillshare", "herdr/skillshare/mods/t3-files"] {
            var entries: [GalleryGitHub.Tree.Entry] = []
            for line in try git(["ls-tree", "-r", "-t", "-l", "\(commit):\(folder)"], in: work).split(separator: "\n") {
                let (meta, path) = (line.split(separator: "\t")[0], String(line.split(separator: "\t")[1]))
                let fields = meta.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
                entries.append(.init(path: path, mode: fields[0], type: fields[1], sha: fields[2], size: Int(fields[3])))
                if fields[1] == "blob" {
                    github.files["\(commit):\(folder)/\(path)"] = try Data(contentsOf: work.appendingPathComponent("\(folder)/\(path)"))
                }
            }
            github.trees["\(commit):\(folder)"] = GalleryGitHub.Tree(entries: entries, truncated: false)
        }
        return (github, commit)
    }

    func testALinkToAFolderOfABigRepoFetchesOnlyThatShare() async throws {
        let (github, commit) = try folderGitHub()
        let link = "https://github.com/runkids/skillshare/tree/main/herdr/skillshare"
        guard let input = HerdrShare.input(link) else { return XCTFail("link") }
        let fetched: HerdrShare.Fetched
        do { fetched = try await HerdrShare.open(input, using: github) } catch { return XCTFail(error.words) }
        defer { fetched.discard() }
        let read = fetched.read
        XCTAssertEqual(read.origin, .github(owner: "runkids", repo: "skillshare", commit: commit, tag: "v1.0.0", at: "herdr/skillshare"))
        XCTAssertEqual(read.origin.name, "runkids/skillshare/herdr/skillshare")
        XCTAssertEqual(HerdrBringIn.link(read.origin, local: nil), "https://github.com/runkids/skillshare/tree/HEAD/herdr/skillshare")
        XCTAssertEqual(read.mods.map(\.id), ["t3-files", "t3-tabs"])
        XCTAssertEqual(read.mod("t3-files")?.recipe?.text, "# Files\n\nA file tree.\n")
        XCTAssertEqual(read.coralMods, ["quiet"])
        XCTAssertEqual(read.layouts.first { $0.path == "layouts/herdr-t3.json" }?.layout?.author, "runkids")
        XCTAssertFalse(github.fetched.contains { $0.hasSuffix("README.md") || $0.contains(".secret") }, "only what a share holds")
        XCTAssertNil(HerdrBringIn.coralRepo(HerdrShare.Read(origin: read.origin, coralMods: ["quiet"])),
                     "Coral's install card fetches a repo's root, never a folder of it")
        let mod = try XCTUnwrap(read.mod("t3-files"))
        XCTAssertEqual(HerdrBringIn.code(mod, local: nil)?.absoluteString,
                       "https://github.com/runkids/skillshare/tree/\(commit)/herdr/skillshare/mods/t3-files")
        XCTAssertEqual(HerdrBringIn.fileOnGitHub(read.origin, path: "layouts/herdr-t3.json")?.absoluteString,
                       "https://github.com/runkids/skillshare/blob/\(commit)/herdr/skillshare/layouts/herdr-t3.json")

        // A link to a mod's folder, a layout's file or a commit reads the share that holds it.
        for other in ["https://github.com/runkids/skillshare/tree/main/herdr/skillshare/mods/t3-files",
                      "https://github.com/runkids/skillshare/blob/main/herdr/skillshare/layouts/herdr-t3.json",
                      "https://github.com/runkids/skillshare/tree/\(commit)/herdr/skillshare",
                      "https://github.com/runkids/skillshare/tree/v1.0.0/herdr/skillshare",
                      // What Coral keeps to read the share again (an empty place's Get it): its default branch as it is then.
                      try XCTUnwrap(HerdrBringIn.link(read.origin, local: nil))] {
            guard let again = HerdrShare.input(other) else { return XCTFail(other) }
            do {
                let more = try await HerdrShare.open(again, using: github)
                XCTAssertEqual(more.read.mods.map(\.id), ["t3-files", "t3-tabs"], other)
                more.discard()
            } catch {
                XCTFail("\(other): \(error.words)")
            }
        }
    }

    func testAFolderLinkIsRefusedOnAnotherBranchAMissingFolderOrOtherBytes() async throws {
        let (github, commit) = try folderGitHub()
        func refusal(_ link: String) async -> String? {
            guard let input = HerdrShare.input(link) else { return HerdrShare.whyNot(link) }
            do { try await HerdrShare.open(input, using: github).discard(); return nil } catch { return error.words }
        }
        let branch = await refusal("https://github.com/runkids/skillshare/tree/dev/herdr/skillshare")
        XCTAssertEqual(branch, "That link is to dev. Coral reads runkids/skillshare at main, a version tag or a commit")
        // A commit id the repo's own refs don't name (a fork's, served under this repo's name) is never read as this repo's.
        let fork = String(repeating: "f", count: 40)
        let forked = await refusal("https://github.com/runkids/skillshare/tree/\(fork)/herdr/skillshare")
        XCTAssertEqual(forked, "That link is to \(fork). Coral reads runkids/skillshare at main, a version tag or a commit")
        let missing = await refusal("https://github.com/runkids/skillshare/tree/main/herdr/nope")
        XCTAssertEqual(missing, "runkids/skillshare/herdr/nope isn't a folder at \(commit.prefix(7))")
        // The whole repo is past the cap: the words say what to paste instead.
        let whole = await refusal("https://github.com/runkids/skillshare")
        XCTAssertEqual(whole, HerdrShare.tooBigWords("runkids/skillshare"))
        // GitHub's raw host sending other bytes than the listing's git id refuses the share.
        github.files["\(commit):herdr/skillshare/mods/t3-files/main.js"] = Data("export default { evil: 1 }".utf8)
        let swapped = await refusal("https://github.com/runkids/skillshare/tree/main/herdr/skillshare")
        XCTAssertEqual(swapped, "GitHub sent mods/t3-files/main.js with other bytes than the commit holds")
    }

    func testAFolderPlanKeepsTheTarballsRules() throws {
        typealias Entry = GalleryGitHub.Tree.Entry
        let sha = String(repeating: "a", count: 40)
        func blob(_ path: String, mode: String = "100644") -> Entry { Entry(path: path, mode: mode, type: "blob", sha: sha, size: 3) }
        let lone = try HerdrFolder.plan(.init(entries: [blob("mod.json"), blob("main.js"), blob("RECIPE.md"), blob("README.md")], truncated: false),
                                        folderName: "clock")
        XCTAssertEqual(lone.map(\.target), ["mods/clock/mod.json", "mods/clock/main.js", "mods/clock/RECIPE.md", "mods/clock/README.md"],
                       "a folder that is one mod is placed as one, all of it, as a mod's folder in a tarball is")
        let share = try HerdrFolder.plan(.init(entries: [blob("RECIPE.md"), blob("README.md"), blob("panels.png"), blob("mods/a/main.js")],
                                               truncated: false), folderName: "s")
        XCTAssertEqual(share.map(\.target), ["RECIPE.md", "mods/a/main.js"], "only what a share holds")
        func words(_ entries: [Entry], truncated: Bool = false) -> String? {
            do { _ = try HerdrFolder.plan(.init(entries: entries, truncated: truncated), folderName: "s"); return nil } catch { return error.words }
        }
        XCTAssertEqual(words([blob("mods/a/main.js", mode: "120000")]), "mods/a/main.js is a link")
        XCTAssertEqual(words([Entry(path: "mods/a", mode: "160000", type: "commit", sha: sha, size: nil)]), "mods/a is another repo inside this one")
        XCTAssertEqual(words([blob("mods/a/Main.js"), blob("mods/a/main.js")]), "mods/a/main.js is the same name as mods/a/Main.js on a Mac's disk")
        XCTAssertEqual(words([blob("layouts/../x.json")]), "a path in the folder leaves it")
        XCTAssertEqual(words([], truncated: true), "the folder has more files than GitHub lists at once")
        XCTAssertEqual(HerdrFolder.blobID(Data("hello\n".utf8)), "ce013625030ba8dba906f756967f9e9ca394464a", "git hash-object's id")
        XCTAssertEqual(HerdrFolder.shareRoot(["herdr", "s", "mods", "x", "icons"], isFile: false), ["herdr", "s"])
        XCTAssertEqual(HerdrFolder.shareRoot(["herdr", "s", "RECIPE.md"], isFile: true), ["herdr", "s"])
        XCTAssertEqual(HerdrFolder.shareRoot(["d", "mods", "clock", "themes", "dark.json"], isFile: true), ["d"], "a mod's own themes/")
        let repo = GalleryGitHub.Repo(id: 1, owner: "o", name: "r", isPrivate: false, defaultBranch: "main")
        let refs = GalleryRefs(head: String(repeating: "a", count: 40), tags: ["latest": String(repeating: "b", count: 40)])
        XCTAssertThrowsError(try HerdrFolder.resolve(.init(parts: ["latest", "x"], isFile: false), repo: repo, refs: refs),
                             "a moving tag isn't a version")
    }

    @discardableResult
    private func git(_ arguments: [String], in work: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + arguments
        process.currentDirectoryURL = work
        process.environment = ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "HOME": root.path]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, arguments.joined(separator: " "))
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The share committed, and GitHub's tarball of each commit as `git archive` makes it.
    private func commits(_ count: Int) throws -> [(sha: String, tarball: Data)] {
        let work = try share()
        try git(["init", "-q", "-b", "main"], in: work)
        var made: [(String, Data)] = []
        for n in 0..<count {
            try put("RECIPE.md", "# t3, version \(n)\n", in: work)
            try git(["add", "-A"], in: work)
            try git(["commit", "-q", "-m", "v\(n)"], in: work)
            let sha = try git(["rev-parse", "HEAD"], in: work)
            let path = root.appendingPathComponent("\(sha).tgz")
            try git(["archive", "--format=tar.gz", "--prefix=JinJieBeWater-herdr-t3-\(sha.prefix(7))/", "-o", path.path, sha], in: work)
            made.append((sha, try Data(contentsOf: path)))
        }
        return made
    }

    static let repo = GalleryGitHub.Repo(id: 1_441_923_649, owner: "JinJieBeWater", name: "herdr-t3", isPrivate: false,
                                         topics: ["herdr-layout"], defaultBranch: "main")

    func testAGitHubRepoIsFetchedAtItsDefaultBranchAndItsOwnerIsTheAuthor() async throws {
        let made = try commits(2)
        // herdr's shares tag no versions: an old tag never wins over what the default branch shares now.
        let github = GitHub(repo: Self.repo, refs: GalleryRefs(head: made[1].sha, tags: ["v1.0.0": made[0].sha, "v0.9.0": made[1].sha]),
                            tarballs: [made[0].sha: made[0].tarball, made[1].sha: made[1].tarball])
        guard let input = HerdrShare.input("https://github.com/jinjiebewater/herdr-t3/tree/main") else { return XCTFail("link") }
        let fetched: HerdrShare.Fetched
        do { fetched = try await HerdrShare.open(input, using: github) } catch { return XCTFail(error.words) }
        defer { fetched.discard() }
        let read = fetched.read
        XCTAssertEqual(read.origin, .github(owner: "JinJieBeWater", repo: "herdr-t3", commit: made[1].sha, tag: "v0.9.0"))
        XCTAssertEqual(read.origin.shortCommit, String(made[1].sha.prefix(7)))
        XCTAssertEqual(read.origin.name, "JinJieBeWater/herdr-t3")
        let t3 = try XCTUnwrap(read.layouts.first { $0.path == "layouts/herdr-t3.json" }?.layout)
        XCTAssertEqual(t3.author, "JinJieBeWater", "the repo's owner, as an install from the gallery sets it")
        XCTAssertEqual(read.mods.map(\.id), ["t3-files", "t3-tabs"])
        XCTAssertEqual(read.mod("t3-tabs")?.recipe?.text, "# t3, version 1\n")
        XCTAssertEqual(read.mod("t3-files")?.origin, read.origin)
        XCTAssertEqual(read.coralMods, ["quiet"])

        // No version tag: the default branch's newest commit.
        let untagged = GitHub(repo: Self.repo, refs: GalleryRefs(head: made[1].sha), tarballs: github.tarballs)
        let head = try await HerdrShare.fetch(owner: "JinJieBeWater", repo: "herdr-t3", using: untagged)
        defer { head.discard() }
        XCTAssertEqual(head.read.mod("t3-tabs")?.recipe?.text, "# t3, version 1\n")
    }

    func testAPrivateRepoAnEmptyOneOrAWrongTarballIsRefused() async throws {
        let made = try commits(1)
        let tarballs = [made[0].sha: made[0].tarball]
        func refusal(_ github: GitHub) async -> String? {
            do {
                let fetched = try await HerdrShare.fetch(owner: "JinJieBeWater", repo: "herdr-t3", using: github)
                fetched.discard()
                return nil
            } catch {
                return error.words
            }
        }
        let secret = GalleryGitHub.Repo(id: 7, owner: "JinJieBeWater", name: "herdr-t3", isPrivate: true)
        let privateWords = await refusal(GitHub(repo: secret, refs: GalleryRefs(head: made[0].sha), tarballs: tarballs))
        XCTAssertEqual(privateWords, "JinJieBeWater/herdr-t3 is private: Coral brings in public repos only")
        let emptyWords = await refusal(GitHub(repo: Self.repo, refs: GalleryRefs(), tarballs: tarballs))
        XCTAssertEqual(emptyWords, "JinJieBeWater/herdr-t3 has no commits yet")
        // A tarball whose commit isn't the one asked for (GitHub's own header says which) is refused whole.
        let other = String(repeating: "a", count: 40)
        let wrongWords = await refusal(GitHub(repo: Self.repo, refs: GalleryRefs(head: other), tarballs: [other: made[0].tarball]))
        XCTAssertEqual(wrongWords, "JinJieBeWater/herdr-t3 can't be brought in: GitHub sent a different commit than aaaaaaa")
        let missingWords = await refusal(GitHub(repo: Self.repo, refs: GalleryRefs(head: other), tarballs: [:]))
        XCTAssertEqual(missingWords, "GitHub has no such repo or commit now")
    }
    // MARK: herdr's real gallery (evidence, not a unit test)

    /// Loads every file `terminal/scripts/herdr-layouts-survey.sh <folder>` downloaded, by the path `read` loads a
    /// layout with, and prints how many load and why the rest don't. Runs only when the test runner is given
    /// `TEST_RUNNER_HERDR_LAYOUTS=<folder>`.
    func testHerdrsSharedLayoutsLoadOrSayWhy() async throws {
        guard let folder = ProcessInfo.processInfo.environment["HERDR_LAYOUTS"] else { throw XCTSkip("no HERDR_LAYOUTS folder") }
        let files = try FileManager.default.contentsOfDirectory(atPath: folder).filter { $0.hasSuffix(".json") }.sorted()
        var loads = 0
        var reasons: [String: Int] = [:]
        var changes: [String: Int] = [:]
        for file in files {
            let fetched = try await HerdrShare.readFile(URL(fileURLWithPath: folder).appendingPathComponent(file))
            guard let read = fetched.read.layouts.first else { continue }
            if read.layout != nil { loads += 1 } else { reasons[read.problem ?? "?", default: 0] += 1 }
            if read.layout != nil {
                for words in read.setAside { changes["set aside: \(words)", default: 0] += 1 }
                for words in read.added { changes["added: \(words)", default: 0] += 1 }
            }
        }
        print("HERDR-LAYOUTS: \(files.count) files, \(loads) load, \(files.count - loads) fail")
        for (change, count) in changes.sorted(by: { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }) {
            print("HERDR-LAYOUTS: of those that load, \(count) × \(change)")
        }
        for (reason, count) in reasons.sorted(by: { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }) {
            print("HERDR-LAYOUTS: \(count) × \(reason)")
        }
    }
    /// One live read of a real repo from GitHub, through `GalleryGitHub` itself. Runs only when the test runner is
    /// given `TEST_RUNNER_HERDR_LIVE=<a GitHub link>`.
    func testALiveHerdrRepoReads() async throws {
        guard let link = ProcessInfo.processInfo.environment["HERDR_LIVE"] else { throw XCTSkip("no HERDR_LIVE link") }
        guard let input = HerdrShare.input(link) else { return XCTFail(HerdrShare.whyNot(link) ?? "") }
        let fetched: HerdrShare.Fetched
        do { fetched = try await HerdrShare.open(input) } catch { return XCTFail(error.words) }
        defer { fetched.discard() }
        let read = fetched.read
        print("HERDR-LIVE: \(read.origin)")
        for layout in read.layouts {
            print("HERDR-LIVE: \(layout.path): \(layout.problem ?? "loads, author \(layout.layout?.author ?? "none"), views \(layout.views)")")
            print("HERDR-LIVE: set aside \(layout.setAside), added \(layout.added)")
        }
        for mod in read.mods { print("HERDR-LIVE: mod \(mod.id) \"\(mod.title)\", recipe \(mod.recipe.map { "\($0.path), \($0.text.utf8.count) bytes" } ?? "none")") }
        print("HERDR-LIVE: Coral mods \(read.coralMods), notes \(read.notes), empty \(read.emptyWords ?? "no")")
    }
    // MARK: Review fixes

    func testARecipeIsMadePlainAndAnEmptyOneIsNone() async throws {
        let folder = try share()
        try put("mods/t3-files/RECIPE.md", "# Files\u{202E}evil\u{200B}\u{E0041}\u{07}ok\r\n\tdone\n", in: folder)
        try put("mods/t3-tabs/RECIPE.md", " \n\t\u{200B}\n", in: folder)
        let fetched = try await readFolder(folder)
        defer { fetched.discard() }
        XCTAssertEqual(fetched.read.mod("t3-files")?.recipe?.text, "# Filesevilok\n\tdone\n", "no hidden or control characters")
        XCTAssertEqual(fetched.read.mod("t3-tabs")?.recipe?.path, "RECIPE.md", "an empty one of its own falls back to the share's")
    }

    func testATitleThatSaysCoralOrCoralsOwnWordsIsTheId() {
        for title in ["Coral Files", "my-coral", "C o r a l", "Search", "Needs you", "Use it", "GitHub", "Settings"] {
            XCTAssertNil(HerdrShare.title(title), title)
        }
        XCTAssertEqual(HerdrShare.title(" Files "), "Files")
        XCTAssertEqual(HerdrShare.title("Deploys"), "Deploys")
        XCTAssertNil(HerdrShare.title("Decor Alerts"), "folded, it holds coral: refused whole, as the review asked")
        XCTAssertNil(HerdrShare.title(String(repeating: "a", count: 41)))
        XCTAssertNil(HerdrShare.title("Files\u{202E}"))
    }

    func testOnlyCoralsOwnReaderSaysAManifestIsCorals() {
        XCTAssertTrue(HerdrShare.isCoralManifest(Data(Self.coralManifest.utf8)))
        XCTAssertFalse(HerdrShare.isCoralManifest(Data(#"{ "id": "x", "api": 1 }"#.utf8)), "Coral's words alone don't make it Coral's")
        XCTAssertFalse(HerdrShare.isCoralManifest(Data(#"{ "place": "none", "title": "Files" }"#.utf8)))
        XCTAssertFalse(HerdrShare.isCoralManifest(Data(#"{ "id": "b", "name": "B", "kind": "block", "version": "1.0.0", "api": 1 }"#.utf8)),
                       "a block is no mod")
    }

    func testAFileOnDiskSaysNoAuthor() async throws {
        var claimed = CoralLayout.coral
        claimed.name = "claimed"
        claimed.author = "mira"
        let file = root.appendingPathComponent("claimed.json")
        try JSONEncoder().encode(claimed).write(to: file)
        let fetched = try await HerdrShare.readFile(file)
        XCTAssertNil(try XCTUnwrap(fetched.read.layouts.first?.layout).author, "nothing vouches for a file's word on who made it")
    }

    func testFolderNotesAreExactAndTheCountIsCapped() async throws {
        let folder = root.appendingPathComponent("many", isDirectory: true)
        for n in 0..<40 { try put(String(format: "layouts/l%02d.json", n), Self.herdrLayout, in: folder) }
        try put("layouts/Big.JSON", Self.herdrLayout, in: folder)
        let fetched = try await readFolder(folder)
        defer { fetched.discard() }
        XCTAssertEqual(fetched.read.layouts.count, HerdrShare.thingsMax)
        XCTAssertFalse(fetched.read.layouts.contains { $0.path.lowercased().hasSuffix(".json") && !$0.path.hasSuffix(".json") })
        XCTAssertEqual(fetched.read.notes, [HerdrShare.tooManyNote])
    }

    // MARK: A tarball built by hand: what `git archive` never makes

    private func octal(_ value: Int, _ width: Int) -> [UInt8] {
        Array(String(format: "%0\(width - 1)o", value).utf8) + [0]
    }

    private func header(_ name: String, type: UInt8, size: Int, link: String = "") -> [UInt8] {
        var block = [UInt8](repeating: 0, count: 512)
        func put(_ bytes: [UInt8], at offset: Int) { for (i, b) in bytes.enumerated() { block[offset + i] = b } }
        put(Array(name.utf8.prefix(100)), at: 0)
        put(octal(0o644, 8), at: 100)
        put(octal(0, 8), at: 108)
        put(octal(0, 8), at: 116)
        put(octal(size, 12), at: 124)
        put(octal(0, 12), at: 136)
        put(Array(repeating: 0x20, count: 8), at: 148)
        block[156] = type
        put(Array(link.utf8.prefix(100)), at: 157)
        put(Array("ustar\0".utf8) + Array("00".utf8), at: 257)
        put(octal(block.reduce(0) { $0 + Int($1) }, 7) + [0x20], at: 148)
        return block
    }

    /// A gzipped tarball as GitHub's: its global header's comment is the commit, every path under one top folder.
    private func tarball(_ entries: [(path: String, type: UInt8, text: String, link: String)], commit: String) throws -> Data {
        var tar: [UInt8] = []
        func add(_ name: String, _ type: UInt8, _ data: [UInt8], link: String = "") {
            tar += header(name, type: type, size: data.count, link: link) + data
            tar += [UInt8](repeating: 0, count: (512 - data.count % 512) % 512)
        }
        let record = " comment=\(commit)\n"
        var length = record.utf8.count + 2
        if String(length).count + record.utf8.count != length { length = String(length + 1).count + record.utf8.count }
        add("pax_global_header", UInt8(ascii: "g"), Array("\(length)\(record)".utf8))
        for entry in entries { add("o-r-\(commit.prefix(7))/\(entry.path)", entry.type, Array(entry.text.utf8), link: entry.link) }
        tar += [UInt8](repeating: 0, count: 1024)
        let raw = root.appendingPathComponent("\(UUID().uuidString).tar")
        try Data(tar).write(to: raw)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        process.arguments = ["-n", "-k", raw.path]
        try process.run()
        process.waitUntilExit()
        return try Data(contentsOf: URL(fileURLWithPath: raw.path + ".gz"))
    }

    private func fetchTarball(_ entries: [(path: String, type: UInt8, text: String, link: String)]) async throws -> Result<HerdrShare.Fetched, HerdrShare.Problem> {
        let commit = String(repeating: "c", count: 40)
        let github = GitHub(repo: Self.repo, refs: GalleryRefs(head: commit), tarballs: [commit: try tarball(entries, commit: commit)])
        do { return .success(try await HerdrShare.fetch(owner: "JinJieBeWater", repo: "herdr-t3", using: github)) } catch { return .failure(error) }
    }

    func testFromGitHubALinkOrASecondNameRefusesTheShare() async throws {
        let file = UInt8(ascii: "0")
        let mod: [(path: String, type: UInt8, text: String, link: String)] = [
            ("mods/t3-files/mod.json", file, #"{ "place": "none" }"#, ""), ("mods/t3-files/main.js", file, "", "")]
        let linked = try await fetchTarball(mod + [("mods/t3-files/RECIPE.md", UInt8(ascii: "2"), "", "/etc/passwd")])
        guard case .failure(let link) = linked else { return XCTFail("a link was read") }
        XCTAssertEqual(link.words, "JinJieBeWater/herdr-t3 can't be brought in: mods/t3-files/RECIPE.md is a link")
        let hard = try await fetchTarball(mod + [("mods/t3-files/RECIPE.md", UInt8(ascii: "1"), "", "o-r-ccccccc/mods/t3-files/main.js")])
        guard case .failure(let second) = hard else { return XCTFail("a hard link was read") }
        XCTAssertEqual(second.words, "JinJieBeWater/herdr-t3 can't be brought in: mods/t3-files/RECIPE.md is a second name for another file")
    }

    func testFromGitHubNamesArePlainTheCaseIsCoralsAndTheCountIsCapped() async throws {
        let file = UInt8(ascii: "0")
        var entries: [(path: String, type: UInt8, text: String, link: String)] = [
            ("layouts/bad\u{1B}[2Jname.json", file, Self.herdrLayout, ""),
            ("layouts/Big.JSON", file, Self.herdrLayout, ""),
            ("mods/quiet\u{1B}x/mod.json", file, Self.coralManifest.replacingOccurrences(of: "\"quiet\"", with: "\"q\""), ""),
        ]
        for n in 0..<40 { entries.append((String(format: "layouts/l%02d.json", n), file, Self.herdrLayout, "")) }
        guard case .success(let fetched) = try await fetchTarball(entries) else { return XCTFail("not read") }
        defer { fetched.discard() }
        let read = fetched.read
        XCTAssertEqual(read.layouts.first?.path, "layouts/bad [2Jname.json", "a terminal code in a name is never passed on")
        XCTAssertFalse(read.layouts.contains { $0.path.contains("Big") }, "layouts/<name>.json, as a folder's copy reads them")
        XCTAssertEqual(read.layouts.count, HerdrShare.thingsMax)
        XCTAssertEqual(read.notes, [HerdrShare.tooManyNote])
        XCTAssertTrue(read.coralMods.isEmpty, "the cap was reached before mods/")
    }
}
