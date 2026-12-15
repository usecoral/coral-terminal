import Foundation
// The tests compile this file in next to TerminalKit's sources, which they then have without an import.
#if !TERMINALKIT_COMPILED_IN
import TerminalKit
#endif

/// Pure: a chat message typed into an agent's terminal (`Message.agentType`, v5). The host writes it only while the
/// session's foreground process is that agent and no other input waits, as one bracketed paste and a Return. An agent
/// that exits in the instant after the write leaves it to whatever reads the terminal next.
enum AgentTyping {
    static let maxBytes = 256 * 1024

    /// The text as a paste can carry it: "\r\n" and "\r" become "\n"; every other C0 control but "\n" and "\t", DEL
    /// and the C1 controls go, so nothing in it can end the bracketed paste early or reach the terminal as a key. The
    /// person's own words keep everything else (a Persian joiner, an emoji's selector). `strict` (a mod's send, I3):
    /// every character that draws nothing (`isHidden`) goes too, so nothing reaches the agent that the person can't see.
    static func sanitize(_ text: String, strict: Bool = false) -> String {
        let unified = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var out = String.UnicodeScalarView()
        for s in unified.unicodeScalars {
            let v = s.value
            if v == 0x0A || v == 0x09 { out.append(s); continue }
            if v < 0x20 || v == 0x7F || (0x80...0x9F).contains(v) { continue }
            if strict, isHidden(s) { continue }
            out.append(s)
        }
        return String(out)
    }

    /// A scalar that draws nothing or changes how the text around it reads: format characters (zero-width, bidi
    /// controls, tag characters), default-ignorable code points (the combining grapheme joiner, Mongolian free
    /// variation selectors, Khmer inherent vowels), private use, unassigned, variation selectors, and the fillers and
    /// blanks that look like nothing. The app's `AgentSendText.isHidden` is the same rule; a test keeps them equal.
    static func isHidden(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0xFE00...0xFE0F, 0xE0100...0xE01EF, 0xE0000...0xE007F, 0x3164, 0x2800, 0x115F, 0x1160, 0xFFA0:
            return true
        default:
            break
        }
        if s.properties.isDefaultIgnorableCodePoint { return true }
        switch s.properties.generalCategory {
        case .format, .privateUse, .unassigned, .surrogate: return true
        default: return false
        }
    }

    /// A bracketed paste of `sanitized`, then Return: one message, its new lines kept (Claude Code and Codex both
    /// turn bracketed paste on).
    static func bytes(_ sanitized: String) -> [UInt8] {
        Array("\u{1B}[200~".utf8) + Array(sanitized.utf8) + Array("\u{1B}[201~".utf8) + [0x0D]
    }

    static func faceAgent(_ agent: HookAgent) -> FaceAgent? {
        switch agent {
        case .claudeCode: .claude
        case .codex: .codex
        case .openCode: .opencode
        case .copilot: .copilot
        case .antigravity: .antigravity
        case .pi: .pi
        case .other: nil
        }
    }

    /// What the host does with a request, before any write: the outcome to answer with, or `typed` with the bytes to
    /// write. `live`: the session exists and isn't ending. `pendingInput`: the window's own input still waits to reach
    /// the terminal; it may be what ends the agent (`/exit` and its Return), and the shell would then read this message
    /// after it, so the answer is `busy` until it is written. `foreground`: the agent its foreground process is, nil
    /// when the kernel can't say. Text is checked before the agent, so an empty message never costs a process lookup.
    /// `pasteMode`: whether the session's program has bracketed paste (mode 2004) on, from the host's own screen model;
    /// nil when it can't say. A mod's send (`strict`) is written only while it is on, so its new lines stay inside one
    /// message and never reach a program that reads each line as a Return: `busy` otherwise, and the app tries again at
    /// the agent's next stop. The person's own words keep today's path.
    static func decide(text: String, agent: HookAgent, strict: Bool = false, live: Bool, pendingInput: Bool,
                       pasteMode: () -> Bool? = { nil },
                       foreground: () -> FaceAgent?) -> (outcome: AgentTypeOutcome, bytes: [UInt8]?) {
        guard live else { return (.noSession, nil) }
        let sanitized = sanitize(text, strict: strict)
        guard !sanitized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return (.empty, nil) }
        guard sanitized.utf8.count <= maxBytes else { return (.tooLong, nil) }
        guard !pendingInput else { return (.busy, nil) }
        if strict, pasteMode() != true { return (.busy, nil) }
        guard let wanted = faceAgent(agent), let running = foreground(), running == wanted else { return (.notRunning, nil) }
        return (.typed, bytes(sanitized))
    }
}
