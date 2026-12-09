import CoralKit
import Foundation

/// Byte-level reading of agent transcripts (JSONL): lines found in chunks and screened on their raw bytes, so tool
/// output and images are never parsed. Shared by the app's history reading and Hand off.
public enum TranscriptLines {
    /// Longer lines are skipped unparsed (tool output, images).
    public static let maxLine = 256 << 10
    /// Prompts may be longer: a pasted screenshot rides in the prompt line. Longer lines are dropped.
    public static let maxPromptLine = 16 << 20
    public static let chunkSize = 4 << 20
    /// Codex puts every type marker in a line's first few hundred bytes.
    public static let codexHead = 1024

    /// Hand off's screen (`HandoffHistory`): the conversation plus the lines that hold tool steps. Claude: prompts
    /// and every assistant line; Codex: every completed item; other agents: every line of a sane size. Tool
    /// results never.
    public static func keepWithSteps(_ line: UnsafeRawBufferPointer, agent: AgentKind) -> Bool {
        switch agent {
        case .claudeCode:
            if line.count > maxLine { return isPrompt(line, agent: agent) }
            return contains(line, #""type":"assistant""#) || isPrompt(line, agent: agent)
        case .codex:
            if line.count > maxLine { return isPrompt(line, agent: agent) }
            return contains(line, #""type":"item_completed""#, within: codexHead)
        default:
            return line.count <= maxLine
        }
    }

    /// Claude: a user line that isn't a tool result (the marker can sit anywhere in the line). Codex: a
    /// completed UserMessage, marked in the line's head.
    public static func isPrompt(_ line: UnsafeRawBufferPointer, agent: AgentKind) -> Bool {
        if agent == .codex {
            return contains(line, #""type":"item_completed""#, within: codexHead)
                && contains(line, #""item":{"type":"UserMessage""#, within: codexHead)
        }
        return contains(line, #""type":"user""#) && !contains(line, #""tool_result""#)
    }

    public static func contains(_ line: UnsafeRawBufferPointer, _ needle: StaticString, within limit: Int = .max) -> Bool {
        guard let base = line.baseAddress else { return false }
        return memmem(base, min(line.count, limit), needle.utf8Start, needle.utf8CodeUnitCount) != nil
    }

    /// Calls `onLine` for every complete line, in chunks, never holding more than one over-long line's
    /// start in memory: a line past `maxPromptLine` is dropped unseen; `keep` applies the tighter limits.
    /// Returns the offset after the last "\n", nil on a read error.
    @discardableResult
    public static func scan(_ fh: FileHandle, onLine: (UnsafeRawBufferPointer) -> Void,
                                    stop: () -> Bool = { false }) -> UInt64? {
        var buffer = Data()
        var bufferStart: UInt64 = 0      // file offset of buffer[0]
        var end: UInt64 = 0              // offset just after the last newline
        var skipping = false             // inside an over-long line, already dropped
        do {
            while !stop(), let chunk = try fh.read(upToCount: chunkSize), !chunk.isEmpty {
                autoreleasepool {
                    let scanFrom = buffer.count
                    buffer.append(chunk)
                    var lineStart = 0
                    buffer.withUnsafeBytes { raw in
                        guard let base = raw.baseAddress else { return }
                        var i = scanFrom
                        while i < raw.count, let p = memchr(base + i, 0x0A, raw.count - i) {
                            let nl = base.distance(to: UnsafeRawPointer(p))
                            if skipping {
                                skipping = false
                            } else if nl - lineStart <= maxPromptLine {
                                onLine(UnsafeRawBufferPointer(rebasing: raw[lineStart..<nl]))
                            }
                            lineStart = nl + 1
                            i = nl + 1
                        }
                    }
                    if lineStart > 0 {
                        end = bufferStart + UInt64(lineStart)
                        buffer = Data(buffer[lineStart...])
                        bufferStart += UInt64(lineStart)
                    }
                    if skipping || buffer.count > maxPromptLine {
                        skipping = true
                        bufferStart += UInt64(buffer.count)
                        buffer = Data()
                    }
                }
            }
        } catch {
            return nil
        }
        return end
    }
}
