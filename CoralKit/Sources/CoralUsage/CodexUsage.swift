import CoralKit
import Foundation

/// Reads Codex's plan and limits by asking `codex app-server` (`account/rateLimits/read`), falling back to
/// the last `token_count` event in the newest rollout files. Only the default bucket counts. Rollouts
/// are scanned for that one event; no conversation content is parsed or kept.
public enum CodexUsage {
    public static let timeout: Duration = .seconds(5)

    /// How `~/.codex/auth.json` says Codex signs in.
    public enum Auth: Equatable, Sendable {
        case chatGPT
        case apiKey
    }

    /// `$CODEX_HOME`, else `~/.codex`.
    public static func codexHome() -> String {
        if let home = ProcessInfo.processInfo.environment["CODEX_HOME"], !home.isEmpty { return home }
        return UsageIO.home() + "/.codex"
    }

    // MARK: Fetch

    /// One read. Signed out (no auth.json) is absent; API-key sign-in has no limits; otherwise the app
    /// server, else the newest rollout, else keep the last snapshot.
    public static func fetch(now: Date = Date()) async -> UsageFetch {
        guard let authData = UsageIO.readFile(codexHome() + "/auth.json"), let auth = auth(authData) else { return .absent }
        if auth == .apiKey {
            return .usage(ToolUsage(kind: .codex, plan: "API key", onCredits: false, limits: [], fetchedAt: now))
        }
        if let codex = await executable(),
           let line = await UsageIO.runJSONRPC(codex, ["app-server"], requestLines(), 2, timeout),
           let usage = parseAppServer(line, now: now) {
            return .usage(usage)
        }
        if let usage = latestRollout(sessionsDir: URL(fileURLWithPath: codexHome() + "/sessions", isDirectory: true),
                                     now: now) {
            return .usage(usage)
        }
        return .keep(plan: nil)
    }

    /// `codex` on the login PATH, else the copy inside ChatGPT.app or Codex.app.
    public static func executable() async -> String? {
        if let found = await UsageIO.locate("codex") { return found }
        return ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
                "/Applications/ChatGPT.app/Contents/Resources/codex",
                "/Applications/Codex.app/Contents/Resources/codex"].first(where: UsageIO.isExecutable)
    }

    /// initialize, initialized, then the rate-limits read as request 2.
    public static func requestLines(version: String = appVersion) -> [String] {
        let hello: [String: Any] = ["id": 1, "method": "initialize",
                                    "params": ["clientInfo": ["name": "coral", "version": version]]]
        let ready: [String: Any] = ["method": "initialized"]
        let read: [String: Any] = ["id": 2, "method": "account/rateLimits/read",
                                   "params": ["excludeResetCreditDetails": true]]
        return [hello, ready, read].compactMap { object in
            (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]))
                .map { String(decoding: $0, as: UTF8.self) }
        }
    }

    public static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    // MARK: Parsing

    /// Reads auth.json: API-key sign-in (`auth_mode` "apikey", or only `OPENAI_API_KEY` set) or ChatGPT.
    /// Nil when it isn't JSON.
    public static func auth(_ data: Data) -> Auth? {
        guard let json = UsageParse.object(data) else { return nil }
        let mode = (json["auth_mode"] as? String)?.lowercased()
        if mode == "apikey" || mode == "api_key" { return .apiKey }
        if mode != nil { return .chatGPT }
        let hasKey = (json["OPENAI_API_KEY"] as? String).map { !$0.isEmpty } ?? false
        let hasTokens = json["tokens"] is [String: Any]
        return hasKey && !hasTokens ? .apiKey : .chatGPT
    }

    /// The app server's response to `account/rateLimits/read` (the whole JSON-RPC line). Nil on an error
    /// or a body without `rateLimits`.
    public static func parseAppServer(_ data: Data, now: Date) -> ToolUsage? {
        guard let json = UsageParse.object(data),
              let result = json["result"] as? [String: Any] ?? (json["rateLimits"] != nil ? json : nil),
              let limits = result["rateLimits"] as? [String: Any] else { return nil }
        let windows = [limits["primary"], limits["secondary"]].compactMap { $0 as? [String: Any] }.compactMap { window in
            makeLimit(used: UsageParse.number(window["usedPercent"]), minutes: UsageParse.number(window["windowDurationMins"]),
                      resetsAt: UsageParse.epoch(window["resetsAt"]))
        }
        let credits = limits["credits"] as? [String: Any]
        let reached = limits["rateLimitReachedType"] is String
        return usage(plan: limits["planType"] as? String, limits: windows,
                     onCredits: reached && (credits?["hasCredits"] as? Bool == true || credits?["unlimited"] as? Bool == true),
                     now: now)
    }

    /// The `rate_limits` of a rollout `token_count` event, if this line is one for the default bucket.
    public static func parseRolloutLine(_ data: Data, now: Date) -> ToolUsage? {
        guard let json = UsageParse.object(data), json["type"] as? String == "event_msg",
              let payload = json["payload"] as? [String: Any], payload["type"] as? String == "token_count",
              let limits = payload["rate_limits"] as? [String: Any] else { return nil }
        if let id = limits["limit_id"] as? String, id != "codex" { return nil }
        let windows = [limits["primary"], limits["secondary"]].compactMap { $0 as? [String: Any] }.compactMap { window in
            makeLimit(used: UsageParse.number(window["used_percent"]), minutes: UsageParse.number(window["window_minutes"]),
                      resetsAt: UsageParse.epoch(window["resets_at"]))
        }
        let credits = limits["credits"] as? [String: Any]
        let reached = limits["rate_limit_reached_type"] is String
        return usage(plan: limits["plan_type"] as? String, limits: windows,
                     onCredits: reached && (credits?["has_credits"] as? Bool == true || credits?["unlimited"] as? Bool == true),
                     now: now)
    }

    /// The newest rate-limit snapshot in the rollouts under `sessionsDir` (`YYYY/MM/DD/rollout-*.jsonl`):
    /// newest files first, last line first, stopping at the first hit.
    public static func latestRollout(sessionsDir: URL, now: Date, maxFiles: Int = 20,
                                     fileManager: FileManager = .default) -> ToolUsage? {
        func children(_ url: URL) -> [URL] {
            ((try? fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [])
                .filter { !$0.lastPathComponent.hasPrefix(".") }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
        }
        var scanned = 0
        for year in children(sessionsDir) {
            for month in children(year) {
                for day in children(month) {
                    let files = children(day).filter { $0.lastPathComponent.hasPrefix("rollout-") && $0.pathExtension == "jsonl" }
                        .sorted { modified($0, fileManager) > modified($1, fileManager) }
                    for file in files {
                        if let usage = lastRateLimits(in: file, now: now) { return usage }
                        scanned += 1
                        if scanned >= maxFiles { return nil }
                    }
                }
            }
        }
        return nil
    }

    /// The last `token_count` line with rate limits in a rollout. Reads the tail only, and parses only
    /// lines that mention `token_count`.
    public static func lastRateLimits(in file: URL, now: Date, tailBytes: Int = 512 * 1024) -> ToolUsage? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > UInt64(tailBytes) ? size - UInt64(tailBytes) : 0
        guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.readToEnd() else { return nil }
        return lastRateLimits(inLines: data, now: now)
    }

    /// `lastRateLimits(in:)` on bytes already read.
    public static func lastRateLimits(inLines data: Data, now: Date) -> ToolUsage? {
        let marker = Data(#""token_count""#.utf8)
        for line in data.split(separator: 0x0A).reversed() where line.range(of: marker) != nil {
            if let usage = parseRolloutLine(Data(line), now: now) { return usage }
        }
        return nil
    }

    private static func modified(_ url: URL, _ fileManager: FileManager) -> Date {
        ((try? fileManager.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date) ?? .distantPast
    }

    /// "Session" for 5 hours, "Week" for 7 days, else the window in hours.
    public static func label(windowMinutes minutes: Int) -> String {
        switch minutes {
        case 300: "Session"
        case 10080: "Week"
        default: "\(minutes / 60)h"
        }
    }

    private static func makeLimit(used: Double?, minutes: Double?, resetsAt: Date?) -> UsageLimit? {
        guard let used else { return nil }
        let minutes = minutes.map { Int($0) }
        return UsageLimit(id: minutes.map { "codex.\($0)" } ?? "codex.limit",
                          label: minutes.map(label(windowMinutes:)) ?? "Limit",
                          percentLeft: UsageLimit.percentLeft(used: used), resetsAt: resetsAt,
                          isWeekly: minutes == 10080)
    }

    /// Shortest window first, so a session comes before the week whichever slot each arrived in.
    private static func usage(plan: String?, limits: [UsageLimit], onCredits: Bool, now: Date) -> ToolUsage {
        let ordered = limits.sorted { window($0) < window($1) }
        return ToolUsage(kind: .codex, plan: UsageParse.plan(plan), onCredits: onCredits, limits: ordered, fetchedAt: now)
    }

    private static func window(_ limit: UsageLimit) -> Int {
        Int(limit.id.dropFirst("codex.".count)) ?? .max
    }
}
