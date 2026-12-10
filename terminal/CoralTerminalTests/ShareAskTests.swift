import Darwin
import Foundation
import XCTest

/// P8.2, the agent's way in (Figma D16.5): `coral-terminal mods share NAME` asks through a real Debug session host on a
/// scratch socket and HOME; this test is the window (an app connection subscribed to asks) and answers. Only the host
/// this test started is stopped.
final class ShareAskTests: XCTestCase {
    private static let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers")
    private static let host = helpers.appendingPathComponent("coral-pty-host").path
    private static let face = helpers.appendingPathComponent("coral-terminal").path

    // MARK: The wire

    func testOnlyAModLayoutOrThemeNameIsWellFormed() {
        for good in ["pr-board", "layouts/quiet", "themes/dusk", "a", "clock_2", "v1.2"] {
            XCTAssertTrue(ShareRequest(thing: good).isWellFormed, good)
        }
        for bad in ["", "..", "../x", "mods/pr-board", "layouts/", "layouts/../x", "themes/.hidden", "-x", "a b",
                    "pr/board", "layouts/themes/x", "é", "pr\u{202E}board", String(repeating: "a", count: 129)] {
            XCTAssertFalse(ShareRequest(thing: bad).isWellFormed, bad)
        }
    }

    func testShareMessagesRoundTrip() throws {
        let ask = Message.shareAsk(ShareRequest(thing: "layouts/quiet", asker: "Codex in Ghostty"))
        XCTAssertEqual(try Message(ask.frame), ask)
        let reply = Message.shareReply(ShareReply(id: UUID(), outcome: .cantShare, detail: "view.tsx:3: a GitHub token"))
        XCTAssertEqual(try Message(reply.frame), reply)
        XCTAssertEqual(FrameType.shareAsk.sinceVersion, 14)
        XCTAssertEqual(ShareReply(id: UUID(), outcome: .failed, detail: String(repeating: "x", count: 10_000)).detail?.count,
                       ShareReply.maxDetail)
    }

    // MARK: Through the host

    func testAShareAskReachesTheWindowAndItsAnswerReachesTheAgent() throws {
        let (socket, stop) = try startHost()
        defer { stop() }
        let app = try window(socket)
        defer { app.close() }

        // Shared: the window's answer, with the repo's URL, is the command's output; exit 0.
        let shared = try share("pr-board", socket: socket)
        let asked = try receiveAsk(app)
        XCTAssertEqual(asked.thing, "pr-board")
        try app.send(.shareReply(ShareReply(id: asked.id, outcome: .shared, detail: "https://github.com/maya-dev/coral-pr-board")))
        let sharedOut = finish(shared)
        XCTAssertEqual(sharedOut.code, 0, sharedOut.out)
        XCTAssertEqual(sharedOut.out, "shared https://github.com/maya-dev/coral-pr-board\n")

        // Can't share: what to fix comes back a line each, controls taken out; exit 1.
        let blocked = try share("themes/dusk", socket: socket)
        let second = try receiveAsk(app)
        XCTAssertEqual(second.thing, "themes/dusk")
        XCTAssertNotEqual(second.id, asked.id, "the host gives each ask its own id")
        try app.send(.shareReply(ShareReply(id: second.id, outcome: .cantShare,
                                            detail: "themes/dusk.json:2: a GitHub token (ghp_•••3f9a)\u{1B}[2J\nRECIPE.md is missing")))
        let blockedOut = finish(blocked)
        XCTAssertEqual(blockedOut.code, 1)
        XCTAssertEqual(blockedOut.out, "can't share\nthemes/dusk.json:2: a GitHub token (ghp_•••3f9a)[2J\nRECIPE.md is missing\n")

        // Declined.
        let declined = try share("layouts/quiet", socket: socket)
        let third = try receiveAsk(app)
        try app.send(.shareReply(ShareReply(id: third.id, outcome: .declined)))
        let declinedOut = finish(declined)
        XCTAssertEqual(declinedOut.code, 1)
        XCTAssertTrue(declinedOut.out.hasPrefix("declined"), declinedOut.out)
    }

    func testOneAskAtATimeAndOnlyItsOwnAnswerCounts() throws {
        let (socket, stop) = try startHost()
        defer { stop() }
        let app = try window(socket)
        defer { app.close() }
        let first = try share("pr-board", socket: socket)
        let asked = try receiveAsk(app)

        // A second ask while the first waits is refused at once, and the window never hears it.
        let busy = finish(try share("clock", socket: socket))
        XCTAssertEqual(busy.code, 1)
        XCTAssertTrue(busy.out.hasPrefix("not now"), busy.out)

        // An answer to another id, or from a connection that wasn't asked, changes nothing.
        try app.send(.shareReply(ShareReply(id: UUID(), outcome: .shared, detail: "https://example.com/wrong")))
        let other = try window(socket)
        try other.send(.shareReply(ShareReply(id: asked.id, outcome: .shared, detail: "https://example.com/other")))
        other.close()
        usleep(300_000)
        XCTAssertTrue(first.isRunning, "still waiting for the asked window's answer")

        try app.send(.shareReply(ShareReply(id: asked.id, outcome: .declined)))
        XCTAssertEqual(finish(first).code, 1)

        // Said no: the same share isn't asked again for a while, so an agent can't put the sheet up in a loop.
        let again = finish(try share("pr-board", socket: socket))
        XCTAssertEqual(again.code, 1)
        XCTAssertTrue(again.out.hasPrefix("not now: The person said no to sharing this"), again.out)
        // Another one still may be asked.
        let other2 = try share("clock", socket: socket)
        let clock = try receiveAsk(app)
        XCTAssertEqual(clock.thing, "clock")
        try app.send(.shareReply(ShareReply(id: clock.id, outcome: .shared, detail: "https://github.com/maya-dev/coral-clock")))
        XCTAssertEqual(finish(other2).code, 0)
    }

    func testWithNoWindowTheAgentHearsSoAndWhenItLeavesTheSheetIsWithdrawn() throws {
        let (socket, stop) = try startHost()
        defer { stop() }
        let none = finish(try share("pr-board", socket: socket))
        XCTAssertEqual(none.code, 3)
        XCTAssertTrue(none.out.hasPrefix("can't ask"), none.out)

        let app = try window(socket)
        defer { app.close() }
        let leaving = try share("pr-board", socket: socket)
        let asked = try receiveAsk(app)
        leaving.terminate()
        leaving.waitUntilExit()
        XCTAssertEqual(try app.receive(timeout: 5), .shareReply(ShareReply(id: asked.id, outcome: .withdrawn)))

        // Asked and left: the same thing doesn't put the sheet up again for a moment (no ask, leave, ask loop).
        let again = finish(try share("pr-board", socket: socket))
        XCTAssertEqual(again.code, 1, again.out)
        XCTAssertTrue(again.out.contains("a moment ago"), again.out)

        // The window closing while an agent waits: the agent hears it, exit 3.
        let waiting = try share("clock", socket: socket)
        _ = try receiveAsk(app)
        app.close()
        let closed = finish(waiting)
        XCTAssertEqual(closed.code, 3, closed.out)
    }

    func testTheCommandRefusesANameBeforeAsking() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Self.face)
        p.arguments = ["mods", "share", "../secrets"]
        let err = Pipe()
        p.standardOutput = FileHandle.nullDevice
        p.standardError = err
        try p.run()
        let said = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 2)
        XCTAssertTrue(said.contains("isn't a name Coral shares"), said)
    }

    /// P8.12: the launchd agent's host serves the app over XPC only, and the agent face on its own socket
    /// (`HostSocket.faceAgentPath`). A share sent there reaches the window; anything but the face is closed unread.
    func testTheAgentHostsFaceSocketTakesAShareAndOnlyTheFace() throws {
        let (socket, stop) = try startHost(faceSocket: true)
        defer { stop() }
        let faceSocket = HostSocket.faceAgentPath(hostSocket: socket)
        XCTAssertEqual((faceSocket as NSString).lastPathComponent, "face-agent-h.sock")
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: faceSocket) { usleep(30_000) }
        let app = try window(socket)
        defer { app.close() }

        let shared = try share("pr-board", socket: faceSocket)
        let asked = try receiveAsk(app)
        XCTAssertEqual(asked.thing, "pr-board")
        try app.send(.shareReply(ShareReply(id: asked.id, outcome: .shared, detail: "https://github.com/maya-dev/coral-pr-board")))
        let out = finish(shared)
        XCTAssertEqual(out.code, 0, out.out)
        XCTAssertEqual(out.out, "shared https://github.com/maya-dev/coral-pr-board\n")

        // The app (this test) is not the face: refused before a byte is read.
        XCTAssertThrowsError(try HostConnection.open(path: faceSocket, expectedListener: Self.host,
                                                     version: FrameType.shareAsk.sinceVersion))
    }

    func testTheFacePathSitsBesideTheSessionSocket() {
        XCTAssertEqual(HostSocket.faceAgentPath(hostSocket: "/r/run/pty-host-0a1b2c3d.sock"), "/r/run/face-agent-0a1b2c3d.sock")
        XCTAssertFalse(HostSocket.isHookSocketName("face-agent-0a1b2c3d.sock"))
    }

    // MARK: Helpers

    private func startHost(faceSocket: Bool = false) throws -> (socket: String, stop: () -> Void) {
        var template = Array((NSTemporaryDirectory() + "cs.XXXXXX").utf8CString)
        let dir = try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) })
        let socket = dir + "/h.sock"
        let host = Process()
        host.executableURL = URL(fileURLWithPath: Self.host)
        host.arguments = ["--socket", socket, "--idle-exit", "0"] + (faceSocket ? ["--test-face-socket"] : [])
        host.environment = ["HOME": dir, "PATH": "/usr/bin:/bin", "TMPDIR": dir + "/"]
        host.standardOutput = FileHandle.nullDevice
        host.standardError = FileHandle.nullDevice
        try host.run()
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: socket) { usleep(30_000) }
        return (socket, {
            host.terminate()
            host.waitUntilExit()
            try? FileManager.default.removeItem(atPath: dir)
        })
    }

    /// An app connection subscribed to asks, as the window's link is.
    private func window(_ socket: String) throws -> HostConnection {
        var opened: HostConnection?
        for _ in 0..<100 where opened == nil {
            opened = try? HostConnection.open(path: socket, expectedListener: Self.host, version: FrameType.shareAsk.sinceVersion)
            if opened == nil { usleep(30_000) }
        }
        let app = try XCTUnwrap(opened)
        try app.send(.askSync(lastSeq: 0))
        while true {
            guard let message = try app.receive(timeout: 5) else { throw XCTSkip("no askSynced") }
            if case .askSynced = message { return app }
        }
    }

    private func receiveAsk(_ app: HostConnection) throws -> ShareRequest {
        for _ in 0..<20 {
            guard let message = try app.receive(timeout: 10) else { break }
            if case .shareAsk(let request) = message { return request }
        }
        throw NSError(domain: "ShareAskTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "no share ask reached the window"])
    }

    private var outputs: [ObjectIdentifier: Pipe] = [:]

    private func share(_ thing: String, socket: String) throws -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Self.face)
        p.arguments = ["mods", "share", thing, "--socket", socket]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        outputs[ObjectIdentifier(p)] = out
        try p.run()
        return p
    }

    private func finish(_ p: Process) -> (code: Int32, out: String) {
        let data = outputs.removeValue(forKey: ObjectIdentifier(p))?.fileHandleForReading.readDataToEndOfFile() ?? Data()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
