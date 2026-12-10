@testable import CoralTerminal
import Foundation
import XCTest

/// T1.9 command suggestions, the pure parts: the shell's signed reports in output, the typed line read from cells, the
/// wire event, picking the grey text, the history files and what is never suggested, and the accept keys.
final class SuggestionTests: XCTestCase {
    // MARK: Reports in output

    private func scan(_ chunks: [String], _ scanner: inout ShellReportScanner) -> [ShellReportScanner.Report] {
        var found: [ShellReportScanner.Report] = []
        for chunk in chunks {
            let bytes = Array(chunk.utf8)
            found += bytes.withUnsafeBufferPointer { scanner.feed($0) }
        }
        return found
    }

    func testReportsAreFoundInAnySplitAndWithEitherEnd() {
        let text = "out\u{1b}]133;C\u{1b}\\\u{1b}]6973;k1;c;d=/tmp/a%20b;t=echo hi%3B ls\u{1b}\\more\u{1b}]6973;k1;f;x=2\u{07}"
        let whole = ShellReportScanner.Report(key: "k1", kind: "c", fields: ["d": "/tmp/a b", "t": "echo hi; ls"])
        let end = ShellReportScanner.Report(key: "k1", kind: "f", fields: ["x": "2"])
        // Every split point, so a report cut by a batch boundary still reads.
        for cut in 0...text.utf8.count {
            var scanner = ShellReportScanner()
            let bytes = Array(text.utf8)
            let parts = [String(decoding: bytes[..<cut], as: UTF8.self), String(decoding: bytes[cut...], as: UTF8.self)]
            // A split inside a multi-byte character can't be a String; those cuts are skipped (the text is ASCII).
            XCTAssertEqual(scan(parts, &scanner), [whole, end], "cut at \(cut)")
        }
    }

    func testOtherSequencesBrokenOnesAndTooLongOnesAreIgnored() {
        var scanner = ShellReportScanner()
        let long = String(repeating: "a", count: ShellReportScanner.maxReport + 10)
        let found = scan([
            "\u{1b}]69730;k;c;t=x\u{1b}\\",            // another OSC number
            "\u{1b}]6973;k;c;t=%zz\u{1b}\\",           // a broken escape
            "\u{1b}]6973;k;c;t=x\u{1b}[0m",             // an ESC that doesn't end it
            "\u{1b}]6973;k;r;t=\(long)\u{07}",           // too long
            "\u{1b}]6973;k;r;shell=zsh\u{07}",           // the one that reads
        ], &scanner)
        // A broken escape leaves out its field, not the report: a Tab list can still fall back.
        XCTAssertEqual(found, [ShellReportScanner.Report(key: "k", kind: "c", fields: [:]),
                               ShellReportScanner.Report(key: "k", kind: "r", fields: ["shell": "zsh"])])
    }

    func testOnlyKnownReportsBecomeEvents() {
        typealias R = ShellReportScanner.Report
        XCTAssertEqual(R(key: "k", kind: "c", fields: ["d": "/a", "t": "ls"]).event, .command(folder: "/a", text: "ls"))
        XCTAssertEqual(R(key: "k", kind: "f", fields: ["x": "-1"]).event, .finished(exit: -1))
        XCTAssertEqual(R(key: "k", kind: "r", fields: ["shell": "zsh", "evil": "1", "as": ""]).event,
                       .report(["shell": "zsh", "as": ""]))
        XCTAssertNil(R(key: "k", kind: "c", fields: ["t": "ls"]).event)
        XCTAssertNil(R(key: "k", kind: "f", fields: ["x": "nope"]).event)
        XCTAssertNil(R(key: "k", kind: "z", fields: [:]).event)
    }

    // MARK: The typed line

    private func cells(_ prompt: String, _ input: String, rest: String = "", width: Int = 40) -> [TypedCell] {
        var out = prompt.map { TypedCell(input: false, spacer: false, text: String($0)) }
        out += input.map { TypedCell(input: true, spacer: false, text: $0 == " " ? "" : String($0)) }
        out += rest.map { TypedCell(input: false, spacer: false, text: $0 == " " ? "" : String($0)) }
        while out.count < width { out.append(TypedCell(input: true, spacer: false, text: "")) }
        return out
    }

    func testTheLineIsTheInputCellsAndTheCursorMustBeAtItsEnd() {
        let row = cells("% ", "git st")
        XCTAssertEqual(TypedCell.line(row, cursor: 8, prompt: 3, oneRow: true), ShellLine(prompt: 3, text: "git st", atEnd: true))
        // Mid-line: no suggestion.
        XCTAssertFalse(TypedCell.line(row, cursor: 5, prompt: 3, oneRow: true).atEnd)
        // A line that wraps onto the next row: none either.
        XCTAssertFalse(TypedCell.line(row, cursor: 8, prompt: 3, oneRow: false).atEnd)
        // Blanks inside the line are spaces; trailing blanks aren't part of it.
        XCTAssertEqual(TypedCell.line(cells("$ ", "a  b"), cursor: 6, prompt: 1, oneRow: true).text, "a  b")
        // Nothing typed yet.
        XCTAssertEqual(TypedCell.line(cells("$ ", ""), cursor: 2, prompt: 1, oneRow: true), ShellLine(prompt: 1, text: "", atEnd: true))
    }

    func testARightPromptAfterTheCursorDoesNotCountButTypedTextDoes() {
        var row = cells("% ", "ls")
        row.replaceSubrange(30..<35, with: "10:42".map { TypedCell(input: false, spacer: false, text: String($0)) })
        XCTAssertEqual(TypedCell.line(row, cursor: 4, prompt: 1, oneRow: true), ShellLine(prompt: 1, text: "ls", atEnd: true))
        // Another program's grey text after the cursor is input: the cursor isn't at the end then.
        var theirs = cells("% ", "ls")
        theirs[6] = TypedCell(input: true, spacer: false, text: "x")
        XCTAssertFalse(TypedCell.line(theirs, cursor: 4, prompt: 1, oneRow: true).atEnd)
    }

    func testSpacesZleWroteOverALongerLineAreBlank() {
        // "cd my" typed over "cd Library/x": zle wrote spaces past the cursor; the space typed after "cd" stays.
        var row = cells("> ", "cd my", rest: "")
        for i in 7..<14 { row[i] = TypedCell(input: true, spacer: false, text: " ") }
        XCTAssertEqual(TypedCell.line(row, cursor: 7, prompt: 1, oneRow: true), ShellLine(prompt: 1, text: "cd my", atEnd: true))
        let typedSpace = cells("> ", "git", rest: "")
        var withSpace = typedSpace
        withSpace[5] = TypedCell(input: true, spacer: false, text: " ")
        XCTAssertEqual(TypedCell.line(withSpace, cursor: 6, prompt: 1, oneRow: true), ShellLine(prompt: 1, text: "git ", atEnd: true))
    }

    func testAWideCharacterTakesItsSpacer() {
        var row = cells("% ", "echo ")
        row[7] = TypedCell(input: true, spacer: false, text: "日")
        row[8] = TypedCell(input: true, spacer: true, text: "")
        XCTAssertEqual(TypedCell.line(row, cursor: 9, prompt: 1, oneRow: true), ShellLine(prompt: 1, text: "echo 日", atEnd: true))
    }

    // MARK: The wire

    func testShellEventsRoundTrip() throws {
        let session = UUID()
        let kinds: [ShellEvent.Kind] = [
            .line(ShellLine(prompt: 7, text: "git ché", atEnd: true, column: 300, row: 41)), .line(ShellLine(prompt: 0, text: "", atEnd: false)),
            .away, .command(folder: "/a b", text: "make\ttest"), .finished(exit: -3),
            .report(["shell": "zsh", "hist": "/Users/x/.zsh_history", "as": ""]),
        ]
        for kind in kinds {
            let message = Message.shellEvent(ShellEvent(session: session, kind: kind))
            XCTAssertEqual(try Message(message.frame), message)
            XCTAssertEqual(message.frameType.sinceVersion, 10)
        }
        XCTAssertGreaterThanOrEqual(TerminalKit.protocolVersion, 10)
    }

    // MARK: The Tab list (AC3)

    func testTabChoicesReadOnlyWhenEveryPartLinesUp() {
        typealias R = ShellReportScanner.Report
        let us = "\u{1f}"
        let good = R(key: "k", kind: "t", fields: ["n": "4", "w": "Lab\(us)my\\ dir\(us)push",
                                                    "s": "\(us)\(us)push  -- send it", "k": "dd-"])
        XCTAssertEqual(good.event, .choices(ShellChoices(list: 4, items: [
            ShellChoice(word: "Lab", line: "", kind: .folder), ShellChoice(word: "my\\ dir", line: "", kind: .folder),
            ShellChoice(word: "push", line: "push  -- send it", kind: .other),
        ])))
        var short = good
        short.fields["k"] = "dd"
        XCTAssertNil(short.event)
        var oddKind = good
        oddKind.fields["k"] = "ddx"
        XCTAssertNil(oddKind.event)
        var one = good
        one.fields = ["n": "1", "w": "a", "s": "", "k": "-"]
        XCTAssertNil(one.event)
        var emptyWord = good
        emptyWord.fields["w"] = "Lab\(us)\(us)push"
        XCTAssertNil(emptyWord.event)
        var tooMany = good
        let count = ShellChoices.most + 1
        tooMany.fields = ["n": "1", "w": (0..<count).map(String.init).joined(separator: us),
                          "s": String(repeating: us, count: count - 1), "k": String(repeating: "-", count: count)]
        XCTAssertNil(tooMany.event)
    }

    func testChoicesAndPicksRoundTrip() throws {
        let session = UUID()
        let choices = ShellChoices(list: 70000, items: [ShellChoice(word: "café", line: "café  -- a place", kind: .file),
                                                        ShellChoice(word: "b/", line: "", kind: .folder)],
                                   column: 300, row: 41)
        let event = Message.shellEvent(ShellEvent(session: session, kind: .choices(choices)))
        XCTAssertEqual(try Message(event.frame), event)
        let pick = Message.shellPick(ShellPickRequest(session: session, list: 3, index: 12))
        XCTAssertEqual(try Message(pick.frame), pick)
        XCTAssertEqual(pick.frameType.sinceVersion, 10)
        XCTAssertEqual(ShellPickRequest(session: session, list: 3, index: 12).bytes, Array("\u{1b}[6973;3;12~".utf8))
    }

    func testChoiceTextDropsZshsQuotingAndKeepsItsLine() {
        XCTAssertEqual(ChoiceText.title(word: #"my\ dir"#, folder: true), "my dir/")
        XCTAssertEqual(ChoiceText.title(word: #"a\\b"#, folder: false), #"a\b"#)
        XCTAssertEqual(ChoiceText.title(word: "x\u{1b}[31m", folder: false), "x[31m")
        XCTAssertEqual(ChoiceText.line("checkout    -- checkout branch or paths"), "Checkout branch or paths")
        XCTAssertNil(ChoiceText.line("--force"))
        XCTAssertEqual(ChoiceText.spoken(word: "src", line: "", folder: true), "src/, folder")
    }

    // MARK: Picking the grey text

    private func entry(_ text: String, _ folder: String = "/p", exit: Int32? = 0) -> CommandEntry {
        CommandEntry(text: text, folder: folder, exit: exit, at: Date())
    }

    func testThisPlaceFirstThenAnywhereThenTheShellsFileThenFailures() {
        let own = [entry("git status -s", "/p/sub"), entry("git stash", "/other"), entry("git stage x", "/p", exit: 1)]
        XCTAssertEqual(CommandSuggester.suggest(typed: "git st", place: "/p", own: own, shellHistory: ["git stuff"]), "git status -s")
        XCTAssertEqual(CommandSuggester.suggest(typed: "git st", place: "/q", own: own, shellHistory: ["git stuff"]), "git stash")
        XCTAssertEqual(CommandSuggester.suggest(typed: "git st", place: "/q", own: [own[2]], shellHistory: ["git stuff"]), "git stuff")
        XCTAssertEqual(CommandSuggester.suggest(typed: "git st", place: "/q", own: [own[2]], shellHistory: []), "git stage x")
        // The newest wins inside a tier; "/pp" is not inside "/p".
        let newer = [entry("npm run a", "/pp"), entry("npm run b", "/p"), entry("npm run c", "/p")]
        XCTAssertEqual(CommandSuggester.suggest(typed: "npm r", place: "/p", own: newer, shellHistory: []), "npm run c")
    }

    func testOnlyLongerOneLineMatchesAndNeverAKey() {
        let own = [entry("ls"), entry("ls -la\nrm x"), entry("export STRIPE_KEY=sk_live_abcdefghijklmnop"), entry("ls -l")]
        XCTAssertEqual(CommandSuggester.suggest(typed: "ls", place: nil, own: own, shellHistory: []), "ls -l")
        XCTAssertNil(CommandSuggester.suggest(typed: "export", place: nil, own: own, shellHistory: []))
        XCTAssertNil(CommandSuggester.suggest(typed: "   ", place: nil, own: own, shellHistory: []))
        XCTAssertNil(CommandSuggester.suggest(typed: "ls -l", place: nil, own: own, shellHistory: []))
    }

    func testThePlaceIsTheProjectWhenTheShellIsInsideIt() {
        XCTAssertEqual(CommandSuggester.place(folder: "/p/src", project: "/p"), "/p")
        XCTAssertEqual(CommandSuggester.place(folder: "/elsewhere", project: "/p"), "/elsewhere")
        XCTAssertEqual(CommandSuggester.place(folder: nil, project: "/p"), "/p")
    }

    func testSecretsOnACommandLine() {
        for secret in [
            "curl -H 'Authorization: Bearer abc' https://x", "export GITHUB_TOKEN=abc", "DB_PASSWORD=hunter2 npm start",
            "psql postgres://me:pw@db/x", "mysql -u root -phunter2", "app --api-key abc", "deploy --token=abc",
            "echo ghp_0123456789abcdefghijABCDEFGHIJ0123456789", "aws s3 ls # AKIAABCDEFGHIJKLMNOP",
        ] {
            XCTAssertTrue(HistorySecrets.looksSecret(secret), secret)
        }
        for plain in ["git status", "cd ~/code/monkey", "npm run build -- --watch", "git log --author=me", "ssh me@host"] {
            XCTAssertFalse(HistorySecrets.looksSecret(plain), plain)
        }
    }

    // MARK: History files

    func testZshHistoryPlainExtendedMultiLineAndMetafied() {
        var bytes = Array(": 1700000000:0;git status\nls -la\n: 1700000001:3;echo one\\\ntwo\n".utf8)
        // "日" is E6 97 A5, and zsh writes 0x97 as 0x83 then 0x97 ^ 32.
        bytes += Array("echo ".utf8) + [0xe6, 0x83, 0x97 ^ 32, 0xa5] + Array("\n".utf8)
        XCTAssertEqual(ShellHistoryFile.zsh(Data(bytes)).prefix(4), ["git status", "ls -la", "echo one\ntwo", "echo 日"])
        // Multi-line ones and duplicates go; newest kept once, order oldest to newest.
        let data = Data(": 1:0;git status\nls\necho one\\\ntwo\ngit status\n".utf8)
        XCTAssertEqual(ShellHistoryFile.commands(data, shell: "zsh"), ["ls", "git status"])
    }

    func testBashAndFishHistory() {
        XCTAssertEqual(ShellHistoryFile.commands(Data("#1700000000\nmake\n#1700000001\nmake test\n".utf8), shell: "bash"),
                       ["make", "make test"])
        let fish = "- cmd: git push\n  when: 1700000000\n- cmd: echo a\\\\b\n  when: 1\n  paths:\n    - x\n"
        XCTAssertEqual(ShellHistoryFile.commands(Data(fish.utf8), shell: "fish"), ["git push", "echo a\\b"])
        // A line that starts with a space was kept out of history on purpose.
        XCTAssertEqual(ShellHistoryFile.commands(Data(" secret thing\nls\n".utf8), shell: "bash"), ["ls"])
    }

    // MARK: Keys

    func testWhichKeysMayAccept() {
        XCTAssertTrue(SuggestionKeys.canAccept(KeyCombo(key: "right")))
        XCTAssertTrue(SuggestionKeys.canAccept(KeyCombo(key: "tab")))
        XCTAssertTrue(SuggestionKeys.canAccept(KeyCombo(key: "right", shift: true)))
        XCTAssertTrue(SuggestionKeys.canAccept(KeyCombo(key: "f", control: true)))
        XCTAssertFalse(SuggestionKeys.canAccept(KeyCombo(key: "f")))
        XCTAssertFalse(SuggestionKeys.canAccept(KeyCombo(key: "return", control: true)))
        XCTAssertFalse(SuggestionKeys.canAccept(KeyCombo(key: "space")))
        XCTAssertEqual(SuggestionKeys.menuChoices.map(SuggestionKeys.label), ["→", "Tab", "⇧→"])
    }

    func testOnlyPlainTextIsTyped() {
        XCTAssertTrue(SuggestionKeys.isTypeable("sh --local"))
        XCTAssertTrue(SuggestionKeys.isTypeable("é 日"))
        XCTAssertFalse(SuggestionKeys.isTypeable("x\n"))
        XCTAssertFalse(SuggestionKeys.isTypeable("x\u{1b}[200~"))
        XCTAssertFalse(SuggestionKeys.isTypeable("x\u{9b}"))
        XCTAssertFalse(SuggestionKeys.isTypeable("a\u{202e}b"))
        XCTAssertFalse(SuggestionKeys.isTypeable(""))
    }
}
