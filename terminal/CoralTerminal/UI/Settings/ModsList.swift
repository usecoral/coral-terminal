import CoralParts
import Foundation

/// One of the person's mods as Settings › Mods lists it (Figma D3.1, D3.5): who made it, its version and place, what it
/// can do in two words, whether it is on, and why it isn't working or updating when it isn't.
struct ModEntry: Identifiable, Equatable {
    enum Tone: Equatable { case plain, warning, error }

    /// Where it came from, when that was the gallery (P8.4).
    struct Gallery: Equatable {
        let repoID: Int64
        let repo: String
        let owner: String
        /// "v2.0", or "commit 9e41c07".
        let version: String
        let commit: String
        let at: Date
        /// The person (or their agent) changed it: it is theirs, and the author's updates stop (decided 2026-11-23).
        let changed: Bool
        /// The newer version they kept this one over, "v0.5".
        let keptOver: String?
        /// The version before, "v1.9", while its files are kept and nothing was changed.
        let before: String?
    }

    let id: String
    var name: String
    /// "1.2.0", "v2.0", "commit 9e41c07".
    var version: String?
    /// "Made here", "@mira".
    var madeBy: String
    /// "Right pane", from the window's layout; nil when the layout doesn't place it.
    var place: String?
    /// "Runs gh", "Internet": at most three, in the card's order.
    var badges: [String] = []
    var isOn: Bool
    /// Why it isn't working, when it isn't, and how loud to say it.
    var state: (words: String, tone: Tone)?
    var gallery: Gallery?
    var manifest: PartManifest?

    static func == (lhs: ModEntry, rhs: ModEntry) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.version == rhs.version && lhs.madeBy == rhs.madeBy
            && lhs.place == rhs.place && lhs.badges == rhs.badges && lhs.isOn == rhs.isOn
            && lhs.state?.words == rhs.state?.words && lhs.state?.tone == rhs.state?.tone && lhs.gallery == rhs.gallery
            && lhs.manifest == rhs.manifest
    }

    /// The row's second line: "@dacosta · v2.0 · from the gallery · Right pane", "Made here · 1.0 · Top bar · off",
    /// or what is wrong.
    var subtitle: (words: String, tone: Tone) {
        if let state { return state }
        if let gallery {
            let off = isOn ? [] : ["off"]
            if gallery.changed { return (([madeBy, gallery.version, "you changed it, so no updates"] + off).joined(separator: " \u{00B7} "), .plain) }
            if let newer = gallery.keptOver { return (([madeBy, "\(gallery.version) kept over \(newer)"] + off).joined(separator: " \u{00B7} "), .warning) }
        }
        var words = [madeBy]
        if let version = gallery?.version ?? version { words.append(version) }
        if gallery != nil { words.append("from the gallery") }
        if let place { words.append(place) }
        if !isOn { words.append("off") }
        return (words.joined(separator: " \u{00B7} "), .plain)
    }

    /// The header's line on the mod's own page: as the row says it, without the state.
    var detailLine: String {
        var words = [madeBy]
        if let version = gallery?.version ?? version { words.append(version) }
        if gallery != nil { words.append("from the gallery") }
        if let place { words.append(place) }
        return words.joined(separator: " \u{00B7} ")
    }

    /// The tile's letter.
    var letter: String { name.first.map { String($0).uppercased() } ?? "?" }
}

/// Builds Settings › Mods' list from what is on disk, the manager, the broker and the gallery's record.
@MainActor
enum ModsList {
    /// Every mod in the person's folder, Coral's own left out (decided 2026-11-14: they have no switch here), by name.
    static func entries(manager: PartsManager = .shared, broker: PartBroker = .shared, layout: CoralLayout?) async -> [ModEntry] {
        let folder = manager.folder
        let read = await Task.detached { () -> [(String, Result<PartManifest, PartProblem>)] in
            PartFiles.ids(in: folder).filter(isPersons).map { id in
                do throws(PartProblem) {
                    return (id, .success(try PartFiles.read(id, in: folder).manifest))
                } catch {
                    return (id, .failure(error))
                }
            }
        }.value
        let off = manager.offMods()
        #if MAKE_IT_YOURS
        let galleries = await Task.detached { () -> [String: ModEntry.Gallery] in gallery(in: folder, records: .app) }.value
        #else
        let galleries: [String: ModEntry.Gallery] = [:]
        #endif
        return read.map { id, result in
            entry(id, manifest: (try? result.get()) ?? manager.manifest(of: id), readProblem: result.failure?.description,
                  shown: manager.parts[id], loaded: manager.manifest(of: id) != nil, isOn: !off.contains(id),
                  paused: broker.paused.contains(id), place: layout?.slot(of: id)?.title, gallery: galleries[id])
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    nonisolated static func isPersons(_ id: String) -> Bool {
        !PartFiles.coralsIDs.contains(id) && !PartFiles.reservedIDs.contains(id) && !BundledMods.coralsOwn.contains(id)
    }

    /// One row, from what is known of it. Pure, for tests.
    nonisolated static func entry(_ id: String, manifest: PartManifest?, readProblem: String?, shown: PartShown?, loaded: Bool,
                                  isOn: Bool, paused: Bool, place: String?, gallery: ModEntry.Gallery?) -> ModEntry {
        var entry = ModEntry(id: id, name: manifest.map { ModConsentText.name($0.name) } ?? id,
                             version: manifest.map { $0.version.description },
                             madeBy: gallery.map { "@" + $0.owner } ?? manifest?.author.map { "@" + $0.name } ?? "Made here",
                             place: place, badges: manifest.map(badges) ?? [], isOn: isOn, gallery: gallery, manifest: manifest)
        guard isOn else { return entry }
        if let problem = shown?.problem {
            switch problem {
            case .stopped(let words): entry.state = ("Stopped \u{00B7} " + words, .error)
            case .edit(let words) where loaded: entry.state = ("Your last change didn't load \u{00B7} " + words, .warning)
            case .edit(let words): entry.state = ("Didn't load \u{00B7} " + words, .error)
            }
        } else if let readProblem, !loaded {
            entry.state = ("Didn't load \u{00B7} " + readProblem, .error)
        } else if paused {
            entry.state = ("Paused \u{00B7} asked for what it can't do, 3 times in a minute", .warning)
        }
        return entry
    }

    /// "Runs gh", "Runs lsof", "Internet": what it reaches beyond drawing, as the D3.1 tags say it.
    nonisolated static func badges(_ manifest: PartManifest) -> [String] {
        var badges: [String] = []
        for run in manifest.powers.runs {
            let program = (run.argv.program as NSString).lastPathComponent
            let badge = "Runs " + program
            if !program.isEmpty, !badges.contains(badge) { badges.append(badge) }
        }
        if !manifest.powers.net.isEmpty { badges.append("Internet") }
        // K14 / SW2.3: it asks the person's Claude, on their usage.
        if manifest.powers.agents.contains("ask") { badges.append(ModPowerTag.asksClaude) }
        if badges.count > 3 { badges = Array(badges.prefix(2)) + ["+\(badges.count - 2)"] }
        return badges
    }

    #if MAKE_IT_YOURS
    /// What came from the gallery, by the mod's name here.
    nonisolated static func gallery(in folder: ConfigFolder, records: GalleryRecords) -> [String: ModEntry.Gallery] {
        var found: [String: ModEntry.Gallery] = [:]
        for install in records.installs {
            let before = install.previous.flatMap { previous in
                GalleryInstall.canRestore(install, folder: folder, records: records)
                    ? GalleryRecords.Install.version(tag: previous.tag, commit: previous.commit) : nil
            }
            for thing in install.things where thing.kind == .mod {
                found[thing.installedAs] = ModEntry.Gallery(repoID: install.repoID, repo: install.fullName, owner: install.owner,
                                                            version: install.version, commit: install.commit, at: install.at,
                                                            changed: GalleryRecords.isChanged(thing, in: folder),
                                                            keptOver: records.declined(install), before: before)
            }
        }
        return found
    }
    #endif
}

private extension Result {
    var failure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
