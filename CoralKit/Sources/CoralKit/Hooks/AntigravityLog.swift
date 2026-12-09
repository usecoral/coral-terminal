import Foundation

/// Antigravity CLI's own log (`~/.gemini/antigravity-cli/log/cli-<time>.log`, one per process), where its permission
/// prompts and Esc show up with no hook. Shared by Coral for the notch (`AntigravityPrompts`) and Coral Terminal.
/// See terminal/docs/antigravity.md.
public enum AntigravityLog {
    /// One line of agy's log that Coral acts on.
    public enum LogEvent: Equatable {
        /// A message went to this conversation: later lines in the file are about it.
        case conversation(String)
        case surfaced(tool: String, step: Int)
        case resolved(conversation: String, step: Int, approved: Bool)
        case cancelled(conversation: String)
    }

    /// The conversations the file's messages went to, from its last 256 KB, newest last.
    public static func conversations(_ path: String, size: UInt64) -> [String] {
        guard let handle = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? handle.close() }
        let start = size > 256 << 10 ? size - (256 << 10) : 0
        guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.read(upToCount: Int(size - start)) else { return [] }
        var ids: [String] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            if case .conversation(let id)? = parse(String(line)) { ids.removeAll { $0 == id }; ids.append(id) }
        }
        return Array(ids.suffix(16))
    }

    /// The event in one log line, or nil. Each pattern is anchored to glog's prefix and the source file that writes
    /// it (`I1208 12:18:20.737077    1806 tool_confirmation_manager.go:274] …`), so text the user typed, which agy
    /// also logs (`HandleUserInput called with text: …`), never reads as one.
    public static func parse(_ line: String) -> LogEvent? {
        guard line.count < 4096, let match = patterns.lazy.compactMap({ p in
            p.regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)).map { (p.kind, $0) }
        }).first else { return nil }
        let (kind, m) = match
        func group(_ i: Int) -> String? {
            Range(m.range(at: i), in: line).map { String(line[$0]) }
        }
        switch kind {
        case .surfaced:
            guard let tool = group(1), let step = group(2).flatMap(Int.init) else { return nil }
            return .surfaced(tool: tool, step: step)
        case .resolved:
            guard let id = group(1), let step = group(2).flatMap(Int.init) else { return nil }
            return .resolved(conversation: id.lowercased(), step: step, approved: group(3) == "true")
        case .cancelled:
            return group(1).map { .cancelled(conversation: $0.lowercased()) }
        case .conversation:
            return group(1).map { .conversation($0.lowercased()) }
        }
    }

    private enum PatternKind { case surfaced, resolved, cancelled, conversation }

    private static let patterns: [(kind: PatternKind, regex: NSRegularExpression)] = {
        let prefix = #"^[IWE]\d{4} [\d:.]+ +\d+ "#
        let uuid = #"([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})"#
        let list: [(PatternKind, String)] = [
            (.surfaced, prefix + #"tool_confirmation_manager\.go:\d+\] Surfacing tool confirmation: "([^"]{1,64})" at step (\d+)\s*$"#),
            (.resolved, prefix + #"input_loop\.go:\d+\] Responding to tool confirmation: convID="# + uuid
                + #", stepIdx=(\d+), approved=(true|false)\b"#),
            (.cancelled, prefix + #"server\.go:\d+\] Cancelling conversation "# + uuid + #"\b"#),
            (.conversation, prefix + #"(?:server|conversation_manager)\.go:\d+\] (?:Sending|Forwarding) user message to conversation "#
                + uuid + #"\b"#),
        ]
        return list.map { ($0.0, try! NSRegularExpression(pattern: $0.1)) }
    }()

    /// Follows agy's log folder: what every `cli-*.log` changed in the last `recent` gained since the last `read`, as
    /// events with the conversations the file's process runs (newest last). The folder is listed every `rescanEvery`
    /// reads; in between only those files are looked at. Lines already in a file when it's first seen only name its
    /// conversations, and a backlog over `maxChunk` is skipped (its prompts are long gone). Shared by both Coral apps.
    public final class Tail {
        public struct Event: Equatable {
            public var event: LogEvent
            public var conversations: [String]

            public init(event: LogEvent, conversations: [String]) {
                self.event = event
                self.conversations = conversations
            }
        }

        public let folder: URL
        public let rescanEvery: Int
        public let maxChunk: Int
        public let recent: TimeInterval
        private var files: [String] = []
        private var reads = 0
        private var tails: [String: (offset: UInt64, partial: Data, conversations: [String])] = [:]

        public init(folder: URL, rescanEvery: Int = 10, maxChunk: Int = 1 << 20, recent: TimeInterval = 12 * 60 * 60) {
            self.folder = folder
            self.rescanEvery = rescanEvery
            self.maxChunk = maxChunk
            self.recent = recent
        }

        /// Forgets every file (the next read starts over at each file's end).
        public func reset() {
            files = []
            tails = [:]
            reads = 0
        }

        public func read(now: Date = Date()) -> [Event] {
            let fm = FileManager.default
            if reads % rescanEvery == 0 || files.isEmpty {
                let cutoff = now.addingTimeInterval(-recent)
                files = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? [])
                    .filter { $0.hasPrefix("cli-") && $0.hasSuffix(".log") }
                    .map { folder.appendingPathComponent($0).path }
                    .filter { ((try? fm.attributesOfItem(atPath: $0))?[.modificationDate] as? Date ?? .distantPast) > cutoff }
                tails = tails.filter { files.contains($0.key) }
            }
            reads += 1
            var out: [Event] = []
            for path in files {
                guard let attrs = try? fm.attributesOfItem(atPath: path) else { continue }
                let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
                // New, truncated or replaced, or too far behind: start at its end.
                guard var tail = tails[path], size >= tail.offset, size - tail.offset <= UInt64(maxChunk) else {
                    tails[path] = (size, Data(), AntigravityLog.conversations(path, size: size))
                    continue
                }
                guard size > tail.offset, let file = FileHandle(forReadingAtPath: path) else { continue }
                defer { try? file.close() }
                guard (try? file.seek(toOffset: tail.offset)) != nil,
                      let chunk = try? file.read(upToCount: Int(size - tail.offset)) else { continue }
                tail.offset += UInt64(chunk.count)
                let buffer = tail.partial + chunk
                var start = buffer.startIndex
                while let nl = buffer[start...].firstIndex(of: UInt8(ascii: "\n")) {
                    let line = String(decoding: buffer[start..<nl], as: UTF8.self)
                    start = buffer.index(after: nl)
                    guard let event = AntigravityLog.parse(line) else { continue }
                    if case .conversation(let id) = event {
                        tail.conversations.removeAll { $0 == id }
                        tail.conversations.append(id)
                        if tail.conversations.count > 16 { tail.conversations.removeFirst() }
                        continue
                    }
                    out.append(Event(event: event, conversations: tail.conversations))
                }
                let rest = buffer[start...]
                tail.partial = rest.count > 64 << 10 ? Data() : Data(rest)
                tails[path] = tail
            }
            return out
        }
    }

    /// agy's "No" option: last of four for a command, second of two for a file.
    public static func denyOption(tool: String) -> Int {
        tool == "Bash" ? 4 : 2
    }
}
