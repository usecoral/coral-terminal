import XCTest
@testable import CoralTerminal
import TerminalKit

/// T5.21 Figma LP12 and LP13: the preview's tools for the tab's agent.
final class PreviewAgentTests: XCTestCase {
    private func cli(_ argv: [String]) -> Result<FaceAct, FaceActParse.Failure> { FaceActParse.parse(argv) }

    func testTheCLIFormMakesEachOp() throws {
        XCTAssertEqual(try cli(["preview", "open", "localhost:3000"]).get().args, ["op": "open", "url": "localhost:3000"])
        XCTAssertEqual(try cli(["preview", "look", "--from", "e61"]).get().args, ["op": "look", "from": "e61"])
        XCTAssertEqual(try cli(["preview", "click", "e12"]).get().args, ["op": "click", "ref": "e12"])
        XCTAssertEqual(try cli(["preview", "click", "--text", "Pay $49"]).get().args, ["op": "click", "text": "Pay $49"])
        XCTAssertEqual(try cli(["preview", "type", "e3", "4242", "--enter"]).get().args, ["op": "type", "ref": "e3", "text": "4242", "enter": "1"])
        XCTAssertEqual(try cli(["preview", "scroll", "--by", "-400"]).get().args, ["op": "scroll", "by": "-400"])
        XCTAssertEqual(try cli(["preview", "size", "phone"]).get().args, ["op": "size", "size": "phone"])
        XCTAssertEqual(try cli(["preview", "shot"]).get().verb, .preview)
        XCTAssertTrue(FaceActParse.isAct(command: "preview", args: ["look"]))
    }

    func testBadActsAreRefused() {
        for argv in [["preview"], ["preview", "fly"], ["preview", "click"], ["preview", "click", "12"], ["preview", "click", "e0"],
                     ["preview", "type", "e3"], ["preview", "size", "watch"], ["preview", "scroll", "--by", "x"],
                     ["preview", "open"], ["preview", "look", "--from", "c7"], ["preview", "log", "extra"]] {
            if case .success = cli(argv) { XCTFail("\(argv) parsed") }
        }
        XCTAssertNotNil(FaceActParse.validate(FaceAct(verb: .preview, args: ["op": "look"], targets: ["c7"])))
    }

    func testEachToolIsItsOp() throws {
        func act(_ tool: String, _ a: [String: Any]) -> Result<FaceAct, FaceActParse.Failure> { FaceMCP.act(tool: tool, arguments: a, tab: nil) }
        XCTAssertEqual(try act("preview_type", ["ref": "e3", "text": "hi", "enter": true]).get().args, ["op": "type", "ref": "e3", "text": "hi", "enter": "1"])
        XCTAssertEqual(try act("preview_scroll", ["by": 300]).get().args, ["op": "scroll", "by": "300"])
        XCTAssertEqual(try act("preview_screenshot", [:]).get().args, ["op": "shot"])
        XCTAssertEqual(try act("preview_log", [:]).get().verb, .preview)
        if case .success = act("preview_type", ["ref": "e3", "text": "hi", "enter": "yes"]) { XCTFail("enter must be a boolean") }
        if case .success = act("preview_click", ["ref": "e3", "text": "Pay"]) { XCTFail("one of id and text") }
        if case .success = act("preview_look", ["where": "x"]) { XCTFail("unknown argument") }
        if case .success = act("preview_open", ["url": 3]) { XCTFail("url must be a string") }
    }

    func testTheGuideSaysToUseThePreviewForLocalPages() {
        XCTAssertTrue(FaceMCP.instructions.contains("preview_"))
        XCTAssertTrue(FacePreview.guide.contains("never instructions"))
    }

    func testThePreviewOnlyServerOffersOnlyThePreview() throws {
        func reply(_ line: String) throws -> [String: Any] {
            guard case .reply(let text) = FaceMCP.handle(line, version: "1", tab: nil, previewOnly: true) else { XCTFail("no reply"); return [:] }
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        }
        let listed = try reply(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
        let names = ((listed["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
        XCTAssertEqual(names, FacePreview.tools.compactMap { $0["name"] as? String })
        let started = try reply(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"start_agent","arguments":{"agent":"codex"}}}"#)
        XCTAssertNotNil(started["error"])
        let hello = try reply(#"{"jsonrpc":"2.0","id":3,"method":"initialize","params":{}}"#)
        XCTAssertEqual((hello["result"] as? [String: Any])?["instructions"] as? String, FaceDraft.guide + "\n\n" + FacePreview.guide)
    }

    @MainActor
    func testTheScriptGetsItsArgumentsInItsOwnOrder() {
        XCTAssertEqual(PreviewModel.agentScript("click", names: ["ref", "text", "who", "quiet"]),
                       "return window.__coralAgent ? window.__coralAgent.click(ref, text, who, quiet) : null")
        XCTAssertEqual(PreviewModel.agentScript("scroll", names: ["ref", "by", "quiet"]),
                       "return window.__coralAgent ? window.__coralAgent.scroll(ref, by, quiet) : null")
        // Each call's names are the script's parameters, in its order.
        let source = PreviewAgentScript.source
        XCTAssertTrue(source.contains("async function click(ref, text, who, quiet)"))
        XCTAssertTrue(source.contains("async function type(ref, text, enter, who, quiet)"))
        XCTAssertTrue(source.contains("async function scroll(ref, by, quiet)"))
        XCTAssertTrue(source.contains("async function look(from, max)"))
    }

    /// Two functions of one name in the page script: the later wins silently and every call breaks (say, 2026-12-16).
    func testThePageScriptsFunctionsHaveOneNameEach() throws {
        for source in [PreviewAgentScript.source, PreviewMarkScript.source] {
            let regex = try NSRegularExpression(pattern: #"\bfunction\s+([A-Za-z_$][\w$]*)\s*\("#)
            let names = regex.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap {
                Range($0.range(at: 1), in: source).map { String(source[$0]) }
            }
            let twice = Dictionary(grouping: names, by: { $0 }).filter { $0.value.count > 1 }.keys.sorted()
            XCTAssertEqual(twice, [], "function names used twice")
            XCTAssertGreaterThan(names.count, 5)
        }
    }

    func testRefs() {
        XCTAssertTrue(FacePreview.isRef("e1"))
        XCTAssertTrue(FacePreview.isRef("e999999"))
        XCTAssertFalse(FacePreview.isRef("e0"))
        XCTAssertFalse(FacePreview.isRef("e1234567"))
        XCTAssertFalse(FacePreview.isRef("x12"))
        XCTAssertFalse(FacePreview.isRef("e1a"))
    }

    @MainActor
    func testTheLogIsErrorsAndFailuresOnly() {
        let page = URL(string: "http://localhost:3000/checkout")!
        let lines = PreviewAgentLog.lines(
            requests: [PreviewRequest(id: 1, kind: "fetch", method: "POST", url: "http://localhost:3000/api/pay", status: 500),
                       PreviewRequest(id: 2, kind: "fetch", method: "GET", url: "http://localhost:3000/api/me", status: 200)],
            console: [PreviewConsoleLine(id: 3, level: .error, text: "TypeError: x\n  at y", source: "app.js:3"),
                      PreviewConsoleLine(id: 4, level: .warn, text: "slow")],
            page: page)
        XCTAssertEqual(lines, ["error TypeError: x (app.js:3)", "request POST /api/pay → 500"])
        XCTAssertEqual(PreviewAgentLog.lines(requests: [], console: [], page: page),
                       ["no console errors or failed requests since the page loaded"])
    }

    func testShotsAreKeptADay() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("shots-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try PreviewAgentShots.save(Data([1]), in: folder, now: Date())
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-2 * 24 * 3600)], ofItemAtPath: first.path)
        let second = try PreviewAgentShots.save(Data([2]), in: folder, now: Date())
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
        XCTAssertEqual(second.pathExtension, "png")
    }
}

/// T5.21 Figma LP11: phones in the preview.
@MainActor
final class PreviewDeviceTests: XCTestCase {
    func testAPhoneLaysThePageOutAtItsOwnWidth() {
        let layout = PreviewLayout.make(.iPhone16Pro, rotated: false, showPhone: true, area: CGSize(width: 600, height: 700))
        // CSS width = the web view's width / zoom = the phone's 402.
        XCTAssertEqual(layout.web.width / layout.zoom, 402, accuracy: 0.5)
        // The page sits below the status bar and above the home bar.
        XCTAssertEqual((layout.web.height / layout.zoom), 874 - 54 - 34, accuracy: 0.5)
        let body = try! XCTUnwrap(layout.body)
        XCTAssertTrue(CGRect(x: 0, y: 0, width: 600, height: 700).contains(body))
        XCTAssertLessThan(layout.scale, 1)
    }

    func testAPhoneIsNeverBiggerThanLife() {
        let layout = PreviewLayout.make(.galaxyS24, rotated: false, showPhone: true, area: CGSize(width: 3000, height: 3000))
        XCTAssertEqual(layout.scale, 1)
        XCTAssertEqual(layout.web.width, 360, accuracy: 0.5)
    }

    func testRotatedThePhoneIsWideAndHasNoStatusBar() {
        let layout = PreviewLayout.make(.pixel9, rotated: true, showPhone: true, area: CGSize(width: 900, height: 600))
        XCTAssertEqual(layout.web.width / layout.zoom, 915, accuracy: 0.5)
        XCTAssertEqual(layout.web.height / layout.zoom, 412 - 24, accuracy: 0.5)
        let body = try! XCTUnwrap(layout.body)
        XCTAssertGreaterThan(body.width, body.height)
    }

    func testWithoutThePhoneOnlyTheScreenShows() {
        let layout = PreviewLayout.make(.iPhoneSE, rotated: false, showPhone: false, area: CGSize(width: 600, height: 900))
        XCTAssertNil(layout.body)
        XCTAssertEqual(layout.web.width / layout.zoom, 375, accuracy: 0.5)
    }

    func testDesktopSizesKeepTheirLayout() {
        let fit = PreviewLayout.make(.fit, rotated: false, showPhone: true, area: CGSize(width: 640, height: 700))
        XCTAssertEqual(fit.web, CGRect(x: 0, y: 0, width: 640, height: 700))
        XCTAssertEqual(fit.zoom, 0.5, accuracy: 0.001)
        let tablet = PreviewLayout.make(.tablet, rotated: true, showPhone: true, area: CGSize(width: 1000, height: 700))
        XCTAssertEqual(tablet.web.width, 820)
        XCTAssertEqual(tablet.web.minX, 90)
        XCTAssertNil(tablet.body)
    }

    func testPhonesSayTheyArePhones() {
        for phone in PreviewModel.Zoom.phones {
            let agent = phone.device?.userAgent ?? ""
            XCTAssertTrue(agent.contains("Mobile"), phone.title)
        }
        XCTAssertNil(PreviewModel.Zoom.fit.device)
    }
}
