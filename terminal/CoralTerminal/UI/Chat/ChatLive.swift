import Foundation
import TerminalKit

/// T5.1 and T5.8: when a tab the start card started gets Chat, and when its agent is ready for a message. Pure, so
/// tests pin the rules.
enum ChatLive {
    /// The agents Chat reads and sends to.
    static let kinds: Set<AgentKind> = [.claudeCode, .codex, .antigravity, .pi]

    /// A started tab of one of `kinds`, while the session host takes messages for agents (`linked`, protocol v5).
    /// Others keep their Terminal face only: Chat can't read their sessions or send to them yet.
    static func allows(_ launch: TabLaunch, linked: Bool) -> Bool {
        linked && launch.state == .started && kinds.contains(launch.kind) && !launch.isSample
    }

    /// Whether the tab has a Chat face: a live one (`allows`), or one whose agent is still starting, so a tab that opens
    /// in Chat never shows its terminal first. Nothing is typed into the agent until `allows`, so a start doesn't wait
    /// for the link, which may still be coming up (the first tab after Coral opens).
    static func shows(_ launch: TabLaunch, linked: Bool) -> Bool {
        guard launch.state == .starting else { return allows(launch, linked: linked) }
        return kinds.contains(launch.kind) && !launch.isSample
    }

    /// The agent the session host checks for before it types (`AgentTypeRequest.agent`). nil for a kind Chat can't
    /// send to.
    static func hookAgent(_ kind: AgentKind) -> HookAgent? {
        switch kind {
        case .claudeCode: .claudeCode
        case .codex: .codex
        case .antigravity: .antigravity
        case .pi: .pi
        default: nil
        }
    }

    /// Whether the agent can take a message now (`claudeReady`, `codexReady`, `antigravityReady`). `started`: the
    /// host heard a hook from the tab.
    static func ready(_ kind: AgentKind, screen: String, started: Bool) -> Bool {
        switch kind {
        case .claudeCode: claudeReady(screen, started: started)
        case .codex: codexReady(screen)
        case .antigravity: antigravityReady(screen)
        case .pi: piReady(screen)
        default: false
        }
    }

    /// Whether the agent's footer says a turn is under way: Claude Code and Codex "esc to interrupt", agy "esc to
    /// cancel", or agy holding queued messages.
    static func working(_ kind: AgentKind, screen: String) -> Bool {
        let bottom = bottomLines(screen)
        if kind == .antigravity { return antigravityBusyMarks.contains(where: bottom.contains) }
        if kind == .pi { return piWorking(rows(bottom)) }
        return bottom.lowercased().contains("esc to interrupt")
    }

    /// agy's footer under its prompt box (idle, working, a mode hint), as Antigravity CLI 1.5 draws it.
    static let antigravityPromptMarks = ["? for shortcuts", "esc to cancel", "shift+tab to cycle",
                                         "Press up to edit queued messages"]
    /// agy's footer while a turn runs, or while messages wait in its queue.
    static let antigravityBusyMarks = ["esc to cancel", "Press up to edit queued messages"]
    /// The key hint row agy draws under a list in its prompt's place: folder trust ("↑/↓ Navigate · enter
    /// Confirm"), a question ("· enter Select · esc Skip") and a permission ("· f full diff"). Keys typed into one are
    /// taken as picks (seen 2026-12-08: a message typed over an edit prompt approved the edit).
    static let antigravityListMarks = ["↑/↓ Navigate", "enter Select", "enter Confirm", "esc Skip"]

    /// Whether agy can take a message: idle, no list in its prompt's place, and its prompt box drawn (a "> " row
    /// between two rules). Before the box shows, agy may drop what comes. While a turn runs agy would queue a message
    /// (seen 2026-12-08), but it can open a permission list at any moment of a turn, between this check and the
    /// host's write, and the message's Return would then pick the list's first row ("Yes, accept this change"). Idle,
    /// agy opens no list of its own, so a message only goes in then.
    static func antigravityReady(_ screen: String) -> Bool {
        let bottom = bottomLines(screen)
        guard !antigravityListMarks.contains(where: bottom.contains),
              !antigravityBusyMarks.contains(where: bottom.contains) else { return false }
        return antigravityPromptRow(rows(bottom), closed: false) != nil
    }

    // MARK: pi

    /// The key hint row pi 1.10 draws under a dialog in its editor's place (an extension's confirm or select, Coral's
    /// "Coral: allow git push?"): "↑↓ navigate  enter select  escape/ctrl+c cancel". A message's Return would pick.
    static let piListMarks = ["↑↓ navigate", "enter select", "escape/ctrl+c cancel"]

    /// pi's editor's top rule carries words while a turn runs: its spinner ("── ⠼ Working ──────"), "Retrying (1/3)
    /// in 2s…", "Compacting context…", or an extension's own working message. A plain rule has none.
    static func piWorking(_ rows: [String]) -> Bool {
        rows.contains { $0.hasPrefix("── ") && !isBorder($0) }
    }

    /// pi's own pickers drawn in its editor's place (pi 1.10's /model, /thinking, /fork, /tree, /resume) and its
    /// slash command menu under the editor: their hint rows, counters and pointers. Return would pick from them.
    /// Only the editor's place and what is under it count: a reply above may hold "→" or "(1/2)" itself.
    static func piPicker(_ rows: [String]) -> Bool {
        let hints = ["enter to select", "to cancel", "↑/↓ move", "type to search", "select a user message"]
        let rules = rows.indices.filter { isBorder(rows[$0]) }
        let from = rules.count >= 2 ? rules[rules.count - 2] : 0
        return rows[from...].contains { row in
            let lower = row.lowercased()
            return hints.contains(where: lower.contains) || row.hasPrefix("→ ") || row.hasPrefix("› ") || row == ">"
                || row.wholeMatch(of: /\(\d+\/\d+\)/) != nil || row.wholeMatch(of: /Message \d+ of \d+/) != nil
        }
    }

    /// pi's editor as pi 1.10 draws it: a full-width rule, the lines of a draft (one empty line when there is
    /// none), another rule, then its footer (the folder, then the usage and model). The rows between the last two
    /// rules (none for an empty editor: `bottomLines` drops blank rows); nil when the editor isn't on screen.
    static func piEditor(_ rows: [String]) -> ArraySlice<String>? {
        let rules = rows.indices.filter { isBorder(rows[$0]) }
        guard rules.count >= 2, let bottom = rules.last else { return nil }
        return rows[(rules[rules.count - 2] + 1)..<bottom]
    }

    /// Whether pi can take a message: its editor on screen, no dialog in its place, no turn running. pi would queue a
    /// message mid-turn, but an extension can open a dialog at any moment of a turn (Coral's own ask for a risky
    /// action), and the message's Return would answer it: like agy, a message goes in only while pi is idle.
    static func piReady(_ screen: String) -> Bool {
        let bottom = bottomLines(screen)
        let rows = rows(bottom)
        guard !piListMarks.contains(where: bottom.contains), !piWorking(rows), !piPicker(rows) else { return false }
        return piEditor(rows) != nil
    }

    /// The index of agy's prompt row in `rows`: the last row starting with ">" with a rule right above it, and with
    /// `closed`, right below it too (a draft of more lines pushes that rule down). A list's pointer ("> 1. Red") has
    /// no rule right above it, and a draft's own "> quote" line none either.
    static func antigravityPromptRow(_ rows: [String], closed: Bool = true) -> Int? {
        guard let at = rows.indices.last(where: { $0 > 0 && rows[$0].hasPrefix(">") && isBorder(rows[$0 - 1]) })
        else { return nil }
        if closed { guard at + 1 < rows.count, isBorder(rows[at + 1]) else { return nil } }
        return at
    }

    /// agy's hint in an empty prompt: "Auto mode: edits & safe commands auto-approved (shift+tab to cycle)", "Plan
    /// mode: research & plan only (shift+tab to cycle)".
    static func isAntigravityHint(_ text: String) -> Bool {
        text.wholeMatch(of: #/[A-Z][A-Za-z]* mode: .+ \(shift\+tab to cycle\)/#) != nil
    }

    /// The screen's rows, trimmed, with Claude Code's side borders taken off.
    private static func rows(_ bottom: String) -> [String] {
        bottom.split(separator: "\n").map { line -> String in
            var row = line.trimmingCharacters(in: .whitespaces)
            // Claude Code draws its box with side borders on some versions.
            if row.hasPrefix("│") { row.removeFirst() }
            if row.hasSuffix("│") { row.removeLast() }
            return row.trimmingCharacters(in: .whitespaces)
        }
    }

    /// Whether Claude Code's prompt box is on `screen` (its viewport text), so a message sent now isn't lost. T0.9
    /// found that input sent before Claude Code draws its prompt box is silently lost; the box shows 0.6 to 1.8 s
    /// after start; while a turn is busy, a message goes into Claude's own queue. A dialog with "Enter to confirm"
    /// (folder trust, for one) would take the message as its answer, so it counts as not ready. Its footer markers
    /// say so at once; with none (a footer hidden or changed), `started` does: the host heard a hook from the tab,
    /// so Claude Code is past startup and its prompt box is drawn.
    static func claudeReady(_ screen: String, started: Bool) -> Bool {
        let bottom = bottomLines(screen)
        guard !claudeDialog(bottom) else { return false }
        return started || claudePromptMarks.contains(where: bottom.contains)
    }

    /// Claude Code's footer under its prompt box, and the hint of a dialog drawn in its place.
    static let claudePromptMarks = ["? for shortcuts", "esc to interrupt", "shift+tab to cycle"]
    static let claudeDialogMarks = ["enter to confirm", "esc to cancel"]

    /// Whether Claude Code's dialog hint is in `bottom`, in either case: it was "Enter to confirm · Esc to cancel", and is
    /// all lowercase since (seen 2026-12-23). Missed, a message's Return would pick its first row, "No, exit" in folder trust.
    static func claudeDialog(_ bottom: String) -> Bool {
        claudeDialogMarks.contains(where: unwrapped(bottom).lowercased().contains)
    }

    /// Whether Codex draws a list in its composer's place.
    static func codexList(_ bottom: String) -> Bool {
        codexListMarks.contains(where: unwrapped(bottom).contains)
    }

    /// The words with single spaces: a narrow terminal breaks a hint in two ("… · esc to" / "  cancel").
    static func unwrapped(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Codex's composer, and the hints of a list it draws in its place (T0.9).
    static let codexPromptMarks = ["context left", "Ask Codex", "? for shortcuts", "esc to interrupt"]
    static let codexListMarks = ["Yes, proceed", "tell Codex what to do differently", "enter select", "enter continue",
                                 "enter confirm", "esc back", "esc quit", "esc save"]

    /// What a dialog in the agent's own screen asks, when Chat has no card for it.
    enum TerminalAsk: Equatable, Sendable {
        /// "Do you trust this folder?", before the agent's first turn in a new one.
        case folderTrust
        case other

        func line(_ agent: String) -> String {
            switch self {
            case .folderTrust: "\(agent) asks if you trust this folder"
            case .other: "\(agent) asks something in Terminal"
            }
        }
    }

    /// Whether `bottom` holds the hint row of a dialog drawn in the message box's place.
    private static func asks(_ kind: AgentKind, bottom: String) -> Bool {
        switch kind {
        case .claudeCode: claudeDialog(bottom)
        case .codex: codexList(bottom)
        case .antigravity: antigravityListMarks.contains(where: bottom.contains)
        case .pi: piListMarks.contains(where: bottom.contains)
        default: false
        }
    }

    /// Whether something on `screen` is why a message can't go in: a dialog, pi's own pickers, or a turn of an agent
    /// that takes messages only while idle.
    static func ownScreen(_ kind: AgentKind, screen: String) -> Bool {
        let bottom = bottomLines(screen)
        if asks(kind, bottom: bottom) { return true }
        if kind == .pi, piPicker(rows(bottom)) { return true }
        return (kind == .pi || kind == .antigravity) && working(kind, screen: screen)
    }

    /// The dialog at the bottom of the agent's screen, in its message box's place; nil with none. `needsYou`: its tab
    /// says it waits for the person. `hooked`: the host heard a hook from it. A hooked agent that doesn't wait asks
    /// nothing, whatever words its screen holds; one with no hook yet may be at its first question.
    static func terminalAsk(_ kind: AgentKind, screen: String, needsYou: Bool, hooked: Bool) -> TerminalAsk? {
        guard needsYou || !hooked, !working(kind, screen: screen) else { return nil }
        let bottom = bottomLines(screen)
        guard asks(kind, bottom: bottom) else { return nil }
        let words = bottom.lowercased()
        return words.contains("trust") && (words.contains("folder") || words.contains("director") || words.contains("workspace"))
            ? .folderTrust : .other
    }

    /// Whether the agent has drawn its own screen (T5.16): its prompt box, or a dialog in its place, is on `screen`.
    /// `hooked`: the host heard a hook from the tab, so the agent is past startup. Until then Chat says it's starting.
    static func agentShowing(_ kind: AgentKind, screen: String, hooked: Bool) -> Bool {
        guard !hooked else { return true }
        let bottom = bottomLines(screen)
        let marks = switch kind {
        case .codex: codexPromptMarks + codexListMarks
        case .antigravity: antigravityPromptMarks + antigravityListMarks
        case .pi: piListMarks
        default: claudePromptMarks
        }
        if kind != .codex, kind != .antigravity, kind != .pi, claudeDialog(bottom) { return true }
        if kind == .pi, piEditor(rows(bottom)) != nil { return true }
        return marks.contains(where: bottom.contains)
    }

    /// The message box after a message that didn't go out comes back: in front of anything typed since, a blank line
    /// apart, so nothing is lost.
    static func restored(_ failed: String, into current: String) -> String {
        current.isEmpty ? failed : failed + "\n\n" + current
    }

    /// Whether Codex can take a message now. Its composer keeps what comes early, but a list it draws in its place (an
    /// approval, `/model`, folder trust) takes Return as a pick: the message would answer it, an approval with Yes.
    /// T0.9: such a list ends in a key hint line ("enter … · esc …").
    static func codexReady(_ screen: String) -> Bool {
        let bottom = bottomLines(screen)
        return !codexList(bottom)
    }

    /// Whether the agent's prompt row is drawn and empty, so a message typed now (with its Return) can't send what the
    /// person was half way through typing there (I3, a mod's send). A positive match only, and never while the agent
    /// works ("esc to interrupt" in its footer):
    /// - Claude Code: a "> " (or "❯ ") row with nothing after it but its own "Try "…"" hint, with the box's border
    ///   right above and right below it (`isBorder`), so neither a draft's other lines nor a pointer under the box count.
    /// - Codex: a "› " row ("» " at Ultra) with nothing or one of its own hints, the first row of its composer, followed
    ///   only by its footer.
    /// Anything else (text in the row, a list, a dialog, no row at all) is not empty.
    /// `anyWords`: words in the row pass too. They may be the agent's own grey suggestion (a next prompt, a hint Coral
    /// doesn't know), which reads like a draft: only `ModelSwitch.onlySuggests` tells the two apart.
    /// - agy: its prompt row (`antigravityPromptRow`) with nothing or its mode hint, no list, nothing queued.
    static func inputEmpty(_ kind: AgentKind, screen: String, anyWords: Bool = false) -> Bool {
        let bottom = bottomLines(screen)
        guard !working(kind, screen: screen) else { return false }
        let rows = rows(bottom)
        if kind == .pi {
            guard !piListMarks.contains(where: bottom.contains), !piPicker(rows), let editor = piEditor(rows) else { return false }
            return editor.allSatisfy(\.isEmpty)
        }
        if kind == .antigravity {
            guard !antigravityListMarks.contains(where: bottom.contains), let at = antigravityPromptRow(rows)
            else { return false }
            let rest = rows[at].dropFirst().trimmingCharacters(in: .whitespaces)
            return rest.isEmpty || isAntigravityHint(rest)
        }
        let marks: [Character] = kind == .codex ? ["›", "»"] : [">", "❯"]
        guard let at = rows.lastIndex(where: { $0.first.map(marks.contains) == true }) else { return false }
        let rest = rows[at].dropFirst().trimmingCharacters(in: .whitespaces)
        // A numbered list's pointer ("❯ 1. Yes") is a list, not the prompt.
        if rest.first?.isNumber == true { return false }
        let below = at + 1 < rows.count ? rows[at + 1] : nil
        if kind == .codex {
            guard rest.isEmpty || anyWords || codexHints.contains(rest) else { return false }
            // Nothing of a draft under it: the footer, the composer's bottom border (0.174 draws one, MS0.2), 0.174's
            // status line with its hint row right under it, or the screen's end.
            guard let below else { return true }
            if isCodexFooter(below) || isBorder(below) { return true }
            let after = at + 2 < rows.count ? rows[at + 2] : nil
            return isCodexStatusLine(below) && after.map { $0.contains("? for shortcuts") || isCodexFooter($0) } == true
        }
        guard rest.isEmpty || anyWords || (rest.hasPrefix("Try \"") && rest.hasSuffix("\"") && rest.count > 6) else { return false }
        guard at > 0, isBorder(rows[at - 1]), let below, isBorder(below) else { return false }
        return true
    }

    /// The next prompt Claude Code suggests, grey in its empty prompt row after a turn ("❯ yes, fix it"); nil with none.
    /// On screen it reads like a draft, but the cursor tells them apart (seen 2026-12-24, 2.1.357): it waits right after
    /// "❯ " in front of a suggestion, and after the words of a draft. `cursor`: its cell, from the top left. A long
    /// suggestion wraps onto lines set in by two spaces. Its own "Try "…"" example is no suggestion. The other agents
    /// have fixed hints only.
    static func suggestion(_ kind: AgentKind, screen: String, cursor: (row: Int, column: Int)) -> String? {
        guard kind == .claudeCode, cursor.column == 2, !working(kind, screen: screen),
              !claudeDialog(bottomLines(screen)) else { return nil }
        let lines = screen.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        func border(_ row: Int) -> Bool { isBorder(lines[row].trimmingCharacters(in: .whitespaces)) }
        guard cursor.row > 0, lines.indices.contains(cursor.row), border(cursor.row - 1),
              let mark = lines[cursor.row].first, mark == "❯" || mark == ">" else { return nil }
        let rest = lines.indices[(cursor.row + 1)...]
        guard let end = rest.first(where: border), end - cursor.row <= 6,
              lines[(cursor.row + 1)..<end].allSatisfy({ $0.hasPrefix("  ") }) else { return nil }
        let words = unwrapped(String(lines[cursor.row].dropFirst()) + "\n" + lines[(cursor.row + 1)..<end].joined(separator: "\n"))
        guard !words.isEmpty, !(words.hasPrefix("Try \"") && words.hasSuffix("\"")),
              !words.hasPrefix("Press up to edit") else { return nil }
        return words
    }

    /// A line of Claude Code's input box border: box-drawing characters only ("────", "╭───╮", "╰───╯").
    static func isBorder(_ row: String) -> Bool {
        row.count >= 3 && row.unicodeScalars.allSatisfy { (0x2500...0x257F).contains($0.value) }
    }

    /// Codex's footer under its composer, by its shape: "100% context left" (after the model's name or not), or one of
    /// its known hint rows. A row of a draft ("remember to send the invoice") is none of these.
    static func isCodexFooter(_ row: String) -> Bool {
        if row.wholeMatch(of: /(?:[A-Za-z0-9._\-]+ · )?\d{1,3}% context left/) != nil { return true }
        return codexFooterRows.contains(row) || row.hasPrefix("⏎ send ")
    }

    /// Codex 0.174's status line under its composer (seen 2026-12-13, MS0.2): the model, maybe its effort, then the
    /// folder, then maybe the thread's title ("GPT-6-Astra high · ~/coral · Reply OK"; 0.180 writes "GPT-6.3 Astra"). Only trusted with the hint row
    /// under it (`inputEmpty`).
    static func isCodexStatusLine(_ row: String) -> Bool {
        row.wholeMatch(of: /[A-Za-z0-9._\-]+(?: [A-Za-z0-9.\-]+){0,4} · [~\/].*/) != nil
    }

    static let codexFooterRows: Set<String> = ["? for shortcuts", "⏎ send"]

    /// The hints Codex shows in an empty composer (Hypothesis: the list in its source as of 2026-11; a hint not here
    /// counts as text, so the send waits).
    static let codexHints: Set<String> = [
        "Ask Codex to do anything", "Explain this codebase", "Summarize recent commits", "Implement {feature}",
        "Find and fix a bug in @filename", "Write tests for @filename", "Improve documentation in @filename",
        "Run /review on my current changes", "Use /skills to list available skills",
    ]

    /// The last `count` lines that hold anything: where the agent draws its prompt box or a list in its place. Older
    /// output higher up (an approval already answered) doesn't count.
    static func bottomLines(_ screen: String, count: Int = 14) -> String {
        screen.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .suffix(count)
            .joined(separator: "\n")
    }
}
