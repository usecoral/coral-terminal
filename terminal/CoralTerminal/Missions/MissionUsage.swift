#if MISSIONS
import CoralKit
import CoralUsage
import Foundation

// MS2.5: what `read_usage` tells a lead, from the plan usage Coral already reads for the top bar's Usage button
// (`TerminalUsage`). Only after the person's yes to reading the agents' sign-ins, the same yes the button asks for.
// Pure: the tools as last read, the time, and the mission's agents at once (none before it is proposed).
enum MissionUsage {
    static let needsYes = "Reading plan usage needs the person's yes: they give it from Usage in Coral's top bar. Plan without it, and tell them"
    static let nothingYet = "Coral has no Claude Code or Codex plan usage yet: try again in a minute"

    /// The lines, or why there are none (`nil` words: none read yet).
    static func lines(_ tools: [ToolUsage], consented: Bool, maxAgents: Int?, spendLimit: Int? = nil, now: Date,
                      timeZone: TimeZone = .current) -> Result<[String], MissionTools.Refusal> {
        guard consented else { return .failure(MissionTools.Refusal(code: .off, words: needsYes)) }
        let mine = tools.filter { [.claudeCode, .codex].contains($0.kind) && $0.isShown }.map { $0.current(at: now) }
        guard !mine.isEmpty else { return .failure(MissionTools.Refusal(code: .no, words: nothingYet)) }
        var lines = mine.map { tool in
            var line = tool.kind.displayName + (tool.plan.map { " (\($0))" } ?? "") + ": "
            line += tool.limits.map { limit in
                var part = "\(limit.label) \(limit.percentLeft)% left"
                if let reset = limit.resetsAt { part += ", resets \(time(reset, now: now, timeZone: timeZone))" }
                if let projection = limit.projection(at: now), projection.runsOut {
                    part += ", at this pace empty at \(time(projection.emptyAt, now: now, timeZone: timeZone)), before it resets"
                }
                return part
            }.joined(separator: "; ")
            if tool.onCredits { line += "; past the plan's limits, on extra usage" }
            return line
        }
        // MS3.6: the person's spend per mission, so the plan fits inside it (MS3.7 pauses the mission there).
        if let spendLimit {
            lines.append("Coral pauses this mission at \(spendLimit)% of the person's week: plan to finish within it.")
        }
        if let maxAgents {
            lines.append("This mission runs up to \(maxAgents) agent\(maxAgents == 1 ? "" : "s") at once. Say in your plan what its steps may use of this, in a line.")
        } else {
            lines.append("Say in your plan what its steps may use of this, in a line.")
        }
        return .success(lines)
    }

    /// "14:05" today, "Mon 09:00" within a week, else "Dec 21 09:00". Local time, 24-hour.
    static func time(_ date: Date, now: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        if calendar.isDate(date, inSameDayAs: now) {
            formatter.dateFormat = "HH:mm"
        } else if date.timeIntervalSince(now) < 6 * 86_400 {
            formatter.dateFormat = "EEE HH:mm"
        } else {
            formatter.dateFormat = "MMM d HH:mm"
        }
        return formatter.string(from: date)
    }
}
#endif
