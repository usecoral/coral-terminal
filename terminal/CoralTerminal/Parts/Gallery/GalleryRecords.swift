#if MAKE_IT_YOURS
import Foundation

/// P8.4: what came from the gallery, kept in `gallery.json` beside the config folder (Coral's own, never shared and
/// never in History): each install's repo by GitHub's id, the commit and tag, and each thing's name here with the
/// digest of what was installed. A thing whose files no longer match its digest was changed by the person (or their
/// agent) and is theirs: the author's updates stop for it (decided 2026-11-23). The one version back a quiet update
/// keeps for Restore is in `Gallery/previous/` beside it.
final class GalleryRecords: @unchecked Sendable {
    struct Install: Codable, Equatable, Sendable {
        let repoID: Int64
        let fullName: String
        let owner: String
        let commit: String
        let tag: String?
        var things: [GalleryInstall.Thing]
        let at: Date
        /// The version this one replaced, while its files wait in `Gallery/previous/` (Settings › Mods' Restore, D3.6):
        /// set by an update that set something aside, gone once that version is back or a newer one replaced it.
        var previous: Previous? = nil

        /// Who it is, "@owner".
        var by: String { "@" + owner }
        /// "v2.0", else "commit 9e41c07".
        var version: String { Self.version(tag: tag, commit: commit) }

        static func version(tag: String?, commit: String) -> String { tag ?? "commit " + String(commit.prefix(7)) }

        /// The record of the version before, as it was installed.
        var before: Install? {
            previous.map { Install(repoID: repoID, fullName: fullName, owner: owner, commit: $0.commit, tag: $0.tag, things: $0.things, at: $0.at) }
        }
    }

    struct Previous: Codable, Equatable, Sendable {
        let commit: String
        let tag: String?
        let things: [GalleryInstall.Thing]
        let at: Date
    }

    private struct File: Codable {
        var api = 1
        var installs: [Install] = []
        /// A newer version the person kept the older one over (Keep on the card, Restore after a quiet update), by repo
        /// id: not offered again until there is a newer one still.
        var declined: [String: String]? = nil
        /// The tag of each declined version, by repo id, for Settings' "v0.4 kept over v0.5".
        var declinedTags: [String: String]? = nil
    }

    let url: URL
    let previousRoot: URL
    private let lock = NSLock()

    /// The app's: beside its config folder.
    static let app = GalleryRecords(beside: ConfigFolder.app.url.deletingLastPathComponent())

    init(beside place: URL) {
        url = place.appendingPathComponent("gallery.json")
        previousRoot = place.appendingPathComponent("Gallery", isDirectory: true).appendingPathComponent("previous", isDirectory: true)
    }

    var installs: [Install] { lock.withLock { read().installs } }

    func install(repoID: Int64) -> Install? { installs.first { $0.repoID == repoID } }

    /// Which install a thing here came from, by kind and its name here.
    func install(of kind: GalleryInstall.Kind, named name: String) -> Install? {
        installs.first { $0.things.contains { $0.kind == kind && $0.installedAs == name } }
    }

    @discardableResult
    func save(_ install: Install) -> Bool {
        lock.withLock {
            var file = read()
            file.installs.removeAll { $0.repoID == install.repoID }
            file.installs.append(install)
            return write(file)
        }
    }

    func remove(repoID: Int64) {
        lock.withLock {
            var file = read()
            file.installs.removeAll { $0.repoID == repoID }
            _ = write(file)
        }
    }

    func decline(_ repoID: Int64, commit: String, tag: String? = nil) {
        lock.withLock {
            var file = read()
            file.declined = (file.declined ?? [:]).merging([String(repoID): commit]) { $1 }
            var tags = file.declinedTags ?? [:]
            tags[String(repoID)] = tag
            file.declinedTags = tags.isEmpty ? nil : tags
            _ = write(file)
        }
    }

    /// The newer version kept away from (Keep on the card, Restore after a quiet update), as "v0.5" or "commit 1a2b3c4";
    /// nil when none is, or it is the one installed now.
    func declined(_ install: Install) -> String? {
        lock.withLock {
            let file = read()
            guard let commit = file.declined?[String(install.repoID)], commit != install.commit else { return nil }
            return Install.version(tag: file.declinedTags?[String(install.repoID)], commit: commit)
        }
    }

    /// Settings' "Show v0.5…": the version kept away from may be offered again.
    func undecline(_ repoID: Int64) {
        lock.withLock {
            var file = read()
            file.declined?[String(repoID)] = nil
            file.declinedTags?[String(repoID)] = nil
            _ = write(file)
        }
    }

    func isDeclined(_ repoID: Int64, commit: String) -> Bool {
        lock.withLock { read().declined?[String(repoID)] == commit }
    }

    /// Where one thing's previous version is kept, its folder made (0700): `previous/<kind>/<name here>`.
    func previousFolder(for thing: GalleryInstall.Thing) -> URL? {
        let folder = previousRoot.appendingPathComponent(thing.kind.rawValue, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return nil
        }
        return folder.appendingPathComponent(thing.installedAs + (thing.kind == .mod ? "" : ".json"))
    }

    /// Whether the version before of a thing is kept (`previous/<kind>/<name here>`), without making its folder.
    func hasPrevious(_ thing: GalleryInstall.Thing) -> Bool {
        let path = previousRoot.appendingPathComponent(thing.kind.rawValue, isDirectory: true)
            .appendingPathComponent(thing.installedAs + (thing.kind == .mod ? "" : ".json")).path
        var info = stat()
        return lstat(path, &info) == 0
    }

    /// Whether the kept version before of a thing is still what was installed then (its digest): Restore puts back only
    /// that, never files changed while they waited.
    func previousIsAsInstalled(_ thing: GalleryInstall.Thing) -> Bool {
        let path = previousRoot.appendingPathComponent(thing.kind.rawValue, isDirectory: true)
            .appendingPathComponent(thing.installedAs + (thing.kind == .mod ? "" : ".json"))
        let now = GalleryInstall.digest(of: path)
        return !now.isEmpty && !thing.digest.isEmpty && now == thing.digest
    }

    /// Whether a thing here is no longer what was installed: changed, or gone.
    static func isChanged(_ thing: GalleryInstall.Thing, in folder: ConfigFolder) -> Bool {
        let path = switch thing.kind {
        case .mod: "\(PartFiles.modsName)/\(thing.installedAs)"
        case .theme: "\(PartFiles.themesName)/\(thing.installedAs).json"
        case .layout: "\(PartFiles.layoutsName)/\(thing.installedAs).json"
        }
        // Unreadable or gone is never "as installed": an empty digest matches nothing.
        let now = GalleryInstall.digest(of: folder.url.appendingPathComponent(path))
        return now.isEmpty || thing.digest.isEmpty || now != thing.digest
    }

    private func read() -> File {
        guard let data = PartFiles.plainFile(at: url, limit: 4 * 1024 * 1024),
              var file = try? Self.decoder.decode(File.self, from: data) else { return File() }
        // Only names Coral itself gives: a record changed by hand can't point a removal or a rename outside its folder.
        let named = { (thing: GalleryInstall.Thing) in PartFiles.isID(thing.installedAs) && PartFiles.isID(thing.name) }
        // And only what GitHub would give: a repo, an owner, a 40-hex commit, a short plain tag (Settings shows them).
        file.installs = file.installs.filter { install in
            install.things.allSatisfy(named) && (install.previous?.things.allSatisfy(named) ?? true)
                && Self.isRepo(install.fullName) && install.fullName.hasPrefix(install.owner + "/") && GalleryLink.isCommit(install.commit)
                && Self.isTag(install.tag) && (install.previous.map { GalleryLink.isCommit($0.commit) && Self.isTag($0.tag) } ?? true)
        }
        file.declinedTags = file.declinedTags?.filter { Self.isTag($0.value) }
        return file
    }

    /// "owner/name" as GitHub gives them.
    static func isRepo(_ text: String) -> Bool {
        text.wholeMatch(of: /[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})\/[A-Za-z0-9._-]{1,100}/) != nil && !text.hasSuffix("/.") && !text.hasSuffix("/..")
    }

    /// A version tag Coral shows: plain ASCII letters, digits and `.-_+`, at most 40.
    static func isTag(_ tag: String?) -> Bool {
        guard let tag else { return true }
        return (1...40).contains(tag.count) && tag.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || ".-_+".contains($0)) }
    }

    private func write(_ file: File) -> Bool {
        guard let data = try? Self.encoder.encode(file) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            chmod(url.path, 0o600)
            return true
        } catch {
            return false
        }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
#endif
