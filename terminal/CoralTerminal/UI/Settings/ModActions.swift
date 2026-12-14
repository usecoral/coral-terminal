import AppKit
import CoralParts
import Foundation

/// A mod's yes in one project, for Settings › Mods' switches (D3.2), as GitHub's page does it for Coral's own: on gives
/// the yes with no card when the person already said yes to these powers (the Install yes counts, decided 2026-11-23),
/// else the card asks there; off takes it back there.
@MainActor
enum ModProjects {
    static func allowed(_ manifest: PartManifest, folder: String, broker: PartBroker = .shared) -> ModGrant? {
        guard let real = RealPath.of(folder) else { return nil }
        return broker.validGrant(manifest, project: real)
    }

    /// "Allowed Nov 23", "Not allowed".
    static func words(_ grant: ModGrant?) -> String {
        guard let grant else { return "Not allowed" }
        return "Allowed " + grant.grantedAt.formatted(.dateTime.month(.abbreviated).day())
    }

    /// Off takes the yes back in the project. On extends the yes the person gave elsewhere (same powers, no card); with
    /// Don't allow said there, a program not found or nothing to carry over, the card asks the next time it shows there.
    static func setAllowed(_ on: Bool, manifest: PartManifest, folder: String, broker: PartBroker = .shared,
                           consent: ModConsent = .shared) async {
        guard let real = RealPath.of(folder) else { return }
        guard on else {
            consent.takeBack(manifest.id, project: real)
            return
        }
        if broker.store.isDenied(mod: manifest.id, project: real) {
            consent.askAgain(manifest, project: real)
            return
        }
        guard case .success(let programs) = await broker.pinPrograms(for: manifest),
              case .success = broker.extend(manifest, to: real, programs: programs) else {
            consent.shown(manifest, project: real, carryOver: false)
            return
        }
    }
}

/// "This week" on a mod's page (D3.2): what the power log says it did in the last 7 days, one line per kind of use.
enum ModWeek {
    struct Line: Equatable, Identifiable {
        let label: String
        var count: Int
        var last: Date?
        var id: String { label }
    }

    /// Runs by their first three words ("Ran gh pr list"), the other powers by what they are, refusals last and always
    /// there (0 is the good sign). A scheduled run written once an hour with "N more like it" counts N more.
    static func lines(_ uses: [PowerUse], now: Date = Date()) -> [Line] {
        var lines: [Line] = []
        var refused = Line(label: "Refused", count: 0)
        for use in uses where now.timeIntervalSince(use.time) < 7 * 24 * 3600 {
            let more = use.reason.flatMap { reason -> Int? in
                guard let match = reason.firstMatch(of: /(\d+) more like it/) else { return nil }
                return Int(match.output.1)
            } ?? 0
            if use.outcome == .refused {
                refused.count += 1 + more
                refused.last = max(refused.last ?? use.time, use.time)
                continue
            }
            guard let label = label(use) else { continue }
            if let index = lines.firstIndex(where: { $0.label == label }) {
                lines[index].count += 1 + more
                lines[index].last = max(lines[index].last ?? use.time, use.time)
            } else {
                lines.append(Line(label: label, count: 1 + more, last: use.time))
            }
        }
        return lines.sorted { $0.count > $1.count } + [refused]
    }

    static func label(_ use: PowerUse) -> String? {
        switch (use.power, use.outcome) {
        case ("runs", .ran), ("runs.job", .started), ("runs.tab", .opened), ("runs.tab", .started):
            let words = use.summary.split(separator: " ").prefix(3).map { word in
                word.hasPrefix("<") ? "\u{2026}" : (String(word) as NSString).lastPathComponent
            }
            return words.isEmpty ? "Ran a command" : "Ran " + words.joined(separator: " ")
        case ("agents.send", .sent): return "Sent text to an agent"
        case ("agents.start", _) where use.outcome != .failed: return "Started an agent"
        case ("opens.links", .opened): return "Opened a link"
        case ("opens.files", .opened): return "Opened a file"
        case ("reads.screens", _) where use.outcome != .failed: return "Read a terminal"
        case ("reads.files", _) where use.outcome != .failed: return "Read a file"
        case ("writes.files", _) where use.outcome != .failed: return "Wrote a file"
        case ("net", _) where use.outcome != .failed: return "Reached the internet"
        default: return nil
        }
    }
}

/// Remove… on a mod's page (D3.2; the user, 2026-11-23: the recommendation): after Coral's confirm, the folder goes to
/// the Trash, and with it every yes and what the mod kept (the manager forgets a mod whose folder is gone), its off
/// flag, and what the gallery's record kept of it.
@MainActor
enum ModRemoval {
    enum Result: Equatable { case removed, notFound, failed }

    static func remove(_ id: String, manager: PartsManager = .shared, trash: (URL) throws -> Void = { url in
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }) async -> Result {
        guard ModsList.isPersons(id), PartFiles.modURL(id, in: manager.folder) != nil else { return .notFound }
        // `mods/<id>` and, from before the rename, `parts/<id>`: every copy under the id goes, or the next scan loads the
        // one left under the same id. Each is checked to be a plain folder of this user's right before it moves.
        var moved = 0
        while let url = PartFiles.modURL(id, in: manager.folder), moved < 2 {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid() else { return .failed }
            do {
                try trash(url)
            } catch {
                return moved == 0 ? .failed : .removed
            }
            moved += 1
        }
        // Whatever it was (on, off, never loaded): its yes, what it kept, its off flag and its gallery record go now,
        // not only when a scan happens to see the folder go.
        ModSwitch.forget(id)
        manager.forget(id)
        #if MAKE_IT_YOURS
        forgetGallery(id, records: .app)
        #endif
        manager.scan()
        await manager.settle()
        return .removed
    }

    #if MAKE_IT_YOURS
    /// The gallery's record no longer names the mod: an install with nothing else left goes, and the version before kept
    /// for it is thrown away (it would come back by a Restore nobody can reach).
    /// `kind`: a mod's by default; a layout's for Remove… on its card.
    static func forgetGallery(_ id: String, kind: GalleryInstall.Kind = .mod, records: GalleryRecords) {
        guard var install = records.install(of: kind, named: id) else { return }
        install.things.removeAll { $0.kind == kind && $0.installedAs == id }
        // Nothing of the version before can come back once its record goes: every thing it kept is thrown away, by
        // descriptor, never through a link.
        for thing in install.previous?.things ?? [] { GalleryInstall.discardPrevious(thing, records: records) }
        install.previous = nil
        if install.things.isEmpty {
            records.remove(repoID: install.repoID)
        } else {
            records.save(install)
        }
    }
    #endif
}
