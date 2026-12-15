import Darwin
import Foundation

public struct WindowSize: Equatable, Sendable {
    public var cols: UInt16
    public var rows: UInt16
    public var widthPx: UInt16
    public var heightPx: UInt16

    public init(cols: UInt16, rows: UInt16, widthPx: UInt16 = 0, heightPx: UInt16 = 0) {
        self.cols = cols
        self.rows = rows
        self.widthPx = widthPx
        self.heightPx = heightPx
    }
}

/// Attach to `session`, or create it when it doesn't exist and `create` is present.
public struct OpenRequest: Codable, Equatable, Sendable {
    public struct Create: Codable, Equatable, Sendable {
        public var cwd: String
        public var cols: Int
        public var rows: Int
        public var termProgramVersion: String
        /// Replaces the login shell. Tests only: a Release host refuses any create that sets it (`refusal`).
        public var argv: [String]?
        /// Merged into the child environment last. Tests only, like `argv`.
        public var env: [String: String]?
        /// `LANG` and any `LC_*` for the shell, from the app (the host itself has none under launchd). The host keeps
        /// only those keys, with plain locale names such as `he_IL.UTF-8` (`isLocaleKey`, `isLocaleValue`), and drops
        /// the rest. Optional on the wire: a client from before it sends none, and the login shell's own files decide.
        public var locale: [String: String]?
        /// Version 11: a mod's command tab (P2.4, docs/36 §7.3), the one way a session starts with a program of its
        /// own in a Release build. The app's broker asks for it after the person's yes; the host takes it only from the
        /// app (`commandRefusal`), checks it again itself, and runs it with no shell: what a mod filled in never
        /// reaches one.
        public var command: Command?

        public init(cwd: String, cols: Int, rows: Int, termProgramVersion: String,
                    argv: [String]? = nil, env: [String: String]? = nil, locale: [String: String]? = nil,
                    command: Command? = nil) {
            self.cwd = cwd
            self.cols = cols
            self.rows = rows
            self.termProgramVersion = termProgramVersion
            self.argv = argv
            self.env = env
            self.locale = locale
            self.command = command
        }

        /// A program and its arguments as one argv, and the whole environment it gets (the terminal's own `TERM`,
        /// `COLORTERM`, `TERM_PROGRAM` and locale are added by the host; nothing else of the host's or Coral's).
        public struct Command: Codable, Equatable, Sendable {
            /// `argv[0]` is the program's absolute path.
            public var argv: [String]
            public var env: [String: String]

            public init(argv: [String], env: [String: String]) {
                self.argv = argv
                self.env = env
            }

            /// Exactly what the broker sends (docs/36 §7.3), nothing more: an allowlist, so a variable a loader, a shell or
            /// a program reads before doing what it was asked is never one a client can add.
            public static let allowedKeys: Set<String> = [
                "HOME", "USER", "LOGNAME", "PATH", "LANG", "TMPDIR", "NO_UPDATE_NOTIFIER", "GH_NO_UPDATE_NOTIFIER",
                "GIT_LITERAL_PATHSPECS", "GIT_CEILING_DIRECTORIES",
                // A quiet git read's (never a tab's today, kept so the two agree).
                "GIT_CONFIG_NOSYSTEM", "GIT_NO_LAZY_FETCH", "GIT_OPTIONAL_LOCKS", "GIT_PAGER", "PAGER", "GIT_EXTERNAL_DIFF",
                "GIT_ASKPASS", "GIT_SSH_COMMAND", "GIT_PROTOCOL_FROM_USER",
            ]

            /// Keys with the one value the broker gives them: git's fsmonitor turned off, and nothing else set through
            /// `GIT_CONFIG_*`.
            public static let fixedValues: [String: String] = [
                "GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "core.fsmonitor", "GIT_CONFIG_VALUE_0": "false",
            ]

            public static let maxArguments = 66
            public static let maxBytes = 256 * 1024
            public static let maxVariables = 64

            /// What the host and the app both hold a command to: an absolute program path, at most 66 words and
            /// 256 KB in all, no NUL anywhere, and plain variable names that no loader or shell reads before the
            /// program starts. Nil when it holds.
            public var malformed: String? {
                guard let program = argv.first, program.hasPrefix("/"), argv.count <= Self.maxArguments else {
                    return "a command is an absolute program path and at most \(Self.maxArguments - 1) arguments"
                }
                let words = argv + env.keys + env.values
                guard words.reduce(0, { $0 + $1.utf8.count }) <= Self.maxBytes else { return "a command is too large" }
                guard !words.contains(where: { $0.utf8.contains(0) }) else { return "a command holds a NUL byte" }
                guard env.count <= Self.maxVariables else { return "a command has too many variables" }
                for (key, value) in env {
                    if let only = Self.fixedValues[key] {
                        guard value == only else { return "a command may not set \(key) to that" }
                    } else {
                        guard Self.allowedKeys.contains(key) || Create.isLocaleKey(key) else {
                            return "a command may not set \(key)"
                        }
                    }
                }
                return nil
            }
        }

        /// Why a host refuses this create's `command`, or nil when it may run it: only the app may ask for one, never
        /// another peer, and never together with the test overrides.
        public func commandRefusal(fromApp: Bool) -> String? {
            guard let command else { return nil }
            guard fromApp else { return "Only Coral Terminal may start a command tab" }
            guard argv == nil, env == nil else { return "A command tab takes no test override" }
            return command.malformed
        }

        /// Why a host refuses this create, or nil when it may spawn. A host that doesn't allow overrides (every
        /// Release build) never runs a command or environment a client names: it runs only the user's login shell.
        public func refusal(allowsOverrides: Bool) -> String? {
            guard !allowsOverrides, argv != nil || env != nil else { return nil }
            return "Custom commands aren't allowed"
        }

        /// `LANG` and the locale categories, by name: POSIX's, and glibc's extra ones a shell may pass on over ssh.
        /// Not every `LC_` name: `LC_TERMINAL` and `LC_TERMINAL_VERSION` name another terminal, and anything else could
        /// change how the shell runs.
        public static let localeKeys: Set<String> = [
            "LANG", "LC_ALL", "LC_COLLATE", "LC_CTYPE", "LC_MESSAGES", "LC_MONETARY", "LC_NUMERIC", "LC_TIME",
            "LC_ADDRESS", "LC_IDENTIFICATION", "LC_MEASUREMENT", "LC_NAME", "LC_PAPER", "LC_TELEPHONE",
        ]

        public static func isLocaleKey(_ key: String) -> Bool {
            localeKeys.contains(key)
        }

        /// A plain locale name: `C`, `POSIX`, or `language[_REGION][.codeset][@modifier]` in letters, digits, `_` and
        /// `-` (`he_IL.UTF-8`, `sr_RS@latin`), at most 64 bytes. No slash, no dot-dot, no space or control character.
        public static func isLocaleValue(_ value: String) -> Bool {
            let bytes = Array(value.utf8)
            guard !bytes.isEmpty, bytes.count <= 64 else { return false }
            func word(_ b: UInt8) -> Bool {
                (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(b) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(b)
                    || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(b) || b == UInt8(ascii: "_") || b == UInt8(ascii: "-")
            }
            // name, then at most one `.codeset`, then at most one `@modifier`, each part non-empty.
            var parts: [[UInt8]] = [[]]
            var separators: [UInt8] = []
            for b in bytes {
                if b == UInt8(ascii: ".") || b == UInt8(ascii: "@") {
                    separators.append(b)
                    parts.append([])
                } else if word(b) {
                    parts[parts.count - 1].append(b)
                } else {
                    return false
                }
            }
            guard parts.allSatisfy({ !$0.isEmpty }), let first = parts.first?.first,
                  (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(first) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(first)
            else { return false }
            return separators == [] || separators == [UInt8(ascii: ".")] || separators == [UInt8(ascii: "@")]
                || separators == [UInt8(ascii: "."), UInt8(ascii: "@")]
        }

        /// `locale` split into what a host may give the shell and the keys it drops (bad key or value), sorted.
        public var checkedLocale: (kept: [String: String], dropped: [String]) {
            var kept: [String: String] = [:]
            var dropped: [String] = []
            for (key, value) in locale ?? [:] {
                if Self.isLocaleKey(key) && Self.isLocaleValue(value) { kept[key] = value } else { dropped.append(key) }
            }
            return (kept, dropped.sorted())
        }
    }

    public var session: UUID
    public var create: Create?
    /// Version 4: the client wants the session's output through its shared ring (`Message.ring`) instead of output
    /// frames. Only the app gets it; anyone else, or a host that can't set it up, sends output frames as before, so a
    /// client must still handle those. Optional on the wire: older clients send none, older hosts ignore it.
    public var ring: Bool?
    /// Version 6: the client already has the session's output up to this absolute offset (`AttachedReply.outputStart`
    /// plus what it got since), so a host that still holds the rest sends only that, not the whole replay. A window's
    /// feed sets it when it reconnects after its host handed the session over (T0.13). Optional on the wire: older hosts
    /// ignore it and send the replay, and say so by leaving `outputStart` out.
    public var resumeAt: UInt64?
    /// T4.1: a window that starts with an empty surface wants the screen redrawn from the host's copy of it
    /// (`AttachedReply.redraw`) instead of a raw replay. Ignored with `resumeAt` (the window already has the screen).
    /// Optional on the wire: older clients send none, older hosts ignore it and replay.
    public var redraw: Bool?

    public init(session: UUID, create: Create? = nil, ring: Bool? = nil, resumeAt: UInt64? = nil, redraw: Bool? = nil) {
        self.session = session
        self.create = create
        self.ring = ring
        self.resumeAt = resumeAt
        self.redraw = redraw
    }
}

public struct AttachedReply: Codable, Equatable, Sendable {
    public var session: UUID
    public var created: Bool
    /// Version 6: the absolute output offset of the first output byte that follows on this connection (the replay's
    /// start, or the asked `resumeAt`). Nil from an older host.
    public var outputStart: UInt64?
    /// T4.1: the first this many bytes of output frames on this connection redraw the screen and stand for no offset;
    /// the output at `outputStart` follows them, in frames or in the ring. A ring frame may come before them: a window
    /// reads the ring only after drawing them. Nil when the host replays instead.
    public var redraw: UInt64?

    public init(session: UUID, created: Bool, outputStart: UInt64? = nil, redraw: UInt64? = nil) {
        self.session = session
        self.created = created
        self.outputStart = outputStart
        self.redraw = redraw
    }
}

/// The signals the app may send a session's foreground job (`Message.signal`): what a window's own keys or a Stop button
/// would. Named, not numbered, so nothing outside this set travels.
public enum SessionSignal: String, Codable, Sendable, CaseIterable {
    case interrupt, quit, terminate, hangup, kill

    /// The POSIX signal number.
    public var number: Int32 {
        switch self {
        case .interrupt: SIGINT
        case .quit: SIGQUIT
        case .terminate: SIGTERM
        case .hangup: SIGHUP
        case .kill: SIGKILL
        }
    }
}

/// App to host, version 7: send `signal` to `session`'s foreground process group (the job the terminal shows). The host
/// answers only with an error; the job's own output says what it did.
public struct SignalRequest: Codable, Equatable, Sendable {
    public var session: UUID
    public var signal: SessionSignal

    public init(session: UUID, signal: SessionSignal) {
        self.session = session
        self.signal = signal
    }
}

/// App to host on the socket, version 7, retired (T4.1): an app from before then said its window was about to start
/// coral-attach for `session`, for that coral-attach to claim it (T1.1). No window runs coral-attach any more; a host
/// answers this with `retiredRefusal`. Kept so the frame still decodes and its number is never reused.
public struct AnnounceRequest: Codable, Equatable, Sendable {
    /// What a host answers an `announce` with.
    public static let retiredRefusal = "This session host no longer takes announcements"

    public var session: UUID

    public init(session: UUID) { self.session = session }
}

/// Host to app, version 7, retired with `AnnounceRequest`: what a host from before T4.1 answered an `announce` with.
public struct AnnounceReply: Codable, Equatable, Sendable {
    public var session: UUID
    public var refusal: String?

    public init(session: UUID, refusal: String? = nil) {
        self.session = session
        self.refusal = refusal
    }
}

public struct CloseRequest: Codable, Equatable, Sendable {
    public var session: UUID

    public init(session: UUID) { self.session = session }
}

/// Subscribes the connection to `session`'s password prompts (`Message.inputMode`) without attaching to it: no
/// output, no input, no takeover. Only the app may watch; a connection watches one session at a time.
public struct WatchRequest: Codable, Equatable, Sendable {
    public var session: UUID

    public init(session: UUID) { self.session = session }
}

/// Describes `session`, or every session when nil (`Message.sessions`). Only the app may list: the reply names what
/// each session runs and where.
public struct ListRequest: Codable, Equatable, Sendable {
    public var session: UUID?

    public init(session: UUID? = nil) { self.session = session }
}

/// One session as the host sees it. Every field the kernel can't answer (a process that just exited) is nil.
public struct SessionInfo: Codable, Equatable, Sendable {
    public var id: UUID
    /// The session's own child: login(1) for a real shell, the command itself for `create.argv`.
    public var pid: Int32
    /// Seconds since 1970.
    public var startedAt: Double
    /// A window is attached.
    public var attached: Bool
    /// The leader of the terminal's foreground process group.
    public var foreground: ForegroundProcess?
    /// The foreground process's working folder, else the session child's.
    public var cwd: String?
    /// Every byte the session has printed, including what its ring no longer holds: the end of its output stream in
    /// `ScrollbackRequest` offsets.
    public var outputBytes: UInt64

    public init(id: UUID, pid: Int32, startedAt: Double, attached: Bool, foreground: ForegroundProcess? = nil,
                cwd: String? = nil, outputBytes: UInt64) {
        self.id = id
        self.pid = pid
        self.startedAt = startedAt
        self.attached = attached
        self.foreground = foreground
        self.cwd = cwd
        self.outputBytes = outputBytes
    }
}

public struct ForegroundProcess: Codable, Equatable, Sendable {
    public var pid: Int32
    public var name: String
    public var path: String?

    public init(pid: Int32, name: String, path: String? = nil) {
        self.pid = pid
        self.name = name
        self.path = path
    }
}

/// Up to `limit` bytes of `session`'s output from the absolute offset `from` (`SessionInfo.outputBytes`). Only the
/// app may read a session's output.
public struct ScrollbackRequest: Codable, Equatable, Sendable {
    /// The most one chunk carries, whatever `limit` asks; with the chunk's header it stays under `Frame.maxLength`.
    public static let maxLimit = 512 * 1024

    public var session: UUID
    public var from: UInt64
    public var limit: Int

    public init(session: UUID, from: UInt64, limit: Int = ScrollbackRequest.maxLimit) {
        self.session = session
        self.from = from
        self.limit = limit
    }
}

/// The output bytes from offset `start`. `start` is later than the asked `from` when the host's ring no longer
/// holds that far back; `bytes` is empty at the end of the stream. Binary on the wire, not JSON: the session id's 16
/// bytes, `start` as a big-endian u64, then the bytes.
public struct ScrollbackChunk: Equatable, Sendable {
    /// The id and offset in front of the bytes.
    public static let headerSize = 24

    public var session: UUID
    public var start: UInt64
    public var bytes: [UInt8]

    public init(session: UUID, start: UInt64, bytes: [UInt8]) {
        self.session = session
        self.start = start
        self.bytes = bytes
    }
}

public enum Message: Equatable, Sendable {
    case hello(version: UInt16)
    case open(OpenRequest)
    case attached(AttachedReply)
    case input([UInt8])
    case output([UInt8])
    case resize(WindowSize)
    /// The exit code, or 128 + the signal number when the shell was killed.
    case exit(Int32)
    case close(CloseRequest)
    case error(String)
    case watch(WatchRequest)
    /// Host to watcher: whether the watched session's terminal waits for a password (canonical input with echo off,
    /// as `sudo`, `ssh` and `read -s` set it) while a window is attached. Sent at once on watch and on every change.
    case inputMode(password: Bool)
    case list(ListRequest)
    /// Host to app: the answer to `list`, in no particular order. Empty when the asked session doesn't exist.
    case sessions([SessionInfo])
    case scrollback(ScrollbackRequest)
    /// Host to app: the answer to `scrollback`.
    case scrollbackChunk(ScrollbackChunk)
    /// Host to app, version 4, right after `attached` for an open that asked for the ring: the session's
    /// `SharedRing` and a doorbell socket arrive with this frame (SCM_RIGHTS, in that order), and the app reads the
    /// output from `start` on. No output frames follow on this connection.
    case ring(start: UInt64)
    /// App to host, version 4: subscribe to asks, and get every event after `lastSeq` (0 for a snapshot of the open
    /// asks; the host's sequence numbers are never 0), then `askSynced`. Events that fell out of the host's log come
    /// back as a snapshot.
    case askSync(lastSeq: UInt64)
    /// Host to app: the sync is complete up to `seq`; live events follow.
    case askSynced(seq: UInt64)
    case askRegister(HeldAsk)
    case askOpen(HeldAskEvent)
    case askAnswer(HeldAskAnswer)
    case askResult(HeldAskResult)
    case askResolved(HeldAskResolution)
    case askReply(HeldAskReply)
    /// Face to host, version 4: the sessions' state now (`since` 0), or once something changed after `since`, waiting
    /// at most `timeoutMs`.
    case faceRequest(FaceRequest)
    /// Host to face: the lines that changed after the request's `since` (every line for 0) as of `seq`; empty after a
    /// timeout with nothing new.
    case face(seq: UInt64, text: String)
    /// Host to every app subscribed with `askSync`, version 4: an agent's state in a session changed (T3.1). A sync
    /// sends every known state before `askSynced`.
    case agentState(AgentStateEvent)
    /// App to host, version 4: hand the ask back to the agent, unanswered (its tab shows the Terminal face, where the
    /// agent's own prompt answers). The host ends its source with no reply and the ask ends as withdrawn.
    case askRelease(askID: UUID)
    /// Host to every app subscribed with `askSync`, version 5: the agent session id the hooks report for a host
    /// session, on change. A sync sends every known one after the states, before `askSynced`.
    case agentSession(AgentSessionEvent)
    /// Host to every app subscribed with `askSync`, version 8: which agent runs in a session's foreground, on change.
    /// A sync sends every session's after the agent session ids.
    case agentForeground(AgentForegroundEvent)
    /// Host to every app subscribed with `askSync`, version 9: when the state in the `agentState` that follows (same
    /// `seq`) began. A sync sends each session's before its state.
    case agentSince(AgentSinceEvent)
    /// Host to every app subscribed with `askSync`, version 10: the shell at a session's prompt (T1.9). Not synced.
    case shellEvent(ShellEvent)
    /// App to host, version 10 (`ShellPickRequest`).
    case shellPick(ShellPickRequest)
    /// Host to every app subscribed with `askSync`, version 13: what an agent left running after its turn ended. A sync
    /// sends every session's that has some, after the foreground agents.
    case agentBackground(AgentBackgroundEvent)
    /// Face to host, then host to the app subscribed with `askSync`, version 14 (`ShareRequest`).
    case shareAsk(ShareRequest)
    /// App to host, then host to face; host to app as `withdrawn`, version 14 (`ShareReply`).
    case shareReply(ShareReply)
    /// Face to host, version 16: an agent in a tab acts on other agent tabs (`FaceAct`).
    case faceAct(FaceAct)
    /// Host to face, version 16: what came of it, one or more (`FaceActReply`).
    case faceActReply(FaceActReply)
    /// Host to the app subscribed with `askSync`, version 16: the act with its proven caller (`FaceActRelay`).
    case faceActRelay(FaceActRelay)
    /// App to host, version 16 (`FaceActAnswer`).
    case faceActAnswer(FaceActAnswer)
    /// App to host, version 16: whether agents may act through the face (`FaceConfig`).
    case faceConfig(FaceConfig)
    /// App to host, version 5: type a message into a session's agent, only if that agent is its foreground process.
    case agentType(AgentTypeRequest)
    /// Host to app, version 5: the answer to `agentType`.
    case agentTyped(AgentTypeResult)
    /// App to host, version 6: send this connection `stopping` and `stopResult`. Like a watch, it doesn't keep the host.
    case stopFollow
    /// Host to app, version 6 (`StopNotice`).
    case stopping(StopNotice)
    /// App to host, version 6 (`StopAnswer`).
    case stopAnswer(StopAnswer)
    /// Host to app, version 6 (`StopResult`).
    case stopResult(StopResult)
    /// Host to host, version 6, with two fds (`AdoptRequest`).
    case adopt(AdoptRequest)
    /// Host to host, version 6 (`AdoptReply`).
    case adopted(AdoptReply)
    /// App to host, version 7 (`SignalRequest`).
    case signal(SignalRequest)
    /// Client to host, version 7: stop being this session's window, leaving it running; the connection stays open and
    /// may open another.
    case detach
    /// App to host, version 7, retired (`AnnounceRequest`).
    case announce(AnnounceRequest)
    /// Host to app, version 7, retired (`AnnounceReply`).
    case announced(AnnounceReply)

    public init(_ frame: Frame) throws {
        let p = frame.payload
        func exact(_ n: Int) throws {
            guard p.count == n else { throw ProtocolError.malformed(frame.type, "\(p.count) bytes, expected \(n)") }
        }
        func atLeast(_ n: Int) throws {
            guard p.count >= n else {
                throw ProtocolError.malformed(frame.type, "\(p.count) bytes, expected at least \(n)")
            }
        }
        func json<T: Decodable>(_ type: T.Type) throws -> T {
            do { return try JSONDecoder().decode(type, from: Data(p)) } catch {
                throw ProtocolError.malformed(frame.type, "bad JSON")
            }
        }
        switch frame.type {
        case .hello:
            try exact(2)
            self = .hello(version: p.bigEndianUInt16(at: 0))
        case .open: self = .open(try json(OpenRequest.self))
        case .attached: self = .attached(try json(AttachedReply.self))
        case .input: self = .input(p)
        case .output: self = .output(p)
        case .resize:
            try exact(8)
            self = .resize(WindowSize(cols: p.bigEndianUInt16(at: 0), rows: p.bigEndianUInt16(at: 2),
                                      widthPx: p.bigEndianUInt16(at: 4), heightPx: p.bigEndianUInt16(at: 6)))
        case .exit:
            try exact(4)
            self = .exit(Int32(bitPattern: p.bigEndianUInt32(at: 0)))
        case .close: self = .close(try json(CloseRequest.self))
        case .error: self = .error(String(decoding: p, as: UTF8.self))
        case .watch: self = .watch(try json(WatchRequest.self))
        case .inputMode:
            try exact(1)
            guard p[0] <= 1 else { throw ProtocolError.malformed(frame.type, "mode \(p[0])") }
            self = .inputMode(password: p[0] == 1)
        case .list: self = .list(try json(ListRequest.self))
        case .sessions: self = .sessions(try json([SessionInfo].self))
        case .scrollback:
            let request = try json(ScrollbackRequest.self)
            guard request.limit >= 0 else { throw ProtocolError.malformed(frame.type, "limit \(request.limit)") }
            self = .scrollback(request)
        case .scrollbackChunk:
            let header = ScrollbackChunk.headerSize
            guard p.count >= header else {
                throw ProtocolError.malformed(frame.type, "\(p.count) bytes, expected at least \(header)")
            }
            let session = p.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
            self = .scrollbackChunk(ScrollbackChunk(session: session, start: p.bigEndianUInt64(at: 16),
                                                    bytes: Array(p[header...])))
        case .ring:
            try exact(8)
            self = .ring(start: p.bigEndianUInt64(at: 0))
        case .askSync:
            try exact(8)
            self = .askSync(lastSeq: p.bigEndianUInt64(at: 0))
        case .askSynced:
            try exact(8)
            self = .askSynced(seq: p.bigEndianUInt64(at: 0))
        case .askRegister:
            try atLeast(32)
            self = .askRegister(HeldAsk(id: p.uuid(at: 0), session: p.uuid(at: 16), payload: Array(p[32...])))
        case .askOpen:
            try atLeast(40)
            self = .askOpen(HeldAskEvent(seq: p.bigEndianUInt64(at: 0), id: p.uuid(at: 8), session: p.uuid(at: 24),
                                     payload: Array(p[40...])))
        case .askAnswer:
            try atLeast(32)
            self = .askAnswer(HeldAskAnswer(answerID: p.uuid(at: 0), askID: p.uuid(at: 16), reply: Array(p[32...])))
        case .askResult:
            try exact(38)
            self = .askResult(HeldAskResult(answerID: p.uuid(at: 0), askID: p.uuid(at: 16),
                                        outcome: try AskWire.outcome(p, at: 32, type: frame.type)))
        case .askResolved:
            try exact(29)
            guard let state = HeldAskState(rawValue: p[24]), state != .open else {
                throw ProtocolError.malformed(frame.type, "state \(p[24])")
            }
            self = .askResolved(HeldAskResolution(seq: p.bigEndianUInt64(at: 0), askID: p.uuid(at: 8), state: state,
                                              by: p.bigEndianUInt32(at: 25)))
        case .askReply:
            try atLeast(16)
            self = .askReply(HeldAskReply(askID: p.uuid(at: 0), reply: Array(p[16...])))
        case .faceRequest:
            try exact(13)
            self = .faceRequest(FaceRequest(since: p.bigEndianUInt64(at: 0), timeoutMs: p.bigEndianUInt32(at: 8),
                                            json: p[12] & 1 != 0, ids: p[12] & 2 != 0))
        case .face:
            try atLeast(8)
            self = .face(seq: p.bigEndianUInt64(at: 0), text: String(decoding: p[8...], as: UTF8.self))
        case .agentState:
            try exact(26)
            guard let state = AgentHookState(rawValue: p[24]), let agent = HookAgent(rawValue: p[25]) else {
                throw ProtocolError.malformed(frame.type, "state \(p[24]) agent \(p[25])")
            }
            self = .agentState(AgentStateEvent(seq: p.bigEndianUInt64(at: 0), session: p.uuid(at: 8), state: state,
                                               agent: agent))
        case .askRelease:
            try exact(16)
            self = .askRelease(askID: p.uuid(at: 0))
        case .agentSession:
            try atLeast(18)
            guard let agent = HookAgent(rawValue: p[16]) else { throw ProtocolError.malformed(frame.type, "agent \(p[16])") }
            guard let id = String(bytes: p[17...], encoding: .utf8), AgentSessionEvent.isValidID(id) else {
                throw ProtocolError.malformed(frame.type, "bad session id")
            }
            self = .agentSession(AgentSessionEvent(session: p.uuid(at: 0), agent: agent, id: id))
        case .agentForeground:
            try atLeast(17)
            let agent: HookAgent?
            if p[16] == 0 {
                agent = nil
            } else {
                guard let known = HookAgent(rawValue: p[16]) else { throw ProtocolError.malformed(frame.type, "agent \(p[16])") }
                agent = known
            }
            let folder = p.count > 17 ? String(bytes: p[17...], encoding: .utf8) : nil
            self = .agentForeground(AgentForegroundEvent(session: p.uuid(at: 0), agent: agent, folder: folder))
        case .agentSince:
            try exact(32)
            self = .agentSince(AgentSinceEvent(seq: p.bigEndianUInt64(at: 0), session: p.uuid(at: 8),
                                               milliseconds: p.bigEndianUInt64(at: 24)))
        case .shellEvent:
            guard let event = ShellEvent.decode(p) else { throw ProtocolError.malformed(frame.type, "bad shell event") }
            self = .shellEvent(event)
        case .agentType:
            try atLeast(33)
            // v12: the agent byte's top bit says `strict`.
            guard let agent = HookAgent(rawValue: p[32] & 0x7F) else { throw ProtocolError.malformed(frame.type, "agent \(p[32])") }
            self = .agentType(AgentTypeRequest(requestID: p.uuid(at: 0), session: p.uuid(at: 16), agent: agent,
                                               text: String(decoding: p[33...], as: UTF8.self), strict: p[32] & 0x80 != 0))
        case .agentTyped:
            try exact(17)
            guard let outcome = AgentTypeOutcome(rawValue: p[16]) else {
                throw ProtocolError.malformed(frame.type, "outcome \(p[16])")
            }
            self = .agentTyped(AgentTypeResult(requestID: p.uuid(at: 0), outcome: outcome))
        case .stopFollow:
            try exact(0)
            self = .stopFollow
        case .stopping: self = .stopping(try json(StopNotice.self))
        case .stopAnswer: self = .stopAnswer(try json(StopAnswer.self))
        case .stopResult: self = .stopResult(try json(StopResult.self))
        case .adopt: self = .adopt(try json(AdoptRequest.self))
        case .adopted: self = .adopted(try json(AdoptReply.self))
        case .signal: self = .signal(try json(SignalRequest.self))
        case .shellPick: self = .shellPick(try json(ShellPickRequest.self))
        case .agentBackground: self = .agentBackground(try json(AgentBackgroundEvent.self))
        case .shareAsk: self = .shareAsk(try json(ShareRequest.self))
        case .shareReply: self = .shareReply(try json(ShareReply.self))
        // Past the caps is as malformed as bad JSON: the connection closes.
        case .faceAct:
            let act = try json(FaceAct.self)
            guard act.isWellFormed else { throw ProtocolError.malformed(frame.type, "over the caps") }
            self = .faceAct(act)
        case .faceActReply:
            let reply = try json(FaceActReply.self)
            guard reply.isWellFormed else { throw ProtocolError.malformed(frame.type, "over the caps") }
            self = .faceActReply(reply)
        case .faceActRelay:
            let relay = try json(FaceActRelay.self)
            guard relay.isWellFormed else { throw ProtocolError.malformed(frame.type, "over the caps") }
            self = .faceActRelay(relay)
        case .faceActAnswer:
            let answer = try json(FaceActAnswer.self)
            guard answer.isWellFormed else { throw ProtocolError.malformed(frame.type, "over the caps") }
            self = .faceActAnswer(answer)
        case .faceConfig: self = .faceConfig(try json(FaceConfig.self))
        case .detach:
            try exact(0)
            self = .detach
        case .announce: self = .announce(try json(AnnounceRequest.self))
        case .announced: self = .announced(try json(AnnounceReply.self))
        }
    }

    /// The type of the frame this message encodes to, without encoding it (an ask's payload can be large).
    public var frameType: FrameType {
        switch self {
        case .hello: .hello
        case .open: .open
        case .attached: .attached
        case .input: .input
        case .output: .output
        case .resize: .resize
        case .exit: .exit
        case .close: .close
        case .error: .error
        case .watch: .watch
        case .inputMode: .inputMode
        case .list: .list
        case .sessions: .sessions
        case .scrollback: .scrollback
        case .scrollbackChunk: .scrollbackChunk
        case .ring: .ring
        case .askSync: .askSync
        case .askSynced: .askSynced
        case .askRegister: .askRegister
        case .askOpen: .askOpen
        case .askAnswer: .askAnswer
        case .askResult: .askResult
        case .askResolved: .askResolved
        case .askReply: .askReply
        case .faceRequest: .faceRequest
        case .face: .face
        case .agentState: .agentState
        case .askRelease: .askRelease
        case .agentSession: .agentSession
        case .agentForeground: .agentForeground
        case .agentSince: .agentSince
        case .shellEvent: .shellEvent
        case .agentType: .agentType
        case .agentTyped: .agentTyped
        case .stopFollow: .stopFollow
        case .stopping: .stopping
        case .stopAnswer: .stopAnswer
        case .stopResult: .stopResult
        case .adopt: .adopt
        case .adopted: .adopted
        case .signal: .signal
        case .shellPick: .shellPick
        case .agentBackground: .agentBackground
        case .shareAsk: .shareAsk
        case .shareReply: .shareReply
        case .faceAct: .faceAct
        case .faceActReply: .faceActReply
        case .faceActRelay: .faceActRelay
        case .faceActAnswer: .faceActAnswer
        case .faceConfig: .faceConfig
        case .detach: .detach
        case .announce: .announce
        case .announced: .announced
        }
    }

    public var frame: Frame {
        get throws {
            func json(_ value: some Encodable) throws -> [UInt8] { Array(try JSONEncoder().encode(value)) }
            var p: [UInt8] = []
            switch self {
            case .hello(let version):
                p.appendBigEndian(version)
                return Frame(.hello, p)
            case .open(let request): return Frame(.open, try json(request))
            case .attached(let reply): return Frame(.attached, try json(reply))
            case .input(let bytes): return Frame(.input, bytes)
            case .output(let bytes): return Frame(.output, bytes)
            case .resize(let size):
                for v in [size.cols, size.rows, size.widthPx, size.heightPx] { p.appendBigEndian(v) }
                return Frame(.resize, p)
            case .exit(let code):
                p.appendBigEndian(UInt32(bitPattern: code))
                return Frame(.exit, p)
            case .close(let request): return Frame(.close, try json(request))
            case .error(let text): return Frame(.error, Array(text.utf8))
            case .watch(let request): return Frame(.watch, try json(request))
            case .inputMode(let password): return Frame(.inputMode, [password ? 1 : 0])
            case .list(let request): return Frame(.list, try json(request))
            case .sessions(let infos): return Frame(.sessions, try json(infos))
            case .scrollback(let request): return Frame(.scrollback, try json(request))
            case .scrollbackChunk(let chunk):
                p.reserveCapacity(ScrollbackChunk.headerSize + chunk.bytes.count)
                withUnsafeBytes(of: chunk.session.uuid) { p.append(contentsOf: $0) }
                p.appendBigEndian(chunk.start)
                p.append(contentsOf: chunk.bytes)
                return Frame(.scrollbackChunk, p)
            case .ring(let start):
                p.appendBigEndian(start)
                return Frame(.ring, p)
            case .askSync(let lastSeq):
                p.appendBigEndian(lastSeq)
                return Frame(.askSync, p)
            case .askSynced(let seq):
                p.appendBigEndian(seq)
                return Frame(.askSynced, p)
            case .askRegister(let r):
                p.appendUUID(r.id)
                p.appendUUID(r.session)
                p += r.payload
                return Frame(.askRegister, p)
            case .askOpen(let e):
                p.appendBigEndian(e.seq)
                p.appendUUID(e.id)
                p.appendUUID(e.session)
                p += e.payload
                return Frame(.askOpen, p)
            case .askAnswer(let a):
                p.appendUUID(a.answerID)
                p.appendUUID(a.askID)
                p += a.reply
                return Frame(.askAnswer, p)
            case .askResult(let r):
                p.appendUUID(r.answerID)
                p.appendUUID(r.askID)
                AskWire.outcome(r.outcome, into: &p)
                return Frame(.askResult, p)
            case .askResolved(let r):
                p.appendBigEndian(r.seq)
                p.appendUUID(r.askID)
                p.append(r.state.rawValue)
                p.appendBigEndian(r.by)
                return Frame(.askResolved, p)
            case .askReply(let r):
                p.appendUUID(r.askID)
                p += r.reply
                return Frame(.askReply, p)
            case .faceRequest(let r):
                p.appendBigEndian(r.since)
                p.appendBigEndian(r.timeoutMs)
                p.append((r.json ? 1 : 0) | (r.ids ? 2 : 0))
                return Frame(.faceRequest, p)
            case .face(let seq, let text):
                p.appendBigEndian(seq)
                p += Array(text.utf8)
                return Frame(.face, p)
            case .agentState(let e):
                p.appendBigEndian(e.seq)
                p.appendUUID(e.session)
                p.append(e.state.rawValue)
                p.append(e.agent.rawValue)
                return Frame(.agentState, p)
            case .askRelease(let id):
                p.appendUUID(id)
                return Frame(.askRelease, p)
            case .agentSession(let e):
                guard AgentSessionEvent.isValidID(e.id) else { throw ProtocolError.malformed(.agentSession, "bad session id") }
                p.appendUUID(e.session)
                p.append(e.agent.rawValue)
                p += Array(e.id.utf8)
                return Frame(.agentSession, p)
            case .agentForeground(let e):
                p.appendUUID(e.session)
                p.append(e.agent?.rawValue ?? 0)
                if let folder = e.folder { p += Array(folder.utf8) }
                return Frame(.agentForeground, p)
            case .agentSince(let e):
                p.appendBigEndian(e.seq)
                p.appendUUID(e.session)
                p.appendBigEndian(e.milliseconds)
                return Frame(.agentSince, p)
            case .shellEvent(let e):
                e.encode(into: &p)
                return Frame(.shellEvent, p)
            case .agentType(let r):
                p.appendUUID(r.requestID)
                p.appendUUID(r.session)
                p.append(r.agent.rawValue | (r.strict ? 0x80 : 0))
                p += Array(r.text.utf8)
                return Frame(.agentType, p)
            case .agentTyped(let r):
                p.appendUUID(r.requestID)
                p.append(r.outcome.rawValue)
                return Frame(.agentTyped, p)
            case .stopFollow: return Frame(.stopFollow)
            case .stopping(let notice): return Frame(.stopping, try json(notice))
            case .stopAnswer(let answer): return Frame(.stopAnswer, try json(answer))
            case .stopResult(let result): return Frame(.stopResult, try json(result))
            case .adopt(let request): return Frame(.adopt, try json(request))
            case .adopted(let reply): return Frame(.adopted, try json(reply))
            case .signal(let request): return Frame(.signal, try json(request))
            case .shellPick(let request): return Frame(.shellPick, try json(request))
            case .agentBackground(let event): return Frame(.agentBackground, try json(event))
            case .shareAsk(let request): return Frame(.shareAsk, try json(request))
            case .shareReply(let reply): return Frame(.shareReply, try json(reply))
            case .faceAct(let act): return Frame(.faceAct, try json(act))
            case .faceActReply(let reply): return Frame(.faceActReply, try json(reply))
            case .faceActRelay(let relay): return Frame(.faceActRelay, try json(relay))
            case .faceActAnswer(let answer): return Frame(.faceActAnswer, try json(answer))
            case .faceConfig(let config): return Frame(.faceConfig, try json(config))
            case .detach: return Frame(.detach)
            case .announce(let request): return Frame(.announce, try json(request))
            case .announced(let reply): return Frame(.announced, try json(reply))
            }
        }
    }

    public func encoded() throws -> [UInt8] { try frame.encoded() }
}

extension Message {
    /// This message as a client that greeted with `version` can read it: an agent value newer than its greeting
    /// (`HookAgent.antigravity` before version 15, `.pi` before 17) goes out as `.other`, or as no foreground agent at all (what an
    /// older host said for it). Every other message is unchanged.
    public func forVersion(_ version: Int) -> Message {
        switch self {
        case .agentState(var e):
            e.agent = e.agent.forVersion(version)
            return .agentState(e)
        case .agentSession(var e):
            e.agent = e.agent.forVersion(version)
            return .agentSession(e)
        case .agentForeground(var e):
            // An older host said nil for an agent it didn't know: an older client keeps hearing that.
            if let agent = e.agent, agent.forVersion(version) == .other, agent != .other {
                e = AgentForegroundEvent(session: e.session, agent: nil)
            }
            return .agentForeground(e)
        case .agentType(var e):
            e.agent = e.agent.forVersion(version)
            return .agentType(e)
        default:
            return self
        }
    }
}
