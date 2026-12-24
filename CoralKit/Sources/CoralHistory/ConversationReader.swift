import CoralKit
import Foundation

/// A session's whole conversation for the phone (`ConversationPage`): every prompt, every reply in full, the
/// tool steps between them and each turn's end, read from the transcript Coral already reads for Peek and the
/// done card. Handles Claude Code transcripts, Codex rollouts, Copilot logs, OpenCode transcripts and Grok logs.
public enum ConversationReader {
    public typealias Entry = ConversationEntry
    public typealias Step = ConversationEntry.Step

    /// How much of the transcript's end is read.
    static let maxBytes = 8 << 20
    /// A reply's text is cut here (`TurnSummaryReader.message`).
    static let replyMax = 20_000
    /// A step's target is cut here.
    static let stepTextMax = 200
    /// An OpenCode turn that ended without a reply, and Coral knows no reason.
    public static let noReply = "Stopped before replying."
    /// An Antigravity turn the user stopped with Esc (a cancelled step).
    public static let interrupted = "Interrupted."

    /// One page, oldest first, and what the agent is doing now.
    public struct Page: Equatable, Sendable {
        public var entries: [Entry]
        /// Entries remain before `entries`, or the read didn't reach the transcript's start.
        public var hasOlder: Bool
        /// While working: the newest step as a live line ("Reading AgentDetector.swift").
        public var now: String?
        /// The subagents the newest turn started (Claude Code only), oldest first. Only on the newest page.
        public var subagents: [SubagentStatus] = []
        /// What the user sent while the agent worked and it hasn't read yet (Claude Code's queue), oldest first.
        /// Only on the newest page.
        public var queued: [String] = []
    }

    /// Subagents listed at most.
    static let subagentsMax = 6
    /// A subagent whose file hasn't changed for this long is counted as finished.
    static let subagentStaleAfter: TimeInterval = 600
    /// How much of a subagent's transcript end is read.
    static let subagentTailBytes = 1 << 20

    /// The `limit` entries before `before` (the newest `limit` when nil) from the last `maxBytes` of the
    /// transcript. `working`: the session's newest turn is still going, so it gets no turn end yet.
    /// `failure`: why the live agent's last turn stopped (`TurnSummary.failure`), shown in place of its
    /// turn end. Nil when the file can't be read.
    public static func page(transcriptAt path: String, before: String?, limit: Int, working: Bool = false,
                            failure: String? = nil, cache: TranscriptCache? = nil) -> Page? {
        page(transcriptAt: path, before: before, limit: limit, working: working, failure: failure, maxBytes: maxBytes,
             cache: cache)
    }

    /// `page`, reading the last `maxBytes`. Each line is decoded whole and dropped when the page is built: a
    /// prompt's pasted images leave only where they sit in the file (`ConversationEntry.images`). With `cache`, for
    /// a caller that reads the same file again and again, only the lines added since its last read are decoded.
    static func page(transcriptAt path: String, before: String?, limit: Int, working: Bool, failure: String?,
                     maxBytes: Int, cache: TranscriptCache? = nil) -> Page? {
        guard let (lines, spans) = cache.map({ $0.located(path, maxBytes: maxBytes) })
            ?? Transcript.tailSlice(path, maxBytes: maxBytes).map({ Transcript.locatedLines($0.data, start: $0.start) })
        else { return nil }
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
        let all = entries(lines: lines, working: working, failure: failure,
                          source: PastedImages.Source(path: path, spans: spans))
        var page = slice(all, before: before, limit: limit, truncated: size > maxBytes)
        page.now = working ? nowLine(all) : nil
        let isClaude = !CodexRollout.matches(lines) && !CopilotEvents.matches(lines) && !OpenCodeTranscript.matches(lines)
            && !GrokTranscript.matches(lines) && !AntigravityTranscript.matches(lines) && !PiTranscript.matches(lines)
        if before == nil, isClaude {
            let since = all.last { $0.kind == .prompt }?.at
            page.subagents = subagents(forTranscript: path, since: since)
            page.queued = queued(lines)
        }
        return page
    }

    /// The subagents a Claude Code session started since `since` (the newest prompt; nil: all), plus older ones
    /// still running, from
    /// `<session>/subagents/agent-<id>.jsonl` and its `.meta.json`. The newest `subagentsMax`, oldest first.
    /// Finished when the last line ends its turn (`end_turn`, or a user line with `toolEndsTurn`), or when the
    /// file hasn't changed for `subagentStaleAfter` before `now`.
    public static func subagents(forTranscript path: String, since: Date?, now: Date = Date(),
                                 fileManager fm: FileManager = .default) -> [SubagentStatus] {
        guard path.hasSuffix(".jsonl") else { return [] }
        let dir = String(path.dropLast(".jsonl".count)) + "/subagents"
        guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return [] }
        var found: [SubagentStatus] = []
        for name in names where name.hasPrefix("agent-") && name.hasSuffix(".jsonl") {
            let id = String(name.dropFirst("agent-".count).dropLast(".jsonl".count))
            let file = dir + "/" + name
            let modified = (try? fm.attributesOfItem(atPath: file))?[.modificationDate] as? Date
            // Quiet since before the newest prompt, and long enough to count as finished: not this turn's.
            if let since, let modified, modified < since, now.timeIntervalSince(modified) > subagentStaleAfter { continue }
            guard let first = firstLine(file), let startedAt = Transcript.timestamp(first) else { continue }
            guard let data = Transcript.tail(file, maxBytes: subagentTailBytes) else { continue }
            let lines = Transcript.lines(data)
            var meta: JSONValue?
            if let m = fm.contents(atPath: dir + "/agent-" + id + ".meta.json") {
                meta = try? JSONDecoder().decode(JSONValue.self, from: m)
            }
            var steps: [Step] = []
            for line in lines where line["type"]?.string == "assistant" {
                for block in line["message"]?["content"]?.array ?? [] where block["type"]?.string == "tool_use" {
                    if let step = claudeStep(block["name"]?.string ?? "", block["input"] ?? .object([:])) { steps.append(step) }
                }
            }
            var finishedAt: Date?
            if let last = lines.last {
                let ended = (last["type"]?.string == "assistant" && last["message"]?["stop_reason"]?.string == "end_turn")
                    || (last["type"]?.string == "user" && last["toolEndsTurn"]?.bool == true)
                if ended { finishedAt = Transcript.timestamp(last) }
            }
            if finishedAt == nil, let modified, now.timeIntervalSince(modified) > subagentStaleAfter {
                finishedAt = modified
            }
            // An earlier turn's subagent shows only while it still runs.
            if let since, startedAt < since, finishedAt != nil { continue }
            let running = finishedAt == nil
            found.append(SubagentStatus(
                id: id, type: meta?["agentType"]?.string ?? "", description: meta?["description"]?.string ?? "",
                startedAt: startedAt, finishedAt: finishedAt,
                now: running ? steps.last.flatMap { nowLine([Entry(id: "now", kind: .steps, steps: [$0])]) } : nil,
                steps: steps.count))
        }
        found.sort { ($0.startedAt ?? .distantPast) < ($1.startedAt ?? .distantPast) }
        return Array(found.suffix(subagentsMax))
    }

    /// The file's first line, parsed (a prompt can be long, so up to 512 KB are looked at).
    private static func firstLine(_ path: String) -> JSONValue? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 512 << 10), !data.isEmpty else { return nil }
        let line = data.split(separator: 0x0A, maxSplits: 1, omittingEmptySubsequences: true).first ?? data[...]
        return try? JSONDecoder().decode(JSONValue.self, from: Data(line))
    }

    /// The `limit` entries before `before` (an id in `all`), or the newest. An unknown `before` gets nothing.
    public static func slice(_ all: [Entry], before: String?, limit: Int, truncated: Bool) -> Page {
        var end = all.count
        if let before {
            guard let i = all.firstIndex(where: { $0.id == before }) else { return Page(entries: [], hasOlder: false) }
            end = i
        }
        let start = max(0, end - max(0, limit))
        return Page(entries: Array(all[start..<end]), hasOlder: start > 0 || truncated)
    }

    /// Every entry in the lines, oldest first, dispatched by format like `TurnSummaryReader.parse`.
    public static func entries(lines: [JSONValue], working: Bool = false, failure: String? = nil) -> [Entry] {
        entries(lines: lines, working: working, failure: failure, source: nil)
    }

    /// `entries`; with `source` (where the lines sit in their file) a prompt also gets its pasted images.
    static func entries(lines: [JSONValue], working: Bool, failure: String?, source: PastedImages.Source?) -> [Entry] {
        var b = Builder()
        if CodexRollout.matches(lines) {
            codex(lines, into: &b, source: source)
        } else if CopilotEvents.matches(lines) {
            copilot(lines, into: &b)
        } else if OpenCodeTranscript.matches(lines) {
            b.noReplyFails = true
            openCode(lines, into: &b)
        } else if GrokTranscript.matches(lines) {
            grok(lines, into: &b)
        } else if AntigravityTranscript.matches(lines) {
            antigravity(lines, into: &b)
        } else if PiTranscript.matches(lines) {
            pi(lines, into: &b)
        } else {
            claude(lines, into: &b, source: source)
        }
        b.finish(working: working, failure: failure)
        return b.entries()
    }

    // MARK: Formats

    /// Main-thread lines (`Transcript.isMainThread`); a prompt (`Transcript.isPrompt`) starts a turn. Meta
    /// lines are skipped unless they carry a note Coral passed on (a `Stop` hook's reason).
    private static func claude(_ all: [JSONValue], into b: inout Builder, source: PastedImages.Source?) {
        for (i, line) in all.enumerated() where Transcript.isMainThread(line) {
            let at = Transcript.timestamp(line)
            switch line["type"]?.string {
            case "user":
                // `!` shell mode: what was run is a command step; what it printed is never shown.
                if let command = Transcript.bashInput(line) {
                    b.seen(at)
                    if !command.isEmpty { b.step(Step(kind: .command, text: short(command)), at: at, edited: []) }
                    continue
                }
                guard line["isCompactSummary"]?.bool != true, let raw = Transcript.promptText(line),
                      line["isMeta"]?.bool != true || lead(raw) != nil else {
                    b.seen(at)
                    continue
                }
                let images = source?.images(line, at: i) ?? []
                b.prompt(promptText(TranscriptTail.commandName(raw).map { command($0, raw) } ?? raw), at: at,
                         images: images)
            case "attachment":
                // A message the user sent while Claude worked, read in the middle of that turn: it shows as theirs,
                // in the turn that read it. Ones from elsewhere (another agent, a task's end) aren't the user's.
                // With a pasted image its prompt is blocks, like a user line's content.
                let a = line["attachment"]
                guard a?["type"]?.string == "queued_command", a?["origin"]?["kind"]?.string == "human",
                      let raw = a?["prompt"]?.string
                        ?? a?["prompt"]?.array?.first(where: { $0["type"]?.string == "text" })?["text"]?.string else {
                    b.seen(at)
                    continue
                }
                b.prompt(promptText(raw), at: at, opens: false, images: source?.images(line, at: i) ?? [])
            case "assistant":
                b.seen(at)
                let message = line["message"]
                if message?["model"]?.string == "<synthetic>" { continue }
                let id = message?["id"]?.string
                for block in message?["content"]?.array ?? [] {
                    switch block["type"]?.string {
                    case "text", "thinking":
                        b.reply(Transcript.saidText(block, in: line) ?? "", at: at, messageID: id)
                    case "tool_use":
                        let input = block["input"] ?? .null
                        guard let step = claudeStep(block["name"]?.string ?? "", input) else { continue }
                        b.step(step, at: at, edited: claudeEdited(block["name"]?.string, input))
                    default: break
                    }
                }
                if let usage = message?["usage"] { b.usage(model: message?["model"]?.string, usage, id: id) }
            default:
                b.seen(at)
            }
        }
    }

    /// Claude Code's queue at the end of `lines`: each `queue-operation` enqueue adds its text, a remove (read
    /// mid-turn, or handed to a subagent) takes that text, and popAll (Esc put them back in the prompt) clears it. A
    /// dequeue (read as the next turn) names nothing, so it takes the text of the prompt that follows it, or the
    /// oldest when none does yet (or none matches: the tail may have cut the enqueue). Tagged texts
    /// (`<task-notification>`, another agent's message) are the agent's own and never listed.
    static func queued(_ lines: [JSONValue]) -> [String] {
        var queue: [String] = []
        var taken = 0
        func take(_ text: String?) {
            let wanted = text?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let wanted, let i = queue.firstIndex(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines) == wanted }) {
                queue.remove(at: i)
            } else if !queue.isEmpty {
                queue.removeFirst()
            }
        }
        for line in lines {
            switch line["type"]?.string {
            case "queue-operation":
                let content = line["content"]?.string ?? ""
                switch line["operation"]?.string {
                case "enqueue": queue.append(content)
                case "dequeue": taken += 1
                case "remove": if let i = queue.firstIndex(of: content) { queue.remove(at: i) }
                case "popAll":
                    queue.removeAll()
                    taken = 0
                default: break
                }
            case "user":
                guard taken > 0, let raw = Transcript.promptText(line) else { continue }
                take(raw)
                taken -= 1
            default: break
            }
        }
        for _ in 0..<taken { take(nil) }
        return queue.compactMap { raw in
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty || text.hasPrefix("<") ? nil : text
        }
    }

    /// `task_started` starts a turn and `task_complete` ends it; the rest are `item_completed` items. A user
    /// message's pasted images are in the `response_item` written right before its `UserMessage` item.
    private static func codex(_ lines: [JSONValue], into b: inout Builder, source: PastedImages.Source?) {
        var pasted: [ConversationImage] = []
        for (i, line) in lines.enumerated() {
            let at = Transcript.timestamp(line)
            switch CodexRollout.eventType(line) {
            case "task_started":
                b.openTurn(at: at)
            case "task_complete":
                b.seen(at)
                var duration: TimeInterval?
                if case .number(let ms)? = line["payload"]?["duration_ms"] { duration = max(0, ms / 1000) }
                b.closeTurn(duration: duration, marked: true)
            case "token_count":
                // Not activity: Codex writes these after the final message, so they don't move the turn's end.
                if let fresh = CodexRollout.freshTokens(line["payload"]?["info"]?["last_token_usage"]) {
                    b.addTokens(fresh)
                }
            case "item_completed":
                guard let item = line["payload"]?["item"] else { continue }
                b.ensureTurn(at: at)
                b.seen(at)
                switch item["type"]?.string {
                case "UserMessage":
                    // A command the person ran from Codex's own prompt, with its output: never read as a prompt.
                    if CodexRollout.userText(item).trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<user_shell_command>") { continue }
                    let images = CodexRollout.images(pasted, of: item)
                    pasted = []
                    var prompt = promptText(CodexRollout.userText(item))
                    // Only images were sent: the prompt reads as Codex showed it.
                    if prompt.text.isEmpty { prompt.text = images.compactMap(\.placeholder).joined(separator: " ") }
                    b.prompt(prompt, at: at, opens: false, images: images)
                case "AgentMessage":
                    b.reply(CodexRollout.contentText(item["content"]), at: at, messageID: nil)
                case "FileChange":
                    guard case .object(let changes)? = item["changes"], !changes.isEmpty else {
                        b.step(Step(kind: .edit, text: ""), at: at, edited: [])
                        continue
                    }
                    for path in changes.keys.sorted() {
                        let (added, removed) = codexCounts(changes[path])
                        b.step(Step(kind: .edit, text: shortPath(path), added: added, removed: removed), at: at, edited: [path])
                    }
                case "CommandExecution":
                    b.step(Step(kind: .command, text: short(codexCommand(item))), at: at, edited: [])
                case "ImageView":
                    b.step(Step(kind: .read, text: shortPath(item["path"]?.string ?? "")), at: at, edited: [])
                case "McpToolCall":
                    let parts = [item["server"]?.string, item["tool"]?.string].compactMap { $0 }.filter { !$0.isEmpty }
                    b.step(Step(kind: .other, text: short(parts.joined(separator: " "))), at: at, edited: [])
                case "Extension":
                    guard let path = item["savedPath"]?.string, !path.isEmpty else { continue }
                    b.step(Step(kind: .other, text: shortPath(path)), at: at, edited: [])
                default: break
                }
            default:
                if let found = source?.images(line, at: i) { pasted = found }
                b.seen(at)
            }
        }
    }

    /// `user.message` starts a turn; steps are `tool.execution_start` events.
    private static func copilot(_ lines: [JSONValue], into b: inout Builder) {
        for line in lines {
            let at = Transcript.timestamp(line)
            let data = line["data"]
            switch line["type"]?.string {
            case "user.message":
                b.prompt(promptText(data?["content"]?.string ?? ""), at: at)
            case "assistant.message":
                b.seen(at)
                b.reply(data?["content"]?.string ?? "", at: at, messageID: nil)
            case "tool.execution_start":
                b.seen(at)
                let name = data?["toolName"]?.string ?? ""
                let args = data?["arguments"]
                if name == "apply_patch" {
                    let patch = CopilotEvents.patchCounts(args?.string ?? "")
                    if patch.isEmpty { b.step(Step(kind: .edit, text: ""), at: at, edited: []) }
                    for file in patch {
                        b.step(Step(kind: .edit, text: shortPath(file.path), added: file.added, removed: file.removed),
                               at: at, edited: [file.path])
                    }
                    continue
                }
                guard let step = genericStep(name, args, title: data?["toolTitle"]?.string) else { continue }
                let edited = step.kind == .edit ? (args?["path"]?.string).map { [$0] } ?? [] : []
                b.step(step, at: at, edited: edited)
            default:
                b.seen(at)
            }
        }
    }

    /// `user` starts a turn and `stop` ends it; `ts` is in ms. A turn Coral started itself has no `user` line.
    private static func openCode(_ lines: [JSONValue], into b: inout Builder) {
        for line in lines {
            let at = OpenCodeTranscript.timestamp(line)
            switch line["type"]?.string {
            case "user":
                b.prompt(promptText(line["text"]?.string ?? ""), at: at)
            case "assistant":
                b.ensureTurn(at: at)
                b.seen(at)
                b.reply(line["text"]?.string ?? "", at: at, messageID: nil)
                if case .number(let c)? = line["cost"], c > 0 { b.addCost(c) }
            case "tool":
                let tool = line["tool"]?.string ?? ""
                let title = line["title"]?.string ?? ""
                guard let kind = stepKind(tool) else { continue }
                b.ensureTurn(at: at)
                b.seen(at)
                let files = line["files"]?.array?.compactMap(\.string).filter { !$0.isEmpty } ?? []
                let target = kind == .read || kind == .edit ? shortPath(title) : short(title)
                b.step(Step(kind: kind, text: target.isEmpty ? short(tool) : target), at: at,
                       edited: kind == .edit ? files : [])
            case "stop":
                b.seen(at)
                b.closeTurn(marked: true)
            default: break
            }
        }
    }

    /// A prompt starts a turn and `turn_completed` ends it, with its time, cost and tokens. Steps and replies
    /// as `GrokTranscript.items` merges them.
    private static func grok(_ lines: [JSONValue], into b: inout Builder) {
        for item in GrokTranscript.items(lines) {
            let at = item.at
            switch item.event {
            case .prompt(let text):
                b.prompt(promptText(text), at: at)
            case .reply(let text):
                b.ensureTurn(at: at)
                b.seen(at)
                b.reply(text, at: at, messageID: nil)
            case .step(let call):
                guard let d = GrokTranscript.describe(call) else { continue }
                b.ensureTurn(at: at)
                b.seen(at)
                b.step(d.step, at: at, edited: d.edited)
            case .end(let end):
                b.seen(at)
                if let cost = end.costUSD { b.addCost(cost) }
                if let tokens = end.tokens { b.addTokens(tokens) }
                b.closeTurn(duration: end.duration, marked: true)
            }
        }
    }

    /// A prompt starts a turn and runs to the next one (agy writes no turn end); a cancelled step closes it early.
    private static func antigravity(_ lines: [JSONValue], into b: inout Builder) {
        for item in AntigravityTranscript.items(lines) {
            let at = item.at
            if let tokens = item.tokens {
                b.ensureTurn(at: at)
                b.addTokens(tokens)
            }
            switch item.event {
            case .prompt(let text):
                b.prompt(promptText(text), at: at)
            case .reply(let text):
                b.ensureTurn(at: at)
                b.seen(at)
                if !text.isEmpty { b.reply(text, at: at, messageID: nil) }
            case .step(let call):
                guard let d = AntigravityTranscript.describe(call) else { continue }
                b.ensureTurn(at: at)
                b.seen(at)
                b.step(d.step, at: at, edited: d.edited)
            case .cancelled:
                b.seen(at)
                b.closeTurn(failure: ConversationReader.interrupted, marked: true)
            }
        }
    }

    /// pi: a prompt starts a turn; an assistant message that didn't stop to use a tool ends it (Esc: interrupted,
    /// a failed request: its error).
    private static func pi(_ lines: [JSONValue], into b: inout Builder) {
        for item in PiTranscript.items(lines) {
            let at = item.at
            if item.tokens != nil || item.costUSD != nil {
                b.ensureTurn(at: at)
                if let tokens = item.tokens { b.addTokens(tokens) }
                if let cost = item.costUSD { b.addCost(cost) }
            }
            switch item.event {
            case .prompt(let text):
                b.prompt(promptText(text), at: at)
            case .reply(let text):
                b.ensureTurn(at: at)
                b.seen(at)
                if !text.isEmpty { b.reply(text, at: at, messageID: nil) }
            case .step(let call):
                guard let d = PiTranscript.describe(call) else { continue }
                b.ensureTurn(at: at)
                b.seen(at)
                b.step(d.step, at: at, edited: d.edited)
            case .end(let stop):
                b.seen(at)
                switch stop {
                case "aborted": b.closeTurn(failure: ConversationReader.interrupted, marked: true)
                case "error": b.closeTurn(failure: "pi stopped with an error", marked: true)
                default: b.closeTurn(marked: true)
                }
            }
        }
    }

    // MARK: Steps

    /// The step kind for a tool name; nil for tools that aren't steps (the plan, questions, Copilot's intent).
    public static func stepKind(_ tool: String) -> Step.Kind? {
        switch tool {
        case "TodoWrite", "todowrite", "todoread", "AskUserQuestion", "ask_user", "question", "report_intent", "skill":
            return nil
        case "Read", "view", "read": return .read
        case "Edit", "MultiEdit", "Write", "NotebookEdit", "apply_patch", "edit", "write", "create": return .edit
        case "Bash", "bash", "shell", "exec_command", "local_shell": return .command
        case "Grep", "Glob", "grep", "glob", "search", "rg": return .search
        case "WebFetch", "WebSearch", "webfetch", "web_fetch", "websearch": return .web
        case "Task", "Agent", "task", "subagent": return .agent
        default: return .other
        }
    }

    private static func claudeStep(_ name: String, _ input: JSONValue) -> Step? {
        guard let kind = stepKind(name) else { return nil }
        func str(_ key: String) -> String { input[key]?.string ?? "" }
        let text: String
        switch name {
        case "Read", "Edit", "MultiEdit", "Write": text = shortPath(str("file_path"))
        case "NotebookEdit": text = shortPath(str("notebook_path"))
        case "Bash": text = short(str("command"))
        case "Grep", "Glob": text = short(str("pattern"))
        case "WebFetch": text = host(str("url"))
        case "WebSearch": text = short(str("query"))
        case "Task", "Agent": text = short(str("description"))
        default:
            // MCP tools are named mcp__<server>__<tool>.
            let parts = name.components(separatedBy: "__")
            text = parts.count >= 3 && parts[0] == "mcp"
                ? short(parts[1] + " " + parts[2...].joined(separator: "__")) : short(name)
        }
        var step = Step(kind: kind, text: text)
        switch name {
        case "Edit":
            (step.added, step.removed) = editCounts(input["old_string"]?.string, input["new_string"]?.string)
        case "MultiEdit":
            if let edits = input["edits"]?.array {
                var added = 0, removed = 0, complete = true
                for e in edits {
                    let c = editCounts(e["old_string"]?.string, e["new_string"]?.string)
                    guard let a = c.added, let r = c.removed else { complete = false; break }
                    added += a; removed += r
                }
                if complete { (step.added, step.removed) = (added, removed) }
            }
        case "Write":
            step.added = input["content"]?.string.map(lineCount)
        default: break
        }
        return step
    }

    /// Lines in a text block: 0 when empty; a final newline doesn't start a line.
    public static func lineCount(_ s: String) -> Int {
        if s.isEmpty { return 0 }
        let newlines = s.utf8.reduce(0) { $1 == 10 ? $0 + 1 : $0 }
        return s.utf8.last == 10 ? newlines : newlines + 1
    }

    /// (+added, −removed) lines of a unified diff: lines starting "+" or "-", not "+++" / "---" headers.
    public static func diffCounts(_ diff: String) -> (added: Int, removed: Int) {
        var added = 0, removed = 0
        for row in diff.split(whereSeparator: \.isNewline) {
            if row.hasPrefix("+++") || row.hasPrefix("---") { continue }
            if row.hasPrefix("+") { added += 1 } else if row.hasPrefix("-") { removed += 1 }
        }
        return (added, removed)
    }

    /// Counts for replacing `old` with `new`; nil when either is missing.
    private static func editCounts(_ old: String?, _ new: String?) -> (added: Int?, removed: Int?) {
        guard let old, let new else { return (nil, nil) }
        return (lineCount(new), lineCount(old))
    }

    /// Counts for one Codex `FileChange` entry: a unified diff, or the content of an add / delete.
    /// Reads the flat `{"type":…}` shape and the wrapped `{"update":{…}}` shape.
    private static func codexCounts(_ change: JSONValue?) -> (added: Int?, removed: Int?) {
        guard case .object(let fields)? = change else { return (nil, nil) }
        var kind = change?["type"]?.string
        var body = change
        if kind == nil, let key = ["add", "update", "delete"].first(where: { fields[$0] != nil }) {
            kind = key
            body = fields[key]
        }
        if let diff = body?["unified_diff"]?.string ?? body?["diff"]?.string {
            let c = diffCounts(diff)
            return (c.added, c.removed)
        }
        guard let content = body?["content"]?.string else { return (nil, nil) }
        switch kind {
        case "add": return (lineCount(content), 0)
        case "delete": return (0, lineCount(content))
        default: return (nil, nil)
        }
    }

    /// The absolute path a Claude Code edit tool writes, as `TurnSummaryReader` counts it.
    private static func claudeEdited(_ tool: String?, _ input: JSONValue) -> [String] {
        let path: String?
        switch tool {
        case "Edit", "MultiEdit", "Write": path = input["file_path"]?.string
        case "NotebookEdit": path = input["notebook_path"]?.string
        default: path = nil
        }
        return path.map { $0.isEmpty ? [] : [$0] } ?? []
    }

    /// A Copilot tool call from its arguments (or its title).
    private static func genericStep(_ name: String, _ args: JSONValue?, title: String?) -> Step? {
        guard let kind = stepKind(name) else { return nil }
        func str(_ key: String) -> String? {
            guard let s = args?[key]?.string, !TranscriptTail.firstLine(s).isEmpty else { return nil }
            return s
        }
        let text: String
        switch kind {
        case .read, .edit: text = shortPath(str("path") ?? str("file_path") ?? "")
        case .command: text = short(str("command") ?? str("description") ?? "")
        case .search: text = short(str("pattern") ?? str("query") ?? "")
        case .web: text = str("url").map(host) ?? short(str("query") ?? "")
        case .agent: text = short(str("description") ?? str("prompt") ?? "")
        case .other: text = short(title.flatMap { $0.isEmpty ? nil : $0 } ?? name)
        }
        var step = Step(kind: kind, text: text)
        if kind == .edit {
            let c = editCounts(args?["old_str"]?.string ?? args?["oldString"]?.string,
                               args?["new_str"]?.string ?? args?["newString"]?.string)
            (step.added, step.removed) = c
        }
        return step
    }

    /// The command a Codex `CommandExecution` ran, as `CodexRollout` shows it.
    private static func codexCommand(_ item: JSONValue) -> String {
        if let cmd = item["parsed_cmd"]?.array?.compactMap({ $0["cmd"]?.string })
            .first(where: { !TranscriptTail.firstLine($0).isEmpty }) {
            return cmd
        }
        switch item["command"] {
        case .string(let s)?: return s
        case .array(let a)?: return a.last?.string ?? ""
        default: return ""
        }
    }

    /// The first non-empty line, whitespace collapsed, at most `stepTextMax` characters with "…".
    public static func short(_ s: String) -> String {
        let text = Transcript.collapse(TranscriptTail.firstLine(s))
        guard text.count > stepTextMax else { return text }
        return String(text.prefix(stepTextMax - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// The last two path components: "Agents/AgentDetector.swift".
    static func shortPath(_ path: String) -> String {
        var p = TranscriptTail.firstLine(path).trimmingCharacters(in: .whitespaces)
        if p.hasPrefix("file://") { p = String(p.dropFirst(7)) }
        p = p.removingPercentEncoding ?? p
        return short(p.split(separator: "/").suffix(2).joined(separator: "/"))
    }

    private static func host(_ url: String) -> String {
        URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines))?.host ?? short(url)
    }

    /// "Explored 8 files · ran 1 command": reads and searches (unique targets), edited files (unique),
    /// commands, pages, subagents and other tools, in that order.
    public static func summary(_ steps: [Step]) -> String {
        func unique(_ kinds: Set<Step.Kind>) -> Int {
            var seen = Set<String>()
            var n = 0
            for s in steps where kinds.contains(s.kind) {
                if s.text.isEmpty || seen.insert(s.kind.rawValue + "|" + s.text).inserted { n += 1 }
            }
            return n
        }
        func count(_ kind: Step.Kind) -> Int { steps.filter { $0.kind == kind }.count }
        func part(_ n: Int, _ verb: String, _ one: String, _ many: String) -> String? {
            n > 0 ? "\(verb) \(n) \(n == 1 ? one : many)" : nil
        }
        let parts = [
            part(unique([.read, .search]), "explored", "file", "files"),
            part(unique([.edit]), "edited", "file", "files"),
            part(count(.command), "ran", "command", "commands"),
            part(count(.web), "fetched", "page", "pages"),
            part(count(.agent), "ran", "subagent", "subagents"),
            part(count(.other), "used", "tool", "tools"),
        ].compactMap { $0 }
        let text = parts.joined(separator: " · ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// What a working agent is doing now: the newest entry's last step, in Peek's wording but ongoing
    /// ("Reading AgentDetector.swift", "Running npm test"). Nil when the newest entry isn't steps.
    public static func nowLine(_ entries: [Entry]) -> String? {
        guard let last = entries.last, last.kind == .steps, let step = last.steps.last else { return nil }
        let name = step.text.split(separator: "/").last.map(String.init) ?? ""
        let t = step.text
        let line: String
        switch step.kind {
        case .read: line = name.isEmpty ? "Reading a file" : "Reading " + name
        case .edit: line = name.isEmpty ? "Editing a file" : "Editing " + name
        case .command: line = t.isEmpty ? "Running a command" : "Running " + t
        case .search: line = t.isEmpty ? "Searching the code" : "Searching for \"\(t)\""
        case .web: line = t.isEmpty ? "Fetching a page" : "Fetching " + t
        case .agent: line = t.isEmpty ? "Running a subagent" : "Running a subagent: " + t
        case .other: line = t.isEmpty ? "Using a tool" : "Using " + t
        }
        return TranscriptTail.clean(line)
    }

    // MARK: Prompts

    /// Leads Coral puts before a phone's message (typed, framed, the inbox, a phone-started agent).
    static let phoneLeads = [PromptLeads.inbox]
    /// Leads Coral puts before notes (island, Peek, voice) it passes on as a hook reply or prompt, and before the
    /// Watchdog's nudges.
    static let coralLeads = [PromptLeads.note, PromptLeads.notePrompt, PromptLeads.watchdog]

    /// The prompt as the user wrote it, and where. A Coral lead (and any wrapper before it, like a `Stop`
    /// hook's "Stop hook feedback:") is cut off; its place in the text says the origin.
    public static func promptText(_ raw: String) -> (text: String, origin: Entry.Origin) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let (range, origin) = lead(trimmed) else { return (trimmed, .mac) }
        let prefix = trimmed[..<range.lowerBound]
        var text = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        // Claude Code ends an inbox message with its own note about where it came from.
        if let footer = text.range(of: inboxFooter) {
            let tail = text[footer.lowerBound...]
            text = String(text[..<footer.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            // A wrapper's closing tag after the note stays, for the wrapper check below.
            if let close = tail.range(of: "</", options: .backwards), tail.hasSuffix(">") { text += tail[close.lowerBound...] }
        }
        // A wrapper tag around the lead and the message ("<x …>lead\n\ntext</x>") goes too.
        if let open = prefix.range(of: "<", options: .backwards), text.hasSuffix(">"),
           let close = text.range(of: "</", options: .backwards) {
            let name = prefix[open.upperBound...].prefix { !$0.isWhitespace && $0 != ">" }
            if !name.isEmpty, text[close.upperBound...] == name + ">" {
                text = String(text[..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return (text, origin)
    }

    /// How Claude Code's note after a cross-session inbox message starts.
    public static let inboxFooter = "This came from another Claude session"

    /// The earliest Coral lead starting in the text's first 400 characters.
    private static func lead(_ text: String) -> (Range<String.Index>, Entry.Origin)? {
        var best: (Range<String.Index>, Entry.Origin)?
        for (leads, origin) in [(phoneLeads, Entry.Origin.phone), (coralLeads, .coral)] {
            for l in leads {
                guard let r = text.range(of: l), text.distance(from: text.startIndex, to: r.lowerBound) <= 400
                else { continue }
                if best.map({ r.lowerBound < $0.0.lowerBound }) ?? true { best = (r, origin) }
            }
        }
        return best
    }

    /// "/review the diff": a slash command's name and its `<command-args>`.
    private static func command(_ name: String, _ raw: String) -> String {
        guard let open = raw.range(of: "<command-args>"),
              let close = raw.range(of: "</command-args>", range: open.upperBound..<raw.endIndex) else { return name }
        let args = raw[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return args.isEmpty ? name : name + " " + args
    }

    // MARK: IDs

    /// FNV-1a 32-bit of the UTF-8 bytes, as 8 lowercase hex digits.
    public static func fnv1a(_ s: String) -> String {
        var hash: UInt32 = 0x811c_9dc5
        for byte in s.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 0x0100_0193
        }
        return String(format: "%08x", hash)
    }

    /// "<kind>-<at in ms or 0>-<fnv1a of the first 200 characters of seed>".
    static func id(kind: Entry.Kind, at: Date?, seed: String) -> String {
        let ms = at.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) } ?? 0
        return "\(kind.rawValue)-\(ms)-\(fnv1a(String(seed.prefix(200))))"
    }
}

// MARK: - Builder

/// Collects entries and the open turn while a format's lines are walked.
private struct Builder {
    struct Draft {
        var kind: ConversationEntry.Kind
        var at: Date?
        /// What the id hashes: a reply's first block, a steps entry's first step, so a growing entry keeps its id.
        var seed: String
        var text = ""
        var origin: ConversationEntry.Origin?
        var steps: [ConversationEntry.Step] = []
        var duration: TimeInterval?
        var filesChanged: Int?
        var costUSD: Double?
        var tokens: Int?
        var messageID: String?
        var images: [ConversationImage] = []
    }

    struct Turn {
        var start: Date?
        var last: Date?
        var files: [String] = []
        var hasContent = false
        var hasReply = false
        /// Claude Code usage per API message id (as `TurnSummaryReader` counts it).
        var usages: [String: (model: String?, usage: JSONValue)] = [:]
        var anonymous = 0
        /// OpenCode's `assistant.cost` (Grok's `turn_completed` cost), summed.
        var cost = 0.0
        /// Codex's `token_count` (Grok's `turn_completed`) fresh tokens, summed; nil when none came.
        var tokens: Int?
    }

    var drafts: [Draft] = []
    var turn: Turn?
    /// OpenCode: a turn that ends without its `stop` and without a reply stopped on an error.
    var noReplyFails = false

    mutating func seen(_ at: Date?) {
        if let at, turn != nil { turn?.last = at }
    }

    mutating func openTurn(at: Date?) {
        closeTurn()
        turn = Turn(start: at, last: at)
    }

    mutating func ensureTurn(at: Date?) {
        if turn == nil { turn = Turn(start: at, last: at) }
    }

    /// `opens`: the prompt starts a new turn (Codex's start with `task_started` instead).
    mutating func prompt(_ p: (text: String, origin: ConversationEntry.Origin), at: Date?, opens: Bool = true,
                         images: [ConversationImage] = []) {
        guard !p.text.isEmpty else { return }
        if opens { openTurn(at: at) } else { seen(at) }
        drafts.append(Draft(kind: .prompt, at: at, seed: p.text, text: p.text, origin: p.origin, images: images))
    }

    /// Consecutive text blocks of one message (same non-nil id) make one reply.
    mutating func reply(_ raw: String, at: Date?, messageID: String?) {
        guard !Transcript.collapse(raw).isEmpty else { return }
        turn?.hasContent = true
        turn?.hasReply = true
        if let messageID, let i = drafts.indices.last, drafts[i].kind == .reply, drafts[i].messageID == messageID {
            drafts[i].text += "\n\n" + raw
            return
        }
        drafts.append(Draft(kind: .reply, at: at, seed: raw, text: raw, messageID: messageID))
    }

    /// Consecutive steps make one entry.
    mutating func step(_ step: ConversationEntry.Step, at: Date?, edited: [String]) {
        var step = step
        if step.kind == .edit, edited.count == 1 { step.path = edited[0] }
        turn?.hasContent = true
        for path in edited where !(turn?.files.contains(path) ?? true) { turn?.files.append(path) }
        if let i = drafts.indices.last, drafts[i].kind == .steps {
            drafts[i].steps.append(step)
            return
        }
        drafts.append(Draft(kind: .steps, at: at, seed: step.kind.rawValue + ":" + step.text, steps: [step]))
    }

    mutating func usage(model: String?, _ usage: JSONValue, id: String?) {
        guard turn != nil else { return }
        let key: String
        if let id { key = id } else { turn!.anonymous += 1; key = "#\(turn!.anonymous)" }
        turn!.usages[key] = (model, usage)
    }

    mutating func addCost(_ c: Double) { turn?.cost += c }

    mutating func addTokens(_ n: Int) {
        guard turn != nil else { return }
        turn!.tokens = (turn!.tokens ?? 0) + n
    }

    /// Ends the open turn: a turn end, or a failure (`failure`, or an OpenCode turn without its `stop` and
    /// without a reply). `marked`: the format's own end-of-turn line. A turn with nothing after its prompt
    /// gets no turn end.
    mutating func closeTurn(duration: TimeInterval? = nil, failure: String? = nil, marked: Bool = false) {
        guard let t = turn else { return }
        turn = nil
        if let failed = failure ?? (noReplyFails && !marked && !t.hasReply ? ConversationReader.noReply : nil) {
            drafts.append(Draft(kind: .failure, at: t.last, seed: failed, text: failed))
            return
        }
        guard t.hasContent || marked else { return }
        var d = Draft(kind: .turnEnd, at: t.last, seed: "")
        d.duration = duration ?? t.start.flatMap { start in t.last.map { max(0, $0.timeIntervalSince(start)) } }
        d.filesChanged = t.files.count
        d.costUSD = t.cost > 0 ? t.cost : TurnSummaryReader.cost(Array(t.usages.values))
        d.tokens = t.tokens ?? TurnSummaryReader.tokens(Array(t.usages.values))
        drafts.append(d)
    }

    /// The newest turn ends unless the agent still works on it; a known failure replaces its end.
    mutating func finish(working: Bool, failure: String?) {
        guard !working else { return }
        if turn != nil {
            closeTurn(failure: failure)
        } else if let failure, let i = drafts.indices.last, drafts[i].kind == .turnEnd {
            drafts[i] = Draft(kind: .failure, at: drafts[i].at, seed: failure, text: failure)
        }
    }

    /// The finished entries with their ids; duplicates get "-2", "-3", ….
    func entries() -> [ConversationEntry] {
        var counts: [String: Int] = [:]
        return drafts.map { d in
            let base = ConversationReader.id(kind: d.kind, at: d.at, seed: d.seed)
            counts[base, default: 0] += 1
            let n = counts[base]!
            let text: String
            switch d.kind {
            case .reply: text = TurnSummaryReader.message(d.text)
            case .steps: text = ConversationReader.summary(d.steps)
            default: text = d.text
            }
            return ConversationEntry(id: n == 1 ? base : base + "-\(n)", kind: d.kind, at: d.at, text: text,
                                     origin: d.origin, steps: d.steps, duration: d.duration,
                                     filesChanged: d.filesChanged, costUSD: d.costUSD, tokens: d.tokens,
                                     images: d.images)
        }
    }
}
