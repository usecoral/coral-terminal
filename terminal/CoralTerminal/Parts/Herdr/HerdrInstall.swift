#if MAKE_IT_YOURS
import CoralParts
import Darwin
import Foundation

/// P8.9 S5c (docs/36 §17.8, Figma D18.1a): a herdr mod's own code brought into Coral to run. What its folder in Coral's
/// private copy of the share holds is read into memory and written into a new folder under Coral's own rules: the code
/// and the pictures a mod may have, herdr's `mod.json` as `herdr.json`, and Coral's `mod.json` and `view.js`. Coral's
/// reader says what the code would run, the copy is checked as any mod is (drawn once in the runner with no powers), and
/// the card shows the rest. On the yes the checked copy goes in and the yes is kept for the projects chosen, and only
/// those: it never carries over (`PartBroker.asksInEachProject`).
enum HerdrInstall {
    /// Why it can't run here, in Coral's own fixed words: nothing of the mod's is in them.
    struct Problem: Error, Equatable {
        let words: String
        init(_ words: String) { self.words = words }
    }

    /// A share's private copy, kept while a card may still read it and gone with the last one that does.
    final class Copy: Sendable {
        let staged: ShareRepo.Staged
        init(_ staged: ShareRepo.Staged) { self.staged = staged }
        deinit { staged.discard() }
    }

    struct Prepared {
        /// Coral's own folder with the mod as it would go in; gone with the card.
        let copy: Copy
        /// Its folder there.
        let id: String
        let title: String
        let manifest: PartManifest
        let programs: [String: String]
        let powers: HerdrPowers
        let credit: String
        /// How many of the author's code files it runs.
        let codeFiles: Int
        /// What was checked: the yes copies only these bytes.
        let digest: String

        var source: URL { copy.staged.url.appendingPathComponent("\(PartFiles.modsName)/\(id)", isDirectory: true) }
    }

    // MARK: Before the card

    /// The mod's files as Coral takes them, by their path: code at the top and one folder down, pictures in `assets/`.
    /// Nothing else of the author's is copied: their `mod.json` comes as `herdr.json`, and a view of theirs would stand
    /// where Coral's entry does, so a mod with one doesn't run.
    /// `id`: its folder's name in the share, which its code names its pictures by (`mods/<id>/icons/x.svg`); `mods`: the
    /// share's `mods/`, where a sibling's picture its code names is read from (S6b).
    static func files(of mod: URL, id: String? = nil, mods: URL? = nil) throws(Problem) -> [String: Data] {
        var files: [String: Data] = [:]
        var bytes = 0
        func isFolder(_ url: URL) -> Bool {
            var info = stat()
            return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
        }
        func names(_ url: URL) -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        }
        func add(_ url: URL, as path: String, limit: Int) throws(Problem) {
            guard let data = PartFiles.plainFile(at: url, limit: limit) else { throw Problem("it has a file Coral can't read") }
            bytes += data.count
            guard files.count < RunnerLimits.files + PartFiles.assetCount + 1,
                  bytes <= RunnerLimits.sourceBytes + PartFiles.assetTotal else { throw Problem("it is larger than a mod may be") }
            files[path] = data
        }
        func isCode(_ name: String) -> Bool { PartModules.codeEndings.contains { name.hasSuffix($0) } }
        var besides: [(URL, String)] = []
        for name in names(mod) {
            let url = mod.appendingPathComponent(name)
            if isCode(name) {
                guard !PartSource.entries.contains(name) else { throw Problem("it has a file where Coral's own goes") }
                try add(url, as: name, limit: RunnerLimits.sourceBytes)
            } else if name == "assets", isFolder(url) {
                for picture in names(url) where PartFiles.pictureTypes.contains((picture as NSString).pathExtension.lowercased()) {
                    try add(url.appendingPathComponent(picture), as: "assets/\(picture)", limit: PartFiles.assetBytes)
                }
            } else if PartFiles.pictureTypes.contains((name as NSString).pathExtension.lowercased()), !isFolder(url) {
                // herdr keeps a mod's pictures beside its code and names them `mods/<mod>/<file>` (S2): Coral keeps them
                // in `assets/`, where the entry looks (`assetPath`), after the mod's own `assets/` (which win).
                besides.append((url, name))
            } else if PartFiles.isID(name), !PartFiles.notCode.contains(name), isFolder(url) {
                for inner in names(url) where isCode(inner) {
                    try add(url.appendingPathComponent(inner), as: "\(name)/\(inner)", limit: RunnerLimits.sourceBytes)
                }
            }
        }
        for (url, name) in besides where files["assets/\(name)"] == nil {
            try add(url, as: "assets/\(name)", limit: PartFiles.assetBytes)
        }
        guard files[HerdrMod.main] != nil else { throw Problem("it has no main.js") }
        if let id { addPictures(into: &files, mod: mod, id: id, mods: mods) }
        return files
    }

    /// Pictures deeper in the mod's folder and the sibling mods' its code names, under the names the runner looks for
    /// (`HerdrModules.assetPath`): `assets/<mod>-<folders>-<file>`. Only plain files, up to three folders down, no
    /// hidden part; taken while they fit Coral's count and bytes, the rest left out (they draw nothing).
    static func addPictures(into files: inout [String: Data], mod: URL, id: String, mods: URL?) {
        var count = files.keys.filter { $0.hasPrefix("assets/") }.count
        var bytes = files.filter { $0.key.hasPrefix("assets/") }.values.reduce(0) { $0 + $1.count }
        func isPicture(_ name: String) -> Bool { PartFiles.pictureTypes.contains((name as NSString).pathExtension.lowercased()) }
        func take(_ url: URL, owner: String, path: [String]) {
            // A file at a mod's top is `assets/<file>`, as the runner names it (`HerdrModules.assetPath`).
            let name = "assets/" + (path.count == 1 ? path : [owner] + path).joined(separator: "-")
            guard files[name] == nil, count < PartFiles.assetCount, path.allSatisfy({ !$0.hasPrefix(".") && !$0.isEmpty }),
                  let data = PartFiles.plainFile(at: url, limit: PartFiles.assetBytes), bytes + data.count <= PartFiles.assetTotal else { return }
            files[name] = data
            count += 1
            bytes += data.count
        }
        // First what the code names by its whole path, its own or a sibling's: those are sure to draw.
        let code = files.filter { !$0.key.hasPrefix("assets/") }.values.compactMap { String(data: $0, encoding: .utf8) }.joined(separator: "\n")
        if let mods, let root = RealPath.of(mods.path),
           let pattern = try? NSRegularExpression(pattern: #"mods/([a-z0-9][a-z0-9_-]*)/((?:[^/"'`\s]+/){0,3}[^/"'`\s]+\.(?:svg|png|jpe?g|gif))"#,
                                                 options: .caseInsensitive) {
            var seen = Set<String>()
            for match in pattern.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
                guard let owner = Range(match.range(at: 1), in: code).map({ String(code[$0]) }), PartFiles.isID(owner),
                      let rest = Range(match.range(at: 2), in: code).map({ String(code[$0]) }), seen.insert(owner + "/" + rest).inserted else { continue }
                let path = rest.split(separator: "/").map(String.init)
                let url = (owner == id ? mod : mods.appendingPathComponent(owner)).appendingPathComponent(rest)
                // Its folder, links and all, is inside the share's `mods/`: a linked folder never reaches past the copy.
                guard !path.contains(where: { $0.hasPrefix(".") }),
                      let folder = RealPath.of(url.deletingLastPathComponent().path), folder.hasPrefix(root + "/") else { continue }
                take(url, owner: owner, path: path)
            }
        }
        // Then the rest of its own, folder by folder, in name order (`assets/` is taken already): names built while it
        // runs (`${mod}/icons/${name}.svg`) can't be read from the code.
        func walk(_ folder: URL, path: [String]) {
            guard path.count <= 3, count < PartFiles.assetCount else { return }
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
            for name in names {
                let url = folder.appendingPathComponent(name)
                var info = stat()
                guard lstat(url.path, &info) == 0 else { continue }
                switch info.st_mode & S_IFMT {
                case S_IFDIR where !(path.isEmpty && name == "assets"): walk(url, path: path + [name])
                case S_IFREG where !path.isEmpty && isPicture(name): take(url, owner: id, path: path + [name])
                default: break
                }
            }
        }
        walk(mod, path: [])
        // Last, the pictures at the top of each sibling its code names by folder (`mods/workspace-chrome/${name}.svg`):
        // herdr's own mods borrow each other's icons by names built while they run (P8.10). Inside the share's
        // `mods/` only, plain files, never through a link; the mod's own of a name wins.
        guard let mods, let root = RealPath.of(mods.path),
              let named = try? NSRegularExpression(pattern: #"mods/([a-z0-9][a-z0-9_-]*)/"#) else { return }
        let owners = Set(named.matches(in: code, range: NSRange(code.startIndex..., in: code)).compactMap {
            Range($0.range(at: 1), in: code).map { String(code[$0]) }
        }).filter { $0 != id && PartFiles.isID($0) }
        for owner in owners.sorted() {
            let folder = mods.appendingPathComponent(owner, isDirectory: true)
            guard let real = RealPath.of(folder.path), real.hasPrefix(root + "/") else { continue }
            var info = stat()
            guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { continue }
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") && isPicture($0) }.sorted()
            for name in names {
                let url = folder.appendingPathComponent(name)
                guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
                take(url, owner: owner, path: [name])
            }
        }
    }

    /// Why a read of a mod's code gave nothing, in words a person can act on: the runner's own trouble said as Coral's,
    /// the mod's said as the mod's.
    static func readWords(_ reply: RunnerReply) -> String {
        switch reply.status {
        case .unavailable: "Coral's mod runner didn't answer. Quit and reopen Coral, then try again"
        case .disabled: "Coral stopped reading after its mod runner failed several times. Quit and reopen Coral, then try again"
        case .timeout: "reading its code took too long"
        case .memory: "its code needed too much memory to read"
        case .tooLarge: "its code is too large"
        case .exception:
            reply.error.map { "its code has an error: \(String($0.prefix(120)))" } ?? "its code has an error"
        case .ok, .refused, .unknownPart: "Coral couldn't read its code"
        }
    }

    /// Everything the card needs, with nothing of the mod's run but the check's own draw.
    static func prepare(_ mod: HerdrShare.Mod, in share: Copy, folder: ConfigFolder, dark: Bool, client: PartsRunnerClient,
                        pin: @MainActor (PartManifest) async -> [String: String]) async throws(Problem) -> Prepared {
        let from = share.staged.url.appendingPathComponent("\(PartFiles.modsName)/\(mod.id)", isDirectory: true)
        var files = try files(of: from, id: mod.id, mods: share.staged.url.appendingPathComponent(PartFiles.modsName, isDirectory: true))
        guard let herdr = PartFiles.plainFile(at: from.appendingPathComponent(PartFiles.manifestName), limit: PartFiles.manifestBytes) else {
            throw Problem("its mod.json can't be read")
        }
        var code: [String: String] = [:]
        for (path, data) in files where !path.hasPrefix("assets/") {
            guard let text = String(data: data, encoding: .utf8) else { throw Problem("its code isn't plain text") }
            code[path] = text
        }
        guard let id = HerdrBringIn.freeID(mod.id, taken: { HerdrBringIn.hasMod($0, in: folder) }) else {
            throw Problem("you already have mods by its name")
        }
        // Read under a name of its own: an ending there is never a mod's that runs.
        let reply = await client.read(part: "herdr-read", entry: HerdrMod.main, files: code)
        guard reply.status == .ok, let json = reply.read else { throw Problem(readWords(reply)) }
        guard let found = HerdrPowers(json: json) else { throw Problem("Coral couldn't tell what its code would run") }
        let credit = HerdrBringIn.credit(mod.origin, modID: id)
        func manifest(_ runs: [PartPowers.Run]) throws(Problem) -> (data: Data, read: PartManifest) {
            guard let data = HerdrMod.manifest(herdr: herdr, id: id, author: credit, name: mod.title, runs: runs, reads: found.powers.reads),
                  let read = try? PartManifest.read(data) else { throw Problem("its mod.json can't be used") }
            return (data, read)
        }
        // A program that isn't on this Mac has nothing to pin: its commands are off, said on the card.
        let here = await pin(try manifest(found.powers.runs).read)
        let powers = found.askable { here[$0] != nil }
        let made = try manifest(powers.powers.runs)
        let names = Set(powers.powers.runs.map(\.argv.program))

        guard let staged = ShareRepo.privateFolder() else { throw Problem("Coral couldn't make a folder for it") }
        let copy = Copy(staged)
        files[PartFiles.manifestName] = made.data
        files[HerdrMod.herdrManifest] = herdr
        files[PartSource.entry] = Data(HerdrMod.entry.utf8)
        let target = staged.url.appendingPathComponent("\(PartFiles.modsName)/\(id)", isDirectory: true)
        do {
            for (path, data) in files {
                let url = target.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try data.write(to: url, options: .withoutOverwriting)
            }
        } catch {
            throw Problem("Coral couldn't copy it")
        }
        let checked = await PartsTool.check(id, in: staged.folder, dark: dark)
        // As the window decides on a load (`PartTrial.passes`): what the check only reads off the code's text (herdr's own
        // imports among it) is advice for an author, and the runner is what says whether the code runs.
        guard let trial = checked.trial, trial.passes, let source = checked.source else {
            throw Problem(checked.reply.code == 4 ? "Coral couldn't try it" : "it didn't draw in Coral")
        }
        // What was checked is what was read: the same code, and Coral's entry over it.
        guard source.manifest == made.read, source.files[PartSource.entry] == HerdrMod.entry,
              source.files.filter({ $0.key != PartSource.entry }) == code else {
            throw Problem("a file's name is one Coral doesn't load: lowercase letters, digits and dashes")
        }
        return Prepared(copy: copy, id: id, title: ModConsentText.name(source.manifest.name), manifest: source.manifest,
                        programs: here.filter { names.contains($0.key) }, powers: powers, credit: credit, codeFiles: code.count,
                        digest: GalleryInstall.digest(of: target))
    }

    // MARK: The yes

    struct Added: Equatable {
        let name: String
        let digest: String
        /// The projects the yes holds in now; a chosen one that couldn't take it (its folder went) asks when it shows.
        let granted: [String]
    }

    /// The card's yes: the checked copy into `mods/` under its name, never over anything, and the yes kept for
    /// `projects`, each by its own grant. Every other project asks once when the mod shows there.
    @MainActor
    static func install(_ prepared: Prepared, projects: [String], folder: ConfigFolder, broker: PartBroker) throws(RoomInstall.Problem) -> Added {
        let added = try RoomInstall.place(prepared.source, digest: prepared.digest, id: prepared.id, title: prepared.title,
                                          credit: prepared.credit, folder: folder)
        func takeBack(_ words: String) -> RoomInstall.Problem {
            let gone = RoomInstall.takeBack(added.name, folder: folder, store: broker.store)
            return RoomInstall.Problem(words, kept: gone ? [] : [added.name])
        }
        // Before any grant: there is no moment when a yes of its could carry over.
        broker.store.revoke(mod: added.name, project: nil)
        // Nor anything an earlier mod by this name kept.
        broker.store.forgetKept(mod: added.name)
        broker.markAsksInEach(added.name)
        guard broker.store.isRevoked(mod: added.name, project: PartBroker.asksInEach) else { throw takeBack("Coral couldn't keep your yes") }
        var mine: PartManifest
        do throws(PartProblem) {
            mine = try PartFiles.read(added.name, in: folder).manifest
        } catch {
            throw takeBack("Coral couldn't read it once it was in")
        }
        // The yes is for what the card showed, and nothing read back from disk widens it.
        guard mine.powers == prepared.manifest.powers, mine.channels == prepared.manifest.channels else { throw takeBack("It changed while it went in") }
        mine.id = added.name
        guard mine.asksConsent else { return Added(name: added.name, digest: added.digest, granted: []) }
        let granted = projects.filter { project in
            // The folder the card named, still itself: one swapped for a link meanwhile is another project.
            guard RealPath.of(project) == project else { return false }
            return if case .success = broker.grant(mine, project: project, programs: prepared.programs) { true } else { false }
        }
        return Added(name: added.name, digest: added.digest, granted: granted)
    }
}
#endif
