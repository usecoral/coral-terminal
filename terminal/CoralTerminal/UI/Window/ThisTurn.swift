import CoralKit
import Foundation

/// The inspector's This turn (R.2), from the agent's own transcript. Pure, so it is tested.
enum ThisTurn {
    typealias Row = TabInspector.Row

    /// Rows for the newest turn: when it was asked, the files read and edited, the commands run, the searches, and
    /// how it ended (or how long it has run, while `working`). Turns are bounded by their ends, not by prompts: a
    /// message sent mid-turn is a prompt too, and Codex marks none as opening a turn. `partial`: older entries
    /// aren't loaded, so a turn reaching the page's start may have begun earlier; its counts read "12+ files" and its
    /// time "over 9m". Empty when there's no turn to show.
    static func rows(_ entries: [ConversationEntry], working: Bool, partial: Bool = false, now: Date = Date(),
                     clock: (Date) -> String = Self.clock) -> [Row] {
        let range = newestTurn(entries)
        let turn = entries[range]
        let cut = partial && range.lowerBound == 0
        let prompt = cut ? nil : turn.first { $0.kind == .prompt }
        let steps = turn.filter { $0.kind == .steps }.flatMap(\.steps)
        guard prompt != nil || !steps.isEmpty else { return [] }

        var rows: [Row] = []
        if let at = prompt?.at { rows.append(Row(label: "Asked", value: clock(at))) }
        func distinct(_ kind: ConversationEntry.Step.Kind) -> Int {
            Set(steps.filter { $0.kind == kind }.map { $0.path ?? $0.text }).count
        }
        func count(_ kind: ConversationEntry.Step.Kind) -> Int { steps.filter { $0.kind == kind }.count }
        let counted: [(String, Int, String, String)] = [
            ("Read", distinct(.read), "file", "files"),
            ("Edited", distinct(.edit), "file", "files"),
            ("Ran", count(.command), "command", "commands"),
            ("Searched", count(.search), "time", "times"),
            ("Web", count(.web), "lookup", "lookups"),
            ("Subagents", count(.agent), "run", "runs"),
        ]
        for (label, n, one, many) in counted where n > 0 {
            rows.append(Row(label: label, value: cut ? "\(n)+ \(many)" : n == 1 ? "1 \(one)" : "\(n) \(many)"))
        }
        switch turn.last?.kind {
        case .turnEnd?:
            let end = turn[turn.endIndex - 1]
            if let duration = end.duration {
                rows.append(Row(label: "Took", value: (cut ? "over " : "") + TurnEndLine.duration(duration)))
            } else if let at = end.at {
                rows.append(Row(label: "Done", value: clock(at)))
            }
            // Tokens, not dollars: the transcript doesn't say whether a plan paid, and a plan's dollars aren't real.
            if let tokens = end.tokens, tokens > 0 { rows.append(Row(label: "Tokens", value: Self.tokens(tokens))) }
        case .failure?:
            rows.append(Row(label: "Stopped", value: "on an error"))
        default:
            if working, let at = (prompt ?? turn.first { $0.at != nil })?.at {
                rows.append(Row(label: "Working", value: (cut ? "over " : "") + minutes(now.timeIntervalSince(at))))
            }
        }
        return rows
    }

    /// The newest turn's entries: after the last end when anything came after it (a turn in progress), else the
    /// finished turn up to and including that end.
    static func newestTurn(_ entries: [ConversationEntry]) -> Range<Int> {
        let ends = entries.indices.filter { [.turnEnd, .failure].contains(entries[$0].kind) }
        guard let last = ends.last else { return entries.indices }
        let activity: Set<ConversationEntry.Kind> = [.prompt, .reply, .steps]
        if entries[(last + 1)...].contains(where: { activity.contains($0.kind) }) { return (last + 1)..<entries.endIndex }
        return (ends.dropLast().last.map { $0 + 1 } ?? 0)..<(last + 1)
    }

    /// A running time at the inspector's pace (it moves every 10 s): "under 1m", "4m", "1h 3m".
    static func minutes(_ seconds: TimeInterval) -> String {
        seconds < 60 ? "under 1m" : TurnEndLine.duration((seconds / 60).rounded(.down) * 60)
    }

    /// "840", "12.4k", "1.2M".
    static func tokens(_ n: Int) -> String {
        func short(_ value: Double, _ unit: String) -> String {
            let rounded = (value * 10).rounded() / 10
            return (rounded >= 100 || rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)) + unit
        }
        if n < 1000 { return "\(n)" }
        // Picked after rounding, so 999,950 reads "1M", not "1000k".
        if n < 999_950 { return short(Double(n) / 1000, "k") }
        return short(Double(n) / 1_000_000, "M")
    }

    /// "9:12", in the Mac's own clock style.
    static func clock(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
}
