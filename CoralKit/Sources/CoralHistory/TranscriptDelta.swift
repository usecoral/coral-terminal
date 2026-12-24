import CoralKit
import Darwin
import Foundation

/// Reads the part of a transcript that was appended since the last brief update.
public enum TranscriptDelta {
    public static let maxBytes = 1 << 20
    /// How much of a Codex rollout delta is read when it exceeds `maxBytes`.
    static let rolloutMaxBytes = 64 << 20

    private static func lines(_ handle: FileHandle, from start: UInt64, to end: UInt64, dropPartial: Bool) -> [JSONValue]? {
        guard (try? handle.seek(toOffset: start)) != nil,
              var data = try? handle.read(upToCount: Int(end - start)) else { return nil }
        if dropPartial {
            guard let newline = data.firstIndex(of: 0x0A) else { return [] }
            data = data[data.index(after: newline)...]
        }
        return Transcript.lines(Data(data))
    }

    private static func openRegularFile(at path: String) -> FileHandle? {
        guard !path.isEmpty, !path.utf8.contains(0) else { return nil }
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_uid == getuid() || st.st_uid == 0 else {
            close(fd)
            return nil
        }
        let fl = fcntl(fd, F_GETFL)
        if fl >= 0 { _ = fcntl(fd, F_SETFL, fl & ~O_NONBLOCK) }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    /// Bytes from `offset` up to and including the last "\n". Returns the parsed lines and the offset right
    /// after that newline. A partial last line is left for next time (offset doesn't pass it).
    /// If the file is shorter than `offset` (rewritten), reads from 0. If more than `maxBytes` are new,
    /// reads only the last `maxBytes` before the last newline and drops the first (partial) line.
    /// Nil when the file can't be opened.
    public static func read(path: String, from offset: UInt64) -> (lines: [JSONValue], end: UInt64)? {
        guard let handle = openRegularFile(at: path) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let from = offset > size ? 0 : offset
        guard size > from else { return ([], from) }

        // Find the last newline, scanning backwards from the end in chunks.
        var lastNewline: UInt64?
        var chunkEnd = size
        let chunkSize: UInt64 = 64 << 10
        while chunkEnd > from, lastNewline == nil {
            let chunkStart = max(from, chunkEnd > chunkSize ? chunkEnd - chunkSize : 0)
            guard (try? handle.seek(toOffset: chunkStart)) != nil,
                  let chunk = try? handle.read(upToCount: Int(chunkEnd - chunkStart)) else { return nil }
            if let i = chunk.lastIndex(of: 0x0A) { lastNewline = chunkStart + UInt64(i - chunk.startIndex) }
            chunkEnd = chunkStart
        }
        guard let lastNewline else { return ([], from) }
        let end = lastNewline + 1

        let truncated = end - from > UInt64(maxBytes)
        guard let lines = lines(handle, from: truncated ? end - UInt64(maxBytes) : from, to: end, dropPartial: truncated)
        else { return nil }
        // A rollout turn's prompt can sit before the last 1 MB (or inside one huge line): read all of the
        // delta, up to `rolloutMaxBytes`.
        if truncated, lines.isEmpty || CodexRollout.matches(lines) || CopilotEvents.matches(lines)
            || OpenCodeTranscript.matches(lines) || GrokTranscript.matches(lines)
            || AntigravityTranscript.matches(lines) || PiTranscript.matches(lines) {
            let start = max(from, end > UInt64(rolloutMaxBytes) ? end - UInt64(rolloutMaxBytes) : 0)
            let cut = start > from
            if let all = Self.lines(handle, from: start, to: end, dropPartial: cut) { return (all, end) }
        }
        return (lines, end)
    }
}

/// The delta, condensed to what the model needs. Main-thread transcript lines only (`Transcript.isMainThread`).
public struct BriefInput: Equatable, Sendable {
    public enum Line: Equatable, Sendable { case user(String), claude(String), step(String) }

    /// One TodoWrite item. Status is "completed", "in_progress" or "pending".
    public struct PlanItem: Equatable, Sendable {
        public let content: String
        public let status: String

        public init(content: String, status: String) {
            self.content = content
            self.status = status
        }
    }

    /// How much text `condense` keeps of each prompt and reply: a brief's clipped lines, or the whole text with
    /// its line breaks (Hand off's history file).
    public enum Limits: Equatable, Sendable {
        /// Prompts ≤ 1500 chars, replies ≤ 600, whitespace collapsed (`clip`).
        case brief
        /// Whole text, line breaks kept.
        case whole

        func fitUser(_ s: String) -> String { fit(s, 1500) }
        func fitReply(_ s: String) -> String { fit(s, 600) }

        private func fit(_ s: String, _ max: Int) -> String {
            self == .whole ? s.trimmingCharacters(in: .whitespacesAndNewlines) : clip(s, max)
        }
    }

    public var lines: [Line]
    /// Latest TodoWrite todos in the delta, if any.
    public var plan: [PlanItem]?
    public var isEmpty: Bool { lines.isEmpty && plan == nil }

    public init(lines: [Line] = [], plan: [PlanItem]? = nil) {
        self.lines = lines
        self.plan = plan
    }

    /// user: `Transcript.promptText` of prompt lines (`Transcript.isPrompt`), slash commands as their
    /// `<command-name>` (like TranscriptTail does), each ≤ 1500 chars; claude: each assistant text block or
    /// progress update (`Transcript.saidText`) collapsed, ≤ 600 chars (`limits`, `.brief` by default); step: `TranscriptTail.describe` of each tool_use
    /// except TodoWrite.
    /// TodoWrite tool_use with input.todos updates `plan` (last one wins).
    public static func condense(_ lines: [JSONValue], limits: Limits = .brief) -> BriefInput {
        if CodexRollout.matches(lines) { return CodexRollout.briefInput(lines, limits: limits) }
        if CopilotEvents.matches(lines) { return CopilotEvents.briefInput(lines, limits: limits) }
        if OpenCodeTranscript.matches(lines) { return OpenCodeTranscript.briefInput(lines, limits: limits) }
        if GrokTranscript.matches(lines) { return GrokTranscript.briefInput(lines, limits: limits) }
        if AntigravityTranscript.matches(lines) { return AntigravityTranscript.briefInput(lines, limits: limits) }
        if PiTranscript.matches(lines) { return PiTranscript.briefInput(lines, limits: limits) }
        var input = BriefInput()
        for line in lines where Transcript.isMainThread(line) {
            switch line["type"]?.string {
            case "user":
                guard Transcript.isPrompt(line), let raw = Transcript.promptText(line) else { continue }
                let text = limits.fitUser(TranscriptTail.commandName(raw) ?? raw)
                if !text.isEmpty { input.lines.append(.user(text)) }
            case "assistant":
                for block in line["message"]?["content"]?.array ?? [] {
                    switch block["type"]?.string {
                    case "text", "thinking":
                        let text = limits.fitReply(Transcript.saidText(block, in: line) ?? "")
                        if !text.isEmpty { input.lines.append(.claude(text)) }
                    case "tool_use":
                        let name = block["name"]?.string ?? ""
                        let toolInput = block["input"] ?? .null
                        if name == "TodoWrite" {
                            if let todos = toolInput["todos"]?.array {
                                input.plan = todos.compactMap { todo in
                                    guard let content = todo["content"]?.string, !content.isEmpty else { return nil }
                                    return PlanItem(content: content, status: todo["status"]?.string ?? "pending")
                                }
                            }
                        } else {
                            let step = TranscriptTail.describe(tool: name, input: toolInput)
                            input.lines.append(.step(TranscriptTail.clean(step)))
                        }
                    default: break
                    }
                }
            default: break
            }
        }
        return input
    }
}

/// Whitespace collapsed, at most `max` characters: cut at a word boundary with "…" (like
/// `TurnSummaryReader.shorten`).
public func clip(_ s: String, _ max: Int) -> String {
    let text = Transcript.collapse(s)
    let chars = Array(text)
    guard chars.count > max, max > 1 else { return text }
    let space = chars[..<max].lastIndex(where: \.isWhitespace) ?? (max - 1)
    let cut = String(chars[..<min(space, max - 1)]).trimmingCharacters(in: .whitespaces)
    return cut + "…"
}
