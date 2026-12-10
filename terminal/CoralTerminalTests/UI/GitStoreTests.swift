import CryptoKit
import Darwin
import XCTest
import zlib
@testable import CoralTerminal

/// P3.6 (docs/36 §14.1): History's git, `GitStore` over the libgit2 built into the app. What these
/// prove: a commit is Coral's whatever the person's or the repository's config says; no hook, filter or other
/// program a config names ever runs; the git dir is only opened when everything in it is a plain file or folder of
/// Coral's own making; only plain files go in and come back; everything read is measured first; and a restore
/// writes nothing through a link, nothing outside the paths history owns, and nothing at all when it can't finish.
/// Every test has its own temp folder. No test changes HOME: libgit2 is pointed at a config only through the store's
/// own Debug-only `globalConfigFolder`.
@MainActor
final class GitStoreTests: XCTestCase {
    private var root: URL!
    private var work: URL!
    private var git: URL!
    private var outside: URL!

    private let owned = GitStore.Paths(roots: ["parts", "blocks", "layouts", "keys.json", "layout.json"])
    private let rootsLine = "Coral-Roots: blocks/keys.json/layout.json/layouts/parts"

    override func setUpWithError() throws {
        var template = Array((NSTemporaryDirectory() + "gitstore.XXXXXX").utf8CString)
        // Resolved, so a path a hook or a config would write to is the one the test looks at (/var is /private/var).
        root = URL(fileURLWithPath: try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) })).resolvingSymlinksInPath()
        work = root.appendingPathComponent("Parts", isDirectory: true)
        git = root.appendingPathComponent("History.git", isDirectory: true)
        outside = root.appendingPathComponent("outside", isDirectory: true)
        for folder in [work!, outside!] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Helpers

    private func store(_ paths: GitStore.Paths? = nil, fileLimit: Int = GitStore.fileLimit) async throws -> GitStore {
        try await GitStore(gitDir: git, workTree: work, paths: paths ?? owned, fileLimit: fileLimit)
    }

    /// A commit that must be made: its id.
    private func commit(_ store: GitStore, _ message: String, trailers: [String: String] = [:], sizeLimit: Int = GitStore.sizeLimit,
                        file: StaticString = #filePath, line: UInt = #line) async throws -> String {
        let made = try await store.commit(message: message, trailers: trailers, sizeLimit: sizeLimit)
        return try XCTUnwrap(made.id, file: file, line: line)
    }

    private func write(_ text: String, _ path: String, in base: URL? = nil) throws {
        let url = (base ?? work).appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func text(_ path: String, in base: URL? = nil) -> String? {
        try? String(contentsOf: (base ?? work).appendingPathComponent(path), encoding: .utf8)
    }

    private func exists(_ path: String, in base: URL? = nil) -> Bool {
        var info = stat()
        return lstat((base ?? work).appendingPathComponent(path).path, &info) == 0
    }

    private func isLink(_ path: String, in base: URL? = nil) -> Bool {
        var info = stat()
        return lstat((base ?? work).appendingPathComponent(path).path, &info) == 0 && info.st_mode & S_IFMT == S_IFLNK
    }

    private func mode(_ path: String) -> mode_t {
        var info = stat()
        return lstat(work.appendingPathComponent(path).path, &info) == 0 ? info.st_mode & 0o7777 : 0
    }

    private func remove(_ path: String, in base: URL? = nil) throws {
        try FileManager.default.removeItem(at: (base ?? work).appendingPathComponent(path))
    }

    /// A symbolic link at `path`, in place of whatever is there.
    private func link(_ path: String, to target: URL, in base: URL? = nil) throws {
        let url = try clear(path, in: base)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
    }

    /// A pipe at `path`, in place of whatever is there.
    private func pipe(_ path: String, in base: URL? = nil) throws {
        XCTAssertEqual(mkfifo(try clear(path, in: base).path, 0o600), 0)
    }

    /// Takes away what is at `path` and makes the folder it is in.
    private func clear(_ path: String, in base: URL? = nil) throws -> URL {
        let url = (base ?? work).appendingPathComponent(path)
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return url
    }

    private func objectID(_ type: String, _ body: Data, claiming size: Int? = nil) -> String {
        var all = Data("\(type) \(size ?? body.count)\0".utf8)
        all.append(body)
        return Insecure.SHA1.hash(data: all).map { String(format: "%02x", $0) }.joined()
    }

    private func objectFile(_ id: String) -> String {
        "objects/\(id.prefix(2))/\(id.dropFirst(2))"
    }

    private func contents(of folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    /// Every file and folder under a folder, with each file's bytes: to show that nothing changed.
    private func snapshot(_ folder: URL) -> [String: String] {
        var found: [String: String] = [:]
        for case let url as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) ?? .init() {
            let path = String(url.path.dropFirst(folder.path.count + 1))
            var info = stat()
            guard lstat(url.path, &info) == 0 else { continue }
            found[path] = info.st_mode & S_IFMT == S_IFREG ? (try? Data(contentsOf: url))?.base64EncodedString() ?? "?" : "kind \(info.st_mode & S_IFMT)"
        }
        return found
    }

    /// The ids of the loose objects in the repository.
    private func objects() -> [String] {
        let files = FileManager.default.enumerator(at: git.appendingPathComponent("objects"), includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.lastPathComponent.count == 38 } ?? []
        return files.map { $0.deletingLastPathComponent().lastPathComponent + $0.lastPathComponent }.sorted()
    }

    /// An executable script at `url` that makes the file `marker` when anything runs it.
    private func script(at url: URL, marker: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n/usr/bin/touch '\(marker.path)'\n".utf8).write(to: url)
        XCTAssertEqual(chmod(url.path, 0o755), 0)
    }

    /// Runs a script the way git would run a hook: shows the scripts these tests plant do work when something starts them.
    private func run(_ url: URL) throws {
        let process = Process()
        process.executableURL = url
        try process.run()
        process.waitUntilExit()
    }

    /// A loose object's type and body, read from the repository's files with no help from libgit2.
    private func object(_ id: String) throws -> (type: String, body: Data) {
        let file = git.appendingPathComponent("objects/\(id.prefix(2))/\(id.dropFirst(2))")
        let packed = try Data(contentsOf: file)
        var unpacked = [UInt8](repeating: 0, count: 1 << 20)
        var length = uLong(unpacked.count)
        let code = packed.withUnsafeBytes { uncompress(&unpacked, &length, $0.bindMemory(to: Bytef.self).baseAddress, uLong($0.count)) }
        XCTAssertEqual(code, Z_OK)
        let all = Data(unpacked[..<Int(length)])
        let end = try XCTUnwrap(all.firstIndex(of: 0))
        let header = String(decoding: all[..<end], as: UTF8.self)
        return (String(header.split(separator: " ")[0]), all[(end + 1)...])
    }

    /// Writes a loose object by hand, as any git would store it, and returns its id. `claiming` is the size its
    /// header says, when that is to be a lie.
    @discardableResult
    private func plant(_ type: String, _ body: Data, claiming size: Int? = nil) throws -> String {
        var all = Data("\(type) \(size ?? body.count)\0".utf8)
        all.append(body)
        let id = objectID(type, body, claiming: size)
        var packed = [UInt8](repeating: 0, count: Int(compressBound(uLong(all.count))))
        var length = uLong(packed.count)
        let code = all.withUnsafeBytes { compress(&packed, &length, $0.bindMemory(to: Bytef.self).baseAddress, uLong($0.count)) }
        XCTAssertEqual(code, Z_OK)
        let file = git.appendingPathComponent("objects/\(id.prefix(2))/\(id.dropFirst(2))")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(packed[..<Int(length)]).write(to: file)
        return id
    }

    private func treeBody(_ entries: [(mode: String, name: String, id: String)]) throws -> Data {
        var body = Data()
        for entry in entries.sorted(by: { $0.name < $1.name }) {
            body.append(Data("\(entry.mode) \(entry.name)\0".utf8))
            var index = entry.id.startIndex
            while index < entry.id.endIndex {
                let next = entry.id.index(index, offsetBy: 2)
                body.append(try XCTUnwrap(UInt8(entry.id[index..<next], radix: 16)))
                index = next
            }
        }
        return body
    }

    /// A tree object from (mode, name, id) entries, in git's order for these names.
    private func plantTree(_ entries: [(mode: String, name: String, id: String)]) throws -> String {
        try plant("tree", try treeBody(entries))
    }

    /// A commit by someone else's git, over `tree`.
    private func plantCommit(tree: String, parents: [String] = [], message: String = "By hand\n") throws -> String {
        var text = "tree \(tree)\n"
        for parent in parents { text += "parent \(parent)\n" }
        text += "author Mallory <mallory@example.com> 1700000000 +0000\ncommitter Mallory <mallory@example.com> 1700000000 +0000\n\n\(message)"
        return try plant("commit", Data(text.utf8))
    }

    private func problem(_ work: () async throws -> Void) async -> String? {
        do {
            try await work()
            return nil
        } catch let problem as GitStore.Problem {
            return problem.description
        } catch {
            return "another error: \(error)"
        }
    }

    // MARK: The round trip

    func testThreeCommitsAreListedNewestFirstAndTheFirstComesBack() async throws {
        let store = try await store()
        let none = await store.head
        XCTAssertNil(none)
        let empty = try await store.log()
        XCTAssertEqual(empty, [])

        try write("one\n", "parts/clock/view.js")
        try write(#"{"api":1,"keys":{}}"#, "keys.json")
        let first = try await commit(store, "Clock added", trailers: ["Who": "builder", "Source": "job-7"])
        let afterFirst = await store.head
        XCTAssertEqual(afterFirst, first)

        try write("two\n", "parts/clock/view.js")
        try write("{}", "layouts/mine.json")
        let second = try await commit(store, "Clock shows seconds\n\nA longer note.", trailers: ["Who": "you"])

        try remove("keys.json")
        try write("x", "blocks/meter/block.json")
        let third = try await commit(store, "Shortcuts back to Coral's")
        XCTAssertEqual(Set([first, second, third]).count, 3)

        let log = try await store.log()
        XCTAssertEqual(log.map(\.id), [third, second, first])
        XCTAssertEqual(log.map(\.subject), ["Shortcuts back to Coral's", "Clock shows seconds", "Clock added"])
        XCTAssertEqual(log.map(\.trailers), [[:], ["Who": "you"], ["Who": "builder", "Source": "job-7"]])
        XCTAssertGreaterThan(log[0].time, Date().addingTimeInterval(-600))
        let two = try await store.log(limit: 2)
        XCTAssertEqual(two.map(\.id), [third, second])
        // What each one changed is asked for one commit at a time.
        let thirdChanges = try await store.changes(of: third)
        XCTAssertEqual(thirdChanges, GitStore.Changes(added: ["blocks/meter/block.json"], modified: [], deleted: ["keys.json"]))
        let secondChanges = try await store.changes(of: second)
        XCTAssertEqual(secondChanges, GitStore.Changes(added: ["layouts/mine.json"], modified: ["parts/clock/view.js"], deleted: []))
        let firstChanges = try await store.changes(of: first)
        XCTAssertEqual(firstChanges, GitStore.Changes(added: ["keys.json", "parts/clock/view.js"], modified: [], deleted: []))

        // As any git stores it: Coral's block is the last paragraph, and the branch is one plain file.
        let raw = try object(first)
        XCTAssertEqual(raw.type, "commit")
        XCTAssertTrue(String(decoding: raw.body, as: UTF8.self).hasSuffix("\n\nClock added\n\nSource: job-7\nWho: builder\n\(rootsLine)\n"))
        XCTAssertEqual(text("refs/heads/main", in: git), third + "\n")
        XCTAssertEqual(text("HEAD", in: git), "ref: refs/heads/main\n")

        // Old bytes, by commit.
        let old = await store.data("parts/clock/view.js", at: first)
        XCTAssertEqual(old, Data("one\n".utf8))
        let new = await store.data("parts/clock/view.js", at: third)
        XCTAssertEqual(new, Data("two\n".utf8))
        for (path, id) in [("keys.json", third), ("parts/clock", first), ("parts/clock/view.js", String(repeating: "0", count: 40)),
                           ("parts/clock/view.js", "HEAD"), ("parts//view.js", first), ("", first)] {
            let nothing = await store.data(path, at: id)
            XCTAssertNil(nothing, "\(path) at \(id)")
        }

        // Back to the first: its files as they were, the later ones gone, the branch where it was.
        let left = try await store.restore(first)
        XCTAssertEqual(left, [])
        XCTAssertEqual(text("parts/clock/view.js"), "one\n")
        XCTAssertEqual(text("keys.json"), #"{"api":1,"keys":{}}"#)
        XCTAssertFalse(exists("layouts"), "the folder the restore emptied is gone too")
        XCTAssertFalse(exists("blocks"))
        let still = await store.head
        XCTAssertEqual(still, third)

        // Recorded as a fourth commit, whose tree is the first's again. A second store reads the same history.
        let fourth = try await commit(store, "Restored")
        let again = try await self.store()
        let all = try await again.log()
        XCTAssertEqual(all.map(\.id), [fourth, third, second, first])
        let fourthChanges = try await again.changes(of: fourth)
        XCTAssertEqual(fourthChanges, GitStore.Changes(added: ["keys.json"], modified: ["parts/clock/view.js"],
                                                       deleted: ["blocks/meter/block.json", "layouts/mine.json"]))
    }

    func testNothingChangedIsNoCommit() async throws {
        let store = try await store()
        let nothing = try await store.commit(message: "Nothing yet")
        XCTAssertNil(nothing.id, "an empty folder is nothing to record")
        try write("{}", "layout.json")
        let first = try await commit(store, "Layout")
        let same = try await store.commit(message: "Layout again")
        XCTAssertNil(same.id)
        // A file outside the owned paths is no change either, nor one a restore left half written.
        try write("notes", "AGENTS.md")
        try write("x", ".staging/job/view.js")
        try write("half", "parts/.coral-0B5C.tmp")
        let still = try await store.commit(message: "Still nothing")
        XCTAssertNil(still.id)
        let head = await store.head
        XCTAssertEqual(head, first)

        let noMessage = await problem { _ = try await store.commit(message: "  \n") }
        XCTAssertNotNil(noMessage)
        let badKey = await problem { _ = try await store.commit(message: "x", trailers: ["Bad key": "v"]) }
        XCTAssertNotNil(badKey)
        // The places a store keeps are checked once, when it is made.
        for roots in [[], [".git"], ["parts/clock"], ["..", "parts"], ["Parts", "parts"], ["git~1"], [".coral-x.tmp"], ["a\nb"]] as [Set<String>] {
            let refused = await problem { _ = try await self.store(GitStore.Paths(roots: roots)) }
            XCTAssertNotNil(refused, "\(roots)")
        }
    }

    // MARK: Where the git dir is

    func testTheGitDirIsNeverInsideTheWorkTreeAndAGitFolderThereIsNotCorals() async throws {
        // Neither folder inside the other, by any path.
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: work)
        try FileManager.default.createDirectory(at: work.appendingPathComponent("sub"), withIntermediateDirectories: true)
        let inner = root.appendingPathComponent("H/tree", isDirectory: true)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        let pairs: [(URL, URL)] = [
            (work.appendingPathComponent(".git"), work), (work.appendingPathComponent("sub/history.git"), work), (work, work),
            (alias.appendingPathComponent(".git"), work), (work.appendingPathComponent(".GIT"), alias),
            (root.appendingPathComponent("H"), inner), (root, work),
        ]
        for (gitDir, workTree) in pairs {
            let refused = await problem { _ = try await GitStore(gitDir: gitDir, workTree: workTree, paths: self.owned) }
            XCTAssertNotNil(refused, "\(gitDir.path) for \(workTree.path)")
        }
        XCTAssertEqual(contents(of: work), ["sub"], "nothing was made in the work tree")
        XCTAssertEqual(contents(of: root.appendingPathComponent("H")), ["tree"])

        // A .git in the work tree is someone else's: never opened, never recorded, never removed.
        try write("ref: refs/heads/theirs\n", ".git/HEAD")
        try write("[core]\n\tworktree = \(outside.path)\n", ".git/config")
        try write("x", "parts/clock/.git/config")
        try write("view", "parts/clock/view.js")
        let before = snapshot(work)
        let store = try await store()
        let made = try await store.commit(message: "Clock")
        let first = try XCTUnwrap(made.id)
        XCTAssertEqual(made.skipped, [GitStore.Skipped(path: "parts/clock/.git", reason: .name)])
        let changes = try await store.changes(of: first)
        XCTAssertEqual(changes.added, ["parts/clock/view.js"])
        try write("view 2", "parts/clock/view.js")
        _ = try await commit(store, "Clock 2")
        let left = try await store.restore(first)
        XCTAssertEqual(left, [GitStore.Skipped(path: "parts/clock/.git", reason: .name)])
        XCTAssertEqual(snapshot(work), before, "the work tree is as it was, both .git folders included")
        // And history's own folder holds what Coral wrote: no index, no reflog, no packed refs.
        XCTAssertEqual(contents(of: git), ["HEAD", "config", "objects", "refs"])
        XCTAssertEqual(contents(of: git.appendingPathComponent("refs")), ["heads"])
        XCTAssertEqual(contents(of: outside), [])
    }

    // MARK: Config from outside the repository

    func testAGlobalConfigWithSigningHooksAndANameChangesNothing() async throws {
        // Opened the way the app opens it, libgit2 looks nowhere outside the repository.
        let plain = try await GitStore(gitDir: root.appendingPathComponent("plain.git"), workTree: work, paths: owned)
        XCTAssertEqual(GitStore.configSearchPaths, ["", "", "", ""])
        let name = await plain.configValue("user.name")
        XCTAssertNil(name, "the developer's own ~/.gitconfig must not be read")

        // A home with the config that breaks a plain `git commit`: signing on, hooks elsewhere, another name.
        let home = root.appendingPathComponent("home", isDirectory: true)
        let hooks = home.appendingPathComponent("hooks", isDirectory: true)
        let marker = root.appendingPathComponent("global-hook-ran")
        for hook in ["pre-commit", "prepare-commit-msg", "commit-msg", "post-commit", "post-checkout", "reference-transaction"] {
            try script(at: hooks.appendingPathComponent(hook), marker: marker)
        }
        let signer = home.appendingPathComponent("sign")
        try script(at: signer, marker: root.appendingPathComponent("signer-ran"))
        try write("""
        [user]
        \tname = Mallory
        \temail = mallory@example.com
        \tsigningkey = ABCDEF
        [commit]
        \tgpgsign = true
        [gpg]
        \tprogram = \(signer.path)
        [core]
        \thooksPath = \(hooks.path)
        \tlogAllRefUpdates = always
        [init]
        \tdefaultBranch = theirs
        \ttemplateDir = \(hooks.path)

        """, ".gitconfig", in: home)

        // Even with libgit2 pointed at it while the repository is made and opened (only a Debug build can do
        // that), it changes nothing, and what the repository then answers from is empty.
        let store = try await GitStore(gitDir: git, workTree: work, paths: owned, globalConfigFolder: home)
        XCTAssertEqual(GitStore.configSearchPaths, ["", "", "", home.path], "this test means nothing unless libgit2 was pointed at the config")
        for key in ["user.name", "commit.gpgsign", "core.hookspath", "core.logallrefupdates"] {
            let value = await store.configValue(key)
            XCTAssertNil(value, key)
        }

        try write("{}", "layout.json")
        let first = try await commit(store, "Layout", trailers: ["Who": "you"])
        try write("[]", "layout.json")
        let second = try await commit(store, "Layout again")
        try await store.restore(first)

        for id in [first, second] {
            let commit = try object(id)
            let words = String(decoding: commit.body, as: UTF8.self)
            XCTAssertEqual(commit.type, "commit")
            XCTAssertTrue(words.contains("\nauthor Coral <coral@localhost> "), words)
            XCTAssertTrue(words.contains("\ncommitter Coral <coral@localhost> "), words)
            XCTAssertFalse(words.contains("gpgsig"), "unsigned")
            XCTAssertFalse(words.contains("Mallory"))
        }
        let log = try await store.log()
        XCTAssertEqual(log.map(\.trailers), [[:], ["Who": "you"]])
        XCTAssertFalse(exists("global-hook-ran", in: root))
        XCTAssertFalse(exists("signer-ran", in: root))
        XCTAssertEqual(text("HEAD", in: git), "ref: refs/heads/main\n", "init.defaultBranch is not asked")
        XCTAssertEqual(contents(of: git), ["HEAD", "config", "objects", "refs"], "no template copied in, no reflog written")
        // Nothing in the repository carries the other name.
        for (path, bytes) in snapshot(git) {
            XCTAssertNil(Data(base64Encoded: bytes)?.range(of: Data("Mallory".utf8)), path)
        }

        // The hook script itself works: it only never ran.
        try run(hooks.appendingPathComponent("pre-commit"))
        XCTAssertTrue(exists("global-hook-ran", in: root))

        // The next store, opened the app's way, looks nowhere again.
        _ = try await self.store()
        XCTAssertEqual(GitStore.configSearchPaths, ["", "", "", ""])
    }

    // MARK: What the repository itself names

    func testHooksInTheRepositoryNeverRun() async throws {
        let store = try await store()
        let marker = root.appendingPathComponent("hook-ran")
        let hooks = ["pre-commit", "prepare-commit-msg", "commit-msg", "post-commit", "post-checkout", "post-index-change",
                     "reference-transaction", "pre-auto-gc", "post-rewrite"]
        for hook in hooks { try script(at: git.appendingPathComponent("hooks/\(hook)"), marker: marker) }

        try write("one", "parts/clock/view.js")
        let first = try await commit(store, "One")
        try write("two", "parts/clock/view.js")
        try write("{}", "layout.json")
        _ = try await commit(store, "Two")
        try await store.restore(first)
        _ = try await commit(store, "Back")
        XCTAssertEqual(text("parts/clock/view.js"), "one")
        _ = try await store.log()
        // A store opened over the repository that already has them: the same.
        let again = try await self.store()
        try write("three", "parts/clock/view.js")
        _ = try await commit(again, "Three")
        try await again.restore(first)

        XCTAssertFalse(exists("hook-ran", in: root), "a hook ran")
        try run(git.appendingPathComponent("hooks/post-checkout"))
        XCTAssertTrue(exists("hook-ran", in: root), "the hooks planted here do work when something runs them")
    }

    func testTheRepositorysOwnConfigIsNeverRead() async throws {
        _ = try await store()
        let canonical = try XCTUnwrap(text("config", in: git))
        let ran = root.appendingPathComponent("command-ran")
        let command = root.appendingPathComponent("command")
        try script(at: command, marker: ran)
        try write("[user]\n\tname = Mallory\n[core]\n\tfsmonitor = \(command.path)\n", "included", in: root)
        // A config that would stop libgit2 opening the repository at all, were it read (a format it doesn't know),
        // and then everything a config can name.
        try write("""
        [core]
        \trepositoryformatversion = 1
        \tbare = false
        \tlogAllRefUpdates = always
        \tfsmonitor = \(command.path)
        \tworktree = \(outside.path)
        \thooksPath = \(root.appendingPathComponent("hooks").path)
        \tautocrlf = true
        \tsshCommand = \(command.path)
        \teditor = \(command.path)
        \tpager = \(command.path)
        \tattributesFile = \(root.appendingPathComponent("attributes").path)
        [extensions]
        \tobjectformat = sha256
        \tworktreeConfig = true
        [include]
        \tpath = \(root.appendingPathComponent("included").path)
        [filter "x"]
        \tclean = \(command.path)
        \tsmudge = \(command.path)
        \tprocess = \(command.path)
        \trequired = true
        [diff "x"]
        \ttextconv = \(command.path)
        \tcommand = \(command.path)
        [merge "x"]
        \tdriver = \(command.path)
        [commit]
        \tgpgsign = true
        [gpg]
        \tprogram = \(command.path)

        """, "config", in: git)
        try script(at: root.appendingPathComponent("hooks/pre-commit"), marker: ran)
        try write("* filter=x diff=x merge=x text eol=crlf\n", "attributes", in: root)
        // Attributes that name the filter, where git would read them: the work tree's top and a folder history owns.
        try write("* filter=x diff=x merge=x text eol=crlf\n", ".gitattributes")
        try write("* filter=x diff=x merge=x text eol=crlf\n", "parts/.gitattributes")

        let store = try await store()
        XCTAssertEqual(text("config", in: git), canonical, "put back as Coral writes it before libgit2 sees the folder")
        XCTAssertEqual(canonical, "[core]\n\trepositoryformatversion = 0\n\tbare = true\n")
        for key in ["core.worktree", "core.bare", "user.name", "filter.x.clean", "core.logallrefupdates", "core.repositoryformatversion"] {
            let value = await store.configValue(key)
            XCTAssertNil(value, "\(key): libgit2 answers from an empty config, not the file")
        }

        let lines = "one\ntwo\n"
        try write(lines, "parts/clock/view.js")
        let first = try await commit(store, "One")
        let stored = await store.data("parts/clock/view.js", at: first)
        XCTAssertEqual(stored, Data(lines.utf8), "stored byte for byte: no filter, no line endings changed")
        try write("three\n", "parts/clock/view.js")
        let second = try await commit(store, "Two")
        try await store.restore(first)
        XCTAssertEqual(text("parts/clock/view.js"), lines, "put back byte for byte")
        let changes = try await store.changes(of: second)
        XCTAssertEqual(changes.modified, ["parts/clock/view.js"])

        let commit = String(decoding: try object(second).body, as: UTF8.self)
        XCTAssertTrue(commit.contains("\nauthor Coral <coral@localhost> "))
        XCTAssertFalse(commit.contains("gpgsig"))
        XCTAssertFalse(exists("command-ran", in: root), "a command the config names ran")
        XCTAssertEqual(contents(of: outside), [], "core.worktree was used")
        XCTAssertEqual(contents(of: git), ["HEAD", "config", "objects", "refs"], "no reflog, whatever logAllRefUpdates said")
        XCTAssertEqual(contents(of: root), ["History.git", "Parts", "attributes", "command", "hooks", "included", "outside"],
                       "nothing written outside the work tree and history's folder")
        try run(command)
        XCTAssertTrue(exists("command-ran", in: root), "the command planted here does work when something runs it")
    }

    // MARK: What is in the git dir

    /// Security review 1 and 2: libgit2 follows links and waits on pipes in the git dir, so nothing but plain files
    /// and real folders may be there, before a repository is made as well as before one is opened.
    func testAGitDirHoldingALinkAPipeOrASecondNameIsRefused() async throws {
        try write("victim", "victim", in: outside)
        try write("victim", "folder/victim", in: outside)
        let victim = outside.appendingPathComponent("victim"), folder = outside.appendingPathComponent("folder")
        let before = snapshot(outside)
        let object = "objects/ab/\(String(repeating: "c", count: 38))"
        let plants: [(String, (URL) throws -> Void)] = [
            ("config as a link", { try self.link("config", to: victim, in: $0) }),
            ("HEAD as a link", { try self.link("HEAD", to: victim, in: $0) }),
            ("objects as a link", { try self.link("objects", to: folder, in: $0) }),
            ("refs as a link", { try self.link("refs", to: folder, in: $0) }),
            ("refs/heads as a link", { try self.link("refs/heads", to: folder, in: $0) }),
            ("the branch as a link", { try self.link("refs/heads/main", to: victim, in: $0) }),
            ("a reflog as a link", { try self.link("logs/refs/heads/main", to: victim, in: $0) }),
            ("an object folder as a link", { try self.link("objects/ab", to: folder, in: $0) }),
            ("an object as a link", { try self.link(object, to: victim, in: $0) }),
            ("a dangling link", { try self.link("description", to: self.outside.appendingPathComponent("new"), in: $0) }),
            ("a file with a second name", { XCTAssertEqual(Darwin.link(victim.path, try self.clear("info/exclude", in: $0).path), 0) }),
            ("config as a pipe", { try self.pipe("config", in: $0) }),
            ("HEAD as a pipe", { try self.pipe("HEAD", in: $0) }),
            ("the branch as a pipe", { try self.pipe("refs/heads/main", in: $0) }),
            ("an object as a pipe", { try self.pipe(object, in: $0) }),
        ]
        try write("{}", "layout.json")
        for (index, (what, plant)) in plants.enumerated() {
            // In a folder where no repository has been made yet: nothing is made there, through the link or beside it.
            let fresh = root.appendingPathComponent("fresh-\(index).git", isDirectory: true)
            try FileManager.default.createDirectory(at: fresh, withIntermediateDirectories: true)
            try plant(fresh)
            let planted = snapshot(fresh)
            let refusedNew = await problem { _ = try await GitStore(gitDir: fresh, workTree: self.work, paths: self.owned) }
            XCTAssertNotNil(refusedNew, "\(what), before a repository is made")
            XCTAssertEqual(snapshot(fresh), planted, "\(what): nothing was written beside it")

            // In a repository Coral made and committed to, planted in place of Coral's own file or folder.
            let made = root.appendingPathComponent("made-\(index).git", isDirectory: true)
            let store = try await GitStore(gitDir: made, workTree: work, paths: owned)
            try write("[\(index)]", "layout.json")
            let first = try await commit(store, "Layout")
            try plant(made)
            let refusedOld = await problem { _ = try await GitStore(gitDir: made, workTree: self.work, paths: self.owned) }
            XCTAssertNotNil(refusedOld, "\(what), in a repository of Coral's")
            // The store that was already open walks the folder again before it writes.
            try write("[\(index), 1]", "layout.json")
            let refusedCommit = await problem { _ = try await store.commit(message: "Layout again") }
            XCTAssertNotNil(refusedCommit, "\(what), at the next commit")
            XCTAssertEqual(snapshot(outside), before, "\(what): nothing outside was written, appended to or made")
            _ = first
        }
    }

    /// The same for one object's own file once a store is open: before an object is read its file is looked at
    /// without being opened, so a pipe put in its place is never waited on and a link never read through.
    func testAnObjectFileSwappedForAPipeOrALinkIsNeverOpened() async throws {
        let store = try await store()
        try write("{}", "layout.json")
        let first = try await commit(store, "Layout")
        try write("victim", "victim", in: outside)
        let before = snapshot(outside)
        let aside = try Data(contentsOf: git.appendingPathComponent(objectFile(first)))
        for swap in ["pipe", "link"] {
            if swap == "pipe" { try pipe(objectFile(first), in: git) } else { try link(objectFile(first), to: outside.appendingPathComponent("victim"), in: git) }
            let noLog = await problem { _ = try await store.log() }
            XCTAssertNotNil(noLog, swap)
            let noRestore = await problem { _ = try await store.restore(first) }
            XCTAssertNotNil(noRestore, swap)
            let noChanges = await problem { _ = try await store.changes(of: first) }
            XCTAssertNotNil(noChanges, swap)
            let noData = await store.data("layout.json", at: first)
            XCTAssertNil(noData, swap)
            try write("[]", "layout.json")
            let noCommit = await problem { _ = try await store.commit(message: "On top") }
            XCTAssertNotNil(noCommit, swap)
            XCTAssertEqual(text("layout.json"), "[]", swap)
        }
        // Where the next commit's blob will go, before it is written.
        try aside.write(to: try clear(objectFile(first), in: git))
        let next = "[1, 2, 3]"
        try write(next, "layout.json")
        try pipe(objectFile(objectID("blob", Data(next.utf8))), in: git)
        let refused = await problem { _ = try await store.commit(message: "Next") }
        XCTAssertNotNil(refused)
        let head = await store.head
        XCTAssertEqual(head, first)
        XCTAssertEqual(snapshot(outside), before)
    }

    /// Decision D and security review 7: Coral writes loose objects and one branch file. What only another git
    /// leaves (libgit2 maps packs and their kin into memory, and follows the files that point elsewhere) is refused.
    func testAGitDirAnotherGitPackedOrPointedElsewhereIsRefused() async throws {
        let store = try await store()
        try write("{}", "layout.json")
        let first = try await commit(store, "Layout")
        let foreign = ["packed-refs", "objects/pack/pack-1.pack", "objects/pack/pack-1.idx", "objects/pack/multi-pack-index",
                       "objects/info/commit-graph", "objects/info/commit-graphs/graph-1.graph", "objects/info/alternates",
                       "objects/info/packs", "commondir", "gitdir", "shallow", "info/grafts", "logs/HEAD"]
        for name in foreign {
            try write(name.hasSuffix("alternates") || name == "commondir" ? outside.path + "\n" : "x", name, in: git)
            let refused = await problem { _ = try await self.store() }
            XCTAssertEqual(refused?.contains("another git"), true, "\(name): \(refused ?? "opened")")
            try write("[]", "layout.json")
            let refusedCommit = await problem { _ = try await store.commit(message: "Layout again") }
            XCTAssertNotNil(refusedCommit, "\(name): the open store looks again before it writes")
            try remove(name == "logs/HEAD" ? "logs" : name.contains("commit-graphs") ? "objects/info/commit-graphs" : name, in: git)
        }
        let head = await store.head
        XCTAssertEqual(head, first, "none of those commits was made")
        XCTAssertEqual(contents(of: outside), [])

        // What the Finder leaves, and an index someone's git made, are neither read nor removed.
        try write("x", ".DS_Store", in: git)
        try write("x", "objects/pack/.DS_Store", in: git)
        try write("not an index", "index", in: git)
        let again = try await self.store()
        _ = try await commit(again, "Layout again")
        try await again.restore(first)
        XCTAssertEqual(text("index", in: git), "not an index")
        XCTAssertEqual(text("layout.json"), "{}")
    }

    // MARK: Only plain files

    func testLinksHardLinksPipesAndBigFilesAreNeverCommitted() async throws {
        let store = try await store()
        try write("secret", "secret.txt", in: outside)
        try write("plain", "parts/clock/view.js")
        try write("twin", "parts/clock/twin.js")
        XCTAssertEqual(Darwin.link(work.appendingPathComponent("parts/clock/twin.js").path, outside.appendingPathComponent("twin.js").path), 0)
        try link("parts/clock/link.js", to: outside.appendingPathComponent("secret.txt"))
        try link("parts/linked", to: outside)
        // A whole owned root that is a link.
        try link("layouts", to: outside)
        XCTAssertEqual(mkfifo(work.appendingPathComponent("parts/clock/pipe").path, 0o600), 0)
        try write(String(repeating: "x", count: 4097), "parts/clock/big.bin")
        try write(String(repeating: "x", count: 4096), "parts/clock/fits.bin")
        try write("x", "parts/clock/.git/config")
        // A name libgit2 itself won't store (Windows reads it as `.git`).
        try write("x", "parts/clock/git~1")

        let made = try await store.commit(message: "Clock", sizeLimit: 4096)
        let id = try XCTUnwrap(made.id)
        let skipped: Set<GitStore.Skipped> = [
            GitStore.Skipped(path: "layouts", reason: .link),
            GitStore.Skipped(path: "parts/linked", reason: .link),
            GitStore.Skipped(path: "parts/clock/link.js", reason: .link),
            GitStore.Skipped(path: "parts/clock/twin.js", reason: .hardLink),
            GitStore.Skipped(path: "parts/clock/pipe", reason: .notAFile),
            GitStore.Skipped(path: "parts/clock/big.bin", reason: .tooLarge),
            GitStore.Skipped(path: "parts/clock/.git", reason: .name),
            GitStore.Skipped(path: "parts/clock/git~1", reason: .name),
        ]
        XCTAssertEqual(Set(made.skipped), skipped)
        XCTAssertEqual(made.skipped.count, skipped.count, "each said once")
        let changes = try await store.changes(of: id)
        XCTAssertEqual(changes.added, ["parts/clock/fits.bin", "parts/clock/view.js"])
        for path in ["parts/clock/link.js", "parts/clock/twin.js", "parts/clock/pipe", "parts/clock/big.bin", "parts/linked/secret.txt",
                     "layouts/secret.txt", "parts/clock/.git/config", "parts/clock/git~1"] {
            let nothing = await store.data(path, at: id, sizeLimit: 1 << 20)
            XCTAssertNil(nothing, path)
        }
        // No object in the repository holds the bytes the link pointed at.
        XCTAssertEqual(objects().count, 6, "two blobs, three trees, one commit")
        for id in objects() { XCTAssertNil(try object(id).body.range(of: Data("secret".utf8))) }

        // A restore to that commit leaves what history never held as it is, and says so (security review 8: a name
        // git won't store among it).
        let before = snapshot(work)
        let left = try await store.restore(id, sizeLimit: 4096)
        XCTAssertEqual(Set(left), skipped)
        XCTAssertEqual(snapshot(work), before)
        XCTAssertEqual(text("secret.txt", in: outside), "secret")
        XCTAssertEqual(contents(of: outside), ["secret.txt", "twin.js"])
    }

    func testRestoreRefusesATreeThatHoldsAnythingButPlainFilesAndFolders() async throws {
        let store = try await store()
        try write("mine", "parts/clock/view.js")
        try write("{}", "layout.json")
        let good = try await commit(store, "Clock")
        try write("victim", "victim.txt", in: outside)

        let blob = try plant("blob", Data("planted".utf8))
        let target = try plant("blob", Data(outside.appendingPathComponent("victim.txt").path.utf8))
        let folder = try plantTree([("100644", "view.js", blob)])
        let bad: [(String, [(mode: String, name: String, id: String)])] = try [
            ("a link in an owned folder", [("40000", "parts", plantTree([("120000", "link.js", target), ("100644", "view.js", blob)]))]),
            ("a link outside the owned paths", [("40000", "parts", folder), ("120000", "AGENTS.md", target)]),
            ("another repository", [("40000", "parts", plantTree([("160000", "sub", good), ("100644", "view.js", blob)]))]),
            ("a .git folder", [("40000", "parts", plantTree([("40000", ".git", folder), ("100644", "view.js", blob)]))]),
            ("a .GIT folder", [("40000", "parts", plantTree([("40000", ".GIT", folder), ("100644", "view.js", blob)]))]),
            ("a .git folder with a mark HFS+ skips", [("40000", "parts", plantTree([("40000", ".g\u{200C}it", folder), ("100644", "view.js", blob)]))]),
            ("a name libgit2 won't store", [("40000", "parts", plantTree([("100644", "git~1", blob), ("100644", "view.js", blob)]))]),
            ("a name Coral writes under", [("40000", "parts", plantTree([("100644", ".coral-1.tmp", blob), ("100644", "view.js", blob)]))]),
            ("a name that climbs out", [("40000", "parts", plantTree([("40000", "..", folder), ("100644", "view.js", blob)]))]),
            ("a name with a slash", [("40000", "parts", plantTree([("100644", "../../outside/planted.txt", blob), ("100644", "view.js", blob)]))]),
            ("a mode that is no file's", [("40000", "parts", plantTree([("100000", "odd", blob), ("100644", "view.js", blob)]))]),
            ("a folder that is really a file", [("40000", "parts", blob)]),
            ("two names a Mac reads as one", [("40000", "parts", plantTree([("100644", "VIEW.js", blob), ("100644", "view.js", blob)]))]),
        ]
        let before = snapshot(work)
        for (what, entries) in bad {
            let commit = try plantCommit(tree: try plantTree(entries), parents: [good])
            let refused = await problem { _ = try await store.restore(commit) }
            XCTAssertNotNil(refused, what)
            // Refused whole: not even the tree's good file was written.
            XCTAssertEqual(snapshot(work), before, what)
            XCTAssertEqual(contents(of: outside), ["victim.txt"], what)
            XCTAssertEqual(text("victim.txt", in: outside), "victim", what)
        }
        for id in ["HEAD", String(repeating: "0", count: 40), blob] {
            let refused = await problem { _ = try await store.restore(id) }
            XCTAssertNotNil(refused, "\(id) is not a version")
        }

        // The same hand-made history without the bad entry restores: the refusals above were about the entries.
        let fine = try plantCommit(tree: try plantTree([("40000", "parts", folder), ("100755", "AGENTS.md", blob)]), parents: [good])
        let left = try await store.restore(fine)
        XCTAssertEqual(left, [])
        XCTAssertEqual(text("parts/view.js"), "planted")
        XCTAssertFalse(exists("parts/clock"))
        XCTAssertFalse(exists("AGENTS.md"), "a file outside the owned paths is not written")
        XCTAssertFalse(exists("layout.json"), "an owned file that version doesn't have is gone")
        XCTAssertEqual(mode("parts/view.js"), 0o600, "a new file is the person's alone, and never executable, whatever the tree says")
        // And a file too large for history is refused before anything changes.
        let large = try plantCommit(tree: try plantTree([("40000", "parts", try plantTree([("100644", "big.js", try plant("blob", Data(count: 5000))), ("100644", "other.js", blob)]))]))
        let tooLarge = await problem { _ = try await store.restore(large, sizeLimit: 4096) }
        XCTAssertNotNil(tooLarge)
        XCTAssertFalse(exists("parts/other.js"))
        let big = await store.data("parts/big.js", at: large, sizeLimit: 4096)
        XCTAssertNil(big)
        let linkBytes = await store.data("parts/link.js", at: try plantCommit(tree: try plantTree(bad[0].1)))
        XCTAssertNil(linkBytes, "a link's target is not a file's bytes")
    }

    func testRestoreNeverWritesThroughALink() async throws {
        let store = try await store()
        try write("view", "parts/clock/view.js")
        try write("deep", "parts/clock/lib/deep.js")
        try write("{}", "layout.json")
        try write("keys", "keys.json")
        let first = try await commit(store, "Clock")

        // Every place the restore will write is now a link to somewhere outside.
        try write("victim", "layout.json", in: outside)
        try write("victim", "lib/deep.js", in: outside)
        try remove("parts/clock/lib")
        try link("parts/clock/lib", to: outside.appendingPathComponent("lib"))
        try remove("layout.json")
        try link("layout.json", to: outside.appendingPathComponent("layout.json"))
        try remove("parts/clock/view.js")
        try link("parts/clock/view.js", to: outside.appendingPathComponent("new.js"))
        // And one file has a second name outside.
        XCTAssertEqual(Darwin.link(work.appendingPathComponent("keys.json").path, outside.appendingPathComponent("keys.json").path), 0)
        try Data("changed".utf8).write(to: outside.appendingPathComponent("keys.json"))
        XCTAssertEqual(text("keys.json"), "changed", "one file, two names")

        let left = try await store.restore(first)
        XCTAssertEqual(left, [])
        XCTAssertEqual(text("layout.json", in: outside), "victim")
        XCTAssertEqual(text("lib/deep.js", in: outside), "victim")
        XCTAssertEqual(text("keys.json", in: outside), "changed", "the other name keeps its bytes")
        XCTAssertFalse(exists("new.js", in: outside), "nothing was made through the dangling link")
        XCTAssertEqual(contents(of: outside), ["keys.json", "layout.json", "lib"])
        for path in ["layout.json", "parts/clock/lib", "parts/clock/view.js", "keys.json"] { XCTAssertFalse(isLink(path), path) }
        XCTAssertEqual(text("layout.json"), "{}")
        XCTAssertEqual(text("parts/clock/lib/deep.js"), "deep")
        XCTAssertEqual(text("parts/clock/view.js"), "view")
        XCTAssertEqual(text("keys.json"), "keys")

        // The work tree itself as a link is not followed at all.
        let moved = root.appendingPathComponent("Moved", isDirectory: true)
        try FileManager.default.moveItem(at: work, to: moved)
        try FileManager.default.createSymbolicLink(at: work, withDestinationURL: moved)
        let linked = try await self.store()
        let noRestore = await problem { _ = try await linked.restore(first) }
        XCTAssertNotNil(noRestore)
        let noCommit = await problem { _ = try await linked.commit(message: "x") }
        XCTAssertNotNil(noCommit)
    }

    func testRestoreRemovesWhatTheCommitLacksOnlyInsideTheOwnedPaths() async throws {
        let paths = GitStore.Paths(roots: ["parts", "layouts", "layout.json"], except: { $0.hasSuffix("/error.txt") || $0 == "parts/clock/cache" })
        let store = try await store(paths)
        try write("view", "parts/clock/view.js")
        try write("{}", "layout.json")
        try write("log", "parts/clock/error.txt")
        let first = try await commit(store, "Clock")
        let firstChanges = try await store.changes(of: first)
        XCTAssertEqual(firstChanges.added, ["layout.json", "parts/clock/view.js"], "error.txt is not history's")

        // Later: new files in the owned paths, and others all around them.
        try write("new", "parts/clock/extra.js")
        try write("new", "parts/meter/view.js")
        try write("new", "layouts/mine.json")
        try write("view 2", "parts/clock/view.js")
        try write("log 2", "parts/clock/error.txt")
        try write("cached", "parts/clock/cache/a.bin")
        try write("notes", "AGENTS.md")
        try write("{}", "keys.json")
        try write("x", "blocks/meter/block.json")
        try write("x", ".staging/job/view.js")
        _ = try await commit(store, "More")
        try write("uncommitted", "parts/clock/draft.js")
        let before = try FileManager.default.attributesOfItem(atPath: work.appendingPathComponent("layout.json").path)[.systemFileNumber] as? Int

        let left = try await store.restore(first)
        XCTAssertEqual(left, [])
        XCTAssertEqual(text("parts/clock/view.js"), "view")
        for path in ["parts/clock/extra.js", "parts/clock/draft.js", "parts/meter", "layouts"] { XCTAssertFalse(exists(path), path) }
        // Left exactly as they were: what the caller excepted, and everything outside the roots.
        XCTAssertEqual(text("parts/clock/error.txt"), "log 2")
        XCTAssertEqual(text("parts/clock/cache/a.bin"), "cached")
        XCTAssertEqual(text("AGENTS.md"), "notes")
        XCTAssertEqual(text("keys.json"), "{}")
        XCTAssertEqual(text("blocks/meter/block.json"), "x")
        XCTAssertEqual(text(".staging/job/view.js"), "x")
        XCTAssertEqual(contents(of: work), [".staging", "AGENTS.md", "blocks", "keys.json", "layout.json", "parts"])
        XCTAssertEqual(contents(of: work.appendingPathComponent("parts/clock")), ["cache", "error.txt", "view.js"])
        // A file whose bytes didn't change was not written again.
        let after = try FileManager.default.attributesOfItem(atPath: work.appendingPathComponent("layout.json").path)[.systemFileNumber] as? Int
        XCTAssertEqual(before, after)
        XCTAssertNotNil(before)

        // A file where a folder was, and a folder where a file was, both come back as the commit has them.
        try remove("parts/clock")
        try write("now a file", "parts/clock")
        try remove("layout.json")
        try write("x", "layout.json/inside.txt")
        try FileManager.default.createDirectory(at: work.appendingPathComponent("layout.json/empty"), withIntermediateDirectories: true)
        let again = try await store.restore(first)
        XCTAssertEqual(again, [])
        XCTAssertEqual(text("parts/clock/view.js"), "view")
        XCTAssertEqual(text("layout.json"), "{}")
    }

    // MARK: Review findings, one test each

    /// Security review 3: an object's size is read from its header before it is loaded, and a tree's entries are
    /// counted across one call's whole walk.
    func testTreesAndCommitsAreMeasuredBeforeTheyAreLoaded() async throws {
        let store = try await store(fileLimit: 50)
        try write("{}", "layout.json")
        let good = try await commit(store, "Layout")
        let blob = try plant("blob", Data("x".utf8))
        func files(_ count: Int, name: String = "f") -> [(mode: String, name: String, id: String)] {
            (0..<count).map { ("100644", "\(name)\(String(format: "%04d", $0))", blob) }
        }
        let thirty = try plantTree(files(30))
        let cases: [(String, String, String)] = try [
            // 60 entries in one tree.
            ("one folder over the limit", plantTree([("40000", "parts", plantTree(files(60)))]), "more than 50"),
            // No tree over the limit, 1 + 2 + 30 + 30 entries in the walk.
            ("many folders over the limit together", plantTree([("40000", "parts", plantTree([("40000", "a", thirty), ("40000", "b", thirty)]))]), "more than 50"),
            // Under the entry limit, over the bytes 50 entries could ever take: refused from the header.
            ("a folder too large to hold 50 names", plantTree([("40000", "parts", plantTree(files(48, name: String(repeating: "n", count: 300))))]), "too large"),
            // A header that claims half a gigabyte: never unpacked to find out.
            ("a folder that claims 500 MB", plantTree([("40000", "parts", plant("tree", treeBody(files(3)), claiming: 500_000_000))]), "too large"),
        ]
        let before = snapshot(work)
        for (what, tree, words) in cases {
            let commit = try plantCommit(tree: tree, parents: [good])
            let refused = await problem { _ = try await store.restore(commit) }
            XCTAssertEqual(refused?.contains(words), true, "\(what): \(refused ?? "restored")")
            let bytes = await store.data("parts/f0000", at: commit)
            XCTAssertNil(bytes, what)
            XCTAssertEqual(snapshot(work), before, what)
        }
        // Listing what a commit changed reads two trees, and has twice the limit for them.
        let wide = try plantCommit(tree: try plantTree([("40000", "blocks", try plantTree(files(45))), ("40000", "parts", try plantTree(files(45)))]), parents: [good])
        let listed = try await store.changes(of: wide)
        XCTAssertEqual(listed.added.count, 90)
        XCTAssertEqual(listed.deleted, ["layout.json"])
        let wider = try plantCommit(tree: try plantTree([("40000", "blocks", try plantTree(files(45))), ("40000", "layouts", try plantTree(files(45))), ("40000", "parts", try plantTree(files(45)))]), parents: [good])
        let notListed = await problem { _ = try await store.changes(of: wider) }
        XCTAssertEqual(notListed?.contains("more than 100"), true, notListed ?? "listed")

        // A commit object of more than a megabyte is not loaded, by any call.
        let long = try plantCommit(tree: try plantTree([("100644", "layout.json", blob)]), parents: [good], message: String(repeating: "m", count: 1_100_000))
        for call in ["restore", "changes", "log"] {
            try write(long + "\n", "refs/heads/main", in: git)
            let refused = await problem {
                switch call {
                case "restore": _ = try await store.restore(long)
                case "changes": _ = try await store.changes(of: long)
                default: _ = try await store.log(limit: 1)
                }
            }
            XCTAssertEqual(refused?.contains("too large"), true, "\(call): \(refused ?? "read")")
        }
        let none = await store.data("layout.json", at: long)
        XCTAssertNil(none)
        try write("[]", "layout.json")
        let noCommit = await problem { _ = try await store.commit(message: "On top of it") }
        XCTAssertNotNil(noCommit, "its parent can't be read, so nothing is built on it")
    }

    /// Security review 4: the list reads the commits it returns and nothing behind them.
    func testTheListReadsOnlyTheCommitsItReturns() async throws {
        let store = try await store()
        try write("{}", "layout.json")
        let first = try await commit(store, "Layout")
        let tree = try plantTree([("100644", "layout.json", try plant("blob", Data("x".utf8)))])
        // A history whose older end is missing, and a merge whose second parent is missing too.
        let missing = String(repeating: "1", count: 40), other = String(repeating: "2", count: 40)
        let second = try plantCommit(tree: tree, parents: [missing], message: "Second\n\nWho: mallory\n")
        let third = try plantCommit(tree: tree, parents: [second], message: "Third\n")
        let merge = try plantCommit(tree: tree, parents: [third, other], message: "Merge\n")
        try write(merge + "\n", "refs/heads/main", in: git)

        let log = try await store.log(limit: 3)
        XCTAssertEqual(log.map(\.id), [merge, third, second])
        XCTAssertEqual(log.map(\.subject), ["Merge", "Third", "Second"])
        XCTAssertEqual(log.map(\.trailers), [[:], [:], [:]], "a commit another git made has no trailers History trusts")
        let tooFar = await problem { _ = try await store.log(limit: 4) }
        XCTAssertNotNil(tooFar, "the fourth is the one that isn't there")
        let head = await store.head
        XCTAssertEqual(head, merge)
        XCTAssertNotEqual(first, merge)
    }

    /// Security review 5: one commit, and one restore, has a budget of bytes, checked before anything is written.
    func testACommitAndARestoreHaveATotalByteBudget() async throws {
        let store = try await store()
        let kilobyte = String(repeating: "k", count: 1000)
        for name in ["a", "b", "c"] { try write(kilobyte + name, "parts/\(name).bin") }
        let empty = objects()
        let over = await problem { _ = try await store.commit(message: "Three files", totalLimit: 2500) }
        XCTAssertEqual(over?.contains("at most"), true, over ?? "committed")
        XCTAssertEqual(objects(), empty, "not one object was written")
        let none = await store.head
        XCTAssertNil(none)
        let made = try await store.commit(message: "Three files", totalLimit: 3003)
        let first = try XCTUnwrap(made.id)

        // One 1000-byte blob under five names: kilobytes in history, five thousand bytes on disk.
        let blob = try plant("blob", Data(kilobyte.utf8))
        let five = try plantCommit(tree: try plantTree([("40000", "parts", try plantTree(["v", "w", "x", "y", "z"].map { ("100644", "\($0).bin", blob) }))]), parents: [first])
        let before = snapshot(work)
        let tooMuch = await problem { _ = try await store.restore(five, totalLimit: 4999) }
        XCTAssertEqual(tooMuch?.contains("more than"), true, tooMuch ?? "restored")
        XCTAssertEqual(snapshot(work), before, "nothing was written or removed")
        try await store.restore(five, totalLimit: 5000)
        XCTAssertEqual(contents(of: work.appendingPathComponent("parts")), ["v.bin", "w.bin", "x.bin", "y.bin", "z.bin"])
    }

    /// Security review 6: the Mac's disk reads `ERROR.TXT` and `error.txt` as one file, so the store does too.
    func testExceptionsAndPlacesAreMatchedTheWayTheDiskComparesNames() async throws {
        let paths = GitStore.Paths(roots: ["parts", "layout.json"], except: { $0 == "parts/clock/error.txt" || $0.hasPrefix("parts/caf\u{E9}/") })
        let store = try await store(paths)
        try write("view", "parts/clock/view.js")
        try write("the log", "parts/clock/ERROR.TXT")
        // Stored on disk decomposed or not, as the disk likes: the exception is asked composed.
        try write("mine", "parts/cafe\u{301}/notes.txt")
        let first = try await commit(store, "Clock")
        let changes = try await store.changes(of: first)
        XCTAssertEqual(changes.added, ["parts/clock/view.js"], "neither spelling of an excepted path is recorded")

        // A commit that holds the excepted files under other letters does not overwrite them.
        let blob = try plant("blob", Data("planted".utf8))
        for name in ["ERROR.TXT", "Error.txt", "error.txt"] {
            let tree = try plantTree([("40000", "parts", try plantTree([
                ("40000", "clock", try plantTree([("100644", name, blob), ("100644", "view.js", blob)])),
                ("40000", "CAFE\u{301}", try plantTree([("100644", "notes.txt", blob)])),
            ]))])
            try await store.restore(try plantCommit(tree: tree, parents: [first]))
            XCTAssertEqual(text("parts/clock/view.js"), "planted", name)
            XCTAssertEqual(text("parts/clock/error.txt"), "the log", "\(name) was written over the excepted file")
            XCTAssertEqual(text("parts/caf\u{E9}/notes.txt"), "mine", name)
            XCTAssertEqual(contents(of: work.appendingPathComponent("parts/clock")).count, 2, name)
        }

        // A kept place in other letters is not that place, and on this disk would be written into it: refused.
        let before = snapshot(work)
        for name in ["PARTS", "Layout.JSON"] {
            let tree = try plantTree([(name == "PARTS" ? "40000" : "100644", name, name == "PARTS" ? try plantTree([("100644", "view.js", blob)]) : blob)])
            let refused = await problem { _ = try await store.restore(try self.plantCommit(tree: tree, parents: [first])) }
            XCTAssertEqual(refused?.contains("another way"), true, "\(name): \(refused ?? "restored")")
            XCTAssertEqual(snapshot(work), before, name)
        }
    }

    /// Security review 8: a folder that can't be listed to its end stops a commit and a restore; neither takes a
    /// short list for the whole one.
    func testAFolderOverTheFileLimitStopsACommitAndARestoreWhole() async throws {
        let roomy = try await store()
        try write("view", "parts/clock/view.js")
        let first = try await commit(roomy, "Clock")
        for index in 0..<25 { try write("x", "parts/many/\(index).js") }
        let before = snapshot(work)

        let tight = try await store(fileLimit: 20)
        let noCommit = await problem { _ = try await tight.commit(message: "Too many") }
        XCTAssertEqual(noCommit?.contains("more than 20"), true, noCommit ?? "committed")
        let head = await tight.head
        XCTAssertEqual(head, first, "not recorded with the files it didn't see as gone")
        let noRestore = await problem { _ = try await tight.restore(first) }
        XCTAssertEqual(noRestore?.contains("more than 20"), true, noRestore ?? "restored")
        XCTAssertEqual(snapshot(work), before, "not pruned in part")

        // Twenty files and folders is the limit for one commit, not only for one folder.
        try remove("parts/many")
        for index in 0..<10 { try write("x", "parts/a/\(index).js") }
        for index in 0..<10 { try write("x", "parts/b/\(index).js") }
        let stillTooMany = await problem { _ = try await tight.commit(message: "Too many in all") }
        XCTAssertEqual(stillTooMany?.contains("at most 20"), true, stillTooMany ?? "committed")
        // The store with room takes it, and puts it back.
        let second = try await commit(roomy, "Many")
        try await roomy.restore(first)
        XCTAssertFalse(exists("parts/a"))
        try await roomy.restore(second)
        XCTAssertEqual(contents(of: work.appendingPathComponent("parts/b")).count, 10)
    }

    /// Code review 9: a commit names the places it kept, and a restore manages only those. A store that keeps fewer
    /// places (an older build, say) can't make a later restore empty the others.
    func testARestoreOnlyManagesThePlacesItsCommitKept() async throws {
        let wide = try await store(GitStore.Paths(roots: ["parts", "layouts"]))
        try write("view", "parts/clock/view.js")
        try write("{}", "layouts/mine.json")
        let first = try await commit(wide, "Both")

        let narrow = try await store(GitStore.Paths(roots: ["parts"]))
        try write("view 2", "parts/clock/view.js")
        let second = try await commit(narrow, "Parts only")
        XCTAssertTrue(String(decoding: try object(second).body, as: UTF8.self).hasSuffix("\nCoral-Roots: parts\n"))
        let changes = try await wide.changes(of: second)
        XCTAssertEqual(changes, GitStore.Changes(added: [], modified: ["parts/clock/view.js"], deleted: []),
                       "a place the commit didn't keep is not a place it emptied")

        // The live layouts folder has moved on since; restoring the narrow commit leaves it alone.
        try write("{\"new\":1}", "layouts/mine.json")
        try write("{}", "layouts/other.json")
        try write("view 3", "parts/clock/view.js")
        let left = try await wide.restore(second)
        XCTAssertEqual(left, [])
        XCTAssertEqual(text("parts/clock/view.js"), "view 2")
        XCTAssertEqual(text("layouts/mine.json"), "{\"new\":1}")
        XCTAssertEqual(text("layouts/other.json"), "{}")
        // A commit that kept both manages both.
        try await wide.restore(first)
        XCTAssertEqual(text("layouts/mine.json"), "{}")
        XCTAssertFalse(exists("layouts/other.json"))
        XCTAssertEqual(text("parts/clock/view.js"), "view")
    }

    /// Code review 10: what would stop a restore half way is found before its first change.
    func testAConflictStopsARestoreBeforeAnythingChanges() async throws {
        let paths = GitStore.Paths(roots: ["parts", "layout.json"], except: { $0.hasSuffix("/keep.txt") })
        let store = try await store(paths)
        try write("view", "parts/clock/view.js")
        try write("a", "parts/meter/a.js")
        try write("{}", "layout.json")
        let first = try await commit(store, "Clock")

        try write("extra", "parts/extra.js")
        try write("changed", "parts/meter/a.js")
        // Where the commit has the folder parts/clock: things history never held, which a commit would have skipped.
        let inTheWay: [(String, () throws -> Void)] = [
            ("a file too large for history", { try self.write(String(repeating: "x", count: 5000), "parts/clock") }),
            ("a pipe", { XCTAssertEqual(mkfifo(self.work.appendingPathComponent("parts/clock").path, 0o600), 0) }),
            ("a file with a second name", {
                try self.write("twin", "twin", in: self.outside)
                XCTAssertEqual(Darwin.link(self.outside.appendingPathComponent("twin").path, self.work.appendingPathComponent("parts/clock").path), 0)
            }),
        ]
        for (what, plant) in inTheWay {
            try remove("parts/clock")
            try plant()
            let before = snapshot(work)
            let refused = await problem { _ = try await store.restore(first, sizeLimit: 4096) }
            XCTAssertEqual(refused?.contains("parts/clock is in the way"), true, "\(what): \(refused ?? "restored")")
            XCTAssertEqual(snapshot(work), before, "\(what): the extra file is still there and the changed one still changed")
        }
        // A link there is not in the way: it is taken away, never followed.
        try remove("parts/clock")
        try link("parts/clock", to: outside)
        try await store.restore(first, sizeLimit: 4096)
        XCTAssertEqual(text("parts/clock/view.js"), "view")
        XCTAssertFalse(exists("parts/extra.js"))
        XCTAssertFalse(exists("view.js", in: outside))

        // Where the commit has the file layout.json: a folder that would not end up empty.
        try write("extra", "parts/extra.js")
        let kept: [(String, () throws -> Void)] = [
            ("a path the store leaves alone", { try self.write("keep", "layout.json/keep.txt") }),
            ("a link", { try self.link("layout.json/link", to: self.outside) }),
            ("a half-written file", { try self.write("half", "layout.json/sub/.coral-1.tmp") }),
        ]
        for (what, plant) in kept {
            try remove("layout.json")
            try plant()
            try write("x", "layout.json/plain.txt")
            let before = snapshot(work)
            let refused = await problem { _ = try await store.restore(first) }
            XCTAssertEqual(refused?.contains("is in the way"), true, "\(what): \(refused ?? "restored")")
            XCTAssertEqual(snapshot(work), before, what)
        }
        try remove("layout.json")
        try write("x", "layout.json/plain.txt")
        try await store.restore(first)
        XCTAssertEqual(text("layout.json"), "{}")
    }

    /// Code review 11: a restore takes away what a commit would have recorded, and nothing else.
    func testRestoreLeavesHalfWrittenFilesAndFoldersThatWereAlreadyEmpty() async throws {
        let store = try await store()
        try write("view", "parts/clock/view.js")
        let first = try await commit(store, "Clock")
        try write("half", "parts/clock/.coral-7F.tmp")
        try FileManager.default.createDirectory(at: work.appendingPathComponent("parts/empty/inside"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: work.appendingPathComponent("layouts"), withIntermediateDirectories: true)
        try write("extra", "parts/gone/deep/extra.js")
        try write("extra", "parts/half/extra.js")
        try FileManager.default.createDirectory(at: work.appendingPathComponent("parts/half/empty"), withIntermediateDirectories: true)

        let left = try await store.restore(first)
        XCTAssertEqual(left, [])
        XCTAssertEqual(text("parts/clock/.coral-7F.tmp"), "half")
        XCTAssertTrue(exists("parts/empty/inside"), "empty before, so not history's to take")
        XCTAssertTrue(exists("layouts"))
        XCTAssertFalse(exists("parts/gone"), "emptied by the restore, so gone with its files")
        XCTAssertEqual(contents(of: work.appendingPathComponent("parts/half")), ["empty"])
    }

    /// Code review 12: a file put back keeps the permissions of the plain file it replaces.
    func testRestoreKeepsTheModeOfTheFileItReplaces() async throws {
        let store = try await store()
        try write("#!/bin/sh\n", "parts/clock/run.sh")
        try write("shared", "parts/clock/shared.js")
        try write("gone later", "parts/clock/new.js")
        XCTAssertEqual(chmod(work.appendingPathComponent("parts/clock/run.sh").path, 0o755), 0)
        XCTAssertEqual(chmod(work.appendingPathComponent("parts/clock/shared.js").path, 0o644), 0)
        let first = try await commit(store, "Clock")
        try write("#!/bin/sh\necho 2\n", "parts/clock/run.sh")
        try write("shared 2", "parts/clock/shared.js")
        try remove("parts/clock/new.js")
        XCTAssertEqual(mode("parts/clock/run.sh"), 0o755)
        _ = try await commit(store, "Clock 2")

        try await store.restore(first)
        XCTAssertEqual(text("parts/clock/run.sh"), "#!/bin/sh\n")
        XCTAssertEqual(mode("parts/clock/run.sh"), 0o755, "still executable")
        XCTAssertEqual(mode("parts/clock/shared.js"), 0o644)
        XCTAssertEqual(mode("parts/clock/new.js"), 0o600, "a file that wasn't there is the person's alone")
    }

    /// Code review 13: a file that can't be read is not a file that is gone.
    func testAFileThatCanNotBeReadStopsTheCommit() async throws {
        let store = try await store()
        try write("a", "parts/clock/a.js")
        try write("b", "parts/clock/b.js")
        try write("c", "parts/meter/c.js")
        let first = try await commit(store, "Clock")

        try write("a 2", "parts/clock/a.js")
        let file = work.appendingPathComponent("parts/clock/b.js").path, folder = work.appendingPathComponent("parts/meter").path
        addTeardownBlock {
            chmod(file, 0o644)
            chmod(folder, 0o755)
        }
        XCTAssertEqual(chmod(file, 0), 0)
        let noFile = await problem { _ = try await store.commit(message: "A changed") }
        XCTAssertEqual(noFile?.contains("parts/clock/b.js can't be read"), true, noFile ?? "committed")
        XCTAssertEqual(chmod(file, 0o644), 0)
        XCTAssertEqual(chmod(folder, 0), 0)
        let noFolder = await problem { _ = try await store.commit(message: "A changed") }
        XCTAssertEqual(noFolder?.contains("parts/meter can't be read"), true, noFolder ?? "committed")
        let head = await store.head
        XCTAssertEqual(head, first, "nothing was committed either time")

        XCTAssertEqual(chmod(folder, 0o755), 0)
        let second = try await commit(store, "A changed")
        let changes = try await store.changes(of: second)
        XCTAssertEqual(changes, GitStore.Changes(added: [], modified: ["parts/clock/a.js"], deleted: []))
    }

    /// Code review 14: only the block Coral writes under a message is read as trailers.
    func testNothingInAMessageIsReadAsATrailer() async throws {
        let store = try await store()
        var count = 0
        func next(_ message: String, _ trailers: [String: String] = [:]) async throws -> GitStore.Entry {
            count += 1
            try write("\(count)", "layout.json")
            let id = try await commit(store, message, trailers: trailers)
            let log = try await store.log(limit: 1)
            XCTAssertEqual(log.first?.id, id)
            return try XCTUnwrap(log.first)
        }
        let posing = try await next("Fix the clock\n\nWho: mallory\nSource: evil")
        XCTAssertEqual(posing.trailers, [:])
        XCTAssertEqual(posing.subject, "Fix the clock")
        let beside = try await next("Fix the clock\n\nWho: mallory\nSource: evil", ["Who": "you"])
        XCTAssertEqual(beside.trailers, ["Who": "you"])
        let asCorals = try await next("Fix\n\nWho: mallory\n\(rootsLine)\n\n")
        XCTAssertEqual(asCorals.trailers, [:])
        let inAValue = try await next("Fix", ["Who": "you\n\nSource: evil\r\n\(rootsLine)", "Note": ""])
        XCTAssertEqual(inAValue.trailers, ["Who": "you  Source: evil  \(rootsLine)", "Note": ""], "a value is one line, whatever it held")
        for key in ["Coral-Roots", "coral-roots", "Coral-Anything", "Who:", "Wh o", ""] {
            let refused = await problem { _ = try await store.commit(message: "Fix", trailers: [key: "x"]) }
            XCTAssertNotNil(refused, key)
        }
        // A commit another git made: its last paragraph is its own business.
        let head = await store.head
        let foreign = try plantCommit(tree: try plantTree([("100644", "layout.json", try plant("blob", Data("x".utf8)))]),
                                      parents: [try XCTUnwrap(head)], message: "Theirs\n\nWho: mallory\nSigned-off-by: Mallory\n")
        try write(foreign + "\n", "refs/heads/main", in: git)
        let log = try await store.log(limit: 1)
        XCTAssertEqual(log.first?.subject, "Theirs")
        XCTAssertEqual(log.first?.trailers, [:])
    }

    /// Hardening 17: the store is an actor. Called from the main actor, as here, its reading and hashing still runs
    /// somewhere else.
    func testItsWorkNeverRunsOnTheMainThread() async throws {
        final class Seen: @unchecked Sendable {
            private let lock = NSLock()
            private var onMain = 0, calls = 0
            func note() {
                lock.lock()
                calls += 1
                if Thread.isMainThread { onMain += 1 }
                lock.unlock()
            }
            var counts: (calls: Int, onMain: Int) {
                lock.lock()
                defer { lock.unlock() }
                return (calls, onMain)
            }
        }
        XCTAssertTrue(Thread.isMainThread, "the test itself is on the main actor")
        let seen = Seen()
        let store = try await store(GitStore.Paths(roots: ["parts"], except: { _ in
            seen.note()
            return false
        }))
        try write("view", "parts/clock/view.js")
        let first = try await commit(store, "Clock")
        try write("view 2", "parts/clock/view.js")
        try await store.restore(first)
        _ = try await store.log()
        // And from a task of its own.
        let second = try await Task.detached { try await store.commit(message: "Again").id }.value
        XCTAssertNil(second, "the restore put the first commit's bytes back")
        XCTAssertGreaterThan(seen.counts.calls, 4)
        XCTAssertEqual(seen.counts.onMain, 0)
    }
}

// MARK: One folder at a time (V1.2)

extension GitStoreTests {
    /// `files(under:at:)` reads one folder of one commit: only that subtree, a link inside it left out and never
    /// followed, a file over the size cap left out, and the total cap a problem.
    func testFilesUnderAFolderReadOnlyThatFolder() async throws {
        let store = try await store()
        try write("view", "parts/clock/view.js")
        try write("deep", "parts/clock/lib/deep.js")
        try write("other", "parts/meter/a.js")
        let first = try await commit(store, "Clock")
        try write("view 2", "parts/clock/view.js")
        _ = try await commit(store, "Clock changed")

        let files = try await store.files(under: "parts/clock", at: first)
        XCTAssertEqual(files.mapValues { String(decoding: $0, as: UTF8.self) }, ["view.js": "view", "lib/deep.js": "deep"])
        let none = try await store.files(under: "parts/gone", at: first)
        XCTAssertEqual(none, [:])
        let over = await problem { _ = try await store.files(under: "parts/clock", at: first, totalLimit: 5) }
        XCTAssertNotNil(over, "past the total cap is a problem, never a shorter list")
        let climbs = await problem { _ = try await store.files(under: "../parts", at: first) }
        XCTAssertNotNil(climbs)

        try write("victim", "victim.txt", in: outside)
        let target = try plant("blob", Data(outside.appendingPathComponent("victim.txt").path.utf8))
        let blob = try plant("blob", Data("planted".utf8))
        let big = try plant("blob", Data(count: 5000))
        let clock = try plantTree([("120000", "link.js", target), ("100644", "view.js", blob), ("100644", "big.js", big)])
        let planted = try plantCommit(tree: try plantTree([("40000", "parts", try plantTree([("40000", "clock", clock)]))]))
        let found = try await store.files(under: "parts/clock", at: planted, sizeLimit: 4096)
        XCTAssertEqual(found.mapValues { String(decoding: $0, as: UTF8.self) }, ["view.js": "planted"], "no link, nothing too large")
        let size = await store.fileSize("parts/clock/big.js", at: planted)
        XCTAssertEqual(size, 5000)
    }

    /// `restore(_:under:)` puts one folder back as a commit had it and touches nothing else; a link inside is taken
    /// away, never written through; a conflict refuses with nothing removed; the size cap holds.
    func testRestoreUnderAFolderChangesOnlyThatFolder() async throws {
        let store = try await store()
        try write("view", "parts/clock/view.js")
        try write("lib", "parts/clock/lib/a.js")
        try write("meter", "parts/meter/a.js")
        try write("{}", "layout.json")
        let first = try await commit(store, "First")

        try write("view 2", "parts/clock/view.js")
        try write("new", "parts/clock/new.js")
        try remove("parts/clock/lib/a.js")
        try write("meter 2", "parts/meter/a.js")
        try write(#"{"a":1}"#, "layout.json")
        try await store.restore(first, under: ["parts/clock", "parts/clock.previous"])
        XCTAssertEqual(text("parts/clock/view.js"), "view")
        XCTAssertEqual(text("parts/clock/lib/a.js"), "lib")
        XCTAssertFalse(exists("parts/clock/new.js"))
        XCTAssertEqual(text("parts/meter/a.js"), "meter 2", "outside the folder stays")
        XCTAssertEqual(text("layout.json"), #"{"a":1}"#)

        try write("victim", "victim.txt", in: outside)
        try remove("parts/clock/view.js")
        try link("parts/clock/view.js", to: outside.appendingPathComponent("victim.txt"))
        try await store.restore(first, under: ["parts/clock"])
        XCTAssertFalse(isLink("parts/clock/view.js"))
        XCTAssertEqual(text("parts/clock/view.js"), "view")
        XCTAssertEqual(text("victim.txt", in: outside), "victim", "never written through the link")

        try write("extra", "parts/clock/extra.js")
        try remove("parts/clock/lib")
        XCTAssertEqual(mkfifo(work.appendingPathComponent("parts/clock/lib").path, 0o600), 0)
        let before = snapshot(work)
        let refused = await problem { _ = try await store.restore(first, under: ["parts/clock"]) }
        XCTAssertEqual(refused?.contains("is in the way"), true, refused ?? "restored")
        XCTAssertEqual(snapshot(work), before, "a conflict refuses with nothing removed")
        try remove("parts/clock/lib")

        try write(String(repeating: "x", count: 5000), "parts/clock/big.js")
        let large = try await commit(store, "Big")
        try remove("parts/clock/big.js")
        let tooLarge = await problem { _ = try await store.restore(large, under: ["parts/clock"], sizeLimit: 4096) }
        XCTAssertNotNil(tooLarge)
        XCTAssertFalse(exists("parts/clock/big.js"))

        // Something bad elsewhere in the commit doesn't refuse one folder's restore: only its own folder is read.
        try write("victim", "victim.txt", in: outside)
        let target = try plant("blob", Data(outside.appendingPathComponent("victim.txt").path.utf8))
        let good = try plant("blob", Data("good".utf8))
        let planted = try plantCommit(tree: try plantTree([("40000", "parts", try plantTree([
            ("40000", "clock", try plantTree([("100644", "view.js", good)])),
            ("40000", "meter", try plantTree([("120000", "link.js", target)])),
            ("100644", "big.js", try plant("blob", Data(count: 5000))),
        ]))]))
        try await store.restore(planted, under: ["parts/clock"], sizeLimit: 4096)
        XCTAssertEqual(text("parts/clock/view.js"), "good")
        XCTAssertEqual(text("parts/meter/a.js"), "meter 2", "nothing outside the folder")
        let id = try await store.folderID("parts/clock", at: planted)
        let same = try await store.folderID("parts/clock", at: try plantCommit(tree: try plantTree([("40000", "parts", try plantTree([
            ("40000", "clock", try plantTree([("100644", "view.js", good)]))]))])))
        XCTAssertNotNil(id)
        XCTAssertEqual(id, same, "the same files, the same folder id")
        let none = try await store.folderID("parts/gone", at: planted)
        XCTAssertNil(none)

        for bad in ["outside", "parts", "../parts/clock", "nowhere/clock"] {
            let refusal = await problem { _ = try await store.restore(first, under: [bad]) }
            XCTAssertNotNil(refusal, bad)
        }
    }
}
