import CoralParts
import Darwin
import Foundation

/// P8.1 (docs/36 §17.1): a repo shared to Coral's gallery, the way herdr shares (decided 2026-11-19).
/// A public GitHub repo with the topic `coral-mod`, `coral-theme` or `coral-layout` holds, at its root:
///
///     RECIPE.md                the brief an agent can rebuild it from with an empty folder
///     preview.png              what the gallery shows
///     mods/<id>/               a mod, as in docs/36 §7 (`mod.json`, `view.js` or `view.tsx`, `assets/`, `sample/`)
///     layouts/<name>.json      a layout (§10.1)
///     themes/<name>.json       a theme (§10.9)
///
/// Anything else (a README, a LICENSE, `.github/`) is left alone. The gallery's name, line and author are GitHub's
/// own: the repo's name, description and owner. A version is a git tag; an install pins the commit.
///
/// A repo is a stranger's files. So it is never read in place: `stage` copies what a share holds into a private
/// folder of Coral's, through one descriptor per file, never through a link or a file with a second name, within
/// fixed bounds, and writes nothing into the repo. Everything after reads the copy with the window's own readers and
/// strict checks, and `PartsTool.validate` tries each mod of the copy in the runner, as `mods check` tries one.
enum ShareRepo {
    static let recipe = "RECIPE.md"
    static let preview = "preview.png"
    static let topics = ["coral-mod", "coral-theme", "coral-layout"]
    static let recipeBytes = 64 * 1024
    static let previewBytes = 2 * 1024 * 1024
    /// The picture's sides, in pixels: wide enough to read on the gallery's cards, small enough to fetch on a phone.
    static let previewSide = 320...4096
    /// What one repo may share: herdr's gallery has no entry near it.
    static let entriesMax = 32
    /// The bounds of a copy: what a mod's own reader allows is far less, so a real share never meets them.
    static let fileBytes = 4 * 1024 * 1024
    static let totalBytes = 24 * 1024 * 1024
    static let filesMax = 2000
    static let namesMax = 512
    static let depthMax = 8

    struct Finding: Equatable, Sendable {
        var path: String
        var words: String
        /// One line, whatever a stranger named a file: no line breaks or terminal codes, and bounded.
        var line: String { "\(PartFinding.plain(path, limit: 160)): error: \(PartFinding.plain(words, limit: 400))" }
    }

    struct Contents: Equatable, Sendable {
        var mods: [String] = []
        var layouts: [String] = []
        var themes: [String] = []
        var isEmpty: Bool { mods.isEmpty && layouts.isEmpty && themes.isEmpty }

        /// "2 mods, 1 layout", for the last line.
        var summary: String {
            func count(_ n: Int, _ word: String) -> String? { n == 0 ? nil : "\(n) \(word)\(n == 1 ? "" : "s")" }
            return [count(mods.count, "mod"), count(layouts.count, "layout"), count(themes.count, "theme")]
                .compactMap { $0 }.joined(separator: ", ")
        }
    }

    struct Read: Equatable, Sendable {
        var contents = Contents()
        var findings: [Finding] = []
        /// More things than the gallery lists: nothing past the cap is copied, and nothing is tried in the runner.
        var tooMany = false
    }

    /// A private copy of what a repo shares; `discard` removes it.
    struct Staged {
        let url: URL
        var folder: ConfigFolder { ConfigFolder(url: url, mirrorsToDatabase: false) }
        func discard() { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    }

    /// Reads a repo's root and says what is wrong, a finding each. The copy it read is gone when it returns.
    static func read(_ root: URL) -> Read {
        let (staged, read) = stageAndRead(root)
        staged?.discard()
        return read
    }

    /// The copy and what was found in it; the caller discards the copy (`PartsTool.validate` tries its mods first).
    static func stageAndRead(_ root: URL) -> (Staged?, Read) {
        var read = Read()
        guard let staged = stage(root, into: &read) else { return (nil, read) }
        inspect(staged, into: &read)
        return (staged, read)
    }

    // MARK: The copy

    /// What a copy has used so far (`fileBytes`, `filesMax`, `totalBytes`); `ShareDraft` copies under the same bounds.
    struct Budget {
        var files = 0
        var bytes = 0
        var full = false
    }

    /// A new, empty `repo` folder of Coral's own (0700, in the temp folder), for a copy; nil when it can't be made.
    static func privateFolder() -> Staged? {
        let place = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("coral-share-\(UUID().uuidString)", isDirectory: true)
        let url = place.appendingPathComponent("repo", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch {
            try? FileManager.default.removeItem(at: place)
            return nil
        }
        return Staged(url: url)
    }

    /// Copies what a share holds from `root` into a new private folder, the findings into `read`; nil when nothing
    /// could be copied. Bringing a herdr share in from a folder (P8.8) copies it this way too.
    static func stage(_ root: URL, into read: inout Read) -> Staged? {
        var findings: [Finding] = []
        func wrong(_ path: String, _ words: String) { findings.append(Finding(path: path, words: words)) }
        defer { read.findings += findings }
        let rootFD = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else {
            wrong(root.path, errno == ELOOP || errno == ENOTDIR ? "is a link or a file, not the repo's folder" : "no folder here")
            return nil
        }
        defer { close(rootFD) }
        guard let staged = privateFolder() else {
            wrong(".", "Coral couldn't make a private copy to check")
            return nil
        }
        let url = staged.url
        var budget = Budget()

        copyFile(rootFD, recipe, at: recipe, to: url, limit: recipeBytes, budget: &budget, missing: true, wrong: wrong)
        copyFile(rootFD, preview, at: preview, to: url, limit: previewBytes, budget: &budget, missing: true, wrong: wrong)
        var shared = 0
        var linkedFolder = false
        for (sub, holdsFolders) in [("mods", true), ("layouts", false), ("themes", false)] {
            let before = findings.count
            guard let dir = openFolder(rootFD, sub, at: sub, wrong: wrong) else {
                linkedFolder = linkedFolder || findings.count > before
                continue
            }
            defer { close(dir) }
            let target = url.appendingPathComponent(sub, isDirectory: true)
            guard (try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)) != nil else { continue }
            for name in names(dir, at: sub, wrong: wrong) {
                let path = "\(sub)/\(name)"
                guard let kind = kind(dir, name) else { continue }
                // Only what a share holds: a mod's folder, a layout's or a theme's file. A README beside them is left alone.
                if kind == S_IFLNK {
                    if holdsFolders || name.hasSuffix(".json") { wrong(path, "is a link: share the \(holdsFolders ? "folder" : "file") itself") }
                    continue
                }
                guard holdsFolders ? kind == S_IFDIR : (kind == S_IFREG && name.hasSuffix(".json")) else { continue }
                shared += 1
                guard shared <= entriesMax else {
                    read.tooMany = true
                    wrong(".", "more than \(entriesMax) things in one repo; the gallery lists at most \(entriesMax): share the rest from another")
                    return staged
                }
                if holdsFolders {
                    guard let inner = openFolder(dir, name, at: path, wrong: wrong) else { continue }
                    copyFolder(inner, at: path, to: target.appendingPathComponent(name, isDirectory: true), depth: 1, budget: &budget, wrong: wrong)
                    close(inner)
                } else {
                    copyFile(dir, name, at: path, to: target, limit: fileBytes, budget: &budget, missing: false, wrong: wrong)
                }
                if budget.full { return staged }
            }
        }
        if shared == 0, !linkedFolder {
            wrong(".", "nothing to share: put a mod in mods/<name>/, a layout in layouts/<name>.json or a theme in themes/<name>.json")
        }
        return staged
    }

    /// A folder and what is in it, never through a link. `skip`: names in this folder itself that are left out.
    static func copyFolder(_ dir: Int32, at path: String, to target: URL, depth: Int, budget: inout Budget,
                           skip: Set<String> = [], wrong: (String, String) -> Void) {
        guard depth <= depthMax else { return wrong(path, "nests deeper than \(depthMax) folders") }
        guard (try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)) != nil else {
            return wrong(path, "Coral couldn't copy it to check")
        }
        for name in names(dir, at: path, wrong: wrong) where !skip.contains(name) {
            let inner = "\(path)/\(name)"
            switch kind(dir, name) {
            case S_IFLNK?:
                wrong(inner, "is a link: share the file itself")
            case S_IFDIR?:
                guard let sub = openFolder(dir, name, at: inner, wrong: wrong) else { continue }
                copyFolder(sub, at: inner, to: target.appendingPathComponent(name, isDirectory: true), depth: depth + 1, budget: &budget, wrong: wrong)
                close(sub)
            case S_IFREG?:
                copyFile(dir, name, at: inner, to: target, limit: fileBytes, budget: &budget, missing: false, wrong: wrong)
            default:
                continue
            }
            if budget.full { return }
        }
    }

    /// One file, read through one descriptor that never follows a link, of one name only, at most `limit` bytes.
    /// `rename`: the copy's name, when not the file's own. False when nothing was copied.
    @discardableResult
    static func copyFile(_ dir: Int32, _ name: String, at path: String, to target: URL, limit: Int, rename: String? = nil,
                         budget: inout Budget, missing: Bool, wrong: (String, String) -> Void) -> Bool {
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ELOOP {
                wrong(path, "is a link: share the file itself")
            } else if errno == ENOENT {
                if missing { wrong(path, "is missing") }
            } else {
                wrong(path, "can't be read")
            }
            return false
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { wrong(path, "isn't a file"); return false }
        guard info.st_nlink == 1 else { wrong(path, "has a second name on disk (a hard link): share a plain copy"); return false }
        guard info.st_size <= limit else { wrong(path, "is larger than \(limit / 1024) KB"); return false }
        budget.files += 1
        budget.bytes += Int(info.st_size)
        guard budget.files <= filesMax, budget.bytes <= totalBytes else {
            budget.full = true
            wrong(".", "holds more than \(filesMax) files or \(totalBytes / 1024 / 1024) MB: a share is far smaller")
            return false
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while data.count <= limit {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n < 0, errno == EINTR { continue }
            guard n >= 0 else { wrong(path, "can't be read"); return false }
            if n == 0 { break }
            data.append(contentsOf: buffer[..<n])
        }
        guard data.count <= limit else { wrong(path, "is larger than \(limit / 1024) KB"); return false }
        guard (try? data.write(to: target.appendingPathComponent(rename ?? name), options: .withoutOverwriting)) != nil else {
            wrong(path, "Coral couldn't copy it to check")
            return false
        }
        return true
    }

    static func openFolder(_ dir: Int32, _ name: String, at path: String, wrong: (String, String) -> Void) -> Int32? {
        let fd = openat(dir, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd >= 0 { return fd }
        let failed = errno
        // macOS says ENOTDIR, not ELOOP, for a link opened as a folder without following it: ask what the name is.
        if failed == ELOOP || kind(dir, name) == S_IFLNK {
            wrong(path, "is a link: share the folder itself")
        } else if failed != ENOENT && failed != ENOTDIR {
            wrong(path, "can't be read")
        }
        return nil
    }

    /// The names in a folder, sorted, without hidden ones (`.git`, `.DS_Store`), at most `namesMax`.
    static func names(_ dir: Int32, at path: String, wrong: (String, String) -> Void) -> [String] {
        let copy = dup(dir)
        guard copy >= 0 else { return [] }
        guard let stream = fdopendir(copy) else {
            close(copy)
            return []
        }
        defer { closedir(stream) }
        var names: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { raw in
                String(decoding: raw.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            guard !name.hasPrefix(".") else { continue }
            guard names.count < namesMax else {
                wrong(path, "holds more than \(namesMax) entries")
                break
            }
            names.append(name)
        }
        return names.sorted()
    }

    static func kind(_ dir: Int32, _ name: String) -> mode_t? {
        var info = stat()
        guard fstatat(dir, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        return info.st_mode & S_IFMT
    }

    // MARK: Reading the copy

    private static func inspect(_ staged: Staged, into read: inout Read) {
        func wrong(_ path: String, _ words: String) { read.findings.append(Finding(path: path, words: words)) }
        let url = staged.url
        let folder = staged.folder

        if let data = PartFiles.plainFile(at: url.appendingPathComponent(recipe), limit: recipeBytes) {
            if let text = String(data: data, encoding: .utf8) {
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    wrong(recipe, "is empty: write the brief another agent could build this from with an empty folder")
                }
            } else {
                wrong(recipe, "isn't UTF-8 text")
            }
        }
        if let data = PartFiles.plainFile(at: url.appendingPathComponent(preview), limit: previewBytes) {
            if let (width, height) = pngSize(data) {
                if !previewSide.contains(width) || !previewSide.contains(height) {
                    wrong(preview, "is \(width)×\(height); each side is \(previewSide.lowerBound) to \(previewSide.upperBound) pixels")
                }
            } else {
                wrong(preview, "isn't a PNG")
            }
        }
        guard !read.tooMany else { return }

        // Mods, as the window reads them: its reader refuses Coral's own and reserved names, in its own words.
        for name in copied(url, "mods") {
            guard PartFiles.isID(name) else {
                wrong("mods/\(name)", "a mod's folder name is lowercase letters, digits and dashes")
                continue
            }
            do throws(PartProblem) {
                _ = try PartFiles.read(name, in: folder)
                read.contents.mods.append(name)
            } catch {
                wrong("mods/\(name)", error.description)
            }
        }

        // Themes before layouts, so a layout's theme can be looked for among them.
        for file in copied(url, "themes") {
            let path = "themes/\(file)"
            let name = String(file.dropLast(5))
            guard LayoutLook.isThemeName(name) else {
                wrong(path, "a theme is themes/<name>.json: letters, digits, dashes and underscores, 40 at most")
                continue
            }
            do throws(PartProblem) {
                guard let data = try PartFiles.theme(name, in: folder) else { wrong(path, "can't be read"); continue }
                do throws(LayoutPaintProblem) {
                    _ = try LookTheme.read(data)
                    read.contents.themes.append(name)
                } catch {
                    wrong(path, error.words)
                }
            } catch {
                wrong(path, error.description)
            }
        }

        for file in copied(url, "layouts") {
            let path = "layouts/\(file)"
            let name = String(file.dropLast(5))
            guard PartFiles.isID(name) else {
                wrong(path, "a layout is layouts/<name>.json: lowercase letters, digits and dashes")
                continue
            }
            let layout: CoralLayout
            do {
                guard let data = try PartFiles.layout(name, in: folder) else { wrong(path, "can't be read"); continue }
                layout = try CoralLayout.load(data)
            } catch let problem as PartProblem {
                wrong(path, problem.description)
                continue
            } catch let problem as CoralLayout.LoadError {
                wrong(path, problem.words)
                continue
            } catch {
                wrong(path, "can't be read")
                continue
            }
            read.contents.layouts.append(name)
            // What it names must come with it: someone who installs it has only this repo and Coral's own.
            for mod in mods(of: layout) where !read.contents.mods.contains(mod) && !PartFiles.coralsIDs.contains(mod) {
                wrong(path, "places the mod \"\(mod)\", and there is no mods/\(mod)/ in this repo")
            }
            for theme in layout.root.look.theme?.names ?? [] where !read.contents.themes.contains(theme) {
                wrong(path, "names the theme \"\(theme)\", and there is no themes/\(theme).json in this repo")
            }
        }
    }

    /// The names `stage` copied into `sub` (only what a share holds is ever copied), sorted.
    private static func copied(_ url: URL, _ sub: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.appendingPathComponent(sub).path)) ?? []).sorted()
    }

    /// The mods a layout uses by name: the views it places in blocks and lists, those floating on an edge (L10), a
    /// pane frame's header (L8), and Coral's menu and notices taken over (L11).
    static func mods(of layout: CoralLayout) -> [String] {
        var names = (layout.root.blocks + layout.placed.map(\.element)).compactMap(\.view).map(\.part)
        layout.root.walk { node, _ in
            names += node.floating.map(\.view.part)
            if let header = node.pane?.header { names.append(header.view.part) }
            names += [node.menu, node.notices].compactMap { $0 }
        }
        var seen: Set<String> = []
        return names.filter { seen.insert($0).inserted }
    }

    /// A PNG's size from its header alone (signature, then IHDR first), never decoded here.
    static func pngSize(_ data: Data) -> (Int, Int)? {
        let bytes = [UInt8](data.prefix(24))
        guard bytes.count == 24, bytes[0..<8] == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
              bytes[12..<16] == [0x49, 0x48, 0x44, 0x52] else { return nil }
        func int(_ at: Int) -> Int { bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) } }
        return (int(16), int(20))
    }
}
