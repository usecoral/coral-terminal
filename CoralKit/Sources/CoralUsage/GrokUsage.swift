import CoralKit
import Foundation

/// Reads Grok's plan and what's left of its allowance by asking Grok's own agent (`grok agent stdio`) for
/// `_x.ai/billing`. Grok signs in with its cached login, so Coral never reads or sends Grok's token. Only
/// the share used is shown: the unit of Grok's on-demand amounts is unknown, so no money is displayed.
public enum GrokUsage {
    /// Grok starts its whole agent before answering.
    public static let timeout: Duration = .seconds(30)

    /// `~/.grok`.
    public static func grokHome() -> String {
        UsageIO.home() + "/.grok"
    }

    // MARK: Fetch

    /// One read. Signed out (no auth.json) or no `grok` is absent, so nothing is spawned; otherwise the
    /// agent's billing answer, else keep the last snapshot.
    public static func fetch(now: Date = Date()) async -> UsageFetch {
        guard UsageIO.fileExists(grokHome() + "/auth.json"), let grok = await executable() else { return .absent }
        guard let line = await UsageIO.runJSONRPC(grok, ["agent", "--no-leader", "stdio"], requestLines(), 2, timeout),
              let fetched = parse(line, now: now) else { return .keep(plan: nil) }
        return fetched
    }

    /// `grok` on the login PATH, else the copy Grok's installer puts in `~/.grok/bin`.
    public static func executable() async -> String? {
        if let found = await UsageIO.locate("grok") { return found }
        let installed = grokHome() + "/bin/grok"
        return UsageIO.isExecutable(installed) ? installed : nil
    }

    /// initialize, then the billing read as request 2. The leading underscore marks an ACP extension;
    /// without it Grok answers "Method not found".
    public static func requestLines() -> [String] {
        let hello: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "initialize",
                                    "params": ["protocolVersion": 1, "clientCapabilities": [String: Any]()]]
        let read: [String: Any] = ["jsonrpc": "2.0", "id": 2, "method": "_x.ai/billing", "params": [String: Any]()]
        return [hello, read].compactMap { object in
            (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
                .map { String(decoding: $0, as: UTF8.self) }
        }
    }

    // MARK: Parsing

    /// The agent's response to `_x.ai/billing` (the whole JSON-RPC line). An error (e.g. signed in without
    /// grok.com) keeps the last snapshot; a result with a tier but no `config` (limits managed by a team)
    /// is the plan alone. Nil when it isn't a JSON-RPC response or says neither a plan nor a limit.
    public static func parse(_ data: Data, now: Date) -> UsageFetch? {
        guard let json = UsageParse.object(data) else { return nil }
        if let error = json["error"], !(error is NSNull) { return .keep(plan: nil) }
        guard let result = json["result"] as? [String: Any] else { return nil }
        let tier = (result["subscription_tier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let plan = tier?.isEmpty == false ? tier : nil
        guard let config = result["config"] as? [String: Any] else {
            guard let plan else { return nil }
            return .usage(ToolUsage(kind: .grok, plan: plan, onCredits: false, limits: [], fetchedAt: now))
        }
        let used = UsageParse.number(config["creditUsagePercent"])
        let period = config["currentPeriod"] as? [String: Any]
        let resetsAt = UsageParse.date(period?["end"] as? String ?? config["billingPeriodEnd"] as? String)
        let limits = used.map { [makeLimit(used: $0, period: period?["type"] as? String, resetsAt: resetsAt)] } ?? []
        let onDemand = UsageParse.number((config["onDemandUsed"] as? [String: Any])?["val"]) ?? 0
        let onCredits = (used ?? 0) >= 100 && onDemand > 0
        if limits.isEmpty && plan == nil { return nil }
        return .usage(ToolUsage(kind: .grok, plan: plan, onCredits: onCredits, limits: limits, fetchedAt: now))
    }

    /// "Week" for a weekly period, "Month" for a monthly one, else "Limit".
    private static func makeLimit(used: Double, period: String?, resetsAt: Date?) -> UsageLimit {
        let (id, label, isWeekly) = switch period {
        case "USAGE_PERIOD_TYPE_WEEKLY": ("grok.weekly", "Week", true)
        case "USAGE_PERIOD_TYPE_MONTHLY": ("grok.monthly", "Month", false)
        default: ("grok.limit", "Limit", false)
        }
        return UsageLimit(id: id, label: label, percentLeft: UsageLimit.percentLeft(used: used),
                          resetsAt: resetsAt, isWeekly: isWeekly)
    }
}
