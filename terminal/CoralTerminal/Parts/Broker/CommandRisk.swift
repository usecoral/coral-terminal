import CoralParts
import Foundation

/// How the card shows a command (the user, 2026-11-14): `quiet` for a local read of git the broker can run with the
/// repo's own code-running settings turned off; `amber` ("runs with your login") for everything else: `gh`, git's
/// network commands, `curl`, and any command Coral doesn't know. Amber is the default. Either way the command needs
/// the person's yes; the class only changes the card's line.
enum CommandRisk: String, Sendable, Equatable {
    case quiet, amber

    /// git's subcommands that only read the repo on this Mac.
    static let quietGit: Set<String> = ["status", "log", "diff", "show", "rev-parse", "blame", "branch"]

    /// Options that would let a "read" write a file, run a program, reach another repo or read another folder.
    static let unsafeOptions = ["-c", "-C", "--output", "--ext-diff", "--textconv", "--exec-path", "--git-dir", "--work-tree",
                                "--namespace", "--upload-pack", "--receive-pack", "--config-env", "--open-files-in-pager",
                                "--paginate", "--super-prefix",
                                // Read a file that may be anywhere, not the repo: `diff --no-index a b`, `blame --contents`.
                                "--no-index", "--contents", "--orderfile", "-O", "--ignore-revs-file", "--stdin",
                                "--pathspec-from-file", "--exclude-from", "--file", "--output-directory",
                                // Run a git inside a submodule, with the submodule's own config.
                                "--submodule", "--ignore-submodules"]

    static func of(_ run: PartPowers.Run) -> CommandRisk {
        guard run.mode == .once, run.place == .background, run.stdin == nil else { return .amber }
        let words = run.argv.elements.map { element -> String? in if case .fixed(let word) = element { word } else { nil } }
        // `git <subcommand> …`, the subcommand fixed and right after the program (no global option before it).
        guard words.count >= 2, words[0] == "git", let sub = words[1], quietGit.contains(sub) else { return .amber }
        // `branch` only to list; `-d`, `-m` and the rest change the repo.
        if sub == "branch", !words.dropFirst(2).contains("--list") { return .amber }
        if sub == "branch", words.dropFirst(2).contains(where: { $0 != nil && $0 != "--list" && $0!.hasPrefix("-") }) { return .amber }
        for case let word? in words.dropFirst(2) {
            if word.hasPrefix("-") {
                let name = word.split(separator: "=", maxSplits: 1).first.map(String.init) ?? word
                // Git takes a long option cut short (`--ignore-submod`).
                if unsafeOptions.contains(where: { $0 == name || (name.count > 2 && name.hasPrefix("--") && $0.hasPrefix(name)) }) {
                    return .amber
                }
                // A short option with its value glued on (`-Ofile`).
                if !word.hasPrefix("--"), word.count > 2, word.hasPrefix("-O") { return .amber }
            } else if word.hasPrefix("/") || word.hasPrefix("~") || word.split(separator: "/").contains("..") {
                // A fixed path out of the work tree.
                return .amber
            }
        }
        // Slots: a path is held to the project by the broker; text could be any path or a revision, so no text.
        for slot in run.argv.slots {
            if case .text = slot.kind { return .amber }
        }
        return .quiet
    }

    /// Whether a quiet read can print what files hold, not only their names and counts (O1.6b): `blame`, `diff` and
    /// `show` unless asked for names or counts only, `log` with a patch. The file rules keep `.env` and keys from a mod,
    /// but git can print them from history, so the card says so (`ModConsentText.showsFiles`).
    static func showsContents(_ run: PartPowers.Run) -> Bool {
        let words = run.argv.elements.map { element -> String? in if case .fixed(let word) = element { word } else { nil } }
        guard words.count >= 2, words[0] == "git", let sub = words[1] else { return false }
        let options = words.dropFirst(2).compactMap { $0 }.filter { $0.hasPrefix("-") }
        func named(_ word: String) -> String { word.split(separator: "=", maxSplits: 1).first.map(String.init) ?? word }
        let patch = options.contains { word in
            let name = named(word)
            if patchOptions.contains(name) || patchPrefixes.contains(where: { name.hasPrefix($0) }) { return true }
            // Short options run together (`-pn`): any patch letter among them.
            return !word.hasPrefix("--") && word.count > 1 && word.dropFirst().contains { "puUWLm".contains($0) }
        }
        switch sub {
        case "blame": return true
        case "diff", "show":
            if patch { return true }
            // `show HEAD:.env` prints the file whatever else it is asked.
            if sub == "show", words.dropFirst(2).contains(where: { $0.map { !$0.hasPrefix("-") && $0.contains(":") } ?? false }) { return true }
            return !options.contains { word in namesOnly.contains(named(word)) || named(word).hasPrefix("--dirstat") }
        case "log": return patch
        default: return false
        }
    }

    /// Options that make `log`, `diff` or `show` print a patch.
    static let patchOptions: Set<String> = ["-p", "-u", "--patch", "--patch-with-stat", "--patch-with-raw", "--cc", "-c",
                                            "--remerge-diff", "--dd", "--diff-merges", "-m", "--word-diff", "--color-words",
                                            "--function-context", "-W", "--unified", "-L", "--line-prefix"]
    static let patchPrefixes = ["-U", "-L", "--unified", "--word-diff", "--diff-merges", "--color-words"]
    /// Options that make `diff` or `show` print names or counts only.
    static let namesOnly: Set<String> = ["--stat", "--shortstat", "--numstat", "--name-only", "--name-status", "--summary",
                                         "-s", "--no-patch", "--quiet", "--raw", "--compact-summary"]

    /// git's own settings that run code or reach out, turned off on the command line for a quiet read (the command
    /// line wins over the repo's `.git/config`): the fsmonitor hook, pagers, external diff and textconv drivers,
    /// signature programs, hooks, every transport (each by name too, since the config can allow one by name and git
    /// before 2.44 ignores `GIT_NO_LAZY_FETCH`), credential helpers, and a submodule's own diff.
    static let quietGitOptions = [
        "-c", "core.fsmonitor=false", "-c", "core.pager=cat", "-c", "pager.log=false", "-c", "pager.diff=false",
        "-c", "pager.show=false", "-c", "pager.blame=false", "-c", "pager.branch=false", "-c", "pager.status=false",
        "-c", "diff.external=", "-c", "core.hooksPath=/dev/null", "-c", "protocol.allow=never",
        "-c", "core.sshCommand=/usr/bin/false", "-c", "credential.helper=", "-c", "core.askPass=/usr/bin/false",
        "-c", "gpg.program=/usr/bin/false", "-c", "gpg.ssh.program=/usr/bin/false", "-c", "gpg.x509.program=/usr/bin/false",
        "-c", "log.showSignature=false", "-c", "core.untrackedCache=false", "-c", "submodule.recurse=false",
        "-c", "status.submoduleSummary=false", "-c", "diff.submodule=short",
    ] + ["file", "git", "ssh", "http", "https", "ext", "fd"].flatMap { ["-c", "protocol.\($0).allow=never"] }

    /// After the subcommand: no external diff and no textconv driver, for the ones that show content. For the ones that
    /// read the work tree, no look at a submodule's files: git makes it with a run inside the submodule, whose own
    /// config names filters none of these options reach. A submodule at another commit still shows.
    static func quietSubcommandOptions(_ sub: String) -> [String] {
        switch sub {
        case "diff": ["--no-ext-diff", "--no-textconv", "--ignore-submodules=dirty"]
        case "log", "show": ["--no-ext-diff", "--no-textconv"]
        case "status": ["--ignore-submodules=dirty"]
        case "blame": ["--no-textconv"]
        default: []
        }
    }

    /// The environment of a quiet read: no system config, no lazy fetch from a partial clone, no optional locks.
    static let quietGitEnvironment = [
        "GIT_CONFIG_NOSYSTEM": "1", "GIT_NO_LAZY_FETCH": "1", "GIT_OPTIONAL_LOCKS": "0", "GIT_PAGER": "cat", "PAGER": "cat",
        "GIT_EXTERNAL_DIFF": "", "GIT_ASKPASS": "/usr/bin/false", "GIT_SSH_COMMAND": "/usr/bin/false", "GIT_PROTOCOL_FROM_USER": "0",
    ]

    /// `argv` (program first, filled) with the quiet options in place: after the program and after the subcommand.
    /// `drivers`: the filter and diff drivers the repo's effective config names (`drivers(inConfig:)`), each turned
    /// off too, since git runs a filter's `clean` on `status` and `diff` for a file whose stat changed and no option
    /// turns filters off as a whole.
    static func hardened(_ argv: [String], drivers: Drivers = Drivers()) -> [String] {
        guard argv.count >= 2 else { return argv }
        return [argv[0]] + quietGitOptions + driverOptions(drivers) + [argv[1]] + quietSubcommandOptions(argv[1]) + argv.dropFirst(2)
    }

    /// `-c` options that turn off each named filter and diff driver.
    static func driverOptions(_ drivers: Drivers) -> [String] {
        var off: [String] = []
        for name in drivers.filters.sorted() {
            for key in ["clean", "smudge", "process"] { off += ["-c", "filter.\(name).\(key)="] }
            off += ["-c", "filter.\(name).required=false"]
        }
        for name in drivers.diffs.sorted() {
            off += ["-c", "diff.\(name).textconv=", "-c", "diff.\(name).command="]
        }
        return off
    }

    struct Drivers: Equatable, Sendable {
        var filters: Set<String> = []
        var diffs: Set<String> = []
    }

    /// What `git config --list --null --show-scope --includes` says (each entry `scope\0key\nvalue\0`), for a quiet
    /// read. `.repoOwn` when the repo's own config (scope `local` or `worktree`) names a filter or diff driver, an
    /// include or `core.worktree`: then the repo decides what runs, and the read is refused, never run as quiet. The
    /// person's own drivers (`global`; git-lfs's filter is common) come back to be turned off by name. Nil when the
    /// listing can't be read, or a name can't be written back as a `-c` key.
    enum Config: Equatable {
        case drivers(Drivers)
        case repoOwn(String)
    }

    /// `ownLFS`: git-lfs's filter in the repo's own config (`git lfs install --local`) comes back to be turned off too, for
    /// a caller that knows its files without it (`GitChanges.CheckedOut`).
    static func config(_ output: Data, ownLFS: Bool = false) -> Config? {
        var found = Drivers()
        let parts = output.split(separator: 0, omittingEmptySubsequences: false)
        guard parts.count % 2 == 1, parts.last?.isEmpty != false else { return nil }
        var index = 0
        while index + 1 < parts.count {
            let scope = String(decoding: parts[index], as: UTF8.self)
            let text = String(decoding: parts[index + 1], as: UTF8.self)
            index += 2
            let key = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            let lower = key.lowercased()
            let repoOwn = scope == "local" || scope == "worktree"
            let isDriver = lower.hasPrefix("filter.") || ((lower.hasPrefix("diff.") || lower.hasPrefix("merge.")) && lower.split(separator: ".").count >= 3)
            if repoOwn, isDriver && !(ownLFS && lower.hasPrefix("filter.lfs.") && lower.split(separator: ".").count == 3) || lower.hasPrefix("include.") || lower.hasPrefix("includeif.") || lower == "core.worktree" {
                return .repoOwn(key)
            }
            guard lower.hasPrefix("filter.") || lower.hasPrefix("diff."),
                  let first = key.firstIndex(of: "."), let last = key.lastIndex(of: "."), first < last else { continue }
            let name = String(key[key.index(after: first)..<last])
            let variable = key[key.index(after: last)...].lowercased()
            guard !name.contains("="), !name.unicodeScalars.contains(where: { $0.value < 0x20 }) else { return nil }
            if lower.hasPrefix("filter."), ["clean", "smudge", "process"].contains(variable) { found.filters.insert(name) }
            if lower.hasPrefix("diff."), ["textconv", "command"].contains(variable) { found.diffs.insert(name) }
        }
        return .drivers(found)
    }

    /// Whether `rev-parse --show-toplevel --absolute-git-dir` (two lines) puts the repo at `root` itself: its work tree
    /// is the project, and its git folder is inside it or a linked worktree's (`…/.git/worktrees/<name>`), never a
    /// repo above the project or one a `.git` file points anywhere else.
    static func repoIsProject(_ output: Data, root: String) -> Bool {
        let lines = String(decoding: output, as: UTF8.self).split(separator: "\n").map(String.init)
        guard lines.count == 2, let top = RealPath.of(lines[0]), top == root, let gitDir = RealPath.of(lines[1]) else { return false }
        if RealPath.isInside(gitDir, root) { return true }
        let parts = gitDir.split(separator: "/", omittingEmptySubsequences: true)
        return parts.count >= 3 && parts[parts.count - 2] == "worktrees" && parts[parts.count - 3] == ".git"
    }
}
