import Foundation

// AS1, version 16 (docs/41 §2): the agent face writes. An agent in a tab runs `coral-terminal start|send|wait|read|
// stop|list|group`; the CLI sends a `FaceAct`, the host proves which tab's main agent is calling (never from what the
// act says), answers `wait` itself and relays every other verb to the app as a `FaceActRelay`. The app's
// `FaceActAnswer` comes back to the CLI as the final `FaceActReply`. Output stays the face's own: short lines, no prose.

public enum FaceVerb: String, Codable, Sendable, CaseIterable {
    case start, send, wait, read, stop, list, group
    /// The preview's tools (T5.21, LP12), by `op` (`FacePreview`).
    case preview
    #if MISSIONS
    /// Missions' tools (MS2.1), by `op` (`FaceMission`).
    case mission
    #endif
}

/// What `coral-terminal` exits with (docs/41 §2.3).
public enum FaceExit: Int32, Codable, Sendable {
    case ok = 0, no = 1, usage = 2, noWindow = 3, limit = 4, notFromTab = 5, off = 6
}

/// The caps every act frame keeps, checked on decode: a frame past them is malformed and closes the connection.
public enum FaceActCaps {
    public static let argKeys = 16
    public static let keyBytes = 32
    /// A task or a message: what `AgentSendText` takes.
    public static let valueBytes = 32 * 1024
    public static let targets = 16
    public static let lines = 64
    public static let lineBytes = 64 * 1024
}

/// CLI to host. `targets` are face aliases ("c7"). `args` are the verb's options, all strings (keys in
/// `FaceActParse`); `tab` is `$CORAL_TERMINAL_TAB`, a hint the host checks against the tab it proves and drops.
public struct FaceAct: Codable, Sendable, Equatable {
    public var id: UUID
    public var verb: FaceVerb
    public var args: [String: String]
    public var targets: [String]

    public init(id: UUID = UUID(), verb: FaceVerb, args: [String: String] = [:], targets: [String] = []) {
        self.id = id
        self.verb = verb
        self.args = args
        self.targets = targets
    }

    public var isWellFormed: Bool {
        FaceActCaps.argsFit(args) && targets.count <= FaceActCaps.targets && targets.allSatisfy(Self.isAlias)
    }

    /// `c` and a number, as the face hands them out.
    public static func isAlias(_ word: String) -> Bool {
        guard word.utf8.count >= 2, word.utf8.count <= 12, word.hasPrefix("c") else { return false }
        let digits = word.utf8.dropFirst()
        return digits.first != UInt8(ascii: "0") && digits.allSatisfy { $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }
    }

    /// Whether the verb has as many targets as it takes. The parser keeps to this; the host checks it again, since
    /// the face is only a program at the right path.
    public var hasRightTargets: Bool {
        switch verb {
        case .start, .list, .preview: return targets.isEmpty
        case .send, .read: return targets.count == 1
        case .wait, .stop: return !targets.isEmpty
        case .group:
            switch args["op"] {
            case "rename": return targets.isEmpty
            case "add", "remove": return targets.count == 1
            case "new": return !targets.isEmpty
            default: return false
            }
        #if MISSIONS
        case .mission: return targets.isEmpty
        #endif
        }
    }
}

/// Host to app, once the caller is proven and the aliases are session ids.
public struct FaceActRelay: Codable, Sendable, Equatable {
    /// The host's own id for this relay, not the CLI's: two faces may pick the same one.
    public var id: UUID
    public var verb: FaceVerb
    public var args: [String: String]
    /// The session whose main agent called, proven by the host from the kernel.
    public var caller: UUID
    public var targets: [UUID]

    public init(id: UUID, verb: FaceVerb, args: [String: String], caller: UUID, targets: [UUID]) {
        self.id = id
        self.verb = verb
        self.args = args
        self.caller = caller
        self.targets = targets
    }

    public var isWellFormed: Bool {
        FaceActCaps.argsFit(args) && targets.count <= FaceActCaps.targets
    }
}

/// App to host. A token `{s0}`, `{s1}`… in a line is replaced by the host with the alias of `sessions[i]` (`start`
/// answers with the new tab's session, which only the host has an alias for).
public struct FaceActAnswer: Codable, Sendable, Equatable {
    public var id: UUID
    public var code: FaceExit
    public var lines: [String]
    public var sessions: [UUID]

    public init(id: UUID, code: FaceExit, lines: [String] = [], sessions: [UUID] = []) {
        self.id = id
        self.code = code
        self.lines = lines
        self.sessions = sessions
    }

    public var isWellFormed: Bool {
        FaceActCaps.linesFit(lines) && sessions.count <= FaceActCaps.targets
    }

    /// `lines` with each `{sN}` replaced by `alias(sessions[N])`. A token past `sessions` stays as it is.
    public func rendered(alias: (UUID) -> String) -> [String] {
        guard lines.contains(where: { $0.contains("{s") }) else { return lines }
        let names = sessions.map(alias)
        return lines.map { line in
            var out = line
            // Highest index first, so `{s1}` never eats the start of `{s10}`.
            for (i, name) in names.enumerated().reversed() { out = out.replacingOccurrences(of: "{s\(i)}", with: name) }
            return out
        }
    }
}

/// Host to CLI. Several may come for one act (`wait` sends one line per target as it gets there); the last has
/// `final`, and its `code` is the command's exit code.
public struct FaceActReply: Codable, Sendable, Equatable {
    public var id: UUID
    public var code: FaceExit
    public var lines: [String]
    public var final: Bool

    public init(id: UUID, code: FaceExit, lines: [String], final: Bool) {
        self.id = id
        self.code = code
        self.lines = lines
        self.final = final
    }

    public var isWellFormed: Bool { FaceActCaps.linesFit(lines) }
}

/// App to host, on connect and whenever the person changes Settings › Agents › Agents can start agents. In Release
/// the face reads and acts only while an app said `enabled`.
public struct FaceConfig: Codable, Sendable, Equatable {
    public var enabled: Bool

    public init(enabled: Bool) {
        self.enabled = enabled
    }
}

extension FaceActCaps {
    static func argsFit(_ args: [String: String]) -> Bool {
        args.count <= argKeys && args.allSatisfy { $0.key.utf8.count <= keyBytes && $0.value.utf8.count <= valueBytes }
    }

    static func linesFit(_ lines: [String]) -> Bool {
        lines.count <= Self.lines && lines.allSatisfy { $0.utf8.count <= lineBytes }
    }
}
