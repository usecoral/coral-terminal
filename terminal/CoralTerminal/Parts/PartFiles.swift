import CoralKit
import CoralParts
import CryptoKit
import Darwin
import Foundation

/// A Part as it is on disk (P2.6, docs/36 §7.1, §19): its manifest, its code by path, the blocks of the person's own
/// it names, and its pictures. Everything here was written by a person or by an agent working for them, so it is
/// read as untrusted: nothing is followed, everything has a size.
struct PartSource: Equatable, Sendable {
    var manifest: PartManifest
    /// `part.json` as it is on disk: the check names its lines.
    var manifestData = Data()
    /// The Part's own modules by their path in its folder: `view.js`, `lib/rows.js`.
    var files: [String: String]
    /// The blocks it names that aren't Coral's, by module name: `you/pr-card` (`you/pr-card.tsx` for TypeScript).
    var blocks: [String: String] = [:]
    /// Pictures by their path in the Part: `assets/fish.gif`.
    var assets: [String: Data] = [:]
    /// Read from the app's own bundle (`BundledMods`), never from the person's folder: set only by Coral's code.
    var bundled = false

    /// The view Coral writes for a sample, in plain JavaScript.
    static let entry = "view.js"
    /// The names a view may have (plan P3.9). One of them, and only one, is in a Part's folder and in a block's.
    static let entries = PartCheck.viewFiles

    /// The view this Part's folder has: `view.tsx`, `view.js`, … (`read` makes sure there is exactly one).
    var entryFile: String { PartSource.entries.first { files[$0] != nil } ?? PartSource.entry }
    /// False only for a mod that only changes Claude's working words (SW, docs/36 §6.2): it has no view.
    var hasView: Bool { PartSource.entries.contains { files[$0] != nil } }

    /// The module name of a block of the person's own as the runner takes it: `you/pr-card` for a `view.js`,
    /// `you/pr-card.tsx` for a `view.tsx`, so the runner knows which to turn into JavaScript.
    static func blockKey(_ name: String, view: String) -> String {
        name + (view == entry ? "" : String(view.dropFirst("view".count)))
    }

    /// `you/pr-card` of `you/pr-card.tsx`: the name `mod.json` and an import use.
    static func blockName(_ key: String) -> String { PartModules.stem(key) }

    /// The modules as the runner takes them, under `id` (the Part's own, or the name it is tried under first).
    func modules(as id: String) -> [String: String] {
        var modules = blocks
        for (path, text) in files { modules["\(id)/\(path)"] = text }
        return modules
    }
}

/// Why a Part on disk can't be read.
struct PartProblem: Error, Equatable, Sendable, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}

/// What the window holds of every Part, as Coral writes it into `Parts/.status.json` whenever it changes (P3.2), for
/// `coral-terminal parts status`: whether a save loaded is otherwise known only inside the app.
struct PartsStatus: Codable, Equatable, Sendable {
    struct Part: Codable, Equatable, Sendable {
        enum State: String, Codable, Sendable {
            /// The files on disk are what runs.
            case loaded
            /// The newest save was refused; the version before it still runs and shows.
            case lastGood = "last-good"
            /// Refused, and there is no version before it: nothing shows.
            case error
            /// Loaded, then failed while running or was turned off.
            case stopped
        }

        var state: State
        /// `PartFiles.fingerprint` of the files this says it about: a save Coral hasn't read yet has another.
        var fingerprint: String
        var problem: String?
        /// How many things the check had to say about the version that loaded, none of which kept it out.
        var warnings = 0
        /// The first of them, as the window found them with its own data (`mods check` draws the samples, which may
        /// take another branch). Missing in a file from before.
        var notes: [String]? = nil

        static let notesCap = 8
    }

    /// The app that wrote it. A file left behind by one that ended says nothing about now.
    var pid: Int32
    var parts: [String: Part]
}

/// Reads `Config/mods/<id>/` and writes the files Coral keeps there (`view.error`, `.log`, `.shot.png`). A mod made
/// before M1 may still be in `parts/<id>/` with `part.json`: it loads when `mods/` has none of that name.
///
/// - Every folder and file is opened from its parent without following a link, and must be a plain folder or file
///   this user owns, with one name (no hard link). A link anywhere is a refusal, never a detour: a Part can't make Coral read `~/.ssh` as a
///   picture or send it to the runner as code.
/// - Code: `.js` files in the Part's folder and one level of folders under it, UTF-8, held to the runner's own
///   limits (64 files, 512 KB). Pictures: PNG, JPEG, GIF and SVG in `assets/`, 2 MB each (an SVG 512 KB), 32 at most.
/// - What Coral writes goes into the Part's own folder through the same checked handles, to fixed names.
enum PartFiles {
    static let manifestName = "mod.json"
    /// The manifest's name before M1, read when there is no `mod.json`.
    static let oldManifestName = "part.json"
    /// herdr's name for the folder of mods, and what it was before M1 (`ConfigFolder` moves it once).
    static let modsName = "mods"
    static let oldModsName = "parts"
    static let errorName = "view.error"
    static let logName = ".log"
    /// `parts shot` (P3.2): the Part drawn offscreen. Hidden, so no load reads it.
    static let shotName = PartGuide.shotFile
    /// Beside `parts/`: what the window holds of each Part (`PartsStatus`).
    static let statusName = ".status.json"
    static let manifestBytes = 256 * 1024
    static let assetBytes = 2 * 1024 * 1024
    /// Pictures a mod may carry; the bytes are what is held (2026-12-03, the user: from 32, for herdr's icon sets).
    static let assetCount = 256
    /// All of a Part's pictures together.
    static let assetTotal = 8 * 1024 * 1024
    static let logBytes = 256 * 1024
    static let pictureTypes: Set<String> = ["png", "jpg", "jpeg", "gif", "svg"]
    /// Folders of a Part that hold no code.
    static let notCode: Set<String> = ["assets", "sample"]

    /// A Part's or a block's folder name: lowercase words with dashes. No dot, so `<id>.next` is never a Part.
    static func isID(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, name.utf8.count <= 40 else { return false }
        let plain = { (c: Unicode.Scalar) in ("a"..."z").contains(c) || ("0"..."9").contains(c) }
        return plain(first) && name.unicodeScalars.allSatisfy { plain($0) || $0 == "-" }
    }

    /// A name in `layouts/` that is no layout's, but plain enough for Coral to say why beside it (`<name>.error`):
    /// capitals, an underscore or a dot, as herdr's own layouts may be named (`Pull-Requests.json`). ASCII letters,
    /// digits, dashes, underscores and dots, up to 64, never starting with a dot. It is never read as a layout.
    static func isMisnamedLayout(_ name: String) -> Bool {
        guard !isID(name), let first = name.unicodeScalars.first, first != ".", name.utf8.count <= 64 else { return false }
        return name.unicodeScalars.allSatisfy { c in
            ("a"..."z").contains(c) || ("A"..."Z").contains(c) || ("0"..."9").contains(c) || c == "-" || c == "_" || c == "."
        }
    }

    /// Why a misnamed layout (`isMisnamedLayout`) isn't read, with a name it would load under: its own in lowercase
    /// with dashes, else that with `-2`, never one `taken` (Coral's own, a file already there); else the rule alone.
    static func misnamedLayoutWords(_ name: String, taken: Set<String> = []) -> String {
        let said = "its file's name is no layout's: lowercase letters, digits and dashes, up to 40"
        let plain = String(name.lowercased().map { $0 == "_" || $0 == "." ? "-" : $0 })
        guard let free = [plain, plain + "-2"].first(where: { isID($0) && !taken.contains($0) }) else { return said }
        return said + ". Name it \(free).json, and \(free) in layout.json"
    }

    // MARK: Reading

    /// The ids of the folders in `mods/` and in `parts/` (before M1), sorted, each once. Empty when there is none yet.
    /// Folder names no mod may have: `you/<name>` names the person's own blocks.
    static let reservedIDs: Set<String> = ["you"]
    /// The ids of Coral's own mods (`BundledMods`): a folder of the person's with one of these names never loads, so
    /// nothing in it can take a bundled mod's place, mark or name.
    static let coralsIDs: Set<String> = ["github", "coral-servers", "coral-tab-strip", "coral"]

    /// Whether `mods/` opens: an empty list from `ids` then means there is none, not that it couldn't be read.
    static func modsFolderOpens(in folder: ConfigFolder) -> Bool {
        guard let root = try? folder.open() else { return false }
        defer { close(root) }
        guard let mods = try? openFolder(modsName, in: root) else { return false }
        close(mods)
        return true
    }

    static func ids(in folder: ConfigFolder) -> [String] {
        guard let root = try? folder.open() else { return [] }
        defer { close(root) }
        var ids: Set<String> = []
        for name in [modsName, oldModsName] {
            guard let mods = try? openFolder(name, in: root) else { continue }
            ids.formUnion(names(in: mods).filter(isID))
            close(mods)
        }
        return ids.sorted()
    }

    static func read(_ id: String, in folder: ConfigFolder) throws(PartProblem) -> PartSource {
        guard isID(id) else { throw PartProblem("\(id) is no folder name Coral loads: lowercase letters, digits and dashes") }
        guard !reservedIDs.contains(id) else { throw PartProblem("\(id) is a name Coral keeps for your own blocks: name the folder something else") }
        guard !coralsIDs.contains(id) else { throw PartProblem("\(id) is the name of a mod Coral ships: name the folder something else") }
        guard let root = try? folder.open() else { throw PartProblem("the config folder can't be opened") }
        defer { close(root) }
        let part = try openMod(id, in: root).fd
        defer { close(part) }

        var manifestName = manifestName
        var manifestData = try file(manifestName, in: part, limit: manifestBytes)
        if manifestData == nil, let old = try file(oldManifestName, in: part, limit: manifestBytes) {
            manifestName = oldManifestName
            manifestData = old
        }
        guard let manifestData else { throw PartProblem("\(Self.manifestName) is missing") }
        let manifest: PartManifest
        do {
            manifest = try PartManifest.read(manifestData)
        } catch {
            throw PartProblem("\(manifestName) can't be read: \(reason(error))")
        }
        guard manifest.id == id else { throw PartProblem("\(manifestName) says id \"\(manifest.id)\", its folder is \(id)") }
        // Only Coral's own mods (read from its bundle, never from here) go by GitHub's or Coral's name (I3).
        if AgentSendText.claimsCoral(manifest.name) || manifest.author.map({ AgentSendText.claimsCoral($0.name) }) == true {
            throw PartProblem("\(manifestName): a mod of yours can't be called GitHub or Coral, or say they made it")
        }

        var source = PartSource(manifest: manifest, manifestData: manifestData, files: [:])
        var bytes = 0
        func add(_ name: String, in folder: Int32, as path: String) throws(PartProblem) {
            guard source.files.count < RunnerLimits.files else { throw PartProblem("at most \(RunnerLimits.files) files") }
            guard let data = try file(name, in: folder, limit: RunnerLimits.sourceBytes) else { return }
            bytes += data.count
            guard bytes <= RunnerLimits.sourceBytes else { throw PartProblem("the code is at most \(RunnerLimits.sourceBytes / 1024) KB") }
            guard let text = String(data: data, encoding: .utf8) else { throw PartProblem("\(path) is not UTF-8 text") }
            source.files[path] = text
        }
        func isCode(_ name: String) -> Bool { PartModules.codeEndings.contains { name.hasSuffix($0) } && isModuleWord(name) }
        for name in names(in: part).sorted() where !name.hasPrefix(".") {
            if isCode(name) {
                try add(name, in: part, as: name)
            } else if isID(name), !notCode.contains(name), let sub = try? openFolder(name, in: part) {
                defer { close(sub) }
                for inner in names(in: sub).sorted() where isCode(inner) {
                    try add(inner, in: sub, as: "\(name)/\(inner)")
                }
            }
        }
        let views = PartSource.entries.filter { source.files[$0] != nil }
        // A mod that only changes Claude's working words needs none (SW, docs/36 §6.2).
        guard !views.isEmpty || manifest.onlyChangesWords else { throw PartProblem("view.tsx or view.js is missing") }
        guard views.count <= 1 else { throw PartProblem("\(views.joined(separator: " and ")) are both here: keep one") }
        // A herdr mod's entry an earlier Coral wrote is this build's (P8.9): its file on disk stays as it is.
        if source.files[HerdrMod.main] != nil, let view = source.files[PartSource.entry], view.hasPrefix(HerdrMod.entryMark),
           let herdr = try file(HerdrMod.herdrManifest, in: part, limit: manifestBytes),
           let now = HerdrMod.refreshed(view: view, files: source.files.keys, hasHerdrManifest: !herdr.isEmpty) {
            source.files[PartSource.entry] = now
        }
        // One module, one file: `lib/rows.ts` beside `lib/rows.tsx` (or `.js`) would be found one way here and
        // another by tsc.
        if let clash = PartModules.clashes(source.files.keys).first {
            throw PartProblem("\(clash.joined(separator: " and ")) are both here: keep one")
        }

        // The person's own blocks it names: `you/pr-card` is `blocks/pr-card/view.js`.
        for name in manifest.blocks.keys.sorted() where !name.hasPrefix("coral/") {
            let words = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard words.count == 2, words[0] == "you", isID(words[1]) else {
                throw PartProblem("block \(name): only Coral's blocks and your own (you/<name>) load in this build")
            }
            let blocks = try openFolder("blocks", in: root)
            defer { close(blocks) }
            let block: Int32
            do throws(PartProblem) {
                block = try openFolder(words[1], in: blocks)
            } catch {
                throw PartProblem("blocks/\(words[1]): \(error.description)")
            }
            defer { close(block) }
            var found: [(view: String, data: Data)] = []
            for view in PartSource.entries {
                if let data = try file(view, in: block, limit: RunnerLimits.sourceBytes) { found.append((view, data)) }
            }
            guard let (view, data) = found.first else { throw PartProblem("blocks/\(words[1])/view.tsx or view.js is missing") }
            guard found.count == 1 else {
                throw PartProblem("blocks/\(words[1]): \(found.map(\.view).joined(separator: " and ")) are both here: keep one")
            }
            bytes += data.count
            guard bytes <= RunnerLimits.sourceBytes, source.files.count + source.blocks.count < RunnerLimits.files else {
                throw PartProblem("with its blocks, at most \(RunnerLimits.files) files and \(RunnerLimits.sourceBytes / 1024) KB")
            }
            guard let text = String(data: data, encoding: .utf8) else { throw PartProblem("blocks/\(words[1])/\(view) is not UTF-8 text") }
            source.blocks[PartSource.blockKey(name, view: view)] = text
        }

        if let assets = try? openFolder("assets", in: part) {
            defer { close(assets) }
            for name in names(in: assets).sorted() where !name.hasPrefix(".") {
                guard pictureTypes.contains((name as NSString).pathExtension.lowercased()) else { continue }
                guard source.assets.count < assetCount else { throw PartProblem("at most \(assetCount) pictures") }
                if let data = try file(name, in: assets, limit: assetBytes) { source.assets["assets/\(name)"] = data }
                guard source.assets.values.reduce(0, { $0 + $1.count }) <= assetTotal else {
                    throw PartProblem("the pictures are at most \(assetTotal / 1024 / 1024) MB together")
                }
            }
        }
        return source
    }

    /// What `read` would come to, as one value that changes when anything `read` looks at does: the Part is loaded
    /// again only then, so Coral's own writes into the folder (`view.error`, `.log`) start nothing.
    static func fingerprint(_ result: Result<PartSource, PartProblem>) -> String {
        guard case .success(let source) = result else {
            if case .failure(let problem) = result { return "problem:" + problem.description }
            return ""
        }
        var hash = SHA256()
        func feed(_ name: String, _ data: Data) {
            hash.update(data: Data("\(name.utf8.count):\(name):\(data.count):".utf8))
            hash.update(data: data)
        }
        feed("manifest", (try? JSONEncoder.sorted.encode(source.manifest)) ?? Data())
        for (name, text) in source.files.sorted(by: { $0.key < $1.key }) { feed("file:" + name, Data(text.utf8)) }
        for (name, text) in source.blocks.sorted(by: { $0.key < $1.key }) { feed("block:" + name, Data(text.utf8)) }
        for (name, data) in source.assets.sorted(by: { $0.key < $1.key }) { feed("asset:" + name, data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: What Coral writes into a Part's folder

    /// Writes `view.error`, or removes it when `text` is nil (§8.4). Best effort: a Part whose folder can't be
    /// written still shows its error in the pane.
    static func setError(_ text: String?, for id: String, in folder: ConfigFolder) {
        guard isID(id), let part = try? openPart(id, in: folder) else { return }
        defer { close(part) }
        guard let text else {
            unlinkat(part, errorName, 0)
            return
        }
        replace(errorName, in: part, with: Data(text.utf8.prefix(64 * 1024)))
    }

    /// Adds to the Part's `.log` (§8.5), after the time it was written; starts it over when it would pass 256 KB.
    /// With the time, a refusal of an earlier version never reads as the one that runs now (G2, 2026-11-15).
    /// Coral's own `text` is one record, one line: a newline inside it (a mod's words in a reason) is written as a
    /// visible `\n`, so nothing of a mod's can start a line that reads as Coral's. A trailing newline is only the end.
    /// `console`: what the mod's own code printed, a line each, marked `console: ` so it can never pass for Coral's.
    static func log(_ text: String, for id: String, in folder: ConfigFolder, at now: Date = Date(), console: Bool = false) {
        guard !text.isEmpty else { return }
        append(timed(text, at: now, console: console), for: id, in: folder)
    }

    /// Several of Coral's records written at once, a line each, in this order.
    static func log(lines: [String], for id: String, in folder: ConfigFolder, at now: Date = Date()) {
        guard !lines.isEmpty else { return }
        append(lines.map { timed($0, at: now) }.joined(), for: id, in: folder)
    }

    private static func append(_ text: String, for id: String, in folder: ConfigFolder) {
        guard isID(id), let part = try? openPart(id, in: folder) else { return }
        defer { close(part) }
        let fd = openat(part, logName, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var info = stat()
        // One name only: a second name for a file elsewhere (a hard link to `~/.zshrc`) is never written to.
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1 else { return }
        let data = Data(text.utf8.prefix(logBytes / 4))
        if Int(info.st_size) + data.count > logBytes { ftruncate(fd, 0) }
        write(data, to: fd)
    }

    /// `text` after `now` in ISO 8601 with the local offset (`2026-11-15T14:51:03+02:00`): Coral's as one line, a
    /// mod's console output a line each after `console: `. What would move a terminal's cursor, set its title or turn
    /// text around (CR, ESC and the other controls, C1, U+2028/2029, bidi controls) is written as a visible `\u{…}`:
    /// an agent that cats the file reads what is there.
    static func timed(_ text: String, at now: Date, console: Bool = false) -> String {
        // Gregorian and fixed digits whatever the person's calendar and locale.
        let stamp = now.formatted(Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: .current)) + " " + (console ? "console: " : "")
        let body = text.hasSuffix("\n") ? text.dropLast() : Substring(text)
        guard console else { return stamp + visible(body) + "\n" }
        return body.split(separator: "\n", omittingEmptySubsequences: false).map { stamp + visible($0) + "\n" }.joined()
    }

    /// `line` with every character that could hide or move text written as `\u{…}`. A tab stays.
    static func visible(_ line: Substring) -> String {
        var out = String.UnicodeScalarView()
        for scalar in line.unicodeScalars {
            let v = scalar.value
            let hidden = (v < 0x20 && v != 0x09) || (0x7F...0x9F).contains(v) || v == 0x2028 || v == 0x2029
                || scalar.properties.generalCategory == .format
            if v == 0x0A { out.append(contentsOf: "\\n".unicodeScalars) } else if hidden { out.append(contentsOf: "\\u{\(String(v, radix: 16, uppercase: true))}".unicodeScalars) } else { out.append(scalar) }
        }
        return String(out)
    }

    static func errorText(for id: String, in folder: ConfigFolder) -> String? {
        guard isID(id), let part = try? openPart(id, in: folder) else { return nil }
        defer { close(part) }
        return (try? file(errorName, in: part, limit: 64 * 1024)).flatMap { $0 }.flatMap { String(data: $0, encoding: .utf8) }
    }

    /// Where a mod's folder is: `mods/<id>`, or `parts/<id>` for one from before M1. Nil when there is none.
    static func modURL(_ id: String, in folder: ConfigFolder) -> URL? {
        guard isID(id), let root = try? folder.open() else { return nil }
        defer { close(root) }
        guard let (fd, mods) = try? openMod(id, in: root) else { return nil }
        close(fd)
        return folder.url.appendingPathComponent("\(mods)/\(id)", isDirectory: true)
    }

    /// Whether `mods/<id>` (or `parts/<id>`) is there at all, as a plain folder of this user's.
    static func exists(_ id: String, in folder: ConfigFolder) -> Bool {
        guard isID(id), let part = try? openPart(id, in: folder) else { return false }
        close(part)
        return true
    }

    /// The Part's `.log` as it is now, or nil when there is none.
    static func logText(for id: String, in folder: ConfigFolder) -> String? {
        guard isID(id), let part = try? openPart(id, in: folder) else { return nil }
        defer { close(part) }
        return (try? file(logName, in: part, limit: logBytes * 2)).flatMap { $0 }.map { String(decoding: $0, as: UTF8.self) }
    }

    /// Writes the Part's picture (`.shot.png`) into its folder and gives its path, or nil when it couldn't.
    static func setShot(_ png: Data, for id: String, in folder: ConfigFolder) -> String? {
        guard isID(id), let root = try? folder.open() else { return nil }
        defer { close(root) }
        guard let (part, mods) = try? openMod(id, in: root) else { return nil }
        defer { close(part) }
        guard replace(shotName, in: part, with: png) else { return nil }
        return folder.url.appendingPathComponent("\(mods)/\(id)/\(shotName)").path
    }

    /// Writes `.status.json` beside `mods/`, or removes it when `status` is nil. Best effort, like `view.error`.
    static func setStatus(_ status: PartsStatus?, in folder: ConfigFolder) {
        guard let root = try? folder.open() else { return }
        defer { close(root) }
        guard let status, let data = try? JSONEncoder.sorted.encode(status) else {
            unlinkat(root, statusName, 0)
            return
        }
        replace(statusName, in: root, with: data)
    }

    /// What `.status.json` says. Anyone who can write the config folder can write this file: it is read as a note
    /// for the agent that asks, never as a fact Coral acts on.
    static func status(in folder: ConfigFolder) -> PartsStatus? {
        guard let root = try? folder.open() else { return nil }
        defer { close(root) }
        return (try? file(statusName, in: root, limit: 1024 * 1024)).flatMap { $0 }.flatMap { try? JSONDecoder().decode(PartsStatus.self, from: $0) }
    }

    /// Sets `mods/<id>/` aside as `mods/<id>.previous` (an older one moved out of the way, never removed), so it no
    /// longer loads and nothing in it is lost: "Back to Coral's tab bar" (P4.6 c, docs/36 §10.5). True when it was
    /// there and is set aside; false when there was none.
    static func setModAside(_ id: String, in folder: ConfigFolder) -> Bool {
        guard isID(id), let root = try? folder.open() else { return false }
        defer { close(root) }
        guard let mods = try? openFolder(modsName, in: root) else { return false }
        defer { close(mods) }
        var info = stat()
        guard fstatat(mods, id, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return false }
        // What moves, read before it moves and noted only once it has (History's `Who: you`).
        let files = HistoryOwnWrites.files(under: "\(modsName)/\(id)", in: folder)
        guard ConfigFolder.setAside(id, in: mods) else { return false }
        HistoryOwnWrites.moved(folder, from: "\(modsName)/\(id)", to: "\(modsName)/\(id).previous", files: files)
        return true
    }

    /// Undoes `setModAside`: `mods/<id>.previous` back to `mods/<id>`, only while nothing has taken that name since.
    @discardableResult
    static func bringModBack(_ id: String, in folder: ConfigFolder) -> Bool {
        guard isID(id), let root = try? folder.open() else { return false }
        defer { close(root) }
        guard let mods = try? openFolder(modsName, in: root) else { return false }
        defer { close(mods) }
        let files = HistoryOwnWrites.files(under: "\(modsName)/\(id).previous", in: folder)
        guard renameatx_np(mods, id + ".previous", mods, id, UInt32(RENAME_EXCL)) == 0 else { return false }
        HistoryOwnWrites.moved(folder, from: "\(modsName)/\(id).previous", to: "\(modsName)/\(id)", files: files)
        return true
    }

    /// `Config/mods/`, made when missing: where a mod's folder goes.
    static func modsURL(in folder: ConfigFolder) -> URL? {
        guard let root = try? folder.open() else { return nil }
        defer { close(root) }
        if mkdirat(root, modsName, 0o700) != 0, errno != EEXIST { return nil }
        // A real folder of this user's, not a link to one.
        guard let mods = try? openFolder(modsName, in: root) else { return nil }
        close(mods)
        return folder.url.appendingPathComponent(modsName, isDirectory: true)
    }

    /// A path FSEvents names that is one of the files Coral itself writes: into a Part's folder, or the guide and the
    /// types beside `mods/`.
    static func isCoralsOwn(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        let own = [logName, errorName, shotName, statusName, PartGuide.guideFile, PartGuide.builtInsFile, PartGuide.typesFile, PartGuide.tsconfigFile]
        // What was clicked over a layout (`layouts/.state/`, L4) is Coral's own write too.
        if isCoralsOwnLayoutState(path) { return true }
        return own.contains(name) || (name.hasSuffix(".tmp") && own.contains { name.hasPrefix(".\($0).") })
    }

    /// A path FSEvents names that is the guide or the types themselves.
    static func isGuide(_ path: String) -> Bool {
        [PartGuide.guideFile, PartGuide.builtInsFile, PartGuide.typesFile, PartGuide.tsconfigFile].contains((path as NSString).lastPathComponent)
    }

    /// Writes the guide and the types an agent reads before it makes a Part (P3.1, docs/36 §13.4) into the Parts
    /// folder, each only when it differs from what is there, so a start that changes nothing touches no file. A
    /// link or anything else in a file's place is replaced, never written through. False when one couldn't be
    /// written. `builtIns`: `CORAL.md`, what Coral already does (`CoralBuiltIns`); nil leaves it as it is.
    @discardableResult
    static func writeGuide(_ host: PartGuide.Host, builtIns: String? = nil, in folder: ConfigFolder) -> Bool {
        guard let root = try? folder.open() else { return false }
        defer { close(root) }
        var written = true
        var files = [(PartGuide.guideFile, PartGuide.agentsMarkdown(host)), (PartGuide.typesFile, PartGuide.types()),
                     (PartGuide.tsconfigFile, PartGuide.tsconfig())]
        if let builtIns { files.append((PartGuide.builtInsFile, builtIns)) }
        for (name, text) in files {
            let data = Data(text.utf8)
            if (try? file(name, in: root, limit: 1024 * 1024)) == data { continue }
            if !replace(name, in: root, with: data) { written = false }
        }
        if !writeOwnCopies(in: root) { written = false }
        return written
    }

    /// Beside `mods/`: copies of Coral's own pieces drawn from files (P4.6 c), for an agent to read and copy into
    /// `mods/<id>-edited/`, as `layouts/coral.json` is for a layout. Coral's to write; what loads is the bundle's own.
    static let ownCopiesName = "coral"

    private static func writeOwnCopies(in root: Int32) -> Bool {
        guard let bundle = BundledMods.folder else { return true }
        if mkdirat(root, ownCopiesName, 0o700) != 0, errno != EEXIST { return false }
        guard let own = try? openFolder(ownCopiesName, in: root) else { return false }
        defer { close(own) }
        var written = true
        for id in RunnerLimits.coralsOwn.sorted() {
            if mkdirat(own, id, 0o700) != 0, errno != EEXIST { written = false; continue }
            guard let piece = try? openFolder(id, in: own) else { written = false; continue }
            defer { close(piece) }
            for name in [manifestName, "view.tsx"] {
                guard let data = try? Data(contentsOf: bundle.appendingPathComponent("\(id)/\(name)")) else { continue }
                if (try? file(name, in: piece, limit: 1024 * 1024)) == data { continue }
                if !replace(name, in: piece, with: data) { written = false }
            }
        }
        return written
    }

    /// What the guide says about this build: where the folder is and the limits a Part is held to here.
    @MainActor static func guideHost(for folder: ConfigFolder) -> PartGuide.Host {
        PartGuide.Host(folder: folder.url.path, show: "The person shows it from the menu bar: Sample › Mods › its name. It opens in the right pane of the tab in front.",
                       command: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/coral-terminal").resolvingSymlinksInPath().path,
                       // A folder that isn't this build's own (Debug: -SampleConfigFolder, a test) goes with every command.
                       namesFolder: folder.url.standardizedFileURL.path != AgentGuard.appSupportFolder.appendingPathComponent(ConfigFolder.name).standardizedFileURL.path,
                       callMs: Int(RunnerLimits.callBudgetMs), loadMs: Int(RunnerLimits.loadBudgetMs),
                       memoryMB: RunnerLimits.memoryBytes / 1024 / 1024, files: RunnerLimits.files, sourceKB: RunnerLimits.sourceBytes / 1024,
                       stateKB: RunnerLimits.stateBytes / 1024, pictures: assetCount, pictureMB: assetBytes / 1024 / 1024,
                       places: places)
    }

    /// What the guide says of the window's places (P4.1): each number is the one the window itself reads.
    @MainActor static var places: PartGuide.Places {
        func whole(_ range: ClosedRange<CGFloat>) -> ClosedRange<Int> { Int(range.lowerBound)...Int(range.upperBound) }
        var places = PartGuide.Places(
            layouts: CoralLayout.builtIn.map(\.name), edited: YoursLayout.suffix, chosen: ConfigFolder.File.layout.rawValue,
            sidebarHeight: whole(YoursSection.heights), sidebarHeightUnset: Int(YoursSection.height),
            chips: CoralLayout.limits[.topbar] ?? 0, chipWidth: whole(YoursPopover.widths),
            stripHeight: whole(LayoutStrip.heights), stripHeightUnset: Int(LayoutStrip.height), strips: CoralLayout.limits[.statusbar] ?? 0,
            panelWidth: whole(YoursPanel.widths), panelHeight: whole(YoursPanel.heights))
        // The pieces the window draws from a tree (P4.2 L2), in the order a file would list them.
        places.treePieces = CoralLayout.bigPieces.compactMap(\.name)
        // The bar's own items as blocks (L5), with the numbers the window picks each one's form by.
        places.treeItems = LayoutPiece.all.compactMap(\.name)
        places.treeItemLeast = "\(Int(LayoutPiece.least.width)) × \(Int(LayoutPiece.least.height))"
        places.treeItemSmall = Int(LayoutPiece.button)
        places.treeItemRail = Int(LayoutPiece.railMost)
        places.treeItemForms = "`coral/needs-you` is the bell with its count beside it from \(Int(LayoutPiece.needsWide)) wide, and on the bell's corner under that. "
            + "`coral/search` is the field from \(Int(LayoutPiece.fieldLeast)) wide (its key hint from \(Int(LayoutPiece.fieldKeys)), \(Int(LayoutPiece.fieldMost)) at most) and a button under that. "
            + "`coral/tab-strip` is the strip of tabs from \(Int(LayoutPiece.stripLeast.width)) × \(Int(LayoutPiece.stripLeast.height)), a chip with the open tab's name from \(Int(LayoutPiece.chipLeast)) wide, "
            + "the folded sidebar's marks in a block \(Int(LayoutPiece.columnLeast.width)) to \(Int(LayoutPiece.chipLeast) - 1) wide and \(Int(LayoutPiece.columnLeast.height)) tall or more, and the open project's square in anything less; "
            + "the chip and the square list the open project's tabs and the projects. "
            + "`coral/usage` is the ring of what's left with the tool and its percent beside it from \(Int(LayoutPiece.usageWide)) wide, and the ring alone under that. "
            + "`coral/updates` is there only while a newer version of an agent is out: the agents' marks with their count from \(Int(LayoutPiece.countWide)) wide, the marks alone under that. "
            + "The other five are a button each, servers and connections with their count from \(Int(LayoutPiece.countWide)) wide."
        places.treeDepth = LayoutNode.depthLimit
        places.treeNodes = LayoutNode.nodeLimit
        places.treeViews = LayoutNode.viewLimit
        places.treeColors = LayoutColor.names
        places.treePictures = LayoutPaint.pictureLimit
        places.treeButtons = "\(Int(TopBar.lightsWidth)) × \(Int(TopBar.height))"
        places.treePictureMB = backgroundBytes / 1024 / 1024
        places.treePictureMegapixels = PartPictures.backgroundPixels / 1_000_000
        places.headerActions = PaneHeaderAction.actions
        places.menuActions = TerminalMenuAction.actions
        places.noticeActions = NoticeAction.actions
        places.paneRadius = Int(LayoutPaneFrame.radiusLimit)
        places.headerHeight = Int(LayoutPaneFrame.Header.heights.lowerBound)...Int(LayoutPaneFrame.Header.heights.upperBound)
        places.lookColors = LayoutLook.colorNames.filter { !$0.hasPrefix("ansi") }
        places.lookFontSizes = Int(LayoutLook.fontSizes.lowerBound)...Int(LayoutLook.fontSizes.upperBound)
        places.lookPadding = Int(LayoutLook.paddingLimit)
        places.lookFontMB = fontBytes / 1024 / 1024
        places.lookFonts = fontCount
        places.treeSideWidths = Int(LayoutFrames.sideWidths.lowerBound)...Int(LayoutFrames.sideWidths.upperBound)
        places.treeDragLeast = Int(LayoutFrames.dragLeast)
        places.floatsPerNode = LayoutFloat.perNode
        places.floatPeek = Int(LayoutFloat.peeks.lowerBound)...Int(LayoutFloat.peeks.upperBound)
        return places
    }

    // MARK: Layouts (P4.1)

    static let layoutsName = "layouts"
    /// A layout file may be this large.
    static let layoutBytes = 64 * 1024

    /// `Parts/layouts/`, made when missing: where layout files go.
    static func layoutsURL(in folder: ConfigFolder) -> URL? {
        guard let layouts = try? openLayouts(in: folder) else { return nil }
        close(layouts)
        return folder.url.appendingPathComponent(layoutsName, isDirectory: true)
    }

    /// `layouts/<name>.json`, or nil when it isn't there. Read as a Part's files are: a plain file of this user's with
    /// one name, never through a link.
    static func layout(_ name: String, in folder: ConfigFolder) throws(PartProblem) -> Data? {
        guard isID(name) else { throw PartProblem("\(name) is no layout's name") }
        guard let layouts = try? openLayouts(in: folder) else { throw PartProblem("the layouts folder can't be opened") }
        defer { close(layouts) }
        return try file(name + ".json", in: layouts, limit: layoutBytes)
    }

    /// Writes `layouts/<name>.json`, only when it differs from what is there. A link in its place is replaced.
    @discardableResult
    static func setLayout(_ text: String, name: String, in folder: ConfigFolder) -> Bool {
        guard isID(name), let layouts = try? openLayouts(in: folder) else { return false }
        defer { close(layouts) }
        let data = Data(text.utf8)
        if (try? file(name + ".json", in: layouts, limit: layoutBytes)) == data { return true }
        guard replace(name + ".json", in: layouts, with: data) else { return false }
        HistoryOwnWrites.wrote(folder, "\(layoutsName)/\(name).json", data: data)
        return true
    }

    /// `layouts/<name>.error`: why the file was refused, for the agent that wrote it; nil removes it.
    static func setLayoutError(_ text: String?, name: String, in folder: ConfigFolder) {
        guard isID(name) || isMisnamedLayout(name), let layouts = try? openLayouts(in: folder) else { return }
        defer { close(layouts) }
        if let text {
            if (try? file(name + ".error", in: layouts, limit: layoutBytes)) == Data(text.utf8) { return }
            replace(name + ".error", in: layouts, with: Data(text.utf8))
        } else {
            unlinkat(layouts, name + ".error", 0)
        }
    }

    /// Sets `layouts/<name>.json` aside as `<name>.json.previous`: "Back to Coral's own". True when none is left.
    @discardableResult
    static func setLayoutAside(_ name: String, in folder: ConfigFolder) -> Bool {
        guard isID(name), let layouts = try? openLayouts(in: folder) else { return false }
        defer { close(layouts) }
        // What was clicked over it goes with it (L4): another layout that takes the name later starts as its file says.
        forgetLayoutState(name, in: layouts)
        guard ConfigFolder.setAside(name + ".json", in: layouts) else { return false }
        HistoryOwnWrites.wrote(folder, "\(layoutsName)/\(name).json", data: nil)
        return true
    }

    /// Takes `layouts/<name>.json` away: Undo of the change that made it. True when none is left.
    @discardableResult
    static func removeLayout(_ name: String, in folder: ConfigFolder) -> Bool {
        guard isID(name), let layouts = try? openLayouts(in: folder) else { return false }
        defer { close(layouts) }
        forgetLayoutState(name, in: layouts)
        guard unlinkat(layouts, name + ".json", 0) == 0 || errno == ENOENT else { return false }
        HistoryOwnWrites.wrote(folder, "\(layoutsName)/\(name).json", data: nil)
        return true
    }

    /// Moves `layouts/<name>.json` to the Trash: the person's Remove in Settings. Only a plain file of this user's goes,
    /// never through a link; what was clicked over it and its reason go with it. True when none is left.
    @discardableResult
    static func trashLayout(_ name: String, in folder: ConfigFolder,
                            trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) -> Bool {
        guard isID(name), let layouts = try? openLayouts(in: folder) else { return false }
        defer { close(layouts) }
        let file = name + ".json"
        var info = stat()
        if fstatat(layouts, file, &info, AT_SYMLINK_NOFOLLOW) != 0 { return errno == ENOENT }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid() else { return false }
        do {
            try trash(folder.url.appendingPathComponent(layoutsName, isDirectory: true).appendingPathComponent(file))
        } catch {
            return false
        }
        forgetLayoutState(name, in: layouts)
        unlinkat(layouts, name + ".error", 0)
        HistoryOwnWrites.wrote(folder, "\(layoutsName)/\(file)", data: nil)
        return true
    }

    /// `layouts/.state/`: what was clicked and dragged over each layout (L4), kept beside the layouts as herdr keeps
    /// its own. Coral's to write; nobody edits these.
    static let layoutStateName = ".state"

    /// `layouts/.state/<name>.json`, or nil when there is none or it can't be read: a plain file of this user's in a
    /// plain folder of theirs, never through a link.
    static func layoutState(_ name: String, in folder: ConfigFolder) -> Data? {
        guard isID(name), let layouts = try? openLayouts(in: folder) else { return nil }
        defer { close(layouts) }
        guard let state = openLayoutState(in: layouts) else { return nil }
        defer { close(state) }
        return try? file(name + ".json", in: state, limit: LayoutClicks.keptBytes)
    }

    /// Takes away what was kept for `name`, with `layouts/` open.
    private static func forgetLayoutState(_ name: String, in layouts: Int32) {
        guard let state = openLayoutState(in: layouts) else { return }
        defer { close(state) }
        unlinkat(state, name + ".json", 0)
    }

    /// Writes `layouts/.state/<name>.json`, only when it differs from what is there; nil takes it away. The folder is
    /// made when the first one is kept.
    static func setLayoutState(_ data: Data?, name: String, in folder: ConfigFolder) {
        guard isID(name), let layouts = try? openLayouts(in: folder) else { return }
        defer { close(layouts) }
        if data != nil, mkdirat(layouts, layoutStateName, 0o700) != 0, errno != EEXIST { return }
        guard let state = openLayoutState(in: layouts) else { return }
        defer { close(state) }
        guard let data else {
            unlinkat(state, name + ".json", 0)
            return
        }
        guard data.count <= LayoutClicks.keptBytes, (try? file(name + ".json", in: state, limit: LayoutClicks.keptBytes)) != data else { return }
        replace(name + ".json", in: state, with: data)
    }

    /// How many layouts the list holds: herdr's whole gallery had 130 on 2026-11-12, one person's folder far fewer.
    static let layoutCount = 128

    /// What `layouts/` holds, read in one pass with the folder opened once: every layout file by its name (without
    /// `.json`, plain ids only) with what tells a changed file from an unchanged one, and the names that have a
    /// reason (`<name>.error`) beside them. Nothing is opened or followed: a link is stamped as the link it is.
    struct LayoutListing: Equatable {
        /// A file as `lstat` sees it: another inode, size, time or kind is another file to read.
        struct Stamp: Equatable, Sendable {
            var inode: UInt64
            var size: Int64
            var seconds: Int
            var nanoseconds: Int
            var mode: UInt16
        }

        var files: [String: Stamp] = [:]
        var reasons: Set<String> = []
        /// The `.json` files whose names are no layout's (`isMisnamedLayout`): never read, said beside.
        var misnamed: Set<String> = []
    }

    static func layoutListing(in folder: ConfigFolder) -> LayoutListing {
        guard let layouts = try? openLayouts(in: folder) else { return LayoutListing() }
        defer { close(layouts) }
        var listing = LayoutListing()
        // Far more than the list holds, so a few hundred stray files can't crowd a layout out of the listing.
        for name in names(in: layouts, limit: 4096) {
            if name.hasSuffix(".error") {
                let id = String(name.dropLast(6))
                if isID(id) || isMisnamedLayout(id) { listing.reasons.insert(id) }
                continue
            }
            guard name.hasSuffix(".json") else { continue }
            let id = String(name.dropLast(5))
            var info = stat()
            guard isID(id) else {
                if isMisnamedLayout(id), fstatat(layouts, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { listing.misnamed.insert(id) }
                continue
            }
            guard fstatat(layouts, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            listing.files[id] = LayoutListing.Stamp(inode: UInt64(info.st_ino), size: Int64(info.st_size), seconds: info.st_mtimespec.tv_sec,
                                                    nanoseconds: info.st_mtimespec.tv_nsec, mode: UInt16(info.st_mode))
        }
        return listing
    }

    // MARK: Pictures a layout paints with (P4.2 L6, docs/36 §10.7)

    /// `Parts/backgrounds/`: pictures a layout's `background` names. Coral never makes it or writes there.
    static let backgroundsName = "backgrounds"
    /// A picture there may be this large: a photo from a camera.
    static let backgroundBytes = 16 * 1024 * 1024

    /// What tells one version of `backgrounds/<name>` from another without opening it; nil when nothing is there.
    static func backgroundStamp(_ name: String, in folder: ConfigFolder) -> LayoutListing.Stamp? {
        guard LayoutPicture.isFileName(name), let root = try? folder.open() else { return nil }
        defer { close(root) }
        guard let backgrounds = try? openFolder(backgroundsName, in: root) else { return nil }
        defer { close(backgrounds) }
        var info = stat()
        guard fstatat(backgrounds, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        return LayoutListing.Stamp(inode: UInt64(info.st_ino), size: Int64(info.st_size), seconds: info.st_mtimespec.tv_sec,
                                   nanoseconds: info.st_mtimespec.tv_nsec, mode: UInt16(info.st_mode))
    }

    /// `backgrounds/<name>`: its bytes, read as a layout's own file is: a plain file of this user's with one name,
    /// in a folder of theirs, never through a link. Nil when it isn't there or is anything else.
    static func background(_ name: String, in folder: ConfigFolder) -> Data? {
        guard LayoutPicture.isFileName(name), let root = try? folder.open() else { return nil }
        defer { close(root) }
        guard let backgrounds = try? openFolder(backgroundsName, in: root) else { return nil }
        defer { close(backgrounds) }
        return (try? file(name, in: backgrounds, limit: backgroundBytes)) ?? nil
    }

    // MARK: A look's themes and fonts (P4.2 L7, docs/36 §10.9)

    /// `Parts/themes/`: the theme files a layout's `theme` names. Coral makes it only to leave a reason there.
    static let themesName = "themes"
    /// `fonts/`, beside `layouts/` and in a view's own folder: the font files a look brings.
    static let fontsName = "fonts"
    /// A font file may be this large, and a look loads this many: herdr ships five of 126 KB to 2.5 MB.
    static let fontBytes = 8 * 1024 * 1024
    static let fontCount = 16
    static let fontTypes: Set<String> = ["ttf", "otf"]

    private static func stamp(_ name: String, in folder: Int32) -> LayoutListing.Stamp? {
        var info = stat()
        guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        return LayoutListing.Stamp(inode: UInt64(info.st_ino), size: Int64(info.st_size), seconds: info.st_mtimespec.tv_sec,
                                   nanoseconds: info.st_mtimespec.tv_nsec, mode: UInt16(info.st_mode))
    }

    /// A folder some names deep under the config folder, each step a plain folder of this user's, never a link.
    /// `["mods", id, …]` is a mod's folder wherever it is (`openMod`).
    private static func openPath(_ path: [String], in folder: ConfigFolder) -> Int32? {
        guard var at = try? folder.open() else { return nil }
        var path = path[...]
        if path.count >= 2, path.first == modsName {
            let mod = try? openMod(path[path.startIndex + 1], in: at).fd
            close(at)
            guard let mod else { return nil }
            at = mod
            path = path.dropFirst(2)
        }
        for name in path {
            let next = try? openFolder(name, in: at)
            close(at)
            guard let next else { return nil }
            at = next
        }
        return at
    }

    /// What tells one version of `themes/<name>.json` from another without opening it; nil when nothing is there.
    static func themeStamp(_ name: String, in folder: ConfigFolder) -> LayoutListing.Stamp? {
        guard LayoutLook.isThemeName(name), let themes = openPath([themesName], in: folder) else { return nil }
        defer { close(themes) }
        return stamp(name + ".json", in: themes)
    }

    /// `themes/<name>.json`, or nil when it isn't there. Read as a layout's file is: a plain file of this user's with
    /// one name, never through a link, 64 KB at most.
    static func theme(_ name: String, in folder: ConfigFolder) throws(PartProblem) -> Data? {
        guard LayoutLook.isThemeName(name) else { throw PartProblem("\(name) is no theme's name") }
        guard let themes = openPath([themesName], in: folder) else { return nil }
        defer { close(themes) }
        return try file(name + ".json", in: themes, limit: LookTheme.bytes)
    }

    /// The names of the theme files in `themes/` (`<name>.json` with a theme's name), sorted; empty when there is no
    /// such folder. Only names: each is read as `theme(_:in:)` reads it.
    static func themeNames(in folder: ConfigFolder) -> [String] {
        guard let themes = openPath([themesName], in: folder) else { return [] }
        defer { close(themes) }
        return names(in: themes, limit: 256).compactMap { file in
            guard file.hasSuffix(".json") else { return nil }
            let name = String(file.dropLast(5))
            return LayoutLook.isThemeName(name) ? name : nil
        }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// `themes/<name>.error`: why a theme a layout names didn't load, for the agent that wrote it; nil removes it.
    /// The folder is made for a reason, never for nothing.
    static func setThemeError(_ text: String?, name: String, in folder: ConfigFolder) {
        guard LayoutLook.isThemeName(name), let root = try? folder.open() else { return }
        defer { close(root) }
        if text != nil, mkdirat(root, themesName, 0o700) != 0, errno != EEXIST { return }
        guard let themes = try? openFolder(themesName, in: root) else { return }
        defer { close(themes) }
        if let text {
            if (try? file(name + ".error", in: themes, limit: layoutBytes)) == Data(text.utf8) { return }
            replace(name + ".error", in: themes, with: Data(text.utf8))
        } else {
            unlinkat(themes, name + ".error", 0)
        }
    }

    /// A new theme file under the first free of `base`, `base-2`, `base-3`… that `taken` leaves (Coral's own names,
    /// the gallery's): never over a file that is there, whoever put it there meanwhile. Written only when the person
    /// asked (Save as my theme, Add theme from a link). The name it took, or nil when no file could be made.
    static func addTheme(named base: String, in folder: ConfigFolder, text: String, taken: (String) -> Bool) -> String? {
        guard let root = try? folder.open() else { return nil }
        defer { close(root) }
        if mkdirat(root, themesName, 0o700) != 0, errno != EEXIST { return nil }
        guard let themes = try? openFolder(themesName, in: root) else { return nil }
        defer { close(themes) }
        let bytes = Data(text.utf8)
        // A file whose name differs only by case is the same name: the folder may not tell them apart.
        let there = Set(themeNames(in: folder).map { $0.lowercased() })
        for name in freeNames(base) where LayoutLook.isThemeName(name) && !taken(name) && !there.contains(name.lowercased()) {
            let temp = ".\(name).json.\(UUID().uuidString).tmp"
            let fd = openat(themes, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { return nil }
            let written = write(bytes, to: fd)
            close(fd)
            guard written else {
                unlinkat(themes, temp, 0)
                return nil
            }
            if renameatx_np(themes, temp, themes, name + ".json", UInt32(RENAME_EXCL)) == 0 {
                HistoryOwnWrites.wrote(folder, "\(themesName)/\(name).json", data: bytes)
                return name
            }
            let exists = errno == EEXIST
            unlinkat(themes, temp, 0)
            guard exists else { return nil }
        }
        return nil
    }

    /// The name `addTheme` would take now (for the sheet that asks), or nil when none of them is free.
    static func freeThemeName(_ base: String, in folder: ConfigFolder, taken: (String) -> Bool) -> String? {
        let there = Set(themeNames(in: folder).map { $0.lowercased() })
        return freeNames(base).first { LayoutLook.isThemeName($0) && !taken($0) && !there.contains($0.lowercased()) && themeStamp($0, in: folder) == nil }
    }

    #if DEBUG
    /// Writes `themes/<name>.json`, for the samples. Coral itself never writes a theme unasked: they are the person's.
    @discardableResult
    static func setTheme(_ text: String, name: String, in folder: ConfigFolder) -> Bool {
        guard LayoutLook.isThemeName(name), let root = try? folder.open() else { return false }
        defer { close(root) }
        if mkdirat(root, themesName, 0o700) != 0, errno != EEXIST { return false }
        guard let themes = try? openFolder(themesName, in: root) else { return false }
        defer { close(themes) }
        let data = Data(text.utf8)
        if (try? file(name + ".json", in: themes, limit: LookTheme.bytes)) == data { return true }
        guard replace(name + ".json", in: themes, with: data) else { return false }
        HistoryOwnWrites.wrote(folder, "\(themesName)/\(name).json", data: data)
        return true
    }
    #endif

    /// A path FSEvents names that is a theme or a font of the folder: a reason to read a look again. Coral's own
    /// reasons (`<name>.error`) and temp files are not.
    static func isLookFile(_ path: String, in folder: ConfigFolder) -> Bool {
        let name = (path as NSString).lastPathComponent
        guard !name.hasSuffix(".error"), !name.hasSuffix(".tmp") else { return false }
        let parent = (path as NSString).deletingLastPathComponent as NSString
        let above = (parent.deletingLastPathComponent as NSString).lastPathComponent
        switch parent.lastPathComponent {
        case themesName: return above == folder.url.lastPathComponent
        // The folder's own `fonts/`, or a view's.
        case fontsName: return above == folder.url.lastPathComponent || isID(above)
        default: return false
        }
    }

    /// Where a font file of a look is: `fonts/<file>`, or `mods/<view>/fonts/<file>`.
    struct FontFile: Hashable, Sendable {
        /// The view whose folder holds it; nil for the folder's own `fonts/`.
        var view: String?
        var file: String

        var path: [String] { view.map { [PartFiles.modsName, $0, fontsName] } ?? [fontsName] }
        /// As the record of what a person kept names it: `/Geist.ttf` for the folder's own, `win98/Pixel.ttf` for a
        /// view's.
        var key: String { (view ?? "") + "/" + file }
    }

    /// The font files a look may load: those of `fonts/` and of the `fonts/` of each of `views`, by name, the first
    /// `fontCount` of them, each with what tells one version from another. Nothing is opened.
    static func fontFiles(views: [String], in folder: ConfigFolder) -> [FontFile: LayoutListing.Stamp] {
        var found: [FontFile: LayoutListing.Stamp] = [:]
        for view in [nil] + views.filter(isID).sorted().map(Optional.some) {
            guard found.count < fontCount, let fonts = openPath(FontFile(view: view, file: "").path, in: folder) else { continue }
            defer { close(fonts) }
            for name in names(in: fonts).sorted() where found.count < fontCount {
                guard LayoutPicture.isFileName(name), fontTypes.contains((name as NSString).pathExtension.lowercased()),
                      let stamp = stamp(name, in: fonts) else { continue }
                found[FontFile(view: view, file: name)] = stamp
            }
        }
        return found
    }

    /// A font file's bytes, read as a picture's are: a plain file of this user's with one name, never through a link.
    static func font(_ font: FontFile, in folder: ConfigFolder) -> Data? {
        guard LayoutPicture.isFileName(font.file), font.view.map(isID) ?? true, let fonts = openPath(font.path, in: folder) else { return nil }
        defer { close(fonts) }
        return (try? file(font.file, in: fonts, limit: fontBytes)) ?? nil
    }

    /// The layouts in `layouts/` by their files' names (without `.json`), sorted: plain ids only. What each file
    /// holds is read one by one (`layout`), never through a link.
    static func layoutNames(in folder: ConfigFolder) -> [String] {
        layoutListing(in: folder).files.keys.sorted()
    }

    /// A new layout file under the first free of `base`, `base-2`, `base-3`…: never over a file that is there,
    /// whoever put it there meanwhile. `text` is given the name it will have. The name it took, or nil when no file
    /// could be made.
    static func addLayout(named base: String, in folder: ConfigFolder, text: (String) -> String) -> String? {
        guard let layouts = try? openLayouts(in: folder) else { return nil }
        defer { close(layouts) }
        for name in freeNames(base) where isID(name) {
            let temp = ".\(name).json.\(UUID().uuidString).tmp"
            let fd = openat(layouts, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { return nil }
            let bytes = Data(text(name).utf8)
            let written = write(bytes, to: fd)
            close(fd)
            guard written else {
                unlinkat(layouts, temp, 0)
                return nil
            }
            if renameatx_np(layouts, temp, layouts, name + ".json", UInt32(RENAME_EXCL)) == 0 {
                HistoryOwnWrites.wrote(folder, "\(layoutsName)/\(name).json", data: bytes)
                return name
            }
            let taken = errno == EEXIST
            unlinkat(layouts, temp, 0)
            guard taken else { return nil }
        }
        return nil
    }

    /// `base`, then `base-2` to `base-99`: the names a new layout tries, in order.
    static func freeNames(_ base: String) -> [String] {
        [base] + (2...99).map { "\(base)-\($0)" }
    }

    /// A plain file anywhere on disk the person pointed at (a layout to add): its bytes, read without following a
    /// link in its last part, `limit` at most. Nil for anything else, a hard-linked file included.
    static func plainFile(at url: URL, limit: Int) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        // One name only (O1.6e): a hard link in a folder being imported or shared could be any file of the user's.
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink <= 1, info.st_size <= limit else { return nil }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { break }
            data.append(contentsOf: buffer[..<n])
            guard data.count <= limit else { return nil }
        }
        return data
    }

    /// `layouts/.own.json`: a hash of each of Coral's own layout files as Coral last wrote it, by the layout's name.
    /// It tells a file an older Coral wrote from one someone edited (`keepLayoutsOwn`).
    static let ownLayoutsName = ".own.json"

    /// Keeps `layouts/<name>.json` Coral's own, for each of Coral's layouts (docs/36 §10.5). A file that isn't what
    /// Coral says now is one of two things. What an older Coral wrote, known by the hash Coral kept of its last
    /// write: it is replaced. Or someone's edit, which is never thrown away and never the layout in use: it becomes a
    /// layout of its own in the list, under the first free of `<name>-edited`, `<name>-edited-2`… (L9), and is set
    /// aside as `<name>.json.previous` only when none of those is free. A file from before hashes were kept is
    /// replaced, as every edit was then. `kept` is told each edit's new name. False when one of them couldn't be put
    /// right.
    @discardableResult
    static func keepLayoutsOwn(_ own: [(name: String, text: String)], in folder: ConfigFolder,
                               kept moved: (_ own: String, _ as: String) -> Void = { _, _ in }) -> Bool {
        guard let layouts = try? openLayouts(in: folder) else { return false }
        defer { close(layouts) }
        let kept = ownLayoutHashes(in: layouts)
        var hashes = kept
        var done = true
        for (name, text) in own {
            guard isID(name) else {
                done = false
                continue
            }
            let data = Data(text.utf8)
            // Something that can't be read as a layout (a link, a folder, a file past 64 KB) is as much an edit as
            // other words are. It is moved by its name, never followed.
            var found: Data?
            var unread = false
            do { found = try file(name + ".json", in: layouts, limit: layoutBytes) } catch { unread = true }
            if found != data {
                if let last = kept[name], unread || found.map({ DotfileWriter.sha256($0) != last }) == true {
                    // Only into a free place: no layout in the list is ever written over by an edit made elsewhere.
                    var gone = false
                    for free in freeNames(name + editedSuffix).prefix(20) where isID(free) {
                        if renameatx_np(layouts, name + ".json", layouts, free + ".json", UInt32(RENAME_EXCL)) == 0 {
                            moved(name, free)
                            gone = true
                            break
                        }
                        if errno == ENOENT { gone = true }
                        if errno != EEXIST { break }
                    }
                    guard gone || ConfigFolder.setAside(name + ".json", in: layouts) else {
                        done = false
                        continue
                    }
                }
                guard replace(name + ".json", in: layouts, with: data) else {
                    done = false
                    continue
                }
                // Coral's own file written back: its own write. An edit moved to a name of its own is not.
                HistoryOwnWrites.wrote(folder, "\(layoutsName)/\(name).json", data: data)
            }
            hashes[name] = DotfileWriter.sha256(data)
        }
        if hashes != kept, let record = try? JSONEncoder.sorted.encode(hashes) { replace(ownLayoutsName, in: layouts, with: record) }
        return done
    }

    /// What an edit to one of Coral's own layout files is called after it: `coral-edited`.
    static let editedSuffix = "-edited"

    /// Whether `name` is one `keepLayoutsOwn` gives: `coral-edited`, `tabs-on-top-edited-3`.
    static func isKeptEditName(_ name: String) -> Bool {
        CoralLayout.builtIn.contains { own in freeNames(own.name + editedSuffix).prefix(20).contains(name) }
    }

    private static func ownLayoutHashes(in layouts: Int32) -> [String: String] {
        guard let data = try? file(ownLayoutsName, in: layouts, limit: 4096) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    /// A path FSEvents names that is one of the files Coral writes into `layouts/` by itself: a reason, a temp file,
    /// its own hashes, and what was clicked over a layout (`.state/`, the folder and what is in it).
    static func isCoralsOwnLayoutFile(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        if isCoralsOwnLayoutState(path) { return true }
        return name.hasSuffix(".error") || name.hasSuffix(".tmp") || name.contains(".previous") || name == ownLayoutsName
    }

    /// `layouts/.state` itself, or a file in it.
    private static func isCoralsOwnLayoutState(_ path: String) -> Bool {
        let parent = (path as NSString).deletingLastPathComponent as NSString
        if parent.lastPathComponent == layoutStateName { return (parent.deletingLastPathComponent as NSString).lastPathComponent == layoutsName }
        return (path as NSString).lastPathComponent == layoutStateName && parent.lastPathComponent == layoutsName
    }

    /// `layouts/.state`, opened, and the person's own again when something made it less (as `layouts/` is kept):
    /// a folder that can't be written would keep what the way home means to forget.
    private static func openLayoutState(in layouts: Int32) -> Int32? {
        guard let state = try? openFolder(layoutStateName, in: layouts) else { return nil }
        var info = stat()
        if fstat(state, &info) == 0, info.st_mode & 0o7777 != 0o700 { fchmod(state, 0o700) }
        return state
    }

    private static func openLayouts(in folder: ConfigFolder) throws -> Int32 {
        let root = try folder.open()
        defer { close(root) }
        if mkdirat(root, layoutsName, 0o700) != 0, errno != EEXIST { throw ConfigFolder.Failure.failed }
        do throws(PartProblem) {
            let layouts = try openFolder(layoutsName, in: root)
            // The person's and nobody else's, as the folder above it is kept: a folder made read-only (by anyone who
            // can write here) would stop every file in it being put right or set aside.
            var info = stat()
            if fstat(layouts, &info) == 0, info.st_mode & 0o7777 != 0o700 { fchmod(layouts, 0o700) }
            return layouts
        } catch {
            throw ConfigFolder.Failure.unsafeFolder
        }
    }

    // MARK: Checked handles

    private static func openPart(_ id: String, in folder: ConfigFolder) throws(PartProblem) -> Int32 {
        guard let root = try? folder.open() else { throw PartProblem("the config folder can't be opened") }
        defer { close(root) }
        return try openMod(id, in: root).fd
    }

    /// `mods/<id>`, or `parts/<id>` (a mod made before M1) when `mods/` holds nothing of that name, with the name of the
    /// folder it was found in. Neither is opened through a link: after the move `parts` is a link to `mods`, so
    /// nothing is found twice.
    private static func openMod(_ id: String, in root: Int32) throws(PartProblem) -> (fd: Int32, folder: String) {
        // `parts/` is looked in only when `mods/` or `mods/<id>` is missing: a refusal is said, never hidden behind an
        // older copy.
        let missing = PartProblem("\(modsName)/\(id) is missing")
        for name in [modsName, oldModsName] {
            var info = stat()
            guard fstatat(root, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno == ENOENT { continue }
                throw PartProblem("\(name) can't be opened")
            }
            // The link the move leaves under the old name points at `mods`, already looked in.
            if name == oldModsName, info.st_mode & S_IFMT == S_IFLNK { continue }
            let mods = try openFolder(name, in: root)
            defer { close(mods) }
            guard fstatat(mods, id, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno == ENOENT { continue }
                throw PartProblem("\(name)/\(id) can't be opened")
            }
            return (try openFolder(id, in: mods), name)
        }
        throw missing
    }

    /// A folder inside `base`, never through a link, owned by this user.
    private static func openFolder(_ name: String, in base: Int32) throws(PartProblem) -> Int32 {
        let fd = openat(base, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw PartProblem(errno == ENOENT ? "\(name) is missing" : "\(name) is not a plain folder") }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid() else {
            close(fd)
            throw PartProblem("\(name) is not a folder of yours")
        }
        return fd
    }

    /// The names in a folder, at most `limit` of them.
    private static func names(in folder: Int32, limit: Int = 512) -> [String] {
        let copy = dup(folder)
        guard copy >= 0, let dir = fdopendir(copy) else {
            if copy >= 0 { close(copy) }
            return []
        }
        defer { closedir(dir) }
        var names: [String] = []
        while names.count < limit, let entry = readdir(dir) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { raw in
                String(decoding: raw.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            if name != ".", name != ".." { names.append(name) }
        }
        return names
    }

    /// A plain file's bytes, or nil when it isn't there. A link, something that isn't a file, another owner's, or
    /// more than `limit` bytes is a problem, said by name.
    private static func file(_ name: String, in folder: Int32, limit: Int) throws(PartProblem) -> Data? {
        let fd = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw PartProblem(errno == ELOOP ? "\(name) is a link: plain files only" : "\(name) can't be opened")
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid() else {
            throw PartProblem("\(name) is not a plain file of yours")
        }
        // A hard link is a second name for a file that lives somewhere else too: as refused as a link.
        guard info.st_nlink == 1 else { throw PartProblem("\(name) is a hard link: plain files only") }
        guard info.st_size <= limit else { throw PartProblem("\(name) is larger than \(limit / 1024) KB") }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw PartProblem("\(name) can't be read")
            }
            if n == 0 { break }
            data.append(contentsOf: buffer[..<n])
            // It may have grown since it was measured.
            guard data.count <= limit else { throw PartProblem("\(name) is larger than \(limit / 1024) KB") }
        }
        return data
    }

    /// A new 0600 file renamed over `name`: a link in its place is replaced, never written through.
    @discardableResult
    private static func replace(_ name: String, in folder: Int32, with data: Data) -> Bool {
        let temp = ".\(name).\(UUID().uuidString).tmp"
        let fd = openat(folder, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        let written = write(data, to: fd)
        close(fd)
        if written, renameat(folder, temp, folder, name) == 0 { return true }
        unlinkat(folder, temp, 0)
        return false
    }

    @discardableResult
    private static func write(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += n
            }
            return true
        }
    }

    /// A file name the runner takes as a module name's last word.
    private static func isModuleWord(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, name.utf8.count <= 64 else { return false }
        let plain = { (c: Unicode.Scalar) in ("a"..."z").contains(c) || ("0"..."9").contains(c) }
        return plain(first) && name.unicodeScalars.allSatisfy { plain($0) || $0 == "-" || $0 == "_" || $0 == "." }
    }

    private static func reason(_ error: any Error) -> String {
        switch error {
        case DecodingError.dataCorrupted(let context): context.debugDescription
        case DecodingError.keyNotFound(let key, _): "no \(key.stringValue)"
        case DecodingError.typeMismatch(_, let context): "\(context.codingPath.map(\.stringValue).joined(separator: ".")): \(context.debugDescription)"
        case DecodingError.valueNotFound(_, let context): context.debugDescription
        default: String(describing: error)
        }
    }
}

/// What Coral keeps of the list of layouts besides the files (L9, docs/36 §10.6). It lives in the app's own database,
/// not in the folder: what the person said yes to must not be something a file copied in can say for them.
struct LayoutRecord: Codable, Equatable, Sendable {
    /// Layouts the person kept, by file name, each with a hash of the file's bytes as they were then: in a preview
    /// their views draw, and one from someone else no longer asks. Another file under the name is not kept.
    var used: [String: String] = [:]
    /// Layouts that came in from a file with no author in it: not made here, whoever made them.
    var added: Set<String> = []
    /// The font files each kept layout brought when the person kept it (L7), by layout, each file
    /// (`PartFiles.FontFile.key`) with a hash of its bytes: only these are ever handed to the system's font reader.
    /// A file that arrives or changes later waits until the person keeps the layout again.
    var fonts: [String: [String: String]] = [:]

    init(used: [String: String] = [:], added: Set<String> = [], fonts: [String: [String: String]] = [:]) {
        self.used = used
        self.added = added
        self.fonts = fonts
    }

    private enum CodingKeys: String, CodingKey {
        case used, added, fonts
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        used = try container.decodeIfPresent([String: String].self, forKey: .used) ?? [:]
        added = try container.decodeIfPresent(Set<String>.self, forKey: .added) ?? []
        fonts = try container.decodeIfPresent([String: [String: String]].self, forKey: .fonts) ?? [:]
    }

    /// Only names a layout can have, and no more of them than the list holds twice over.
    var held: LayoutRecord {
        let most = 2 * PartFiles.layoutCount
        let names = used.keys.filter(PartFiles.isID).sorted().prefix(most)
        var kept: [String: [String: String]] = [:]
        for name in names {
            guard let files = fonts[name], !files.isEmpty else { continue }
            let few = files.keys.filter { $0.utf8.count <= 120 }.sorted().prefix(PartFiles.fontCount)
            kept[name] = Dictionary(uniqueKeysWithValues: few.map { ($0, String((files[$0] ?? "").prefix(64))) })
        }
        return LayoutRecord(used: Dictionary(uniqueKeysWithValues: names.map { ($0, String((used[$0] ?? "").prefix(64))) }),
                            added: Set(added.filter(PartFiles.isID).sorted().prefix(most)), fonts: kept)
    }
}

private extension JSONEncoder {
    static var sorted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}
