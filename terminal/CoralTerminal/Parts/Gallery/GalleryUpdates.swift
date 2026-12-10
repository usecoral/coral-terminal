#if MAKE_IT_YOURS
import Foundation
import os

private let log = Logger(subsystem: "app.usecoral.Terminal", category: "gallery")

/// P8.4's updates that ask (docs/36 §17.4, Figma S3 and D16.8f). Once a day, and a minute after launch, each repo
/// installed from the gallery is asked for its versions through git's ref list (decided 2026-11-23: per repo, from
/// GitHub; GitHub sees the address and which repos). A newer version than the one installed is fetched and checked as an
/// install is; same powers install quietly with the version before a Restore away, new powers bring Coral's card with
/// only the new ones in amber. An install the person changed is theirs: no update reaches it. Nothing is checked while
/// a card is up or no window is open; the next round tries again.
@MainActor
final class GalleryUpdates {
    static let shared = GalleryUpdates()

    static let every: TimeInterval = 24 * 60 * 60
    static let firstAfter: TimeInterval = 60

    var fetch: any GalleryFetching = GalleryGitHub()
    var records: GalleryRecords = .app
    private var timer: Timer?
    private var running = false

    func start() {
        guard timer == nil, PartsManager.shared.isAvailable else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.firstAfter, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                await self.round()
                self.timer = Timer.scheduledTimer(withTimeInterval: Self.every, repeats: true) { [weak self] _ in
                    Task { @MainActor in await self?.round() }
                }
            }
        }
    }

    /// One look at every install.
    func round() async {
        guard !running else { return }
        running = true
        defer { running = false }
        for install in records.installs {
            guard await look(at: install) else { return }
        }
    }

    /// Settings › Mods' "Show v0.5…" (D3.6): the version kept away from is offered again, now, in the window in front.
    func check(_ repoID: Int64) async {
        // A round going through the installs finishes first (at most a minute), then this one is looked at.
        for _ in 0..<600 where running { try? await Task.sleep(for: .milliseconds(100)) }
        guard !running, let install = records.install(repoID: repoID) else { return }
        running = true
        defer { running = false }
        records.undecline(repoID)
        _ = await look(at: install)
    }

    /// One install: a newer version is fetched, checked and offered. False when no window is open to offer it in.
    private func look(at install: GalleryRecords.Install) async -> Bool {
        let folder = PartsManager.shared.folder
        if install.things.contains(where: { GalleryRecords.isChanged($0, in: folder) }) { return true }
        let refs: GalleryRefs
        do {
            refs = try await fetch.refs(install.fullName)
        } catch {
            log.info("gallery update: \(install.fullName, privacy: .public) not read: \(error.words, privacy: .public)")
            return true
        }
        guard let newest = Self.newer(than: install, in: refs), !records.isDeclined(install.repoID, commit: newest.commit) else { return true }
        let parts = install.fullName.split(separator: "/").map(String.init)
        guard parts.count == 2 else { return true }
        let link = GalleryLink(owner: parts[0], name: parts[1], repoID: install.repoID, commit: newest.commit)
        guard let ui = WorkspaceWindowController.current?.ui ?? WorkspaceWindowController.all.first?.ui else { return false }
        await ui.offerGalleryUpdate(link, from: install, fetch: fetch, records: records)
        return true
    }

    /// The repo's newest version when it is newer than the one installed: a higher version tag, or (with no tags on
    /// either side) a new default-branch commit. Never a lower tag, so a deleted tag can't roll a mod back.
    static func newer(than install: GalleryRecords.Install, in refs: GalleryRefs) -> (commit: String, tag: String?)? {
        guard let newest = refs.newest, newest.commit != install.commit else { return nil }
        if let had = install.tag.flatMap(GalleryRefs.version) {
            guard let now = newest.tag.flatMap(GalleryRefs.version), had.lexicographicallyPrecedes(now) else { return nil }
        }
        return newest
    }
}
#endif
