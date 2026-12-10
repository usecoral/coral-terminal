import Foundation

/// One command from Coral's own record (T1.9): what was typed, where, and how it ended.
struct CommandEntry: Equatable, Sendable {
    var text: String
    var folder: String
    /// nil: it never reported an end (the shell went away while it ran).
    var exit: Int32?
    var at: Date
}

/// T1.9: picks the grey ending for what is typed at a shell prompt. Pure, so the tests check it on their own lists.
///
/// Only commands that start with exactly what is typed and go on past it, on one line, and never one that looks like
/// a key or token (`HistorySecrets`). In order:
/// 1. Coral's own record, this place (the project's folder, or the shell's folder outside any project), ended well;
/// 2. Coral's own record anywhere, ended well;
/// 3. the shell's own history file;
/// 4. Coral's own record of commands that failed.
/// The newest first within each. "Ended well": exit 0, or no end heard.
enum CommandSuggester {
    /// The longest a typed line or a suggestion may be.
    static let maxLength = 1024

    /// The whole suggested command, or nil. `own` and `shellHistory` run oldest to newest.
    static func suggest(typed: String, place: String?, own: [CommandEntry], shellHistory: [String]) -> String? {
        guard !typed.isEmpty, typed.count <= maxLength, typed.contains(where: { !$0.isWhitespace }) else { return nil }
        func fits(_ text: String) -> Bool {
            text.count > typed.count && text.hasPrefix(typed) && text.count <= maxLength
                && !text.contains(where: \.isNewline) && !HistorySecrets.looksSecret(text)
        }
        func isHere(_ entry: CommandEntry) -> Bool {
            guard let place else { return false }
            return entry.folder == place || entry.folder.hasPrefix(place.hasSuffix("/") ? place : place + "/")
        }
        func endedWell(_ entry: CommandEntry) -> Bool { entry.exit == nil || entry.exit == 0 }

        if let hit = own.last(where: { endedWell($0) && isHere($0) && fits($0.text) }) { return hit.text }
        if let hit = own.last(where: { endedWell($0) && fits($0.text) }) { return hit.text }
        if let hit = shellHistory.last(where: fits) { return hit }
        return own.last(where: { fits($0.text) })?.text
    }

    /// Where "this place" is for a shell in `folder`: the project's folder when the shell is inside it, else the
    /// shell's own folder.
    static func place(folder: String?, project: String?) -> String? {
        guard let folder else { return project }
        if let project, folder == project || folder.hasPrefix(project.hasSuffix("/") ? project : project + "/") {
            return project
        }
        return folder
    }
}

/// T1.9: history lines that must never be suggested or kept: anything `SecretScan` finds, plus the shapes a secret
/// takes on a command line (`TOKEN=…`, `--password …`, `-H "Authorization: …"`, `user:pass@host`).
enum HistorySecrets {
    private static let patterns: [NSRegularExpression] = [
        // NAME=value where the name says what it is: API_KEY=…, GITHUB_TOKEN=…, DB_PASSWORD=…
        #"\b[A-Z0-9_]*(?:KEY|TOKEN|SECRET|PASSWORD|PASSWD|PWD|CREDENTIALS?|AUTH)[A-Z0-9_]*=\S"#,
        // --password value, --token=value, --api-key value, --secret …
        #"(?i)--?(?:password|passwd|token|api[-_]?key|secret|access[-_]?key|auth)(?:=|\s+)\S"#,
        // Authorization or a key in a header.
        #"(?i)\b(?:authorization|x-api-key|api-key|private-token)\s*:"#,
        // A password inside a URL: scheme://user:pass@host
        #"(?i)\b[a-z][a-z0-9+.-]*://[^\s/:@]+:[^\s/@]+@"#,
        // mysql -pSECRET (attached to -p)
        #"\bmysql\b.*\s-p\S"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    static func looksSecret(_ text: String) -> Bool {
        if SecretScan.first(in: text) != nil { return true }
        let whole = NSRange(location: 0, length: (text as NSString).length)
        return patterns.contains { $0.firstMatch(in: text, range: whole) != nil }
    }
}

/// T1.9: the commands in a shell's own history file, oldest to newest, one line each, without the ones that can't be
/// suggested (several lines, secrets). Pure on bytes, so the tests feed it each shell's format.
enum ShellHistoryFile {
    /// The most read from the end of a file, and the most lines kept.
    static let maxBytes = 8 << 20
    static let maxLines = 20_000

    static func commands(_ data: Data, shell: String) -> [String] {
        let raw: [String]
        switch shell {
        case "zsh": raw = zsh(data)
        case "fish": raw = fish(data)
        default: raw = bash(data)
        }
        var seen = Set<String>()
        var out: [String] = []
        // Newest wins: walk back, keep each command once, then turn round.
        for line in raw.reversed() {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, !line.hasPrefix(" "), !text.contains(where: \.isNewline), text.count <= CommandSuggester.maxLength,
                  seen.insert(text).inserted, !HistorySecrets.looksSecret(text) else { continue }
            out.append(text)
            if out.count >= maxLines { break }
        }
        return out.reversed()
    }

    /// zsh: `: <start>:<secs>;cmd` (EXTENDED_HISTORY) or plain lines; a line that ends in a backslash goes on in the
    /// next (a command of several lines); bytes past 0x83 are escaped as 0x83 then the byte XOR 32 ("metafied").
    static func zsh(_ data: Data) -> [String] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(data.count)
        var meta = false
        for b in data {
            if meta {
                bytes.append(b ^ 32)
                meta = false
            } else if b == 0x83 {
                meta = true
            } else {
                bytes.append(b)
            }
        }
        let text = String(decoding: bytes, as: UTF8.self)
        var out: [String] = []
        var pending: String?
        for var line in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if let held = pending {
                line = held + "\n" + line
                pending = nil
            } else if line.hasPrefix(": "), let semi = line.firstIndex(of: ";"),
                      line[line.index(line.startIndex, offsetBy: 2)..<semi].allSatisfy({ $0.isNumber || $0 == ":" }) {
                line = String(line[line.index(after: semi)...])
            }
            if line.hasSuffix("\\") {
                pending = String(line.dropLast())
                continue
            }
            out.append(line)
        }
        return out
    }

    /// bash: plain lines, with `#<epoch>` lines before each when HISTTIMEFORMAT was set.
    static func bash(_ data: Data) -> [String] {
        String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
            if line.hasPrefix("#"), line.dropFirst().allSatisfy(\.isNumber), line.count > 1 { return nil }
            return String(line)
        }
    }

    /// fish: `- cmd: <text>` entries, with `\n` and `\\` escaped in the text.
    static func fish(_ data: Data) -> [String] {
        String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
            guard line.hasPrefix("- cmd: ") else { return nil }
            var out = ""
            var escaped = false
            for ch in line.dropFirst(7) {
                if escaped {
                    out.append(ch == "n" ? "\n" : ch)
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else {
                    out.append(ch)
                }
            }
            return out
        }
    }
}
