import Darwin
import Foundation
import os
import XCTest

/// Asks answered exactly once (T0.12 step 2) against a real Debug coral-pty-host from the app
/// under test, on the socket transport with a scratch HOME. The test process is the app, so it may be a source and a
/// client at once, over separate connections. Only the host this test started is stopped.
final class AskTests: XCTestCase {
    private static let host = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/coral-pty-host").path
    private var dir = ""
    private var socketPath = ""
    private var process: Process?

    override func setUpWithError() throws {
        // A short folder: Unix socket paths are limited to 103 bytes.
        var template = Array((NSTemporaryDirectory() + "ca.XXXXXX").utf8CString)
        dir = try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) })
        socketPath = dir + "/h.sock"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Self.host)
        p.arguments = ["--socket", socketPath, "--idle-exit", "0"]
        p.environment = ["HOME": dir, "PATH": "/usr/bin:/bin", "TMPDIR": dir + "/"]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        process = p
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let fd = try? HostSocket.connect(to: socketPath, expectedListener: Self.host) {
                close(fd)
                return
            }
            usleep(20_000)
        }
        XCTFail("coral-pty-host didn't start")
    }

    override func tearDown() {
        if let process, process.isRunning {
            process.terminate()
            process.waitUntilExit()
        }
        try? FileManager.default.removeItem(atPath: dir)
    }

    // MARK: Tests

    /// Two clients answer the same ask 0 to 2 ms apart, 100 times: one `won`, one `already(answered)` naming the
    /// same client every subscriber was told about, one reply at the source (the winner's), never two.
    func testTwoClientsRacingEndWithOneWinner() throws {
        let source = try open()
        let a = try Client(open())
        let b = try Client(open())
        for client in [a, b] { try client.sync(after: 0) }
        var winsByA = 0
        for round in 0..<100 {
            let ask = UUID()
            try source.send(.askRegister(HeldAsk(id: ask, session: UUID(), payload: Array("round \(round)".utf8))))
            for client in [a, b] { try client.waitForOpen(ask) }
            let answers = [a: HeldAskAnswer(answerID: UUID(), askID: ask, reply: Array("A\(round)".utf8)),
                           b: HeldAskAnswer(answerID: UUID(), askID: ask, reply: Array("B\(round)".utf8))]
            let group = DispatchGroup()
            let box = OSAllocatedUnfairLock(initialState: (results: [ObjectIdentifier: AnswerOutcome](), failure: Error?.none))
            for (client, answer) in answers {
                group.enter()
                let delay = UInt32.random(in: 0...2000)
                DispatchQueue.global().async {
                    defer { group.leave() }
                    usleep(delay)
                    do {
                        try client.connection.send(.askAnswer(answer))
                        let outcome = try client.waitForResult(answer.answerID)
                        box.withLock { $0.results[ObjectIdentifier(client)] = outcome }
                    } catch {
                        box.withLock { $0.failure = error }
                    }
                }
            }
            XCTAssertEqual(group.wait(timeout: .now() + 10), .success, "round \(round)")
            let (results, failure) = box.withLock { ($0.results, $0.failure) }
            if let failure { throw failure }
            let ra = try XCTUnwrap(results[ObjectIdentifier(a)])
            let rb = try XCTUnwrap(results[ObjectIdentifier(b)])
            let (winner, loserOutcome) = ra == .won ? (a, rb) : (b, ra)
            XCTAssertTrue((ra == .won) != (rb == .won), "round \(round): exactly one winner, got \(ra) and \(rb)")
            if winner === a { winsByA += 1 }

            // Every subscriber hears the same ending, naming the same client the loser was told about.
            let resolvedA = try a.waitForResolution(ask)
            let resolvedB = try b.waitForResolution(ask)
            XCTAssertEqual(resolvedA.state, .answered)
            XCTAssertEqual(resolvedA, resolvedB, "round \(round)")
            XCTAssertEqual(loserOutcome, .already(.answered, by: resolvedA.by), "round \(round)")

            // One reply at the source, the winner's.
            guard case .askReply(let reply)? = try source.receive(timeout: 5) else { return XCTFail("no reply, round \(round)") }
            XCTAssertEqual(reply, HeldAskReply(askID: ask, reply: answers[winner]!.reply))
        }
        XCTAssertThrowsError(try source.receive(timeout: 0.3), "no second reply") {
            XCTAssertEqual($0 as? HostConnectionError, .timedOut)
        }
        // Both clients won some: the race was real, not one side always first.
        XCTAssertGreaterThan(winsByA, 0)
        XCTAssertLessThan(winsByA, 100)
    }

    /// A client that answers and disconnects before its result, 10 times: the answer the host took stands. The source
    /// got it, a client that syncs afterwards sees the ask answered, a late answer gets `already`, and the same answer
    /// id sent again from a new connection gets the result it had (`won`).
    func testAClientKilledAfterAnsweringStillWins() throws {
        let source = try open()
        for run in 0..<10 {
            let ask = UUID()
            let before = try Client(open())
            let lastSeq = try before.sync(after: 0)
            try source.send(.askRegister(HeldAsk(id: ask, session: UUID(), payload: [])))
            try before.waitForOpen(ask)
            let answer = HeldAskAnswer(answerID: UUID(), askID: ask, reply: Array("kill \(run)".utf8))
            let killed = try open()
            try killed.send(.askAnswer(answer))
            killed.close()

            guard case .askReply(let reply)? = try source.receive(timeout: 5) else { return XCTFail("no reply, run \(run)") }
            XCTAssertEqual(reply.reply, answer.reply)
            let late = try Client(open())
            _ = try late.sync(after: lastSeq)
            let resolution = try late.waitForResolution(ask)
            XCTAssertEqual(resolution.state, .answered)
            try late.connection.send(.askAnswer(HeldAskAnswer(answerID: UUID(), askID: ask, reply: [])))
            XCTAssertEqual(try late.waitForResult(nil), .already(.answered, by: resolution.by))
            let again = try Client(open())
            try again.connection.send(.askAnswer(answer))
            XCTAssertEqual(try again.waitForResult(answer.answerID), .won, "the same answer id, the same result")
            XCTAssertEqual(try before.waitForResolution(ask), resolution)
        }
        XCTAssertThrowsError(try source.receive(timeout: 0.3), "one reply per ask") {
            XCTAssertEqual($0 as? HostConnectionError, .timedOut)
        }
    }

    /// A half-written answer is dropped: the ask stays open and the next answer wins.
    func testAHalfWrittenAnswerIsDropped() throws {
        let source = try open()
        let watcher = try Client(open())
        _ = try watcher.sync(after: 0)
        let ask = UUID()
        try source.send(.askRegister(HeldAsk(id: ask, session: UUID(), payload: [])))
        try watcher.waitForOpen(ask)
        let half = try open()
        let frame = try Message.askAnswer(HeldAskAnswer(answerID: UUID(), askID: ask, reply: Array("half".utf8))).encoded()
        try writeAll(half.fd, Array(frame.prefix(frame.count / 2)))
        half.close()
        // lint: allow sleep-then-assert: lets the host read the half frame before the next answer; no signal to poll
        usleep(200_000)
        let next = HeldAskAnswer(answerID: UUID(), askID: ask, reply: Array("whole".utf8))
        try watcher.connection.send(.askAnswer(next))
        XCTAssertEqual(try watcher.waitForResult(next.answerID), .won)
        guard case .askReply(let reply)? = try source.receive(timeout: 5) else { return XCTFail("no reply") }
        XCTAssertEqual(reply.reply, Array("whole".utf8))
    }

    /// The source hangs up 0 to 2 ms around a client's answer, 10 times: the client's result and what every subscriber
    /// heard agree. Either the answer won (and the ask is answered), or the source went first (withdrawn, by the
    /// source) or at the same instant (lost); never won and withdrawn at once.
    func testTheSourceLeavingWhileAnAnswerIsSentEndsOneWay() throws {
        let watcher = try Client(open())
        _ = try watcher.sync(after: 0)
        var seen: Set<String> = []
        for run in 0..<10 {
            let source = try open()
            let client = try Client(open())
            _ = try client.sync(after: 0)
            let ask = UUID()
            try source.send(.askRegister(HeldAsk(id: ask, session: UUID(), payload: [])))
            try client.waitForOpen(ask)
            try watcher.waitForOpen(ask)
            let answer = HeldAskAnswer(answerID: UUID(), askID: ask, reply: [])
            let delay = UInt32.random(in: 0...2000)
            let closer = DispatchQueue.global()
            let done = DispatchSemaphore(value: 0)
            closer.async {
                usleep(delay)
                source.close()
                done.signal()
            }
            usleep(UInt32.random(in: 0...2000))
            try client.connection.send(.askAnswer(answer))
            let outcome = try client.waitForResult(answer.answerID)
            done.wait()
            // The last ending every subscriber heard for this ask.
            let final = try watcher.lastResolution(ask, settle: 0.3)
            XCTAssertEqual(try client.lastResolution(ask, settle: 0.1).state, final.state, "run \(run)")
            switch outcome {
            case .won:
                XCTAssertEqual(final.state, .answered, "run \(run)")
                seen.insert("won")
            case .already(.withdrawn, let by):
                XCTAssertEqual(by, 0, "run \(run): withdrawn by the source")
                XCTAssertEqual(final.state, .withdrawn, "run \(run)")
                seen.insert("withdrawn")
            case .lost:
                XCTAssertEqual(final.state, .lost, "run \(run)")
                seen.insert("lost")
            default:
                XCTFail("run \(run): \(outcome)")
            }
        }
        print("source-leaving outcomes seen: \(seen.sorted())")
    }

    /// One session holds at most 16 open asks: the next one isn't held, while another session's still is.
    func testOpenAsksAreCappedPerSession() throws {
        let source = try open()
        let watcher = try Client(open())
        try watcher.sync(after: 0)
        let session = UUID()
        for _ in 0..<16 {
            let ask = UUID()
            try source.send(.askRegister(HeldAsk(id: ask, session: session, payload: [])))
            try watcher.waitForOpen(ask)
        }
        let over = UUID(), elsewhere = UUID()
        try source.send(.askRegister(HeldAsk(id: over, session: session, payload: [])))
        try source.send(.askRegister(HeldAsk(id: elsewhere, session: UUID(), payload: [])))
        try watcher.waitForOpen(elsewhere)
        XCTAssertFalse(watcher.saw { if case .askOpen(let e) = $0 { e.id == over } else { false } },
                       "registered first, so it would have come first")
    }

    /// The app's link to asks doesn't keep a host with no session running: it exits idle as with no client at all.
    func testAnAskSubscriberDoesntKeepTheHost() throws {
        let path = dir + "/i.sock"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Self.host)
        p.arguments = ["--socket", path, "--idle-exit", "1"]
        p.environment = ["HOME": dir, "PATH": "/usr/bin:/bin", "TMPDIR": dir + "/"]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        defer { if p.isRunning { p.terminate(); p.waitUntilExit() } }
        var link: HostConnection?
        let deadline = Date().addingTimeInterval(5)
        while link == nil, Date() < deadline {
            link = try? HostConnection.open(path: path, expectedListener: Self.host, version: FrameType.askSync.sinceVersion)
            if link == nil { usleep(20_000) }
        }
        let client = Client(try XCTUnwrap(link, "coral-pty-host didn't start"))
        try client.sync(after: 0)
        let exited = Date().addingTimeInterval(5)
        while p.isRunning, Date() < exited { usleep(50_000) }
        XCTAssertFalse(p.isRunning, "exited idle with only the subscriber connected")
    }

    // MARK: Harness

    private func open() throws -> HostConnection {
        try HostConnection.open(path: socketPath, expectedListener: Self.host, version: FrameType.askSync.sinceVersion)
    }
}

/// One subscribed client, reading on whichever thread calls it, keeping what it read but didn't need yet.
private final class Client: Hashable, @unchecked Sendable {
    let connection: HostConnection
    private var kept: [Message] = []

    init(_ connection: HostConnection) { self.connection = connection }

    static func == (l: Client, r: Client) -> Bool { l === r }
    func hash(into h: inout Hasher) { h.combine(ObjectIdentifier(self)) }

    /// Subscribes and returns the sequence number the sync ended at.
    @discardableResult
    func sync(after lastSeq: UInt64) throws -> UInt64 {
        try connection.send(.askSync(lastSeq: lastSeq))
        guard case .askSynced(let seq) = try next(where: { if case .askSynced = $0 { true } else { false } }) else {
            throw HostConnectionError.unexpected
        }
        return seq
    }

    func waitForOpen(_ ask: UUID) throws {
        _ = try next(where: { if case .askOpen(let e) = $0 { e.id == ask } else { false } })
    }

    /// Whether a message read but not yet taken matches.
    func saw(_ match: (Message) -> Bool) -> Bool { kept.contains(where: match) }

    func waitForResult(_ answerID: UUID?) throws -> AnswerOutcome {
        let m = try next(where: { if case .askResult(let r) = $0 { answerID == nil || r.answerID == answerID } else { false } })
        guard case .askResult(let r) = m else { throw HostConnectionError.unexpected }
        return r.outcome
    }

    func waitForResolution(_ ask: UUID) throws -> HeldAskResolution {
        let m = try next(where: { if case .askResolved(let r) = $0 { r.askID == ask } else { false } })
        guard case .askResolved(let r) = m else { throw HostConnectionError.unexpected }
        return r
    }

    /// The last resolution of `ask` heard within `settle` seconds of the first (an answered ask the source turned out
    /// to have left becomes lost as a second event).
    func lastResolution(_ ask: UUID, settle: TimeInterval) throws -> HeldAskResolution {
        var last = try waitForResolution(ask)
        while let i = kept.firstIndex(where: { if case .askResolved(let r) = $0 { r.askID == ask } else { false } }) {
            if case .askResolved(let r) = kept.remove(at: i) { last = r }
        }
        let deadline = Date().addingTimeInterval(settle)
        while Date() < deadline {
            guard let m = try? connection.receive(timeout: max(0.01, deadline.timeIntervalSinceNow)) else { break }
            if case .askResolved(let r) = m, r.askID == ask { last = r } else { kept.append(m) }
        }
        return last
    }

    private func next(where match: (Message) -> Bool, timeout: TimeInterval = 5) throws -> Message {
        if let i = kept.firstIndex(where: match) { return kept.remove(at: i) }
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            guard let m = try connection.receive(timeout: max(0.01, deadline.timeIntervalSinceNow)) else {
                throw HostConnectionError.closed
            }
            if match(m) { return m }
            kept.append(m)
        }
    }
}
