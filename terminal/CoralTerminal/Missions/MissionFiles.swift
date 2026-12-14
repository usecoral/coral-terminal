#if MISSIONS
import CryptoKit
import Darwin
import Foundation

/// A mission's files (missions-plan.md MS1.5): `missions/<id>/plan.md` and `missions/<id>/briefs/<step>.md` in Coral
/// Terminal's support folder. Folders 0700, files 0600, whatever the umask. A plan-run mission has no plan.md here: its
/// plan is the person's own file, which Coral reads and ticks but never removes.
///
/// Agents can write in the person's home, so nothing here trusts what it finds on disk: ids are checked before they
/// become paths, a file is written through a fresh temp file (O_EXCL, O_NOFOLLOW) and a rename (which replaces a link
/// planted at the name rather than writing through it), and Close removes only regular files with the names Coral
/// writes, in a real folder, never following a link.
struct MissionFiles: Sendable {
    let root: URL

    /// The app's own: `<support folder>/missions`.
    static var app: MissionFiles { MissionFiles(root: AgentGuard.appSupportFolder.appendingPathComponent("missions")) }

    enum Failure: Error, Equatable {
        case badID(String)
        /// A link, or something not a folder, where a mission folder goes.
        case notAFolder(String)
        case io(String, Int32)
    }

    /// What Close removed and what it left (anything Coral didn't write, or a link where a file was).
    struct Closed: Equatable {
        var removed: [String]
        var leftBehind: [String]
    }

    static let planName = "plan.md"
    static let briefsName = "briefs"

    /// Mission and step ids are Coral's own (UUIDs); anything else never becomes a path.
    static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-")
        }
    }

    func folder(_ mission: String) throws(Failure) -> URL {
        guard Self.isValidID(mission) else { throw .badID(mission) }
        return root.appendingPathComponent(mission, isDirectory: true)
    }

    /// Where a mission's plan lives: the person's own file for a plan-run mission, else Coral's plan.md.
    func planURL(_ mission: String, personsFile: String? = nil) throws(Failure) -> URL {
        if let personsFile { return URL(fileURLWithPath: personsFile) }
        return try folder(mission).appendingPathComponent(Self.planName)
    }

    /// The most Coral reads back from a plan or a brief; anything bigger is refused, not loaded.
    static let maxSize = 1024 * 1024

    /// Writes Coral's plan.md for `mission` and returns its hash (`mission.plan_hash`).
    @discardableResult
    func writePlan(_ text: String, mission: String) throws(Failure) -> String {
        let dir = try openMission(mission, create: true)
        defer { Darwin.close(dir) }
        try Self.write(Data(text.utf8), name: Self.planName, in: dir, shown: root.appendingPathComponent(mission))
        return Self.hash(text)
    }

    /// Writes a step's brief and returns its hash (`mission_step.brief_hash`).
    @discardableResult
    func writeBrief(_ text: String, mission: String, step: String) throws(Failure) -> String {
        guard Self.isValidID(step) else { throw .badID(step) }
        let dir = try openMission(mission, create: true)
        defer { Darwin.close(dir) }
        let briefs = try Self.openOwned(Self.briefsName, at: dir, create: true,
                                        shown: root.appendingPathComponent(mission).appendingPathComponent(Self.briefsName))
        defer { Darwin.close(briefs) }
        try Self.write(Data(text.utf8), name: step + ".md", in: briefs, shown: root.appendingPathComponent(mission))
        return Self.hash(text)
    }

    func readPlan(_ mission: String) throws(Failure) -> String? {
        guard let dir = try openMissionIfThere(mission) else { return nil }
        defer { Darwin.close(dir) }
        return try Self.read(Self.planName, in: dir, shown: root.appendingPathComponent(mission))
    }

    func readBrief(mission: String, step: String) throws(Failure) -> String? {
        guard Self.isValidID(step) else { throw .badID(step) }
        guard let dir = try openMissionIfThere(mission) else { return nil }
        defer { Darwin.close(dir) }
        let briefs = openat(dir, Self.briefsName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard briefs >= 0 else {
            if errno == ENOENT { return nil }
            throw .notAFolder(root.appendingPathComponent(mission).appendingPathComponent(Self.briefsName).path)
        }
        defer { Darwin.close(briefs) }
        return try Self.read(step + ".md", in: briefs, shown: root.appendingPathComponent(mission))
    }

    /// Close mission: removes Coral's plan.md and briefs, then the folders if nothing else is in them. Anything else
    /// stays and is named, so the person decides. A link where the folder should be is refused, untouched. Every step
    /// works inside the folders as opened, so nothing swapped in by path meanwhile is touched.
    func close(_ mission: String) throws(Failure) -> Closed {
        _ = try folder(mission)
        var closed = Closed(removed: [], leftBehind: [])
        guard let rootFD = try openRootIfThere() else { return closed }
        defer { Darwin.close(rootFD) }
        let dir = openat(rootFD, mission, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if dir < 0 {
            if errno == ENOENT { return closed }
            throw .notAFolder(root.appendingPathComponent(mission).path)
        }
        defer { Darwin.close(dir) }
        guard Self.isOwnFolder(dir) else { throw .notAFolder(root.appendingPathComponent(mission).path) }

        let briefs = openat(dir, Self.briefsName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if briefs >= 0 {
            defer { Darwin.close(briefs) }
            for name in Self.names(in: briefs) {
                let ours = (name.hasSuffix(".md") && Self.isValidID(String(name.dropLast(3)))) || Self.isOwnTemp(name)
                if ours, Self.isOwnFile(name, in: briefs), unlinkat(briefs, name, 0) == 0 {
                    closed.removed.append("\(Self.briefsName)/\(name)")
                } else {
                    closed.leftBehind.append("\(Self.briefsName)/\(name)")
                }
            }
            if unlinkat(dir, Self.briefsName, AT_REMOVEDIR) != 0 { closed.leftBehind.append(Self.briefsName) }
        } else if errno != ENOENT {
            closed.leftBehind.append(Self.briefsName)
        }
        for name in Self.names(in: dir) where name != Self.briefsName {
            if name == Self.planName || Self.isOwnTemp(name), Self.isOwnFile(name, in: dir), unlinkat(dir, name, 0) == 0 {
                closed.removed.append(name)
            } else {
                closed.leftBehind.append(name)
            }
        }
        if unlinkat(rootFD, mission, AT_REMOVEDIR) == 0 { closed.removed.append("") } // "" = the mission folder itself
        closed.leftBehind = Array(Set(closed.leftBehind)).sorted()
        return closed
    }

    /// A new version of the plan replaces every step's brief: the old ones go, the folder stays. Only Coral's own
    /// brief files; anything else there stays.
    func removeBriefs(_ mission: String) throws(Failure) {
        guard let dir = try openMissionIfThere(mission) else { return }
        defer { Darwin.close(dir) }
        let briefs = openat(dir, Self.briefsName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard briefs >= 0 else {
            if errno == ENOENT { return }
            throw .notAFolder(root.appendingPathComponent(mission).appendingPathComponent(Self.briefsName).path)
        }
        defer { Darwin.close(briefs) }
        for name in Self.names(in: briefs) where name.hasSuffix(".md") && Self.isValidID(String(name.dropLast(3))) {
            if Self.isOwnFile(name, in: briefs) { _ = unlinkat(briefs, name, 0) }
        }
    }

    /// A temp file Coral's own write left when it stopped half way: `.<name>.<UUID>.tmp`.
    static func isOwnTemp(_ name: String) -> Bool {
        guard name.hasPrefix("."), name.hasSuffix(".tmp") else { return false }
        let parts = name.dropFirst().dropLast(4).split(separator: ".")
        guard parts.count >= 2, UUID(uuidString: String(parts.last!)) != nil else { return false }
        let base = parts.dropLast().joined(separator: ".")
        return base == planName || (base.hasSuffix(".md") && isValidID(String(base.dropLast(3))))
    }

    /// Folders of missions the store no longer has (a removed project took its rows with it): closed like Close
    /// mission, so no plan or brief outlives its mission. Returns the ids it closed.
    @discardableResult
    func sweep(keeping known: Set<String>) throws(Failure) -> [String] {
        guard let rootFD = try openRootIfThere() else { return [] }
        let names = Self.names(in: rootFD)
        Darwin.close(rootFD)
        var swept: [String] = []
        for name in names where Self.isValidID(name) && !known.contains(name) {
            _ = try close(name)
            swept.append(name)
        }
        return swept
    }

    // MARK: - Folders, opened without following links

    /// `root`, made 0700 when missing: its parent is opened as it is (it may sit under a link, like /var), `root`
    /// itself never through one, and must be this user's.
    private func openRoot(create: Bool) throws(Failure) -> Int32 {
        let parentPath = root.deletingLastPathComponent().path
        let parent = Darwin.open(parentPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard parent >= 0 else { throw .io(parentPath, errno) }
        defer { Darwin.close(parent) }
        guard Self.isOwnFolder(parent) else { throw .notAFolder(parentPath) }
        return try Self.openOwned(root.lastPathComponent, at: parent, create: create, shown: root)
    }

    private func openRootIfThere() throws(Failure) -> Int32? {
        guard Self.kind(root) != nil else { return nil }
        return try openRoot(create: false)
    }

    private func openMission(_ mission: String, create: Bool) throws(Failure) -> Int32 {
        _ = try folder(mission)
        let rootFD = try openRoot(create: create)
        defer { Darwin.close(rootFD) }
        return try Self.openOwned(mission, at: rootFD, create: create, shown: root.appendingPathComponent(mission))
    }

    private func openMissionIfThere(_ mission: String) throws(Failure) -> Int32? {
        _ = try folder(mission)
        guard let rootFD = try openRootIfThere() else { return nil }
        defer { Darwin.close(rootFD) }
        let fd = openat(rootFD, mission, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT { return nil }
            throw .notAFolder(root.appendingPathComponent(mission).path)
        }
        guard Self.isOwnFolder(fd) else { Darwin.close(fd); throw .notAFolder(root.appendingPathComponent(mission).path) }
        return fd
    }

    /// `name` in the open folder `base`: made 0700 when missing (with `create`), opened without following a link,
    /// this user's, and tightened to 0700. The caller closes it.
    static func openOwned(_ name: String, at base: Int32, create: Bool, shown: URL) throws(Failure) -> Int32 {
        if create, mkdirat(base, name, 0o700) != 0, errno != EEXIST { throw .io(shown.path, errno) }
        let fd = openat(base, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw .notAFolder(shown.path) }
        guard isOwnFolder(fd) else { Darwin.close(fd); throw .notAFolder(shown.path) }
        var info = stat()
        if fstat(fd, &info) == 0, info.st_mode & 0o7777 != 0o700, fchmod(fd, 0o700) != 0 {
            Darwin.close(fd)
            throw .io(shown.path, errno)
        }
        return fd
    }

    /// Made (0700) and checked, for callers that want the root ready.
    static func ensureFolder(_ url: URL) throws(Failure) {
        let fd = try MissionFiles(root: url).openRoot(create: true)
        Darwin.close(fd)
    }

    static func isOwnFolder(_ fd: Int32) -> Bool {
        var info = stat()
        return fstat(fd, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR && info.st_uid == geteuid()
    }

    static func isOwnFile(_ name: String, in dir: Int32) -> Bool {
        var info = stat()
        return fstatat(dir, name, &info, AT_SYMLINK_NOFOLLOW) == 0 && info.st_mode & S_IFMT == S_IFREG
            && info.st_uid == geteuid()
    }

    /// The names in the open folder `dir` (not `.` and `..`), read from the folder as opened.
    static func names(in dir: Int32) -> [String] {
        let copy = dup(dir)
        guard copy >= 0, let stream = fdopendir(copy) else { if copy >= 0 { Darwin.close(copy) }; return [] }
        defer { closedir(stream) }
        var out: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if name != ".", name != ".." { out.append(name) }
        }
        return out.sorted()
    }

    // MARK: - Files

    static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The file type bits from lstat (links not followed), nil when nothing is there.
    static func kind(_ url: URL) -> mode_t? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return nil }
        return st.st_mode & S_IFMT
    }

    /// Through a fresh temp file and a rename, inside the open folder: never half written, never through a link.
    static func write(_ data: Data, name: String, in dir: Int32, shown: URL) throws(Failure) {
        guard data.count <= maxSize else { throw .io(shown.appendingPathComponent(name).path, EFBIG) }
        let tmp = ".\(name).\(UUID().uuidString).tmp"
        let fd = openat(dir, tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw .io(shown.appendingPathComponent(tmp).path, errno) }
        let wrote = fchmod(fd, 0o600) == 0 && data.withUnsafeBytes { raw -> Bool in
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
        let synced = wrote && fsync(fd) == 0
        let closed = Darwin.close(fd) == 0
        guard synced, closed, renameat(dir, tmp, dir, name) == 0 else {
            let error = errno
            unlinkat(dir, tmp, 0)
            throw .io(shown.appendingPathComponent(name).path, error)
        }
        fsync(dir)
    }

    /// A regular file of this user's in the open folder, at most `maxSize` bytes, read without following a link; nil
    /// when there is none.
    static func read(_ name: String, in dir: Int32, shown: URL) throws(Failure) -> String? {
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw .io(shown.appendingPathComponent(name).path, errno)
        }
        defer { Darwin.close(fd) }
        var info = stat()
        // One link only: a hard link to another file of the person's (a key) is never read as a plan.
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1,
              info.st_size <= maxSize else { throw .notAFolder(shown.appendingPathComponent(name).path) }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw .io(shown.appendingPathComponent(name).path, errno)
            }
            if n == 0 { break }
            data.append(contentsOf: buffer[..<n])
            guard data.count <= maxSize else { throw .notAFolder(shown.appendingPathComponent(name).path) }
        }
        return String(decoding: data, as: UTF8.self)
    }
}
#endif
