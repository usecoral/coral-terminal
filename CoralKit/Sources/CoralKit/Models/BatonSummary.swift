import Foundation

/// Short texts about a Baton run, shared by the Mac and the phone.
public enum BatonSummary {
    /// Phases done so far.
    public static func doneCount(_ run: BatonRun) -> Int {
        run.phases.filter { $0.state == .done }.count
    }

    /// "Phase 2 of 4" while a multi-phase run is going, else "3 of 4 phases done"; a one-phase run says
    /// "In progress" while it goes, then "Done" or "Not done"; no phases: "".
    public static func progress(_ run: BatonRun) -> String {
        let total = run.phases.count
        if total == 0 { return "" }
        if total == 1 {
            if doneCount(run) == 1 { return "Done" }
            return run.endedAt == nil ? "In progress" : "Not done"
        }
        if let current = run.currentPhase, run.endedAt == nil { return "Phase \(current + 1) of \(total)" }
        return "\(doneCount(run)) of \(total) phases done"
    }

    /// "$1.20 of $10" with a cap, "$1.20" without.
    public static func spend(_ run: BatonRun) -> String {
        let spent = String(format: "$%.2f", run.spentUSD)
        let cap = run.limits.spendCapUSD
        return cap > 0 ? "\(spent) of \(String(format: "$%g", cap))" : spent
    }

    /// The run is on a subscription: it is limited by the week, not by dollars.
    public static func onPlan(_ run: BatonRun) -> Bool { run.billing == .plan }

    /// On a plan "week 61% left" (nil when unknown); otherwise `spend` when there is a cap or spend, else nil.
    public static func budget(_ run: BatonRun) -> String? {
        if onPlan(run) { return run.weekLeftPercent.map { "week \($0)% left" } }
        return run.limits.spendCapUSD > 0 || run.spentUSD > 0 ? spend(run) : nil
    }

    /// On a plan, the week left over 1, 0...1; else nil.
    public static func weekFraction(_ run: BatonRun) -> Double? {
        guard onPlan(run), let left = run.weekLeftPercent else { return nil }
        return min(max(Double(left) / 100, 0), 1)
    }

    /// On a plan with a floor: "Stops at 20% left"; else nil.
    public static func weekStopLine(_ run: BatonRun) -> String? {
        guard onPlan(run), run.limits.keepWeekPercent > 0 else { return nil }
        return "Stops at \(run.limits.keepWeekPercent)% left"
    }

    /// Spent over the cap, 0...1; nil without a cap, and on a plan.
    public static func spendFraction(_ run: BatonRun) -> Double? {
        if onPlan(run) { return nil }
        let cap = run.limits.spendCapUSD
        guard cap > 0 else { return nil }
        return min(max(run.spentUSD / cap, 0), 1)
    }

    /// "45 s", "12 min", "2 h 5 min", "3 h": from the start to the end, or to `now` while running.
    public static func duration(_ run: BatonRun, now: Date = Date()) -> String {
        durationText(seconds: max(0, Int((run.endedAt ?? now).timeIntervalSince(run.startedAt))))
    }

    /// "45 s", "12 min", "2 h 5 min", "3 h". Negative counts as 0.
    public static func durationText(seconds: Int) -> String {
        let seconds = max(0, seconds)
        if seconds < 60 { return "\(seconds) s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) min" }
        let rest = minutes % 60
        return rest == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(rest) min"
    }

    /// The morning report's line, e.g. "3 of 4 phases done · 2 handoffs · 1 question waiting · $4.20 spent".
    public static func headline(_ run: BatonRun) -> String {
        headlineParts(run).joined(separator: " · ")
    }

    /// The headline's parts, for layouts that keep each one whole: phases done, handoffs and questions
    /// (left out at 0), then the spend, always last; on a plan "used 22% of the week" instead (left out when unknown).
    public static func headlineParts(_ run: BatonRun) -> [String] {
        var parts: [String] = []
        if run.phases.count == 1 {
            parts.append(doneCount(run) == 1 ? "Phase done" : "Phase not done")
        } else if !run.phases.isEmpty {
            parts.append("\(doneCount(run)) of \(run.phases.count) phases done")
        }
        if run.handoffs > 0 { parts.append(run.handoffs == 1 ? "1 handoff" : "\(run.handoffs) handoffs") }
        if run.questionsWaiting > 0 {
            parts.append(run.questionsWaiting == 1 ? "1 question waiting" : "\(run.questionsWaiting) questions waiting")
        }
        if onPlan(run) {
            if let used = run.weekUsedPercent { parts.append("used \(used)% of the week") }
        } else {
            parts.append(String(format: "$%.2f spent", run.spentUSD))
        }
        return parts
    }

    /// Every phase is done.
    public static func isComplete(_ run: BatonRun) -> Bool {
        !run.phases.isEmpty && doneCount(run) == run.phases.count
    }

    /// The report's title: "While you were away" for a run that went on for 10 minutes or more, else "Run ended".
    public static func reportTitle(_ run: BatonRun) -> String {
        (run.endedAt ?? run.startedAt).timeIntervalSince(run.startedAt) >= 600 ? "While you were away" : "Run ended"
    }

    /// An `agentChoices` line for a request the guard blocked, rather than a choice the agent made.
    public static func isBlock(_ choice: String) -> Bool {
        choice.localizedCaseInsensitiveContains("blocked")
    }

    /// First 7 characters of a commit sha.
    public static func shortSHA(_ sha: String) -> String { String(sha.prefix(7)) }

    /// The run's folder's last path component; the whole string when it has none.
    public static func folderName(_ run: BatonRun) -> String {
        let name = (run.folder as NSString).lastPathComponent
        return name.isEmpty ? run.folder : name
    }
}
