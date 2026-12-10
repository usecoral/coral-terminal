import CoralKit
import Foundation

/// What a mod's `export function marks(data)` and `export function sends(data)` hand back (I3, the agreed API): plain
/// data Coral reads strictly and draws or asks about itself. Both are declarative: the runner calls them again
/// whenever the mod's data changes, and what they give replaces what they gave before. Everything in them is the mod's
/// to write and often comes from text an attacker controls (a PR title, a check's name, a branch, a CI log), so every
/// string is cleaned here and capped, and anything that isn't the shape is dropped with a line saying why.
public enum ModMarks {
    /// One state per shape and colour; Coral draws each the same whatever the mod. `failing` uses the error colour,
    /// never Coral's amber (amber is "needs you").
    public enum State: String, Sendable, CaseIterable, Codable {
        case running, passed, failing, changes, draft, merged
    }

    /// A mark on one tab: drawn by Coral at the end of the tab's second line, in the strip and in its tooltip.
    public struct Mark: Equatable, Sendable {
        public var state: State
        /// "#42": at most `labelLength` characters, cleaned.
        public var label: String
        /// "PR #42 · 2 of 73 checks failing": at most `tipLength`, cleaned.
        public var tip: String
        /// Opened on a click only when the mod has `opens: ["links"]` and the link is http or https (the broker checks
        /// again). Nil for none.
        public var url: String?

        public init(state: State, label: String, tip: String, url: String? = nil) {
            self.state = state
            self.label = label
            self.tip = tip
            self.url = url
        }
    }

    /// A failing check, field by field, as a mod offers it: Coral words and frames it itself (`AgentSendBody.ciFailure`).
    public struct CIFailure: Equatable, Sendable {
        public var pr: Int
        public var check: String
        public var step: String?
        /// 7 to 40 hex digits.
        public var commit: String
        /// The Actions job's id, digits only; nil for a check that isn't an Actions job.
        public var job: String?
        /// The log's lines, the end kept at `logBytes`. Nil asks Coral to fetch it first (with the mod's own
        /// `$job` data entry) before anything is asked.
        public var log: String?

        public init(pr: Int, check: String, step: String? = nil, commit: String, job: String? = nil, log: String? = nil) {
            self.pr = pr
            self.check = check
            self.step = step
            self.commit = commit
            self.job = job
            self.log = log
        }
    }

    /// One offer for one tab: Coral turns it into its own ask there; nothing goes without the person's yes.
    public struct Offer: Equatable, Sendable {
        /// What it is about ("ci:build-next / build@b0c7d60"), at most `keyBytes`: the same key is asked once.
        public var key: String
        public var ciFailure: CIFailure

        public init(key: String, ciFailure: CIFailure) {
            self.key = key
            self.ciFailure = ciFailure
        }
    }

    public static let labelLength = 12
    public static let tipLength = 200
    public static let keyBytes = 256
    /// What of a CI log goes in a send: its last 8 KB.
    public static let logBytes = 8 * 1024
    public static let urlLength = 2_000
    /// Entries one export may give: more are dropped.
    public static let maxEntries = 64

    /// What `marks` or `sends` gave, read: by tab id, `nil` for a tab the mod cleared; and what was dropped.
    public struct Read<Value: Equatable & Sendable>: Equatable, Sendable {
        public var byTab: [String: Value?] = [:]
        public var problems: [String] = []
        public init() {}
    }

    // MARK: Cleaning

    /// A scalar that draws nothing, or changes how what is around it reads: controls (C0, DEL, C1), format characters
    /// (zero-width, bidi overrides and isolates, tag characters), default-ignorables, private use, unassigned.
    public static func isHidden(_ s: Unicode.Scalar) -> Bool {
        let v = s.value
        if v < 0x20 || v == 0x7F || (0x80...0x9F).contains(v) { return true }
        if s.properties.isDefaultIgnorableCodePoint { return true }
        switch s.properties.generalCategory {
        case .format, .privateUse, .unassigned, .surrogate, .lineSeparator, .paragraphSeparator: return true
        default: return false
        }
    }

    /// One line Coral draws: hidden characters go, runs of space become one, at most `limit` characters (the last
    /// one "…" when cut).
    public static func plain(_ raw: String, limit: Int) -> String {
        var out = String.UnicodeScalarView()
        var space = true
        for s in raw.unicodeScalars {
            if s == "\n" || s == "\t" || s.properties.generalCategory == .spaceSeparator {
                if !space { out.append(" ") }
                space = true
            } else if !isHidden(s) {
                out.append(s)
                space = false
            }
        }
        let text = String(out).trimmingCharacters(in: .whitespaces)
        guard text.count > limit else { return text }
        return String(text.prefix(max(limit - 1, 0))).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// A log as a send carries it: hidden characters out (new lines and tabs stay; "\r\n" and "\r" become "\n"), and
    /// at most `logBytes`, the end kept from a line's start.
    public static func log(_ raw: String) -> String {
        let unified = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var out = String.UnicodeScalarView()
        for s in unified.unicodeScalars where s == "\n" || s == "\t" || !isHidden(s) { out.append(s) }
        var text = String(out)
        guard text.utf8.count > logBytes else { return text }
        var bytes = Array(text.utf8.suffix(logBytes))
        // Not in the middle of a character, and from the next line's start when there is one.
        while let first = bytes.first, first & 0xC0 == 0x80 { bytes.removeFirst() }
        if let newline = bytes.firstIndex(of: UInt8(ascii: "\n")), newline < bytes.count - 1 { bytes = Array(bytes[(newline + 1)...]) }
        text = String(decoding: bytes, as: UTF8.self)
        return text
    }

    // MARK: Reading

    /// `marks(data)`'s value: `{ [tabId]: { state, label, tip, url? } | null }`.
    public static func marks(_ value: JSONValue?) -> Read<Mark> {
        var read = Read<Mark>()
        entries(value, into: &read) { tab, fields -> Taken<Mark> in
            guard let word = fields["state"]?.string, let state = State(rawValue: word) else {
                return .dropped("marks.\(tab): state is one of \(State.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            guard let rawLabel = fields["label"]?.string, let rawTip = fields["tip"]?.string else {
                return .dropped("marks.\(tab): label and tip are text")
            }
            let label = plain(rawLabel, limit: labelLength), tip = plain(rawTip, limit: tipLength)
            guard !label.isEmpty else { return .dropped("marks.\(tab): label is 1 to \(labelLength) characters") }
            var url: String?
            switch fields["url"] {
            case nil, .null?: break
            case .string(let text)?:
                guard text.count <= urlLength, let scheme = URL(string: text)?.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                    return .dropped("marks.\(tab): url is an http or https link")
                }
                url = text
            default: return .dropped("marks.\(tab): url is an http or https link")
            }
            return .took(Mark(state: state, label: label, tip: tip, url: url))
        }
        return read
    }

    /// `sends(data)`'s value: `{ [tabId]: { key, ciFailure: { pr, check, step?, commit, job?, log } } | null }`.
    public static func sends(_ value: JSONValue?) -> Read<Offer> {
        var read = Read<Offer>()
        entries(value, into: &read) { tab, fields -> Taken<Offer> in
            guard let key = fields["key"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty,
                  key.utf8.count <= keyBytes, !key.unicodeScalars.contains(where: isHidden) else {
                return .dropped("sends.\(tab): key is 1 to \(keyBytes) bytes of plain text")
            }
            guard case .object(let ci)? = fields["ciFailure"] else { return .dropped("sends.\(tab): ciFailure is an object") }
            let known: Set<String> = ["pr", "check", "step", "commit", "job", "log"]
            if let extra = ci.keys.sorted().first(where: { !known.contains($0) }) {
                return .dropped("sends.\(tab): ciFailure.\(PartFinding.plain(extra, limit: 32)) is not a field Coral knows")
            }
            guard case .number(let n)? = ci["pr"], n.rounded() == n, n >= 1, n <= 9_999_999_999 else {
                return .dropped("sends.\(tab): ciFailure.pr is a PR's number")
            }
            guard let check = ci["check"]?.string, !plain(check, limit: 120).isEmpty else {
                return .dropped("sends.\(tab): ciFailure.check is the check's name")
            }
            guard let commit = ci["commit"]?.string?.lowercased(), (7...40).contains(commit.count),
                  commit.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
                return .dropped("sends.\(tab): ciFailure.commit is a commit's hash")
            }
            var step: String?
            switch ci["step"] {
            case nil, .null?: break
            case .string(let text)?: step = text
            default: return .dropped("sends.\(tab): ciFailure.step is text")
            }
            var job: String?
            switch ci["job"] {
            case nil, .null?: break
            case .string(let text)? where (1...16).contains(text.count) && text.allSatisfy({ $0.isASCII && $0.isNumber }) && !text.hasPrefix("0"):
                job = text
            case .number(let n)? where n.rounded() == n && n >= 1 && n <= 9_007_199_254_740_991:
                job = String(Int(n))
            default: return .dropped("sends.\(tab): ciFailure.job is an Actions job's id")
            }
            var log: String?
            switch ci["log"] {
            case nil, .null?:
                // No log yet: only an Actions job's can be fetched.
                guard job != nil else { return .dropped("sends.\(tab): ciFailure.log is text (\"\" for a check with no log)") }
            case .string(let text)?: log = Self.log(text)
            default: return .dropped("sends.\(tab): ciFailure.log is text")
            }
            return .took(Offer(key: key, ciFailure: CIFailure(pr: Int(n), check: check, step: step, commit: commit, job: job, log: log)))
        }
        return read
    }

    private enum Taken<V> {
        case took(V)
        case dropped(String)
    }

    /// Walks `{ [tabId]: object | null }`, at most `maxEntries`, handing each object to `take` with the tab's id as
    /// it may be shown in a line.
    private static func entries<V>(_ value: JSONValue?, into read: inout Read<V>,
                                   _ take: (String, [String: JSONValue]) -> Taken<V>) {
        guard let value else { return }
        guard case .object(let map) = value else {
            read.problems.append("it returns an object by tab id: { [tabId]: … | null }")
            return
        }
        for (count, (tab, entry)) in map.sorted(by: { $0.key < $1.key }).enumerated() {
            guard count < maxEntries else {
                read.problems.append("at most \(maxEntries) tabs: the rest were dropped")
                return
            }
            guard (1...128).contains(tab.utf8.count), !tab.unicodeScalars.contains(where: isHidden) else {
                read.problems.append("a tab id is 1 to 128 plain characters")
                continue
            }
            let shown = PartFinding.plain(tab, limit: 40)
            switch entry {
            case .null: read.byTab[tab] = .some(nil)
            case .object(let fields):
                switch take(shown, fields) {
                case .took(let value): read.byTab[tab] = .some(value)
                case .dropped(let problem): read.problems.append(problem)
                }
            default: read.problems.append("\(shown): an entry is an object or null")
            }
        }
    }
}
