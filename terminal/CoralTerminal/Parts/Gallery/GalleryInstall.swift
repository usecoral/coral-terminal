#if MAKE_IT_YOURS
import CoralParts
import CryptoKit
import Darwin
import Foundation

/// P8.4 (docs/36 §17.4): install from the gallery, and the update that follows.
///
/// `prepare` is everything before the card, and runs nothing of the repo's: GitHub is asked which repo the link's id
/// is now (it must still be the link's name and public), whether the commit is one of the repo's versions now (a
/// version tag's or the default branch's newest, from git's ref list: a moved tag or a force-pushed commit is not),
/// then that commit's tarball is unpacked into a private folder under the gallery's rules and Coral's full check runs
/// on it, each mod tried in the runner with no powers (`PartsTool.validated`). The card is built from the files.
///
/// `install` is the card's yes: each thing copied into the config folder under its own name, or `<name>-<owner>` when
/// one of the person's own (or someone else's install) has that name, never over anything; the powers the card showed
/// stored as the mod's consent (decided 2026-11-23: the Install yes covers them); the install kept in `gallery.json`
/// beside the config folder, with each thing's digest, so a later change by the person (or their agent) makes it
/// theirs and stops the author's updates (decided 2026-11-23).
enum GalleryInstall {
    struct Problem: Error, Equatable {
        /// One line: why nothing was installed.
        let words: String
        /// What Coral's check said, a line each (`mods/x/view.js:4: error: …`), when that was why.
        var lines: [String] = []
        init(_ words: String, lines: [String] = []) {
            self.words = words
            self.lines = lines
        }
    }

    enum Kind: String, Codable, Sendable { case mod, layout, theme }

    /// One thing of the repo's, and the name it has (or will have) in the person's config folder.
    struct Thing: Codable, Equatable, Sendable {
        let kind: Kind
        /// Its name in the repo.
        let name: String
        /// Its name here: the repo's, else `<name>-<owner>` when that one was taken.
        var installedAs: String
        /// SHA-256 of what was installed, so a change by the person is told from the author's files.
        var digest: String = ""
        var renamed: Bool { installedAs != name }
    }

    struct Prepared {
        let link: GalleryLink
        let repo: GalleryGitHub.Repo
        /// The version tag naming the commit, if one does.
        let tag: String?
        /// The repo at the commit, unpacked; `discard` once answered.
        let staged: ShareRepo.Staged
        var things: [Thing]
        /// Each mod's manifest as read from the files, by its name in the repo.
        let manifests: [String: PartManifest]
        /// The programs each mod runs, found on this Mac (nil: one isn't, so the yes is asked per project instead).
        let programs: [String: [String: String]]
        /// The card's It can, every mod's powers once each, in the consent card's own words.
        let rows: [ModConsentRow]
        let cannot: [String]
        /// An install of this repo already here: this is the same repo again (a newer commit, or the same one).
        let replacing: GalleryRecords.Install?
        /// What was checked, by kind and name in the repo: Install copies only these bytes (the private folder could
        /// otherwise change between the check and the yes).
        var checked: [String: String] = [:]
        var title: String {
            if things.count == 1, let only = things.first, only.kind == .mod, let name = manifests[only.name]?.name {
                return ModConsentText.name(name)
            }
            return repo.name
        }
        func discard() { staged.discard() }
    }

    /// Asks GitHub, fetches, unpacks and checks. Nothing of the repo's runs here but the check's own trial.
    static func prepare(_ link: GalleryLink, fetch: any GalleryFetching, folder: ConfigFolder, records: GalleryRecords,
                        dark: Bool, pin: @Sendable (PartManifest) async -> [String: String]?) async throws(Problem) -> Prepared {
        let repo: GalleryGitHub.Repo
        let refs: GalleryRefs
        let tarball: Data
        do {
            repo = try await fetch.repo(id: link.repoID)
            guard repo.fullName.lowercased() == link.fullName.lowercased() else {
                throw Problem("This link is for \(link.fullName), and that repo is now \(repo.fullName). Reload the gallery's page.")
            }
            guard !repo.isPrivate else { throw Problem("\(repo.fullName) isn't public any more") }
            refs = try await fetch.refs(repo.fullName)
            guard refs.holds(link.commit) else {
                throw Problem("Commit \(link.shortCommit) isn't one of \(repo.fullName)'s versions now. The author changed it after the gallery checked it. Reload the page for the newest version.")
            }
            tarball = try await fetch.tarball(repo.fullName, commit: link.commit)
        } catch let problem as GalleryGitHub.Problem {
            throw Problem(problem.words)
        } catch let problem as Problem {
            throw problem
        } catch {
            throw Problem("GitHub can't be reached")
        }
        let staged: ShareRepo.Staged
        do {
            staged = try GalleryTarball.unpack(tarball, commit: link.commit)
        } catch {
            throw Problem(error.words)
        }
        let checked = await PartsTool.validated(staged.url, dark: dark)
        guard !checked.failed else {
            staged.discard()
            let sample = await MainActor.run { PartsTool.sampleLine }
            let errors = checked.lines.filter { !$0.contains(": warning:") && $0 != sample }
            throw Problem(checked.noRunner == nil ? "Coral's check found what has to be fixed first" : "Coral couldn't try it: its runner isn't there",
                          lines: Array(errors.prefix(8)))
        }
        let contents = checked.read.contents
        var manifests: [String: PartManifest] = [:]
        for id in contents.mods {
            guard let manifest = try? PartFiles.read(id, in: staged.folder).manifest else {
                staged.discard()
                throw Problem("mods/\(id) can't be read")
            }
            manifests[id] = manifest
        }
        let replacing = records.install(repoID: repo.id)
        // An older version over the one installed is refused: a link could otherwise put back a version with a fixed
        // flaw. Undo or Restore is how the person goes back.
        if let had = replacing?.tag.flatMap(GalleryRefs.version), let now = refs.tag(of: link.commit).flatMap(GalleryRefs.version),
           now.lexicographicallyPrecedes(had) {
            staged.discard()
            throw Problem("This is an older version than the \(replacing?.tag ?? "") you have")
        }
        var things: [Thing] = []
        do throws(Problem) {
            things = try names(contents, owner: repo.owner, in: folder, replacing: replacing, staged: staged)
        } catch {
            staged.discard()
            throw error
        }
        var programs: [String: [String: String]] = [:]
        var rows: [ModConsentRow] = []
        var powers = PartPowers()
        for id in contents.mods {
            guard let manifest = manifests[id] else { continue }
            let found = await pin(manifest)
            if let found { programs[id] = found }
            for row in ModConsentText.rows(manifest, programs: found ?? [:]) where !rows.contains(where: { $0.id == row.id }) {
                rows.append(row)
            }
            powers.runs += manifest.powers.runs
            powers.agents += manifest.powers.agents
            powers.net += manifest.powers.net
            powers.opens += manifest.powers.opens
            powers.writes += manifest.powers.writes
        }
        var prepared = Prepared(link: link, repo: repo, tag: refs.tag(of: link.commit), staged: staged, things: things,
                                manifests: manifests, programs: programs, rows: rows, cannot: ModConsentText.cannot(powers),
                                replacing: replacing)
        for thing in things { prepared.checked["\(thing.kind.rawValue)/\(thing.name)"] = digest(of: where_(thing, staged: staged).2) }
        return prepared
    }

    /// Where each thing goes: its own name, the name the same repo's install gave it before, or `<name>-<owner>` when
    /// the name is the person's (or another repo's). A layout from the repo that names a renamed mod or theme is
    /// refused: rewriting a stranger's layout is how it would quietly differ from what was checked.
    static func names(_ contents: ShareRepo.Contents, owner: String, in folder: ConfigFolder,
                      replacing: GalleryRecords.Install?, staged: ShareRepo.Staged) throws(Problem) -> [Thing] {
        let suffix = owner.lowercased()
        func pick(_ kind: Kind, _ name: String, taken: (String) -> Bool) throws(Problem) -> Thing {
            // The same repo's earlier install, as installed: replaced (and set aside for Restore). Changed since by the
            // person or their agent, it is theirs now (decided 2026-11-23) and is left alone like any of theirs.
            if let before = replacing?.things.first(where: { $0.kind == kind && $0.name == name }),
               PartFiles.isID(before.installedAs), !GalleryRecords.isChanged(before, in: folder) {
                return Thing(kind: kind, name: name, installedAs: before.installedAs)
            }
            for candidate in [name, "\(name)-\(suffix)"] + (2...9).map({ "\(name)-\(suffix)-\($0)" })
            where PartFiles.isID(candidate) && !taken(candidate) {
                return Thing(kind: kind, name: name, installedAs: candidate)
            }
            throw Problem("You already have a \(kind.rawValue) called \(name), and Coral couldn't find another name for this one")
        }
        let root = folder.url
        func exists(_ path: String) -> Bool {
            var info = stat()
            return lstat(root.appendingPathComponent(path).path, &info) == 0
        }
        var things: [Thing] = []
        for id in contents.mods {
            things.append(try pick(.mod, id) { exists("\(PartFiles.modsName)/\($0)") || exists("\(PartFiles.modsName)/\($0).previous")
                || PartFiles.coralsIDs.contains($0) || PartFiles.reservedIDs.contains($0) })
        }
        for name in contents.themes {
            things.append(try pick(.theme, name) { exists("\(PartFiles.themesName)/\($0).json") || ["coral", "black"].contains($0) })
        }
        for name in contents.layouts {
            things.append(try pick(.layout, name) { exists("\(PartFiles.layoutsName)/\($0).json") })
        }
        let renamed = things.filter { $0.renamed && $0.kind != .layout }
        for name in contents.layouts {
            guard let data = try? PartFiles.layout(name, in: staged.folder), let layout = try? CoralLayout.load(data) else { continue }
            let named = Set(ShareRepo.mods(of: layout)).union(layout.root.look.theme?.names ?? [])
            if let clash = renamed.first(where: { named.contains($0.name) }) {
                throw Problem("You already have a \(clash.kind.rawValue) called \(clash.name), and this repo's layout \(name) uses its own. Rename yours first, then install again.")
            }
        }
        return things
    }

    /// An update's powers the person hasn't said yes to, by consent key, each mod under its name here; nil when one
    /// of its programs isn't on this Mac (nothing can be compared, so the card asks).
    static func newPowers(_ prepared: Prepared, store: ModPowerStore) -> Set<String>? {
        var fresh: Set<String> = []
        for thing in prepared.things where thing.kind == .mod {
            guard var manifest = prepared.manifests[thing.name] else { continue }
            guard let programs = prepared.programs[thing.name] else { return nil }
            manifest.id = thing.installedAs
            fresh.formUnion(ModGrant.powerKeys(of: manifest, programs: programs).subtracting(store.consented(mod: thing.installedAs)))
        }
        return fresh
    }

    /// The card's rows again, with what is new marked (Figma S3: new ones in amber, over what stays).
    static func rows(_ prepared: Prepared, fresh: Set<String>) -> [ModConsentRow] {
        var rows: [ModConsentRow] = []
        for thing in prepared.things where thing.kind == .mod {
            guard let manifest = prepared.manifests[thing.name] else { continue }
            for row in ModConsentText.rows(manifest, programs: prepared.programs[thing.name] ?? [:], fresh: fresh)
            where !rows.contains(where: { $0.id == row.id }) {
                rows.append(row)
            }
        }
        return rows
    }

    /// What `install` did, for Undo.
    struct Installed: Equatable {
        let install: GalleryRecords.Install
        /// The things set aside (an older version of the same repo's), by kind and name here.
        let setAside: [Thing]
    }

    /// The card's yes. Each thing is copied in under a hidden name, then renamed into place in one step that never
    /// replaces anything; the same repo's older version is set aside first (`.previous`), so Restore can put it back.
    static func install(_ prepared: Prepared, folder: ConfigFolder, records: GalleryRecords, store: ModPowerStore) throws(Problem) -> Installed {
        guard let root = try? folder.open() else { throw Problem("Coral's config folder can't be opened") }
        defer { close(root) }
        var placed: [Thing] = []
        var setAside: [Thing] = []
        func rollBack() {
            for thing in placed { remove(thing, root: root) }
            for thing in setAside { bringBack(thing, root: root, records: records) }
        }
        for var thing in prepared.things {
            let (sub, file, source) = where_(thing, staged: prepared.staged)
            let sum = digest(of: source)
            guard !sum.isEmpty, prepared.checked["\(thing.kind.rawValue)/\(thing.name)"] == sum else {
                rollBack()
                throw Problem("\(thing.name) changed on disk after Coral checked it: nothing was installed")
            }
            if mkdirat(root, sub, 0o700) != 0, errno != EEXIST { rollBack(); throw Problem("Coral couldn't make \(sub)/") }
            if let before = prepared.replacing?.things.first(where: { $0.kind == thing.kind && $0.installedAs == thing.installedAs }),
               exists(file(thing.installedAs), in: sub, root: root) {
                // Changed since the card was built (the person, or their agent): it is theirs now, never set aside.
                guard !GalleryRecords.isChanged(before, in: folder) else {
                    rollBack()
                    throw Problem("\(thing.installedAs) changed while the card was open: it is yours now, so nothing was replaced")
                }
                guard aside(thing, sub: sub, name: file(thing.installedAs), root: root, records: records) else {
                    rollBack()
                    throw Problem("Coral couldn't set the older \(thing.installedAs) aside")
                }
                setAside.append(thing)
            }
            let hidden = ".installing-\(UUID().uuidString)"
            let target = folder.url.appendingPathComponent(sub).appendingPathComponent(hidden)
            do {
                try copy(source, to: target, thing: thing, owner: prepared.repo.owner)
            } catch {
                try? FileManager.default.removeItem(at: target)
                rollBack()
                throw Problem("Coral couldn't copy \(thing.name) in")
            }
            guard let subFD = openSub(sub, root: root) else { rollBack(); throw Problem("Coral couldn't open \(sub)/") }
            let moved = renameatx_np(subFD, hidden, subFD, file(thing.installedAs), UInt32(RENAME_EXCL)) == 0
            close(subFD)
            guard moved else {
                try? FileManager.default.removeItem(at: target)
                rollBack()
                throw Problem("Something named \(thing.installedAs) appeared while installing: nothing was replaced")
            }
            thing.digest = digest(of: folder.url.appendingPathComponent(sub).appendingPathComponent(file(thing.installedAs)))
            placed.append(thing)
        }
        // 4: what the older version of the same repo had and this one doesn't is set aside too, as it was installed,
        // so nothing loads without a record; Undo brings it back. Changed by the person: theirs, left alone.
        for old in prepared.replacing?.things ?? [] where !placed.contains(where: { $0.kind == old.kind && $0.installedAs == old.installedAs }) {
            let (sub, file, _) = where_(old, staged: nil)
            guard exists(file(old.installedAs), in: sub, root: root), !GalleryRecords.isChanged(old, in: folder) else { continue }
            guard aside(old, sub: sub, name: file(old.installedAs), root: root, records: records) else {
                rollBack()
                throw Problem("Coral couldn't set the older \(old.installedAs) aside")
            }
            setAside.append(old)
        }
        var install = GalleryRecords.Install(repoID: prepared.repo.id, fullName: prepared.repo.fullName, owner: prepared.repo.owner,
                                             commit: prepared.link.commit, tag: prepared.tag, things: placed, at: Date())
        // What was set aside is the version before, a Restore away in Settings › Mods (D3.6).
        if let old = prepared.replacing, !setAside.isEmpty {
            install.previous = GalleryRecords.Previous(commit: old.commit, tag: old.tag, things: old.things, at: old.at)
        }
        guard records.save(install) else {
            rollBack()
            throw Problem("Coral couldn't keep a note of the install")
        }
        // The Install yes is the consent for exactly these powers (decided 2026-11-23); a mod whose program isn't on
        // this Mac is asked per project, as any mod is. Kept only once the install is.
        for thing in placed where thing.kind == .mod {
            guard let manifest = prepared.manifests[thing.name], let programs = prepared.programs[thing.name] else { continue }
            var mine = manifest
            mine.id = thing.installedAs
            store.addConsent(mod: thing.installedAs, keys: ModGrant.powerKeys(of: mine, programs: programs))
        }
        return Installed(install: install, setAside: setAside)
    }

    /// Takes the install out again (the toast's Undo, a quiet update's Restore): what it placed goes, only while it is
    /// as installed; what it set aside comes back; the record goes back to the one before.
    @discardableResult
    static func undo(_ installed: Installed, before: GalleryRecords.Install?, folder: ConfigFolder, records: GalleryRecords,
                     store: ModPowerStore) -> Bool {
        guard let root = try? folder.open() else { return false }
        defer { close(root) }
        var kept: [Thing] = []
        for thing in installed.install.things {
            // Changed since: the person's now. It stays, with this install's record for it, and what it replaced stays
            // aside (the name is taken).
            guard !GalleryRecords.isChanged(thing, in: folder) else {
                kept.append(thing)
                continue
            }
            remove(thing, root: root)
            // A first install's yes goes with it, so a later mod given the same name starts from the card.
            if thing.kind == .mod, before?.things.contains(where: { $0.kind == .mod && $0.installedAs == thing.installedAs }) != true {
                store.revoke(mod: thing.installedAs, project: nil)
            }
        }
        for thing in installed.setAside where !kept.contains(where: { $0.kind == thing.kind && $0.installedAs == thing.installedAs }) {
            bringBack(thing, root: root, records: records)
        }
        if var record = before {
            // Its own version before was overwritten when it was set aside: nothing older is kept.
            record.previous = nil
            record.things = record.things.filter { old in !kept.contains { $0.kind == old.kind && $0.installedAs == old.installedAs } }
                + kept
            _ = records.save(record)
        } else if kept.isEmpty {
            records.remove(repoID: installed.install.repoID)
        } else {
            var record = installed.install
            record.things = kept
            _ = records.save(record)
        }
        return kept.isEmpty
    }

    /// Settings › Mods' Restore (D3.6): the version before comes back as a quiet update's Restore brings it, and the
    /// one installed now isn't offered again. False when there is none, or something of it was changed and stays.
    enum Restored: Equatable {
        /// The version before is back, all of it.
        case all
        /// Back, but something of the version installed was changed meanwhile and stays.
        case keptChanges
        /// Nothing moved: no version before is kept as it was, or what is installed was changed.
        case nothing
    }

    /// Whether the version before can come back: kept, as it was installed (its digest), and nothing installed now changed.
    static func canRestore(_ install: GalleryRecords.Install, folder: ConfigFolder, records: GalleryRecords) -> Bool {
        guard let before = install.before else { return false }
        let aside = before.things.filter(records.hasPrevious)
        return !aside.isEmpty && aside.allSatisfy { records.previousIsAsInstalled($0) }
            && !install.things.contains { GalleryRecords.isChanged($0, in: folder) }
    }

    @discardableResult
    static func restorePrevious(_ install: GalleryRecords.Install, folder: ConfigFolder, records: GalleryRecords,
                                store: ModPowerStore) -> Restored {
        guard canRestore(install, folder: folder, records: records), let before = install.before else { return .nothing }
        let aside = before.things.filter(records.hasPrevious)
        let all = undo(Installed(install: install, setAside: aside), before: before, folder: folder, records: records, store: store)
        // Kept away only once the version before is what the record names now.
        guard records.install(repoID: install.repoID)?.commit == before.commit else { return .nothing }
        records.decline(install.repoID, commit: install.commit, tag: install.tag)
        return all ? .all : .keptChanges
    }

    /// Throws away the version before of one thing (`Gallery/previous/<kind>/<name>`), by descriptor, never through a link.
    static func discardPrevious(_ thing: Thing, records: GalleryRecords) {
        let kind = records.previousRoot.appendingPathComponent(thing.kind.rawValue, isDirectory: true)
        let fd = open(kind.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return }
        defer { close(fd) }
        removeTree(thing.installedAs + (thing.kind == .mod ? "" : ".json"), in: fd)
    }

    // MARK: Files

    private static func where_(_ thing: Thing, staged: ShareRepo.Staged?) -> (String, (String) -> String, URL) {
        let base = staged?.url ?? URL(fileURLWithPath: "/")
        switch thing.kind {
        case .mod: return (PartFiles.modsName, { $0 }, base.appendingPathComponent("mods/\(thing.name)", isDirectory: true))
        case .theme: return (PartFiles.themesName, { "\($0).json" }, base.appendingPathComponent("themes/\(thing.name).json"))
        case .layout: return (PartFiles.layoutsName, { "\($0).json" }, base.appendingPathComponent("layouts/\(thing.name).json"))
        }
    }

    /// The copy, with the two changes Coral makes: a renamed mod's `id`, and a layout's `author` (the repo's owner,
    /// so the layout list says "@owner" and Share won't share it again as the person's own).
    private static func copy(_ source: URL, to target: URL, thing: Thing, owner: String) throws {
        let manager = FileManager.default
        switch thing.kind {
        case .mod:
            try manager.copyItem(at: source, to: target)
            if thing.renamed {
                let manifest = [PartFiles.manifestName, PartFiles.oldManifestName].map { target.appendingPathComponent($0) }
                    .first { manager.fileExists(atPath: $0.path) }
                guard let manifest, var json = try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any] else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                json["id"] = thing.installedAs
                try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]).write(to: manifest)
            }
        case .theme:
            try manager.copyItem(at: source, to: target)
        case .layout:
            guard var json = try JSONSerialization.jsonObject(with: Data(contentsOf: source)) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            json["author"] = owner
            let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
            _ = try CoralLayout.load(data)
            try data.write(to: target, options: .withoutOverwriting)
        }
    }

    private static func openSub(_ sub: String, root: Int32) -> Int32? {
        let fd = openat(root, sub, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        return fd >= 0 ? fd : nil
    }

    private static func exists(_ name: String, in sub: String, root: Int32) -> Bool {
        guard let fd = openSub(sub, root: root) else { return false }
        defer { close(fd) }
        var info = stat()
        return fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0
    }

    /// The same repo's older version moved out of the config folder into Coral's own (`GalleryRecords.previous`),
    /// one version back per thing, so it no longer loads and Restore can put it back.
    private static func aside(_ thing: Thing, sub: String, name: String, root: Int32, records: GalleryRecords) -> Bool {
        guard let fd = openSub(sub, root: root), let keep = records.previousFolder(for: thing) else { return false }
        defer { close(fd) }
        let place = open(keep.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard place >= 0 else { return false }
        defer { close(place) }
        removeTree(keep.lastPathComponent, in: place)
        return renameatx_np(fd, name, place, keep.lastPathComponent, UInt32(RENAME_EXCL)) == 0
    }

    private static func bringBack(_ thing: Thing, root: Int32, records: GalleryRecords) {
        let (sub, file, _) = where_(thing, staged: nil)
        guard let fd = openSub(sub, root: root), let keep = records.previousFolder(for: thing) else { return }
        defer { close(fd) }
        let place = open(keep.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard place >= 0 else { return }
        defer { close(place) }
        _ = renameatx_np(place, keep.lastPathComponent, fd, file(thing.installedAs), UInt32(RENAME_EXCL))
    }

    private static func remove(_ thing: Thing, root: Int32) {
        let (sub, file, _) = where_(thing, staged: nil)
        guard let fd = openSub(sub, root: root) else { return }
        defer { close(fd) }
        removeTree(file(thing.installedAs), in: fd)
    }

    /// Removes a file or a folder by descriptor, never following a link (a link itself is removed, not what it names).
    private static func removeTree(_ name: String, in dir: Int32) {
        var info = stat()
        guard fstatat(dir, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return }
        if info.st_mode & S_IFMT == S_IFDIR {
            let fd = openat(dir, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if fd >= 0 {
                for child in ShareRepo.names(fd, at: name, wrong: { _, _ in }) + hidden(fd) { removeTree(child, in: fd) }
                close(fd)
            }
            unlinkat(dir, name, AT_REMOVEDIR)
        } else {
            unlinkat(dir, name, 0)
        }
    }

    private static func hidden(_ dir: Int32) -> [String] {
        let copy = dup(dir)
        guard copy >= 0, let stream = fdopendir(copy) else { return [] }
        defer { closedir(stream) }
        var names: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self) }
            if name.hasPrefix("."), name != ".", name != ".." { names.append(name) }
        }
        return names
    }

    /// What Coral writes beside a mod for itself, left out of its digest.
    static let coralsOwn: Set<String> = [PartFiles.logName, PartFiles.shotName, PartFiles.statusName, ".DS_Store"]

    /// SHA-256 over a file, or over a folder's files (sorted relative paths and their bytes), leaving out what Coral
    /// writes beside a mod for itself (dot files, `view.error`). Empty when it can't be read.
    static func digest(of url: URL) -> String {
        var hash = SHA256()
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { return "" }
        if !isFolder.boolValue {
            guard let data = PartFiles.plainFile(at: url, limit: ShareRepo.fileBytes) else { return "" }
            hash.update(data: data)
        } else {
            // Hidden files count too (a repo's own `.config.json`), but not Coral's own beside a mod (`.log`,
            // `.shot.png`, `.status.json`), which change as it runs.
            guard let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey]) else { return "" }
            let base = url.standardizedFileURL.path
            var files: [(String, URL)] = []
            for case let file as URL in walk where (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                let relative = String(file.standardizedFileURL.path.dropFirst(base.count + 1))
                if relative == PartFiles.errorName || coralsOwn.contains(relative) { continue }
                files.append((relative, file))
            }
            for (relative, file) in files.sorted(by: { $0.0 < $1.0 }) {
                hash.update(data: Data(relative.utf8 + [0]))
                hash.update(data: PartFiles.plainFile(at: file, limit: ShareRepo.fileBytes) ?? Data())
                hash.update(data: Data([0]))
            }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

#endif
