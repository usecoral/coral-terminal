import XCTest
@testable import CoralTerminal

/// K10b.1: Start on Coral's composer filled by a mod (`StartArming`, the "From mod" line). Times are given, never read.
@MainActor
final class StartCardTests: XCTestCase {
    private let shown = Date(timeIntervalSince1970: 2_000_000_000)

    /// Return in the first 0.8 s doesn't start; after it, a Return does, a held one never, Space never.
    func testReturnInTheFirstMomentDoesNotStart() {
        var arming = StartArming()
        arming.keyWindow(true, at: shown)
        XCTAssertFalse(arming.counts(.returnKey(repeating: false), at: shown.addingTimeInterval(0.5)))
        XCTAssertTrue(arming.counts(.returnKey(repeating: false), at: shown.addingTimeInterval(0.81)))
        XCTAssertFalse(arming.counts(.returnKey(repeating: true), at: shown.addingTimeInterval(3)), "a held Return never starts")
        XCTAssertFalse(arming.counts(.space, at: shown.addingTimeInterval(3)), "Space never starts")
        // An early Return starts the wait over.
        arming.restart(at: shown.addingTimeInterval(1))
        XCTAssertFalse(arming.counts(.returnKey(repeating: false), at: shown.addingTimeInterval(1.5)))
        XCTAssertTrue(arming.counts(.returnKey(repeating: false), at: shown.addingTimeInterval(1.81)))
    }

    /// It arms only in the key window, and leaving it starts the wait over; a click counts only when its press came
    /// after it armed.
    func testItArmsInTheKeyWindowAndAClickPressedEarlyDoesNotCount() {
        var arming = StartArming()
        arming.keyWindow(false, at: shown)
        XCTAssertFalse(arming.armed(at: shown.addingTimeInterval(5)))
        arming.keyWindow(true, at: shown.addingTimeInterval(5))
        XCTAssertFalse(arming.counts(.click(pressedAt: shown.addingTimeInterval(5.5)), at: shown.addingTimeInterval(6)))
        XCTAssertTrue(arming.counts(.click(pressedAt: shown.addingTimeInterval(5.9)), at: shown.addingTimeInterval(6)))
        XCTAssertTrue(arming.counts(.other, at: shown.addingTimeInterval(6)), "VoiceOver's press, once armed")
        arming.keyWindow(false, at: shown.addingTimeInterval(7))
        arming.keyWindow(true, at: shown.addingTimeInterval(8))
        XCTAssertFalse(arming.counts(.other, at: shown.addingTimeInterval(8.5)))
    }

    /// The "From mod" line says whose words they are and how many lines; the first start's line is the yes.
    func testTheFromModLineCountsLines() {
        func offer(_ task: String, first: Bool = false) -> ModStartOffer {
            ModStartOffer(mod: "board", modName: "Kanban", projectID: "p", task: task, kind: .claudeCode, model: nil, worktree: false,
                          branch: nil, from: nil, tab: nil, group: nil, firstUse: first)
        }
        XCTAssertEqual(offer(String(repeating: "line\n", count: 11) + "last").sourceLine, "From mod “Kanban” · 12 lines")
        XCTAssertEqual(offer("one").sourceLine, "From mod “Kanban” · 1 line")
        XCTAssertEqual(offer("").sourceLine, "From mod “Kanban” · no message")
        XCTAssertEqual(offer("Fix the login bug").branchShown(task: "Fix the login bug"), "wt/fix-the-login-bug")
        XCTAssertEqual(offer("", first: true).firstUseLine,
                       "First start from Kanban. Next time its buttons start agents with no message right away.")
    }

    /// Reduce Motion: no sweep. The button is drawn ready or not; nothing in it depends on the sweep to become ready
    /// (`ready` comes from the 0.8 s wait, `progress` is only the picture).
    func testReduceMotionNeedsNoSweepToBeReady() {
        let waiting = ArmingSendButton(progress: 0, ready: false) {}
        let ready = ArmingSendButton(progress: 0, ready: true) {}
        XCTAssertFalse(waiting.ready)
        XCTAssertTrue(ready.ready)
        XCTAssertEqual(StartArming.delay, 0.8)
    }

    // MARK: Files on the card

    /// Files go under the task, one path a line; none leaves the task as it is; a path with a line break is left out.
    func testFilesAreListedUnderTheTask() {
        XCTAssertEqual(StartFiles.task("Fix the login", paths: []), "Fix the login")
        XCTAssertEqual(StartFiles.task("Fix the login", paths: ["/a/shot one.png", "/b/spec.pdf"]),
                       "Fix the login\n\nAttached:\n/a/shot one.png\n/b/spec.pdf")
        XCTAssertEqual(StartFiles.task("Go", paths: ["/a/bad\nname.png"]), "Go")
        XCTAssertEqual(StartFiles.task("", paths: ["/b/spec.pdf"]), "Attached:\n/b/spec.pdf", "a file alone")
    }

    /// Claude Code may read each file's folder outside the working folder, each once; inside it needs nothing.
    func testReadDirsAreTheFoldersOutsideTheProject() {
        let dirs = StartFiles.readDirs(["/proj/src/a.swift", "/Users/me/Desktop/a.png", "/Users/me/Desktop/b.png",
                                        "/Users/me/Downloads/c.pdf"], working: "/proj")
        XCTAssertEqual(dirs, ["/Users/me/Desktop", "/Users/me/Downloads"])
        XCTAssertEqual(StartFiles.readDirs(["/project-two/x.txt"], working: "/project"), ["/project-two"],
                       "a sibling folder whose name starts the same is still outside")
    }
}
