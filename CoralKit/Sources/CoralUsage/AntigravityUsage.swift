import CoralKit
import Foundation

/// Reads what's left of Antigravity's limits with its own command, `agy usage --json` (added in agy 1.5,
/// the same numbers as `/usage`). agy signs in with its own login, so Coral never reads or sends its token.
/// Models share limits in groups; the Gemini group's 5-hour and weekly limits are the "Session" and "Week" rows.
public enum AntigravityUsage {
    /// agy answers in about 2–3 seconds; it asks Google each time.
    public static let timeout: Duration = .seconds(20)

    /// agy's own folder: `~/.gemini/antigravity-cli`.
    public static func agyHome() -> String {
        UsageIO.home() + "/.gemini/antigravity-cli"
    }

    // MARK: Fetch

    /// One read. Signed out (no saved login) or no `agy` is absent, so nothing is started; otherwise agy's
    /// answer, else keep the last snapshot.
    public static func fetch(now: Date = Date()) async -> UsageFetch {
        guard UsageIO.fileExists(agyHome() + "/antigravity-oauth-token"), let agy = await UsageIO.locate("agy") else {
            return .absent
        }
        guard let output = await UsageIO.runProcess(agy, ["usage", "--json"], timeout),
              let fetched = parse(Data(output.utf8), now: now) else { return .keep(plan: nil) }
        return fetched
    }

    // MARK: Parsing

    /// `agy usage --json`. A failed status (e.g. signed in with an API key, which has no account quota)
    /// keeps the last snapshot. Nil when it isn't agy's usage answer. Only the Gemini group's limits are read
    /// (buckets `gemini-5h`, `gemini-weekly`): the Claude and GPT group's apply to those models only, and a bare
    /// "Claude" row would read as Claude Code's own plan.
    public static func parse(_ data: Data, now: Date) -> UsageFetch? {
        guard let json = UsageParse.object(data) else { return nil }
        guard (json["status"] as? String) == "SUCCESS" else { return .keep(plan: nil) }
        guard let groups = ((json["command"] as? [String: Any])?["data"] as? [String: Any])?["groups"]
                as? [[String: Any]] else { return nil }
        let buckets = groups.flatMap { $0["buckets"] as? [[String: Any]] ?? [] }
            .filter { ($0["id"] as? String)?.hasPrefix("gemini-") == true }
        var limits: [UsageLimit] = []
        for window in ["5h", "weekly"] {
            if let bucket = buckets.first(where: { $0["window"] as? String == window }), let limit = makeLimit(bucket) {
                limits.append(limit)
            }
        }
        guard !limits.isEmpty else { return nil }
        return .usage(ToolUsage(kind: .antigravity, plan: nil, onCredits: false, limits: limits, fetchedAt: now))
    }

    /// One bucket: "Session" for the 5 hours, "Week" for the week. agy writes the Unix epoch as the reset of a
    /// limit nobody has used: no reset time then.
    private static func makeLimit(_ bucket: [String: Any]) -> UsageLimit? {
        guard let left = UsageParse.number(bucket["remaining_fraction"]), left.isFinite else { return nil }
        let weekly = bucket["window"] as? String == "weekly"
        let reset = UsageParse.date(bucket["reset_time"] as? String).flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
        return UsageLimit(id: weekly ? "antigravity.weekly" : "antigravity.5h", label: weekly ? "Week" : "Session",
                          percentLeft: UsageLimit.percentLeft(used: (1 - left) * 100), resetsAt: reset, isWeekly: weekly)
    }
}
