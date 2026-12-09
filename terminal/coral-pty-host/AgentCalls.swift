import CryptoKit
import Darwin
import Foundation

/// How the host tells that an agent went on without our answer (T0.12 step 2b), the way Coral.app's Inbox does
/// (`app/Coral/Inbox/Inbox.swift`). The hook closing isn't enough: Claude Code keeps its waiting hook running after the
/// user answers in its own dialog. A held ask is withdrawn on:
/// - `PostToolUse` or `PostToolUseFailure` for the held call (allowed in the agent's screen);
/// - the session moving on: `Stop`, `StopFailure`, `UserPromptSubmit`, `SessionEnd`, `Interrupt`, `StopCancelled`;
/// - a `tool_result` for the held call in Claude Code's transcript (denied in its screen, which fires no hook).
/// A held call is paired with its `PreToolUse` (the newest unpaired, unfinished one with the same tool and input), which
/// Claude Code always sends before it decides to ask. Payloads are Claude Code's and Codex's (`session_id`, `tool_name`,
/// `tool_input`, `tool_use_id`); Copilot's differ, and its own prompt shows only after its hook returns.
/// Known limits: an ask with no paired call (its `PreToolUse` went to Coral.app, or a hook changed the input) can't be
/// found in the transcript, so a deny in the agent's dialog ends it only when the session goes on; of two held asks with
/// the same tool and input and no ids, a `PostToolUse` may end either.
@MainActor
final class AgentCalls {
    /// `Inbox.maxCallsPerSession`.
    static let maxCallsPerSession = 32
    /// Agent sessions tracked at once, least recently heard from dropped first: an agent killed without `SessionEnd`
    /// never says it went.
    static let maxSessions = 64
    static let movedOn: Set<String> = ["Stop", "StopFailure", "UserPromptSubmit", "SessionEnd", "Interrupt", "StopCancelled"]

    private struct Call {
        let tool: String
        let input: SHA256Digest
        let id: String
    }

    /// Recent unfinished `PreToolUse` calls per agent session id, oldest first.
    private var calls: [String: [Call]] = [:]
    /// Session ids in `calls`, least recently heard from first.
    private var order: [String] = []

    func record(_ payload: [String: Any]) {
        guard let sid = payload["session_id"] as? String, let tool = payload["tool_name"] as? String,
              let id = payload["tool_use_id"] as? String else { return }
        var list = calls[sid] ?? []
        list.append(Call(tool: tool, input: Self.input(payload), id: id))
        if list.count > Self.maxCallsPerSession { list.removeFirst(list.count - Self.maxCallsPerSession) }
        calls[sid] = list
        order.removeAll { $0 == sid }
        order.append(sid)
        if order.count > Self.maxSessions { calls[order.removeFirst()] = nil }
    }

    /// A call finished (`PostToolUse`): no later ask may pair with it.
    func finished(_ payload: [String: Any]) {
        guard let sid = payload["session_id"] as? String, let id = payload["tool_use_id"] as? String else { return }
        calls[sid]?.removeAll { $0.id == id }
    }

    func drop(_ sid: String) {
        calls[sid] = nil
        order.removeAll { $0 == sid }
    }

    /// The call a held ask belongs to: its own `tool_use_id` when it has one (an auto mode block), else its paired
    /// `PreToolUse`. `taken` are the ids other held asks already have.
    func held(_ payload: [String: Any], taken: Set<String>) -> HeldCall? {
        guard let sid = payload["session_id"] as? String else { return nil }
        let tool = payload["tool_name"] as? String
        let input = Self.input(payload)
        let id = payload["tool_use_id"] as? String ?? tool.flatMap { tool in
            calls[sid]?.last { $0.tool == tool && $0.input == input && !taken.contains($0.id) }?.id
        }
        return HeldCall(session: sid, tool: tool, input: input, id: id)
    }

    /// A digest of the call's input (keys sorted), kept instead of the input: a `Write` carries a whole file.
    nonisolated static func input(_ payload: [String: Any]) -> SHA256Digest {
        let data = payload["tool_input"].flatMap {
            try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys, .fragmentsAllowed])
        } ?? Data("{}".utf8)
        return SHA256.hash(data: data)
    }
}

/// The agent's call behind one held ask.
struct HeldCall {
    let session: String
    let tool: String?
    let input: SHA256Digest
    let id: String?

    /// `Inbox.toolFinished`: the same call id when both have one, else the same tool and input.
    func finishedBy(_ payload: [String: Any]) -> Bool {
        guard payload["session_id"] as? String == session else { return false }
        if let theirs = payload["tool_use_id"] as? String, let id { return theirs == id }
        guard let tool else { return false }
        return payload["tool_name"] as? String == tool && AgentCalls.input(payload) == input
    }
}

/// New lines of a Claude Code transcript since a held ask began, read for a `tool_result` of its call. Opened only as
/// a regular file without blocking or taking a terminal (the path comes from the agent's payload), read in bounded
/// steps on the main queue, and read again from the start when the file was truncated or replaced, as Inbox does.
final class TranscriptTail {
    /// At most this much per read, so a transcript that grew a lot can't stall the host.
    static let readLimit = 4 << 20
    /// A line longer than this (a huge tool output) is skipped: its end is searched for, not kept.
    static let lineLimit = 16 << 20

    private let path: String
    private var fd: Int32
    private var file: (dev: dev_t, ino: ino_t)
    private var partial: [UInt8] = []
    private var skipping = false

    /// Starts at the transcript's end: only lines written after the ask can answer it. Nil when the path isn't a
    /// regular file this user can read.
    init?(path: String) {
        guard let (fd, st) = Self.open(path) else { return nil }
        guard lseek(fd, 0, SEEK_END) >= 0 else {
            close(fd)
            return nil
        }
        self.path = path
        self.fd = fd
        file = (st.st_dev, st.st_ino)
    }

    deinit { close(fd) }

    private static func open(_ path: String) -> (Int32, stat)? {
        let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var st = stat()
        guard fstat(fd, &st) == 0, UInt32(st.st_mode) & UInt32(S_IFMT) == UInt32(S_IFREG) else {
            close(fd)
            return nil
        }
        return (fd, st)
    }

    /// Back to the start when the path now names another file, or ours got shorter than what was read.
    private func followRewrites() {
        var st = stat()
        guard stat(path, &st) == 0 else { return }
        if st.st_dev != file.dev || st.st_ino != file.ino {
            guard let (newFD, newST) = Self.open(path) else { return }
            close(fd)
            fd = newFD
            file = (newST.st_dev, newST.st_ino)
        } else if st.st_size >= lseek(fd, 0, SEEK_CUR) {
            return
        } else {
            lseek(fd, 0, SEEK_SET)
        }
        partial = []
        skipping = false
    }

    /// Whether the lines added since the last call hold a `tool_result` for `callID`.
    func hasResult(for callID: String) -> Bool {
        followRewrites()
        var buffer = [UInt8](repeating: 0, count: 64 << 10)
        var budget = Self.readLimit
        var found = false
        while budget > 0 && !found {
            let n = read(fd, &buffer, min(buffer.count, budget))
            guard n > 0 else { break }
            budget -= n
            var start = 0
            while let nl = buffer[start..<n].firstIndex(of: 0x0A) {
                if !skipping {
                    partial += buffer[start..<nl]
                    if Self.line(partial, hasResultFor: callID) { found = true }
                }
                partial.removeAll(keepingCapacity: true)
                skipping = false
                start = nl + 1
            }
            if !skipping {
                partial += buffer[start..<n]
                if partial.count > Self.lineLimit {
                    partial = []
                    skipping = true
                }
            }
        }
        return found
    }

    /// `Inbox.toolResults(in:)`: a user message whose content holds a `tool_result` block for the call. Only a line
    /// naming the call is parsed: tool results can be megabytes.
    static func line(_ line: [UInt8], hasResultFor callID: String) -> Bool {
        let data = Data(line)
        guard line.count > 20, data.range(of: Data(callID.utf8)) != nil, data.range(of: Data("tool_result".utf8)) != nil,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = (object["message"] as? [String: Any])?["content"] as? [[String: Any]] else { return false }
        return content.contains { $0["type"] as? String == "tool_result" && $0["tool_use_id"] as? String == callID }
    }
}
