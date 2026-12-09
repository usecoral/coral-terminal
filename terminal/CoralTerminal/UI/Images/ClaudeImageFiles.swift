import Foundation

/// Claude Code's own copies of the images pasted into it (T5.7), read only. It writes each one when it is
/// pasted, to `<base>/<project key>/<session id>/images/<N>.png`, N being the number in its "[Image #N]". The
/// project key is the folder it runs in with every other character a dash; session ids are unique, so the file
/// is found under any key. Claude Code sweeps these files by age, which is why Coral copies the ones it shows
/// (`PastedImageStore.adopt`).
struct ClaudeImageFiles: Sendable {
    /// Claude Code's temporary folder for this user: `/private/tmp/claude-<uid>`.
    let base: URL

    init(base: URL = ClaudeImageFiles.defaultBase()) {
        self.base = base
    }

    /// `claude-<uid>` in `/tmp`, or in `CLAUDE_CODE_TMPDIR` when that is set (read in Claude Code 2.1.312: its
    /// temp root is that variable, else `/tmp`, joined with `claude-<uid>`). Only this app's own environment is
    /// seen: a value set in the shell's start files alone reaches Claude Code and not Coral.
    static func defaultBase(environment: [String: String] = ProcessInfo.processInfo.environment,
                            uid: uid_t = getuid()) -> URL {
        let custom = environment["CLAUDE_CODE_TMPDIR"].flatMap { $0.hasPrefix("/") ? $0 : nil }
        return URL(fileURLWithPath: custom ?? "/private/tmp", isDirectory: true)
            .appendingPathComponent("claude-\(uid)", isDirectory: true)
    }

    /// Whether `id` reads as a session id, a UUID as Claude Code writes it: 36 characters, hex digits in groups of
    /// 8, 4, 4, 4 and 12 with a dash between. It comes from outside (a hook, a transcript's name) and goes into a
    /// path, so anything else is refused.
    static func isSessionID(_ id: String) -> Bool {
        let bytes = Array(id.utf8)
        guard bytes.count == 36 else { return false }
        return bytes.enumerated().allSatisfy { i, b in
            [8, 13, 18, 23].contains(i) ? b == UInt8(ascii: "-") : Character(Unicode.Scalar(b)).isHexDigit
        }
    }

    /// The numbers of the images Claude Code has kept for `session` so far: a listing of a few folders, nothing
    /// read. Taken just before Coral pastes a path, so a file that was there already is never taken for the copy
    /// Claude Code makes of that paste.
    func numbers(session: String) -> Set<Int> {
        Set(files(session: session).map(\.number))
    }

    /// Whether Claude Code's folder of images for `session` is where Coral looks at all. It isn't when Claude
    /// Code keeps its temporary files somewhere this app wasn't told of (`defaultBase`).
    func hasFolder(session: String) -> Bool {
        guard Self.isSessionID(session), Self.isOwnFolder(base),
              let projects = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return false }
        return projects.contains { project in
            var isFolder: ObjCBool = false
            let images = base.appendingPathComponent(project, isDirectory: true)
                .appendingPathComponent(session, isDirectory: true).appendingPathComponent("images", isDirectory: true)
            return FileManager.default.fileExists(atPath: images.path, isDirectory: &isFolder) && isFolder.boolValue
        }
    }

    /// The file Claude Code kept for "[Image #number]" in `session`.
    func file(session: String, number: Int) -> URL? {
        files(session: session).first { $0.number == number }?.file
    }

    /// Every image Claude Code kept for `session`, by its number, lowest first. Regular files only, named a number
    /// and an image's extension. Nothing when the folder isn't this user's own: `/tmp` is anyone's to write in.
    func files(session: String) -> [(number: Int, file: URL)] {
        guard Self.isSessionID(session), Self.isOwnFolder(base) else { return [] }
        let files = FileManager.default
        guard let projects = try? files.contentsOfDirectory(atPath: base.path) else { return [] }
        var found: [Int: URL] = [:]
        for project in projects.sorted() {
            let images = base.appendingPathComponent(project, isDirectory: true)
                .appendingPathComponent(session, isDirectory: true)
                .appendingPathComponent("images", isDirectory: true)
            guard let names = try? files.contentsOfDirectory(atPath: images.path) else { continue }
            for name in names {
                let file = images.appendingPathComponent(name)
                let stem = file.deletingPathExtension().lastPathComponent
                guard Self.extensions.contains(file.pathExtension.lowercased()),
                      !stem.isEmpty, stem.utf8.count <= 9, stem.utf8.allSatisfy({ (0x30...0x39).contains($0) }),
                      let number = Int(stem), found[number] == nil,
                      (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
                else { continue }
                found[number] = file
            }
        }
        return found.sorted { $0.key < $1.key }.map { (number: $0.key, file: $0.value) }
    }

    private static let extensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp"]

    /// A real folder (no link) that this user owns.
    private static func isOwnFolder(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR && info.st_uid == getuid()
    }
}
