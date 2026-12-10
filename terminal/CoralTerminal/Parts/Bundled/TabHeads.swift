import Foundation

/// The commits a tab's branch stands at (I3, B2): its local HEAD and, when it has one, its upstream's tip. Coral reads
/// them itself, with `/usr/bin/git` and no shell, hardened as the broker's quiet reads are (every option that could
/// run a program or reach out turned off on the command line, no system config, no optional locks, no lazy fetch,
/// `GIT_CEILING_DIRECTORIES` at the folder's parent). A mod is handed them (`heads` in its marks and sends data) and
/// never fills them; Coral holds an offer to them too (`ModSends`), so a PR from someone else's fork that shares the
/// branch's name is never taken for the tab's own.
enum TabHeads {
    static let git = "/usr/bin/git"

    /// HEAD's and the upstream's full hashes (lower case, 40 hex), each once; empty when the folder isn't a repo or
    /// git didn't answer within 3 s. Off the main actor.
    nonisolated static func read(_ folder: String, git: String = git) -> [String] {
        // /usr/bin/git is a stub when no developer tools are installed: running it offers to install them.
        guard git != Self.git || toolsInstalled else { return [] }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: git)
        process.arguments = CommandRisk.quietGitOptions + ["rev-parse", "HEAD", "@{upstream}"]
        var environment = CommandRisk.quietGitEnvironment
        environment["PATH"] = "/usr/bin:/bin"
        environment["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path
        environment["GIT_CEILING_DIRECTORIES"] = (folder as NSString).deletingLastPathComponent
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["LANG"] = "C"
        process.environment = environment
        process.currentDirectoryURL = URL(fileURLWithPath: folder, isDirectory: true)
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return [] }
        let deadline = Date().addingTimeInterval(3)
        while process.isRunning, Date() < deadline { usleep(20_000) }
        if process.isRunning {
            process.terminate()
            return []
        }
        // With no upstream git still prints HEAD first, then fails on `@{upstream}`.
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile().prefix(4096), as: UTF8.self)
        var seen: [String] = []
        for line in text.split(separator: "\n") {
            let word = line.trimmingCharacters(in: .whitespaces).lowercased()
            guard word.count == 40, word.allSatisfy({ $0.isASCII && $0.isHexDigit }), !seen.contains(word) else { continue }
            seen.append(word)
        }
        return seen
    }

    /// Whether a developer folder is there for `/usr/bin/git` to run from, worked out once with no process: the one
    /// `xcode-select` chose (`/var/db/xcode_select_link`), else the Command Line Tools'. Never runs the stub.
    nonisolated static let toolsInstalled: Bool = {
        let fm = FileManager.default
        if let env = ProcessInfo.processInfo.environment["DEVELOPER_DIR"], fm.fileExists(atPath: env + "/usr/bin/git") { return true }
        if let chosen = try? fm.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link"),
           fm.fileExists(atPath: chosen + "/usr/bin/git") { return true }
        return fm.fileExists(atPath: "/Library/Developer/CommandLineTools/usr/bin/git")
    }()

    /// Whether `commit` (7 to 40 hex digits) is one of `heads`.
    static func matches(_ commit: String, in heads: [String]) -> Bool {
        let commit = commit.lowercased()
        guard commit.count >= 7 else { return false }
        return heads.contains { $0.hasPrefix(commit) }
    }
}
