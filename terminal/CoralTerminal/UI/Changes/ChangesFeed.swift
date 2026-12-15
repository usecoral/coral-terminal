import Foundation

/// R.3: the trees each real tab's scopes start from, kept across relaunches: "This turn" from the moment a prompt
/// started the agent's turn, "Since you last looked" from the last time its changes closed. Sha and folder only,
/// never contents (`changes-snapshots.json` in Coral Terminal's Application Support folder, 0600). One for the app:
/// a tab's turn starts in whichever window holds it.
@MainActor
final class ChangesSnapshots {
    static let shared = ChangesSnapshots()

    /// At most this many tabs are kept, the newest.
    static let maxKept = 200

    private struct Saved: Codable {
        var turns: [String: GitChanges.Snapshot] = [:]
        var looked: [String: GitChanges.Snapshot] = [:]
    }

    private var saved = Saved()
    /// A turn's snapshot still being written, by tab.
    private var pending: [String: Task<Void, Never>] = [:]
    private let fileURL: URL?

    init(fileURL: URL? = ChangesSnapshots.defaultURL) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(Saved.self, from: data) {
            saved = decoded
        }
    }

    nonisolated static var defaultURL: URL? {
        AgentGuard.appSupportFolder.appendingPathComponent("changes-snapshots.json")
    }

    func turn(_ tab: String) -> GitChanges.Snapshot? { saved.turns[tab] }
    func looked(_ tab: String) -> GitChanges.Snapshot? { saved.looked[tab] }

    /// A prompt started a turn in `folder`: the working tree as it is now is where This turn starts. A newer prompt
    /// replaces a save still running. `then` runs once it is saved (or failed: not a repository).
    func turnStarted(_ tab: String, folder: String, now: Date = Date(), then: @escaping @MainActor () -> Void = {}) {
        pending[tab]?.cancel()
        pending[tab] = Task { [weak self] in
            let snapshot = await GitChanges.snapshot(folder: folder, at: now)
            guard !Task.isCancelled, let self else { return }
            self.pending[tab] = nil
            // A turn whose start couldn't be read has none: never the turn before's, which Undo turn would go back to.
            self.saved.turns[tab] = snapshot
            self.save()
            then()
            // Pinned, so git keeps the tree Undo turn goes back to (docs/42 item 2).
            if let snapshot { await TurnCheckpoints.pin(tree: snapshot.tree, root: snapshot.root, tab: tab, now: now) }
        }
    }

    /// Waits for a turn's snapshot still being written.
    func settled(_ tab: String) async {
        await pending[tab]?.value
    }

    /// The changes closed with the working tree at `tree`: Since you last looked starts there.
    func lookedAt(_ tab: String, root: String, tree: String, now: Date = Date()) {
        guard GitChanges.isObjectID(tree) else { return }
        saved.looked[tab] = GitChanges.Snapshot(root: root, tree: tree, at: now)
        save()
    }

    /// The tab closed for good: its trees go.
    func forget(_ tab: String) {
        pending.removeValue(forKey: tab)?.cancel()
        if let root = saved.turns[tab]?.root ?? saved.looked[tab]?.root {
            Task.detached(priority: .utility) { await TurnCheckpoints.unpinAll(root: root, tab: tab) }
        }
        guard saved.turns[tab] != nil || saved.looked[tab] != nil else { return }
        saved.turns[tab] = nil
        saved.looked[tab] = nil
        save()
    }

    private func prune(_ snapshots: [String: GitChanges.Snapshot], unpin: Bool = false) -> [String: GitChanges.Snapshot] {
        guard snapshots.count > Self.maxKept else { return snapshots }
        let sorted = snapshots.sorted { $0.value.at > $1.value.at }
        // A tab let go here has no Undo turn left: its pins go too, so git can let their trees go.
        for (tab, snapshot) in sorted.dropFirst(Self.maxKept) where unpin {
            Task.detached(priority: .utility) { await TurnCheckpoints.unpinAll(root: snapshot.root, tab: tab) }
        }
        return Dictionary(uniqueKeysWithValues: sorted.prefix(Self.maxKept).map { ($0.key, $0.value) })
    }

    private func save() {
        saved.turns = prune(saved.turns, unpin: true)
        saved.looked = prune(saved.looked)
        guard let fileURL, let data = try? JSONEncoder().encode(saved) else { return }
        let folder = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        guard (try? data.write(to: fileURL, options: .atomic)) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}

/// R.3: one window's reads of its real tabs' changes. A read runs off the main thread and only on a reason: the
/// tab first asked, its agent's state changed, its turn started, its folder changed while it shows (FSEvents, never a
/// timer), its changes opened. A reason that comes during a read runs one more read after it, never two at once.
@MainActor
final class ChangesFeed {
    /// What each tab's last read found; absent before the first, or when its folder isn't a repository.
    private(set) var reads: [String: GitChanges.Read] = [:]
    private var running: [String: Task<Void, Never>] = [:]
    private var again: Set<String> = []
    let snapshots: ChangesSnapshots
    /// A read finished: the tab's sets, or nil when there is nothing to read there.
    var onRead: (String, GitChanges.Read?) -> Void = { _, _ in }

    init(snapshots: ChangesSnapshots = .shared) {
        self.snapshots = snapshots
    }

    func isReading(_ tab: String) -> Bool { running[tab] != nil }

    /// Reads the tab's changes now, or once more after the read running.
    func read(_ tab: String, folder: String) {
        guard running[tab] == nil else {
            again.insert(tab)
            return
        }
        running[tab] = Task { [weak self] in
            guard let self else { return }
            await self.snapshots.settled(tab)
            let turn = self.snapshots.turn(tab), looked = self.snapshots.looked(tab)
            let read = await GitChanges.read(folder: folder, turn: turn, looked: looked)
            // A tab that closed meanwhile was forgotten, and its entry may already be a newer read's.
            guard !Task.isCancelled else { return }
            self.running[tab] = nil
            // A read that failed (a timeout, a lock) keeps the last one: its tree and folders still hold.
            if let read { self.reads[tab] = read }
            self.onRead(tab, read)
            if self.again.remove(tab) != nil { self.read(tab, folder: folder) }
        }
    }

    /// Watches the tab's repository while the caller's task runs, reading again a moment after anything in it
    /// changes. Returns when the task is cancelled (the tab stopped showing).
    func follow(_ tab: String, folder: String) async {
        // Shown again: what changed while it was away.
        read(tab, folder: folder)
        while running[tab] != nil, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        guard let first = reads[tab], !Task.isCancelled else { return }
        let root = first.root, gitDirs = first.gitDirs
        let (events, sink) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        // Paths heard since the last read: one signal stands for all of them.
        var heard: [String] = []
        let watchers = ([root] + gitDirs).compactMap { folder in
            FolderWatcher(URL(fileURLWithPath: folder, isDirectory: true), latency: 0.3) { paths in
                let mattering = paths.filter { GitChanges.matters($0, root: root, gitDirs: gitDirs) }
                guard !mattering.isEmpty else { return }
                heard += mattering
                sink.yield()
            }
        }
        defer { sink.finish() }
        for await _ in events {
            // A burst of writes (an agent saving many files, a formatter) settles into one read.
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { break }
            let paths = Array(Set(heard))
            heard = []
            // Only what git ignores (a build folder, node_modules): nothing it reads changed.
            if let left = await GitChanges.unignored(paths, root: root), left.isEmpty { continue }
            guard !Task.isCancelled else { break }
            read(tab, folder: folder)
        }
        withExtendedLifetime(watchers) {}
    }

    /// The tab closed: its reads stop and go.
    func forget(_ tab: String) {
        running.removeValue(forKey: tab)?.cancel()
        again.remove(tab)
        reads[tab] = nil
    }
}
