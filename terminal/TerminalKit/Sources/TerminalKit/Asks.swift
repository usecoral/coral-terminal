import Foundation

// Asks answered exactly once from any client (T0.12 step 2). The host holds one table of every
// open ask; a source (a held hook connection, later a Codex request) registers one, every subscribed client sees it,
// the first answer off the host's main queue wins and goes back to the source, and every answer gets exactly one
// result. Binary on the wire: 16-byte ids, u64 sequence numbers, u8 enums; the agent's own payload and reply are opaque
// bytes the host never reads.

/// Where an ask ended. `answered` once a client's reply was handed to the source, `withdrawn` when the source went first
/// (its connection closed: the agent answered on its own screen, or gave up), `lost` when the source was gone at the
/// moment the reply was sent.
public enum HeldAskState: UInt8, Sendable, Equatable {
    case open = 0, answered = 1, withdrawn = 2, lost = 3
}

/// The one result every answer gets.
public enum AnswerOutcome: Sendable, Equatable {
    /// This answer was the one handed to the source.
    case won
    /// The ask had already ended: how, and which client answered it (0 for the source itself).
    case already(HeldAskState, by: UInt32)
    /// The source was gone when this answer reached it; nothing was sent.
    case lost
    /// No such ask (never registered, or registered with a host that has since restarted).
    case unknown
}

/// Source to host: an ask to hold until a client answers it or the source leaves. The id comes from the source, so a
/// retried registration doesn't make a second ask (Claude Code: session plus `tool_use_id`).
public struct HeldAsk: Sendable, Equatable {
    public var id: UUID
    public var session: UUID
    public var payload: [UInt8]

    public init(id: UUID, session: UUID, payload: [UInt8]) {
        self.id = id
        self.session = session
        self.payload = payload
    }
}

/// Host to client: an open ask, with the host's sequence number for it.
public struct HeldAskEvent: Sendable, Equatable {
    public var seq: UInt64
    public var id: UUID
    public var session: UUID
    public var payload: [UInt8]

    public init(seq: UInt64, id: UUID, session: UUID, payload: [UInt8]) {
        self.seq = seq
        self.id = id
        self.session = session
        self.payload = payload
    }
}

/// Client to host: a reply for an ask, under an id the client made, so the same answer sent again (after a reconnect)
/// gets the same result.
public struct HeldAskAnswer: Sendable, Equatable {
    public var answerID: UUID
    public var askID: UUID
    public var reply: [UInt8]

    public init(answerID: UUID, askID: UUID, reply: [UInt8]) {
        self.answerID = answerID
        self.askID = askID
        self.reply = reply
    }
}

/// Host to the client that answered: what became of its answer.
public struct HeldAskResult: Sendable, Equatable {
    public var answerID: UUID
    public var askID: UUID
    public var outcome: AnswerOutcome

    public init(answerID: UUID, askID: UUID, outcome: AnswerOutcome) {
        self.answerID = answerID
        self.askID = askID
        self.outcome = outcome
    }
}

/// Host to every subscribed client: an ask ended.
public struct HeldAskResolution: Sendable, Equatable {
    public var seq: UInt64
    public var askID: UUID
    public var state: HeldAskState
    /// The client that answered, or 0 for the source.
    public var by: UInt32

    public init(seq: UInt64, askID: UUID, state: HeldAskState, by: UInt32) {
        self.seq = seq
        self.askID = askID
        self.state = state
        self.by = by
    }
}

/// Host to source: the reply the winning client sent.
public struct HeldAskReply: Sendable, Equatable {
    public var askID: UUID
    public var reply: [UInt8]

    public init(askID: UUID, reply: [UInt8]) {
        self.askID = askID
        self.reply = reply
    }
}

/// What an agent in a session is doing, as its hooks tell it (T3.1). `gone` once its session ended: the tab is a
/// Terminal again.
public enum AgentHookState: UInt8, Sendable, Equatable {
    case working = 1, needsYou = 2, done = 3, idle = 4, gone = 5
}

/// Which agent sent the hooks. `antigravity` came with version 15 and `pi` with 17: a host sends an older client `.other` in its place
/// (`Message.forVersion`), since an older client closes the connection on a value it doesn't know.
public enum HookAgent: UInt8, Sendable, Equatable {
    case claudeCode = 1, codex = 2, openCode = 3, copilot = 4, other = 5, antigravity = 6, pi = 7

    /// The version that brought this value.
    public var sinceVersion: Int {
        switch self {
        case .antigravity: TerminalKit.antigravityVersion
        case .pi: TerminalKit.piVersion
        default: 4
        }
    }

    /// This value, or `.other` for a client that greeted before it existed.
    public func forVersion(_ version: Int) -> HookAgent { version >= sinceVersion ? self : .other }
}

/// Host to app: the agent in `session` (a host session, so one tab) is now in `state`. `seq` comes from the same
/// counter as the ask events, so one `askSync(lastSeq:)` orders both.
public struct AgentStateEvent: Sendable, Equatable {
    public var seq: UInt64
    public var session: UUID
    public var state: AgentHookState
    public var agent: HookAgent

    public init(seq: UInt64, session: UUID, state: AgentHookState, agent: HookAgent) {
        self.seq = seq
        self.session = session
        self.state = state
        self.agent = agent
    }
}

/// Host to app (v9, R.5): when what the agent in `session` is doing began, for the state event with the same `seq`,
/// sent just before it. Working counts from the turn's start (an ask in the middle doesn't start it again), needs you
/// from when it began to wait, done from when it finished. In milliseconds since 1970, on the host's clock.
public struct AgentSinceEvent: Sendable, Equatable {
    public var seq: UInt64
    public var session: UUID
    public var milliseconds: UInt64

    public init(seq: UInt64, session: UUID, milliseconds: UInt64) {
        self.seq = seq
        self.session = session
        self.milliseconds = milliseconds
    }

    /// A moment before 1970 counts as 1970, and one no number of milliseconds can hold as the last that can.
    public init(seq: UInt64, session: UUID, since: Date) {
        let milliseconds = since.timeIntervalSince1970 * 1000
        let whole = milliseconds.isFinite ? UInt64(min(max(0, milliseconds), 9e18)) : 0
        self.init(seq: seq, session: session, milliseconds: whole)
    }

    public var since: Date { Date(timeIntervalSince1970: Double(milliseconds) / 1000) }
}

/// Host to app (v13): what the agent in `session` left running after its turn ended (Claude Code's background
/// shells, subagents, monitors), while its state stays working. With only servers and artifacts left (`Task.isOpen`) the
/// state is done, and the list stays. Sent when the list changes; an empty list (and no `turnEnded`) once none runs or a
/// new turn began. JSON on the wire.
public struct AgentBackgroundEvent: Codable, Sendable, Equatable {
    /// One task still at work.
    public struct Task: Codable, Sendable, Hashable {
        /// The agent's own id for it.
        public var id: String
        /// Claude Code's word for its kind: "shell", "subagent", "monitor", "workflow" and others.
        public var kind: String
        /// What it does: its description, else its command or subagent type. At most `maxLabel` characters.
        public var label: String
        /// When the host first heard of it, in milliseconds since 1970.
        public var since: UInt64
        /// The port a shell serves (kind "server"), once it listens (Figma BG-D).
        public var port: Int?
        /// The page of an artifact Claude Code keeps open (kind "artifact").
        public var link: String?

        public init(id: String, kind: String, label: String, since: UInt64, port: Int? = nil, link: String? = nil) {
            self.id = id
            self.kind = kind
            self.label = label
            self.since = since
            self.port = port
            self.link = link
        }

        /// Something left open for you, a server or an artifact, rather than work the agent goes on from by itself.
        public var isOpen: Bool { port != nil || link != nil }
    }

    /// The artifact Claude Code watches, from its monitor's description: "live updates for artifact
    /// https://claude.ai/artifact/… (auto-armed on publish)".
    public static func artifact(watchedBy description: String) -> String? {
        let start = "live updates for artifact "
        guard description.hasPrefix(start) else { return nil }
        let link = String(description.dropFirst(start.count).prefix { !$0.isWhitespace })
        return artifactURL(link) == nil ? nil : link
    }

    /// `link` as a URL when it is an artifact's page on claude.ai, and nothing else: any program in a tab can
    /// send a hook that names one, and a click opens it.
    public static func artifactURL(_ link: String) -> URL? {
        // The whole link, not its parts: no "..", query, port or name can lead to another page.
        guard link.utf8.count <= 200,
              link.wholeMatch(of: /https:\/\/claude\.ai\/(code\/)?artifact\/[A-Za-z0-9_-]+/) != nil else { return nil }
        return URL(string: link)
    }

    /// The most tasks one event carries, and the longest label.
    public static let maxTasks = 32
    public static let maxLabel = 200

    public var session: UUID
    /// When the turn that left them running ended, in milliseconds since 1970.
    public var turnEnded: UInt64?
    public var tasks: [Task]

    public init(session: UUID, turnEnded: UInt64?, tasks: [Task]) {
        self.session = session
        self.turnEnded = tasks.isEmpty ? nil : turnEnded
        self.tasks = Array(tasks.prefix(Self.maxTasks))
    }

    public static func milliseconds(_ date: Date) -> UInt64 {
        let ms = date.timeIntervalSince1970 * 1000
        return ms.isFinite ? UInt64(min(max(0, ms), 9e18)) : 0
    }

    public static func date(_ milliseconds: UInt64) -> Date { Date(timeIntervalSince1970: Double(milliseconds) / 1000) }
}

/// Host to app (v8, T0.15): the agent running in the foreground of host session `session`, by its process, with or
/// without hooks; nil once none does (it exited, or the shell runs something else). `folder`: where it runs. Sent when
/// it changes, and to every subscriber on sync.
public struct AgentForegroundEvent: Sendable, Equatable {
    public var session: UUID
    public var agent: HookAgent?
    public var folder: String?

    public init(session: UUID, agent: HookAgent?, folder: String? = nil) {
        self.session = session
        self.agent = agent
        self.folder = agent == nil ? nil : folder
    }
}

/// Host to app (v5): the agent in host session `session` reported its own session id in a hook. The app finds the
/// agent's transcript by it (Claude Code: `~/.claude/projects/*/<id>.jsonl`; Codex: `rollout-*-<id>.jsonl`). Sent again
/// whenever it changes (Claude Code's `/clear` starts a new one).
public struct AgentSessionEvent: Sendable, Equatable {
    public var session: UUID
    public var agent: HookAgent
    /// The agent's session id: 1 to 64 ASCII letters, digits, '-' or '_'.
    public var id: String

    public init(session: UUID, agent: HookAgent, id: String) {
        self.session = session
        self.agent = agent
        self.id = id
    }

    /// An id fit to name a file with: 1 to 64 ASCII letters, digits, '-' or '_', so no slash or dot can reach a path.
    public static func isValidID(_ id: String) -> Bool {
        let bytes = Array(id.utf8)
        guard (1...64).contains(bytes.count) else { return false }
        return bytes.allSatisfy { b in
            (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(b) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(b)
                || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(b) || b == UInt8(ascii: "-") || b == UInt8(ascii: "_")
        }
    }
}

/// App to host (v5): type `text` into host session `session`, as one message, but only if its foreground process is
/// `agent`. The host writes it only while that agent is the foreground process and no other input waits to reach the
/// terminal, checked and queued in one step, since in a plain shell its Return would run it as a command. An agent
/// that exits in the instant after the write leaves the text to whatever reads the terminal next.
public struct AgentTypeRequest: Sendable, Equatable {
    public var requestID: UUID
    public var session: UUID
    public var agent: HookAgent
    public var text: String
    /// v12: a mod's send (I3). The host takes out the characters that draw nothing too, not only the controls. Never
    /// set for the person's own messages, whose joiners and emoji selectors stay as typed.
    public var strict: Bool

    public init(requestID: UUID, session: UUID, agent: HookAgent, text: String, strict: Bool = false) {
        self.requestID = requestID
        self.session = session
        self.agent = agent
        self.text = text
        self.strict = strict
    }
}

/// What became of an `AgentTypeRequest`. `typed`: written to the session's terminal. `notRunning`: the session's
/// foreground process isn't that agent. `noSession`: no such live session. `tooLong`: over the host's limit. `empty`:
/// nothing left to type once control characters went. `busy`: the window's own input still waits to reach the
/// terminal (it may be what ends the agent), so try again once it has.
public enum AgentTypeOutcome: UInt8, Sendable, Equatable {
    case typed = 1, notRunning = 2, noSession = 3, tooLong = 4, empty = 5, busy = 6
}

/// Host to the app that asked (v5): the outcome of its `AgentTypeRequest`.
public struct AgentTypeResult: Sendable, Equatable {
    public var requestID: UUID
    public var outcome: AgentTypeOutcome

    public init(requestID: UUID, outcome: AgentTypeOutcome) {
        self.requestID = requestID
        self.outcome = outcome
    }
}

// MARK: Wire

extension [UInt8] {
    mutating func appendUUID(_ id: UUID) {
        Swift.withUnsafeBytes(of: id.uuid) { append(contentsOf: $0) }
    }

    func uuid(at i: Int) -> UUID {
        self[i..<(i + 16)].withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }
}

enum AskWire {
    static func outcome(_ o: AnswerOutcome, into p: inout [UInt8]) {
        switch o {
        case .won: p += [1, 0]; p.appendBigEndian(UInt32(0))
        case .already(let state, let by): p += [2, state.rawValue]; p.appendBigEndian(by)
        case .lost: p += [3, 0]; p.appendBigEndian(UInt32(0))
        case .unknown: p += [4, 0]; p.appendBigEndian(UInt32(0))
        }
    }

    static func outcome(_ p: [UInt8], at i: Int, type: FrameType) throws -> AnswerOutcome {
        let by = p.bigEndianUInt32(at: i + 2)
        switch p[i] {
        case 1: return .won
        case 2:
            guard let state = HeldAskState(rawValue: p[i + 1]), state != .open else {
                throw ProtocolError.malformed(type, "state \(p[i + 1])")
            }
            return .already(state, by: by)
        case 3: return .lost
        case 4: return .unknown
        default: throw ProtocolError.malformed(type, "outcome \(p[i])")
        }
    }
}
