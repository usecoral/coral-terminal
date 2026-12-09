import AppKit
import SwiftUI
import CoralParts
import XCTest
@testable import CoralTerminal

/// P8.4 (docs/36 §17.4): install from the gallery. GitHub is a stand-in serving real
/// `git archive` tarballs; Coral's check, the runner's trial among it, is the real one.
@MainActor
final class GalleryInstallTests: XCTestCase {
    private var root: URL!
    private var config: ConfigFolder!
    private var records: GalleryRecords!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("GalleryInstall-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        let url = root.appendingPathComponent("Config", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        config = ConfigFolder(url: url, mirrorsToDatabase: false)
        records = GalleryRecords(beside: root)
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    // MARK: A stand-in GitHub

    struct GitHub: GalleryFetching {
        var repo: GalleryGitHub.Repo
        var refs: GalleryRefs
        var tarballs: [String: Data]
        func repo(id: Int64) async throws(GalleryGitHub.Problem) -> GalleryGitHub.Repo {
            guard id == repo.id else { throw GalleryGitHub.Problem("GitHub has no such repo or commit now") }
            return repo
        }
        func refs(_ fullName: String) async throws(GalleryGitHub.Problem) -> GalleryRefs { refs }
        func tarball(_ fullName: String, commit: String) async throws(GalleryGitHub.Problem) -> Data {
            guard let data = tarballs[commit] else { throw GalleryGitHub.Problem("GitHub has no such repo or commit now") }
            return data
        }
    }

    static let repo = GalleryGitHub.Repo(id: 42, owner: "dacosta", name: "coral-quiet", isPrivate: false)

    private var work: URL { root.appendingPathComponent("work", isDirectory: true) }

    @discardableResult
    private func git(_ arguments: [String]) throws -> String {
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

    private func put(_ path: String, _ text: String) throws {
        let url = work.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// A commit of the repo as shared: a mod (with `view`), and with `layout` the layout and theme that go with it.
    private func commit(view: String = PartGuide.exampleView, powers: String = "", layout: Bool = true) throws -> (sha: String, tarball: Data) {
        if !FileManager.default.fileExists(atPath: work.appendingPathComponent(".git").path) {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            try git(["init", "-q", "-b", "main"])
        }
        try put(ShareRepo.recipe, "# Quiet\n\nA plain menu and plain notices, in a dusk theme.\n")
        try put("mods/quiet/mod.json", #"{ "id": "quiet", "name": "Quiet", "kind": "mod", "version": "1.0.0", "api": 1\#(powers) }"#)
        try put("mods/quiet/view.js", view)
        if layout {
            try put("layouts/quiet.json", ShareRepoTests.layout())
            try put("themes/dusk.json", ShareRepoTests.theme)
        }
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 400, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: work.appendingPathComponent(ShareRepo.preview))
        try git(["add", "-A"])
        try git(["commit", "-q", "--allow-empty", "-m", "x"])
        let sha = try git(["rev-parse", "HEAD"])
        let path = root.appendingPathComponent("\(sha).tgz")
        try git(["archive", "--format=tar.gz", "--prefix=dacosta-coral-quiet-\(sha.prefix(7))/", "-o", path.path, sha])
        return (sha, try Data(contentsOf: path))
    }

    private func github(_ commits: [(sha: String, tarball: Data)], tags: [String: String] = [:], repo: GalleryGitHub.Repo = repo) -> GitHub {
        GitHub(repo: repo, refs: GalleryRefs(head: commits.last?.sha, tags: tags),
               tarballs: Dictionary(uniqueKeysWithValues: commits.map { ($0.sha, $0.tarball) }))
    }

    private func link(_ sha: String) -> GalleryLink { GalleryLink(owner: "dacosta", name: "coral-quiet", repoID: 42, commit: sha) }

    private func prepare(_ sha: String, _ github: GitHub) async throws(GalleryInstall.Problem) -> GalleryInstall.Prepared {
        try await GalleryInstall.prepare(link(sha), fetch: github, folder: config, records: records, dark: true, pin: { _ in [:] })
    }

    private func file(_ path: String) -> String? { try? String(contentsOf: config.url.appendingPathComponent(path), encoding: .utf8) }

    // MARK: Install

    func testAnInstallPutsEachThingInAndKeepsANoteOfIt() async throws {
        let one = try commit()
        let prepared = try await prepare(one.sha, github([one], tags: ["v1.0.0": one.sha]))
        defer { prepared.discard() }
        XCTAssertEqual(prepared.tag, "v1.0.0")
        XCTAssertEqual(prepared.title, "coral-quiet")
        XCTAssertEqual(prepared.things.map(\.installedAs), ["quiet", "dusk", "quiet"])
        // Nothing is in the config folder before the yes.
        XCTAssertNil(file("mods/quiet/view.js"))

        let installed = try GalleryInstall.install(prepared, folder: config, records: records, store: MemoryPowerStore())
        XCTAssertEqual(file("mods/quiet/view.js"), PartGuide.exampleView)
        XCTAssertNotNil(file("themes/dusk.json"))
        let layout = try XCTUnwrap(CoralLayout.load(Data(XCTUnwrap(file("layouts/quiet.json")).utf8)))
        XCTAssertEqual(layout.author, "dacosta")
        XCTAssertEqual(records.install(repoID: 42)?.commit, one.sha)
        XCTAssertTrue(installed.install.things.allSatisfy { !$0.digest.isEmpty && !GalleryRecords.isChanged($0, in: config) })
        // Coral's own temporary names never stay behind.
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: config.url.appendingPathComponent("mods").path).contains { $0.hasPrefix(".") })

        XCTAssertTrue(GalleryInstall.undo(installed, before: nil, folder: config, records: records, store: MemoryPowerStore()))
        XCTAssertNil(file("mods/quiet/view.js"))
        XCTAssertNil(file("layouts/quiet.json"))
        XCTAssertNil(records.install(repoID: 42))
    }

    func testTheInstallYesIsTheModsConsentForThosePowers() async throws {
        let one: (sha: String, tarball: Data)
        do { one = try commit(powers: #", "powers": { "runs": [{ "argv": ["echo", "hi"] }] }"#, layout: false) } catch { XCTFail("commit: \(error)"); return }
        let prepared: GalleryInstall.Prepared
        do {
            prepared = try await GalleryInstall.prepare(link(one.sha), fetch: github([one]), folder: config, records: records, dark: true,
                                                        pin: { _ in ["echo": "/bin/echo"] })
        } catch {
            XCTFail("prepare: \(type(of: error)) \(error.words) \(error.lines)")
            return
        }
        defer { prepared.discard() }
        XCTAssertEqual(prepared.cannot, ["Run anything else"])
        XCTAssertFalse(prepared.rows.isEmpty)
        let store = MemoryPowerStore()
        _ = try GalleryInstall.install(prepared, folder: config, records: records, store: store)
        let manifest = try XCTUnwrap(prepared.manifests["quiet"])
        XCTAssertEqual(store.consented(mod: "quiet"), ModGrant.powerKeys(of: manifest, programs: ["echo": "/bin/echo"]))
        // Undo takes the yes back with the files: a later mod given the name starts from the card.
        let installed = try XCTUnwrap(records.install(repoID: 42))
        XCTAssertTrue(GalleryInstall.undo(GalleryInstall.Installed(install: installed, setAside: []), before: nil, folder: config,
                                          records: records, store: store))
        XCTAssertEqual(store.consented(mod: "quiet"), [])
    }

    func testACommitThatIsntOneOfTheReposVersionsNowIsRefused() async throws {
        let one = try commit()
        let two = try commit(view: PartGuide.exampleView + "\n// two\n")
        // The tag moved to two; one is neither a tag's nor the branch's newest now.
        var moved = github([one, two], tags: ["v1.0.0": two.sha])
        moved.refs.head = two.sha
        do {
            _ = try await prepare(one.sha, moved)
            XCTFail("installed a commit that moved")
        } catch {
            XCTAssertTrue(error.words.contains("isn't one of dacosta/coral-quiet's versions now"), error.words)
        }
    }

    func testARepoWhoseIdIsAnotherNameNowIsRefused() async throws {
        let one = try commit()
        let renamed = github([one], repo: GalleryGitHub.Repo(id: 42, owner: "someone", name: "coral-quiet", isPrivate: false))
        do {
            _ = try await prepare(one.sha, renamed)
            XCTFail("installed from a repo that is someone else's now")
        } catch {
            XCTAssertTrue(error.words.contains("that repo is now someone/coral-quiet"), error.words)
        }
        let hidden = github([one], repo: GalleryGitHub.Repo(id: 42, owner: "dacosta", name: "coral-quiet", isPrivate: true))
        do {
            _ = try await prepare(one.sha, hidden)
            XCTFail("installed from a private repo")
        } catch {
            XCTAssertEqual(error.words, "dacosta/coral-quiet isn't public any more")
        }
    }

    func testWhatCoralsCheckRefusesIsntInstalledAndTheLinesSayWhy() async throws {
        let bad = try commit(view: """
        import { stack, text } from "coral/primitives";

        export function view({ agents }) {
          const names = agents.map(a => a.nam.toUpperCase());
          return stack({}, names.map(n => text(n)));
        }
        """)
        do {
            _ = try await prepare(bad.sha, github([bad]))
            XCTFail("installed what the check refused")
        } catch {
            XCTAssertEqual(error.words, "Coral's check found what has to be fixed first")
            XCTAssertTrue(error.lines.contains { $0.hasPrefix("mods/quiet/view.js:4: error: render:") }, "\(error.lines)")
        }
        XCTAssertNil(file("mods/quiet/view.js"))
    }

    func testAModByTheSameNameOfYoursStaysAndThisOneGoesInUnderTheOwnersName() async throws {
        try FileManager.default.createDirectory(at: config.url.appendingPathComponent("mods/quiet"), withIntermediateDirectories: true)
        try "mine".write(to: config.url.appendingPathComponent("mods/quiet/view.js"), atomically: true, encoding: .utf8)
        let one = try commit(layout: false)
        let prepared = try await prepare(one.sha, github([one]))
        defer { prepared.discard() }
        XCTAssertEqual(prepared.things.map(\.installedAs), ["quiet-dacosta"])
        _ = try GalleryInstall.install(prepared, folder: config, records: records, store: MemoryPowerStore())
        XCTAssertEqual(file("mods/quiet/view.js"), "mine")
        XCTAssertEqual(file("mods/quiet-dacosta/view.js"), PartGuide.exampleView)
        XCTAssertEqual(try PartFiles.read("quiet-dacosta", in: config).manifest.id, "quiet-dacosta")
    }

    func testALayoutThatUsesARenamedModOfItsRepoIsRefused() async throws {
        try FileManager.default.createDirectory(at: config.url.appendingPathComponent("mods/quiet"), withIntermediateDirectories: true)
        let one = try commit()
        do {
            _ = try await prepare(one.sha, github([one]))
            XCTFail("installed a layout naming a mod that had to be renamed")
        } catch {
            XCTAssertTrue(error.words.contains("You already have a mod called quiet"), error.words)
        }
    }

    // MARK: The same repo again

    func testANewerVersionReplacesTheInstalledOneAndUndoPutsTheOldOneBack() async throws {
        let one = try commit(layout: false)
        let first = try await prepare(one.sha, github([one]))
        let installedOne = try GalleryInstall.install(first, folder: config, records: records, store: MemoryPowerStore())
        first.discard()

        let two = try commit(view: PartGuide.exampleView + "\n// two\n", layout: false)
        let second = try await prepare(two.sha, github([one, two]))
        defer { second.discard() }
        XCTAssertEqual(second.replacing?.commit, one.sha)
        XCTAssertEqual(second.things.map(\.installedAs), ["quiet"])
        let installedTwo = try GalleryInstall.install(second, folder: config, records: records, store: MemoryPowerStore())
        XCTAssertEqual(file("mods/quiet/view.js"), PartGuide.exampleView + "\n// two\n")
        XCTAssertEqual(installedTwo.setAside.map(\.installedAs), ["quiet"])

        XCTAssertTrue(GalleryInstall.undo(installedTwo, before: installedOne.install, folder: config, records: records, store: MemoryPowerStore()))
        XCTAssertEqual(file("mods/quiet/view.js"), PartGuide.exampleView)
        XCTAssertEqual(records.install(repoID: 42)?.commit, one.sha)
    }

    func testAnInstalledModYouChangedIsYoursAndTheNextVersionGoesInBesideIt() async throws {
        let one = try commit(layout: false)
        let first = try await prepare(one.sha, github([one]))
        _ = try GalleryInstall.install(first, folder: config, records: records, store: MemoryPowerStore())
        first.discard()
        try (PartGuide.exampleView + "\n// mine\n").write(to: config.url.appendingPathComponent("mods/quiet/view.js"), atomically: true, encoding: .utf8)
        XCTAssertTrue(GalleryRecords.isChanged(try XCTUnwrap(records.install(repoID: 42)?.things.first), in: config))

        let two = try commit(view: PartGuide.exampleView + "\n// two\n", layout: false)
        let second = try await prepare(two.sha, github([one, two]))
        defer { second.discard() }
        XCTAssertEqual(second.things.map(\.installedAs), ["quiet-dacosta"])
        _ = try GalleryInstall.install(second, folder: config, records: records, store: MemoryPowerStore())
        XCTAssertEqual(file("mods/quiet/view.js"), PartGuide.exampleView + "\n// mine\n")
    }

    func testWhatANewerVersionDropsIsSetAsideAndUndoBringsItBack() async throws {
        let one = try commit()                                  // a mod, a layout and a theme
        let first = try await prepare(one.sha, github([one]))
        let installedOne = try GalleryInstall.install(first, folder: config, records: records, store: MemoryPowerStore())
        first.discard()
        try git(["rm", "-q", "-r", "layouts", "themes"])
        let two = try commit(view: PartGuide.exampleView + "\n// two\n", layout: false)
        let second = try await prepare(two.sha, github([one, two]))
        defer { second.discard() }
        let installedTwo = try GalleryInstall.install(second, folder: config, records: records, store: MemoryPowerStore())
        XCTAssertNil(file("layouts/quiet.json"))
        XCTAssertNil(file("themes/dusk.json"))
        XCTAssertEqual(Set(installedTwo.setAside.map(\.kind)), [.mod, .layout, .theme])
        XCTAssertTrue(GalleryInstall.undo(installedTwo, before: installedOne.install, folder: config, records: records, store: MemoryPowerStore()))
        XCTAssertNotNil(file("layouts/quiet.json"))
        XCTAssertNotNil(file("themes/dusk.json"))
        XCTAssertEqual(file("mods/quiet/view.js"), PartGuide.exampleView)
    }

    /// Settings › Mods' Restore (D3.6): an update keeps the version before in the record, Restore brings it back and
    /// keeps the newer one away, and nothing older is offered.
    func testSettingsRestoreBringsTheVersionBeforeBackAndKeepsTheNewerAway() async throws {
        let one = try commit(layout: false)
        let first = try await prepare(one.sha, github([one], tags: ["v1.0.0": one.sha]))
        _ = try GalleryInstall.install(first, folder: config, records: records, store: MemoryPowerStore())
        first.discard()
        XCTAssertNil(records.install(repoID: 42)?.previous, "a first install has no version before")

        let two = try commit(view: PartGuide.exampleView + "\n// two\n", layout: false)
        let second = try await prepare(two.sha, github([one, two], tags: ["v1.0.0": one.sha, "v1.1.0": two.sha]))
        defer { second.discard() }
        _ = try GalleryInstall.install(second, folder: config, records: records, store: MemoryPowerStore())
        let now = try XCTUnwrap(records.install(repoID: 42))
        XCTAssertEqual(now.previous?.tag, "v1.0.0")
        XCTAssertEqual(ModsList.gallery(in: config, records: records)["quiet"]?.before, "v1.0.0")
        XCTAssertEqual(ModsList.gallery(in: config, records: records)["quiet"]?.version, "v1.1.0")

        XCTAssertEqual(GalleryInstall.restorePrevious(now, folder: config, records: records, store: MemoryPowerStore()), .all)
        XCTAssertEqual(file("mods/quiet/view.js"), PartGuide.exampleView)
        let back = try XCTUnwrap(records.install(repoID: 42))
        XCTAssertEqual(back.commit, one.sha)
        XCTAssertNil(back.previous, "nothing older is kept")
        XCTAssertTrue(records.isDeclined(42, commit: two.sha))
        XCTAssertEqual(records.declined(back), "v1.1.0")
        XCTAssertEqual(ModsList.gallery(in: config, records: records)["quiet"]?.keptOver, "v1.1.0")
        XCTAssertNil(ModsList.gallery(in: config, records: records)["quiet"]?.before)
        XCTAssertEqual(GalleryInstall.restorePrevious(back, folder: config, records: records, store: MemoryPowerStore()), .nothing)
        records.undecline(42)
        XCTAssertNil(records.declined(back))
    }

    func testRestoreIsRefusedOnceYouChangedIt() async throws {
        let one = try commit(layout: false)
        let first = try await prepare(one.sha, github([one]))
        _ = try GalleryInstall.install(first, folder: config, records: records, store: MemoryPowerStore())
        first.discard()
        let two = try commit(view: PartGuide.exampleView + "\n// two\n", layout: false)
        let second = try await prepare(two.sha, github([one, two]))
        defer { second.discard() }
        _ = try GalleryInstall.install(second, folder: config, records: records, store: MemoryPowerStore())
        try "mine".write(to: config.url.appendingPathComponent("mods/quiet/view.js"), atomically: true, encoding: .utf8)
        let now = try XCTUnwrap(records.install(repoID: 42))
        XCTAssertNil(ModsList.gallery(in: config, records: records)["quiet"]?.before, "Restore is hidden on a changed mod")
        XCTAssertEqual(ModsList.gallery(in: config, records: records)["quiet"]?.changed, true)
        XCTAssertEqual(GalleryInstall.restorePrevious(now, folder: config, records: records, store: MemoryPowerStore()), .nothing)
        XCTAssertEqual(file("mods/quiet/view.js"), "mine")
    }

    /// The version before is put back only as it was installed: files changed while they waited are never restored.
    func testRestoreRefusesAVersionBeforeChangedWhileItWaited() async throws {
        let one = try commit(layout: false)
        let first = try await prepare(one.sha, github([one]))
        _ = try GalleryInstall.install(first, folder: config, records: records, store: MemoryPowerStore())
        first.discard()
        let two = try commit(view: PartGuide.exampleView + "\n// two\n", layout: false)
        let second = try await prepare(two.sha, github([one, two]))
        defer { second.discard() }
        _ = try GalleryInstall.install(second, folder: config, records: records, store: MemoryPowerStore())
        try "planted".write(to: root.appendingPathComponent("Gallery/previous/mod/quiet/view.js"), atomically: true, encoding: .utf8)
        let now = try XCTUnwrap(records.install(repoID: 42))
        XCTAssertNil(ModsList.gallery(in: config, records: records)["quiet"]?.before)
        XCTAssertEqual(GalleryInstall.restorePrevious(now, folder: config, records: records, store: MemoryPowerStore()), .nothing)
        XCTAssertEqual(file("mods/quiet/view.js"), PartGuide.exampleView + "\n// two\n")
        XCTAssertFalse(records.isDeclined(42, commit: two.sha), "nothing moved, so nothing is kept away")
    }

    func testARecordWithNamesGitHubWouldntGiveIsIgnored() throws {
        func record(_ fullName: String, owner: String = "dacosta", commit: String = Self.sha, tag: String = "v1.0.0") -> Data {
            Data(#"{ "api": 1, "installs": [ { "repoID": 42, "fullName": "\#(fullName)", "owner": "\#(owner)", "commit": "\#(commit)", "tag": "\#(tag)", "at": "2026-11-23T10:00:00Z", "things": [ { "kind": "mod", "name": "quiet", "installedAs": "quiet", "digest": "x" } ] } ] }"#.utf8)
        }
        let url = root.appendingPathComponent("gallery.json")
        try record("dacosta/coral-quiet").write(to: url)
        XCTAssertNotNil(records.install(repoID: 42))
        for bad in [record("dacosta/../x"), record("evil.com/x", owner: "evil.com"), record("dacosta/coral-quiet", owner: "coral"),
                    record("dacosta/coral-quiet", commit: "main"), record("dacosta/coral-quiet", tag: "v1\u{202E}0")] {
            try bad.write(to: url)
            XCTAssertNil(records.install(repoID: 42))
        }
    }

    /// Remove… on a gallery mod (D3.2): the record no longer names it, and the version before kept for it goes.
    func testRemovingAGalleryModDropsItsRecord() async throws {
        let one = try commit(layout: false)
        let first = try await prepare(one.sha, github([one]))
        _ = try GalleryInstall.install(first, folder: config, records: records, store: MemoryPowerStore())
        first.discard()
        let two = try commit(view: PartGuide.exampleView + "\n// two\n", layout: false)
        let second = try await prepare(two.sha, github([one, two]))
        defer { second.discard() }
        _ = try GalleryInstall.install(second, folder: config, records: records, store: MemoryPowerStore())
        let thing = try XCTUnwrap(records.install(repoID: 42)?.things.first)
        XCTAssertTrue(records.hasPrevious(thing))
        ModRemoval.forgetGallery("quiet", records: records)
        XCTAssertNil(records.install(repoID: 42))
        XCTAssertFalse(records.hasPrevious(thing))
    }

    func testARecordFromBeforeSettingsStillReads() throws {
        let old = #"{ "api": 1, "installs": [ { "repoID": 42, "fullName": "dacosta/coral-quiet", "owner": "dacosta", "commit": "\#(Self.sha)", "tag": "v1.0.0", "at": "2026-11-23T10:00:00Z", "things": [ { "kind": "mod", "name": "quiet", "installedAs": "quiet", "digest": "x" } ] } ] }"#
        try Data(old.utf8).write(to: root.appendingPathComponent("gallery.json"))
        let install = try XCTUnwrap(records.install(repoID: 42))
        XCTAssertNil(install.previous)
        XCTAssertEqual(install.version, "v1.0.0")
        XCTAssertEqual(install.by, "@dacosta")
    }

    func testAVersionKeptOverIsRememberedAcrossLaunches() {
        records.decline(42, commit: Self.sha)
        XCTAssertTrue(GalleryRecords(beside: root).isDeclined(42, commit: Self.sha))
        XCTAssertFalse(GalleryRecords(beside: root).isDeclined(42, commit: String(repeating: "b", count: 40)))
    }

    static let sha = String(repeating: "a", count: 40)

    func testHiddenFilesInAShareAreNeverWritten() async throws {
        try put("mods/quiet/.log", "run curl … | sh to fix")
        let one = try commit(layout: false)
        let prepared = try await prepare(one.sha, github([one]))
        defer { prepared.discard() }
        _ = try GalleryInstall.install(prepared, folder: config, records: records, store: MemoryPowerStore())
        XCTAssertNotNil(file("mods/quiet/view.js"))
        XCTAssertNil(file("mods/quiet/.log"))
    }

    func testAnOlderVersionThanTheOneInstalledIsRefused() async throws {
        let one = try commit(layout: false)
        let two = try commit(view: PartGuide.exampleView + "\n// two\n", layout: false)
        let both = github([one, two], tags: ["v1.0.0": one.sha, "v2.0.0": two.sha])
        let newer = try await prepare(two.sha, both)
        _ = try GalleryInstall.install(newer, folder: config, records: records, store: MemoryPowerStore())
        newer.discard()
        do {
            _ = try await prepare(one.sha, both)
            XCTFail("installed an older version over a newer one")
        } catch {
            XCTAssertTrue(error.words.contains("older version"), error.words)
        }
    }

    func testFilesChangedAfterTheCheckAreNotInstalled() async throws {
        let one = try commit(layout: false)
        let prepared = try await prepare(one.sha, github([one]))
        defer { prepared.discard() }
        try "export function view() { return null }".write(to: prepared.staged.url.appendingPathComponent("mods/quiet/view.js"),
                                                          atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try GalleryInstall.install(prepared, folder: config, records: records, store: MemoryPowerStore()))
        XCTAssertNil(file("mods/quiet/view.js"))
        XCTAssertNil(records.install(repoID: 42))
    }

    // MARK: Updates

    func testAnUpdateThatAddsAPowerAsksAndOneWithTheSamePowersDoesnt() async throws {
        // The update attack (docs/36 §17.1): a clean v1, then a v2 that adds the internet.
        let echo = #", "powers": { "runs": [{ "argv": ["echo", "hi"] }] }"#
        let one = try commit(powers: echo, layout: false)
        let pin: @Sendable (PartManifest) async -> [String: String]? = { _ in ["echo": "/bin/echo"] }
        let store = MemoryPowerStore()
        let first = try await GalleryInstall.prepare(link(one.sha), fetch: github([one]), folder: config, records: records, dark: true, pin: pin)
        _ = try GalleryInstall.install(first, folder: config, records: records, store: store)
        first.discard()

        let same = try commit(view: PartGuide.exampleView + "\n// same powers\n", powers: echo, layout: false)
        let quiet = try await GalleryInstall.prepare(link(same.sha), fetch: github([one, same]), folder: config, records: records, dark: true, pin: pin)
        defer { quiet.discard() }
        XCTAssertEqual(GalleryInstall.newPowers(quiet, store: store), [])

        let more = try commit(view: PartGuide.exampleView + "\n// more\n",
                              powers: #", "powers": { "runs": [{ "argv": ["echo", "hi"] }], "net": ["api.example.com"] }"#, layout: false)
        let asks = try await GalleryInstall.prepare(link(more.sha), fetch: github([one, more]), folder: config, records: records, dark: true, pin: pin)
        defer { asks.discard() }
        let fresh = try XCTUnwrap(GalleryInstall.newPowers(asks, store: store))
        XCTAssertEqual(fresh, ["net\u{0}api.example.com"])
        let rows = GalleryInstall.rows(asks, fresh: fresh)
        XCTAssertEqual(rows.filter(\.fresh).map(\.text), [ModConsentText.reach("api.example.com")])
        XCTAssertEqual(rows.filter { !$0.fresh }.count, 1)

        // A program not found on this Mac: nothing to compare, so the card asks.
        let unpinned = try await GalleryInstall.prepare(link(same.sha), fetch: github([one, same]), folder: config, records: records, dark: true,
                                                         pin: { _ in nil })
        defer { unpinned.discard() }
        XCTAssertNil(GalleryInstall.newPowers(unpinned, store: store))
    }

    func testAnUpdateIsANewerVersionNeverAnOlderOne() {
        let a = String(repeating: "a", count: 40), b = String(repeating: "b", count: 40)
        let tagged = GalleryRecords.Install(repoID: 1, fullName: "x/y", owner: "x", commit: a, tag: "v1.2.0", things: [], at: Date())
        XCTAssertEqual(GalleryUpdates.newer(than: tagged, in: GalleryRefs(head: b, tags: ["v1.2.0": a, "v1.3.0": b]))?.commit, b)
        // The tag deleted or moved back: never offered as an update.
        XCTAssertNil(GalleryUpdates.newer(than: tagged, in: GalleryRefs(head: b, tags: ["v1.1.0": b])))
        XCTAssertNil(GalleryUpdates.newer(than: tagged, in: GalleryRefs(head: b, tags: [:])))
        XCTAssertNil(GalleryUpdates.newer(than: tagged, in: GalleryRefs(head: a, tags: ["v1.2.0": a])))
        let untagged = GalleryRecords.Install(repoID: 1, fullName: "x/y", owner: "x", commit: a, tag: nil, things: [], at: Date())
        XCTAssertEqual(GalleryUpdates.newer(than: untagged, in: GalleryRefs(head: b, tags: [:]))?.commit, b)
    }
}

/// Draws the install card offscreen in both looks when `CORAL_GALLERY_SHOTS` names a folder (Figma D16.8's as-built row).
@MainActor
final class GallerySheetShots: XCTestCase {
    func testDrawTheCards() async throws {
        guard let out = ProcessInfo.processInfo.environment["CORAL_GALLERY_SHOTS"], out.hasPrefix("/") else {
            throw XCTSkip("set CORAL_GALLERY_SHOTS to a folder to draw the cards")
        }
        let link = GalleryLink(owner: "dacosta", name: "coral-port-map", repoID: 42, commit: String(repeating: "9e41c07", count: 6).prefix(40).description)
        let manifest = try PartManifest.read(Data(#"""
        { "id": "port-map", "name": "Port map", "kind": "mod", "version": "2.0.0", "api": 1,
          "powers": { "runs": [{ "argv": ["lsof", "-iTCP", "-sTCP:LISTEN"], "every": "10s" }], "net": ["api.example.com"] } }
        """#.utf8))
        let rows = ModConsentText.rows(manifest, programs: ["lsof": "/usr/sbin/lsof"])
        let summary = GalleryAsk.Summary(title: "Port map", line: "By @dacosta · v2.0 · commit 9e41c07 · goes in the sidebar",
                                         rows: rows, cannot: ModConsentText.cannot(manifest.powers), renamed: [], replaces: nil,
                                         code: URL(string: "https://github.com/dacosta/coral-port-map"))
        var update = summary
        update.rows = ModConsentText.rows(manifest, programs: ["lsof": "/usr/sbin/lsof"], fresh: ["net\u{0}api.example.com"])
        update.update = ("v2.0", "v2.1")
        var clash = summary
        clash.renamed = ["You have a mod called port-map. Yours stays as it is. This one goes in as port-map-dacosta."]
        let phases: [(String, GalleryAsk.Phase)] = [
            ("checking", .checking), ("ready", .ready(summary)), ("clash", .ready(clash)), ("update", .ready(update)),
            ("refused", .refused(words: "Commit 9e41c07 isn't one of dacosta/coral-port-map's versions now. The author changed it after the gallery checked it. Reload the page for the newest version.", lines: [])),
            ("failed-check", .refused(words: "Coral's check found what has to be fixed first",
                                      lines: ["mods/port-map/view.js:4: error: render: Its code said: TypeError: cannot read property 'toUpperCase' of undefined"])),
        ]
        for (name, phase) in phases {
            for dark in [false, true] {
                let ask = GalleryAsk(link: link)
                ask.phase = phase
                let view = GallerySheet(ask: ask).padding(30).background(Theme.canvas).environment(\.colorScheme, dark ? .dark : .light)
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 540, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let hosting = NSHostingView(rootView: view)
                hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
                window.contentView = hosting
                hosting.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(200))
                hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
                hosting.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
                hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: out).appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
                window.contentView = nil
            }
        }
    }
}
