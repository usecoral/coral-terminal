#if MAKE_IT_YOURS
import CoralParts
import Darwin
import Foundation

/// P8.8 (decided 2026-11-23 and 2026-11-24; docs/36 §10.6, §17.4): the read side of bringing a herdr
/// layout or mod into Coral. It takes what the person pasted or dropped (a GitHub link, a folder, a layout file),
/// reads it safely and says what is there.
///
/// A herdr share is a repo with one `RECIPE.md` at its root for the whole repo, `layouts/<name>.json`, and
/// `mods/<id>/` holding herdr's own `mod.json` (`{ "place": "none", "title": "Files" }`, not Coral's manifest) with
/// `main.js` as its entry. A layout loads as Coral loads one from outside: herdr's file is the window's tree itself,
/// translated into Coral's on the way in (`HerdrLayout`). A herdr mod is never run, copied into Coral
/// or converted: only its recipe's text is read, for the person's agent to build a Coral mod from when they ask.
///
/// A stranger's files are never read in place or through a link: a GitHub repo is fetched the gallery's way (one
/// commit pinned, `GalleryTarball`'s rules) and a folder is copied the way `ShareRepo` copies one, both into a
/// private folder of Coral's, which the caller discards (`Fetched.discard`).
enum HerdrShare {
    struct Problem: Error, Equatable, Sendable {
        let words: String
        init(_ words: String) { self.words = words }
    }

    /// herdr's own mods (`defaults/mods` in `herdrdev/herdr-app`, at `HerdrOwnPin.commit`): a layout may name them,
    /// and Coral fetches them from there on Run (P8.10, `HerdrOwn`).
    static var herdrOwn: Set<String> { HerdrOwn.names }

    // MARK: What was pasted or dropped

    enum Input: Equatable, Sendable {
        /// `spot`: where in the repo the link points, nil for the repo itself.
        case github(owner: String, repo: String, spot: Spot? = nil)
        case folder(URL)
        case file(URL)

        /// A link's place in its repo: what follows `/tree/` or `/blob/`, the ref and the path as one list of parts
        /// (a branch's name may hold a slash, so where the ref ends is known only from the repo, `HerdrFolder.resolve`).
        struct Spot: Equatable, Sendable {
            let parts: [String]
            /// `/blob/`: a link to a file, read as the share it is in.
            let isFile: Bool
        }
    }

    /// What a pasted or dropped text names, or nil (`whyNot` says why). A GitHub link: `https://github.com/o/r`,
    /// `github.com/o/r`, with `.git` or a trailing slash, `http://` read as `https://`. A link into the repo
    /// (`/tree/<ref>/<folder>`, `/blob/<ref>/<file>`) keeps its place: the share that folder or file is in is read, at the
    /// default branch's newest commit, a version tag's or a commit's, never another branch's (`HerdrFolder`). A local path, absolute or from `~/`, to a folder or a `.json` file that is there now, not a link.
    static func input(_ text: String) -> Input? {
        if case .success(let input) = parse(text) { return input }
        return nil
    }

    /// Why `input` is nil, in words the UI can show; nil when it isn't.
    static func whyNot(_ text: String) -> String? {
        if case .failure(let problem) = parse(text) { return problem.words }
        return nil
    }

    private static let askWords = "Paste a GitHub link, or drop a folder or a layout file"

    private static func parse(_ text: String) -> Result<Input, Problem> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 2048, !trimmed.contains(where: \.isNewline) else { return .failure(Problem(askWords)) }
        if trimmed.hasPrefix("/") { return local(trimmed) }
        if trimmed == "~" || trimmed.hasPrefix("~/") {
            return local(FileManager.default.homeDirectoryForCurrentUser.path + trimmed.dropFirst())
        }
        if trimmed.lowercased().hasPrefix("file://") {
            guard let url = URL(string: trimmed), url.isFileURL else { return .failure(Problem(askWords)) }
            return local(url.path)
        }
        return github(trimmed)
    }

    private static func github(_ text: String) -> Result<Input, Problem> {
        var address = text
        let lower = address.lowercased()
        if lower.hasPrefix("http://") {
            address = "https://" + address.dropFirst("http://".count)
        } else if !lower.hasPrefix("https://") {
            guard !address.contains("://") else { return .failure(Problem("Only GitHub links for now")) }
            address = "https://" + address
        }
        guard let parts = URLComponents(string: address), let host = parts.host?.lowercased(), host.contains(".") else {
            return .failure(Problem(askWords))
        }
        guard host == "github.com" || host == "www.github.com" else { return .failure(Problem("Only GitHub links for now")) }
        let repoWords = "That GitHub link isn't a repo's: it is github.com/<owner>/<repo>"
        guard parts.user == nil, parts.password == nil, parts.port == nil else { return .failure(Problem(repoWords)) }
        let segments = parts.path.split(separator: "/").map(String.init)
        guard segments.count >= 2 else { return .failure(Problem(repoWords)) }
        let owner = segments[0]
        var repo = segments[1]
        if repo.lowercased().hasSuffix(".git") { repo.removeLast(4) }
        let rest = segments.dropFirst(2)
        guard rest.isEmpty || (segments.count >= 4 && ["tree", "blob"].contains(rest.first)),
              GalleryLink.isOwner(owner), GalleryLink.isRepoName(repo) else { return .failure(Problem(repoWords)) }
        guard let kind = rest.first else { return .success(.github(owner: owner, repo: repo)) }
        let inRepo: [String] = Array(rest.dropFirst())
        let isPlainPart: (String) -> Bool = { part in
            part != "." && part != ".." && !part.unicodeScalars.contains { $0.properties.generalCategory == .control }
        }
        guard inRepo.count <= 64, inRepo.allSatisfy(isPlainPart) else { return .failure(Problem(repoWords)) }
        return .success(.github(owner: owner, repo: repo, spot: Input.Spot(parts: inRepo, isFile: kind == "blob")))
    }

    private static func local(_ path: String) -> Result<Input, Problem> {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let name = PartFinding.plain(url.lastPathComponent, limit: 60)
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return .failure(Problem("Nothing is at \(PartFinding.plain(url.path, limit: 160))")) }
        switch info.st_mode & S_IFMT {
        case S_IFLNK: return .failure(Problem("\(name) is a link: pick the folder or the file itself"))
        case S_IFDIR: return .success(.folder(url))
        // `.json` as Coral names a layout's file, the same rule a share's `layouts/` is read by.
        case S_IFREG where url.pathExtension == "json": return .success(.file(url))
        default: return .failure(Problem("\(name) isn't a folder or a layout's .json file"))
        }
    }

    // MARK: What was read

    /// Where a read came from.
    enum Origin: Equatable, Sendable {
        /// The repo as GitHub names it now, and the one commit read: the default branch's newest (herdr's shares
        /// have no convention of version tags), with the version tag that names it, if one does. `at`: the share's
        /// folder in the repo when a link named one (`herdr/skillshare`), empty for the repo's root.
        case github(owner: String, repo: String, commit: String, tag: String?, at: String = "")
        /// A folder on disk, by its name.
        case folder(String)
        /// A layout file on disk, by its name.
        case file(String)

        /// "mira/dotfiles", a folder's or a file's name: what the UI says it read.
        var name: String {
            switch self {
            case .github(let owner, let repo, _, _, let at):
                at.isEmpty ? "\(owner)/\(repo)" : PartFinding.plain("\(owner)/\(repo)/\(at)", limit: 80)
            case .folder(let name), .file(let name): PartFinding.plain(name, limit: 60)
            }
        }

        /// Who made it, by GitHub's own name for the repo's owner; nil for what is on disk, whatever its files say.
        var owner: String? {
            if case .github(let owner, _, _, _, _) = self { return owner }
            return nil
        }

        /// The commit read, as the card says it (`f97686c`); nil for what is on disk.
        var shortCommit: String? {
            if case .github(_, _, let commit, _, _) = self { return String(commit.prefix(7)) }
            return nil
        }

        /// `at` with a slash after it, for a path in the repo: "" for the root.
        var folderPrefix: String {
            if case .github(_, _, _, _, let at) = self, !at.isEmpty { return at + "/" }
            return ""
        }
    }

    /// One of the share's layout files, loaded as Coral loads a layout from outside, or why it didn't load.
    struct Layout: Equatable, Sendable {
        /// `layouts/<file>.json`, or the file's own name.
        let path: String
        let layout: CoralLayout?
        /// One line; nil when it loaded.
        let problem: String?
        /// herdr's file as Coral's (`HerdrLayout`): what the window won't show of the author's, and Coral's own
        /// pieces put in, in plain words. Empty for a file already Coral's.
        var setAside: [String] = []
        var added: [String] = []
        /// The mods it places by their folders' names.
        var views: [String] { layout.map(ShareRepo.mods(of:)) ?? [] }
    }

    /// A recipe's text, as read: UTF-8, from a plain file of 64 KB at most. A stranger's words.
    struct Recipe: Equatable, Sendable {
        let text: String
        /// `mods/<id>/RECIPE.md`, or `RECIPE.md` when it is the repo's one for the whole share.
        let path: String
    }

    /// A herdr mod of the share: a folder of `mods/` with `main.js` and herdr's own `mod.json`. Nothing of it is run.
    struct Mod: Equatable, Sendable {
        let id: String
        /// Its `mod.json` `title` when that is a short plain name, else its id.
        let title: String
        /// Nil: the share has no recipe for it anywhere.
        let recipe: Recipe?
        let origin: Origin
    }

    struct Read: Equatable, Sendable {
        var origin: Origin
        var layouts: [Layout] = []
        var mods: [Mod] = []
        /// Folders of `mods/` that are Coral's own kind (a Coral manifest): not herdr mods, so never listed as one.
        var coralMods: [String] = []
        /// What was skipped or couldn't be read, one line each.
        var notes: [String] = []
        /// What the UI says when nothing was found; nil otherwise.
        var emptyWords: String?

        var isEmpty: Bool { layouts.isEmpty && mods.isEmpty }
        func mod(_ id: String) -> Mod? { mods.first { $0.id == id } }
    }

    /// A read and the private copy it was read from; `discard` removes the copy.
    struct Fetched {
        let read: Read
        let staged: ShareRepo.Staged?
        func discard() { staged?.discard() }
    }

    // MARK: Reading

    /// Reads what `input` names. The caller discards the result's copy when done with it.
    static func open(_ input: Input, using github: any HerdrFetching = GalleryGitHub()) async throws(Problem) -> Fetched {
        switch input {
        case .github(let owner, let repo, let spot): try await fetch(owner: owner, repo: repo, spot: spot, using: github)
        case .folder(let url): try await readFolder(url)
        case .file(let url): try await readFile(url)
        }
    }

    /// A public GitHub repo, fetched the gallery's way: the repo by its name, its default branch's newest commit from
    /// git's ref list (herdr's shares tag no versions, so a stale tag never wins over what the author shares now),
    /// that commit's tarball unpacked under `GalleryTarball`'s rules (only what a share holds is written), then read.
    /// A link into the repo (`spot`) is read at the commit it names, and a share in a folder of the repo is fetched
    /// file by file (`HerdrFolder`), so a big repo's one share never needs the whole repo's download.
    static func fetch(owner: String, repo name: String, spot: Input.Spot? = nil,
                      using github: any HerdrFetching) async throws(Problem) -> Fetched {
        // herdr-app itself is far past a share's size, and its layouts live in `defaults/`: Coral reads its pinned own.
        if HerdrOwn.isHerdrApp(owner: owner, repo: name) { return try await HerdrOwn.layouts(using: github) }
        let repo: GalleryGitHub.Repo
        let commit: String
        let tag: String?
        let folder: String
        do throws(GalleryGitHub.Problem) {
            repo = try await github.repo(owner: owner, name: name)
            guard !repo.isPrivate else { throw GalleryGitHub.Problem("\(repo.fullName) is private: Coral brings in public repos only") }
            let refs = try await github.refs(repo.fullName)
            guard let head = refs.head else { throw GalleryGitHub.Problem("\(repo.fullName) has no commits yet") }
            if let spot {
                (commit, folder) = try HerdrFolder.resolve(spot, repo: repo, refs: refs)
            } else {
                (commit, folder) = (head, "")
            }
            tag = refs.tag(of: commit)
        } catch {
            throw Problem(error.words)
        }
        if !folder.isEmpty {
            return try await HerdrFolder.fetch(repo, commit: commit, tag: tag, folder: folder, using: github)
        }
        let tarball: Data
        do throws(GalleryGitHub.Problem) {
            tarball = try await github.tarball(repo.fullName, commit: commit)
        } catch {
            throw Problem(error.words == GalleryGitHub.tooLargeWords ? tooBigWords(repo.fullName) : error.words)
        }
        let staged: ShareRepo.Staged
        do {
            staged = try GalleryTarball.unpack(tarball, commit: commit)
        } catch {
            throw Problem("\(repo.fullName) can't be brought in: \(error.words)")
        }
        let origin = Origin.github(owner: repo.owner, repo: repo.name, commit: commit, tag: tag)
        return Fetched(read: await read(folder: staged.url, origin: origin), staged: staged)
    }

    /// A repo past what Coral downloads whole: what to paste instead.
    static func tooBigWords(_ fullName: String) -> String {
        "\(fullName) is too big to bring in whole. Link the folder that holds its layouts and mods."
    }

    /// A folder on disk: never read in place. What a share holds is copied first, as `ShareRepo` copies a repo
    /// (one descriptor a file, never through a link, within its bounds), and the copy is read.
    static func readFolder(_ url: URL) async throws(Problem) -> Fetched {
        let name = url.lastPathComponent
        var found = ShareRepo.Read()
        guard let staged = ShareRepo.stage(url, into: &found) else {
            let why = found.findings.first.map { $0.path == "." || $0.path == url.path ? $0.words : "\($0.path) \($0.words)" }
            throw Problem(PartFinding.plain("\(name) can't be read: \(why ?? "Coral couldn't copy it")", limit: 300))
        }
        var read = await read(folder: staged.url, origin: .folder(name))
        // What the copy left out because of how it is (a link, a second name, too large), in this read's own format.
        // What the gallery asks of a Coral share (a preview, a recipe, something to share, at most so many things)
        // is no news for a herdr share: the count is said once, as `read` says it for GitHub.
        let skipped = found.findings.filter { finding in
            finding.path != "." && finding.path != ShareRepo.preview && finding.words != "is missing"
        }.map { note($0.path, $0.words) }
        read.notes = skipped + read.notes
        if found.tooMany { read.notes.append(tooManyNote) }
        return Fetched(read: read, staged: staged)
    }

    /// One layout file on disk, read as `YoursLayout.readOutside` reads one: a plain file, 64 KB at most, never
    /// through a link.
    static func readFile(_ url: URL) async throws(Problem) -> Fetched {
        let name = url.lastPathComponent
        guard let data = PartFiles.plainFile(at: url, limit: PartFiles.layoutBytes) else {
            throw Problem("\(PartFinding.plain(name, limit: 60)) isn't a plain file of \(PartFiles.layoutBytes / 1024) KB or less")
        }
        var read = Read(origin: .file(name), layouts: [layout(data, path: PartFinding.plain(name, limit: 80), file: name, owner: nil)])
        if let coral = read.layouts[0].layout, let cramped = await MainActor.run(body: { LayoutRoom.refusal(coral) }) {
            read.layouts[0] = Layout(path: read.layouts[0].path, layout: nil, problem: cramped,
                                     setAside: read.layouts[0].setAside, added: read.layouts[0].added)
        }
        return Fetched(read: read, staged: nil)
    }

    /// One line of a read's notes: where, then what, plain.
    static func note(_ path: String, _ words: String) -> String {
        PartFinding.plain("\(path): \(words)", limit: 300)
    }

    /// What one share may hold, as the gallery holds a Coral share to: layouts and mods together.
    static let thingsMax = ShareRepo.entriesMax
    static let tooManyNote = "more than \(thingsMax) layouts and mods: Coral read the first \(thingsMax)"

    /// What a private copy holds (a tarball unpacked or a folder copied by Coral, never a stranger's folder itself).
    /// Each `layouts/*.json` is loaded as a layout from outside, the ones that fail kept with why; from GitHub, a
    /// layout's `author` is the repo's owner, as an install from the gallery sets it, and from disk it is none. Each
    /// herdr mod with its recipe. At most `thingsMax` layouts and mods together; the rest is a note. Read off the main
    /// actor; only the window's room is measured on it.
    static func read(folder: URL, origin: Origin) async -> Read {
        var read = Read(origin: origin)
        let manager = FileManager.default
        var things = 0
        var tooMany = false
        func room() -> Bool {
            guard things < thingsMax else { tooMany = true; return false }
            things += 1
            return true
        }

        let layoutsURL = folder.appendingPathComponent("layouts", isDirectory: true)
        let layoutFiles = ((try? manager.contentsOfDirectory(atPath: layoutsURL.path)) ?? [])
            .filter { !$0.hasPrefix(".") && $0.hasSuffix(".json") }.sorted()
        for file in layoutFiles where room() {
            let path = "layouts/\(PartFinding.plain(file, limit: 80))"
            guard let data = PartFiles.plainFile(at: layoutsURL.appendingPathComponent(file), limit: PartFiles.layoutBytes) else {
                read.layouts.append(Layout(path: path, layout: nil,
                                           problem: "isn't a plain file of \(PartFiles.layoutBytes / 1024) KB or less"))
                continue
            }
            read.layouts.append(layout(data, path: path, file: file, owner: origin.owner))
        }

        let modsURL = folder.appendingPathComponent("mods", isDirectory: true)
        let rootRecipe = recipe(at: folder, ShareRepo.recipe, notes: &read.notes)
        for id in ((try? manager.contentsOfDirectory(atPath: modsURL.path)) ?? []).filter({ !$0.hasPrefix(".") }).sorted() {
            let modURL = modsURL.appendingPathComponent(id, isDirectory: true)
            guard kind(modURL) == S_IFDIR, room() else { continue }
            let path = "mods/\(PartFinding.plain(id, limit: 60))"
            let manifest = PartFiles.plainFile(at: modURL.appendingPathComponent(PartFiles.manifestName), limit: PartFiles.manifestBytes)
            if let manifest, isCoralManifest(manifest) {
                read.coralMods.append(PartFinding.plain(id, limit: 60))
                continue
            }
            guard let manifest, let object = (try? JSONSerialization.jsonObject(with: manifest)) as? [String: Any],
                  kind(modURL.appendingPathComponent("main.js")) == S_IFREG else {
                read.notes.append(note(path, "not a herdr mod (one has main.js and herdr's mod.json)"))
                continue
            }
            guard PartFiles.isID(id) else {
                read.notes.append(note(path, "a mod's folder name is lowercase letters, digits and dashes"))
                continue
            }
            // Its own recipe, else the share's one for the whole repo (herdr ships one at the root).
            let own = recipe(at: folder, "mods/\(id)/\(ShareRepo.recipe)", notes: &read.notes)
            read.mods.append(Mod(id: id, title: title(object["title"]) ?? id, recipe: own ?? rootRecipe, origin: origin))
        }
        if tooMany { read.notes.append(tooManyNote) }

        // The window's room is measured on the main actor, where the window's own measures are.
        let loaded = read.layouts
        read.layouts = await MainActor.run {
            loaded.map { layout in
                guard let coral = layout.layout, let cramped = LayoutRoom.refusal(coral) else { return layout }
                return Layout(path: layout.path, layout: nil, problem: cramped, setAside: layout.setAside, added: layout.added)
            }
        }

        if read.isEmpty {
            let hasLayouts = kind(layoutsURL) == S_IFDIR
            read.emptyWords = !read.coralMods.isEmpty
                ? "\(origin.name) has Coral mods, not herdr ones."
                : "\(origin.name) has \(hasLayouts ? "no layout" : "no layouts folder") and no herdr mod."
        }
        return read
    }

    /// A layout's bytes translated from herdr's file when they are one (`HerdrLayout`) and loaded as Coral loads a
    /// layout from outside; measured after (`read`). `file`: its file's own name. The author is GitHub's name for the
    /// repo's owner when it came from there, else none: a file on disk says who made it with nothing behind it.
    private static func layout(_ raw: Data, path: String, file: String, owner: String?) -> Layout {
        let translated = HerdrLayout.translate(raw, name: HerdrLayout.name(ofFile: file))
        func refused(_ why: String) -> Layout {
            Layout(path: path, layout: nil, problem: why, setAside: translated?.setAside ?? [], added: translated?.added ?? [])
        }
        var layout: CoralLayout
        do {
            layout = try CoralLayout.load(translated?.data ?? raw)
        } catch let error as CoralLayout.LoadError {
            return refused(error.words)
        } catch {
            return refused("it can't be read")
        }
        // A name that reads as Coral's own is never one (`CoralLayout.isHandle`).
        layout.author = owner.flatMap { CoralLayout.isHandle($0) ? $0 : nil }
        return Layout(path: path, layout: layout, problem: nil, setAside: translated?.setAside ?? [], added: translated?.added ?? [])
    }

    /// Whether a `mod.json` is Coral's manifest of a mod, by Coral's own reader, so its folder is a Coral mod's and
    /// not herdr's.
    static func isCoralManifest(_ data: Data) -> Bool {
        (try? PartManifest.read(data))?.kind == .part
    }

    /// Words of Coral's own window a stranger's mod may not be called by, folded (`fold`).
    static let coralsWords: Set<String> = ["needsyou", "search", "settings", "useit", "notnow", "allow", "dontallow", "deny",
                                           "buildit", "github", "terminal", "agent", "agents"]

    /// Lowercase letters and digits only: how two names are compared.
    private static func fold(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { ("a"..."z").contains($0) || ("0"..."9").contains($0) }.map(Character.init))
    }

    /// A herdr mod's `title`, when it is a short plain name that is neither Coral's (anything with "coral" in it)
    /// nor one of the words of Coral's own window; else nil, and its id is its name.
    static func title(_ said: Any?) -> String? {
        guard let said = said as? String else { return nil }
        let title = said.trimmingCharacters(in: .whitespacesAndNewlines)
        let folded = fold(title)
        guard (1...40).contains(title.count), PartFinding.plain(title, limit: 40) == title, !folded.isEmpty,
              !folded.contains("coral"), !coralsWords.contains(folded), !AgentSendText.claimsCoral(title) else { return nil }
        return title
    }

    /// A recipe's text as an agent may be handed it: no hidden characters (bidi controls, zero-width marks, the tag
    /// block) and no control characters but line breaks and tabs, which could hide words from the person who sends it.
    static func plainRecipe(_ text: String) -> String {
        let kept = text.unicodeScalars.filter { scalar in
            if scalar == "\n" || scalar == "\t" { return true }
            let category = scalar.properties.generalCategory
            return category != .format && category != .control && category != .lineSeparator && category != .paragraphSeparator
                && category != .privateUse && category != .surrogate && category != .unassigned
        }
        return String(String.UnicodeScalarView(kept))
    }

    /// A recipe file of the copy: UTF-8 text, a plain file of 64 KB at most, not empty. Nil when there is none.
    private static func recipe(at folder: URL, _ path: String, notes: inout [String]) -> Recipe? {
        let url = folder.appendingPathComponent(path)
        guard kind(url) != nil else { return nil }
        guard let data = PartFiles.plainFile(at: url, limit: ShareRepo.recipeBytes) else {
            notes.append(note(path, "isn't a plain file of \(ShareRepo.recipeBytes / 1024) KB or less"))
            return nil
        }
        guard let text = String(data: data, encoding: .utf8) else {
            notes.append(note(path, "isn't UTF-8 text"))
            return nil
        }
        let plain = plainRecipe(text)
        // Empty, or only space: no recipe here (a mod's own then falls back to the share's).
        guard !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return Recipe(text: plain, path: path)
    }

    private static func kind(_ url: URL) -> mode_t? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return info.st_mode & S_IFMT
    }

    // MARK: What a layout lacks

    /// A view a layout places that isn't here.
    enum Missing: Equatable, Sendable {
        /// The share has the herdr mod and its recipe: "Build it" hands the recipe to the person's agent.
        case buildable(Mod)
        /// The share has the herdr mod but no recipe for it anywhere.
        case noRecipe(Mod)
        /// One of herdr's own mods: no share carries its recipe.
        case herdrOwn(String)
        /// Neither in the share nor one of herdr's own.
        case notInRepo(String)

        var name: String {
            switch self {
            case .buildable(let mod), .noRecipe(let mod): mod.id
            case .herdrOwn(let name), .notInRepo(let name): name
            }
        }
    }

    /// For each of `views` (a layout's, in order) that isn't here, what the share has of it. `have`: whether the
    /// person has a mod by its folder's name. Coral's own mods are always here.
    static func missing(views: [String], have: (String) -> Bool, in read: Read) -> [Missing] {
        views.filter { !have($0) && !PartFiles.coralsIDs.contains($0) }.map { name in
            if let mod = read.mod(name) { return mod.recipe == nil ? .noRecipe(mod) : .buildable(mod) }
            return herdrOwn.contains(name) ? .herdrOwn(name) : .notInRepo(name)
        }
    }
}
#endif
