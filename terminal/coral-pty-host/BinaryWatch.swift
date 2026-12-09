import Darwin
import Dispatch
import Foundation

/// Notices an update on its own. After one (Sparkle, a drag to Applications) puts a new bundle where this host's came
/// from, the host still runs the old binary, whose code no longer matches the file at its path, so the new app's code
/// signature check fails on it and the app can never reach it to ask for `Host.upgradeInPlace` (found live
/// 2026-11-09, T4.1). The host watches the folder that holds its bundle (a bundle renamed over or replaced) and its own
/// folder (a file swapped inside), and calls `replaced` once, when the file at its path is another one that passes
/// `ExecHandOff.refusal(host:)`, its bundle whole. One still being copied fails that and is looked at again later: often
/// at first, then now and then for as long as it takes (a slow copy's deeper files bring no event here).
@MainActor
final class BinaryWatch {
    /// How long events must stop before the file is looked at: an update writes many files.
    static let settle: TimeInterval = 1
    /// A changed file that doesn't pass yet is looked at again this often, this many times after each event, and then
    /// every `slowRecheck` until one does.
    static let recheckEvery: TimeInterval = 2
    static let rechecks = 15
    static let slowRecheck: TimeInterval = 30

    /// What tells two files at one path apart: a rename over it, or a copy into it.
    struct Identity: Equatable {
        var device: dev_t
        var inode: ino_t
        var size: off_t
        var modified: timespec

        static func == (a: Identity, b: Identity) -> Bool {
            a.device == b.device && a.inode == b.inode && a.size == b.size
                && a.modified.tv_sec == b.modified.tv_sec && a.modified.tv_nsec == b.modified.tv_nsec
        }

        init?(path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modified = info.st_mtimespec
        }
    }

    private let path: String
    private let folders: [String]
    private let original: Identity?
    private let refusal: @Sendable (String) -> String?
    private let replaced: @MainActor () -> Void
    private var sources: [DispatchSourceFileSystemObject] = []
    private var check: DispatchWorkItem?
    private var checksLeft = 0
    private var done = false

    /// `path`: this host's binary, `<bundle>/Contents/Helpers/coral-pty-host`.
    init(path: String, refusal: @escaping @Sendable (String) -> String? = { ExecHandOff.refusal(host: $0) },
         replaced: @escaping @MainActor () -> Void) {
        self.path = path
        self.refusal = refusal
        self.replaced = replaced
        let helpers = (path as NSString).deletingLastPathComponent
        let bundle = ((helpers as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        folders = [(bundle as NSString).deletingLastPathComponent, helpers]
        original = Identity(path: path)
        watch()
    }

    func cancel() {
        done = true
        check?.cancel()
        sources.forEach { $0.cancel() }
        sources = []
    }

    /// (Re)opens a watch on each folder at its path now: one replaced since holds the new files.
    private func watch() {
        sources.forEach { $0.cancel() }
        sources = folders.compactMap { folder in
            let fd = open(folder, O_EVTONLY | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                                                                   eventMask: [.write, .rename, .delete], queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.changed() } }
            source.setCancelHandler { close(fd) }
            source.resume()
            return source
        }
    }

    private func changed() {
        guard !done else { return }
        checksLeft = Self.rechecks
        schedule(after: Self.settle)
    }

    private func schedule(after delay: TimeInterval) {
        check?.cancel()
        let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.look() } }
        check = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func look() {
        guard !done else { return }
        watch()
        let now = Identity(path: path)
        guard now != original else { return }
        guard let now else { return again() }
        // The signature checks read the whole bundle: off the main queue, which publishes every session's output.
        let path = path, refusal = refusal
        DispatchQueue.global(qos: .utility).async {
            let why = refusal(path)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard !self.done else { return }
                    guard why == nil, Identity(path: path) == now else { return self.again() }
                    log.notice("This host's binary was replaced (an update); replacing this host in place")
                    self.cancel()
                    self.replaced()
                }
            }
        }
    }

    /// Gone (an update between its rename and its copy, or the app deleted) or not whole yet.
    private func again() {
        if checksLeft > 0 {
            checksLeft -= 1
            schedule(after: Self.recheckEvery)
        } else {
            schedule(after: Self.slowRecheck)
        }
    }
}
