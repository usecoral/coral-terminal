import CoralHistory
import CoralKit
import Foundation

/// T2.11 (Figma K2, Home A3): a plain Terminal that cloned a repo, or that sits in one, is offered it as a project,
/// once, on a card under its row. Coral never moves the tab; Open project opens the repo with a Terminal of its own.
struct RepoOffer: Equatable, Sendable {
    let tabID: String
    /// The repo's folder, absolute.
    let folder: String
    /// Its last part: "web-app".
    var name: String { (folder as NSString).lastPathComponent }
    /// True when it appeared under the Terminal's folder between two prompts (a `git clone`), false when the Terminal
    /// is inside it (a `cd`).
    let cloned: Bool
    /// An agent in Home writes in it (`AgentWrites`): Open project moves the agent in, instead of opening a Terminal.
    var agent = false

    /// Whether a repo at `folder` could be one a person works in: under the home folder (not it), with no hidden folder
    /// on the way (`~/.oh-my-zsh`, `~/.config/nvim` are repos too). Homebrew's and other tools' repos are never offered.
    /// Neither is anything in the folders macOS guards (`protected`): Coral never reads them unasked, since that can
    /// put a privacy prompt in its name in front of the person.
    static func plausible(_ folder: String, home: String) -> Bool {
        let base = home.hasSuffix("/") ? home : home + "/"
        guard folder.hasPrefix(base), folder.count > base.count else { return false }
        let parts = folder.dropFirst(base.count).split(separator: "/")
        guard let first = parts.first, !protected.contains(String(first)) else { return false }
        return !parts.contains { $0.hasPrefix(".") }
    }

    /// The home folder's folders that macOS asks about before an app reads them (and Library, which holds iCloud's).
    static let protected: Set<String> = ["Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures"]

    /// Whether a Terminal in `folder` is looked at at all: the home folder (for a clone into it) or a folder a repo
    /// could be offered from. Checked before anything on disk is read.
    static func watched(_ folder: String, home: String) -> Bool {
        folder == home || plausible(folder, home: home)
    }

    /// "You cloned web-app. Open it as a project?" or "This Terminal is in web-app. Open it as a project?"
    var question: String {
        if agent { return "This agent works in \(name). Open it as a project?" }
        return cloned ? "You cloned \(name). Open it as a project?" : "This Terminal is in \(name). Open it as a project?"
    }
}

/// What the disk says about a Terminal's folder. Read off the main thread: a prompt never waits on it.
enum RepoProbe {
    /// The most entries read from a folder when its repos are looked for: past it the folder is skipped.
    static let entryLimit = 2000

    /// Whether `folder` is a repo of its own: it holds a `.git` folder. A worktree's or a submodule's `.git` is a
    /// file and doesn't count, so neither is ever offered.
    static func isRepo(_ folder: String) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: (folder as NSString).appendingPathComponent(".git"),
                                              isDirectory: &isFolder) && isFolder.boolValue
    }

    /// The repo `folder` is in: itself or the nearest folder above it that is one. nil when none is, up to /.
    static func root(of folder: String) -> String? {
        var current = (folder as NSString).standardizingPath
        while current.hasPrefix("/") {
            if isRepo(current) { return current }
            let parent = (current as NSString).deletingLastPathComponent
            if parent == current { return nil }
            current = parent
        }
        return nil
    }

    /// The names of `folder`'s child folders that are repos. Hidden ones and links are left out, and so is any child
    /// `looked` refuses, before anything inside it is read. nil when the folder can't be read or holds more than
    /// `limit` entries (it stops reading there).
    static func childRepos(in folder: String, limit: Int = entryLimit,
                           looked: (String) -> Bool = { _ in true }) -> Set<String>? {
        guard HomeStart.isFolder(folder), let entries = FileManager.default.enumerator(
            at: URL(fileURLWithPath: folder, isDirectory: true), includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles, .skipsPackageDescendants]) else { return nil }
        var names: [String] = []
        var count = 0
        for case let url as URL in entries {
            count += 1
            if count > limit { return nil }
            guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { continue }
            names.append(url.lastPathComponent)
        }
        return Set(names.filter { name in
            let path = (folder as NSString).appendingPathComponent(name)
            return !name.hasPrefix(".") && looked(path) && isRepo(path)
        })
    }

    /// What a prompt in `folder` may offer, best first: the repo it is in, then a repo that appeared under it since the
    /// last prompt in the same folder (`before`). Pure, so it is tested.
    static func candidates(folder: String, root: String?, repos: Set<String>?,
                           before: (folder: String, repos: Set<String>)?) -> [(folder: String, cloned: Bool)] {
        var out: [(folder: String, cloned: Bool)] = []
        if let root { out.append((root, false)) }
        if let repos, let before, before.folder == folder {
            // Two at once (a script that cloned several): the first by name, the others wait for the next prompt.
            for name in repos.subtracting(before.repos).sorted() {
                out.append(((folder as NSString).appendingPathComponent(name), true))
            }
        }
        return out
    }
}

/// Watches the folders plain Terminals report before each prompt (OSC 7) and raises a `RepoOffer`. One per window.
@MainActor
final class RepoWatch {
    /// Each tab's last folder and the repos under it then.
    private var seen: [String: (folder: String, repos: Set<String>)] = [:]
    /// The newest report per tab: an older probe that comes back late is dropped.
    private var reports: [String: Int] = [:]
    private var counter = 0
    /// One probe per tab at a time; the newest folder reported meanwhile waits for it.
    private var probing: Set<String> = []
    private var waiting: [String: String] = [:]
    /// The home folder: only it and what is under it are looked at (`RepoOffer.watched`).
    var home = NSHomeDirectory()

    /// Whether the tab is one to watch: a plain Terminal of this window.
    var watches: (_ tab: String) -> Bool = { _ in false }
    /// Whether `folder` may be offered: not the home folder, not a project or inside one, not put off with Not now.
    var offerable: (_ folder: String) -> Bool = { _ in false }
    /// The offer up now, and how to change it.
    var current: () -> RepoOffer? = { nil }
    var show: (RepoOffer?) -> Void = { _ in }
    /// The disk reads, swapped in tests: the folder with its links resolved (as projects keep theirs), the repo it
    /// is in and the repos under it.
    var probe: @Sendable (String, String) async -> (folder: String, root: String?, repos: Set<String>?) = { folder, home in
        await Task.detached(priority: .utility) {
            let path = Worktrees.canonical(folder)
            guard RepoOffer.watched(path, home: home) else { return (path, nil, nil) }
            let repos = RepoProbe.childRepos(in: path) { RepoOffer.plausible($0, home: home) }
            return (path, RepoProbe.root(of: path), repos)
        }.value
    }

    /// The tab's shell reported `folder` before a prompt. A folder no repo could be offered from is never read.
    func reported(tab: String, folder: String) {
        guard watches(tab), folder.hasPrefix("/") else { return }
        guard RepoOffer.watched((folder as NSString).standardizingPath, home: home) else {
            // Somewhere else now: this tab's card, if any, goes.
            reports[tab] = nil
            waiting[tab] = nil
            if current()?.tabID == tab { show(nil) }
            seen[tab] = nil
            return
        }
        guard !probing.contains(tab) else {
            waiting[tab] = folder
            return
        }
        counter += 1
        let report = counter
        reports[tab] = report
        probing.insert(tab)
        let home = home
        Task { [weak self] in
            guard let self else { return }
            let found = await probe(folder, home)
            probing.remove(tab)
            if reports[tab] == report {
                decide(tab: tab, folder: found.folder, root: found.root, repos: found.repos)
            }
            if let next = waiting.removeValue(forKey: tab) { reported(tab: tab, folder: next) }
        }
    }

    /// Applies one probe's result. Internal so tests can call it without the disk.
    func decide(tab: String, folder: String, root: String?, repos: Set<String>?) {
        let before = seen[tab]
        // An unreadable folder keeps what was seen, so a clone isn't missed over one bad read.
        if let repos { seen[tab] = (folder, repos) } else if before?.folder != folder { seen[tab] = nil }
        let pick = RepoProbe.candidates(folder: folder, root: root, repos: repos, before: before)
            .first { offerable($0.folder) }
        let up = current()
        if let pick {
            // The same repo again (a cd into the one just cloned) keeps the card as it is.
            guard up?.folder != pick.folder || up?.tabID != tab else { return }
            show(RepoOffer(tabID: tab, folder: pick.folder, cloned: pick.cloned))
            return
        }
        // This tab's card goes once its shell is somewhere else; a clone's card stays at further prompts where it was
        // cloned.
        guard let up, up.tabID == tab else { return }
        let stays = up.cloned ? (up.folder as NSString).deletingLastPathComponent == folder : false
        if !stays || !offerable(up.folder) { show(nil) }
    }

    func forget(_ tab: String) {
        seen[tab] = nil
        reports[tab] = nil
        waiting[tab] = nil
        if current()?.tabID == tab { show(nil) }
    }
}

/// Where an agent filed in Home works, from its own file (Claude Code). One that starts in the home folder often never
/// cds: it writes by full path (`~/ramcap/docs/PLAN.md`), so its folder stays `~` and only the files it writes say
/// where it works. Only tool calls are read, never a message.
enum AgentWrites {
    /// Claude Code's tools that write a file, and the input that names it.
    static let tools: [String: String] = [
        "Write": "file_path", "Edit": "file_path", "MultiEdit": "file_path", "NotebookEdit": "notebook_path",
    ]
    /// The most bytes read from the end of the agent's file.
    static let readLimit = 256 << 10

    /// The folders the agent wrote files in, oldest first, absolute (a relative path is read against its line's
    /// `cwd`), and the folder it was in last. Pure, so it is tested.
    static func folders(_ lines: [JSONValue]) -> (written: [String], cwd: String?) {
        var written: [String] = []
        var cwd: String?
        for line in lines {
            if let folder = line["cwd"]?.string, folder.hasPrefix("/") { cwd = folder }
            guard line["type"]?.string == "assistant", let blocks = line["message"]?["content"]?.array else { continue }
            for block in blocks where block["type"]?.string == "tool_use" {
                guard let key = block["name"]?.string.flatMap({ tools[$0] }),
                      let path = block["input"]?[key]?.string, !path.isEmpty,
                      let full = path.hasPrefix("/") ? path : cwd.map({ ($0 as NSString).appendingPathComponent(path) })
                else { continue }
                written.append(((full as NSString).standardizingPath as NSString).deletingLastPathComponent)
            }
        }
        return (written, cwd)
    }

    /// The repo the agent works in: the one holding the newest file it wrote that is in a repo, else the one it is
    /// in. A folder is cut at its first hidden part first (`~/ramcap/.github/workflows` is looked at as `~/ramcap`,
    /// `~/.claude/memory` as `~`); one `plausible` then refuses is never read (`RepoOffer.plausible`). `root` finds a
    /// folder's repo.
    static func repo(written: [String], cwd: String?, home: String, plausible: (String) -> Bool,
                     root: (String) -> String?) -> String? {
        var tried = Set<String>()
        for folder in written.reversed() + (cwd.map { [$0] } ?? []) {
            let shown = visible(folder, home: home)
            guard tried.insert(shown).inserted, plausible(shown), let repo = root(shown), plausible(repo) else { continue }
            return repo
        }
        return nil
    }

    /// `folder` up to its first hidden part under `home`; as it is when it isn't under `home`.
    static func visible(_ folder: String, home: String) -> String {
        let base = home.hasSuffix("/") ? home : home + "/"
        guard folder.hasPrefix(base) else { return folder }
        let parts = folder.dropFirst(base.count).split(separator: "/")
        let kept = parts.prefix { !$0.hasPrefix(".") }
        return kept.isEmpty ? home : base + kept.joined(separator: "/")
    }
}

/// Reads a Home agent's file when its turn ends and says which repo it works in (`AgentWrites`). One per window.
@MainActor
final class AgentRepoWatch {
    /// Each tab's lookup and its file once found.
    private var lookups: [String: LiveLookup] = [:]
    private var files: [String: URL] = [:]
    /// One read per tab at a time; a turn that ends meanwhile reads again after it.
    private var reading: Set<String> = []
    private var again: Set<String> = []
    var home = NSHomeDirectory()
    /// The tab's file lookup: a started Claude Code agent filed in Home, outside a worktree. nil for any other tab.
    var lookup: (_ tab: String) -> LiveLookup? = { _ in nil }
    /// The repo the tab's agent works in, links resolved. A read that finds none says nothing: the writes that named
    /// it may only have scrolled out of the part read.
    var found: (_ tab: String, _ repo: String) -> Void = { _, _ in }

    func check(_ tab: String) {
        guard !reading.contains(tab) else {
            again.insert(tab)
            return
        }
        guard let fresh = lookup(tab) else { return }
        if lookups[tab]?.id != fresh.id {
            lookups[tab] = fresh
            files[tab] = nil
        }
        guard let lookup = lookups[tab] else { return }
        reading.insert(tab)
        let known = files[tab], home = home
        Task { [weak self] in
            let read = await Task.detached(priority: .utility) { () -> (file: URL?, repo: String?) in
                guard let file = known ?? lookup.find() else { return (nil, nil) }
                let lines = Transcript.tail(file.path, minBytes: AgentWrites.readLimit,
                                            maxBytes: AgentWrites.readLimit) { _ in true } ?? []
                let work = AgentWrites.folders(lines)
                let repo = AgentWrites.repo(written: work.written, cwd: work.cwd, home: home,
                                            plausible: { RepoOffer.plausible($0, home: home) }, root: RepoProbe.root)
                return (file, repo.map(Worktrees.canonical))
            }.value
            guard let self else { return }
            reading.remove(tab)
            // Forgotten meanwhile (closed, or moved out of Home): what it read is no longer this tab's.
            guard lookups[tab] === lookup else { return }
            files[tab] = read.file
            // Still in Home and a repo found (the lookup says so); none found leaves what was found before.
            if let repo = read.repo, self.lookup(tab) != nil { found(tab, repo) }
            if again.remove(tab) != nil { check(tab) }
        }
    }

    func forget(_ tab: String) {
        lookups[tab] = nil
        files[tab] = nil
        again.remove(tab)
    }
}

/// T2.11 (Figma K1, K6): where a Terminal in Home starts. By default the folder most projects sit in ("~/code" when
/// core-api and web-app are there), so a `git clone` lands next to them with no `cd ..`; else the home folder.
enum HomeStart {
    /// The parent folder two or more projects share, the most shared first (the shorter path on a tie); the home
    /// folder when none is shared. Pure, so it is tested.
    static func automatic(projectFolders: [String], home: String) -> String {
        var counts: [String: Int] = [:]
        for folder in projectFolders where folder != home {
            let parent = (folder as NSString).deletingLastPathComponent
            guard parent.hasPrefix("/"), parent != "/" else { continue }
            counts[parent, default: 0] += 1
        }
        let best = counts.filter { $0.value >= 2 }.max { a, b in
            a.value != b.value ? a.value < b.value : a.key.count > b.key.count
        }
        return best?.key ?? home
    }

    /// The folder to start in: the one picked in All's menu while it is still a folder, else `automatic`.
    static func folder(chosen: String?, projectFolders: [String], home: String,
                       isFolder: (String) -> Bool) -> String {
        if let chosen, isFolder(chosen) { return chosen }
        let auto = automatic(projectFolders: projectFolders, home: home)
        return isFolder(auto) ? auto : home
    }

    static func isFolder(_ path: String) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && folder.boolValue
    }
}
