import CoralParts
import CryptoKit
import Darwin
import Foundation

/// P8.2 (docs/36 §17.3): what one share makes public, put together before anything is pushed.
///
/// A share is one thing of the person's (a mod, a layout or a theme) laid out as the repo the gallery reads
/// (`ShareRepo`, §17.1), in a private folder of Coral's: the thing itself, what a layout brings with it (the mods and
/// themes it names), `RECIPE.md` and `preview.png` at the root. Nothing is written into the person's config folder.
///
/// - The recipe is the agent's to write, beside the thing: `mods/<id>/RECIPE.md`, `layouts/<name>.RECIPE.md`,
///   `themes/<name>.RECIPE.md`. Coral moves it to the repo's root.
/// - The picture is drawn by Coral from the copy (`PartsTool.prepareShare`), so the gallery shows what the
///   shared files draw: a mod as its view draws, a layout as the window it makes, a theme as a terminal in its colors.
/// - Coral's own files in a mod's folder (`view.error`, the hidden `.log` and `.shot.png`) are never shared.
/// - `scan` reads every file of the copy, pictures too, for anything that looks like a key or a token (`SecretScan`):
///   one is enough to refuse the share before any push.
enum ShareDraft {
    enum Thing: Equatable, Sendable {
        case mod(String)
        case layout(String)
        case theme(String)

        var name: String {
            switch self {
            case .mod(let name), .layout(let name), .theme(let name): name
            }
        }

        var topic: String {
            switch self {
            case .mod: "coral-mod"
            case .layout: "coral-layout"
            case .theme: "coral-theme"
            }
        }

        /// "mod", "layout" or "theme", as the sheet and the menus say it.
        var kindWord: String {
            switch self {
            case .mod: "mod"
            case .layout: "layout"
            case .theme: "theme"
            }
        }

        var isMod: Bool {
            if case .mod = self { return true }
            return false
        }

        /// The repo Share makes: `coral-pr-board`, or the name as it is when it already starts so.
        var repoName: String { name.hasPrefix("coral-") ? name : "coral-\(name)" }

        /// Where the agent writes the recipe, in the config folder.
        var recipePath: String {
            switch self {
            case .mod(let id): "\(PartFiles.modsName)/\(id)/\(ShareRepo.recipe)"
            case .layout(let name): "layouts/\(name).\(ShareRepo.recipe)"
            case .theme(let name): "themes/\(name).\(ShareRepo.recipe)"
            }
        }

        /// A mod as `pr-board`, a layout as `layouts/quiet`, a theme as `themes/dusk`: what `mods share` takes.
        init?(_ word: String) {
            if word.hasPrefix("layouts/") {
                let name = String(word.dropFirst("layouts/".count))
                guard PartFiles.isID(name) else { return nil }
                self = .layout(name)
            } else if word.hasPrefix("themes/") {
                let name = String(word.dropFirst("themes/".count))
                // Coral's own themes need no file and are never shared, whatever a file of that name holds.
                guard LayoutLook.isThemeName(name), CoralTheme(name: name) == nil else { return nil }
                self = .theme(name)
            } else {
                guard PartFiles.isID(word) else { return nil }
                self = .mod(word)
            }
        }
    }

    /// Something in a file that looks like a key or a token. Never holds the key: `shown` keeps its known prefix and
    /// its last four characters (`ghp_•••3f9a`), as GitHub shows a token.
    struct Secret: Equatable, Sendable {
        var path: String
        var line: Int
        var kind: String
        var shown: String
        var text: String { "\(PartFinding.plain(path, limit: 160)):\(line): \(kind) \(shown)" }
    }

    struct Draft {
        let thing: Thing
        /// The repo as it will be pushed; `discard` removes it.
        let staged: ShareRepo.Staged
        /// What kept a piece from being copied, by its place in the config folder.
        var findings: [ShareRepo.Finding] = []
        /// Every file that goes public, by its path in the repo, sorted. Set by `scan`.
        var files: [String] = []
        /// Set by `scan`: any one refuses the share.
        var secrets: [Secret] = []
        /// Set by `scan`: each file's SHA-256, so the push can tell the bytes are the ones the sheet showed.
        var digests: [String: String] = [:]
        var url: URL { staged.url }
    }

    /// The most secrets said; past it, the count.
    static let secretsShown = 20

    // MARK: Putting it together

    /// Copies `thing` and what it brings out of `folder` into a private repo, with its recipe. The picture and the
    /// scan come after (`setPreview`, `scan`). Nil when Coral can't make the private folder or open the config folder.
    static func prepare(_ thing: Thing, from folder: ConfigFolder) -> Draft? {
        guard let root = try? folder.open() else { return nil }
        defer { close(root) }
        guard let staged = ShareRepo.privateFolder() else { return nil }
        var draft = Draft(thing: thing, staged: staged)
        var findings: [ShareRepo.Finding] = []
        func wrong(_ path: String, _ words: String) { findings.append(ShareRepo.Finding(path: path, words: words)) }
        var budget = ShareRepo.Budget()
        let url = staged.url

        switch thing {
        case .mod(let id):
            copyMod(id, from: root, to: url, budget: &budget, wrong: wrong)
        case .layout(let name):
            let path = "layouts/\(name).json"
            guard copy(path, from: root, to: url, budget: &budget, wrong: wrong) else { break }
            let layout: CoralLayout
            do {
                layout = try CoralLayout.load(Data(contentsOf: url.appendingPathComponent(path)))
            } catch let problem as CoralLayout.LoadError {
                wrong(path, problem.words)
                break
            } catch {
                wrong(path, "can't be read")
                break
            }
            // Read again from the copy, whatever a menu saw: someone else's layout is theirs to share (a remix, P8.6).
            if let author = layout.author {
                wrong(path, "is @\(PartFinding.plain(author, limit: 40))'s layout: sharing someone else's comes with Remix")
                break
            }
            // A layout brings what it names: someone who installs it has only the repo and Coral's own.
            for mod in ShareRepo.mods(of: layout) where !PartFiles.coralsIDs.contains(mod) {
                guard PartFiles.isID(mod) else { continue }
                copyMod(mod, from: root, to: url, budget: &budget, wrong: wrong)
            }
            for theme in layout.root.look.theme?.names ?? [] where LayoutLook.isThemeName(theme) {
                copy("themes/\(theme).json", from: root, to: url, budget: &budget, wrong: wrong)
            }
        case .theme(let name):
            copy("themes/\(name).json", from: root, to: url, budget: &budget, wrong: wrong)
        }

        // The recipe, to the root. Missing is said here, where the agent is to write it.
        let recipe = thing.recipePath
        if !copy(recipe, from: root, to: url, rename: ShareRepo.recipe, limit: ShareRepo.recipeBytes, missing: false, budget: &budget, wrong: wrong),
           !findings.contains(where: { $0.path == recipe }) {
            wrong(recipe, "is missing: ask your agent to write it, the brief another agent could build this from with an empty folder")
        }
        // The picture is Coral's to draw, for a layout and a theme as for a mod (`PartsTool.prepareShare`): one beside
        // it in the folder is never shared, so the gallery shows what the shared files draw.
        draft.findings = findings
        return draft
    }

    /// Writes the picture Coral drew into the repo as `preview.png`.
    @discardableResult
    static func setPreview(_ png: Data, in draft: Draft) -> Bool {
        (try? png.write(to: draft.url.appendingPathComponent(ShareRepo.preview), options: .withoutOverwriting)) != nil
    }

    /// `mods/<id>/` without Coral's own files and the recipe (which goes to the root).
    private static func copyMod(_ id: String, from root: Int32, to url: URL, budget: inout ShareRepo.Budget,
                                wrong: (String, String) -> Void) {
        let path = "\(PartFiles.modsName)/\(id)"
        guard !FileManager.default.fileExists(atPath: url.appendingPathComponent(path).path) else { return }
        guard let mods = ShareRepo.openFolder(root, PartFiles.modsName, at: PartFiles.modsName, wrong: wrong) else {
            return wrong(path, "is missing")
        }
        defer { close(mods) }
        guard let mod = ShareRepo.openFolder(mods, id, at: path, wrong: wrong) else { return wrong(path, "is missing") }
        defer { close(mod) }
        let parent = url.appendingPathComponent(PartFiles.modsName, isDirectory: true)
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        ShareRepo.copyFolder(mod, at: path, to: parent.appendingPathComponent(id, isDirectory: true), depth: 1, budget: &budget,
                             skip: [PartFiles.errorName, ShareRepo.recipe, ShareRepo.preview], wrong: wrong)
    }

    /// One file at `path` (`sub/name`) in the config folder, to the same place in the repo or to its root as `rename`.
    @discardableResult
    private static func copy(_ path: String, from root: Int32, to url: URL, rename: String? = nil, limit: Int = ShareRepo.fileBytes,
                             missing: Bool = true, budget: inout ShareRepo.Budget, wrong: (String, String) -> Void) -> Bool {
        var parts = path.split(separator: "/").map(String.init)
        let name = parts.removeLast()
        var dir = dup(root)
        guard dir >= 0 else { return false }
        defer { close(dir) }
        var target = url
        for (at, sub) in parts.enumerated() {
            let place = parts[...at].joined(separator: "/")
            guard let inner = ShareRepo.openFolder(dir, sub, at: place, wrong: wrong) else {
                if missing { wrong(path, "is missing") }
                return false
            }
            close(dir)
            dir = inner
            target.appendPathComponent(sub, isDirectory: true)
        }
        if rename != nil {
            target = url
        } else {
            try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        }
        // Already copied (a theme two layouts name): once is enough.
        if FileManager.default.fileExists(atPath: target.appendingPathComponent(rename ?? name).path) { return true }
        return ShareRepo.copyFile(dir, name, at: path, to: target, limit: limit, rename: rename, budget: &budget,
                                  missing: missing, wrong: wrong)
    }

    // MARK: The scan

    /// Lists what goes public and reads every file of it, and its name, for a key or a token. Run last, after the
    /// picture. It fails closed: a file it can't read, or one that is neither UTF-8 text nor a picture (so the scan
    /// couldn't read it as text: UTF-16, a zip), is a finding. A PNG keeps only the chunks that draw it, so no text
    /// rides along in a compressed chunk.
    static func scan(_ draft: inout Draft) {
        let base = draft.url.resolvingSymlinksInPath().path
        var files: [String] = []
        var secrets: [Secret] = []
        var digests: [String: String] = [:]
        func wrong(_ path: String, _ words: String) { draft.findings.append(ShareRepo.Finding(path: path, words: words)) }
        guard let walker = FileManager.default.enumerator(at: draft.url, includingPropertiesForKeys: [.isRegularFileKey], options: []) else {
            draft.files = []
            draft.secrets = []
            return wrong(".", "Coral couldn't read the copy to check it for keys")
        }
        while let file = walker.nextObject() as? URL {
            let full = file.resolvingSymlinksInPath().path
            guard full.hasPrefix(base + "/") else { continue }
            let path = String(full.dropFirst(base.count + 1))
            // A name goes public too.
            secrets += self.secrets(in: Data(path.utf8), path: path)
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            files.append(path)
            // The copy is Coral's own and bounded (`ShareRepo.totalBytes`).
            guard var data = try? Data(contentsOf: file) else {
                wrong(path, "Coral couldn't read it to check it for keys")
                continue
            }
            if isPNG(data) {
                guard let plain = pngWithoutText(data), (try? plain.write(to: file)) != nil else {
                    wrong(path, "isn't a PNG Coral can read")
                    continue
                }
                data = plain
            } else if !isPicture(data), String(data: data, encoding: .utf8) == nil {
                wrong(path, "isn't UTF-8 text or a picture: a share holds code, text and pictures, and Coral reads each for keys")
                continue
            }
            // A picture is read too: text can ride in one.
            secrets += self.secrets(in: data, path: path)
            digests[path] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        draft.files = files.sorted()
        draft.secrets = secrets.sorted { ($0.path, $0.line) < ($1.path, $1.line) }
        draft.digests = digests
    }

    static func isPNG(_ data: Data) -> Bool { data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) }

    /// A JPEG or a GIF by its first bytes (a PNG is `isPNG`).
    static func isPicture(_ data: Data) -> Bool {
        data.starts(with: [0xFF, 0xD8, 0xFF]) || data.starts(with: Array("GIF87a".utf8)) || data.starts(with: Array("GIF89a".utf8))
    }

    /// The chunks that draw a PNG and say how; every other one (text, compressed text, EXIF, private ones) is left out.
    static let pngChunksKept: Set<String> = ["IHDR", "PLTE", "IDAT", "IEND", "tRNS", "gAMA", "cHRM", "sRGB", "iCCP", "pHYs", "sBIT", "bKGD"]

    /// The PNG with only `pngChunksKept`, or nil when its chunks don't add up.
    static func pngWithoutText(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        var out = Data(bytes[0..<8])
        var at = 8
        while at + 12 <= bytes.count {
            let length = bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }
            guard length <= bytes.count - at - 12 else { return nil }
            let type = String(decoding: bytes[at + 4..<at + 8], as: UTF8.self)
            let end = at + 12 + length
            if pngChunksKept.contains(type) { out.append(contentsOf: bytes[at..<end]) }
            at = end
            if type == "IEND" { return out }
        }
        return nil
    }

    /// A long random-looking run that is all of a data URL's base64 is a picture's bytes, not a key; a named key
    /// still counts. One line only, and only after `data:<type>;base64,`.
    private static let base64Run = try! NSRegularExpression(pattern: #"data:[a-z]+/[a-z0-9.+-]+;base64,[A-Za-z0-9+/=]{16,}"#)

    private static let uuid = try! NSRegularExpression(pattern: #"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"#)

    static func secrets(in data: Data, path: String) -> [Secret] {
        let text = String(decoding: data, as: UTF8.self)
        let found = SecretScan.all(in: text)
        guard !found.isEmpty else { return [] }
        let ns = text as NSString
        let whole = NSRange(location: 0, length: ns.length)
        let pictures = base64Run.matches(in: text, range: whole).map(\.range)
        return found.compactMap { finding in
            if finding.kind == SecretScan.genericKind {
                if pictures.contains(where: { NSIntersectionRange($0, finding.range).length == finding.range.length }) { return nil }
                // An id (`9f1c…-…`), as sample data is keyed: hex in its five groups is no key.
                if uuid.firstMatch(in: text, range: finding.range) != nil { return nil }
            }
            // By scalars, so a Windows line end ("\r\n", one Character) still counts.
            let before = ns.substring(to: finding.range.location)
            let line = before.unicodeScalars.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
            return Secret(path: path, line: line, kind: finding.kind, shown: shown(ns.substring(with: finding.range), kind: finding.kind))
        }
    }

    /// The fixed starts of the kinds `SecretScan` names: the only part of a key shown besides its last four.
    static let knownPrefixes = ["github_pat_", "ghp_", "gho_", "ghu_", "ghs_", "ghr_", "sk_live_", "rk_live_", "sk_test_", "rk_test_",
                                "whsec_", "sb_secret_", "sbp_", "sk-ant-", "sk-proj-", "sk-svcacct-", "sk-admin-", "sk-",
                                "AKIA", "ASIA", "ABIA", "ACCA", "eyJ"]

    /// A key, never whole: its fixed prefix (`ghp_`, `sk_live_`, `AKIA`) and its last four, when it is long enough
    /// that those say little.
    static func shown(_ key: String, kind: String) -> String {
        if kind == "private key" { return "-----BEGIN…" }
        let head = kind == SecretScan.genericKind ? "" : knownPrefixes.first { key.hasPrefix($0) } ?? ""
        let tail = key.count - head.count >= 16 ? String(key.suffix(4)) : ""
        return head + "•••" + tail
    }
}
