import TerminalKit
import XCTest
@testable import CoralTerminal

/// A Chat message with images on its way into an agent (T5.7): the one paste of the paths, the wait for the
/// agent's placeholders, then the text; and the line that keeps two messages of a tab apart. No window, no
/// terminal and no clock: the test plays the screen.
@MainActor
final class ImageSendTests: XCTestCase {
    /// A made-up tab: what the send did to it, in order, and the screens it shows one read after another.
    @MainActor
    private final class Tab {
        var events: [String] = []
        /// One per read; the last one stays. nil: the terminal is gone.
        var screens: [String?] = ["❯ "]
        var ready = MessageSend.Readiness.ready
        /// Whether the session host says the agent is the foreground process, one answer per ask; the last stays.
        var inFront = [true]
        var pastes = true
        /// Whether the agent has written its own copies of the images, one answer per ask; the last stays.
        var arrives = [true]
        var returns = true
        var typed: AgentLink.TypeResult = .answered(.typed)

        var seams: MessageSend.Seams {
            MessageSend.Seams(
                ready: {
                    self.events.append("ready")
                    return self.ready
                },
                inFront: {
                    self.events.append("front")
                    return self.inFront.count > 1 ? self.inFront.removeFirst() : self.inFront[0]
                },
                screen: {
                    self.events.append("screen")
                    return self.screens.count > 1 ? self.screens.removeFirst() : self.screens[0]
                },
                handing: { images, shown in self.events.append("handing \(images.count), \(shown) shown") },
                paste: { text in
                    self.events.append("paste \(text)")
                    return self.pastes
                },
                pasted: { self.events.append("pasted \($0.count)") },
                arrived: { _ in
                    self.events.append("arrived")
                    return self.arrives.count > 1 ? self.arrives.removeFirst() : self.arrives[0]
                },
                sleep: { self.events.append("sleep \($0 == .milliseconds(100) ? "100 ms" : "\($0)")") },
                type: { text in
                    self.events.append("type \(text)")
                    return self.typed
                },
                pressReturn: {
                    self.events.append("return")
                    return self.returns
                })
        }

        /// What reached the agent or the terminal: pastes, typed text, Return.
        var wentIn: [String] { events.filter { $0.hasPrefix("paste ") || $0.hasPrefix("type ") || $0 == "return" } }
    }

    private func image(_ name: String, in folder: String = "/Users/me/Library/Application Support/Coral Terminal/Images/t") -> PastedImage {
        PastedImage(id: name, tab: "t", number: nil, session: nil, file: URL(fileURLWithPath: "\(folder)/\(name).png"),
                    pixelSize: CGSize(width: 4, height: 6), pastedAt: Date(timeIntervalSince1970: 1_790_000_000))
    }

    private func message(_ text: String, _ images: [PastedImage] = []) -> MessageSend.Message {
        MessageSend.Message(text: text, images: images)
    }

    // MARK: The wait for the message box

    /// A tab after a relaunch: its session still runs, and its terminal is made only when `open` is asked.
    @MainActor
    private final class Reattached {
        var made: Bool
        var opens = 0
        var sleeps = 0
        /// One per look once the terminal is there; the last stays.
        var screens: [String]
        var started = true

        init(made: Bool = false, _ screens: [String]) {
            self.made = made
            self.screens = screens
        }

        func wait(_ kind: AgentKind = .claudeCode, opens can: Bool = true) async -> MessageSend.Readiness {
            await MessageSend.waitReady(
                kind,
                open: {
                    self.opens += 1
                    guard !self.made, can else { return false }
                    self.made = true
                    return true
                },
                look: {
                    guard self.made else { return .noTerminal }
                    return .screen(self.screens.count > 1 ? self.screens.removeFirst() : self.screens[0])
                },
                started: { self.started },
                sleep: { _ in self.sleeps += 1 })
        }
    }

    private let promptBox = "────\n❯ \n────\n  ? for shortcuts"
    private let dialog = "Do you want to proceed?\n❯ 1. Yes\n  2. No\n\nEnter to confirm · Esc to cancel"

    /// Seen 2026-12-24: Coral updated itself, the tab came back in Chat, and "yes" came back with "has its own screen
    /// open", since nothing had made its terminal.
    func testASendFromChatAfterARelaunchOpensTheTabsTerminal() async {
        let tab = Reattached(["", "  \n ", promptBox])
        let readiness = await tab.wait()
        XCTAssertEqual(readiness, .ready)
        XCTAssertEqual(tab.opens, 1)
    }

    /// A blank or half drawn terminal, with hooks heard already, must not count as ready: the dialog is on its way.
    func testADialogDrawnAfterARelaunchIsNeverAnswered() async {
        for screens in [["", dialog], ["", "Do you want to proceed?", dialog], [dialog]] {
            let readiness = await Reattached(screens).wait()
            XCTAssertEqual(readiness, .ownScreen, "\(screens)")
        }
    }

    func testATerminalThatCannotBeReadIsNotCalledADialog() async {
        let none = Reattached([promptBox])
        var readiness = await none.wait(opens: false)
        XCTAssertEqual(readiness, .notSeen)
        XCTAssertEqual(none.sleeps, MessageSend.readyPolls)
        for kind in [AgentKind.claudeCode, .codex] {
            readiness = await Reattached([""]).wait(kind)
            XCTAssertEqual(readiness, .notSeen, "a blank screen says nothing")
        }
        let starting = Reattached(made: true, ["Welcome to Claude Code"])
        starting.started = false
        readiness = await starting.wait()
        XCTAssertEqual(readiness, .notSeen)
    }

    func testAnOpenTerminalIsReadAtOnce() async {
        let tab = Reattached(made: true, [promptBox])
        let readiness = await tab.wait()
        XCTAssertEqual(readiness, .ready)
        XCTAssertEqual(tab.sleeps, 0)
    }

    func testAClosedTabEndsTheWait() async {
        var sleeps = 0
        let readiness = await MessageSend.waitReady(.claudeCode, open: { false }, look: { .closed }, started: { true },
                                                    sleep: { _ in sleeps += 1 })
        XCTAssertEqual(readiness, .notSeen)
        XCTAssertEqual(sleeps, 0)
    }

    /// Only a session the host still runs gets a terminal from a send; any other tab would get a new shell.
    func testOnlyAReattachedTabAwaitsItsTerminal() {
        let store = SurfaceStore()
        store.restore("back", session: UUID(), folder: "/tmp")
        store.prepare("new", folder: "/tmp", line: nil)
        XCTAssertTrue(store.awaitsTerminal("back"))
        XCTAssertFalse(store.awaitsTerminal("new"))
        XCTAssertFalse(store.openReattached("new"))
    }

    // MARK: One message

    func testThePathsGoInFirstThenTheTextOnceTheAgentShowsThem() async {
        let tab = Tab()
        tab.screens = ["❯ ", "❯ Pasting…", "❯ [Image #1]", "❯ [Image #1] [Image #2]", "❯ [Image #1] [Image #2]"]
        tab.arrives = [false, true]
        let outcome = await MessageSend.deliver(message("and in dark mode", [image("p-1-aa"), image("p-2-bb")]),
                                                kind: .claudeCode, seams: tab.seams)
        XCTAssertEqual(outcome, .sent)
        let folder = #"/Users/me/Library/Application\ Support/Coral\ Terminal/Images/t"#
        XCTAssertEqual(tab.events, [
            "ready",
            "front",
            "screen",
            "handing 2, 0 shown",
            "front",
            "paste \(folder)/p-1-aa.png \(folder)/p-2-bb.png",
            "pasted 2",
            "sleep 100 ms", "screen",
            "sleep 100 ms", "screen",
            // Both placeholders show, but Claude Code's own copies aren't written yet.
            "sleep 100 ms", "screen", "arrived",
            "sleep 100 ms", "screen", "arrived",
            "ready",
            "type and in dark mode",
        ], "one paste of both paths and nothing else in it, then the wait, then the words")
    }

    /// pi shows no mark for a pasted image: nothing is pasted, the paths go in the message for pi's read tool.
    func testPiGetsTheImagesPathsInTheMessage() async {
        let tab = Tab()
        tab.screens = ["", ""]
        let outcome = await MessageSend.deliver(message("what's wrong here?", [image("p-1-aa"), image("p-2-bb")]),
                                                kind: .pi, seams: tab.seams)
        XCTAssertEqual(outcome, .sent)
        let folder = "/Users/me/Library/Application Support/Coral Terminal/Images/t"
        XCTAssertEqual(tab.wentIn, ["type what's wrong here?\n\nImages: \(folder)/p-1-aa.png, \(folder)/p-2-bb.png"])
        XCTAssertEqual(MessageSend.piText(message("", [image("p-1-aa")])), "Image: \(folder)/p-1-aa.png")
    }

    func testSeveralPathsAreEachEscapedWithOneSpaceBetween() {
        XCTAssertEqual(ImagePaste.text(forPaths: ["/a b/1.png", "/c(d)/2 x.png", "/e/3.png"]),
                       #"/a\ b/1.png /c\(d\)/2\ x.png /e/3.png"#)
        XCTAssertEqual(ImagePaste.text(forPaths: ["/a/1.png"]), "/a/1.png")
        XCTAssertNil(ImagePaste.text(forPaths: []))
        XCTAssertNil(ImagePaste.text(forPaths: ["/a/1.png", "/b\n/2.png"]), "one unsafe path and nothing is pasted")
    }

    func testNothingIsPastedOrReturnedUnlessTheAgentIsInFront() async {
        // The agent quit: the terminal shows a shell, and the checks of its screen alone still pass.
        var tab = Tab()
        tab.inFront = [false]
        var outcome = await MessageSend.deliver(message("hi", [image("p-1-aa")]), kind: .claudeCode, seams: tab.seams)
        XCTAssertEqual(outcome, .failed(.notRunning, imagesIn: false), "the words and the chips come back")
        XCTAssertEqual(tab.wentIn, [], "no path on the shell's line")
        XCTAssertEqual(tab.events, ["ready", "front"])

        // It quit while Coral noted what it had: still nothing is pasted.
        tab = Tab()
        tab.inFront = [true, false]
        outcome = await MessageSend.deliver(message("hi", [image("p-1-aa")]), kind: .claudeCode, seams: tab.seams)
        XCTAssertEqual(outcome, .failed(.notRunning, imagesIn: false))
        XCTAssertEqual(tab.wentIn, [])

        // A message of only images: the agent quit while its image loaded. Return must not run the shell's line.
        tab = Tab()
        tab.screens = ["❯ ", "❯ [Image #1]"]
        tab.inFront = [true, true, false]
        outcome = await MessageSend.deliver(message("", [image("p-1-aa")]), kind: .claudeCode, seams: tab.seams)
        XCTAssertEqual(outcome, .failed(.notRunning, imagesIn: false))
        XCTAssertFalse(tab.events.contains("return"))
        XCTAssertEqual(tab.events.last, "front", "asked right before the key")

        // Words alone go through the session host, which checks for itself.
        tab = Tab()
        tab.inFront = [false]
        outcome = await MessageSend.deliver(message("hi"), kind: .claudeCode, seams: tab.seams)
        XCTAssertEqual(outcome, .sent)
        XCTAssertEqual(tab.events, ["ready", "type hi"])
    }

    func testPlaceholdersAlreadyOnScreenDoNotCount() async {
        let tab = Tab()
        // An earlier message's image is still near the bottom: one more must show, not just one.
        tab.screens = ["You: [Image #1] look\n❯ ", "You: [Image #1] look\n❯ ", "You: [Image #1] look\n❯ [Image #2]"]
        let outcome = await MessageSend.deliver(message("this too", [image("p-3-cc")]), kind: .claudeCode, seams: tab.seams)
        XCTAssertEqual(outcome, .sent)
        XCTAssertEqual(tab.events.filter { $0 == "screen" }.count, 3, "before the paste, and two looks after it")
        XCTAssertTrue(tab.events.contains("handing 1, 1 shown"), "what showed before is kept for the Return rule")
        XCTAssertEqual(tab.events.last, "type this too")
    }

    func testOnlyPlaceholdersInTheInputAreaCount() async {
        // The agent prints "[Image #9]" lines far above its box: they are no sign of the pasted image.
        let printed = (1...3).map { "● see [Image #\($0)]" } + (1...20).map { "line \($0)" }
        XCTAssertEqual(MessageSend.placeholders(atBottomOf: (printed + ["❯ "]).joined(separator: "\n"),
                                                rows: MessageSend.boxRows, kind: .claudeCode), 0)
        XCTAssertEqual(MessageSend.placeholders(atBottomOf: (printed + ["❯ [Image #4]"]).joined(separator: "\n"),
                                                rows: MessageSend.boxRows, kind: .claudeCode), 1)
        // A placeholder wrapped over two rows of the box is one.
        XCTAssertEqual(MessageSend.placeholders(atBottomOf: "❯ [Image #\n4] hi", rows: MessageSend.boxRows, kind: .claudeCode), 1)
        XCTAssertLessThan(MessageSend.boxRowsBefore, MessageSend.boxRows)
    }

    func testWhenTheImagesNeverShowNothingMoreIsTypedAndNothingIsSent() async {
        for text in ["hello", ""] {
            let tab = Tab()
            tab.screens = ["❯ "]
            let outcome = await MessageSend.deliver(message(text, [image("p-1-aa")]), kind: .claudeCode, seams: tab.seams)
            XCTAssertEqual(outcome, .failed(.imagesNotShown, imagesIn: true), "the words come back; the paths went in")
            XCTAssertEqual(MessageSend.polls, 100)
            XCTAssertEqual(MessageSend.pollEvery, .milliseconds(100), "10 s in all")
            XCTAssertEqual(tab.events.filter { $0 == "sleep 100 ms" }.count, 100)
            XCTAssertEqual(tab.wentIn.count, 1, "the one paste, and then no text and no Return")
            XCTAssertTrue(tab.wentIn[0].hasPrefix("paste "))
        }
        // The placeholders show, but Claude Code never writes its own copies: not in either.
        let tab = Tab()
        tab.screens = ["❯ ", "❯ [Image #1]"]
        tab.arrives = [false]
        let outcome = await MessageSend.deliver(message("hello", [image("p-1-aa")]), kind: .claudeCode, seams: tab.seams)
        XCTAssertEqual(outcome, .failed(.imagesNotShown, imagesIn: true))
        XCTAssertEqual(tab.wentIn.count, 1)
    }

    func testClaudesOwnCopiesAreWaitedForWhereCoralCanSeeThem() {
        XCTAssertTrue(MessageSend.copiesArrived(new: 2, count: 2, folderSeen: true, shownFor: .zero))
        XCTAssertFalse(MessageSend.copiesArrived(new: 1, count: 2, folderSeen: true, shownFor: .seconds(9)),
                       "one of two written: the paste isn't in yet, however long its placeholders show")
        XCTAssertTrue(MessageSend.copiesArrived(new: 3, count: 2, folderSeen: true, shownFor: .zero))
        // Claude Code keeps its temporary files where Coral doesn't look: none will ever be seen.
        XCTAssertFalse(MessageSend.copiesArrived(new: 0, count: 1, folderSeen: false, shownFor: .seconds(2)))
        XCTAssertTrue(MessageSend.copiesArrived(new: 0, count: 1, folderSeen: false, shownFor: .seconds(3)))
        XCTAssertEqual(MessageSend.folderPatience, .seconds(3))
    }

    func testATerminalThatGoesWhileWaitingBringsTheWordsBack() async {
        let tab = Tab()
        tab.screens = ["❯ ", "❯ Pasting…", nil]
        let outcome = await MessageSend.deliver(message("hello", [image("p-1-aa")]), kind: .claudeCode, seams: tab.seams)
        XCTAssertEqual(outcome, .failed(.unreachable, imagesIn: true),
                       "the tab is still there: the words come back with a toast (only a closed tab ends quietly)")
        XCTAssertEqual(tab.wentIn.count, 1, "nothing more is sent")
    }

    func testAMessageOfOnlyImagesEndsWithReturn() async {
        let tab = Tab()
        tab.screens = ["❯ ", "❯ [Image #1]"]
        var outcome = await MessageSend.deliver(message(" \n", [image("p-1-aa")]), kind: .codex, seams: tab.seams)
        XCTAssertEqual(outcome, .sent)
        XCTAssertEqual(Array(tab.events.suffix(4)), ["arrived", "ready", "front", "return"])
        XCTAssertFalse(tab.events.contains { $0.hasPrefix("type") }, "the session host types no empty message")
        // The terminal went just then: said, not dropped.
        let gone = Tab()
        gone.screens = ["❯ ", "❯ [Image #1]"]
        gone.returns = false
        outcome = await MessageSend.deliver(message("", [image("p-1-aa")]), kind: .codex, seams: gone.seams)
        XCTAssertEqual(outcome, .failed(.unreachable, imagesIn: true))
    }

    func testAMessageWithoutImagesIsTypedAsBefore() async {
        let tab = Tab()
        let outcome = await MessageSend.deliver(message("fix the build"), kind: .claudeCode, seams: tab.seams)
        XCTAssertEqual(outcome, .sent)
        XCTAssertEqual(tab.events, ["ready", "type fix the build"], "no paste, no wait, no look at the screen")
    }

    func testADialogThatCameUpWhileWaitingIsNeverAnsweredByTheSend() async {
        // The agent asked to run a tool while the image loaded: Return now would say yes to it.
        @MainActor final class Dialog { var up = false }
        let dialog = Dialog()
        for text in ["and in dark mode", ""] {
            let tab = Tab()
            tab.screens = ["❯ ", "❯ [Image #1]"]
            dialog.up = false
            var seams = tab.seams
            seams.ready = {
                tab.events.append("ready")
                return dialog.up ? .ownScreen : .ready
            }
            seams.pasted = { _ in dialog.up = true }
            let outcome = await MessageSend.deliver(message(text, [image("p-1-aa")]), kind: .claudeCode, seams: seams)
            XCTAssertEqual(outcome, .failed(.notReady, imagesIn: true), "the words come back; the image is in its box")
            XCTAssertEqual(tab.events.last, "ready")
            XCTAssertFalse(tab.events.contains { $0.hasPrefix("type") || $0 == "return" })
        }
    }

    func testWhatDoesNotGoOutSaysWhyAndWhereItsImagesAre() async {
        let one = [image("p-1-aa")]
        var tab = Tab()
        tab.ready = .ownScreen
        var outcome = await MessageSend.deliver(message("hi", one), kind: .claudeCode, seams: tab.seams)
        XCTAssertEqual(outcome, .failed(.notReady, imagesIn: false))
        XCTAssertEqual(tab.events, ["ready"], "a dialog is up: nothing is pasted into it")

        tab = Tab()
        tab.ready = .notSeen
        outcome = await MessageSend.deliver(message("hi", one), kind: .claudeCode, seams: tab.seams)
        XCTAssertEqual(outcome, .failed(.notSeen, imagesIn: false))
        XCTAssertEqual(tab.wentIn, [])

        tab = Tab()
        tab.pastes = false
        outcome = await MessageSend.deliver(message("hi", one), kind: .claudeCode, seams: tab.seams)
        XCTAssertEqual(outcome, .failed(.unreachable, imagesIn: false))
        XCTAssertFalse(tab.events.contains { $0.hasPrefix("type") })

        tab = Tab()
        tab.screens = [nil]
        outcome = await MessageSend.deliver(message("hi", one), kind: .claudeCode, seams: tab.seams)
        XCTAssertEqual(outcome, .failed(.unreachable, imagesIn: false), "no terminal before the paste: it all comes back")
        XCTAssertEqual(tab.wentIn, [])

        let unsafe = [image("p-1-aa", in: "/tmp/a\nb")]
        tab = Tab()
        outcome = await MessageSend.deliver(message("hi", unsafe), kind: .claudeCode, seams: tab.seams)
        XCTAssertEqual(outcome, .failed(.unreachable, imagesIn: false))
        XCTAssertEqual(tab.wentIn, [], "a path with a line break is never pasted")

        let answers: [(AgentLink.TypeResult, MessageSend.Outcome)] = [
            // The agent quit as the words went: the paths lie on a shell's line, so the images come back too.
            (.answered(.notRunning), .failed(.notRunning, imagesIn: false)),
            // The paste did go in: the chips must not come back, or a resend would paste the image twice.
            (.answered(.noSession), .failed(.unreachable, imagesIn: true)),
            (.answered(.busy), .failed(.busy, imagesIn: true)),
            (.answered(.tooLong), .failed(.tooLong, imagesIn: true)),
            (.notSent, .failed(.unreachable, imagesIn: true)),
            (.unconfirmed, .unconfirmed),
        ]
        for (answer, expected) in answers {
            tab = Tab()
            tab.screens = ["❯ ", "❯ [Image #1]"]
            tab.typed = answer
            outcome = await MessageSend.deliver(message("hi", one), kind: .claudeCode, seams: tab.seams)
            XCTAssertEqual(outcome, expected, "\(answer)")
        }
        // Without images nothing is in the agent's box.
        for (answer, expected) in [(AgentLink.TypeResult.answered(.busy), MessageSend.Outcome.failed(.busy, imagesIn: false)),
                                   (.answered(.noSession), .failed(.unreachable, imagesIn: false)),
                                   (.answered(.empty), .nothing)] {
            tab = Tab()
            tab.typed = answer
            outcome = await MessageSend.deliver(message("hi"), kind: .claudeCode, seams: tab.seams)
            XCTAssertEqual(outcome, expected, "\(answer)")
        }
        // Words the host finds nothing in, with images: the images still go, with Return.
        tab = Tab()
        tab.screens = ["❯ ", "❯ [Image #1]"]
        tab.typed = .answered(.empty)
        outcome = await MessageSend.deliver(message("\u{7}", one), kind: .claudeCode, seams: tab.seams)
        XCTAssertEqual(outcome, .sent)
        XCTAssertEqual(tab.events.last, "return")
    }

    func testEachAgentsPlaceholdersAreCountedInItsOwnForm() {
        let claude = "● Read [Image #1]\n❯ [Image #2] [Image #13] and [Image #] [Image #07] [Image 3] [image: a.png]"
        XCTAssertEqual(MessageSend.placeholders(in: claude, kind: .claudeCode), 3)
        XCTAssertEqual(MessageSend.placeholders(in: claude, kind: .codex), 3)
        XCTAssertEqual(MessageSend.placeholders(in: claude, kind: .openCode), 1)
        XCTAssertEqual(MessageSend.placeholders(in: claude, kind: .copilot), 1)
        XCTAssertEqual(MessageSend.placeholders(in: claude, kind: .shell), 0)
        XCTAssertEqual(MessageSend.placeholders(in: "[image: my shot.png] [image: ] [image: b.png]", kind: .copilot), 2)
        XCTAssertEqual(MessageSend.placeholders(in: "", kind: .claudeCode), 0)
        // agy: one line counts all it holds; once sent it reads "image(s)", which doesn't count.
        XCTAssertEqual(MessageSend.placeholders(in: "  ▸ 📎 1 media attached (file, 70 KB, image/png)  (ctrl+o to expand)",
                                                kind: .antigravity), 1)
        XCTAssertEqual(MessageSend.placeholders(in: "  ▸ 📎 2 media attached  (ctrl+o to expand)", kind: .antigravity), 2)
        XCTAssertEqual(MessageSend.placeholders(in: "  ▸ 📎 2 image(s) (140 KB)  (ctrl+o to expand)", kind: .antigravity), 0)
        XCTAssertEqual(MessageSend.placeholders(in: claude, kind: .antigravity), 0)
    }

    func testWhatComesBackKeepsItsOrder() {
        let a = image("p-1-aa"), b = image("p-2-bb"), c = image("p-3-cc")
        let back = MessageSend.returned([(message("first", [a]), true), (message("", [b]), false),
                                         (message("third", [c]), false)])
        XCTAssertEqual(back.text, "first\n\nthird")
        XCTAssertEqual(back.images, [b, c], "the first one's image is in the agent's box already")
        XCTAssertEqual(MessageSend.returned([]), message(""))
        XCTAssertTrue(message("hi").hasText)
        XCTAssertFalse(message(" \n\t").hasText)
    }

    // MARK: The line

    /// What happened on the line, and the messages held open until the test lets them end.
    @MainActor
    private final class Line {
        var log: [String] = []
        var held: [String: CheckedContinuation<Void, Never>] = [:]
        let line = SendLine()

        func add(_ text: String, tab: String, ends outcome: MessageSend.Outcome = .sent) {
            line.add(MessageSend.Message(text: text), tab: tab) { message in
                self.log.append("start \(message.text)")
                await withCheckedContinuation { self.held[message.text] = $0 }
                self.log.append("end \(message.text)")
                return outcome
            } finish: { message, outcome, behind in
                self.log.append("finish \(message.text) \(outcome == .sent ? "sent" : "not sent")"
                    + (behind.isEmpty ? "" : " behind: \(behind.map(\.text).joined(separator: ","))"))
            }
        }

        func release(_ text: String) {
            held.removeValue(forKey: text)?.resume()
        }

        /// Lets the line's task run until `text` shows in the log.
        func wait(for text: String) async {
            for _ in 0..<2000 where !log.contains(text) { await Task.yield() }
        }
    }

    func testASecondMessageWaitsBehindTheFirst() async {
        let line = Line()
        line.add("one", tab: "t")
        line.add("two", tab: "t")
        line.add("three", tab: "t")
        await line.wait(for: "start one")
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(line.log, ["start one"], "the others wait: nothing of theirs reaches the agent meanwhile")
        XCTAssertTrue(line.line.isBusy("t"))
        XCTAssertTrue(line.line.isWaiting("t"))
        line.release("one")
        await line.wait(for: "start two")
        XCTAssertEqual(line.log, ["start one", "end one", "finish one sent", "start two"])
        line.release("two")
        await line.wait(for: "start three")
        XCTAssertFalse(line.line.isWaiting("t"))
        line.release("three")
        await line.wait(for: "finish three sent")
        XCTAssertEqual(line.log, ["start one", "end one", "finish one sent", "start two", "end two", "finish two sent",
                                  "start three", "end three", "finish three sent"], "in the order they were sent")
        for _ in 0..<50 where line.line.isBusy("t") { await Task.yield() }
        XCTAssertFalse(line.line.isBusy("t"))
        // The line starts again for a later message.
        line.add("four", tab: "t")
        await line.wait(for: "start four")
        line.release("four")
        await line.wait(for: "finish four sent")
        XCTAssertEqual(line.log.last, "finish four sent")
    }

    func testEachTabHasItsOwnLine() async {
        let line = Line()
        line.add("one", tab: "t")
        line.add("other", tab: "u")
        await line.wait(for: "start one")
        await line.wait(for: "start other")
        XCTAssertEqual(Set(line.log), ["start one", "start other"], "another tab's message doesn't wait")
        line.release("other")
        await line.wait(for: "finish other sent")
        XCTAssertFalse(line.log.contains("end one"))
        line.release("one")
        await line.wait(for: "finish one sent")
    }

    func testAMessageWithNothingInItDoesNotHoldUpThoseBehindIt() async {
        let line = Line()
        line.add("blank", tab: "t", ends: .nothing)
        line.add("two", tab: "t")
        await line.wait(for: "start blank")
        line.release("blank")
        await line.wait(for: "start two")
        XCTAssertEqual(line.log, ["start blank", "end blank", "finish blank not sent", "start two"],
                       "nothing was behind it to take back: the next one goes")
        line.release("two")
        await line.wait(for: "finish two sent")
    }

    func testWhenOneDoesNotGoOutThoseBehindItComeBackWithIt() async {
        let line = Line()
        line.add("one", tab: "t", ends: .failed(.notRunning, imagesIn: false))
        line.add("two", tab: "t")
        line.add("three", tab: "t")
        await line.wait(for: "start one")
        line.release("one")
        await line.wait(for: "finish one not sent behind: two,three")
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(line.log, ["start one", "end one", "finish one not sent behind: two,three"],
                       "two and three were never started")
        XCTAssertFalse(line.line.isBusy("t"))
    }
}
