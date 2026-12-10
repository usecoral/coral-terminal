import CoralKit
import Foundation

/// A mod's `export const data` (docs/36 §5, §8.2; P2.8): what its view reads besides the free data. Two kinds of
/// entry, side by side in one object:
///
/// - `prs: { run: "gh pr list", parse: "json" }` runs one of the mod's own `powers.runs` commands, named by its fixed
///   words as `command.run` names one, through the broker with the person's yes: when a copy shows, then on the
///   entry's `every` (from `mod.json`) while it shows, and when the view asks (`data.refresh`). Its output is parsed
///   as data (never run) and handed to `view()` under the entry's key, with `runs.<key>` saying `loading`, `error`
///   and `updatedAt`. `values` fills the command's slots; `sample` is what `mods check` and `mods shot` draw with.
/// - `agents: { subscribe: "agents" }` names a resource Coral hands every view already; it is read and left as it is.
///
/// What a mod's code exports is the mod's to write, so this reads it strictly and drops what it can't take, with a
/// line saying why; nothing here grants anything (the broker checks every run).
public enum ModData {
    /// How a command's output becomes data.
    public enum Parse: String, Sendable, CaseIterable {
        /// One JSON value; `null` until the first good run.
        case json
        /// The output's lines, without the last empty one; `[]` until the first good run.
        case lines
        /// The output as it is; `""` until the first good run.
        case text
    }

    /// A data entry that runs a command.
    public struct Run: Equatable, Sendable {
        public var key: String
        /// The command's fixed words, as `command.run` names it.
        public var run: String
        public var parse: Parse
        /// The command's slots, by name, as given (text or whole numbers; the broker refuses anything else).
        public var values: [String: JSONValue]
        /// What a check or a shot draws in its place. Never shown live.
        public var sample: JSONValue?
        /// `keep: "tail"`: output past a cap keeps its end, not its start (a CI log). Lines and text only.
        public var keepTail: Bool
        /// `each: "agents"` or `"tabs"`: runs once per tab of the copy's project (docs/39 section 2.4), its values
        /// keyed by tab id. Nil runs once for the project.
        public var each: Each?
        /// `scope: "granted"`: runs in every project the mod has the person's yes in, its values keyed by project id
        /// (the user, 2026-11-14). `here` runs in the copy's own project only.
        public var scope: Scope

        public init(key: String, run: String, parse: Parse = .text, values: [String: JSONValue] = [:], sample: JSONValue? = nil,
                    keepTail: Bool = false, each: Each? = nil, scope: Scope = .here) {
            self.key = key
            self.run = run
            self.parse = parse
            self.values = values
            self.sample = sample
            self.keepTail = keepTail
            self.each = each
            self.scope = scope
        }

        /// Whether its value is a map: by tab id (`each`) or by project id (`scope: "granted"`).
        public var keyed: Bool { each != nil || scope == .granted }
    }

    /// Which tabs an `each` entry runs for.
    public enum Each: String, Sendable, CaseIterable {
        /// The agent tabs.
        case agents
        /// Every tab, Terminals too.
        case tabs
    }

    public enum Scope: String, Sendable, CaseIterable {
        case here
        case granted
    }

    /// Words Coral fills in an `each` entry's values from its own model, per tab: never the mod. Each is then held to
    /// its slot's type like any value (a branch slot refuses `+x`, `-x`, `$(…)`).
    /// `$job` (I3) is the Actions job the mod's own `sends` offer for that tab names with no log yet: the entry runs
    /// only for those tabs, once a job, so the log can be fetched before Coral asks.
    public static let tabWords = ["$branch", "$tab", "$name", "$job"]
    /// Tabs one `each` entry runs for, in the sidebar's order: past these, the rest get nothing.
    public static let maxTabs = 16

    /// An entry of a kind a gallery lane serves (docs/39 section 10.2): `file`, `list` and `watch` (K7), `screen`
    /// (screens), `fetch` (K11), `transcript` and `usage` (K8). Read here only so that it is not dropped as unknown; its lane's feed reads its fields.
    public struct Other: Equatable, Sendable {
        public var key: String
        /// The entry's kind: one of `ModData.otherKinds`.
        public var kind: String
        /// Every field as the mod wrote it, its kind's included.
        public var fields: [String: JSONValue]

        public init(key: String, kind: String, fields: [String: JSONValue]) {
            self.key = key
            self.kind = kind
            self.fields = fields
        }
    }

    public struct Read: Equatable, Sendable {
        public var runs: [Run] = []
        /// `key: resource` for each `subscribe` entry.
        public var subscribes: [String: String] = [:]
        /// The `file`, `list`, `watch` and `screen` entries, by key, for their lanes' feeds.
        public var others: [Other] = []
        /// A `subscribe: "workspace"` entry's `where: { project }`: `"open"`, `"here"` or a project's id, by key.
        public var projectFilter: [String: String] = [:]
        /// What was dropped, and why, a line each, for the mod's `.log`.
        public var problems: [String] = []

        public init(runs: [Run] = [], subscribes: [String: String] = [:], others: [Other] = [], problems: [String] = []) {
            self.runs = runs
            self.subscribes = subscribes
            self.others = others
            self.problems = problems
        }
    }

    /// The entry kinds the gallery lanes serve, beside `run` and `subscribe` (docs/39 sections 6.1, 7.1).
    public static let otherKinds = ["file", "list", "watch", "screen", "fetch", "transcript", "usage"]

    /// Where `view()` finds how each run went: `runs.prs.loading`.
    public static let statusKey = "runs"
    /// What a gallery lane's provider fills in a copy's data (docs/39 section 10.2, `PartsManager.provide`): the copy's
    /// own area, a pane's own tab, its kept and shared values, its channels, and the workspace, focus and app it
    /// subscribed to. Never anything else: a provider can't stand in for what the surface hands a view.
    public static let providedKeys: Set<String> = ["size", "here", "stored", "shared", "channels", "workspace", "focus", "app"]
    /// What Coral fills in a view's data: no entry of a mod's can take one of these keys. The provided keys are not
    /// among them for a run entry: a mod written before them keeps its entry, and Coral's value never reaches it
    /// (`read` says so). A new kind of entry (`others`) can't take one.
    public static let hostKeys: Set<String> = ["project", "agents", "theme", "slot", "props", "state", "pane", "placement", "target",
                                               "notice", statusKey]
    /// Run entries one mod may have.
    public static let maxRuns = 8
    /// The largest value one run hands a view, as JSON.
    public static let valueBytes = 512 * 1024
    /// The keys an entry may have.
    /// `on` is herdr's machine (K12a): this Mac only (`ModMachine`).
    static let runKeys: Set<String> = ["run", "parse", "values", "sample", "keep", "each", "scope", "on"]

    /// Reads a `data` export (JSON, as the runner hands it back; nil when there is none).
    public static func read(_ json: String?) -> Read {
        var read = Read()
        guard let json, !json.isEmpty else { return read }
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)), case .object(let entries) = value else {
            read.problems.append("data must be an object: { prs: { run: \"gh pr list\", parse: \"json\" } }")
            return read
        }
        for (key, entry) in entries.sorted(by: { $0.key < $1.key }) {
            let shown = PartFinding.plain(key, limit: 40)
            guard case .object(let fields) = entry else {
                read.problems.append("data.\(shown) is not an entry: { run: \"…\" } or { subscribe: \"…\" }")
                continue
            }
            if let resource = fields["subscribe"]?.string {
                if case .object(let filter)? = fields["where"] {
                    guard resource == "workspace", let project = filter["project"]?.string, !project.isEmpty, project.utf8.count <= 64,
                          filter.count == 1 else {
                        read.problems.append("data.\(shown): where is { project: \"open\" }, \"here\" or a project's id, on a workspace entry")
                        continue
                    }
                    read.projectFilter[key] = project
                } else if fields["where"] != nil {
                    read.problems.append("data.\(shown): where is { project: \"open\" }, \"here\" or a project's id, on a workspace entry")
                    continue
                }
                read.subscribes[key] = resource
                continue
            }
            if fields["run"] == nil, let kind = otherKinds.first(where: { fields[$0] != nil }) {
                guard isKey(key) else {
                    read.problems.append("data.\(shown): a key is letters, digits and _, starting with a letter, at most 32")
                    continue
                }
                guard !hostKeys.contains(key), !providedKeys.contains(key) else {
                    read.problems.append("data.\(shown): \(key) is Coral's own; name it something else")
                    continue
                }
                read.others.append(Other(key: key, kind: kind, fields: fields))
                continue
            }
            guard let run = fields["run"]?.string else {
                read.problems.append("data.\(shown) has no run, subscribe, file, list, watch, screen, fetch, transcript or usage")
                continue
            }
            guard isKey(key) else {
                read.problems.append("data.\(shown): a key is letters, digits and _, starting with a letter, at most 32")
                continue
            }
            guard !hostKeys.contains(key) else {
                read.problems.append("data.\(shown): \(key) is Coral's own; name it something else")
                continue
            }
            if let unknown = fields.keys.sorted().first(where: { !runKeys.contains($0) }) {
                read.problems.append("data.\(shown): \(PartFinding.plain(unknown, limit: 40)) is not a key Coral knows here (run, parse, values, sample, keep, each, scope, on)")
                continue
            }
            if let other = ModMachine.refusal(fields["on"], key: "on") {
                read.problems.append("data.\(shown): \(other)")
                continue
            }
            var parse = Parse.text
            if let given = fields["parse"] {
                guard let word = given.string, let known = Parse(rawValue: word) else {
                    read.problems.append("data.\(shown): parse is \"json\", \"lines\" or \"text\"")
                    continue
                }
                parse = known
            }
            var values: [String: JSONValue] = [:]
            switch fields["values"] {
            case nil, .null?: break
            case .object(let given)?: values = given
            default:
                read.problems.append("data.\(shown): values is an object, as { limit: 20 }")
                continue
            }
            var keepTail = false
            if let keep = fields["keep"] {
                guard let word = keep.string, word == "head" || word == "tail" else {
                    read.problems.append("data.\(shown): keep is \"head\" or \"tail\"")
                    continue
                }
                guard word == "head" || parse != .json else {
                    read.problems.append("data.\(shown): keep \"tail\" is for lines or text: the end of JSON is not JSON")
                    continue
                }
                keepTail = word == "tail"
            }
            var each: Each?
            if let given = fields["each"] {
                guard let word = given.string, let known = Each(rawValue: word) else {
                    read.problems.append("data.\(shown): each is \"agents\" or \"tabs\"")
                    continue
                }
                each = known
            }
            var scope = Scope.here
            if let given = fields["scope"] {
                guard let word = given.string, let known = Scope(rawValue: word) else {
                    read.problems.append("data.\(shown): scope is \"here\" or \"granted\"")
                    continue
                }
                scope = known
            }
            guard each == nil || scope == .here else {
                read.problems.append("data.\(shown): each and scope \"granted\" don't go together yet: one runs per tab of this project, the other once in each project with your yes")
                continue
            }
            // `$branch` and the like are Coral's to fill, per tab: an entry that runs once has no tab to take them from.
            if each == nil, let word = values.sorted(by: { $0.key < $1.key }).first(where: { tabWords.contains($0.value.string ?? "") }) {
                read.problems.append("data.\(shown): values.\(PartFinding.plain(word.key, limit: 32)) is \(word.value.string ?? ""), which Coral fills only for each: \"agents\" or \"tabs\"")
                continue
            }
            guard read.runs.count < maxRuns else {
                read.problems.append("data.\(shown): a mod runs at most \(maxRuns) commands for its data")
                continue
            }
            if providedKeys.contains(key) {
                // Kept: a mod from before these keys still runs. Said, so its author can rename it.
                read.problems.append("data.\(shown): Coral fills \(key) for a mod that asks for it; this entry keeps the name, so Coral's \(key) never reaches this mod. Rename it (\(key)Data) to get both")
            }
            read.runs.append(Run(key: key, run: run, parse: parse, values: values, sample: fields["sample"], keepTail: keepTail,
                                 each: each, scope: scope))
        }
        return read
    }

    /// Why a run entry can't run under these powers, as its line for the mod's `.log`.
    public struct Dropped: Error, Equatable, Sendable {
        public var message: String
        /// Why, without the entry's key or its words: what the check compares with a finding of its own.
        public var reason: String
    }

    /// The `runs` entry a data entry runs, or why it is dropped (P2.8): it names one command, one that repeats and
    /// ends (`dataRefusal`), in every project only when that command says so, in a tab's folder only per tab, and
    /// fills `$job` only per tab and into an int slot. One rule for the window's load (`ModDataFeed.setSpec`) and
    /// `mods check`, which reads the same `data` the runner found (G2, 2026-11-15: they disagreed).
    public static func entry(_ run: Run, in powers: PartPowers) -> Result<Int, Dropped> {
        let shown = PartFinding.plain(run.run, limit: 60)
        // `quoted`: the line names the run's words first.
        func drop(_ reason: String, quoted: Bool = true, then more: String = "") -> Result<Int, Dropped> {
            .failure(Dropped(message: "data.\(run.key): " + (quoted ? "\"\(shown)\" " : "") + reason + more, reason: reason))
        }
        switch powers.entry(named: run.run) {
        case .none: return drop("is not a command under powers.runs", then: declaredLine(powers))
        case .several(let count): return drop("names \(count) commands under powers.runs")
        case .one(let index):
            let entry = powers.runs[index]
            if let refusal = PartPowers.dataRefusal(entry) {
                return .failure(Dropped(message: "data.\(run.key): \"\(shown)\": \(refusal)", reason: refusal))
            }
            // Every project with a yes only for a command whose `mod.json` says so (it is on the card and in the
            // powers hash); a view may use a narrower scope, never a wider one.
            if run.scope == .granted, entry.scope != "granted" {
                return drop("runs in every project you allow only when its command says \"scope\": \"granted\" in mod.json")
            }
            // A tab's folder is Coral's to name, per tab: an entry that runs once has none.
            if entry.cwd == "tab", run.each == nil {
                return drop("runs in each tab's folder (cwd \"tab\"), so it needs each: \"agents\" or \"tabs\"")
            }
            // `$job` is filled from the mod's own offers, per tab: only for an entry that runs per tab.
            if fillsJob(run), run.each == nil {
                return drop("fills $job, which Coral fills only for each: \"agents\" or \"tabs\"")
            }
            // A job's id is a number: $job fills only an int slot, so it can't become a word or a path.
            for (name, value) in run.values.sorted(by: { $0.key < $1.key }) where value.string == "$job" {
                let intSlot = entry.argv.slots.contains { slot in
                    guard slot.name == name, case .int = slot.kind else { return false }
                    return true
                }
                if !intSlot { return drop("$job fills only an int slot, and \(PartFinding.plain(name, limit: 32)) is not one in \"\(shown)\"", quoted: false) }
            }
            return .success(index)
        }
    }

    /// Whether an entry fills `$job` (I3): the Actions job a tab's offers name.
    public static func fillsJob(_ run: Run) -> Bool { run.values.values.contains { $0.string == "$job" } }

    /// A job's log has exactly one entry that fetches it: with two `$job` entries, neither runs. The entries that
    /// stay, and the line that says why the others went. The window's load and `mods check` both drop by it.
    public static func withoutJobClash(_ runs: [Run]) -> (runs: [Run], problem: String?) {
        let filling = runs.filter(fillsJob)
        guard filling.count > 1 else { return (runs, nil) }
        return (runs.filter { !fillsJob($0) }, "data: \(filling.map(\.key).sorted().joined(separator: " and ")) both fill $job: keep one")
    }

    /// What a "not a command" line adds, in the `.log` and from `mods check` alike: the commands mod.json declares,
    /// by their fixed words (a run names one by its first words), each cut short.
    public static func declaredLine(_ powers: PartPowers) -> String {
        guard !powers.runs.isEmpty else { return "" }
        return "; it declares " + powers.runs.map { "\"" + PartFinding.plain($0.argv.fixedStart.joined(separator: " "), limit: 48) + "\"" }.joined(separator: ", ")
    }

    static func isKey(_ text: String) -> Bool {
        guard let first = text.first, first.isASCII, first.isLetter, text.count <= 32 else { return false }
        return text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }

    /// The shortest view tick (`export const every = "1s"`): a clock, a counter, "updated 3 s ago". Asks for no
    /// power: Coral calls the view's own `onEvent("tick", { at })`, nothing else.
    public static let tickFloor = 1

    /// A view's `every` export (JSON, as the runner hands it back) in seconds: `"1s"`, `"5m"`, `"1h"` or a number of
    /// seconds, never under `tickFloor`. Nil with no export; a reason when it is one Coral can't take.
    public static func tick(_ json: String?) -> Result<Int, Failure>? {
        guard let json, !json.isEmpty, let value = try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)) else { return nil }
        let seconds: Int?
        switch value {
        case .string(let text): seconds = PartPowers.seconds(text)
        case .number(let n) where n.rounded() == n && n > 0 && n <= 7 * 24 * 3600: seconds = Int(n)
        default: seconds = nil
        }
        guard let seconds else { return .failure(Failure("every is a time, as \"1s\", \"30s\" or \"5m\"")) }
        guard seconds >= tickFloor else { return .failure(Failure("every is \(tickFloor)s at least")) }
        return .success(seconds)
    }

    /// What a view gets under a run's key before its first good run.
    public static func placeholder(_ parse: Parse) -> JSONValue {
        switch parse {
        case .json: .null
        case .lines: .array([])
        case .text: .string("")
        }
    }

    /// A command's output as data: parsed, never run. Nil with the reason when it isn't what `parse` says, or is
    /// larger than `valueBytes` as JSON.
    public static func value(of output: Data, as parse: Parse, keepTail: Bool = false) -> Result<JSONValue, Failure> {
        var output = output
        if keepTail, parse != .json, output.count > valueBytes / 2 {
            // Its end, from a line's start: room for the escapes JSON adds.
            output = Data(output.suffix(valueBytes / 2))
            if parse == .lines, let newline = output.firstIndex(of: UInt8(ascii: "\n")) { output = Data(output[(newline + 1)...]) }
        }
        guard output.count <= valueBytes * 2 else { return .failure(Failure("its output is over \(valueBytes / 1024) KB")) }
        let value: JSONValue
        switch parse {
        case .json:
            guard let decoded = try? JSONDecoder().decode(JSONValue.self, from: output) else {
                return .failure(Failure("its output is not JSON"))
            }
            value = decoded
        case .lines:
            // "\r\n" is one Character in Swift: both are line ends.
            var lines = String(decoding: output, as: UTF8.self)
                .split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }).map(String.init)
            if lines.last == "" { lines.removeLast() }
            value = .array(lines.map(JSONValue.string))
        case .text:
            value = .string(String(decoding: output, as: UTF8.self))
        }
        guard let encoded = try? JSONEncoder().encode(value), encoded.count <= valueBytes else {
            return .failure(Failure("its output is over \(valueBytes / 1024) KB as data"))
        }
        return .success(value)
    }

    public struct Failure: Error, Equatable, Sendable {
        public var reason: String
        public init(_ reason: String) { self.reason = reason }
    }

    /// What of a run's stderr `runs.<key>.stderr` holds.
    public static let stderrBytes = 4 * 1024

    /// `runs.<key>`: how a run went, for the view to show: its exit code and the start of its stderr with each run
    /// that ended, and whether its output was cut to fit.
    /// `parts`: for a keyed entry, `tabs` (an `each` entry's, by tab id) or `projects` (a `scope: "granted"` entry's,
    /// by project id), each one's own status beside the whole entry's.
    public static func status(loading: Bool, error: String?, updatedAt: Date?, code: Int? = nil, stderr: String = "",
                              truncated: Bool = false, parts: [String: JSONValue] = [:]) -> JSONValue {
        var object: [String: JSONValue] = ["loading": .bool(loading), "error": error.map(JSONValue.string) ?? .null,
                                           "updatedAt": updatedAt.map { .string(iso($0)) } ?? .null, "code": code.map { .number(Double($0)) } ?? .null,
                                           "stderr": .string(stderr), "truncated": .bool(truncated)]
        for (key, value) in parts { object[key] = value }
        return .object(object)
    }

    /// Where a keyed entry's own statuses sit in `runs.<key>`: `tabs` or `projects`; nil for one that runs once.
    public static func partsKey(_ run: Run) -> String? {
        if run.each != nil { return "tabs" }
        if run.scope == .granted { return "projects" }
        return nil
    }

    public static func iso(_ date: Date) -> String { date.formatted(.iso8601) }

    /// Each run's placeholder, with `runs` saying nothing ran yet: what a view is first drawn with.
    public static func placeholders(_ read: Read) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:], status: [String: JSONValue] = [:]
        for run in read.runs {
            out[run.key] = run.keyed ? .object([:]) : placeholder(run.parse)
            status[run.key] = self.status(loading: false, error: nil, updatedAt: nil, parts: partsKey(run).map { [$0: .object([:])] } ?? [:])
        }
        out[statusKey] = .object(status)
        return out
    }

    /// Each run's `sample` (or its placeholder), as if it had just run: what `mods check` and `mods shot` draw with.
    public static func samples(_ read: Read, at date: Date) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:], status: [String: JSONValue] = [:]
        for run in read.runs {
            out[run.key] = run.sample ?? (run.keyed ? .object([:]) : placeholder(run.parse))
            status[run.key] = self.status(loading: false, error: nil, updatedAt: date, code: 0, parts: partsKey(run).map { [$0: .object([:])] } ?? [:])
        }
        out[statusKey] = .object(status)
        return out
    }

    /// The pane's data (a JSON object) with the runs' values beside it. The pane's own keys win: a run can't stand in
    /// for the project, the agents or the slot (its key can't be one anyway), and `runs` is Coral's.
    public static func merge(_ base: JSONValue, _ values: [String: JSONValue]) -> JSONValue {
        guard case .object(var object) = base else { return base }
        for (key, value) in values where object[key] == nil || key == statusKey { object[key] = value }
        return .object(object)
    }
}
