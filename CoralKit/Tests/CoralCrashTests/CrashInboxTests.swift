import XCTest
@testable import CoralCrash

/// When an app asks about a crash: ask/never ask, nothing to ask about, each crash asked about once, helpers' crashes.
final class CrashInboxTests: XCTestCase {
    /// The state in memory, as each app keeps it on disk.
    final class TestState: CrashInboxState, @unchecked Sendable {
        var asking = true
        var lastSeen: Date?
    }

    static let terminal = CrashApp(name: "Coral Terminal", bundleName: "Coral Terminal.app", executable: "Coral Terminal",
                                   bundleID: "app.usecoral.Terminal", helpers: ["coral-pty-host", "coral-hook"],
                                   modules: ["CoralTerminal"])

    private var root: URL!
    private var reports: URL!
    private var state: TestState!
    private var inbox: CrashInbox!

    /// The fixture's crash: 2026-10-11 08:36:51 UTC, pid 14644.
    private let crashTime = Date(timeIntervalSince1970: 1_791_707_811)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("crash-tests-\(UUID().uuidString)")
        reports = root.appendingPathComponent("DiagnosticReports")
        try FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Crash"), withIntermediateDirectories: true)
        state = TestState()
        inbox = makeInbox(.island, notes: ["last-crash.txt"])
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeInbox(_ app: CrashApp, notes: [String]) -> CrashInbox {
        var inbox = CrashInbox(app: app, state: state,
                               noteURLs: notes.map { root.appendingPathComponent("Crash").appendingPathComponent($0) })
        inbox.diagnosticReports = reports
        inbox.privacy = .init(home: "/Users/jappleseed", userNames: [], hostNames: [])
        return inbox
    }

    private func fixture() throws -> String {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "crash-sample", withExtension: "ips"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func addSystemReport(_ name: String = "Coral-2026-10-11-113651.ips",
                                 edit: (String) -> String = { $0 }) throws {
        try edit(try fixture()).write(to: reports.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    /// The fixture as Coral Terminal's pty host's report.
    private func addHostReport() throws {
        try addSystemReport("coral-pty-host-2026-10-11-113651.ips") {
            $0.replacingOccurrences(of: "Coral.app/Contents/MacOS/Coral\"",
                                    with: "Coral Terminal.app/Contents/Helpers/coral-pty-host\"")
                .replacingOccurrences(of: "\"bundleID\": \"app.usecoral.Coral\"",
                                      with: "\"bundleID\": \"app.usecoral.Terminal.pty-host\"")
        }
    }

    private func addNote(_ name: String = "last-crash.txt", pid: Int = 14644, time: Int = 1_791_707_811,
                         process: String? = nil, signal: Int = 6) throws {
        let note = """
        coral-crash 1
        version 0.1.0
        build 7
        os macOS 26.5.2 (25F84)
        model Mac16,10
        arch arm64
        \(process.map { "process \($0)\n" } ?? "")pid \(pid)
        time \(time)
        signal \(signal)
        code 0
        address 0x0
        frame 0x102f2f200
        image 0x102c00000 0x8c0000 /Applications/Coral.app/Contents/MacOS/Coral
        end

        """
        try note.write(to: root.appendingPathComponent("Crash").appendingPathComponent(name), atomically: true,
                       encoding: .utf8)
    }

    private func noteExists(_ name: String = "last-crash.txt") -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent("Crash").appendingPathComponent(name).path)
    }

    func testNothingToAskAbout() {
        state.lastSeen = crashTime.addingTimeInterval(-3600)
        XCTAssertNil(inbox.take(now: Date()))
    }

    func testFirstLaunchStartsTheClockOnce() {
        XCTAssertNil(state.lastSeen)
        inbox.beginIfNeeded(now: crashTime)
        inbox.beginIfNeeded(now: crashTime.addingTimeInterval(500))
        XCTAssertEqual(state.lastSeen, crashTime)
    }

    func testOldSystemReportsAreNeverAsked() throws {
        try addSystemReport()
        // Before the first launch with crash reports: no clock, nothing asked.
        XCTAssertNil(inbox.take(now: Date()))
        try addSystemReport()
        state.lastSeen = crashTime.addingTimeInterval(60)
        XCTAssertNil(inbox.take(now: Date()))
    }

    func testSystemReportIsAskedOnce() throws {
        state.lastSeen = crashTime.addingTimeInterval(-3600)
        try addSystemReport()
        let report = try XCTUnwrap(inbox.take(now: crashTime.addingTimeInterval(120)))
        XCTAssertTrue(report.text.contains("From: macOS crash report"))
        XCTAssertNil(report.process)
        XCTAssertNil(inbox.take(now: crashTime.addingTimeInterval(130)), "shown once")
    }

    func testNoteAloneIsAskedOnceAndDeleted() throws {
        state.lastSeen = crashTime.addingTimeInterval(-3600)
        try addNote()
        XCTAssertTrue(inbox.isWaitingForSystemReport)
        let report = try XCTUnwrap(inbox.take(now: crashTime.addingTimeInterval(120)))
        XCTAssertTrue(report.text.contains("From: Coral's own note"))
        XCTAssertTrue(report.text.contains("Crash: SIGABRT"))
        XCTAssertFalse(noteExists())
        XCTAssertNil(inbox.take(now: crashTime.addingTimeInterval(130)), "shown once")
    }

    func testSystemReportWinsWhenItMatchesTheNote() throws {
        state.lastSeen = crashTime.addingTimeInterval(-3600)
        try addNote()
        try addSystemReport()
        XCTAssertFalse(inbox.isWaitingForSystemReport)
        let report = try XCTUnwrap(inbox.take(now: crashTime.addingTimeInterval(120)))
        XCTAssertTrue(report.text.contains("From: macOS crash report"))
        XCTAssertFalse(noteExists())
    }

    func testNoteWinsOverAnotherCrashesSystemReport() throws {
        state.lastSeen = crashTime.addingTimeInterval(-3600)
        try addNote(pid: 999)
        try addSystemReport()
        let report = try XCTUnwrap(inbox.take(now: crashTime.addingTimeInterval(120)))
        XCTAssertTrue(report.text.contains("From: Coral's own note"))
    }

    func testTestRunsAndOtherFilesAreIgnored() throws {
        state.lastSeen = crashTime.addingTimeInterval(-3600)
        try addSystemReport { $0.replacingOccurrences(of: "\"name\": \"Sparkle\"", with: "\"name\": \"libXCTestBundleInject.dylib\"") }
        try addSystemReport("Other-2026-10-11-113651.ips")
        try addSystemReport("Coral-2026-10-11-113652.diag")
        XCTAssertNil(inbox.take(now: Date()))
    }

    func testNeverAskKeepsNothing() throws {
        state.lastSeen = crashTime.addingTimeInterval(-3600)
        try addNote()
        try addSystemReport()
        state.asking = false
        XCTAssertNil(inbox.take(now: Date()))
        XCTAssertFalse(noteExists())
        // Turning it back on doesn't ask about a crash from while it was off.
        state.asking = true
        XCTAssertNil(inbox.take(now: Date()))
    }

    func testChoose() throws {
        let ips = try XCTUnwrap(SystemReport(fixture()))
        let matching = try XCTUnwrap(CrashNote("coral-crash 1\npid 14644\ntime 1791707811\n"))
        let other = try XCTUnwrap(CrashNote("coral-crash 1\npid 1\ntime 1791707811\n"))
        let older = try XCTUnwrap(CrashNote("coral-crash 1\npid 1\ntime 1791707000\n"))
        XCTAssertNil(CrashInbox.choose(notes: [], systemReports: []))
        XCTAssertEqual(CrashInbox.choose(notes: [], systemReports: [ips]), .system(0))
        XCTAssertEqual(CrashInbox.choose(notes: [matching], systemReports: [ips, ips]), .system(0))
        XCTAssertEqual(CrashInbox.choose(notes: [other], systemReports: [ips]), .note(0), "a tie goes to the note")
        XCTAssertEqual(CrashInbox.choose(notes: [older], systemReports: [ips]), .system(0), "the newest crash wins")
    }

    func testMachineHeaderIsAllowedFieldsOnly() {
        let header = CrashMachine.current.noteHeader
        let keys = header.split(separator: "\n").map { String($0.split(separator: " ").first ?? "") }
        XCTAssertEqual(keys, ["version", "build", "os", "model", "arch"])
        let report = CrashReportBuilder.fromNote("coral-crash 1\n" + header + "signal 11\n", app: .island,
                                                 privacy: .init(home: "", userNames: [], hostNames: []))
        XCTAssertNotEqual(report?.model, "Mac", "this Mac's model passes the allow-list")
        XCTAssertFalse(report?.osVersion.contains("unknown") ?? true, "this Mac's macOS version passes the allow-list")
    }

    // MARK: Coral Terminal and its helpers

    func testHelperSystemReportNamesThePart() throws {
        let inbox = makeInbox(Self.terminal, notes: ["last-crash.txt", "pty-host-crash.txt"])
        state.lastSeen = crashTime.addingTimeInterval(-3600)
        try addSystemReport()  // Coral Island's: not Coral Terminal's.
        try addHostReport()
        let report = try XCTUnwrap(inbox.take(now: crashTime.addingTimeInterval(120)))
        XCTAssertEqual(report.process, "coral-pty-host")
        let lines = report.text.components(separatedBy: "\n")
        XCTAssertEqual(lines[0], "Coral Terminal crash report")
        XCTAssertEqual(lines[2], "Coral Terminal: 0.1.0 (7)")
        XCTAssertEqual(lines[3], "Part: coral-pty-host")
        XCTAssertNil(inbox.take(now: crashTime.addingTimeInterval(130)), "shown once")
    }

    func testAHelperNotListedIsNotTheApps() throws {
        let inbox = makeInbox(Self.terminal, notes: [])
        state.lastSeen = crashTime.addingTimeInterval(-3600)
        try addSystemReport("coral-terminal-2026-10-11-113651.ips") {
            $0.replacingOccurrences(of: "Coral.app/Contents/MacOS/Coral\"",
                                    with: "Coral Terminal.app/Contents/Helpers/coral-terminal\"")
        }
        XCTAssertNil(inbox.take(now: Date()))
    }

    func testNewestOfTwoNotesIsAskedAndBothAreDeleted() throws {
        let inbox = makeInbox(Self.terminal, notes: ["last-crash.txt", "pty-host-crash.txt"])
        state.lastSeen = crashTime.addingTimeInterval(-3600)
        try addNote(pid: 10, time: 1_791_707_700)
        try addNote("pty-host-crash.txt", pid: 11, time: 1_791_707_800, process: "coral-pty-host", signal: 11)
        let report = try XCTUnwrap(inbox.take(now: crashTime.addingTimeInterval(120)))
        XCTAssertEqual(report.process, "coral-pty-host")
        XCTAssertTrue(report.text.contains("From: Coral Terminal's own note"))
        XCTAssertTrue(report.text.contains("Crash: SIGSEGV"))
        XCTAssertFalse(noteExists())
        XCTAssertFalse(noteExists("pty-host-crash.txt"))
    }

    func testAHelperReportWithoutAVersionTakesTheNotesOrTheApps() throws {
        var inbox = makeInbox(Self.terminal, notes: ["pty-host-crash.txt"])
        state.lastSeen = crashTime.addingTimeInterval(-3600)
        // macOS leaves a helper's app_version and build_version empty.
        try addSystemReport("coral-pty-host-2026-10-11-113651.ips") {
            $0.replacingOccurrences(of: "Coral.app/Contents/MacOS/Coral\"",
                                    with: "Coral Terminal.app/Contents/Helpers/coral-pty-host\"")
                .replacingOccurrences(of: "\"app_version\": \"0.1.0\"", with: "\"app_version\": \"\"")
                .replacingOccurrences(of: "\"build_version\": \"7\"", with: "\"build_version\": \"\"")
        }
        inbox.appVersion = ("0.2.0", "12")
        let report = try XCTUnwrap(inbox.take(now: crashTime.addingTimeInterval(120)))
        XCTAssertEqual(report.appVersion, "0.2.0 (12)", "no note: the running app's version")
        XCTAssertTrue(report.text.contains("From: macOS crash report"))
    }

    func testNothingFoundLeavesTheClock() throws {
        let since = crashTime.addingTimeInterval(-3600)
        state.lastSeen = since
        XCTAssertNil(inbox.take(now: crashTime.addingTimeInterval(-10)))
        XCTAssertEqual(state.lastSeen, since)
        // A report macOS writes a moment later is still asked about.
        try addSystemReport()
        XCTAssertNotNil(inbox.take(now: crashTime.addingTimeInterval(120)))
        XCTAssertEqual(try XCTUnwrap(state.lastSeen).timeIntervalSince(crashTime), 0, accuracy: 1,
                       "the clock moves to the crash, not to now")
    }

    func testANewerReportWinsOverAnOlderNote() throws {
        let inbox = makeInbox(Self.terminal, notes: ["pty-host-crash.txt"])
        state.lastSeen = crashTime.addingTimeInterval(-3600)
        try addNote("pty-host-crash.txt", pid: 11, time: 1_791_707_000, process: "coral-pty-host")
        try addHostReport()  // pid 14644, at crashTime: newer.
        let report = try XCTUnwrap(inbox.take(now: crashTime.addingTimeInterval(120)))
        XCTAssertTrue(report.text.contains("From: macOS crash report"))
    }

    func testANoteWrittenAfterTheLookIsKept() throws {
        state.lastSeen = crashTime.addingTimeInterval(-3600)
        XCTAssertNil(inbox.take(now: crashTime))
        try addNote()
        XCTAssertTrue(inbox.hasNews)
        XCTAssertNotNil(inbox.take(now: crashTime.addingTimeInterval(60)))
        XCTAssertFalse(inbox.hasNews)
    }

    func testANoteNamingAnUnknownProcessIsTheApp() throws {
        let inbox = makeInbox(Self.terminal, notes: ["last-crash.txt"])
        state.lastSeen = crashTime.addingTimeInterval(-3600)
        try addNote(process: "jappleseed-secret")
        let report = try XCTUnwrap(inbox.take(now: crashTime.addingTimeInterval(120)))
        XCTAssertNil(report.process)
        XCTAssertFalse(report.text.contains("jappleseed"))
        XCTAssertFalse(report.text.contains("Part:"))
    }

    func testHelperHeaderWritesTheProcess() {
        var machine = CrashMachine.current
        machine.process = "coral-pty-host"
        XCTAssertTrue(machine.noteHeader.hasSuffix("process coral-pty-host\n"))
    }
}
