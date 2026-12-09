#if MAKE_IT_YOURS
import CoralParts
import Darwin
import Foundation

/// P8.8 (Figma D17.3b): "Add to Coral" in a closed-in tab. The mod the agent made in its room is never read there or
/// through a link: what the room holds is copied into a private folder of Coral's (`ShareRepo.stage`, the gallery's
/// rules), Coral's own check runs on the copy (`PartsTool.check`, the mod tried in the runner with no powers), and the
/// card shows its powers in the consent card's words. On the person's yes the copy goes into the config folder's
/// `mods/` under a free name, never over anything, with its `"remixedFrom"` set to the recipe's credit; Undo takes it
/// out again while it is as added.
///
/// A room that built several mods together (a layout's missing ones) is checked mod by mod on one copy
/// (`prepareSet`): one card lists every mod that passed with its powers, and names each that didn't with its findings.
/// Decided here: the ones that pass go in on the one yes, the others stay in the room to fix (no all-or-nothing on a
/// stranger's set); the yes itself is all-or-nothing, so a failure halfway takes back what it had added.
enum RoomInstall {
    struct Problem: Error, Equatable {
        let words: String
        /// What Coral's check said, a line each, when that was why.
        var lines: [String] = []
        /// A set's yes that failed: the mods it added and couldn't take back (empty: nothing was added).
        var kept: [String] = []
        init(_ words: String, lines: [String] = [], kept: [String] = []) {
            self.words = words
            self.lines = lines
            self.kept = kept
        }
    }

    struct Prepared {
        let room: RoomTab
        /// The room copied; `discard` once answered. Shared by every mod of a set.
        let staged: ShareRepo.Staged
        let manifest: PartManifest
        /// The programs it runs, found on this Mac; nil when one isn't (then each project asks, as for any mod).
        let programs: [String: String]?
        let rows: [ModConsentRow]
        let cannot: [String]
        /// What was checked: the yes copies only these bytes.
        let digest: String
        /// The folder of the room it was made in, for a set's mod; nil: the room's first (`room.modID`).
        var madeAs: String? = nil
        /// The room's folder it was made in.
        var modID: String { madeAs ?? room.modID }
        var title: String { ModConsentText.name(manifest.name) }
        var source: URL { staged.url.appendingPathComponent("\(PartFiles.modsName)/\(modID)", isDirectory: true) }
        func discard() { staged.discard() }
    }

    /// A set's mod that can't go in yet: its folder, why, and Coral's findings a line each.
    struct NotReady: Equatable {
        let modID: String
        let problem: Problem
    }

    /// A room's set, checked (`prepareSet`): the mods that passed, each with its powers, and the ones that didn't.
    struct PreparedSet {
        let room: RoomTab
        let staged: ShareRepo.Staged
        let mods: [Prepared]
        let notReady: [NotReady]
        /// Listed mods this tab already added to Coral: named on the card, never checked or added again.
        var alreadyAdded: [String] = []
        func discard() { staged.discard() }
    }

    /// Whether the agent has written a mod's manifest in its room yet: when "Add to Coral" shows (for a set, once any
    /// of its mods has one). Read without following a link, and only that one file's kind.
    static func hasManifest(_ room: RoomTab) -> Bool {
        room.notAdded.contains { hasManifest(room, id: $0) }
    }

    static func hasManifest(_ room: RoomTab, id: String) -> Bool {
        var info = stat()
        let path = room.url.appendingPathComponent("\(PartFiles.modsName)/\(id)/\(PartFiles.manifestName)").path
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    /// The room copied and checked. Nothing of it runs here but the check's own trial.
    static func prepare(_ room: RoomTab, dark: Bool,
                        pin: @Sendable (PartManifest) async -> [String: String]?) async throws(Problem) -> Prepared {
        var found = ShareRepo.Read()
        guard let staged = ShareRepo.stage(room.url, into: &found) else { throw Problem("Coral couldn't copy what was made") }
        // What the copy left out of mods/ (a link, a second name, too large) is the mod's to fix; the gallery's asks of
        // a share (a picture, a recipe) are not.
        let skipped = found.findings.filter { $0.path.hasPrefix("\(PartFiles.modsName)/") }.map(\.line)
        switch await check(room.modID, of: room, staged: staged, skipped: skipped, dark: dark, pin: pin) {
        case .success(let prepared): return prepared
        case .failure(let problem):
            staged.discard()
            throw problem
        }
    }

    /// Every mod of a room's set copied once and checked one by one. Throws only when nothing can be offered: the copy
    /// or the runner failed, or no mod passed (then the problem lists every mod's findings, each line under its folder).
    static func prepareSet(_ room: RoomTab, dark: Bool,
                           pin: @Sendable (PartManifest) async -> [String: String]?) async throws(Problem) -> PreparedSet {
        var found = ShareRepo.Read()
        guard let staged = ShareRepo.stage(room.url, into: &found) else { throw Problem("Coral couldn't copy what was made") }
        var mods: [Prepared] = []
        var notReady: [NotReady] = []
        let alreadyAdded = room.modIDs.filter { room.added.contains($0) }
        for id in room.notAdded {
            let prefix = "\(PartFiles.modsName)/\(id)/"
            let skipped = found.findings.filter { $0.path.hasPrefix(prefix) || $0.path == prefix.dropLast() }.map(\.line)
            switch await check(id, of: room, staged: staged, skipped: skipped, dark: dark, pin: pin) {
            case .success(let prepared): mods.append(prepared)
            case .failure(let problem):
                if problem == runnerMissing {
                    staged.discard()
                    throw problem
                }
                notReady.append(NotReady(modID: id, problem: problem))
            }
        }
        guard !mods.isEmpty else {
            staged.discard()
            guard !notReady.isEmpty else { throw Problem("Every mod made here is already added to Coral") }
            guard notReady.contains(where: { !$0.problem.lines.isEmpty || $0.problem.words != notMadeWords }) else {
                throw Problem(notReady.count == 1 ? "\(notReady[0].modID) isn't made yet" : "None of the \(notReady.count) mods is made yet")
            }
            let lines = notReady.flatMap { item in item.problem.lines.isEmpty ? ["mods/\(item.modID): \(item.problem.words)"] : item.problem.lines }
            throw Problem("Coral's check found what has to be fixed first", lines: Array(lines.prefix(12)))
        }
        return PreparedSet(room: room, staged: staged, mods: mods, notReady: notReady, alreadyAdded: alreadyAdded)
    }

    static let notMadeWords = "isn't made yet"
    private static let runnerMissing = Problem("Coral couldn't try it: its runner isn't there")

    /// One mod of the copy (`id`, a folder of the room) checked in the runner, with what the copy left out of it.
    private static func check(_ id: String, of room: RoomTab, staged: ShareRepo.Staged, skipped: [String], dark: Bool,
                              pin: @Sendable (PartManifest) async -> [String: String]?) async -> Result<Prepared, Problem> {
        let modURL = staged.url.appendingPathComponent("\(PartFiles.modsName)/\(id)", isDirectory: true)
        var info = stat()
        guard lstat(modURL.appendingPathComponent(PartFiles.manifestName).path, &info) == 0 else {
            return .failure(room.modIDs.count == 1 ? Problem("mods/\(id)/mod.json isn't there yet") : Problem(notMadeWords))
        }
        let checked = await PartsTool.check(id, in: staged.folder, dark: dark)
        if checked.reply.code == 4 { return .failure(runnerMissing) }
        let sample = await MainActor.run { PartsTool.sampleLine }
        let errors = checked.reply.out.split(separator: "\n").map(String.init).filter { line in
            line != "ok" && line != sample && !line.contains(": warning:")
                && line.range(of: #"^\d+ (error|warning)s?(, \d+ warnings?)?$"#, options: .regularExpression) == nil
        }
        guard checked.reply.code == 0, skipped.isEmpty else {
            let lines = skipped + errors.map { "mods/\(id)" + ($0.hasPrefix(":") ? "" : "/") + $0 }
            return .failure(Problem("Coral's check found what has to be fixed first",
                                    lines: Array(lines.prefix(8)).map { PartFinding.plain($0, limit: 300) }))
        }
        let manifest: PartManifest
        do throws(PartProblem) {
            manifest = try PartFiles.read(id, in: staged.folder).manifest
        } catch {
            return .failure(Problem("mods/\(id) can't be read"))
        }
        let programs = await pin(manifest)
        return .success(Prepared(room: room, staged: staged, manifest: manifest, programs: programs,
                                 rows: ModConsentText.rows(manifest, programs: programs ?? [:]), cannot: ModConsentText.cannot(manifest.powers),
                                 digest: GalleryInstall.digest(of: modURL), madeAs: id == room.modID ? nil : id))
    }

    /// The name it goes in under: the room's id when the person has nothing by it, else `<id>-2` … `<id>-9`.
    static func freeName(_ id: String, in folder: ConfigFolder) -> String? {
        HerdrBringIn.freeID(id) { HerdrBringIn.hasMod($0, in: folder) }
    }

    /// The card's yes: the checked copy into `mods/` under a free name, its id and credit set, the card's powers kept as
    /// the mod's consent. Returns the name it went in under and its digest as added (for Undo).
    static func install(_ prepared: Prepared, folder: ConfigFolder, store: ModPowerStore) throws(Problem) -> (name: String, digest: String) {
        let added = try place(prepared.source, digest: prepared.digest, id: prepared.modID, title: prepared.title,
                              credit: prepared.room.credit, folder: folder)
        // The yes covers exactly the powers the card showed; a program not on this Mac is asked per project instead.
        if let programs = prepared.programs {
            var mine = prepared.manifest
            mine.id = added.name
            store.addConsent(mod: added.name, keys: ModGrant.powerKeys(of: mine, programs: programs))
        }
        return added
    }

    /// A checked copy into `mods/` under a free name, by an exclusive rename, its id and credit set. No yes is kept here.
    static func place(_ source: URL, digest: String, id: String, title: String, credit: String,
                      folder: ConfigFolder) throws(Problem) -> (name: String, digest: String) {
        guard GalleryInstall.digest(of: source) == digest, !digest.isEmpty else {
            throw Problem("What was made changed after Coral checked it: nothing was added")
        }
        guard let name = freeName(id, in: folder) else {
            throw Problem("You already have a mod called \(id), and Coral couldn't find another name for this one")
        }
        let mods = folder.url.appendingPathComponent(PartFiles.modsName, isDirectory: true)
        try? FileManager.default.createDirectory(at: mods, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let hidden = ".adding-\(UUID().uuidString)"
        let target = mods.appendingPathComponent(hidden, isDirectory: true)
        do {
            try FileManager.default.copyItem(at: source, to: target)
            let manifestURL = target.appendingPathComponent(PartFiles.manifestName)
            guard var json = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            json["id"] = name
            // The credit the recipe came with, whatever the agent wrote there.
            json["remixedFrom"] = credit
            try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]).write(to: manifestURL)
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw Problem("Coral couldn't copy \(title) in")
        }
        let modsFD = open(mods.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard modsFD >= 0 else {
            try? FileManager.default.removeItem(at: target)
            throw Problem("Coral couldn't open mods/")
        }
        let moved = renameatx_np(modsFD, hidden, modsFD, name, UInt32(RENAME_EXCL)) == 0
        close(modsFD)
        guard moved else {
            try? FileManager.default.removeItem(at: target)
            throw Problem("Something named \(name) appeared while adding it: nothing was replaced")
        }
        return (name, GalleryInstall.digest(of: mods.appendingPathComponent(name, isDirectory: true)))
    }

    /// A set's yes: every mod that passed, each as `install` puts one in. All or nothing: when one can't go in, the ones
    /// added before it are taken out again (`takeBack`) and the problem names it; `kept` names any that couldn't be.
    static func installAll(_ set: PreparedSet, folder: ConfigFolder, store: ModPowerStore) throws(Problem) -> [(name: String, digest: String)] {
        var added: [(name: String, digest: String)] = []
        for prepared in set.mods {
            do {
                added.append(try install(prepared, folder: folder, store: store))
            } catch {
                let kept = added.reversed().filter { !takeBack($0.name, folder: folder, store: store) }.map(\.name)
                throw Problem("\(prepared.title): \(error.words)", kept: kept)
            }
        }
        return added
    }

    /// A rollback of the yes, moments after it: the folder `install` just made by an exclusive rename goes whatever is
    /// in it now (a link in its place is removed, never followed), and its consent always goes. True when it is gone.
    @discardableResult
    static func takeBack(_ name: String, folder: ConfigFolder, store: ModPowerStore) -> Bool {
        store.revoke(mod: name, project: nil)
        guard PartFiles.isID(name) else { return false }
        let url = folder.url.appendingPathComponent("\(PartFiles.modsName)/\(name)", isDirectory: false)
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return true }
        try? FileManager.default.removeItem(at: url)
        return lstat(url.path, &info) != 0
    }

    /// Undo: the mod goes again, only while it is as it was added (`digest`), and the yes with it.
    @discardableResult
    static func undo(_ name: String, digest: String, folder: ConfigFolder, store: ModPowerStore) -> Bool {
        let url = folder.url.appendingPathComponent("\(PartFiles.modsName)/\(name)", isDirectory: true)
        guard !digest.isEmpty, GalleryInstall.digest(of: url) == digest else { return false }
        try? FileManager.default.removeItem(at: url)
        store.revoke(mod: name, project: nil)
        return true
    }
}
#endif
