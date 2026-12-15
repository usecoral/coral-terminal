import Darwin
import Foundation
import TerminalKit
import XCTest

final class FrameTests: XCTestCase {
    private let session = UUID()
    private let other = UUID()

    private var everyMessage: [Message] {
        [
            .hello(version: 1),
            .open(OpenRequest(session: session)),
            .open(OpenRequest(session: session, create: .init(
                cwd: "/tmp/it's here", cols: 100, rows: 40, termProgramVersion: "0.1.0",
                argv: ["/bin/sh"], env: ["HOME": "/tmp", "PS1": "$ "]))),
            .attached(AttachedReply(session: session, created: true)),
            .attached(AttachedReply(session: session, created: false, outputStart: 1 << 40)),
            .open(OpenRequest(session: session, resumeAt: 0)),
            .open(OpenRequest(session: session, resumeAt: UInt64.max >> 11)),
            .stopFollow,
            .stopping(StopNotice(sessions: 3, seconds: 25)),
            .stopAnswer(StopAnswer(keep: true)),
            .stopAnswer(StopAnswer(keep: false)),
            .stopAnswer(StopAnswer(keep: false, switchedOff: false)),
            .stopResult(StopResult(kept: [session], ended: [other])),
            .stopResult(StopResult(kept: [], ended: [])),
            .adopt(AdoptRequest(session: session, pid: 4242, startedAt: 1_793_000_000.5, input: Data([0, 3, 255]))),
            .adopt(AdoptRequest(session: session, pid: 1, startedAt: 0)),
            .adopted(AdoptReply(session: session)),
            .adopted(AdoptReply(session: session, refusal: "that session id is taken")),
            .signal(SignalRequest(session: session, signal: .interrupt)),
            .signal(SignalRequest(session: session, signal: .kill)),
            .detach,
            .announce(AnnounceRequest(session: session)),
            .announced(AnnounceReply(session: session)),
            .announced(AnnounceReply(session: session, refusal: "not the app")),
            .input(Array(0...255)),
            .output(Array((0...255).reversed())),
            .output([]),
            .resize(WindowSize(cols: 100, rows: 40, widthPx: 1600, heightPx: 1280)),
            .exit(3),
            .exit(128 + 9),
            .exit(-1),
            .close(CloseRequest(session: session)),
            .error("No such session"),
            .watch(WatchRequest(session: session)),
            .inputMode(password: true),
            .inputMode(password: false),
            .list(ListRequest()),
            .list(ListRequest(session: session)),
            .sessions([]),
            .sessions([
                SessionInfo(id: session, pid: 4242, startedAt: 1_793_000_000.25, attached: true,
                            foreground: ForegroundProcess(pid: 4300, name: "sleep", path: "/bin/sleep"),
                            cwd: "/tmp/it's here", outputBytes: 1 << 40),
                SessionInfo(id: other, pid: 1, startedAt: 0, attached: false,
                            foreground: ForegroundProcess(pid: 1, name: "zsh"), outputBytes: 0),
                SessionInfo(id: UUID(uuidString: "6F2B4C7E-0D7A-4C38-9E51-6A8E2F0B9C11")!, pid: 7, startedAt: 1, attached: false, outputBytes: UInt64.max >> 11),
            ]),
            .scrollback(ScrollbackRequest(session: session, from: 0)),
            .scrollback(ScrollbackRequest(session: session, from: 1 << 33, limit: 0)),
            .scrollbackChunk(ScrollbackChunk(session: session, start: 0, bytes: [])),
            .scrollbackChunk(ScrollbackChunk(session: session, start: UInt64.max, bytes: Array(0...255))),
            .ring(start: 0),
            .ring(start: UInt64.max),
            .askSync(lastSeq: 0),
            .askSync(lastSeq: UInt64.max),
            .askSynced(seq: 7),
            .askRegister(HeldAsk(id: other, session: session, payload: [])),
            .askRegister(HeldAsk(id: other, session: session, payload: Array("{\"tool\":\"Bash\"}".utf8))),
            .askOpen(HeldAskEvent(seq: 1, id: other, session: session, payload: Array(0...255))),
            .askAnswer(HeldAskAnswer(answerID: session, askID: other, reply: Array("allow".utf8))),
            .askResult(HeldAskResult(answerID: session, askID: other, outcome: .won)),
            .askResult(HeldAskResult(answerID: session, askID: other, outcome: .already(.answered, by: 42))),
            .askResult(HeldAskResult(answerID: session, askID: other, outcome: .already(.withdrawn, by: 0))),
            .askResult(HeldAskResult(answerID: session, askID: other, outcome: .lost)),
            .askResult(HeldAskResult(answerID: session, askID: other, outcome: .unknown)),
            .askResolved(HeldAskResolution(seq: UInt64.max, askID: other, state: .lost, by: UInt32.max)),
            .askReply(HeldAskReply(askID: other, reply: [])),
            .agentState(AgentStateEvent(seq: 1, session: other, state: .needsYou, agent: .claudeCode)),
            .agentState(AgentStateEvent(seq: UInt64.max, session: session, state: .gone, agent: .other)),
            .askRelease(askID: other),
            .faceRequest(FaceRequest(since: 0, timeoutMs: 0)),
            .faceRequest(FaceRequest(since: UInt64.max, timeoutMs: 30_000, json: true, ids: true)),
            .face(seq: 41, text: "41 c2 cc ask perm Bash \"npm test\" 3\n"),
            .face(seq: 0, text: ""),
            .agentSession(AgentSessionEvent(session: session, agent: .claudeCode, id: "1960e286-8e01-458c-8e22-36665ec89485")),
            .agentSession(AgentSessionEvent(session: other, agent: .codex, id: String(repeating: "a_Z-9", count: 12) + "abcd")),
            .agentType(AgentTypeRequest(requestID: other, session: session, agent: .claudeCode, text: "hello\nworld")),
            .agentType(AgentTypeRequest(requestID: other, session: session, agent: .codex, text: "")),
            .agentType(AgentTypeRequest(requestID: other, session: session, agent: .other, text: "שלום 👋")),
            .agentTyped(AgentTypeResult(requestID: other, outcome: .typed)),
            .agentTyped(AgentTypeResult(requestID: session, outcome: .empty)),
            .agentTyped(AgentTypeResult(requestID: session, outcome: .busy)),
            .agentForeground(AgentForegroundEvent(session: session, agent: .claudeCode, folder: "/tmp/a b")),
            .agentForeground(AgentForegroundEvent(session: other, agent: nil)),
            .agentSince(AgentSinceEvent(seq: 7, session: session, milliseconds: 1_794_000_000_123)),
            .agentSince(AgentSinceEvent(seq: UInt64.max, session: other, milliseconds: 0)),
            .agentBackground(AgentBackgroundEvent(session: session, turnEnded: 1_794_000_000_000, tasks: [
                .init(id: "b1", kind: "shell", label: "npm run bench", since: 1_794_000_000_100),
                .init(id: "a2", kind: "subagent", label: "Counting core-mode entries", since: 1_794_000_000_200),
            ])),
            .agentBackground(AgentBackgroundEvent(session: other, turnEnded: nil, tasks: [])),
            .shellEvent(ShellEvent(session: session, kind: .away)),
            .shellPick(ShellPickRequest(session: session, list: 3, index: 1)),
            .shareAsk(ShareRequest(id: session, thing: "layouts/quiet", asker: "Codex in Ghostty")),
            .shareReply(ShareReply(id: session, outcome: .shared)),
            .faceAct(FaceAct(id: session, verb: .start, args: ["agent": "claude", "task": "Fix the flaky test"])),
            .faceAct(FaceAct(id: other, verb: .wait, targets: ["c7", "c12"])),
            .faceActReply(FaceActReply(id: session, code: .ok, lines: ["Started Claude 2"], final: true)),
            .faceActRelay(FaceActRelay(id: session, verb: .send, args: ["text": "go on"], caller: other,
                                       targets: [session])),
            .faceActAnswer(FaceActAnswer(id: session, code: .notFromTab, lines: ["Run it from a tab"], sessions: [other])),
            .faceConfig(FaceConfig(enabled: true)),
        ]
    }

    func testEveryMessageRoundTrips() throws {
        for message in everyMessage {
            var reader = FrameReader()
            let frames = try reader.feed(try message.encoded())
            XCTAssertEqual(frames.count, 1)
            XCTAssertEqual(try Message(frames[0]), message)
            XCTAssertEqual(reader.pendingCount, 0)
        }
        XCTAssertEqual(Set(everyMessage.map { try! $0.frame.type }), Set(FrameType.allCases))
    }

    /// `frameType` names the type `frame` encodes to, for every case, without encoding.
    func testFrameTypeMatchesTheEncodedFrame() throws {
        for message in everyMessage {
            XCTAssertEqual(message.frameType, try message.frame.type, "\(message.frameType)")
        }
    }

    func testWireLayout() throws {
        XCTAssertEqual(try Message.hello(version: 1).encoded(), [0, 0, 0, 3, 1, 0, 1])
        XCTAssertEqual(try Message.resize(WindowSize(cols: 80, rows: 24, widthPx: 0x102, heightPx: 3)).encoded(),
                       [0, 0, 0, 9, 6, 0, 80, 0, 24, 1, 2, 0, 3])
        XCTAssertEqual(try Message.exit(-2).encoded(), [0, 0, 0, 5, 7, 0xff, 0xff, 0xff, 0xfe])
        XCTAssertEqual(try Message.input([0xde, 0xad]).encoded(), [0, 0, 0, 3, 4, 0xde, 0xad])
        XCTAssertEqual(try Message.inputMode(password: true).encoded(), [0, 0, 0, 2, 11, 1])
        XCTAssertEqual(try Message.inputMode(password: false).encoded(), [0, 0, 0, 2, 11, 0])
        XCTAssertEqual(FrameType.watch.rawValue, 10)
        XCTAssertEqual([FrameType.list, .sessions, .scrollback, .scrollbackChunk].map(\.rawValue), [12, 13, 14, 15])
    }

    /// A chunk is binary: the id's 16 bytes, the start as a big-endian u64, then the bytes as they are.
    func testScrollbackChunkWireLayout() throws {
        let id = try XCTUnwrap(UUID(uuidString: "6F2B4C7E-0D7A-4C38-9E51-6A8E2F0B9C11"))
        let encoded = try Message.scrollbackChunk(ScrollbackChunk(session: id, start: 0x0102_0304_0506_0708,
                                                                  bytes: [0, 0xff, 0x41])).encoded()
        XCTAssertEqual(encoded, [0, 0, 0, 28, 15,
                                 0x6f, 0x2b, 0x4c, 0x7e, 0x0d, 0x7a, 0x4c, 0x38, 0x9e, 0x51, 0x6a, 0x8e, 0x2f, 0x0b, 0x9c, 0x11,
                                 1, 2, 3, 4, 5, 6, 7, 8,
                                 0, 0xff, 0x41])
        // The largest chunk a host sends fits in a frame with room to spare.
        let largest = ScrollbackChunk(session: id, start: 0, bytes: [UInt8](repeating: 1, count: ScrollbackRequest.maxLimit))
        XCTAssertNoThrow(try Message.scrollbackChunk(largest).encoded())
        XCTAssertLessThan(ScrollbackChunk.headerSize + ScrollbackRequest.maxLimit + 1, Frame.maxLength)
    }

    func testListAndScrollbackJSONUseTheDocumentedKeys() throws {
        let id = "6F2B4C7E-0D7A-4C38-9E51-6A8E2F0B9C11"
        let session = try XCTUnwrap(UUID(uuidString: id))
        XCTAssertEqual(try Message(Frame(.list, Array("{}".utf8))), .list(ListRequest()))
        XCTAssertEqual(try Message(Frame(.list, Array(#"{"session":"\#(id)"}"#.utf8))), .list(ListRequest(session: session)))
        XCTAssertEqual(try Message(Frame(.scrollback, Array(#"{"session":"\#(id)","from":300000,"limit":4096}"#.utf8))),
                       .scrollback(ScrollbackRequest(session: session, from: 300_000, limit: 4096)))
        let sessions = #"[{"id":"\#(id)","pid":42,"startedAt":1793000000.5,"attached":false,"outputBytes":9,"#
            + #""foreground":{"pid":43,"name":"vim","path":"/usr/bin/vim"},"cwd":"/tmp"}]"#
        XCTAssertEqual(try Message(Frame(.sessions, Array(sessions.utf8))), .sessions([
            SessionInfo(id: session, pid: 42, startedAt: 1_793_000_000.5, attached: false,
                        foreground: ForegroundProcess(pid: 43, name: "vim", path: "/usr/bin/vim"), cwd: "/tmp", outputBytes: 9),
        ]))
        // Fields the host couldn't read are left out.
        let bare = #"[{"id":"\#(id)","pid":42,"startedAt":0,"attached":true,"outputBytes":0}]"#
        XCTAssertEqual(try Message(Frame(.sessions, Array(bare.utf8))),
                       .sessions([SessionInfo(id: session, pid: 42, startedAt: 0, attached: true, outputBytes: 0)]))
    }

    func testWatchJSONUsesTheDocumentedKeys() throws {
        let json = #"{"session":"6F2B4C7E-0D7A-4C38-9E51-6A8E2F0B9C11"}"#
        XCTAssertEqual(try Message(Frame(.watch, Array(json.utf8))),
                       .watch(WatchRequest(session: UUID(uuidString: "6F2B4C7E-0D7A-4C38-9E51-6A8E2F0B9C11")!)))
    }

    func testByteByByteFeed() throws {
        let stream = try everyMessage.flatMap { try $0.encoded() }
        var reader = FrameReader()
        var decoded: [Message] = []
        for byte in stream { decoded += try reader.feed([byte]).map(Message.init) }
        XCTAssertEqual(decoded, everyMessage)
    }

    func testSeveralFramesPerChunkAndSplitsAnywhere() throws {
        let stream = try everyMessage.flatMap { try $0.encoded() }
        for chunkSize in [2, 7, 64, 1000, stream.count] {
            var reader = FrameReader()
            var decoded: [Message] = []
            var i = 0
            while i < stream.count {
                decoded += try reader.feed(stream[i..<min(i + chunkSize, stream.count)]).map(Message.init)
                i += chunkSize
            }
            XCTAssertEqual(decoded, everyMessage, "chunk size \(chunkSize)")
        }
    }

    func testLargestFrameIsAccepted() throws {
        let payload = [UInt8](repeating: 0x41, count: Frame.maxLength - 1)
        var reader = FrameReader()
        let frames = try reader.feed(try Message.output(payload).encoded())
        XCTAssertEqual(frames.first?.payload.count, payload.count)
    }

    func testZeroLengthIsRejected() {
        var reader = FrameReader()
        XCTAssertThrowsError(try reader.feed([0, 0, 0, 0, 5])) {
            XCTAssertEqual($0 as? ProtocolError, .badLength(0))
        }
    }

    func testOversizedLengthIsRejectedFromTheHeaderAlone() {
        var reader = FrameReader()
        let length = UInt32(Frame.maxLength + 1)
        let header: [UInt8] = [UInt8(length >> 24), UInt8(length >> 16 & 0xff), UInt8(length >> 8 & 0xff), UInt8(length & 0xff)]
        XCTAssertThrowsError(try reader.feed(header)) {
            XCTAssertEqual($0 as? ProtocolError, .badLength(length))
        }
        XCTAssertThrowsError(try Message.output([UInt8](repeating: 0, count: Frame.maxLength)).encoded()) {
            XCTAssertEqual($0 as? ProtocolError, .tooLarge(Frame.maxLength + 1))
        }
    }

    func testUnknownTypeAndMalformedPayloadsAreRejected() throws {
        var reader = FrameReader()
        XCTAssertThrowsError(try reader.feed([0, 0, 0, 1, 54])) {
            XCTAssertEqual($0 as? ProtocolError, .unknownType(54))
        }
        XCTAssertThrowsError(try Message(Frame(.agentSince, [UInt8](repeating: 1, count: 31))))
        XCTAssertThrowsError(try Message(Frame(.agentSince, [UInt8](repeating: 1, count: 33))))
        XCTAssertThrowsError(try Message(Frame(.hello, [1]))) {
            XCTAssertEqual($0 as? ProtocolError, .malformed(.hello, "1 bytes, expected 2"))
        }
        XCTAssertThrowsError(try Message(Frame(.resize, [0, 80, 0, 24])))
        XCTAssertThrowsError(try Message(Frame(.exit, [])))
        XCTAssertThrowsError(try Message(Frame(.open, Array("{\"session\": \"not a uuid\"}".utf8))))
        XCTAssertThrowsError(try Message(Frame(.close, Array("[]".utf8))))
        XCTAssertThrowsError(try Message(Frame(.watch, Array("{}".utf8))))
        XCTAssertThrowsError(try Message(Frame(.inputMode, []))) {
            XCTAssertEqual($0 as? ProtocolError, .malformed(.inputMode, "0 bytes, expected 1"))
        }
        XCTAssertThrowsError(try Message(Frame(.inputMode, [2]))) {
            XCTAssertEqual($0 as? ProtocolError, .malformed(.inputMode, "mode 2"))
        }
        XCTAssertThrowsError(try Message(Frame(.list, Array(#"{"session":"not a uuid"}"#.utf8)))) {
            XCTAssertEqual($0 as? ProtocolError, .malformed(.list, "bad JSON"))
        }
        XCTAssertThrowsError(try Message(Frame(.list, [])))
        XCTAssertThrowsError(try Message(Frame(.sessions, Array("{}".utf8))))
        XCTAssertThrowsError(try Message(Frame(.sessions, Array(#"[{"pid":1}]"#.utf8))))
        let id = UUID().uuidString
        XCTAssertThrowsError(try Message(Frame(.scrollback, Array(#"{"session":"\#(id)","from":0}"#.utf8))))
        XCTAssertThrowsError(try Message(Frame(.scrollback, Array(#"{"session":"\#(id)","from":-1,"limit":1}"#.utf8))))
        XCTAssertThrowsError(try Message(Frame(.scrollback, Array(#"{"session":"\#(id)","from":0,"limit":-1}"#.utf8)))) {
            XCTAssertEqual($0 as? ProtocolError, .malformed(.scrollback, "limit -1"))
            XCTAssertEqual(String(describing: $0), "Malformed scrollback frame: limit -1")
        }
        XCTAssertThrowsError(try Message(Frame(.scrollbackChunk, [UInt8](repeating: 0, count: 23)))) {
            XCTAssertEqual($0 as? ProtocolError, .malformed(.scrollbackChunk, "23 bytes, expected at least 24"))
        }
        XCTAssertEqual(try Message(Frame(.scrollbackChunk, [UInt8](repeating: 0, count: 24))),
                       .scrollbackChunk(ScrollbackChunk(session: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!,
                                                        start: 0, bytes: [])))
        let zero = [UInt8](repeating: 0, count: 16)
        XCTAssertThrowsError(try Message(Frame(.agentSession, zero + [1]))) {
            XCTAssertEqual($0 as? ProtocolError, .malformed(.agentSession, "17 bytes, expected at least 18"))
        }
        XCTAssertThrowsError(try Message(Frame(.agentSession, zero + [9] + Array("abc".utf8)))) {
            XCTAssertEqual($0 as? ProtocolError, .malformed(.agentSession, "agent 9"))
        }
        for bad in ["a/b", "../x", "a.b", "a b", String(repeating: "a", count: 65)] {
            XCTAssertThrowsError(try Message(Frame(.agentSession, zero + [1] + Array(bad.utf8)))) {
                XCTAssertEqual($0 as? ProtocolError, .malformed(.agentSession, "bad session id"))
            }
            XCTAssertThrowsError(try Message.agentSession(AgentSessionEvent(session: UUID(), agent: .codex, id: bad)).encoded())
        }
        XCTAssertNoThrow(try Message(Frame(.agentSession, zero + [1] + Array(String(repeating: "a", count: 64).utf8))))
        XCTAssertThrowsError(try Message(Frame(.agentType, zero + zero))) {
            XCTAssertEqual($0 as? ProtocolError, .malformed(.agentType, "32 bytes, expected at least 33"))
        }
        XCTAssertEqual(try Message(Frame(.agentType, zero + zero + [2])),
                       .agentType(AgentTypeRequest(requestID: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)),
                                                   session: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)),
                                                   agent: .codex, text: "")))
        XCTAssertEqual(try Message(Frame(.agentTyped, zero + [6])),
                       .agentTyped(AgentTypeResult(requestID: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)),
                                                   outcome: .busy)))
        XCTAssertThrowsError(try Message(Frame(.agentTyped, zero + [7]))) {
            XCTAssertEqual($0 as? ProtocolError, .malformed(.agentTyped, "outcome 7"))
        }
        XCTAssertThrowsError(try Message(Frame(.agentTyped, zero + [0]))) {
            XCTAssertEqual($0 as? ProtocolError, .malformed(.agentTyped, "outcome 0"))
        }
        XCTAssertThrowsError(try Message(Frame(.agentTyped, zero + [1, 0]))) {
            XCTAssertEqual($0 as? ProtocolError, .malformed(.agentTyped, "18 bytes, expected 17"))
        }
    }

    /// A version 1 peer knows types 1 to 9 only, a version 2 one 1 to 11, a version 3 one 1 to 15. None meets the
    /// newer ones: a host sends
    /// nothing newer than a client's greeting (RelayTests), and a watch or a list needs a host of its version. If one
    /// got through anyway, it would fail as clearly as any unknown type.
    func testTypesAfterThisVersionAreRejectedClearly() throws {
        XCTAssertEqual(FrameType.allCases.map(\.rawValue), Array(1...53))
        XCTAssertEqual(FrameType.allCases.filter { $0.sinceVersion == 1 }.map(\.rawValue), Array(1...9))
        XCTAssertEqual(FrameType.allCases.filter { $0.sinceVersion == 2 }.map(\.rawValue), [10, 11])
        XCTAssertEqual(FrameType.allCases.filter { $0.sinceVersion == 3 }.map(\.rawValue), Array(12...15))
        XCTAssertEqual(FrameType.allCases.filter { $0.sinceVersion == 4 }.map(\.rawValue), Array(16...28))
        XCTAssertEqual(FrameType.allCases.filter { $0.sinceVersion == 5 }.map(\.rawValue), Array(29...31))
        XCTAssertEqual(FrameType.allCases.filter { $0.sinceVersion == 6 }.map(\.rawValue), Array(32...37))
        XCTAssertEqual(FrameType.allCases.filter { $0.sinceVersion == 7 }.map(\.rawValue), Array(38...41))
        XCTAssertEqual(FrameType.allCases.filter { $0.sinceVersion == 8 }.map(\.rawValue), [42])
        XCTAssertEqual(FrameType.allCases.filter { $0.sinceVersion == 9 }.map(\.rawValue), [43])
        XCTAssertEqual(FrameType.allCases.filter { $0.sinceVersion == 10 }.map(\.rawValue), [44, 45])
        XCTAssertEqual(FrameType.allCases.filter { $0.sinceVersion == 13 }.map(\.rawValue), [46])
        XCTAssertEqual(FrameType.allCases.filter { $0.sinceVersion == 14 }.map(\.rawValue), [47, 48])
        XCTAssertEqual(FrameType.allCases.filter { $0.sinceVersion == 16 }.map(\.rawValue), Array(49...53))
        XCTAssertEqual(max(FrameType.allCases.map(\.sinceVersion).max() ?? 0, TerminalKit.commandVersion,
                           TerminalKit.antigravityVersion, TerminalKit.piVersion), TerminalKit.protocolVersion)
        var reader = FrameReader()
        XCTAssertThrowsError(try reader.feed([0, 0, 0, 2, 54, 1])) {
            XCTAssertEqual($0 as? ProtocolError, .unknownType(54))
            XCTAssertEqual(String(describing: $0), "Unknown frame type 54")
        }
    }

    /// Version 6 (T0.13): the fields an older peer doesn't know are left out when unset, so it reads the frame as before,
    /// and a frame from an older peer decodes with them nil.
    func testResumeAndOutputStartAreOptionalOnTheWire() throws {
        let id = UUID(uuidString: "6F2B4C7E-0D7A-4C38-9E51-6A8E2F0B9C11")!
        let open = String(decoding: try Message.open(OpenRequest(session: id)).frame.payload, as: UTF8.self)
        XCTAssertFalse(open.contains("resumeAt"))
        let old = Frame(.attached, Array(#"{"session":"6F2B4C7E-0D7A-4C38-9E51-6A8E2F0B9C11","created":false}"#.utf8))
        XCTAssertEqual(try Message(old), .attached(AttachedReply(session: id, created: false)))
        XCTAssertThrowsError(try Message(Frame(.stopFollow, [1])))
        XCTAssertThrowsError(try Message(Frame(.detach, [0])))
        // A signal travels by name; one outside the set fails to decode.
        let bad = Frame(.signal, Array(#"{"session":"6F2B4C7E-0D7A-4C38-9E51-6A8E2F0B9C11","signal":"stop"}"#.utf8))
        XCTAssertThrowsError(try Message(bad))
        XCTAssertEqual(SessionSignal.allCases.map(\.number), [SIGINT, SIGQUIT, SIGTERM, SIGHUP, SIGKILL])
    }

    func testOpenJSONUsesTheDocumentedKeys() throws {
        let json = #"{"session":"6F2B4C7E-0D7A-4C38-9E51-6A8E2F0B9C11","create":{"cwd":"/","cols":80,"rows":24,"termProgramVersion":"0.1.0"}}"#
        let message = try Message(Frame(.open, Array(json.utf8)))
        guard case .open(let request) = message else { return XCTFail("not an open") }
        XCTAssertEqual(request.session.uuidString, "6F2B4C7E-0D7A-4C38-9E51-6A8E2F0B9C11")
        XCTAssertEqual(request.create?.cols, 80)
        XCTAssertNil(request.create?.argv)
        // A client from before the locale field sends none, and one without a locale writes no key.
        XCTAssertNil(request.create?.locale)
        let plain = try Message.open(OpenRequest(session: session, create: .init(
            cwd: "/", cols: 80, rows: 24, termProgramVersion: "0.1.0"))).frame.payload
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("locale"))
        let withLocale = try Message.open(OpenRequest(session: session, create: .init(
            cwd: "/", cols: 80, rows: 24, termProgramVersion: "0.1.0", locale: ["LANG": "he_IL.UTF-8"]))).frame.payload
        XCTAssertTrue(String(decoding: withLocale, as: UTF8.self).contains(#""locale":{"LANG":"he_IL.UTF-8"}"#))
        XCTAssertEqual(try Message(Frame(.open, withLocale)), .open(OpenRequest(session: session, create: .init(
            cwd: "/", cols: 80, rows: 24, termProgramVersion: "0.1.0", locale: ["LANG": "he_IL.UTF-8"]))))
    }

    func testOnlyPlainLocaleVariablesAreKept() {
        for key in ["LANG", "LC_ALL", "LC_CTYPE", "LC_MESSAGES", "LC_TIME", "LC_PAPER"] {
            XCTAssertTrue(OpenRequest.Create.isLocaleKey(key), key)
        }
        for key in ["PATH", "LC_", "LC_lower", "LANGUAGE", "lang", "LC_ALL=", "LC-ALL", "DYLD_LC_ALL", "BASH_ENV", "",
                    "LC_TERMINAL", "LC_TERMINAL_VERSION", "LC_PAPER_SIZE", "LC_ALL_"] {
            XCTAssertFalse(OpenRequest.Create.isLocaleKey(key), key)
        }
        for value in ["he_IL.UTF-8", "en_US.UTF-8", "C", "POSIX", "C.UTF-8", "sr_RS@latin", "ca_ES.UTF-8@valencia", "zh_Hant_TW.Big5"] {
            XCTAssertTrue(OpenRequest.Create.isLocaleValue(value), value)
        }
        for value in ["../x", "a\nb", "", " en_US", "en_US.UTF-8 ", "/usr/share/locale/x", "en_US..UTF-8", "en_US.UTF-8.x",
                      "en@x.UTF-8", "_US", "1en", "en_US.UTF-8@", "$(id)", "en;rm", String(repeating: "a", count: 65)] {
            XCTAssertFalse(OpenRequest.Create.isLocaleValue(value), value.debugDescription)
        }
        let create = OpenRequest.Create(cwd: "/", cols: 80, rows: 24, termProgramVersion: "0", locale: [
            "LANG": "he_IL.UTF-8", "LC_TIME": "en_GB.UTF-8", "PATH": "/evil", "LC_ALL": "../x", "LC_CTYPE": "a\nb",
        ])
        XCTAssertEqual(create.checkedLocale.kept, ["LANG": "he_IL.UTF-8", "LC_TIME": "en_GB.UTF-8"])
        XCTAssertEqual(create.checkedLocale.dropped, ["LC_ALL", "LC_CTYPE", "PATH"])
        XCTAssertEqual(OpenRequest.Create(cwd: "/", cols: 80, rows: 24, termProgramVersion: "0").checkedLocale.kept, [:])
    }

    // MARK: XPC transport

    func testTheAgentNamesComeFromItsPlist() {
        let label = "app.usecoral.Terminal.pty-host.debug"
        let agent = HostAgent(plist: ["Label": label, "MachServices": [label + ".app": true]])
        XCTAssertEqual(agent?.appService, label + ".app")
        XCTAssertEqual(agent?.plistName, label + ".plist")
        // A plist from before T4.1 also names coral-attach's; the app's is all that counts.
        XCTAssertEqual(HostAgent(plist: ["Label": label, "MachServices": [label + ".app": true, label + ".attach": true]]),
                       agent)
        // The app's name must be advertised, under the label.
        XCTAssertNil(HostAgent(plist: ["Label": label, "MachServices": [label + ".attach": true]]))
        XCTAssertNil(HostAgent(plist: ["Label": label, "MachServices": ["other.app": true]]))
        XCTAssertNil(HostAgent(plist: ["MachServices": [".app": true]]))
        // Only labels under the release one.
        XCTAssertNil(HostAgent(plist: ["Label": "com.other", "MachServices": ["com.other.app": true]]))
        XCTAssertNil(HostAgent(bundlePath: "/nonexistent.app"))
    }

    func testOnlyLaunchdStartingTheJobCountsAsTheAgent() {
        let agent = HostAgent(label: "app.usecoral.Terminal.pty-host")
        XCTAssertTrue(agent.launchedThisProcess(environment: ["XPC_SERVICE_NAME": agent.label], parent: 1))
        XCTAssertFalse(agent.launchedThisProcess(environment: ["XPC_SERVICE_NAME": agent.label], parent: 4242))
        XCTAssertFalse(agent.launchedThisProcess(environment: ["XPC_SERVICE_NAME": "application.app.usecoral.Terminal.1.2"], parent: 1))
        XCTAssertFalse(agent.launchedThisProcess(environment: [:], parent: 1))
    }

    func testRequirementStrings() {
        XCTAssertEqual(CodeRequirement.team(HostIdentity.hostID),
                       #"anchor apple generic and certificate leaf[subject.OU] = "L5LZ6NU65K" and identifier "app.usecoral.Terminal.pty-host""#)
        XCTAssertEqual(CodeRequirement.cdhash("0a1b", identifier: HostIdentity.hostID),
                       #"identifier "app.usecoral.Terminal.pty-host" and cdhash H"0a1b""#)
        for text in [CodeRequirement.team(HostIdentity.appID), CodeRequirement.cdhash(String(repeating: "0a", count: 20), identifier: "x")] {
            XCTAssertEqual(CodeRequirement.validated(text), text)
        }
        XCTAssertNotNil(CodeRequirement.parseError("identifier \"x\" and ("))
        XCTAssertNil(CodeRequirement.validated("not a requirement"))
        XCTAssertNil(CodeRequirement.forPeer(identifier: "x", path: "/nonexistent", selfHasTeam: false))
        XCTAssertEqual(CodeRequirement.forPeer(identifier: "x", path: "/nonexistent", selfHasTeam: true), CodeRequirement.team("x"))
    }

    func testAStreamPairIsConnectedAndCloseOnExec() throws {
        let pair = try XCTUnwrap(HostXPC.streamPair())
        defer { close(pair.mine); close(pair.theirs) }
        for fd in [pair.mine, pair.theirs] { XCTAssertEqual(fcntl(fd, F_GETFD) & FD_CLOEXEC, FD_CLOEXEC) }
        try writeAll(pair.theirs, try Message.hello(version: 3).encoded())
        XCTAssertEqual(try HostConnection(fd: dup(pair.mine)).receive(timeout: 2), .hello(version: 3))
    }

    func testHeaderPlusPayloadIsTheEncodedFrame() throws {
        for payload in [[], [0x41], Array(0...255), [UInt8](repeating: 7, count: 64 * 1024)] as [[UInt8]] {
            var header = [UInt8](repeating: 0, count: Frame.headerSize)
            try header.withUnsafeMutableBytes { try Frame.writeHeader(.output, payloadCount: payload.count, to: $0.baseAddress!) }
            XCTAssertEqual(header + payload, try Message.output(payload).encoded())
        }
        var header = [UInt8](repeating: 0, count: Frame.headerSize)
        XCTAssertThrowsError(try header.withUnsafeMutableBytes {
            try Frame.writeHeader(.output, payloadCount: Frame.maxLength, to: $0.baseAddress!)
        }) { XCTAssertEqual($0 as? ProtocolError, .tooLarge(Frame.maxLength + 1)) }
    }

    func testCustomCommandsNeedOverrides() {
        let plain = OpenRequest.Create(cwd: "/", cols: 80, rows: 24, termProgramVersion: "0.1.0")
        var withArgv = plain
        withArgv.argv = ["/bin/sh"]
        var withEnv = plain
        withEnv.env = [:]
        XCTAssertNil(plain.refusal(allowsOverrides: false))
        XCTAssertEqual(withArgv.refusal(allowsOverrides: false), "Custom commands aren't allowed")
        XCTAssertEqual(withEnv.refusal(allowsOverrides: false), "Custom commands aren't allowed")
        for create in [plain, withArgv, withEnv] { XCTAssertNil(create.refusal(allowsOverrides: true)) }
    }

    /// R.5: a moment as whole milliseconds since 1970, whatever the date.
    func testASinceHoldsAnyDate() {
        let session = UUID()
        let since = Date(timeIntervalSince1970: 1_794_000_000.123)
        XCTAssertEqual(AgentSinceEvent(seq: 1, session: session, since: since).milliseconds, 1_794_000_000_123)
        XCTAssertEqual(AgentSinceEvent(seq: 1, session: session, milliseconds: 1_794_000_000_123).since.timeIntervalSince1970,
                       1_794_000_000.123, accuracy: 0.0005)
        XCTAssertEqual(AgentSinceEvent(seq: 1, session: session, since: .distantPast).milliseconds, 0)
        XCTAssertEqual(AgentSinceEvent(seq: 1, session: session, since: Date(timeIntervalSince1970: .infinity)).milliseconds, 0)
        XCTAssertEqual(AgentSinceEvent(seq: 1, session: session, since: Date(timeIntervalSince1970: .nan)).milliseconds, 0)
        XCTAssertEqual(AgentSinceEvent(seq: 1, session: session, since: Date(timeIntervalSince1970: 1e30)).milliseconds,
                       UInt64(9e18))
    }

    func testVersionMismatchMessage() {
        XCTAssertEqual(TerminalKit.versionMismatchMessage(host: 2, client: 1),
                       "Coral Terminal's session host is version 2, this client is 1")
        XCTAssertEqual(TerminalKit.protocolVersion, 17)
        XCTAssertEqual(TerminalKit.minimumVersion, 1)
    }
}

final class SocketTests: XCTestCase {
    /// T1.1: on the socket, a team-signed build requires the peer's signature; an ad-hoc build only its path. This test
    /// process is ad-hoc, so as a "team" build it is refused, and as an ad-hoc one it passes on its path alone.
    func testSignedPeerChecksTheSignatureOnlyInTeamBuilds() throws {
        var fds: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        defer { fds.forEach { close($0) } }
        let me = try XCTUnwrap(HostSocket.peerToken(fds[0]).flatMap(HostSocket.processPath(token:)))
        XCTAssertNil(SignedPeer.refusal(fd: fds[0], executable: me, identifier: "app.usecoral.Terminal", name: "app",
                                        pinned: false, hasTeam: false))
        XCTAssertEqual(SignedPeer.refusal(fd: fds[0], executable: me, identifier: "app.usecoral.Terminal", name: "app",
                                          pinned: false, hasTeam: true), "its signature isn't this bundle's app")
        XCTAssertEqual(SignedPeer.refusal(fd: fds[0], executable: "/bin/sh", identifier: "x", name: "app",
                                          pinned: false, hasTeam: false), "not this bundle's app", "the path still counts")
        XCTAssertEqual(SignedPeer.refusal(fd: -1, executable: me, identifier: "x", name: "app"), "no peer audit token")
    }

    /// T0.14: each host's hook socket sits beside its session socket, and the agent's never shares a name with the
    /// socket host's of the same copy.
    func testHookPathsPerHost() {
        let run = "/Users/x/Library/Application Support/Coral Terminal/run"
        XCTAssertEqual(HostSocket.hookPath(hostSocket: run + "/pty-host-1a2b3c4d.sock", agent: false), run + "/hook-1a2b3c4d.sock")
        XCTAssertEqual(HostSocket.hookPath(hostSocket: run + "/pty-host-1a2b3c4d.sock", agent: true),
                       run + "/hook-agent-1a2b3c4d.sock")
        XCTAssertEqual(HostSocket.hookPath(hostSocket: "/tmp/t/h.sock", agent: false), "/tmp/t/hook-h.sock")
        for name in ["hook.sock", "hook-1a2b.sock", "hook-agent-1a2b.sock"] { XCTAssertTrue(HostSocket.isHookSocketName(name), name) }
        for name in ["hook-.sock", "pty-host-1a2b.sock", "hooks.sock", "hook-1a2b.sock.lock", "relay.sock"] {
            XCTAssertFalse(HostSocket.isHookSocketName(name), name)
        }
    }

    func testEachBuildGetsItsOwnStableSocket() {
        let a = HostSocket.buildPath(bundlePath: "/tmp/a/Coral Terminal.app")
        XCTAssertEqual(a, HostSocket.buildPath(bundlePath: "/tmp/a/Coral Terminal.app"))
        XCTAssertNotEqual(a, HostSocket.buildPath(bundlePath: "/tmp/b/Coral Terminal.app"))
        XCTAssertNotEqual(a, HostSocket.defaultPath())
        XCTAssertTrue(a.hasSuffix(".sock"))
        XCTAssertEqual((a as NSString).deletingLastPathComponent, (HostSocket.defaultPath() as NSString).deletingLastPathComponent)
    }

    func testPathLengthLimit() throws {
        XCTAssertEqual(HostSocket.maxPathBytes, 103)
        let fits = "/" + String(repeating: "a", count: 102)
        XCTAssertNoThrow(try HostSocket.address(for: fits))
        let tooLong = fits + "a"
        XCTAssertThrowsError(try HostSocket.address(for: tooLong)) {
            XCTAssertEqual($0 as? SocketError, .pathTooLong(path: tooLong, bytes: 104))
            XCTAssertTrue(String(describing: $0).contains("over the 103-byte limit"))
        }
        // The limit is in bytes, not characters.
        XCTAssertThrowsError(try HostSocket.address(for: "/" + String(repeating: "é", count: 52)))
        XCTAssertThrowsError(try HostSocket.connect(to: tooLong, expectedListener: "/usr/bin/true"))
    }

    func testDefaultPath() {
        let path = HostSocket.defaultPath()
        XCTAssertTrue(path.hasSuffix("/Library/Application Support/Coral Terminal/run/pty-host.sock"))
        XCTAssertNoThrow(try HostSocket.address(for: path))
    }

    func testOnlyTheSameUserIsAllowed() {
        XCTAssertTrue(HostSocket.isAllowedPeer(uid: 501, ownUID: 501))
        XCTAssertFalse(HostSocket.isAllowedPeer(uid: 502, ownUID: 501))
        XCTAssertFalse(HostSocket.isAllowedPeer(uid: 0, ownUID: 501))
        XCTAssertFalse(HostSocket.isAllowedPeer(uid: 501, ownUID: 0))
        XCTAssertTrue(HostSocket.isAllowedPeer(uid: getuid()))
    }

    func testPeerUIDOfAConnectedSocket() {
        var fds: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        defer { fds.forEach { close($0) } }
        XCTAssertEqual(HostSocket.peerUID(fds[0]), getuid())
        XCTAssertNil(HostSocket.peerUID(-1))
    }

    func testRunDirectoryIsCreatedAndTightened() throws {
        let base = NSTemporaryDirectory() + "tk-\(UUID().uuidString.prefix(8))"
        defer { try? FileManager.default.removeItem(atPath: base) }
        let run = base + "/nested/run"
        try HostSocket.prepareDirectory(run)
        XCTAssertEqual(mode(run), 0o700)
        chmod(run, 0o755)
        try HostSocket.prepareDirectory(run)
        XCTAssertEqual(mode(run), 0o700)
        let file = base + "/file"
        FileManager.default.createFile(atPath: file, contents: nil)
        XCTAssertThrowsError(try HostSocket.prepareDirectory(file))
        let link = base + "/link"
        symlink(run, link)
        XCTAssertThrowsError(try HostSocket.prepareDirectory(link))
        // Through a parent that is a file, nothing is created.
        XCTAssertThrowsError(try HostSocket.prepareDirectory(file + "/run"))
        XCTAssertThrowsError(try HostSocket.prepareDirectory("relative/run"))
    }

    func testExistingAncestorsKeepTheirMode() throws {
        let base = NSTemporaryDirectory() + "tk-\(UUID().uuidString.prefix(8))"
        defer { try? FileManager.default.removeItem(atPath: base) }
        let parent = base + "/Coral Terminal"
        XCTAssertEqual(mkdir(base, 0o755), 0)
        XCTAssertEqual(mkdir(parent, 0o755), 0)
        chmod(base, 0o755)
        chmod(parent, 0o755)
        try HostSocket.prepareDirectory(parent + "/run")
        XCTAssertEqual(mode(parent + "/run"), 0o700)
        XCTAssertEqual(mode(parent), 0o755)
        XCTAssertEqual(mode(base), 0o755)
        // An ancestor reached through a symlink is fine; only the leaf must be a real folder.
        let alias = base + "/alias"
        symlink(parent, alias)
        try HostSocket.prepareDirectory(alias + "/run")
        XCTAssertEqual(mode(parent), 0o755)
    }

    func testConnectAcceptsOnlyTheExpectedListener() throws {
        var template = Array((NSTemporaryDirectory() + "tk.XXXXXX").utf8CString)
        let dir = try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) })
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = dir + "/s.sock"
        let listener = try listen(at: path)
        defer { close(listener) }
        // This test process listens, so its own executable is the one listener that passes. Another user's
        // listener can't be set up in a test; that rule is covered by testOnlyTheSameUserIsAllowed.
        let own = try XCTUnwrap(ownExecutable())
        let fd = try HostSocket.connect(to: path, expectedListener: own)
        close(fd)
        // A same-user listener that isn't the host's executable is refused, and callers take it as no host.
        XCTAssertThrowsError(try HostSocket.connect(to: path, expectedListener: "/usr/bin/true")) { error in
            XCTAssertEqual(error as? SocketError, .unverifiedListener(path: path))
            XCTAssertTrue(HostSocket.isNoHost(error))
        }
        XCTAssertThrowsError(try HostSocket.connect(to: path, expectedListener: dir + "/missing"))
        XCTAssertThrowsError(try HostSocket.connect(to: dir + "/none.sock", expectedListener: own)) { error in
            XCTAssertTrue(HostSocket.isNoHost(error))
        }
        XCTAssertFalse(HostSocket.isNoHost(SocketError.pathTooLong(path: path, bytes: 200)))
        XCTAssertTrue(SocketError.foreignListener(path: path).description.contains("Another user's process"))
    }

    /// The audit token pins the pid's version: once the peer execs, a token taken before the exec no longer
    /// resolves, while a lookup by pid would name the new program. Exec bumps the version on macOS 26.
    func testPeerExecutableFailsOnceThePeerExecs() throws {
        var template = Array("/tmp/tk.XXXXXX".utf8CString)
        let dir = try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) })
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = dir + "/s.sock"
        let listener = try listen(at: path)
        defer { close(listener) }
        // perl connects, waits for one byte, then execs sleep with the socket still open.
        let script = "use Socket; $^F = 255; socket(S, PF_UNIX, SOCK_STREAM, 0) or die; "
            + "connect(S, pack_sockaddr_un($ARGV[0])) or die; sysread(S, $b, 1); exec '/bin/sleep', '10'"
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        child.arguments = ["-e", script, path]
        try child.run()
        defer { child.terminate(); child.waitUntilExit() }
        let fd = accept(listener, nil, nil)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout<audit_token_t>.size)
        XCTAssertEqual(getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size), 0)
        let perl = try XCTUnwrap(HostSocket.peerExecutable(fd))
        XCTAssertNotEqual(perl, "/bin/sleep")
        let before = token.val.7

        XCTAssertEqual(write(fd, "x", 1), 1)
        let pid = child.processIdentifier
        let deadline = Date().addingTimeInterval(5)
        while pidPath(pid) != "/bin/sleep" && Date() < deadline { usleep(10_000) }
        XCTAssertEqual(pidPath(pid), "/bin/sleep")
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        XCTAssertLessThanOrEqual(proc_pidpath_audittoken(&token, &buf, UInt32(buf.count)), 0)
        // A fresh token names what runs now, with a newer version.
        var after = audit_token_t()
        XCTAssertEqual(getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &after, &size), 0)
        XCTAssertNotEqual(after.val.7, before)
        XCTAssertEqual(HostSocket.peerExecutable(fd), "/bin/sleep")
    }

    func testShellStartupVariablesAreRecognized() {
        XCTAssertTrue(Shell.isStartupVariable("BASH_ENV"))
        XCTAssertTrue(Shell.isStartupVariable("ENV"))
        XCTAssertTrue(Shell.isStartupVariable("SHELLOPTS"))
        XCTAssertTrue(Shell.isStartupVariable("BASHOPTS"))
        XCTAssertTrue(Shell.isStartupVariable("PROMPT_COMMAND"))
        XCTAssertTrue(Shell.isStartupVariable("BASH_FUNC_exec%%"))
        XCTAssertFalse(Shell.isStartupVariable("PATH"))
        XCTAssertFalse(Shell.isStartupVariable("ENVIRONMENT"))
    }

    /// On a dictionary, not this process's environment: unsetenv in a test process that runs other threads isn't safe.
    func testShellStartupVariablesAreScrubbed() {
        let environment = [
            "BASH_ENV": "/tmp/x", "ENV": "/tmp/x", "SHELLOPTS": "xtrace", "BASHOPTS": "extglob", "PROMPT_COMMAND": "x",
            "BASH_FUNC_exec%%": "() { :; }", "PATH": "/usr/bin:/bin", "ENVIRONMENT": "kept", "CORAL_TK_KEPT": "1",
        ]
        XCTAssertEqual(Shell.withoutStartupVariables(environment),
                       ["PATH": "/usr/bin:/bin", "ENVIRONMENT": "kept", "CORAL_TK_KEPT": "1"])
        XCTAssertEqual(Shell.withoutStartupVariables([:]), [:])
    }

    func testTranslocatedBundlesAreRecognized() {
        XCTAssertTrue(HostSocket.isTranslocated(bundlePath:
            "/private/var/folders/xy/abc/T/AppTranslocation/0F1E2D3C-4B5A-6978-8796-A5B4C3D2E1F0/d/Coral Terminal.app"))
        XCTAssertFalse(HostSocket.isTranslocated(bundlePath: "/Applications/Coral Terminal.app"))
        XCTAssertFalse(HostSocket.isTranslocated(bundlePath: "/Users/me/NotAppTranslocation/Coral Terminal.app"))
    }

    /// A burst of closes with no host waits once: the ones queued behind a close that waited in vain try once,
    /// until the note is 5 s old or a host answers.
    func testOnlyTheFirstClientOfABurstWaitsForAMissingHost() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        var note = HostWaitNote()
        XCTAssertEqual(note.wait(full: 4, now: start), 4)
        note.record(foundHost: false, waited: 4, now: start)
        XCTAssertEqual(note.wait(full: 4, now: start.addingTimeInterval(0.1)), 0)
        // A quick try that found nothing doesn't extend the note.
        note.record(foundHost: false, waited: 0, now: start.addingTimeInterval(4.9))
        XCTAssertEqual(note.wait(full: 4, now: start.addingTimeInterval(4.9)), 0)
        XCTAssertEqual(note.wait(full: 4, now: start.addingTimeInterval(5)), 4)
        // A clock set back doesn't keep the note forever.
        XCTAssertEqual(note.wait(full: 4, now: start.addingTimeInterval(-1)), 4)
        note.record(foundHost: true, waited: 0, now: start.addingTimeInterval(1))
        XCTAssertNil(note.noHostSince)
        XCTAssertEqual(note.wait(full: 4, now: start.addingTimeInterval(1)), 4)
    }

    /// A client greets with the lowest version it needs and takes any host at least that new: a version 1 client is
    /// served by a host that answers hello(1), and a watch (version 2) refuses that host with both versions named.
    func testOpenGreetsWithTheVersionItNeedsAndRefusesAnOlderHost() throws {
        var template = Array((NSTemporaryDirectory() + "tk.XXXXXX").utf8CString)
        let dir = try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) })
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = dir + "/s.sock"
        let listener = try listen(at: path)
        defer { close(listener) }
        let own = try XCTUnwrap(ownExecutable())
        let greetings = OldHost.serve(listener, clients: 3)

        XCTAssertThrowsError(try HostConnection.open(path: path, expectedListener: own, version: 2)) { error in
            XCTAssertEqual(error as? HostConnectionError,
                           .host("Coral Terminal's session host is version 1, this client is 2"))
        }
        let v1 = try HostConnection.open(path: path, expectedListener: own)
        v1.close()
        let explicit = try HostConnection.open(path: path, expectedListener: own, version: 1)
        explicit.close()
        XCTAssertEqual(greetings.wait(), [2, 1, 1])
    }

    /// A list or scrollback needs a version 3 host: an older one is refused at hello with both versions named, before
    /// any request goes out, so nothing waits on an answer that can't come.
    func testListNeedsAVersion3Host() throws {
        var template = Array((NSTemporaryDirectory() + "tk.XXXXXX").utf8CString)
        let dir = try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) })
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = dir + "/s.sock"
        let listener = try listen(at: path)
        defer { close(listener) }
        let own = try XCTUnwrap(ownExecutable())
        let greetings = OldHost.serve(listener, clients: 1)
        let started = Date()
        XCTAssertThrowsError(try HostConnection.open(path: path, expectedListener: own, version: FrameType.list.sinceVersion)) {
            XCTAssertEqual($0 as? HostConnectionError, .host("Coral Terminal's session host is version 1, this client is 3"))
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
        XCTAssertEqual(greetings.wait(), [3])
    }

    private func mode(_ path: String) -> mode_t {
        var info = stat()
        stat(path, &info)
        return info.st_mode & 0o777
    }

    private func listen(at path: String) throws -> Int32 {
        let listener = try HostSocket.makeSocket()
        var addr = try HostSocket.address(for: path)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(Darwin.listen(listener, 4), 0)
        return listener
    }

    private func pidPath(_ pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        return buf.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    private func ownExecutable() -> String? {
        guard let path = pidPath(getpid()), let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }
}

final class HelperTests: XCTestCase {
    func testShellQuoteSurvivesTheShell() throws {
        for word in ["/Applications/Coral Terminal.app/Contents/Helpers/coral-pty-host", "it's", "'", "a'\"b $HOME `x` \\", ""] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = ["--noprofile", "--norc", "-c", "printf %s " + Shell.quote(word)]
            let out = Pipe()
            p.standardOutput = out
            try p.run()
            p.waitUntilExit()
            XCTAssertEqual(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), word)
        }
    }

    func testRingKeepsTheNewestBytes() throws {
        let ring = try SharedRing.create(session: UUID(), capacity: 8)
        func append(_ bytes: [UInt8]) { bytes.withUnsafeBytes { ring.append($0) } }
        append([1, 2, 3])
        XCTAssertEqual(ring.contents(), [1, 2, 3])
        append([4, 5, 6, 7, 8, 9, 10])
        XCTAssertEqual(ring.contents(), [3, 4, 5, 6, 7, 8, 9, 10])
        append([11])
        XCTAssertEqual(ring.contents(), [4, 5, 6, 7, 8, 9, 10, 11])
        append(Array(20..<40))
        XCTAssertEqual(ring.contents(), Array(32..<40))
        XCTAssertEqual(ring.written, 31)
    }

    /// Offsets count every byte ever written, across wraps and oversized writes; reads clip to what is held.
    func testRingReadsByAbsoluteOffset() throws {
        let ring = try SharedRing.create(session: UUID(), capacity: 8)
        func append(_ bytes: [UInt8]) { bytes.withUnsafeBytes { ring.append($0) } }
        XCTAssertEqual(ring.written, 0)
        XCTAssertTrue(ring.bytes(from: 0, limit: 8) == (0, []))
        append([0, 1, 2, 3, 4])
        XCTAssertTrue(ring.bytes(from: 0, limit: 100) == (0, [0, 1, 2, 3, 4]))
        XCTAssertTrue(ring.bytes(from: 2, limit: 2) == (2, [2, 3]))
        XCTAssertTrue(ring.bytes(from: 5, limit: 4) == (5, []))
        XCTAssertTrue(ring.bytes(from: 99, limit: 4) == (5, []), "never past the end")
        XCTAssertTrue(ring.bytes(from: 1, limit: 0) == (1, []))
        XCTAssertTrue(ring.bytes(from: 1, limit: -3) == (1, []))
        // Wraps: bytes 0 to 12 written, 5 to 12 held, stored across the end of the buffer.
        append(Array(5...12))
        XCTAssertEqual(ring.written, 13)
        XCTAssertTrue(ring.bytes(from: 0, limit: 100) == (5, Array(5...12)))
        XCTAssertTrue(ring.bytes(from: 6, limit: 5) == (6, Array(6...10)))
        XCTAssertTrue(ring.bytes(from: 10, limit: 100) == (10, [10, 11, 12]))
    }

    /// A window maps the host's ring, reads the bytes in place and reports how far it got. A window from an earlier
    /// attach (replaced, still running) can't move what the host counts, and nothing a window writes to the shared
    /// `written` changes the host's own count.
    func testRingWindowsOfAnEarlierAttachDontCount() throws {
        let session = UUID()
        let host = try SharedRing.create(session: session, capacity: 16)
        let bytes = Array(UInt8(0)..<10)
        bytes.withUnsafeBytes { host.append($0) }
        host.beginAttach(start: 0)
        let old = try SharedRing.map(fd: dup(host.fd), session: session)
        XCTAssertEqual(old.written, 10)
        XCTAssertEqual(old.pieces(from: 2, to: 6).flatMap { Array($0) }, [2, 3, 4, 5])
        old.setConsumed(6)
        XCTAssertEqual(host.clampedConsumed, 6)
        XCTAssertEqual(host.free, 12)

        host.beginAttach(start: 0)
        let new = try SharedRing.map(fd: dup(host.fd), session: session)
        old.setConsumed(10)
        XCTAssertEqual(host.clampedConsumed, 0, "the replaced window's progress doesn't count")
        new.setConsumed(4)
        XCTAssertEqual(host.clampedConsumed, 4)
        old.setConsumed(9)
        XCTAssertEqual(host.clampedConsumed, 4, "the last value of this attach stands")

        XCTAssertThrowsError(try SharedRing.map(fd: dup(host.fd), session: UUID()), "another session's ring")
        // Past what was written, a value is clamped to it.
        new.setConsumed(99)
        XCTAssertEqual(host.clampedConsumed, 10)
    }

    /// T0.13: a host that adopts a handed-over session's ring keeps its bytes and its count, and its next attach
    /// outnumbers the old host's, so a window of the old host can't move what the new one counts.
    func testAnAdoptedRingKeepsItsBytesCountAndAttach() throws {
        let session = UUID()
        let old = try SharedRing.create(session: session, capacity: 16)
        Array(UInt8(0)..<20).withUnsafeBytes { old.append($0) }
        old.beginAttach(start: 4)
        let staleWindow = try SharedRing.map(fd: dup(old.fd), session: session)

        let adopted = try SharedRing.adopt(fd: dup(old.fd), session: session)
        XCTAssertGreaterThanOrEqual(adopted.fd, 0, "kept for the windows it is handed to")
        XCTAssertEqual(adopted.written, 20)
        XCTAssertEqual(adopted.bytes(from: 0, limit: 64).start, 4, "what the ring still holds")
        XCTAssertEqual(adopted.bytes(from: 0, limit: 64).bytes, Array(4..<20))
        [UInt8(20), 21].withUnsafeBytes { adopted.append($0) }
        XCTAssertEqual(adopted.written, 22)
        XCTAssertEqual(adopted.bytes(from: 18, limit: 64).bytes, [18, 19, 20, 21])

        adopted.beginAttach(start: 22)
        staleWindow.setConsumed(21)
        XCTAssertEqual(adopted.clampedConsumed, 22, "the old host's window doesn't count")
        XCTAssertThrowsError(try SharedRing.adopt(fd: dup(old.fd), session: UUID()), "another session's ring")
    }

    func testTimevalSplitsSecondsAndMicroseconds() throws {
        for (seconds, sec, usec) in [(1.0, 1, 0), (0.25, 0, 250_000), (2.5, 2, 500_000), (0, 0, 0), (-1, 0, 0),
                                     (0.9999999, 0, 999_999)] as [(Double, Int, Int32)] {
            let t = timeval(seconds: seconds)
            XCTAssertEqual(t.tv_sec, sec, "\(seconds)")
            XCTAssertEqual(t.tv_usec, usec, "\(seconds)")
        }
        // The kernel takes it: a timeval of 1 s written as 1,000,000 µs fails with EDOM.
        var fds: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        defer { fds.forEach { close($0) } }
        var limit = timeval(seconds: 1)
        XCTAssertEqual(setsockopt(fds[0], SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size)), 0)
        var bad = timeval(tv_sec: 0, tv_usec: 1_000_000)
        XCTAssertNotEqual(setsockopt(fds[0], SOL_SOCKET, SO_SNDTIMEO, &bad, socklen_t(MemoryLayout<timeval>.size)), 0)
    }

    func testReadBufferIsReused() throws {
        var fds: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        defer { fds.forEach { close($0) } }
        let buffer = ReadBuffer(capacity: 16)
        let base = buffer.bytes.baseAddress
        for chunk in [[1, 2, 3], [4, 5]] as [[UInt8]] {
            try writeAll(fds[1], chunk)
            let n = buffer.read(fds[0])
            XCTAssertEqual(Array(buffer.prefix(n)), chunk)
            XCTAssertEqual(buffer.bytes.baseAddress, base)
        }
    }

    func testHostConnectionReadsSplitFrames() throws {
        var fds: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        defer { close(fds[1]) }
        let connection = HostConnection(fd: fds[0])
        let bytes = try Message.error("Attached elsewhere").encoded() + Message.exit(3).encoded()
        try writeAll(fds[1], Array(bytes[..<5]))
        XCTAssertThrowsError(try connection.receive(timeout: 0.05)) {
            XCTAssertEqual($0 as? HostConnectionError, .timedOut)
        }
        try writeAll(fds[1], Array(bytes[5...]))
        XCTAssertEqual(try connection.receive(timeout: 1), .error("Attached elsewhere"))
        XCTAssertEqual(try connection.receive(timeout: 1), .exit(3))
        close(fds[1])
        fds[1] = -1
        XCTAssertNil(try connection.receive(timeout: 1))
    }

    /// `list` and `scrollback` send their request and return the host's answer; a host error, a hang-up, a reply for
    /// another session or a host that never answers each fail instead of waiting.
    func testListAndScrollbackRequestsAndReplies() throws {
        var fds: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        // Both ends close with their connections.
        let connection = HostConnection(fd: fds[0])
        let host = HostConnection(fd: fds[1])
        let session = UUID()
        let info = SessionInfo(id: session, pid: 9, startedAt: 1, attached: true, outputBytes: 3)

        try host.send(.sessions([info]))
        XCTAssertEqual(try connection.list(session), [info])
        XCTAssertEqual(try host.receive(timeout: 1), .list(ListRequest(session: session)))

        let chunk = ScrollbackChunk(session: session, start: 7, bytes: [1, 2, 3])
        try host.send(.scrollbackChunk(chunk))
        XCTAssertEqual(try connection.scrollback(session, from: 2, limit: 10), chunk)
        XCTAssertEqual(try host.receive(timeout: 1), .scrollback(ScrollbackRequest(session: session, from: 2, limit: 10)))

        try host.send(.scrollbackChunk(ScrollbackChunk(session: UUID(), start: 0, bytes: [])))
        XCTAssertThrowsError(try connection.scrollback(session, from: 0)) {
            XCTAssertEqual($0 as? HostConnectionError, .unexpected)
        }
        try host.send(.error("No such session"))
        XCTAssertThrowsError(try connection.scrollback(session, from: 0)) {
            XCTAssertEqual($0 as? HostConnectionError, .host("No such session"))
        }
        try host.send(.output([1]))
        XCTAssertThrowsError(try connection.list()) { XCTAssertEqual($0 as? HostConnectionError, .unexpected) }
        XCTAssertThrowsError(try connection.list(timeout: 0.05)) { XCTAssertEqual($0 as? HostConnectionError, .timedOut) }

        // A host older than version 3 that got a list anyway can't read it and hangs up.
        let hangUp = DispatchWorkItem { host.close() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1, execute: hangUp)
        XCTAssertThrowsError(try connection.list(timeout: 5)) { XCTAssertEqual($0 as? HostConnectionError, .closed) }
        hangUp.wait()
    }
}

final class FlowTests: XCTestCase {
    func testBackpressurePausesOverTheLimitAndResumesAtHalf() {
        var gate = Backpressure(limit: 100)
        XCTAssertFalse(gate.shouldPause(pending: 100))
        XCTAssertFalse(gate.shouldResume(pending: 0), "never paused")
        XCTAssertTrue(gate.shouldPause(pending: 101))
        XCTAssertFalse(gate.shouldPause(pending: 500), "already paused")
        XCTAssertFalse(gate.shouldResume(pending: 51))
        XCTAssertTrue(gate.shouldResume(pending: 50))
        XCTAssertFalse(gate.paused)
        XCTAssertFalse(gate.shouldResume(pending: 0), "resumes once")
    }

    func testWriteQueueKeepsWhatAFullSocketWontTakeAndSendsItLater() throws {
        var fds: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        defer { fds.forEach { close($0) } }
        HostSocket.setNonBlocking(fds[0])
        var queue = WriteQueue()
        let sent = (0..<(4 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 31) }
        queue.append(sent)
        try queue.flush(fds[0])
        XCTAssertGreaterThan(queue.pending, 0, "a socket buffer is far smaller than 4 MiB")
        XCTAssertLessThan(queue.pending, sent.count)

        var got: [UInt8] = []
        var buf = [UInt8](repeating: 0, count: 65536)
        while got.count < sent.count {
            let n = read(fds[1], &buf, buf.count)
            XCTAssertGreaterThan(n, 0)
            got += buf[..<n]
            try queue.flush(fds[0])
        }
        XCTAssertEqual(queue.pending, 0)
        XCTAssertEqual(got, sent)
    }

    func testWriteQueueFailsOnAClosedPeer() throws {
        var fds: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        defer { close(fds[0]) }
        var on: Int32 = 1
        _ = setsockopt(fds[0], SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        close(fds[1])
        var queue = WriteQueue()
        queue.append([1, 2, 3])
        XCTAssertThrowsError(try queue.flush(fds[0]))
    }

    func testPasswordPromptIsCanonicalWithoutEcho() {
        let canon = tcflag_t(ICANON), echo = tcflag_t(ECHO)
        XCTAssertTrue(PasswordPrompt.isPasswordPrompt(localFlags: canon))
        XCTAssertTrue(PasswordPrompt.isPasswordPrompt(localFlags: canon | tcflag_t(ISIG)))
        XCTAssertFalse(PasswordPrompt.isPasswordPrompt(localFlags: canon | echo), "a normal cooked line")
        XCTAssertFalse(PasswordPrompt.isPasswordPrompt(localFlags: 0), "raw mode: zsh's editor, agents' TUIs")
        XCTAssertFalse(PasswordPrompt.isPasswordPrompt(localFlags: echo))
    }

    func testPasswordPromptReadsARealPTY() throws {
        var master: Int32 = -1, slave: Int32 = -1
        XCTAssertEqual(openpty(&master, &slave, nil, nil, nil), 0)
        defer { close(master); close(slave) }
        var t = termios()
        XCTAssertEqual(tcgetattr(slave, &t), 0)
        t.c_lflag |= tcflag_t(ICANON | ECHO)
        XCTAssertEqual(tcsetattr(slave, TCSANOW, &t), 0)
        XCTAssertFalse(PasswordPrompt.isPasswordPrompt(fd: master))
        t.c_lflag &= ~tcflag_t(ECHO)
        XCTAssertEqual(tcsetattr(slave, TCSANOW, &t), 0)
        // The host only has the master side.
        XCTAssertTrue(PasswordPrompt.isPasswordPrompt(fd: master))
        XCTAssertFalse(PasswordPrompt.isPasswordPrompt(fd: -1))
    }
}

/// A version 1 host in this process: answers each of `clients` connections' hello with hello(1) and records the
/// version each greeted with.
private final class OldHost: @unchecked Sendable {
    private let lock = NSLock()
    private var versions: [UInt16] = []
    private let done = DispatchSemaphore(value: 0)

    static func serve(_ listener: Int32, clients: Int) -> OldHost {
        let host = OldHost()
        DispatchQueue.global().async {
            for _ in 0..<clients {
                let fd = accept(listener, nil, nil)
                guard fd >= 0 else { break }
                let peer = HostConnection(fd: fd)
                if case .hello(let version)? = try? peer.receive(timeout: 5) {
                    host.lock.withLock { host.versions.append(version) }
                    try? peer.send(.hello(version: 1))
                }
                // Until the client hangs up.
                _ = try? peer.receive(timeout: 5)
                peer.close()
            }
            host.done.signal()
        }
        return host
    }

    func wait() -> [UInt16] {
        _ = done.wait(timeout: .now() + 10)
        return lock.withLock { versions }
    }
}

/// Version 17: `HookAgent.pi`, sent as `.other` to a client that greeted before it; its process is "pi".
final class PiVersionTests: XCTestCase {
    func testAnOlderClientGetsOtherForPi() throws {
        let session = UUID()
        let state = Message.agentState(AgentStateEvent(seq: 3, session: session, state: .needsYou, agent: .pi))
        XCTAssertEqual(state.forVersion(16), .agentState(AgentStateEvent(seq: 3, session: session, state: .needsYou, agent: .other)))
        XCTAssertEqual(state.forVersion(TerminalKit.piVersion), state)
        let foreground = Message.agentForeground(AgentForegroundEvent(session: session, agent: .pi, folder: "/tmp"))
        guard case .agentForeground(let e) = foreground.forVersion(15) else { return XCTFail() }
        XCTAssertNil(e.agent, "an older host said no agent for pi")
        XCTAssertEqual(HookAgent.antigravity.forVersion(16), .antigravity, "pi's version leaves agy as it was")
        XCTAssertEqual(try Message(try state.frame), state)
    }

    func testThePiProcessIsPi() {
        XCTAssertEqual(FaceAgent(processName: "pi"), .pi)
        XCTAssertEqual(FaceAgent(processName: "/opt/homebrew/bin/pi"), .pi)
        XCTAssertEqual(FaceAgent(processName: "pip"), .shell)
        XCTAssertEqual(FaceAgent(name: "pi"), .pi)
        XCTAssertFalse(FaceActParse.kinds.contains("pi"), "no guard reaches pi, so agents don't start it")
    }
}

/// Version 15: `HookAgent.antigravity`, sent as `.other` to a client that greeted before it.
final class AntigravityVersionTests: XCTestCase {
    func testAnOlderClientGetsOtherForAntigravity() throws {
        let session = UUID()
        let state = Message.agentState(AgentStateEvent(seq: 3, session: session, state: .working, agent: .antigravity))
        XCTAssertEqual(state.forVersion(14), .agentState(AgentStateEvent(seq: 3, session: session, state: .working, agent: .other)))
        XCTAssertEqual(state.forVersion(15), state)
        let foreground = Message.agentForeground(AgentForegroundEvent(session: session, agent: .antigravity, folder: "/tmp"))
        guard case .agentForeground(let e) = foreground.forVersion(8) else { return XCTFail() }
        XCTAssertNil(e.agent, "an older host said no agent for agy")
        XCTAssertNil(e.folder)
        let claude = Message.agentState(AgentStateEvent(seq: 1, session: session, state: .done, agent: .claudeCode))
        XCTAssertEqual(claude.forVersion(4), claude)
        // Round trip at the new value.
        let frame = try state.frame
        XCTAssertEqual(try Message(frame), state)
    }
}
