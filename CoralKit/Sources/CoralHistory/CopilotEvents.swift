import CoralKit
import Foundation

/// Reads Copilot CLI session logs (`~/.copilot/session-state/<id>/events.jsonl`): the same views Coral
/// builds from Claude Code transcripts and Codex rollouts.
public enum CopilotEvents {
    private static let types: Set<String> = [
        "session.start", "user.message", "assistant.message", "assistant.turn_start", "assistant.turn_end",
        "tool.execution_start", "tool.execution_complete",
    ]

    /// True when any line has one of the Copilot event types and an object `data`.
    public static func matches(_ lines: [JSONValue]) -> Bool {
        lines.contains { line in
            guard let type = line["type"]?.string, types.contains(type), case .object? = line["data"] else { return false }
            return true
        }
    }

    /// True when a `user.message` is among the lines.
    public static func hasTurnStart(_ lines: [JSONValue]) -> Bool {
        lines.contains { $0["type"]?.string == "user.message" }
    }

    // MARK: Done card

    /// The turn is everything after the last `user.message` (all lines if the tail cut it off).
    public static func turnSummary(_ lines: [JSONValue]) -> TurnSummary? {
        let startIndex = lines.lastIndex { $0["type"]?.string == "user.message" }
        let turn = startIndex.map { Array(lines[($0 + 1)...]) } ?? lines
        guard turn.contains(where: { $0["type"]?.string == "assistant.message" }) else { return nil }

        let cwd = lines.last { $0["type"]?.string == "session.start" }?["data"]?["context"]?["cwd"]?.string
        var starts: [String: JSONValue] = [:]
        var summary: String?
        var raw: String?
        var files: [String] = []
        func add(_ path: String) { if !path.isEmpty, !files.contains(path) { files.append(path) } }

        for line in turn {
            let data = line["data"]
            switch line["type"]?.string {
            case "assistant.message":
                let text = Transcript.tidy(data?["content"]?.string ?? "")
                if !text.isEmpty { summary = text; raw = data?["content"]?.string }
            case "tool.execution_start":
                if let id = data?["toolCallId"]?.string { starts[id] = data }
            case "tool.execution_complete":
                guard data?["success"]?.bool == true else { continue }
                let edits = data?["fileEdits"]?.array?.compactMap { $0["path"]?.string } ?? []
                if !edits.isEmpty {
                    edits.forEach(add)
                } else if let id = data?["toolCallId"]?.string, let start = starts[id] {
                    patchPaths(start, cwd: cwd).forEach(add)
                }
            default: break
            }
        }

        var duration: TimeInterval?
        if let startIndex, let start = Transcript.timestamp(lines[startIndex]),
           let end = turn.last.flatMap(Transcript.timestamp) {
            duration = max(0, end.timeIntervalSince(start))
        }
        return TurnSummary(summary: summary.map(TurnSummaryReader.shorten), duration: duration,
                           filesChanged: files, costUSD: nil, message: raw.map(TurnSummaryReader.message))
    }

    // MARK: Peek and brief

    /// Newest `limit` lines, oldest first.
    public static func peekLines(_ lines: [JSONValue], limit: Int) -> [PeekLine] {
        guard limit > 0 else { return [] }
        var out: [PeekLine] = []
        for line in lines {
            let data = line["data"]
            switch line["type"]?.string {
            case "user.message":
                let text = TranscriptTail.clean(TranscriptTail.firstLine(data?["content"]?.string ?? ""))
                if !text.isEmpty { out.append(PeekLine(kind: .prompt, text: text)) }
            case "assistant.message":
                let text = TranscriptTail.clean(TranscriptTail.firstLine(data?["content"]?.string ?? ""))
                if !text.isEmpty { out.append(PeekLine(kind: .text, text: text)) }
            case "tool.execution_start":
                if let step = step(data) { out.append(PeekLine(kind: .step, text: TranscriptTail.clean(step))) }
            default: break
            }
        }
        return Array(out.suffix(limit))
    }

    /// user ≤ 1500 chars, claude ≤ 600 chars (`limits`), steps as in Peek. No plan.
    public static func briefInput(_ lines: [JSONValue], limits: BriefInput.Limits = .brief) -> BriefInput {
        var input = BriefInput()
        for line in lines {
            let data = line["data"]
            switch line["type"]?.string {
            case "user.message":
                let text = limits.fitUser(data?["content"]?.string ?? "")
                if !text.isEmpty { input.lines.append(.user(text)) }
            case "assistant.message":
                let text = limits.fitReply(data?["content"]?.string ?? "")
                if !text.isEmpty { input.lines.append(.claude(text)) }
            case "tool.execution_start":
                if let step = step(data) { input.lines.append(.step(TranscriptTail.clean(step))) }
            default: break
            }
        }
        return input
    }

    // MARK: Parsing

    private static func baseName(_ path: String) -> String { (path as NSString).lastPathComponent }

    /// Paths a `create`/`edit`/`apply_patch` start event writes; patch paths resolved against `cwd`.
    private static func patchPaths(_ start: JSONValue, cwd: String?) -> [String] {
        let args = start["arguments"]
        switch start["toolName"]?.string {
        case "create", "edit":
            return args?["path"]?.string.map { [$0] } ?? []
        case "apply_patch":
            return patchFiles(args?.string ?? "").map { path in
                guard let cwd, !path.hasPrefix("/") else { return path }
                return (cwd as NSString).appendingPathComponent(path)
            }
        default:
            return []
        }
    }

    /// File paths on the `*** Add/Update/Delete File:` lines of a patch, in order.
    static func patchFiles(_ patch: String) -> [String] {
        let markers = ["*** Add File:", "*** Update File:", "*** Delete File:"]
        return patch.split(whereSeparator: \.isNewline).compactMap { row in
            let row = row.trimmingCharacters(in: .whitespaces)
            guard let marker = markers.first(where: row.hasPrefix) else { return nil }
            let path = row.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
            return path.isEmpty ? nil : path
        }
    }

    /// Each file of a patch with the `+` / `-` lines in its section (`***` and `@@` lines excluded).
    static func patchCounts(_ patch: String) -> [(path: String, added: Int, removed: Int)] {
        let markers = ["*** Add File:", "*** Update File:", "*** Delete File:"]
        var files: [(path: String, added: Int, removed: Int)] = []
        var inFile = false
        for line in patch.split(whereSeparator: \.isNewline) {
            let row = line.trimmingCharacters(in: .whitespaces)
            if let marker = markers.first(where: row.hasPrefix) {
                let path = row.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
                inFile = !path.isEmpty
                if inFile { files.append((path, 0, 0)) }
            } else if row.hasPrefix("***") {
                inFile = false
            } else if inFile {
                if line.hasPrefix("+") { files[files.count - 1].added += 1 }
                else if line.hasPrefix("-") { files[files.count - 1].removed += 1 }
            }
        }
        return files
    }

    /// The step text for a `tool.execution_start` payload, or nil when it isn't a step.
    private static func step(_ data: JSONValue?) -> String? {
        guard let data else { return nil }
        let name = data["toolName"]?.string ?? ""
        let args = data["arguments"]
        func arg(_ key: String) -> String? {
            guard let s = args?[key]?.string, !TranscriptTail.firstLine(s).isEmpty else { return nil }
            return s
        }
        func named(_ verb: String, _ path: String?) -> String {
            guard let path, !baseName(path).isEmpty else { return verb == "Read" ? "Read a file" : "Edit a file" }
            return verb + " " + baseName(path)
        }
        switch name {
        case "report_intent", "skill":
            return nil
        case "bash":
            if let d = arg("description") { return TranscriptTail.firstLine(d) }
            return arg("command").map { TranscriptTail.firstLine($0) } ?? "Ran a command"
        case "view": return named("Read", arg("path"))
        case "create", "edit": return named("Edit", arg("path"))
        case "apply_patch": return named("Edit", patchFiles(args?.string ?? "").first)
        case "ask_user":
            guard let q = arg("message") ?? arg("question") else { return "Asked a question" }
            return "Asked: " + TranscriptTail.firstLine(q)
        case "glob", "rg":
            return arg("pattern").map { "Search " + TranscriptTail.firstLine($0) } ?? "Search"
        default:
            if let title = data["toolTitle"]?.string, !title.isEmpty { return title }
            return name.isEmpty ? "Used a tool" : name
        }
    }
}
