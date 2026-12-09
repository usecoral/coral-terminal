import CoralParts
import Foundation

/// P8.2 step 3 (docs/36 §17.3): the push, on the person's yes on the share sheet and never before.
/// With their own `gh` (decided 2026-11-19): Coral holds no GitHub token and hosts nothing.
///
/// - Who: `gh api user`, the login and its id. The commit is signed with GitHub's private address for that account
///   (`<id>+<login>@users.noreply.github.com`), so the person's own email never goes public in a share.
/// - Where: `<login>/coral-<name>`. A repo of that name that isn't a Coral share (no `coral-*` topic) is never
///   touched; one that is gets a new commit on its branch with only the share's paths replaced (`RECIPE.md`,
///   `preview.png`, `mods/`, `layouts/`, `themes/`), its README, LICENSE and history kept.
/// - How: a fresh private folder; the files are copied from the scanned copy and read for keys once more right before
///   the commit; `git push` with `gh auth git-credential` as the only helper for that one command, so nothing is
///   written to the person's git or gh config. The topic goes on as the repo is made, before anything is pushed.
enum SharePush {
    /// What ran: its exit code and what it printed.
    struct Ran: Equatable, Sendable {
        var code: Int32
        var out: String
        var err: String
    }

    /// Runs a program by its full path with these arguments in this folder: the real one is `process`, tests give
    /// their own.
    typealias Run = @Sendable (_ program: String, _ arguments: [String], _ folder: URL?) async -> Ran

    struct Tools: Sendable {
        var gh: String
        var git: String
        var run: Run
        /// Where a repo is pushed and cloned from: GitHub; a local bare repo in tests.
        var remote: @Sendable (_ repo: String) -> String = { "https://github.com/\($0).git" }
    }

    struct Who: Equatable, Sendable {
        var login: String
        var id: Int
        var email: String { "\(id)+\(login)@users.noreply.github.com" }
    }

    enum Place: Equatable, Sendable {
        /// No repo of that name yet.
        case new
        /// A Coral share already, on this branch: updated.
        case share(branch: String)
    }

    /// Why nothing (more) was pushed, in the sheet's words.
    struct Failure: Error, Equatable {
        let words: String
        static let notSignedIn = Failure(words: "gh isn't signed in. Run gh auth login in a terminal, then share again.")
        static func notAShare(_ repo: String) -> Failure {
            Failure(words: "You already have a repo named \(repo) that isn't a Coral share, so Coral left it alone. Rename one of them, then share again.")
        }
    }

    /// The paths a share owns at a repo's root: replaced on an update, everything else kept.
    static let owned = [ShareRepo.recipe, ShareRepo.preview, "mods", "layouts", "themes"]

    // MARK: Who and where

    static func who(_ tools: Tools) async throws(Failure) -> Who {
        let ran = await tools.run(tools.gh, ["api", "user", "--jq", ".login + \" \" + (.id | tostring)"], nil)
        guard ran.code == 0 else { throw .notSignedIn }
        let words = ran.out.split(whereSeparator: \.isWhitespace)
        guard words.count == 2, let id = Int(words[1]), isLogin(String(words[0])) else { throw .notSignedIn }
        return Who(login: String(words[0]), id: id)
    }

    /// A GitHub login's shape: what goes into a URL and an email Coral writes.
    static func isLogin(_ word: String) -> Bool {
        (1...39).contains(word.count) && word.first != "-"
            && word.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    /// Whether `repo` is there, and whether it is a Coral share of this kind (`topic`): a theme's share is never
    /// updated with a mod of the same name.
    static func place(of repo: String, topic: String, _ tools: Tools) async throws(Failure) -> Place {
        let ran = await tools.run(tools.gh, ["api", "repos/\(repo)", "--jq", "(.topics | join(\",\")) + \" \" + .default_branch"], nil)
        if ran.code != 0 {
            if ran.err.contains("Not Found") || ran.out.contains("Not Found") { return .new }
            throw Failure(words: "GitHub didn't answer about \(repo). Nothing was pushed. Try again in a moment.")
        }
        let words = ran.out.trimmingCharacters(in: .newlines).split(separator: " ", omittingEmptySubsequences: false)
        guard words.count == 2 else { throw Failure(words: "GitHub's answer about \(repo) wasn't clear. Nothing was pushed.") }
        let topics = words[0].split(separator: ",").map(String.init)
        guard topics.contains(topic) else { throw .notAShare(repo) }
        let branch = String(words[1])
        guard isBranch(branch) else { throw Failure(words: "\(repo)'s branch has a name Coral won't push to. Nothing was pushed.") }
        return .share(branch: branch)
    }

    static func isBranch(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 100 && !name.hasPrefix("-") && !name.contains("..")
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_./".contains($0)) }
    }

    // MARK: The push

    /// Pushes the scanned copy `draft` as `repo`. Returns the repo's page.
    static func push(_ draft: ShareDraft.Draft, as repo: String, place: Place, who: Who, description: String?,
                     _ tools: Tools) async throws(Failure) -> String {
        // Read once more right before it goes, every byte: nothing written since the sheet showed slips in.
        var again = ShareDraft.Draft(thing: draft.thing, staged: draft.staged)
        ShareDraft.scan(&again)
        guard again.secrets.isEmpty, again.findings.isEmpty, again.files == draft.files, again.digests == draft.digests else {
            throw Failure(words: "The files changed after Coral checked them. Nothing was pushed. Share again to check them anew.")
        }
        guard let work = ShareRepo.privateFolder() else { throw Failure(words: "Coral couldn't make a private folder to push from.") }
        defer { work.discard() }
        let folder = work.url
        let remote = tools.remote(repo)
        let helper = ["-c", "credential.helper=", "-c", "credential.helper=!\(tools.gh) auth git-credential"]
        func git(_ arguments: [String], _ what: String) async throws(Failure) -> Ran {
            let ran = await tools.run(tools.git, ["-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false"] + arguments, folder)
            guard ran.code == 0 else { throw Failure(words: "\(what) failed: \(plain(ran.err.isEmpty ? ran.out : ran.err))") }
            return ran
        }

        let branch: String
        switch place {
        case .new:
            var create = ["repo", "create", repo, "--public"]
            if let description, !description.isEmpty { create += ["--description", description] }
            let made = await tools.run(tools.gh, create, nil)
            guard made.code == 0 else { throw Failure(words: "gh couldn't make \(repo): \(plain(made.err))") }
            // The topic first: a repo of the person's without it is one Coral never touches again.
            let tagged = await tools.run(tools.gh, ["repo", "edit", repo, "--add-topic", draft.thing.topic], nil)
            guard tagged.code == 0 else {
                throw Failure(words: "gh made \(repo) but couldn't add the topic \(draft.thing.topic): \(plain(tagged.err)). Nothing was pushed to it.")
            }
            branch = "main"
            _ = try await git(["init", "-q", "-b", branch], "git init")
        case .share(let name):
            branch = name
            // A share whose first push never landed is still empty: it starts afresh, as a new one does.
            let heads = try await git(helper + ["ls-remote", "--heads", "--", remote, "refs/heads/\(branch)"], "Looking at \(repo)")
            if heads.out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                _ = try await git(["init", "-q", "-b", branch], "git init")
            } else {
                // Into the empty private folder, as it is on GitHub now, without what other repos it names.
                _ = try await git(helper + ["clone", "-q", "--depth", "1", "--no-recurse-submodules", "--branch", branch, "--", remote, "."],
                                  "Getting \(repo)")
                // Files that change what git writes as it commits (line ends, filters, encodings): what goes public
                // would differ from what the sheet showed.
                for name in [".gitattributes", ".lfsconfig", ".gitmodules"] where Self.exists(name, under: folder) {
                    throw Failure(words: "\(repo) has a \(name), which can change files as git commits them, so Coral won't update it. Nothing was pushed.")
                }
                for path in owned { try? FileManager.default.removeItem(at: folder.appendingPathComponent(path)) }
            }
        }
        do {
            for file in draft.files {
                let target = folder.appendingPathComponent(file)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: draft.url.appendingPathComponent(file), to: target)
            }
        } catch {
            throw Failure(words: "Coral couldn't put the files together to push. Nothing was pushed.")
        }
        // Forced: no ignore file of the repo's leaves a file the sheet showed behind.
        _ = try await git(["add", "-A", "-f", "--", "."], "git add")
        let status = try await git(["status", "--porcelain"], "git status")
        // Nothing new since the last share: nothing pushed.
        if status.out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "https://github.com/\(repo)" }
        // GitHub's private address for the account, as author and committer whatever the person's git says.
        let name = who.login, email = who.email
        _ = try await git(["-c", "user.name=\(name)", "-c", "user.email=\(email)", "-c", "author.name=\(name)", "-c", "author.email=\(email)",
                           "-c", "committer.name=\(name)", "-c", "committer.email=\(email)",
                           "commit", "-q", "-m", "Share \(draft.thing.name) from Coral"], "git commit")
        _ = try await git(helper + ["push", "-q", "--", remote, "HEAD:refs/heads/\(branch)"], "git push")
        return "https://github.com/\(repo)"
    }

    /// A file of that name anywhere in the clone but its `.git`.
    private static func exists(_ name: String, under folder: URL) -> Bool {
        let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
        while let url = walker?.nextObject() as? URL {
            if url.lastPathComponent == ".git" { walker?.skipDescendants(); continue }
            if url.lastPathComponent == name { return true }
        }
        return false
    }

    /// Only these in gh's path: git runs its credential helper through a shell.
    static func isPlainPath(_ path: String) -> Bool {
        path.hasPrefix("/") && path.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "/._+-".contains($0)) }
    }

    /// What git reads besides the command line: nothing of the person's own config (an `author.email`, an excludes
    /// file, `submodule.recurse`, an LFS filter), and dates in UTC, so a commit says nothing about where they are.
    static func gitEnvironment(_ base: [String: String]) -> [String: String] {
        var environment = base
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["TZ"] = "UTC"
        return environment
    }

    /// The gallery's line: the recipe's first line that isn't a heading, plain and short.
    static func description(recipe: Data?) -> String? {
        guard let recipe, let text = String(data: recipe, encoding: .utf8) else { return nil }
        let line = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("#") }
        return line.map { PartFinding.plain($0, limit: 140) }
    }

    /// A program's words, one line, bounded: no terminal codes into the sheet.
    private static func plain(_ text: String) -> String {
        PartFinding.plain(text.trimmingCharacters(in: .whitespacesAndNewlines), limit: 300)
    }

    // MARK: Running

    /// Runs the program with these variables and no shell, at most `limit` seconds, keeping at most 64 KB of what
    /// it prints. Waits on the process's own end (no thread held); a child that keeps its output open after the
    /// end or the limit is not waited for past a two-second grace.
    static func process(environment: [String: String], limit: TimeInterval = 180) -> Run {
        { program, arguments, folder in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: program)
            process.arguments = arguments
            process.environment = environment
            process.currentDirectoryURL = folder ?? FileManager.default.homeDirectoryForCurrentUser
            process.standardInput = FileHandle.nullDevice
            let out = Pipe(), err = Pipe()
            process.standardOutput = out
            process.standardError = err
            let run = Running()
            out.fileHandleForReading.readabilityHandler = { run.take($0.availableData, err: false) }
            err.fileHandleForReading.readabilityHandler = { run.take($0.availableData, err: true) }
            return await withCheckedContinuation { (done: CheckedContinuation<Ran, Never>) in
                run.done = { ran in
                    out.fileHandleForReading.readabilityHandler = nil
                    err.fileHandleForReading.readabilityHandler = nil
                    done.resume(returning: ran)
                }
                process.terminationHandler = { finished in
                    run.ended(finished.terminationStatus)
                    DispatchQueue.global().asyncAfter(deadline: .now() + 2) { run.finish() }
                }
                do { try process.run() } catch {
                    run.fail("couldn't start \(program)")
                    return
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + limit) {
                    guard process.isRunning else { return }
                    run.timedOut(limit)
                    process.terminate()
                }
            }
        }
    }

    /// One run's output and end, from the pipes' and the process's own queues.
    private final class Running: @unchecked Sendable {
        private let lock = NSLock()
        private var out = Data(), err = Data()
        private var outClosed = false, errClosed = false
        private var status: Int32?
        private var timeout: TimeInterval?
        private var sent = false
        var done: (Ran) -> Void = { _ in }
        static let cap = 64 * 1024

        func take(_ data: Data, err isErr: Bool) {
            lock.lock()
            if data.isEmpty {
                if isErr { errClosed = true } else { outClosed = true }
            } else if isErr {
                if err.count < Self.cap { err.append(data.prefix(Self.cap - err.count)) }
            } else if out.count < Self.cap {
                out.append(data.prefix(Self.cap - out.count))
            }
            let ready = status != nil && outClosed && errClosed
            lock.unlock()
            if ready { finish() }
        }

        func ended(_ code: Int32) {
            lock.lock()
            status = code
            let ready = outClosed && errClosed
            lock.unlock()
            if ready { finish() }
        }

        func timedOut(_ limit: TimeInterval) { lock.withLock { timeout = limit } }

        func fail(_ words: String) {
            lock.withLock { status = -1; err = Data(words.utf8) }
            finish()
        }

        func finish() {
            lock.lock()
            guard !sent, let status else { lock.unlock(); return }
            sent = true
            let ran = timeout.map { Ran(code: -1, out: "", err: "took longer than \(Int($0)) seconds") }
                ?? Ran(code: status, out: String(decoding: out, as: UTF8.self), err: String(decoding: err, as: UTF8.self))
            lock.unlock()
            done(ran)
        }
    }
}
