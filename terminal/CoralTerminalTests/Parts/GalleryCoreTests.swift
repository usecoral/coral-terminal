import XCTest
@testable import CoralTerminal

/// P8.4 (docs/36 §17.4): the install link, a repo's versions from git's ref list, and GitHub's tarball
/// unpacked as the gallery reads it. The tarballs are real `git archive` output, the format GitHub serves (its global
/// header names the commit).
final class GalleryCoreTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("GalleryCore-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    static let sha = "9e41c07aa0b1c2d3e4f5061728394a5b6c7d8e9f"

    // MARK: The link

    func testALinkCarriesOnlyARepoAnIdAndAFullCommit() throws {
        let link = try XCTUnwrap(GalleryLink(URL(string: "coral-terminal://install?repo=dacosta/coral-port-map&id=123456&commit=\(Self.sha)")!))
        XCTAssertEqual(link.fullName, "dacosta/coral-port-map")
        XCTAssertEqual(link.repoID, 123456)
        XCTAssertEqual(link.commit, Self.sha)
        XCTAssertEqual(GalleryLink(link.url), link)
    }

    func testAnythingElseIsNotAnInstallLink() {
        let bad = [
            "coral-terminal://focus?repo=a/b&id=1&commit=\(Self.sha)",
            "https://install?repo=a/b&id=1&commit=\(Self.sha)",
            "coral-terminal://install?repo=a/b&id=1&commit=9e41c07",                     // a short commit
            "coral-terminal://install?repo=a/b&id=1&commit=\(Self.sha.uppercased())",
            "coral-terminal://install?repo=a/b/c&id=1&commit=\(Self.sha)",
            "coral-terminal://install?repo=a/..&id=1&commit=\(Self.sha)",
            "coral-terminal://install?repo=-a/b&id=1&commit=\(Self.sha)",
            "coral-terminal://install?repo=a/b&id=0&commit=\(Self.sha)",
            "coral-terminal://install?repo=a/b&id=-1&commit=\(Self.sha)",
            "coral-terminal://install?repo=a/b&id=1&id=2&commit=\(Self.sha)",              // a field twice
            "coral-terminal://install?repo=a/b&commit=\(Self.sha)",
            "coral-terminal://install/x?repo=a/b&id=1&commit=\(Self.sha)",
            "coral-terminal://user@install?repo=a/b&id=1&commit=\(Self.sha)",
            "coral-terminal://install?repo=a%2Fb%2Fc&id=1&commit=\(Self.sha)",
            "coral-terminal://install?repo=a/b.git&id=1&commit=\(Self.sha)",
            "coral-terminal://install?repo=a/b&id=1&commit=\(Self.sha)#x",
        ]
        for text in bad {
            guard let url = URL(string: text) else { continue }
            XCTAssertNil(GalleryLink(url), text)
        }
    }

    // MARK: Versions

    private func pkt(_ line: String) -> String { String(format: "%04x", line.utf8.count + 4) + line }

    private func advertisement(_ lines: [String]) -> Data {
        var text = pkt("# service=git-upload-pack\n") + "0000"
        for (i, line) in lines.enumerated() {
            text += pkt(i == 0 ? line.replacingOccurrences(of: "\n", with: "\0multi_ack symref=HEAD:refs/heads/main agent=git/github\n") : line)
        }
        return Data((text + "0000").utf8)
    }

    private let a = String(repeating: "a", count: 40), b = String(repeating: "b", count: 40)
    private let c = String(repeating: "c", count: 40), d = String(repeating: "d", count: 40)

    func testTheNewestVersionIsTheHighestTagsCommitElseTheDefaultBranch() throws {
        let refs = try XCTUnwrap(GalleryRefs.parse(advertisement([
            "\(a) HEAD\n", "\(a) refs/heads/main\n", "\(b) refs/heads/other\n",
            "\(c) refs/tags/v1.9.0\n",
            "\(d) refs/tags/v1.10.0\n", "\(b) refs/tags/v1.10.0^{}\n",                       // annotated: peeled to b
            "\(a) refs/tags/nightly\n",
        ])))
        XCTAssertEqual(refs.head, a)
        XCTAssertEqual(refs.tags["v1.10.0"], b)
        XCTAssertEqual(refs.newest?.commit, b)
        XCTAssertEqual(refs.newest?.tag, "v1.10.0")
        XCTAssertTrue(refs.holds(b))
        XCTAssertTrue(refs.holds(c))
        XCTAssertTrue(refs.holds(a))                  // the default branch's newest
        XCTAssertFalse(refs.holds(d))                 // an annotated tag's own object is no commit of the repo's versions

        let untagged = try XCTUnwrap(GalleryRefs.parse(advertisement(["\(a) HEAD\n", "\(a) refs/heads/main\n"])))
        XCTAssertEqual(untagged.newest?.commit, a)
        XCTAssertNil(untagged.newest?.tag)
    }

    func testAMovedTagOrAForcePushedCommitIsNoLongerAVersion() throws {
        let before = try XCTUnwrap(GalleryRefs.parse(advertisement(["\(a) HEAD\n", "\(a) refs/heads/main\n", "\(c) refs/tags/v1.0.0\n"])))
        XCTAssertTrue(before.holds(c))
        let after = try XCTUnwrap(GalleryRefs.parse(advertisement(["\(b) HEAD\n", "\(b) refs/heads/main\n", "\(d) refs/tags/v1.0.0\n"])))
        XCTAssertFalse(after.holds(c))
        XCTAssertFalse(after.holds(a))
        XCTAssertNil(GalleryRefs.parse(Data("not a ref list".utf8)))
        XCTAssertNil(GalleryRefs.parse(Data("0010# service=x\n".utf8)))
    }

    func testVersionTagsAreTheSitesOwn() {
        XCTAssertEqual(GalleryRefs.version("v1.2.0"), [1, 2, 0])
        XCTAssertEqual(GalleryRefs.version("1.2"), [1, 2, 0])
        XCTAssertNil(GalleryRefs.version("v1"))
        XCTAssertNil(GalleryRefs.version("v1.2.3-beta"))
        XCTAssertNil(GalleryRefs.version("v1.2.3.4"))
        XCTAssertEqual(GalleryRefs.highestTag(["v1.2.0", "v1.10.0", "v1.9.9", "latest"]), "v1.10.0")
    }

    // MARK: The tarball

    @discardableResult
    private func git(_ arguments: [String], in folder: URL) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + arguments
        process.currentDirectoryURL = folder
        process.environment = ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "HOME": root.path]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, arguments.joined(separator: " "))
        return data
    }

    private func write(_ path: String, _ text: String, in repo: URL) throws {
        let url = repo.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// A repo with a share in it, committed; `extra` changes it before the commit. Returns the tarball and the commit.
    private func archive(_ extra: (URL) throws -> Void = { _ in }) throws -> (Data, String) {
        let repo = root.appendingPathComponent("repo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try git(["init", "-q", "-b", "main"], in: repo)
        try write("RECIPE.md", "# Quiet\n", in: repo)
        try write("README.md", "hello\n", in: repo)
        try write("mods/quiet/mod.json", #"{ "id": "quiet" }"#, in: repo)
        try write("mods/quiet/view.js", "export function view() {}\n", in: repo)
        try write("themes/dusk.json", "{}", in: repo)
        try extra(repo)
        try git(["add", "-A"], in: repo)
        try git(["commit", "-q", "-m", "x"], in: repo)
        let sha = String(decoding: try git(["rev-parse", "HEAD"], in: repo), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let tarball = try git(["archive", "--format=tar.gz", "--prefix=dacosta-coral-quiet-\(sha.prefix(7))/", sha], in: repo)
        return (tarball, sha)
    }

    func testATarballUnpacksOnlyWhatAShareHolds() throws {
        let (tarball, sha) = try archive()
        let staged = try GalleryTarball.unpack(tarball, commit: sha)
        defer { staged.discard() }
        let files = FileManager.default.enumerator(atPath: staged.url.path)!.compactMap { $0 as? String }.sorted()
        XCTAssertEqual(files, ["RECIPE.md", "mods", "mods/quiet", "mods/quiet/mod.json", "mods/quiet/view.js", "themes", "themes/dusk.json"])
        XCTAssertEqual(try String(contentsOf: staged.url.appendingPathComponent("mods/quiet/view.js"), encoding: .utf8), "export function view() {}\n")
    }

    func testAnotherCommitThanTheLinksIsRefused() throws {
        let (tarball, _) = try archive()
        XCTAssertThrowsError(try GalleryTarball.unpack(tarball, commit: Self.sha)) { error in
            XCTAssertTrue((error as? GalleryTarball.Problem)?.words.contains("different commit") == true)
        }
    }

    func testALinkInAShareRefusesTheTarballButOneBesideItDoesnt() throws {
        let (beside, besideSHA) = try archive { repo in
            try FileManager.default.createSymbolicLink(atPath: repo.appendingPathComponent("LICENSE").path, withDestinationPath: "/etc/passwd")
        }
        try GalleryTarball.unpack(beside, commit: besideSHA).discard()

        let (inside, insideSHA) = try archive { repo in
            try FileManager.default.createSymbolicLink(atPath: repo.appendingPathComponent("mods/quiet/secret").path, withDestinationPath: "/etc/passwd")
        }
        XCTAssertThrowsError(try GalleryTarball.unpack(inside, commit: insideSHA)) { error in
            XCTAssertEqual((error as? GalleryTarball.Problem)?.words, "mods/quiet/secret is a link")
        }
    }

    func testExportRulesAreRefusedAsTheGalleryRefusesThem() throws {
        let (tarball, sha) = try archive { repo in try self.write(".gitattributes", "README.md export-subst\n", in: repo) }
        XCTAssertThrowsError(try GalleryTarball.unpack(tarball, commit: sha)) { error in
            XCTAssertTrue((error as? GalleryTarball.Problem)?.words.contains("export-subst") == true)
        }
    }

    func testTwoNamesThatAreOneOnAMacsDiskAreRefused() throws {
        // A case-insensitive disk can't hold both, so the second is added to git's index by hand.
        let (tarball, sha) = try archive { repo in
            let blob = String(decoding: try self.git(["hash-object", "-w", "mods/quiet/view.js"], in: repo), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            try self.git(["add", "-A"], in: repo)
            try self.git(["update-index", "--add", "--cacheinfo", "100644,\(blob),mods/quiet/View.js"], in: repo)
        }
        XCTAssertThrowsError(try GalleryTarball.unpack(tarball, commit: sha)) { error in
            XCTAssertTrue((error as? GalleryTarball.Problem)?.words.contains("same name") == true, "\(error)")
        }
    }

    func testABrokenOrTooLargeDownloadIsRefused() throws {
        let (tarball, sha) = try archive()
        XCTAssertThrowsError(try GalleryTarball.unpack(tarball.prefix(tarball.count / 2), commit: sha))
        XCTAssertThrowsError(try GalleryTarball.unpack(Data("not gzip at all, just text".utf8), commit: sha))
        var flipped = tarball
        flipped[flipped.count - 2] ^= 0xFF                                    // the trailer's size
        XCTAssertThrowsError(try GalleryTarball.unpack(flipped, commit: sha))
        XCTAssertThrowsError(try GalleryTarball.gunzip(Data(count: GalleryTarball.zippedMax + 1)))
    }

    func testPathsThatLeaveTheRepoAreRefused() throws {
        var header = [UInt8](repeating: 0, count: 512)
        let name = Array("top/../../etc/x".utf8)
        header.replaceSubrange(0..<name.count, with: name)
        let size = Array("00000000000".utf8)
        header.replaceSubrange(124..<135, with: size)
        header[156] = UInt8(ascii: "0")
        XCTAssertThrowsError(try GalleryTarball.read(Data(header + [UInt8](repeating: 0, count: 1024))))
    }
}
