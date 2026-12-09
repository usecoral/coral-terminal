import CoralKit
import Foundation

/// `mod.json` (`part.json` before M1) or `block.json` (docs/36 §7.2, §7.4): what a mod is, where it may appear and what it may do. Read
/// strictly: a key this version of Coral doesn't know is an error, never skipped, because `powers` is the only source
/// of the consent card and a power Coral can't show must not be granted by accident.
public struct PartManifest: Equatable, Sendable, Codable {
    public enum Kind: String, Sendable, Codable, CaseIterable {
        /// A mod: `"mod"` in its file, or `"part"`, what it was called before M1.
        case part = "mod", block, layout

        public init(from decoder: Decoder) throws {
            let word = try decoder.singleValueContainer().decode(String.self)
            guard let kind = Kind(rawValue: word == "part" ? "mod" : word) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                        debugDescription: "kind is \"mod\", \"block\" or \"layout\""))
            }
            self = kind
        }
    }

    public struct Author: Equatable, Sendable, Codable {
        public var name: String
        /// `ed25519:…`, the key shared Parts are signed with (§17.2). Your own Parts have none.
        public var key: String?

        enum CodingKeys: String, CodingKey, CaseIterable { case name, key }

        public init(name: String, key: String? = nil) {
            self.name = name
            self.key = key
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.strict(CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            key = try c.decodeIfPresent(String.self, forKey: .key)
        }
    }

    public struct Channels: Equatable, Sendable, Codable {
        public var publish: [String] = []
        public var subscribe: [String] = []

        enum CodingKeys: String, CodingKey, CaseIterable { case publish, subscribe }

        public init(publish: [String] = [], subscribe: [String] = []) {
            self.publish = publish
            self.subscribe = subscribe
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.strict(CodingKeys.self)
            publish = try c.decodeIfPresent([String].self, forKey: .publish) ?? []
            subscribe = try c.decodeIfPresent([String].self, forKey: .subscribe) ?? []
        }
    }

    /// A command a person can bind a key to (§9.6). It shows in ⌘K and Settings › Keys.
    public struct KeyCommand: Equatable, Sendable, Codable {
        public var title: String
        /// Applies only when nothing else has it.
        public var suggested: String?

        enum CodingKeys: String, CodingKey, CaseIterable { case title, suggested }

        public init(title: String, suggested: String? = nil) {
            self.title = title
            self.suggested = suggested
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.strict(CodingKeys.self)
            title = try c.decode(String.self, forKey: .title)
            suggested = try c.decodeIfPresent(String.self, forKey: .suggested)
        }
    }

    public struct Phone: Equatable, Sendable, Codable {
        public var view: String

        enum CodingKeys: String, CodingKey, CaseIterable { case view }

        public init(view: String) {
            self.view = view
        }

        public init(from decoder: Decoder) throws {
            view = try decoder.strict(CodingKeys.self).decode(String.self, forKey: .view)
        }
    }

    /// SW (docs/36 §6.2): the words Claude Code shows while it works, changed into the mod's own. Needs `"spinner"`
    /// under `powers.agents`; `ask` needs `"ask"` there too. Coral writes them; the mod never writes any agent's config.
    public struct Spinner: Equatable, Sendable, Codable {
        public var mode: SpinnerMode = .replace
        /// Fixed words, at most 40. Each is cleaned (`SpinnerWords`) before it is ever used.
        public var words: [String] = []
        /// What Coral asks the person's Claude for fresh words with, at most 500 characters: the prompt of Coral's own
        /// ask (§6.2 3), never code of the mod's.
        public var ask: String?

        enum CodingKeys: String, CodingKey, CaseIterable { case mode, words, ask }

        public init(mode: SpinnerMode = .replace, words: [String] = [], ask: String? = nil) {
            self.mode = mode
            self.words = words
            self.ask = ask
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.strict(CodingKeys.self)
            mode = try c.decodeIfPresent(SpinnerMode.self, forKey: .mode) ?? .replace
            words = try c.decodeIfPresent([String].self, forKey: .words) ?? []
            ask = try c.decodeIfPresent(String.self, forKey: .ask)
        }
    }

    /// `pr-board`, or `author/pr-board` for an installed one.
    public var id: String
    public var name: String
    public var kind: Kind
    public var version: PartVersion
    public var api: Int
    public var author: Author?
    public var license: String?
    public var surfaces: [String] = []
    public var slots: [String] = []
    /// The blocks it draws with, by name, and the versions it accepts.
    public var blocks: [String: VersionRange] = [:]
    public var powers = PartPowers()
    public var channels = Channels()
    public var keys: [String: KeyCommand] = [:]
    public var phone: Phone?
    /// `author/id` of the Part this one was copied from with Add (§16.4).
    public var remixedFrom: String?
    /// A block's inputs by name (§7.4). Empty for a Part.
    public var inputs: [String: BlockInputType] = [:]
    /// A block's named looks, for the Playground.
    public var states: [String] = []
    /// Claude's working words (§6.2), or nil.
    public var spinner: Spinner?

    public init(id: String, name: String, kind: Kind, version: PartVersion, api: Int = PartsAPI.current) {
        self.id = id
        self.name = name
        self.kind = kind
        self.version = version
        self.api = api
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, name, kind, version, api, author, license, surfaces, slots, blocks, powers, channels, keys, phone
        case remixedFrom, inputs, states, spinner
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.strict(CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decode(Kind.self, forKey: .kind)
        version = try c.decode(PartVersion.self, forKey: .version)
        api = try c.decode(Int.self, forKey: .api)
        author = try c.decodeIfPresent(Author.self, forKey: .author)
        license = try c.decodeIfPresent(String.self, forKey: .license)
        surfaces = try c.decodeIfPresent([String].self, forKey: .surfaces) ?? []
        slots = try c.decodeIfPresent([String].self, forKey: .slots) ?? []
        blocks = try c.decodeIfPresent([String: VersionRange].self, forKey: .blocks) ?? [:]
        powers = try c.decodeIfPresent(PartPowers.self, forKey: .powers) ?? PartPowers()
        channels = try c.decodeIfPresent(Channels.self, forKey: .channels) ?? Channels()
        keys = try c.decodeIfPresent([String: KeyCommand].self, forKey: .keys) ?? [:]
        phone = try c.decodeIfPresent(Phone.self, forKey: .phone)
        remixedFrom = try c.decodeIfPresent(String.self, forKey: .remixedFrom)
        inputs = try c.decodeIfPresent([String: BlockInputType].self, forKey: .inputs) ?? [:]
        states = try c.decodeIfPresent([String].self, forKey: .states) ?? []
        spinner = try c.decodeIfPresent(Spinner.self, forKey: .spinner)
    }

    /// A mod that only changes Claude's working words (§6.2): it needs no view and no slot.
    public var onlyChangesWords: Bool { spinner != nil && kind == .part && slots.isEmpty }

    /// A manifest file's bytes, at most 256 KB.
    public static func read(_ data: Data) throws -> PartManifest {
        guard data.count <= 256 * 1024 else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "the manifest is larger than 256 KB"))
        }
        // Parsers disagree on which of two equal keys counts (Swift the first, JavaScript the last), so a manifest
        // with one could show a registry page other powers than Coral grants.
        guard !StrictJSON.hasRepeatedOrEscapedKey(data) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "the manifest names a key twice, or writes one with an escape"))
        }
        return try JSONDecoder().decode(PartManifest.self, from: data)
    }
}

/// What a Part may do beyond drawing what Coral already shows everyone (docs/36 §12.1). Empty means it asks nothing.
public struct PartPowers: Equatable, Sendable, Codable {
    /// A command the broker runs for the Part (§7.3).
    public struct Run: Equatable, Sendable, Codable {
        public enum Mode: String, Sendable, Codable {
            /// Runs, ends within the time limit, its output goes to the Part.
            case once
            /// Long-running, owned by the host, shown in Running servers with Stop.
            case job
        }

        public enum Place: String, Sendable, Codable {
            /// Run by the broker, unseen.
            case background
            /// Opens a Terminal tab that is the person's from then on.
            case tab
        }

        public var argv: ArgvTemplate
        /// How often it repeats, in seconds; nil runs it when the Part asks.
        public var every: Int?
        /// `project`: the project's folder. `tab` (docs/39 section 2.4, Lane A2): the folder of the tab a per-tab data
        /// entry runs for, which must be the project's or one of its own worktrees; refused until that lane lands.
        public var cwd: String
        /// `granted` (docs/39 section 2.4, the lead's decision of 2026-11-14): a data entry may run it in every project
        /// the person said yes in, and show what it gave in any of them. On the card ("in every project you allow")
        /// and in the powers hash, so adding it asks again. `here` (the default) runs only where the view shows.
        public var scope: String = "here"
        /// `while: "open"` (I3): a data entry may run it while the project is open in a window, whether or not a copy
        /// of the mod shows, so marks on tabs and offers to agents (`marks`, `sends`) keep up. On the card ("runs while
        /// this project is open") and in the powers hash. Nil runs it only while a copy shows.
        public var whileOpen = false
        public var mode: Mode
        public var place: Place
        /// A text slot of its own, fed to the program's input: `{body:text 1..20000}`. Not in argv, so it can't be
        /// read as an argument at all.
        public var stdin: ArgvSlot?

        public init(argv: ArgvTemplate, every: Int? = nil, cwd: String = "project", mode: Mode = .once, place: Place = .background,
                    stdin: ArgvSlot? = nil) {
            self.argv = argv
            self.every = every
            self.cwd = cwd
            self.mode = mode
            self.place = place
            self.stdin = stdin
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case argv, every, cwd, scope, whileOpen = "while", mode, place = "in", stdin
        }

        /// The scopes a command may declare.
        public static let scopes = ["here", "granted"]

        public init(from decoder: Decoder) throws {
            let c = try decoder.strict(CodingKeys.self)
            argv = try c.decode(ArgvTemplate.self, forKey: .argv)
            if let text = try c.decodeIfPresent(String.self, forKey: .every) {
                guard let seconds = PartPowers.seconds(text) else {
                    throw DecodingError.dataCorruptedError(forKey: .every, in: c.container, debugDescription: "\"\(text)\" is not a time, as 60s, 5m or 1h")
                }
                every = seconds
            }
            cwd = try c.decodeIfPresent(String.self, forKey: .cwd) ?? "project"
            scope = try c.decodeIfPresent(String.self, forKey: .scope) ?? "here"
            guard Self.scopes.contains(scope) else {
                throw DecodingError.dataCorruptedError(forKey: .scope, in: c.container, debugDescription: "scope is \"here\" or \"granted\"")
            }
            if let word = try c.decodeIfPresent(String.self, forKey: .whileOpen) {
                guard word == "open" else {
                    throw DecodingError.dataCorruptedError(forKey: .whileOpen, in: c.container, debugDescription: "while is \"open\"")
                }
                whileOpen = true
            }
            mode = try c.decodeIfPresent(Mode.self, forKey: .mode) ?? .once
            place = try c.decodeIfPresent(Place.self, forKey: .place) ?? .background
            if let text = try c.decodeIfPresent(String.self, forKey: .stdin) {
                guard text.hasPrefix("{"), text.hasSuffix("}"), var slot = try? ArgvTemplate.slot(String(text.dropFirst().dropLast())),
                      case .text = slot.kind, !argv.slots.contains(where: { $0.name == slot.name }) else {
                    throw DecodingError.dataCorruptedError(forKey: .stdin, in: c.container,
                                                           debugDescription: "stdin is a text slot of its own, as {body:text 1..20000}")
                }
                slot.afterDashes = true  // input is never an argument
                guard ArgvTemplate.takesText.contains(argv.program) else {
                    throw DecodingError.dataCorruptedError(forKey: .stdin, in: c.container,
                                                           debugDescription: "\(argv.program) takes no stdin from a mod")
                }
                // Only a run that ends is fed input: a job's and a tab's input is the person's or nobody's.
                guard mode == .once, place == .background else {
                    throw DecodingError.dataCorruptedError(forKey: .stdin, in: c.container,
                                                           debugDescription: "stdin is for a run that ends, not a job or a tab")
                }
                stdin = slot
            }
        }

        /// The argv and the input text for these values, or the first reason one is refused.
        public func filled(with values: [String: String]) -> Result<(argv: [String], stdin: String?), ArgvTemplate.Malformed> {
            var input: String?
            if let stdin {
                guard let value = values[stdin.name] else { return .failure(.init(description: "\(stdin.name) is missing")) }
                if let refusal = stdin.refusal(of: value) { return .failure(.init(description: refusal)) }
                input = value
            }
            return argv.filled(with: values, besides: stdin.map { [$0.name] } ?? []).map { ($0, input) }
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(argv, forKey: .argv)
            try c.encodeIfPresent(every.map { "\($0)s" }, forKey: .every)
            try c.encode(cwd, forKey: .cwd)
            // Only when it widens: a manifest from before keeps its powers hash, so no one is asked again for nothing.
            if scope != "here" { try c.encode(scope, forKey: .scope) }
            if whileOpen { try c.encode("open", forKey: .whileOpen) }
            if mode != .once { try c.encode(mode, forKey: .mode) }
            if place != .background { try c.encode(place, forKey: .place) }
            try c.encodeIfPresent(stdin.map { "{\($0.name):\(ArgvTemplate.typeText($0.kind))}" }, forKey: .stdin)
        }
    }

    public var runs: [Run] = []
    /// Domains it may reach.
    public var net: [String] = []
    /// `git`, `servers`, `files` (or `files:<glob>`), `transcripts`, `usage` (K8), `screens`, `workspace` (docs/39 section 2.3: free,
    /// declared so the card can name it).
    public var reads: [String] = []
    /// `files`, or `files:<glob>`.
    public var writes: [String] = []
    /// `files`: open one in its default app. `links`: open a link in the browser (docs/39 section 3.4).
    public var opens: [String] = []
    /// `send`, `start`, `ask` (K14), `spinner` (SW: Claude's working words).
    public var agents: [String] = []
    public var notify = false

    public init() {}

    public var isEmpty: Bool { self == PartPowers() }

    /// What a mod may declare and still never be asked about: reading the projects and tabs (docs/39 section 2.3).
    /// The card names it when it shows for another power; alone it shows no card.
    public static let free: Set<String> = ["workspace"]

    /// Whether the consent card asks for anything: some power besides the free reads.
    public var asksConsent: Bool {
        var rest = self
        rest.reads.removeAll { PartPowers.free.contains($0) }
        return !rest.isEmpty
    }

    /// `files` or `files:<glob>`: whether this grant names files, and the glob when it is narrowed (nil for all of the
    /// project's files). Nil for anything else.
    public static func filesGlob(_ value: String) -> String?? {
        if value == "files" { return .some(nil) }
        guard value.hasPrefix("files:") else { return nil }
        return .some(String(value.dropFirst("files:".count)))
    }

    /// Which `runs` entry a mod's words name (`command.run`, a `data` entry): the one whose fixed words are exactly
    /// these, else the only one they start. One rule for the broker, the data feed and the check. A run is words split
    /// at spaces, so a fixed word that holds one (`"X-Prs: mine"` for `gh -H`) can't be reached that way: only when
    /// the words name nothing, they are tried against the fixed words split at spaces too (G2, 2026-11-15), so every
    /// run that named a command before names the same one: `gh api -H X: m` still names `[gh, api, -H, X:, m,
    /// --paginate]` beside `[gh, api, -H, "X: m"]`, by the first pass. Two entries may split to the same words
    /// (`["a b", "c"]` and `["a", "b c"]`): the second pass then finds several, and nothing runs.
    public enum EntryMatch: Equatable, Sendable {
        case one(Int)
        case none
        /// The words reach this many entries and none exactly: the manifest's to fix.
        case several(Int)
    }

    public func entry(named words: String) -> EntryMatch {
        let words = words.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard !words.isEmpty else { return .none }
        let found = Self.match(words, runs.map(\.argv.fixedStart))
        guard found == .none else { return found }
        return Self.match(words, runs.map { $0.argv.fixedStart.flatMap { $0.split(separator: " ").map(String.init) } })
    }

    private static func match(_ words: [String], _ named: [[String]]) -> EntryMatch {
        let starting = named.indices.filter { named[$0].starts(with: words) }
        let exact = starting.filter { named[$0] == words }
        let matches = exact.isEmpty ? starting : exact
        switch matches.count {
        case 0: return .none
        case 1: return .one(matches[0])
        default: return .several(matches.count)
        }
    }

    /// Why a data entry can't run this command, if it can't (P2.8): a `data` entry runs only a command that repeats
    /// (`every`, so nothing runs on showing that the card didn't say runs on its own), ends, and is not a tab.
    public static func dataRefusal(_ run: Run) -> String? {
        if run.every == nil { return "data runs only a command with every in mod.json" }
        if run.mode != .once || run.place != .background { return "data runs only a command that ends, in the background: not a job or a tab" }
        return nil
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case runs, net, reads, writes, opens, agents, notify
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.strict(CodingKeys.self)
        runs = try c.decodeIfPresent([Run].self, forKey: .runs) ?? []
        net = try c.decodeIfPresent([String].self, forKey: .net) ?? []
        reads = try c.decodeIfPresent([String].self, forKey: .reads) ?? []
        writes = try c.decodeIfPresent([String].self, forKey: .writes) ?? []
        opens = try c.decodeIfPresent([String].self, forKey: .opens) ?? []
        agents = try c.decodeIfPresent([String].self, forKey: .agents) ?? []
        notify = try c.decodeIfPresent(Bool.self, forKey: .notify) ?? false
    }

    /// "60s", "5m", "1h" in seconds: at most a week, whatever the unit.
    static func seconds(_ text: String) -> Int? {
        let digits = text.dropLast()
        guard let unit = text.last, (1...7).contains(digits.count), digits.allSatisfy(\.isASCIIDigit), let n = Int(digits), n > 0 else { return nil }
        let seconds: Int
        switch unit {
        case "s": seconds = n
        case "m": seconds = n * 60
        case "h": seconds = n * 3600
        default: return nil
        }
        return seconds <= 7 * 24 * 3600 ? seconds : nil
    }
}

// MARK: Strict reading

/// A keyed container that has already refused every key its type doesn't name.
struct StrictContainer<Key: CodingKey & CaseIterable> {
    let container: KeyedDecodingContainer<Key>

    func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T { try container.decode(type, forKey: key) }
    func decodeIfPresent<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T? { try container.decodeIfPresent(type, forKey: key) }
}

private struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

extension Decoder {
    func strict<Key: CodingKey & CaseIterable>(_ type: Key.Type) throws -> StrictContainer<Key> {
        let known = Set(Key.allCases.map(\.stringValue))
        let all = try container(keyedBy: AnyKey.self)
        if let unknown = all.allKeys.map(\.stringValue).sorted().first(where: { !known.contains($0) }) {
            throw DecodingError.dataCorrupted(.init(codingPath: codingPath, debugDescription: "\"\(unknown)\" is not a key Coral knows here"))
        }
        return StrictContainer(container: try container(keyedBy: type))
    }
}

enum StrictJSON {
    /// Whether any object in these JSON bytes has the same key twice, or a key written with an escape other than
    /// `\/` (which could spell an equal key another way). UTF-8 only; anything this can't follow counts as true.
    static func hasRepeatedOrEscapedKey(_ data: Data) -> Bool {
        var stack: [Set<Data>?] = []  // per open container: an object's keys so far, nil for an array
        var expectKey = false
        var index = data.startIndex
        while index < data.endIndex {
            let byte = data[index]
            switch byte {
            case 0: return true  // not UTF-8 text
            case UInt8(ascii: "{"):
                stack.append([])
                expectKey = true
            case UInt8(ascii: "["):
                stack.append(nil)
                expectKey = false
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                guard !stack.isEmpty else { return true }
                stack.removeLast()
                expectKey = false
            case UInt8(ascii: ","):
                if case .some(.some) = stack.last { expectKey = true }
            case UInt8(ascii: "\""):
                var end = index + 1
                var escaped = false, hasEscape = false
                while end < data.endIndex, escaped || data[end] != UInt8(ascii: "\"") {
                    if escaped { escaped = false } else if data[end] == UInt8(ascii: "\\") { escaped = true; hasEscape = true }
                    end += 1
                }
                guard end < data.endIndex else { return true }
                if expectKey, case .some(.some(var keys)) = stack.last {
                    var key = data.subdata(in: (index + 1)..<end)
                    if hasEscape {
                        // "\/" is the one escape encoders write in a key (coral\/list); any other could hide an equal key.
                        key = Data(String(decoding: key, as: UTF8.self).replacingOccurrences(of: "\\/", with: "/").utf8)
                        if key.contains(UInt8(ascii: "\\")) { return true }
                    }
                    if !keys.insert(key).inserted { return true }
                    stack[stack.count - 1] = keys
                    expectKey = false
                }
                index = end
            default: break
            }
            index += 1
        }
        return !stack.isEmpty
    }
}
