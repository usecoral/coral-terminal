import CoralKit
import Foundation

/// Reads Copilot's plan and monthly premium-request allowance through the GitHub CLI
/// (`gh api /copilot_internal/user`). Without `gh`, or signed out of it, Copilot isn't listed.
public enum CopilotUsage {
    public static let timeout: Duration = .seconds(5)

    // MARK: Fetch

    public static func fetch(now: Date = Date()) async -> UsageFetch {
        guard let gh = await UsageIO.locate("gh") else { return .absent }
        guard let output = await UsageIO.runProcess(gh, ["api", "/copilot_internal/user"], timeout) else {
            return .keep(plan: nil)
        }
        return parse(Data(output.utf8), now: now).map(UsageFetch.usage) ?? .absent
    }

    // MARK: Parsing

    /// The plan and the "Premium" row (none when unlimited or not part of the plan). Nil when the body
    /// isn't a Copilot user (an error, or no Copilot).
    public static func parse(_ data: Data, now: Date) -> ToolUsage? {
        guard let json = UsageParse.object(data), let rawPlan = json["copilot_plan"] as? String else { return nil }
        var limits: [UsageLimit] = []
        var onCredits = false
        if let premium = (json["quota_snapshots"] as? [String: Any])?["premium_interactions"] as? [String: Any],
           premium["unlimited"] as? Bool != true,
           (UsageParse.number(premium["entitlement"]) ?? 0) > 0,
           let left = UsageParse.number(premium["percent_remaining"]) {
            let resetsAt = UsageParse.date(json["quota_reset_date_utc"] as? String)
                ?? UsageParse.date(json["quota_reset_date"] as? String)
            limits.append(UsageLimit(id: "copilot.premium", label: "Premium", percentLeft: UsageLimit.percentLeft(used: 100 - left),
                                     resetsAt: resetsAt, isWeekly: false))
            onCredits = premium["overage_permitted"] as? Bool == true && (UsageParse.number(premium["overage_count"]) ?? 0) > 0
        }
        return ToolUsage(kind: .copilot, plan: plan(rawPlan, sku: json["access_type_sku"] as? String),
                         onCredits: onCredits, limits: limits, fetchedAt: now)
    }

    /// "Free" for the free SKU; else Copilot's plan names ("individual" is Pro, "individual_pro" Pro+).
    public static func plan(_ raw: String, sku: String?) -> String? {
        if sku?.lowercased().contains("free") == true { return "Free" }
        switch raw.lowercased() {
        case "individual": return "Pro"
        case "individual_pro": return "Pro+"
        default: return UsageParse.plan(raw)
        }
    }
}
