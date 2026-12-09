import Darwin
import Foundation

/// Whether a folder's git repo has a remote on github.com (I3.5: the hint, Settings › Integrations, and which project
/// Coral asks about). Read from the repo's own config file, never by running git: the `.git` folder, or for a worktree
/// the `gitdir:` its `.git` file names and that repo's common folder. Each `[remote "…"]` section's `url` is parsed for
/// its host, so "github.com" anywhere else in the file counts for nothing. Files are opened without following a
/// link, without blocking, and only when they are regular files, at most 64 KB.
enum GitHubRemote {
    static let maxBytes = 64 * 1024

    /// The answer for `folder`, with the config file's identity and time it was read from. Pure file reads: call it
    /// off the main actor (`GitHubRemoteCache`).
    nonisolated static func check(_ folder: String) -> Bool {
        guard let config = configPath(of: folder), let text = read(config) else { return false }
        return hasGitHubURL(text)
    }

    /// The repo's config file: `<folder>/.git/config`, or for a `.git` file (a worktree or a submodule) the common
    /// folder of the `gitdir:` it names.
    nonisolated static func configPath(of folder: String) -> String? {
        let dotGit = (folder as NSString).appendingPathComponent(".git")
        var info = stat()
        guard lstat(dotGit, &info) == 0 else { return nil }
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            return (dotGit as NSString).appendingPathComponent("config")
        case S_IFREG:
            guard let text = read(dotGit),
                  let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) else { return nil }
            var gitDir = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
            if !gitDir.hasPrefix("/") { gitDir = (folder as NSString).appendingPathComponent(gitDir) }
            // A linked worktree's git folder names the repo's own in `commondir`.
            let commonFile = (gitDir as NSString).appendingPathComponent("commondir")
            if let common = read(commonFile)?.trimmingCharacters(in: .whitespacesAndNewlines), !common.isEmpty {
                let base = common.hasPrefix("/") ? common : (gitDir as NSString).appendingPathComponent(common)
                return ((base as NSString).standardizingPath as NSString).appendingPathComponent("config")
            }
            return (gitDir as NSString).appendingPathComponent("config")
        default:
            return nil
        }
    }

    /// A regular file's text, never through a link, never blocking on a fifo.
    nonisolated static func read(_ path: String) -> String? {
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= maxBytes else { return nil }
        guard let data = try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: maxBytes) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// Whether a `[remote "…"]` section has a `url` (or `pushurl`) whose host is github.com.
    nonisolated static func hasGitHubURL(_ config: String) -> Bool {
        var inRemote = false
        for raw in config.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inRemote = line.lowercased().hasPrefix("[remote ")
                continue
            }
            guard inRemote, let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            guard key == "url" || key == "pushurl" else { continue }
            var value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 { value = String(value.dropFirst().dropLast()) }
            if host(of: value) == "github.com" { return true }
        }
        return false
    }

    /// The host of a git remote URL: `https://github.com/o/r`, `ssh://git@github.com/o/r`, `git@github.com:o/r`.
    nonisolated static func host(of url: String) -> String? {
        if url.contains("://") {
            guard let host = URL(string: url)?.host else { return nil }
            return host.lowercased()
        }
        // scp-like: [user@]host:path
        guard let colon = url.firstIndex(of: ":"), !url[..<colon].contains("/") else { return nil }
        var host = String(url[..<colon])
        if let at = host.lastIndex(of: "@") { host = String(host[host.index(after: at)...]) }
        return host.isEmpty ? nil : host.lowercased()
    }
}

/// What `GitHubRemote.check` said for each real folder, worked out off the main actor and asked again only when the
/// config file changed (its inode, size or time).
actor GitHubRemoteCache {
    static let shared = GitHubRemoteCache()

    private struct Seen {
        let stamp: String
        let answer: Bool
    }

    private var seen: [String: Seen] = [:]

    func check(_ folder: String) -> Bool {
        let real = RealPath.of(folder) ?? folder
        let stamp = Self.stamp(GitHubRemote.configPath(of: real))
        if let known = seen[real], known.stamp == stamp { return known.answer }
        let answer = GitHubRemote.check(real)
        seen[real] = Seen(stamp: stamp, answer: answer)
        return answer
    }

    private static func stamp(_ path: String?) -> String {
        guard let path else { return "none" }
        var info = stat()
        guard lstat(path, &info) == 0 else { return "gone" }
        return "\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec)"
    }
}
