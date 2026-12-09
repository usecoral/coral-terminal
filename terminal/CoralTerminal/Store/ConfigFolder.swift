import Darwin
import Foundation

/// F.7 (docs/36 §19, P0.8): the config a person can change by hand, as files in one owner-only folder:
/// `~/Library/Application Support/Coral Terminal/Config/`, 0700. It holds `keys.json` (their own shortcuts),
/// `layout.json` (which layout the window uses), and the folders of layouts, themes and mods.
/// - Before M1 (2026-11-14) the folder was `Parts/` and its mods were in `parts/`. Each is moved to its new name the
///   first time the folder is opened, with a link left under the old name for whoever still types it. Coral itself
///   never goes through either link.
/// - The folder and the app folder above it must be real folders this user owns; the folder is made 0700 when missing
///   and tightened when looser. A link, another owner or something that isn't a plain file is refused, never followed.
/// - A file is read only when it is a plain file this user owns, at most `maxSize` bytes.
/// - A write goes to a new 0600 temp file beside it and is renamed over it, so a reader sees the old file or the new
///   one, never half of one.
struct ConfigFolder: Sendable {
    enum File: String, CaseIterable, Sendable {
        case keys = "keys.json"
        case layout = "layout.json"
    }

    enum Failure: Error, Equatable {
        /// The folder or the app folder is a link, not a folder, or not this user's.
        case unsafeFolder
        /// The file is a link, not a plain file, not this user's, or bigger than `maxSize`.
        case unsafeFile
        case failed
    }

    static let maxSize = 256 * 1024
    /// The folder's own name, and what it was called before M1.
    static let name = "Config"
    static let oldName = "Parts"

    let url: URL
    /// Whether opening it moves the names from before M1 (`Parts/`, `parts/`): only the app's own folder, never one a
    /// command names (`--folder`) or a test makes.
    var movesOldNames = false
    /// False for a Debug sample folder: what it holds is never copied into the person's database.
    var mirrorsToDatabase = true
    /// Opened by its own path, never through the folder above it, which a sandbox may keep unreadable: a room an agent
    /// builds a mod in (P8.8, `BuildRoom.room(at:parent:)`), which was checked for links on the way first. Nothing is
    /// made: the folder must be there, this user's and 0700.
    var opensItself = false

    /// `~/Library/Application Support/Coral Terminal/Config`. Debug: `-SampleConfigFolder PATH` uses `PATH/Config`
    /// instead, so a run that checks the files never touches the person's own files, nor copies them into the
    /// person's database.
    static var app: ConfigFolder {
        #if DEBUG
        if let path = LaunchArgument.string("SampleConfigFolder"), path.hasPrefix("/") {
            return ConfigFolder(url: URL(fileURLWithPath: path).appendingPathComponent(name, isDirectory: true),
                                movesOldNames: true, mirrorsToDatabase: false)
        }
        #endif
        return ConfigFolder(url: AgentGuard.appSupportFolder.appendingPathComponent(name, isDirectory: true), movesOldNames: true)
    }

    /// Makes the folder (and the app folder) when missing and checks it; for launch, so it is there to edit.
    func prepare() throws {
        close(try openFolder())
    }

    /// The file's bytes, or nil when it isn't there.
    func read(_ file: File) throws -> Data? {
        let dir = try openFolder()
        defer { close(dir) }
        let fd = openat(dir, file.rawValue, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw errno == ELOOP ? Failure.unsafeFile : Failure.failed
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_size <= Self.maxSize else { throw Failure.unsafeFile }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw Failure.failed
            }
            if n == 0 { break }
            data.append(contentsOf: buffer[..<n])
            guard data.count <= Self.maxSize else { throw Failure.unsafeFile }
        }
        return data
    }

    /// Replaces the file with `data` (0600). A link in its place is replaced, never written through.
    func write(_ data: Data, _ file: File) throws {
        guard data.count <= Self.maxSize else { throw Failure.unsafeFile }
        let dir = try openFolder()
        defer { close(dir) }
        let temp = ".\(file.rawValue).\(UUID().uuidString).tmp"
        let fd = openat(dir, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.failed }
        let written = fchmod(fd, 0o600) == 0 && data.withUnsafeBytes { raw -> Bool in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += n
            }
            return true
        }
        // On disk before the rename, so a crash leaves the old file or the whole new one.
        let synced = written && fsync(fd) == 0
        let closed = close(fd) == 0
        guard synced, closed, renameat(dir, temp, dir, file.rawValue) == 0 else {
            unlinkat(dir, temp, 0)
            throw Failure.failed
        }
        fsync(dir)
        // Coral's own write, noted by what it holds once it is there, for History (`Who: you`).
        HistoryOwnWrites.wrote(self, file.rawValue, data: data)
    }

    /// Moves the file to `<name>.previous` (replacing an older one), so a save never overwrites bytes Coral didn't
    /// write or couldn't read.
    func setAside(_ file: File) throws {
        let dir = try openFolder()
        defer { close(dir) }
        guard Self.setAside(file.rawValue, in: dir) else { throw Failure.failed }
        HistoryOwnWrites.wrote(self, file.rawValue, data: nil)
    }

    /// Moves `name` in the open folder `dir` to `<name>.previous`, replacing an older one. Something there that a file
    /// can't replace (a folder someone put under that name) is itself moved out of the way, never removed, so nothing
    /// in the folder can stop a file being set aside (the way home, docs/36 §10.4). True when `name` is there no more.
    static func setAside(_ name: String, in dir: Int32) -> Bool {
        let aside = name + ".previous"
        if renameat(dir, name, dir, aside) == 0 || errno == ENOENT { return true }
        _ = renameat(dir, aside, dir, "\(aside).\(UUID().uuidString)")
        return renameat(dir, name, dir, aside) == 0 || errno == ENOENT
    }

    /// The folder itself, checked and open, for what lives in folders under it (`mods/`, P2.6). The caller closes it.
    func open() throws -> Int32 {
        try openFolder()
    }

    // MARK: Private

    /// The folder, opened without following a link: the app folder is made when missing and must be this user's;
    /// the folder is made 0700 when missing and tightened when looser.
    private func openFolder() throws -> Int32 {
        if opensItself {
            let fd = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw Failure.unsafeFolder }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(), info.st_mode & 0o7777 == 0o700 else {
                close(fd)
                throw Failure.unsafeFolder
            }
            return fd
        }
        let parentURL = url.deletingLastPathComponent()
        // A tagged dev build's app folder sits one level deeper (`Coral Terminal Dev/<tag>`, T0.11).
        try? FileManager.default.createDirectory(at: parentURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let parent = try Self.openOwned(parentURL.path, at: AT_FDCWD, tighten: false)
        defer { close(parent) }
        if movesOldNames, url.lastPathComponent == Self.name { Self.moveOld(Self.oldName, to: Self.name, in: parent) }
        let folder = try Self.openOwned(url.lastPathComponent, at: parent, tighten: true)
        if movesOldNames { Self.moveOld(PartFiles.oldModsName, to: PartFiles.modsName, in: folder) }
        return folder
    }

    /// Moves the folder `old` in `dir` to `name` when only `old` is there, as a plain folder of this user's, and leaves
    /// a link to `name` under `old`. Nothing happens when `name` is there already, in any form: a person's folder is
    /// never merged into another or replaced.
    static func moveOld(_ old: String, to name: String, in dir: Int32) {
        var info = stat()
        guard fstatat(dir, name, &info, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT,
              fstatat(dir, old, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(),
              // Never over something made at the same moment.
              renameatx_np(dir, old, dir, name, UInt32(RENAME_EXCL)) == 0 else { return }
        symlinkat(name, dir, old)
    }

    private static func openOwned(_ path: String, at base: Int32, tighten: Bool) throws -> Int32 {
        if mkdirat(base, path, 0o700) != 0, errno != EEXIST { throw Failure.failed }
        let fd = openat(base, path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.unsafeFolder }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid() else {
            close(fd)
            throw Failure.unsafeFolder
        }
        if tighten, info.st_mode & 0o7777 != 0o700, fchmod(fd, 0o700) != 0 {
            close(fd)
            throw Failure.unsafeFolder
        }
        return fd
    }
}
