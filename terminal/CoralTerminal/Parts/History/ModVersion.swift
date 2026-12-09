import CoralKit
import CoralParts
import Darwin
import Foundation
import os

/// V1.2 (docs/36 §14.1): an older version of a mod, drawn read-only and with no powers, for the
/// History panel's Before and After and the changed bar's Before (Figma H2, X2).
///
/// What it rests on:
/// - **Its files come from History, never from the Config folder.** `GitStore.files(under:at:)` reads the mod's
///   folder as the commit holds it; they are read by `PartFiles.read`, the same rules every load has (no link, plain
///   files, sizes, the manifest's id), from a folder of their own under Coral's `Caches` (0700) that is deleted
///   before anything runs. Nothing is written into the Config folder.
/// - **One draw, through the trial's path.** `PartTrial.run` checks it, loads it into the runner under a copy name no
///   mod, block or trial can have (`<id>.at.<commit>`), draws it once with the pane's free data and placeholders for
///   every `data` entry (nothing runs), and unloads it. No copy stays in the runner.
/// - **No powers.** Nothing of the manager's is told: no broker, no feed, no consent card, no notice, no sound, no log.
///   The tree is drawn with a host that sends nothing back (`host`), so a tap or a key does nothing.
/// - **A clock.** A draw that takes longer than `timeout` is "Couldn't draw it"; the trial still unloads on its own.
enum ModVersion {
    /// What drawing a version came to.
    enum Drawing: Equatable, Sendable {
        /// Its tree, and its pictures by their path (`assets/…`).
        case drawn(PartNode, assets: [String: Data])
        /// The commit has no such mod: it was added after, or removed before.
        case missing
        /// It didn't pass the check, or its code threw: "This version didn't load".
        case didntLoad
        /// The runner gave no answer in time, or none at all: "Couldn't draw it".
        case couldntDraw
    }

    static let timeout: Duration = .seconds(2)
    static let didntLoadWords = "This version didn't load"
    static let couldntDrawWords = "Couldn't draw it"

    /// The runner's name for one draw's copy: `<id>.at.<commit>.<n>`, `n` new for every draw in this run, so two draws
    /// (Before and After, two panes) never unload each other. A mod's id has no dot, a block's copy is
    /// `<id>.b.<key>` and a trial's `<id>.next`, so it is never any of them.
    nonisolated static func copyName(_ id: String, at commit: String) -> String {
        let n = drawCounter.withLock { count -> Int in
            count += 1
            return count
        }
        return "\(id).at.\(commit.prefix(12)).\(n)"
    }

    private static let drawCounter = OSAllocatedUnfairLock(initialState: 0)

    /// What a version may hold, at most, to be read at all: what the runner takes (its code, `RunnerLimits`) and a
    /// mod's pictures (`PartFiles`), in at most `RunnerLimits.files` files. Nothing larger is read or written.
    nonisolated static let fileCap = RunnerLimits.files
    nonisolated static let byteCap = RunnerLimits.sourceBytes + PartFiles.assetTotal + PartFiles.manifestBytes
    nonisolated static let sizeCap = max(RunnerLimits.sourceBytes, PartFiles.assetBytes, PartFiles.manifestBytes)

    /// Where a version's files are read from, in Coral's own `Caches` beside the Config folder (never inside it).
    nonisolated static func scratch(beside folder: ConfigFolder) -> URL {
        folder.url.deletingLastPathComponent().appendingPathComponent("Caches/versions", isDirectory: true)
    }

    /// Draws mod `id` as commit `commit` holds it, with `data` (the pane's free data, `PartData.snapshot`).
    /// `name`: the copy's name in the runner, a new one each draw unless a test gives it.
    static func draw(_ id: String, at commit: String, store: GitStore, data: JSONValue, client: PartsRunnerClient,
                     scratch: URL, timeout: Duration = ModVersion.timeout, name: String? = nil) async -> Drawing {
        guard PartFiles.isID(id) else { return .didntLoad }
        let files: [String: Data]
        do {
            files = try await store.files(under: "\(PartFiles.modsName)/\(id)", at: commit, sizeLimit: sizeCap, totalLimit: byteCap,
                                          count: fileCap)
        } catch {
            return .didntLoad
        }
        guard !files.isEmpty else { return .missing }
        // Stopped (the bar went, After again, another row): nothing more is read, written or run.
        guard !Task.isCancelled else { return .couldntDraw }
        let read = await Task.detached { source(id, files: files, scratch: scratch) }.value
        guard !Task.isCancelled else { return .couldntDraw }
        guard case .success(let source) = read else { return .didntLoad }
        let json = String(decoding: RunnerCoding.encode(data), as: UTF8.self)
        let name = name ?? copyName(id, at: commit)
        guard let trial = await within(timeout, { await PartTrial.run(source, id: id, as: name, data: json, client: client) }) else {
            return .couldntDraw
        }
        guard trial.answered else { return .couldntDraw }
        guard trial.passes, let tree = trial.tree else { return .didntLoad }
        return .drawn(tree, assets: source.assets)
    }

    /// The host a version's tree is drawn with: its own pictures, and nothing a press or a key could send.
    @MainActor
    static func host(assets: [String: Data]) -> PartHost {
        var cache: [String: PartPicture] = [:]
        return PartHost(send: { _ in }, picture: { path in
            if let known = cache[path] { return known }
            guard let data = assets[path], let picture = PartPictures.picture(data) else { return nil }
            cache[path] = picture
            return picture
        })
    }

    /// The files read as a load reads a mod's folder: written into a folder of their own (0700, files 0600) under
    /// `scratch`, read by `PartFiles.read`, and the folder deleted before this returns. Every folder is made and
    /// opened from the one above it without following a link, and every file is new (`O_EXCL`), as History's own
    /// writes are; `Caches` and `versions` must be real folders of this user's.
    nonisolated static func source(_ id: String, files: [String: Data], scratch: URL) -> Result<PartSource, PartProblem> {
        let unreadable = PartProblem("this version can't be read")
        let caches = scratch.deletingLastPathComponent()
        guard mkdir(caches.path, 0o700) == 0 || errno == EEXIST, let cachesFD = folder(at: caches.path) else { return .failure(unreadable) }
        defer { close(cachesFD) }
        guard let versions = child(scratch.lastPathComponent, in: cachesFD) else { return .failure(unreadable) }
        defer { close(versions) }
        let name = UUID().uuidString
        guard let base = child(name, in: versions) else { return .failure(unreadable) }
        defer {
            close(base)
            try? FileManager.default.removeItem(at: scratch.appendingPathComponent(name, isDirectory: true))
        }
        guard let config = child(ConfigFolder.name, in: base) else { return .failure(unreadable) }
        defer { close(config) }
        guard let mods = child(PartFiles.modsName, in: config) else { return .failure(unreadable) }
        defer { close(mods) }
        guard let mod = child(id, in: mods) else { return .failure(unreadable) }
        defer { close(mod) }
        for (path, data) in files {
            // History stores no `..` and no empty name; checked again, so nothing lands outside the folder.
            var names = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard !names.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }), let last = names.popLast() else { continue }
            var at = dup(mod)
            for inner in names {
                let next = child(inner, in: at)
                close(at)
                guard let next else { return .failure(unreadable) }
                at = next
            }
            defer { close(at) }
            let fd = openat(at, last, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { return .failure(unreadable) }
            let written = data.isEmpty || data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) } == data.count
            guard close(fd) == 0, written else { return .failure(unreadable) }
        }
        do throws(PartProblem) {
            let url = scratch.appendingPathComponent(name, isDirectory: true).appendingPathComponent(ConfigFolder.name, isDirectory: true)
            return .success(try PartFiles.read(id, in: ConfigFolder(url: url, mirrorsToDatabase: false)))
        } catch {
            return .failure(error)
        }
    }

    /// A real folder of this user's at `path`, opened without following a link.
    private nonisolated static func folder(at path: String) -> Int32? {
        checked(open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC))
    }

    /// The folder `name` in an open folder, made (0700) when missing, opened without following a link.
    private nonisolated static func child(_ name: String, in parent: Int32) -> Int32? {
        guard mkdirat(parent, name, 0o700) == 0 || errno == EEXIST else { return nil }
        return checked(openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC))
    }

    private nonisolated static func checked(_ fd: Int32) -> Int32? {
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid() else {
            close(fd)
            return nil
        }
        return fd
    }

    /// `work`'s value, or nil when it takes longer than `time`. The work itself goes on to its end.
    private static func within<T: Sendable>(_ time: Duration, _ work: @escaping @Sendable () async -> T) async -> T? {
        let once = Once<T?>()
        return await withCheckedContinuation { continuation in
            once.set(continuation)
            Task { once.resume(await work()) }
            Task {
                try? await Task.sleep(for: time)
                once.resume(nil)
            }
        }
    }

    /// A continuation resumed by whichever comes first.
    private final class Once<T: Sendable>: Sendable {
        private let state = OSAllocatedUnfairLock<(continuation: CheckedContinuation<T, Never>?, done: Bool)>(initialState: (nil, false))

        func set(_ continuation: CheckedContinuation<T, Never>) {
            state.withLock { $0.continuation = continuation }
        }

        func resume(_ value: T) {
            let continuation = state.withLock { state -> CheckedContinuation<T, Never>? in
                guard !state.done else { return nil }
                state.done = true
                return state.continuation
            }
            continuation?.resume(returning: value)
        }
    }
}
