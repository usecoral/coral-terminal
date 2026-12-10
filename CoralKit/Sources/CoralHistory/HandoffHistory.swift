import CoralKit
import Foundation

/// Hand off's history file: the old session's whole conversation as Markdown, for the new session to search
/// when the note leaves something out (the idea is Mainplane's `/continue`, MIT). Prompts and replies in full,
/// one line per tool step; tool output and images never reach the file. Each hand off has its own 0700 folder
/// (`<dir>/<id>/history.md`, 0600), the only one its new session may read; the app prunes it (`prune`) and
/// removes it when the hand off is put away.
public enum HandoffHistory {
    /// Writes the file for hand off `id` and returns its path. Nil when the transcript can't be read or holds no
    /// conversation.
    public static func write(transcript: String, kind: AgentKind, id: UUID, task: String, folder: String,
                             in dir: URL) -> String? {
        guard let input = read(transcript: transcript, kind: kind), !input.lines.isEmpty else { return nil }
        let fm = FileManager.default
        let own = dir.appendingPathComponent(id.uuidString, isDirectory: true)
        let file = own.appendingPathComponent("history.md")
        do {
            // Folders made earlier keep their mode, so it's set every time, before the file exists.
            for folder in [dir, own] {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            }
            try Data(markdown(input, task: task, folder: folder).utf8).write(to: file, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            return file.path
        } catch {
            NSLog("Coral handoff: could not write the history file: %@", String(describing: error))
            try? fm.removeItem(at: own)
            return nil
        }
    }

    /// The transcript's main thread at full length. Lines are screened on their raw bytes first
    /// (`TranscriptLines.keepWithSteps`), so tool output and images are never parsed, and parsed one at a time.
    public static func read(transcript: String, kind: AgentKind) -> BriefInput? {
        guard let handle = FileHandle(forReadingAtPath: transcript) else { return nil }
        defer { try? handle.close() }
        var json: [JSONValue] = []
        guard TranscriptLines.scan(handle, onLine: { line in
            guard TranscriptLines.keepWithSteps(line, agent: kind) else { return }
            json += Transcript.lines(Data(line))
        }) != nil else { return nil }
        return BriefInput.condense(json, limits: .whole)
    }

    public static func markdown(_ input: BriefInput, task: String, folder: String) -> String {
        var out = "# Previous session: \(task)\n\nFolder: \(folder)\n"
        var turn = 0
        var inSteps = false
        for line in input.lines {
            switch line {
            case .user(let text):
                turn += 1
                out += "\n## User \(turn)\n\n\(escaped(text))\n"
                inSteps = false
            case .claude(let text):
                out += "\n## Agent\n\n\(escaped(text))\n"
                inSteps = false
            case .step(let step):
                out += (inSteps ? "" : "\n") + "- \(step)\n"
                inSteps = true
            }
        }
        if let plan = input.plan, !plan.isEmpty {
            out += "\n## Plan at the end\n\n"
            for item in plan { out += "- [\(item.status == "completed" ? "x" : " ")] \(item.content)\n" }
        }
        return out
    }

    /// A heading inside a message reads `\#`, so a prompt or reply can't pose as a turn of its own.
    public static func escaped(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.hasPrefix("#") ? "\\" + $0 : String($0) }
            .joined(separator: "\n")
    }

    /// Removes one hand off's file and its folder.
    public static func remove(_ path: String) {
        try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent)
    }

    /// Removes hand off folders whose history (or, with none yet, the folder) is older than `maxAge`.
    public static func prune(_ dir: URL, maxAge: TimeInterval, now: Date = Date()) {
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for folder in folders where UUID(uuidString: folder.lastPathComponent) != nil {
            let file = folder.appendingPathComponent("history.md")
            let attrs = (try? fm.attributesOfItem(atPath: file.path)) ?? (try? fm.attributesOfItem(atPath: folder.path))
            if let modified = attrs?[.modificationDate] as? Date, now.timeIntervalSince(modified) > maxAge {
                try? fm.removeItem(at: folder)
            }
        }
    }
}
