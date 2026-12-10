import Foundation

/// How a tool's work was paid for when it ran.
public enum Billing: String, Codable, Sendable, Hashable {
    /// A subscription (Claude Max/Pro, ChatGPT Pro/Plus, Copilot): dollar costs are only API-equivalent, never paid.
    case plan
    /// A subscription past its limits, running on paid extra usage or credits: dollars are real.
    case extraUsage
    /// An API key: dollars are real.
    case apiKey
    /// A raw value this build doesn't know.
    case unknown

    public init(from decoder: Decoder) throws {
        self = Billing(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }

    /// Dollar costs under this billing are real money. Nil billing (an older Mac, or a tool with no usage source) counts as real.
    public static func isRealMoney(_ billing: Billing?) -> Bool { billing != .plan }
}

/// The third stat of a finished turn: real money, or the turn's size in tokens on a plan.
public enum TurnStat: Equatable, Sendable {
    case cost(Double)
    case tokens(Int)

    /// On a plan: tokens (nil without a count). Otherwise: the cost, else tokens, else nil.
    public static func of(costUSD: Double?, tokens: Int?, billing: Billing?) -> TurnStat? {
        if billing == .plan { return tokens.map(TurnStat.tokens) }
        if let costUSD { return .cost(costUSD) }
        return tokens.map(TurnStat.tokens)
    }
}

public enum TokenFormat {
    /// 0…999 → "640"; 1 000…999 499 → "410k" (rounded to the nearest thousand); from 999 500 → "1.2M" (one decimal,
    /// "12M" from 9.95M up, no decimal). Never negative (clamp to 0).
    public static func short(_ n: Int) -> String {
        let n = max(0, n)
        if n < 1_000 { return "\(n)" }
        if n < 999_500 { return "\((n + 500) / 1_000)k" }
        if n < 9_950_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        return "\((n + 500_000) / 1_000_000)M"
    }
}
