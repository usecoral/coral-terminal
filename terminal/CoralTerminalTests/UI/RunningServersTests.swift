import Darwin
import XCTest
@testable import CoralTerminal

/// Running servers (T6.4): the ports a process tree listens on, read from the kernel; Stop signalling only the
/// server; the words a row and Start again use; the model's list.
@MainActor
final class RunningServersTests: XCTestCase {
    /// A listening TCP socket on 127.0.0.1, any free port. Returns the socket and its port.
    private func listen() throws -> (fd: Int32, port: Int) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(Darwin.listen(fd, 1), 0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        return (fd, Int(UInt16(bigEndian: address.sin_port)))
    }

    func testAListeningSocketIsFound() throws {
        let (fd, port) = try listen()
        defer { close(fd) }
        XCTAssertTrue(ListeningPorts.ports(of: getpid()).contains(port))
        let found = try XCTUnwrap(ListeningPorts.scan(root: getpid()))
        let mine = try XCTUnwrap(found.first { $0.port == port })
        XCTAssertEqual(mine.pid, getpid())
        XCTAssertFalse(mine.arguments.isEmpty, "this process's own words")
        XCTAssertNotNil(mine.folder)
        XCTAssertNil(ListeningPorts.scan(root: 999_999), "a pid that isn't there")
    }

    /// An agent's own port (Claude Code keeps one on 127.0.0.1) isn't a server: a tab with only the agent asks
    /// nothing about servers when it closes.
    func testAnAgentsOwnPortIsNotAServer() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("claude")
        try """
        import socket, sys, time
        s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen(1)
        print(s.getsockname()[1], flush=True)
        time.sleep(30)
        """.write(to: script, atomically: true, encoding: .utf8)
        let agent = Process()
        agent.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        agent.arguments = [script.path]
        let out = Pipe()
        agent.standardOutput = out
        try agent.run()
        defer { agent.terminate() }
        let line = String(decoding: out.fileHandleForReading.availableData, as: UTF8.self)
        let port = try XCTUnwrap(Int(line.trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertTrue(ListeningPorts.isAgent(agent.processIdentifier))
        XCTAssertTrue(ListeningPorts.ports(of: agent.processIdentifier).contains(port))
        let found = try XCTUnwrap(ListeningPorts.scan(root: getpid()))
        XCTAssertFalse(found.contains { $0.port == port }, "the agent's own port")
        XCTAssertFalse(ListeningPorts.outside(skip: []).contains { $0.listener.port == port })
    }

    func testAClosedSocketIsGone() throws {
        let (fd, port) = try listen()
        close(fd)
        XCTAssertFalse(ListeningPorts.ports(of: getpid()).contains(port))
    }

    /// A child in a group of its own (as `Process` starts one): Stop ends the group with SIGTERM.
    func testStopEndsTheServersOwnGroup() async throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        let pid = child.processIdentifier
        XCTAssertEqual(getpgid(pid), pid)
        XCTAssertEqual(ListeningPorts.arguments(of: pid), ["/bin/sleep", "30"])
        XCTAssertTrue(ListeningPorts.tree(getpid()).contains(pid))
        // Not listening: no target, so nothing is signalled.
        XCTAssertNil(ListeningPorts.target(.init(port: 1, pid: pid, group: 0, arguments: [], folder: nil), root: getpid(), agentTab: false))
        let target = ListeningPorts.Target.group(pid)
        let gone = await ListeningPorts.stop(target, within: getpid(), grace: .seconds(2))
        XCTAssertTrue(gone)
        child.waitUntilExit()
        XCTAssertEqual(child.terminationReason, .uncaughtSignal)
        XCTAssertEqual(child.terminationStatus, SIGTERM)
    }

    func testTheServerInOurOwnTreeSharingOurGroupIsNotStoppedByGroup() throws {
        let (fd, port) = try listen()
        defer { close(fd) }
        let target = ListeningPorts.target(.init(port: port, pid: getpid(), group: 0, arguments: [], folder: nil),
                                           root: getpid(), agentTab: false)
        // This process's group is the app's own: never a group target.
        if case .group = target { XCTFail("signalled the whole group") }
        XCTAssertNil(ListeningPorts.target(.init(port: port, pid: getpid(), group: 0, arguments: [], folder: nil),
                                           root: 999_999, agentTab: false), "a pid outside the tab's tree")
    }

    /// A server that renamed itself (Next.js: "next-server (v16.4.6)") offers its job's words, here this process's.
    func testStartOffersTheJobsWordsNotTheServersOwn() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { child.terminate() }
        // `Process` puts the child in a group of its own: it is its own job.
        XCTAssertEqual(ListeningPorts.job(of: child.processIdentifier, root: getpid()), child.processIdentifier)
        // This process shares Xcode's group: walking up stops below the given root.
        XCTAssertEqual(ListeningPorts.job(of: getpid(), root: getppid()), getpid())
    }

    /// A server this user runs anywhere is found, unless it is under a tab (`skip`); it names the app it came from.
    func testServersOutsideTheTabsAreFoundAndTheTabsOwnAreSkipped() throws {
        let (fd, port) = try listen()
        defer { close(fd) }
        // This test process is what listens; skipping our own pid, as the app does, finds nothing of ours.
        XCTAssertFalse(ListeningPorts.outside(skip: []).contains { $0.listener.pid == getpid() },
                       "the app's own process is never listed")
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = ["-c", "import socket,time;s=socket.socket();s.bind(('127.0.0.1',0));s.listen();time.sleep(20)"]
        guard (try? child.run()) != nil else { throw XCTSkip("no python3 here") }
        defer { child.terminate() }
        var found: ListeningPorts.Outside?
        for _ in 0..<50 where found == nil {
            found = ListeningPorts.outside(skip: []).first { $0.listener.pid == child.processIdentifier }
            if found == nil { Thread.sleep(forTimeInterval: 0.1) }
        }
        let server = try XCTUnwrap(found, "a listener started outside any tab")
        XCTAssertNotEqual(server.listener.port, port)
        XCTAssertFalse(server.cwd.isEmpty)
        XCTAssertFalse(ListeningPorts.outside(skip: [child.processIdentifier]).contains { $0.listener.pid == child.processIdentifier })
        var item = ServerItem(id: "outside:p:\(server.listener.port)", port: ":\(server.listener.port)", label: "next dev",
                              tabID: "", owner: "Cursor", pid: server.listener.pid)
        XCTAssertEqual(ServerRow.line(item), "next dev · started in Cursor")
        item.owner = ""
        XCTAssertEqual(ServerRow.line(item), "next dev · started outside Coral")
    }

    func testARenamedProcessOffersItsTitleOnlyWhenItReadsAsACommand() {
        XCTAssertEqual(ListeningPorts.command(["npm", "run", "dev"]), ["npm", "run", "dev"])
        XCTAssertEqual(ListeningPorts.command(["npm run dev", "", ""]), ["npm", "run", "dev"])
        XCTAssertEqual(ListeningPorts.command(["next-server (v16.4.6)", "", ""]), [])
        XCTAssertEqual(ListeningPorts.command(["", ""]), [])
        XCTAssertEqual(ListeningPorts.command(["node", "server.js", "--host", ""]), ["node", "server.js", "--host", ""],
                       "an empty argument on purpose")
        XCTAssertTrue(ListeningPorts.isAgent(0) == false)
        XCTAssertEqual(ServerWatch.command(["node", "server.js", "--host", ""]), "node server.js --host ''")
    }

    func testRowWords() {
        XCTAssertEqual(ListeningPorts.label(["/usr/local/bin/node", "/app/node_modules/.bin/vite", "--port", "5173"]), "vite")
        XCTAssertEqual(ListeningPorts.label(["node", "/app/node_modules/.bin/next", "dev"]), "next dev")
        XCTAssertEqual(ListeningPorts.label(["/opt/homebrew/bin/python3", "-m", "http.server"]), "python3")
        XCTAssertEqual(ListeningPorts.label(["rails", "server"]), "rails server")
        XCTAssertEqual(ListeningPorts.label([]), "")
        let server = ServerItem(id: "t:3000", port: ":3000", label: "vite", tabID: "t", owner: "Claude 1", pid: 42)
        XCTAssertEqual(ServerRow.line(server), "vite · started by Claude 1")
        var stopped = server
        stopped.stopped = true
        XCTAssertEqual(ServerRow.line(stopped), "vite · stopped")
        XCTAssertEqual(server.portNumber, 3000)
    }

    func testStartAgainRunsExactlyTheWords() {
        XCTAssertEqual(ServerWatch.command(["npm", "run", "dev"]), "npm run dev")
        let tricky = ServerWatch.command(["node", "a b;rm -rf ~", "$(id)"])
        XCTAssertEqual(tricky, "node 'a b;rm -rf ~' '$(id)'")
        XCTAssertEqual(ServerWatch.url(3000)?.absoluteString, "http://localhost:3000")
        XCTAssertNil(ServerWatch.url(0))
        XCTAssertNil(ServerWatch.url(70_000))
    }

    func testStopAndStartAreOnlyTheMenus() {
        XCTAssertFalse(CoralAction.Name.serverStop.byName)
        XCTAssertFalse(CoralAction.Name.serverStart.byName)
        XCTAssertTrue(CoralAction.Name.serverOpen.byName)
        XCTAssertThrowsError(try CoralAction(name: "server.stop", arguments: ["t:3000"]))
        XCTAssertEqual(try CoralAction(name: "server.open", arguments: ["t:3000"]), .serverOpen("t:3000"))
    }

    func testTheModelListsRealServersAndCountsOnlyRunningOnes() throws {
        let model = WorkspaceModel(source: SampleWorkspace(busy: false))
        let tab = try XCTUnwrap(model.tabs.first { $0.projectID == model.selectedProjectID })
        let running = ServerItem(id: tab.id + ":3000", port: ":3000", label: "vite", tabID: tab.id, owner: "", pid: 42)
        var stopped = ServerItem(id: tab.id + ":4000", port: ":4000", label: "api", tabID: tab.id, owner: "")
        stopped.stopped = true
        let before = model.serverCount
        model.setServers([running, stopped], for: tab.id)
        let listed = model.serverGroups().flatMap(\.servers).filter { $0.tabID == tab.id }
        XCTAssertEqual(listed.map(\.id), [running.id, stopped.id], "a tab's real servers replace its sample rows")
        XCTAssertEqual(listed.first?.owner, tab.agentName)
        let sampleRows = (model.inspector(for: tab.id)?.running ?? []).filter { $0.label.hasPrefix(":") }.count
        XCTAssertEqual(model.serverCount, before - sampleRows + 1, "stopped ones aren't counted")
        model.setServers([], for: tab.id)
        XCTAssertEqual(model.serverCount, before)
        model.setServers([running], for: "no-such-tab")
        XCTAssertNil(model.servers["no-such-tab"])
        model.setServers([running], for: tab.id)
        model.closeTab(tab.id)
        XCTAssertNil(model.servers[tab.id])
    }
}
