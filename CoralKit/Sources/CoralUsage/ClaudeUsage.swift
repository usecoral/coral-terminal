import CoralKit
import Foundation

/// Reads Claude Code's plan and limits from Anthropic's usage endpoint, with the OAuth token Claude Code
/// keeps in the Keychain (or `~/.claude/.credentials.json`). The token is only ever sent to that endpoint:
/// never logged, stored or refreshed here (refreshing would race Claude Code's own token rotation).
public enum ClaudeUsage {
    public static let endpoint = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    public static let keychainService = "Claude Code-credentials"
    public static let timeout: Duration = .seconds(10)

    /// What Coral needs from Claude Code's credentials. Its description hides the token.
    public struct Credentials: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
        let accessToken: String
        let expiresAt: Date?
        let subscriptionType: String?

        public var description: String { "Credentials(plan: \(subscriptionType ?? "nil"), token: <redacted>)" }
        /// `dump` and the debugger show the plan, never the token.
        public var customMirror: Mirror { Mirror(self, children: ["plan": subscriptionType as Any, "token": "<redacted>"]) }
    }

    /// What the credentials say about the account.
    public enum Account: Equatable, Sendable {
        /// Signed in with a Claude subscription.
        case oauth(Credentials)
        /// Credentials without a subscription token: an API key or Console account.
        case apiKey
    }

    // MARK: Fetch

    /// One read: credentials, then the usage endpoint. Missing credentials mean signed out; an expired
    /// token, a 401 or no network keep the last snapshot until Claude Code refreshes its token.
    public static func fetch(now: Date = Date()) async -> UsageFetch {
        guard let account = await account() else { return .absent }
        guard case .oauth(let credentials) = account else {
            return .usage(ToolUsage(kind: .claudeCode, plan: "API key", onCredits: false, limits: [], fetchedAt: now))
        }
        let plan = UsageParse.plan(credentials.subscriptionType)
        if let expiresAt = credentials.expiresAt, expiresAt <= now { return .keep(plan: plan) }

        var request = URLRequest(url: endpoint, timeoutInterval: Double(timeout.components.seconds))
        request.setValue("Bearer " + credentials.accessToken, forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, status) = await UsageIO.fetch(request), status == 200,
              let parsed = parse(data, now: now) else { return .keep(plan: plan) }
        return .usage(ToolUsage(kind: .claudeCode, plan: plan, onCredits: parsed.onCredits, limits: parsed.limits,
                                fetchedAt: now))
    }

    /// The account from the Keychain item, else the credentials file; nil when neither exists.
    public static func account() async -> Account? {
        let output = await UsageIO.runProcess("/usr/bin/security",
                                              ["find-generic-password", "-s", keychainService, "-a", NSUserName(), "-w"],
                                              .seconds(5))
        if let output, let account = account(Data(output.utf8)) { return account }
        let file = UsageIO.home() + "/.claude/.credentials.json"
        return UsageIO.readFile(file).flatMap(account)
    }

    // MARK: Parsing

    /// Reads Claude Code's credentials JSON: `{"claudeAiOauth": {...}}` is a subscription; valid JSON
    /// without it is an API-key account; anything else is nil.
    public static func account(_ data: Data) -> Account? {
        guard let json = UsageParse.object(data) else { return nil }
        guard let oauth = json["claudeAiOauth"] as? [String: Any] else { return .apiKey }
        guard let token = oauth["accessToken"] as? String, !token.isEmpty else { return .apiKey }
        let expiresAt = UsageParse.number(oauth["expiresAt"]).map { Date(timeIntervalSince1970: $0 / 1000) }
        return .oauth(Credentials(accessToken: token, expiresAt: expiresAt,
                                  subscriptionType: oauth["subscriptionType"] as? String))
    }

    /// The limits in a usage response, ordered session, week, scoped weeks, and whether extra usage is
    /// carrying the user past them. Nil when the body isn't a usage response.
    public static func parse(_ data: Data, now: Date) -> (limits: [UsageLimit], onCredits: Bool)? {
        guard let json = UsageParse.object(data) else { return nil }
        var limits: [UsageLimit]
        if let list = json["limits"] as? [[String: Any]] {
            limits = list.compactMap(limit)
        } else if json.keys.contains(where: { legacyKeys.map(\.key).contains($0) }) {
            limits = legacyKeys.compactMap { key, label in
                guard let window = json[key] as? [String: Any], let used = UsageParse.number(window["utilization"])
                else { return nil }
                return makeLimit(key: key, label: label, used: used, resetsAt: window["resets_at"] as? String)
            }
        } else {
            return nil
        }
        limits = limits.enumerated().sorted { a, b in
            (rank(a.element), a.offset) < (rank(b.element), b.offset)
        }.map(\.element)
        return (limits, onCredits(json, limits: limits))
    }

    /// The pre-`limits` fields, in display order, with their labels.
    private static let legacyKeys: [(key: String, label: String)] = [
        ("five_hour", "Session"), ("seven_day", "Week"), ("seven_day_opus", "Opus"), ("seven_day_sonnet", "Sonnet"),
    ]

    private static func makeLimit(key: String, label: String, used: Double, resetsAt: String?) -> UsageLimit {
        let id = switch key {
        case "five_hour": "claude.session"
        case "seven_day": "claude.weekly"
        default: "claude.weekly." + label.lowercased()
        }
        return UsageLimit(id: id, label: label, percentLeft: UsageLimit.percentLeft(used: used),
                          resetsAt: UsageParse.date(resetsAt), isWeekly: key != "five_hour")
    }

    /// One entry of `limits[]`; nil for kinds this build doesn't know.
    private static func limit(_ entry: [String: Any]) -> UsageLimit? {
        guard let used = UsageParse.number(entry["percent"]) else { return nil }
        let left = UsageLimit.percentLeft(used: used)
        let resetsAt = UsageParse.date(entry["resets_at"] as? String)
        let scope = entry["scope"] as? [String: Any]
        let model = (scope?["model"] as? [String: Any])?["display_name"] as? String
        switch (entry["kind"] as? String, entry["group"] as? String) {
        case ("session", _):
            return UsageLimit(id: "claude.session", label: "Session", percentLeft: left, resetsAt: resetsAt, isWeekly: false)
        case ("weekly_all", _):
            return UsageLimit(id: "claude.weekly", label: "Week", percentLeft: left, resetsAt: resetsAt, isWeekly: true)
        case ("weekly_scoped", _), (_, "weekly") where model != nil:
            guard let model, !model.isEmpty else { return nil }
            return UsageLimit(id: "claude.weekly." + slug(model), label: model, percentLeft: left, resetsAt: resetsAt,
                              isWeekly: true)
        default:
            return nil
        }
    }

    /// Session, then week, then scoped weeks.
    private static func rank(_ limit: UsageLimit) -> Int {
        switch limit.id {
        case "claude.session": 0
        case "claude.weekly": 1
        default: 2
        }
    }

    private static func slug(_ name: String) -> String {
        name.lowercased().replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    /// Extra usage is on and a limit is spent, so requests are running on it.
    private static func onCredits(_ json: [String: Any], limits: [UsageLimit]) -> Bool {
        guard let extra = json["extra_usage"] as? [String: Any], extra["is_enabled"] as? Bool == true else { return false }
        return limits.contains { $0.percentLeft == 0 }
    }
}
