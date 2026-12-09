import XCTest
@testable import CoralCrash

final class CrashReportBuilderTests: XCTestCase {
    /// No last-pass scrubbing: the allow-list alone must keep everything private out.
    private let noScrub = CrashReportBuilder.Privacy(home: "", userNames: [], hostNames: [])
    private let id = UUID(uuidString: "6F1C2A3E-8A4B-4C1D-9E2F-0A1B2C3D4E5F")!

    private func fixture() throws -> String {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "crash-sample", withExtension: "ips"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Everything the fixture plants that must never be sent.
    static let forbidden = [
        "jappleseed", "Jane", "Janes-MacBook-Pro", "C02XK0AAJGH5", "sk-live", "OPENAI_API_KEY", "DYLD_LIBRARY_PATH",
        "acme", "SecretAgentHelper", "inject.dylib", "steal_prompt", "exfiltrate", "Terminal", "refactor",
        "F00DF00D", "BEEFBEEF", "C0FFEE00", "DECAFBAD", "FACEFEED", "L5LZ6NU65K", "14644", "/Users/",
        "IslandController.swift", "Application Support", "--project", "Segmentation fault", "exc handler",
        "+0300", ":51", "11:36",
    ]

    func testSystemReportKeepsOnlyAllowedFields() throws {
        let report = try XCTUnwrap(CrashReportBuilder.fromSystemReport(try fixture(), app: .island, id: id, privacy: noScrub))
        for word in Self.forbidden {
            XCTAssertFalse(report.text.localizedCaseInsensitiveContains(word), "leaked \(word)")
            XCTAssertFalse(report.summary.localizedCaseInsensitiveContains(word), "summary leaked \(word)")
        }
        XCTAssertEqual(report.appVersion, "0.1.0 (7)")
        XCTAssertEqual(report.osVersion, "macOS 26.5.2 (25F84)")
        XCTAssertEqual(report.model, "Mac16,10")
        XCTAssertEqual(report.summary, "A memory error in IslandController.resize.")
    }

    func testSystemReportText() throws {
        let report = try XCTUnwrap(CrashReportBuilder.fromSystemReport(try fixture(), app: .island, id: id, privacy: noScrub))
        let lines = report.text.components(separatedBy: "\n")
        XCTAssertEqual(Array(lines.prefix(9)), [
            "Coral crash report",
            "Report ID: 6f1c2a3e-8a4b-4c1d-9e2f-0a1b2c3d4e5f",
            "Coral: 0.1.0 (7)",
            "macOS: 26.5.2 (25F84)",
            "Mac: Mac16,10 (arm64)",
            "Time: 2026-10-11 08:36 UTC",
            "Crash: EXC_BAD_ACCESS (SIGSEGV), KERN_INVALID_ADDRESS at 0x0000000000000010",
            "Codes: 0x0000000000000001, 0x0000000000000010",
            "From: macOS crash report",
        ])
        XCTAssertTrue(report.text.contains("Crashed thread 0 (main):"))
        XCTAssertTrue(report.text.contains("Coral                  +0x2f200  closure #1 in IslandController.resize(to:) + 400"))
        XCTAssertTrue(report.text.contains("AppKit                 +0x35b6b  -[NSWindow setFrame:display:] + 64"))
        XCTAssertTrue(report.text.contains("libdispatch.dylib"))
        // Coral's own frameworks are Coral's code.
        XCTAssertTrue(report.text.contains("Sparkle                +0x4d2  SPUUpdater.checkForUpdates + 8"))
        // Another app's library: no name, no offset, no symbol.
        XCTAssertTrue(report.text.contains("3   (other)\n"))
        XCTAssertTrue(report.text.contains("Last exception backtrace:"))
        XCTAssertTrue(report.text.contains("Thread 1:"))
        XCTAssertTrue(report.text.hasSuffix("\n"))
    }

    func testScrubCatchesHomeUserAndHost() {
        let privacy = CrashReportBuilder.Privacy(home: "/Users/jappleseed", userNames: ["jappleseed", "Jane Appleseed"],
                                                 hostNames: ["Jane's MacBook Pro"])
        let scrubbed = CrashReportBuilder.scrub(
            "a /Users/jappleseed/x b /Users/other/y Jane Appleseed on Janes-MacBook-Pro and Jane's MacBook Pro", privacy)
        XCTAssertEqual(scrubbed, "a ~/x b ~/y <user> on <host> and <host>")
    }

    /// Coral's bundle name and executable under another bundle id.
    static let otherBundle = CrashApp(name: "Other", bundleName: "Coral.app", executable: "Coral",
                                      bundleID: "com.example.other", modules: [])

    func testOtherBundleAndTestRunsAreNotCoral() throws {
        let ips = try fixture()
        XCTAssertNil(CrashReportBuilder.fromSystemReport(ips, app: Self.otherBundle, privacy: noScrub))
        XCTAssertEqual(try XCTUnwrap(SystemReport(ips)).process(of: .island), "")
        let testRun = ips.replacingOccurrences(of: "\"name\": \"Sparkle\"", with: "\"name\": \"libXCTestBundleInject.dylib\"")
        XCTAssertNil(try XCTUnwrap(SystemReport(testRun)).process(of: .island))
        XCTAssertNil(SystemReport("not json\n{}"))
    }

    func testBadFieldValuesAreReplacedNotCopied() throws {
        var ips = try fixture()
        ips = ips.replacingOccurrences(of: "\"modelCode\": \"Mac16,10\"", with: "\"modelCode\": \"Jane's Mac\"")
        ips = ips.replacingOccurrences(of: "\"app_version\": \"0.1.0\"", with: "\"app_version\": \"0.1.0 jappleseed build\"")
        let report = try XCTUnwrap(CrashReportBuilder.fromSystemReport(ips, app: .island, id: id, privacy: noScrub))
        XCTAssertEqual(report.model, "Mac")
        XCTAssertEqual(report.appVersion, "unknown (7)")
        XCTAssertFalse(report.text.contains("Jane"))
        XCTAssertFalse(report.text.contains("jappleseed"))
    }

    func testHugeReportIsCapped() throws {
        let ips = try fixture()
        guard let report = SystemReport(ips) else { return XCTFail() }
        var body = report.body
        let frame: [String: Any] = ["imageOffset": 1, "imageIndex": 1, "symbol": String(repeating: "S", count: 300),
                                    "symbolLocation": 1]
        body["threads"] = (0..<200).map { _ in ["frames": Array(repeating: frame, count: 200)] as [String: Any] }
        let header = try JSONSerialization.data(withJSONObject: report.header)
        let data = try JSONSerialization.data(withJSONObject: body)
        let text = String(decoding: header, as: UTF8.self) + "\n" + String(decoding: data, as: UTF8.self)
        let built = try XCTUnwrap(CrashReportBuilder.fromSystemReport(text, app: .island, privacy: noScrub))
        XCTAssertLessThanOrEqual(built.text.utf8.count, CrashReportBuilder.maxBytes)
        XCTAssertTrue(built.text.contains("Crashed thread 0:"))
    }

    // MARK: Coral's own note

    private func note(exception: String? = nil) -> String {
        """
        coral-crash 1
        version 0.1.0
        build 7
        os macOS 26.5.2 (25F84)
        model Mac16,10
        arch arm64
        pid 14644
        time 1791707811
        signal 11
        code 1
        address 0x10
        \(exception.map { "exception \($0)\n" } ?? "")frame 0x102f2f200
        frame 0x18b35b6b0
        frame 0x103000010
        frame 0x0deadbeef
        image 0x102c00000 0x400000 /Users/jappleseed/Applications/Coral.app/Contents/MacOS/Coral
        image 0x18b300000 0x460000 /System/Library/Frameworks/AppKit.framework/Versions/C/AppKit
        image 0x103000000 0x98000 /Users/jappleseed/Library/SecretAgentHelper/inject.dylib
        end

        """
    }

    func testNoteKeepsOnlyAllowedFields() throws {
        let report = try XCTUnwrap(CrashReportBuilder.fromNote(note(), app: .island, id: id, privacy: noScrub) { path, offset in
            path.hasSuffix("/Coral") ? ("closure #1 in IslandController.resize(to:)", Int(offset) & 0xff) : nil
        })
        for word in Self.forbidden {
            XCTAssertFalse(report.text.localizedCaseInsensitiveContains(word), "leaked \(word)")
        }
        XCTAssertEqual(report.summary, "A memory error in IslandController.resize.")
        XCTAssertEqual(report.appVersion, "0.1.0 (7)")
        XCTAssertTrue(report.text.contains("Time: 2026-10-11 08:36 UTC"))
        XCTAssertTrue(report.text.contains("Crash: SIGSEGV (code 1) at 0x10"))
        XCTAssertTrue(report.text.contains("From: Coral's own note"))
        XCTAssertTrue(report.text.contains("0   Coral                  +0x32f200  closure #1 in IslandController.resize(to:)"))
        XCTAssertTrue(report.text.contains("1   AppKit                 +0x5b6b0"))
        XCTAssertTrue(report.text.contains("2   (other)\n"))
        XCTAssertTrue(report.text.contains("3   (other)\n"))
    }

    func testNoteExceptionNameOnlyWhenItLooksLikeOne() throws {
        let named = try XCTUnwrap(CrashReportBuilder.fromNote(note(exception: "NSInvalidArgumentException"), app: .island, privacy: noScrub))
        XCTAssertEqual(named.summary, "An uncaught NSInvalidArgumentException.")
        XCTAssertTrue(named.text.contains("Exception: NSInvalidArgumentException"))
        let odd = try XCTUnwrap(CrashReportBuilder.fromNote(note(exception: "/Users/jappleseed/acme failed"), app: .island, privacy: noScrub))
        XCTAssertFalse(odd.text.contains("Exception:"))
        XCTAssertFalse(odd.text.contains("acme"))
        XCTAssertNil(CrashReportBuilder.fromNote("hello", app: .island, privacy: noScrub))
    }

    func testShortSymbol() {
        XCTAssertEqual(CrashReportBuilder.shortSymbol("closure #2 in closure #1 in IslandController.resize(to:)", modules: ["Coral"]),
                       "IslandController.resize")
        XCTAssertEqual(CrashReportBuilder.shortSymbol("@objc IslandPanel.mouseDown(with:)", modules: ["Coral"]), "IslandPanel.mouseDown")
        XCTAssertEqual(CrashReportBuilder.shortSymbol("main", modules: ["Coral"]), "main")
        XCTAssertEqual(CrashReportBuilder.shortSymbol("closure #1 @Sendable () -> () in Coral.CrashReports.start() -> ()", modules: ["Coral"]),
                       "CrashReports.start")
    }

    func testDemangle() {
        XCTAssertEqual(CrashSymbols.demangle("$s5Coral12CrashReportsC5startyyF"), "Coral.CrashReports.start() -> ()")
        XCTAssertEqual(CrashSymbols.demangle("_dispatch_client_callout"), "_dispatch_client_callout")
    }

    func testImageKinds() {
        XCTAssertEqual(ImageRef(path: "/Applications/Coral.app/Contents/MacOS/Coral", app: .island), ImageRef(path: "/x/Coral.app/Contents/MacOS/Coral", app: .island))
        XCTAssertEqual(ImageRef(path: "/Applications/Coral.app/Contents/MacOS/Coral", app: .island).kind, .own)
        XCTAssertEqual(ImageRef(path: "/usr/lib/dyld", app: .island).kind, .apple)
        XCTAssertEqual(ImageRef(path: "/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit", app: .island).name, "AppKit")
        XCTAssertEqual(ImageRef(path: "/Applications/Slack.app/Contents/Frameworks/Hook.dylib", app: .island).kind, .other)
        XCTAssertEqual(ImageRef(path: "/Applications/Slack.app/Contents/Frameworks/Hook.dylib", app: .island).name, "")
        XCTAssertEqual(ImageRef(path: nil, app: .island).kind, .other)
    }
}
