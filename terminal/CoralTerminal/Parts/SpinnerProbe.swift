import CoralKit
import CoralParts
import CryptoKit
import Darwin
import Foundation

/// SW · the gate in front of every settings file with words (review round 1, A). **Fact** (Claude Code 2.1.326, the
/// lead's test of 2026-12-03): a settings file whose `spinnerVerbs` Claude Code doesn't accept is skipped whole, the
/// guard's and Coral's hooks with it (interactive: a "Settings Error" screen; `-p`: silently). So no words reach a file
/// until this exact set of words, with its mode, was tried on the exact Claude binary that will read it and Claude
/// read the file: a hook in the probe's own file runs only when the file was taken.
///
/// The probe is sealed like `AgentAsk`: an empty 0700 folder of its own, a minimal environment, no tools, no MCP
/// server, no other settings, nothing saved, the small model; its prompt is "hi" on stdin and its one hook
/// (`UserPromptSubmit`) touches a file in that folder and exits 2, which blocks the prompt: no model call, $0 (Fact,
/// `total_cost_usd: 0`, "UserPromptSubmit operation blocked by hook"). The hook's command holds only Coral's own
/// temp path, never a mod's words.
///
/// **Hypothesis:** a subset of an accepted array, in the same mode, is accepted too (each start shows up to 20 of a
/// mod's stock and file words; the probe tries them all at once).
nonisolated enum SpinnerProbe {
    /// The Claude binary a probe was made on (review round 2, N1): its real path, inode, change time, size and
    /// modification time. A file put in its place with the same size and time still has a new inode or change time.
    struct Binary: Hashable, Sendable {
        var path: String
        var inode: UInt64 = 0
        var ctime: Int = 0
        var size: Int64
        var mtime: Int

        /// "<inode> <ctime> <size> <mtime>", as `stat -L -f '%i %c %z %m'` prints it (`agent-launch.sh`).
        var stamp: String { "\(inode) \(ctime) \(size) \(mtime)" }
    }

    /// The result of one probe (review round 2, B).
    enum Outcome: Equatable, Sendable {
        /// The file was read: the hook ran and blocked the prompt.
        case accepted
        /// Claude answered with its JSON and the hook never ran: it skipped the file.
        case refused
        /// No clear answer (a time out, no JSON, couldn't start): tried again later.
        case inconclusive
    }

    /// One mod's words as tried: the mode and every word it may show (its stock and its file's).
    struct Candidate: Hashable, Sendable {
        var mode: SpinnerMode
        var words: [String]

        /// What the cache knows it by.
        var digest: String {
            let text = mode.rawValue + "\n" + words.joined(separator: "\n")
            return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        }
    }

    static let seconds: Double = 10
    /// The most words one mod's set holds: its whole stock and its file's words.
    static let candidateMax = SpinnerWords.stockMax + SpinnerWords.fileMax

    /// The binary at `url`, links followed, when it is Claude Code itself (`isClaudeItself`); nil for anything else:
    /// a shim, a script, a missing file. No words ever go to a start of anything but Claude Code itself (N1).
    static func binary(_ url: URL) -> Binary? {
        guard let real = RealPath.of(url.path), let found = identity(real), isClaudeItself(real) else { return nil }
        return found
    }

    /// The identity of the regular file at `path` (links followed), whatever it is.
    static func identity(_ path: String) -> Binary? {
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return Binary(path: path, inode: UInt64(info.st_ino), ctime: Int(info.st_ctimespec.tv_sec), size: Int64(info.st_size),
                      mtime: Int(info.st_mtimespec.tv_sec))
    }

    /// Whether a real path is Claude Code itself (N1): the native build, `…/claude/versions/<version>`, a Mach-O
    /// file; the npm package's native `…/node_modules/@anthropic-ai/claude-code/bin/claude.exe` (a Mach-O file); or its
    /// older `…/node_modules/@anthropic-ai/claude-code/cli.js`. A version manager's shim (asdf,
    /// mise, Volta), a script or a link to one is not: what it runs can change under it.
    static func isClaudeItself(_ real: String) -> Bool {
        let parts = real.split(separator: "/").map(String.init)
        if parts.count >= 3, parts[parts.count - 2] == "versions", parts[parts.count - 3] == "claude",
           let version = parts.last, let first = version.first, first.isASCII, first.isNumber,
           version.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".+-".contains($0)) }) {
            return isMachO(real)
        }
        let shimmed = parts.contains { [".asdf", ".volta", "mise", "shims"].contains($0) }
        if real.hasSuffix("/node_modules/@anthropic-ai/claude-code/cli.js") { return !shimmed }
        // Fact (2026-12-03, the npm package on this Mac): it now ships the native build as bin/claude.exe.
        if real.hasSuffix("/node_modules/@anthropic-ai/claude-code/bin/claude.exe") { return !shimmed && isMachO(real) }
        return false
    }

    /// Whether the file starts like a Mach-O binary (thin or universal).
    static func isMachO(_ path: String) -> Bool {
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var magic: UInt32 = 0
        guard Darwin.read(fd, &magic, 4) == 4 else { return false }
        return [0xFEEDFACF, 0xCFFAEDFE, 0xFEEDFACE, 0xCEFAEDFE, 0xCAFEBABE, 0xBEBAFECA].contains(magic)
    }

    /// The flags, exactly as tested: print mode, JSON out, the small model, nothing saved, no tool, no MCP server, no
    /// settings source but the probe's own file.
    static func arguments(settings: String) -> [String] {
        ["claude", "-p", "--output-format", "json", "--model", AgentAsk.claudeSmallModel, "--no-session-persistence",
         "--tools", "", "--strict-mcp-config", "--setting-sources", "", "--settings", settings]
    }

    /// The probe's settings file: one hook that marks `marker` and blocks the prompt, and the words. Nil when it
    /// can't be written.
    static func file(_ candidate: Candidate, marker: String) -> Data? {
        // Every word as the files would hold it, all at once; a word the cleaning drops is never tried or shown.
        guard let value = SpinnerSetting(mode: candidate.mode, verbs: candidate.words, limit: candidateMax)?.jsonObject else { return nil }
        let hook: [String: Any] = ["type": "command", "command": "/usr/bin/touch \(GuardQuote.shell(marker)); exit 2"]
        let object: [String: Any] = ["hooks": ["UserPromptSubmit": [["hooks": [hook]]]], ClaudeSpinner.key: value]
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// Whether what Claude printed says the prompt was blocked by the hook, at no cost.
    static func blocked(_ stdout: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: stdout) as? [String: Any] else { return false }
        let cost = (object["total_cost_usd"] as? NSNumber)?.doubleValue
        let result = object["result"] as? String ?? ""
        return cost == 0 || result.hasPrefix("UserPromptSubmit operation blocked by hook")
    }

    /// Tries `candidate` on `binary`. Blocking: call it off the main actor. False for anything but a clear yes (no
    /// marker, the binary changed or can't run, a time out).
    /// `file` and `printed` are for the live test only: another probe file (an invalid value), and what Claude printed.
    static func run(_ candidate: Candidate, on binary: Binary, home: String, path: [String], inherited: [String: String],
                    tempBase: String, file makeFile: ((_ marker: String) -> Data?)? = nil,
                    printed: ((Data) -> Void)? = nil) -> Outcome {
        // The binary must still be the one named, and one Coral may run.
        guard identity(binary.path) == binary, let executable = AgentAsk.runnable(binary.path),
              let folder = AgentAsk.makeFolder(in: tempBase) else { return .inconclusive }
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let marker = (folder as NSString).appendingPathComponent("accepted")
        let settings = (folder as NSString).appendingPathComponent("probe-settings.json")
        guard let data = makeFile.map({ $0(marker) }) ?? file(candidate, marker: marker),
              (try? SecureFiles.writeAtomically(data, to: URL(fileURLWithPath: settings))) != nil else { return .inconclusive }
        var limits = CommandSpawn.Limits()
        limits.seconds = seconds
        limits.outputBytes = 256 * 1024
        limits.errorBytes = 4 * 1024
        guard let output = CommandSpawn.run(executable: executable, argv: arguments(settings: settings), directory: folder,
                                            environment: AgentAsk.environment(home: home, path: path, folder: folder, inherited: inherited),
                                            input: Data("hi".utf8), limits: limits) else { return .inconclusive }
        printed?(output.stdout)
        guard case .exited = output.end else { return .inconclusive }
        return outcome(marked: FileManager.default.fileExists(atPath: marker), stdout: output.stdout)
    }

    /// Accepted: the hook marked and the prompt was blocked. Refused: Claude printed its JSON and the hook never ran.
    /// Anything else: inconclusive.
    /// Refused only for a normal answer (round 3): JSON with `is_error` false and a text `result`. An error, or
    /// anything else, is inconclusive.
    static func outcome(marked: Bool, stdout: Data) -> Outcome {
        if marked { return blocked(stdout) ? .accepted : .inconclusive }
        guard let object = (try? JSONSerialization.jsonObject(with: stdout)) as? [String: Any],
              object["is_error"] as? Bool == false, object["result"] is String else { return .inconclusive }
        return .refused
    }
}
