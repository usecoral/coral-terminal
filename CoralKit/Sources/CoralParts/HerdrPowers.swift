import CoralKit
import Foundation

/// What a herdr mod's code would do beyond drawing, and what of it Coral lets a yes cover (P8.9 S5, docs/36 §17.8).
/// Coral's reader (in the sandbox) says which calls the code makes; every rule is here. A call that fits a form Coral
/// allows becomes one of the mod's powers, the same `powers.runs` and `powers.net` any mod has, so the card, the hash,
/// the pinning and the broker's checks are the ones that hold every mod. Everything else is off, with why.
///
/// Reading is a help for the card and never the guard: `match` takes a call the mod really made, whole, against the
/// powers the person said yes to. A call the reader missed or misread is refused then.
public struct HerdrPowers: Equatable, Sendable {
    /// Why a call is off, in the words the card says. Fixed words of Coral's: nothing of the mod's is in them.
    public enum Why: String, Sendable, CaseIterable {
        case shell = "runs a shell (sh -c): Coral never does"
        case interpreter = "runs a program that runs other code"
        case ownProgram = "runs a program by its path"
        case chosenProgram = "picks its program while it runs"
        case builtList = "builds its command while it runs"
        case opensApps = "opens any app or file"
        case destroys = "deletes, stops or changes things on this Mac"
        case installs = "installs programs"
        case startsAgents = "starts an agent"
        case secrets = "reads your logins"
        case gitCode = "a git command or option Coral doesn't allow"
        case forgeCommand = "a GitHub or GitLab command Coral doesn't allow"
        case unknownProgram = "a program Coral doesn't know"
        case surroundings = "changes what its program is given"
        case unknownValue = "a value Coral can't check"
        case herdrCommands = "herdr's own commands: not in Coral yet"
        case files = "reads or writes files: not in Coral yet"
        case otherMachine = "runs on another machine"
        case long = "runs longer than 30 seconds"
        case address = "reaches an address Coral can't tell from its code"
        case method = "sends in a way Coral doesn't: only GET and POST"
        case domains = "reaches too many addresses"
        case sockets = "opens raw connections"
        case clipboard = "reads the clipboard"
        case keys = "takes app shortcuts from code"
        case unreadable = "code Coral can't read"
        case internet = "reaches the internet: not in Coral yet"
        case notHere = "isn't on this Mac"
        case tooMany = "more commands than one yes can cover"
    }

    public struct Off: Equatable, Sendable {
        public var why: Why
        /// The program it would have run, or the call's own name (`readTextFile`). Plain words of Coral's or a program's
        /// name in plain characters.
        public var what: String
        public var file: String
        public var line: Int
        /// The name of the function the call is in, plain and short; the author's word, so never shown as Coral's.
        public var near: String?
    }

    /// The powers the card asks for.
    public private(set) var powers = PartPowers()
    public private(set) var off: [Off] = []
    /// The files it reaches, as read.
    public private(set) var files: [String] = []

    /// The most commands one card asks for.
    public static let runsLimit = 16
    /// A command on a timer runs at most this often.
    public static let everyFloor = 10

    /// What the card may ask for now: the commands whose program is on this Mac (`here`). The rest, and every address
    /// (`fetch` has no layer yet), is off with why, so the yes never covers what can't run.
    public func askable(here: (String) -> Bool) -> HerdrPowers {
        var asked = self
        let missing = Set(powers.runs.map(\.argv.program).filter { !here($0) })
        asked.powers.runs.removeAll { missing.contains($0.argv.program) }
        for program in missing.sorted() { asked.note(.notHere, program, nil) }
        let long = asked.powers.runs.filter { run in
            run.argv.elements.reduce(0) { if case .fixed(let word) = $1 { $0 + word.utf8.count } else { $0 } } > Self.wordsMax
        }
        asked.powers.runs.removeAll { long.contains($0) }
        for run in long { asked.note(.unknownValue, run.argv.program, nil) }
        asked.powers.net = []
        for host in powers.net { asked.note(.internet, host, nil) }
        return asked
    }

    /// Nothing read: what a card starts from before it holds what several mods were read to do (D18.2a).
    public init() {}

    // MARK: From the reader

    /// `json` is the runner's reply, read as untrusted. Nil when it isn't a reader's answer at all.
    public init?(json: String) {
        guard json.utf8.count <= 1024 * 1024, let found = try? JSONDecoder().decode(Found.self, from: Data(json.utf8)),
              found.calls.count <= 400, found.unread.count <= 64, found.files.count <= 64 else { return nil }
        files = found.files.map { PartFinding.plain($0, limit: 120) }
        for unread in found.unread { off.append(Off(why: .unreadable, what: "code", file: PartFinding.plain(unread.file, limit: 120), line: 1)) }
        if found.cut { note(.tooMany, "code", nil) }
        for call in found.calls { take(call) }
        for index in powers.runs.indices where powers.runs[index].every != nil {
            powers.runs[index].every = max(powers.runs[index].every!, Self.everyFloor)
        }
    }

    private struct Found: Decodable {
        var calls: [Call]
        var unread: [Unread]
        var cut: Bool
        var files: [String]
    }

    private struct Unread: Decodable { var file: String }

    private struct Word: Decodable {
        /// Fixed text.
        var c: String?
        /// A value known only at run time: the name it has in the code, and "int" when it is a number.
        var s: String?
        var k: String?
        /// Fixed text and values in one word.
        var p: [Piece]?
    }

    private struct Piece: Decodable { var c: String? }

    private struct Call: Decodable {
        var api: String
        var words: [Word]
        var file: String
        var line: Int
        var near: String?
        var every: Double?
        var why: String?
        var on: Bool?
        var timeout: Double?
        var given: Bool?
        var method: String?
    }

    private mutating func note(_ why: Why, _ what: String, _ call: Call?) {
        let item = Off(why: why, what: String(PartFinding.plain(what, limit: 40)), file: PartFinding.plain(call?.file ?? "main.js", limit: 120),
                       line: min(max(call?.line ?? 1, 1), 1_000_000), near: call?.near.map { PartFinding.plain($0, limit: 40) })
        if !off.contains(where: { $0.why == item.why && $0.what == item.what && $0.near == item.near }) { off.append(item) }
    }

    private mutating func take(_ call: Call) {
        switch call.api {
        case "exec": takeRun(call)
        case "fetch": takeFetch(call)
        // Its spaces, agents, panes or terminals (S3): reading projects and tabs, which Coral gives free and names.
        case "workspace": if !powers.reads.contains("workspace") { powers.reads.append("workspace") }
        case "hc": note(.herdrCommands, "hc", call)
        case "readTextFile", "writeTextFile", "watchFolder", "pickFolder", "pickFiles": note(.files, call.api, call)
        case "socket": note(.sockets, "socket", call)
        case "child_process": note(.chosenProgram, "child_process", call)
        case "read_from_clipboard": note(.clipboard, "clipboard", call)
        case "bind_keys": note(.keys, "shortcuts", call)
        case let name where name.hasPrefix("fs."): note(.files, name, call)
        default: note(.unreadable, "code", call)
        }
    }

    private mutating func takeRun(_ call: Call) {
        guard let program = call.words.first?.c else { return note(.chosenProgram, "a program", call) }
        // A long or odd program name is never shown as it is.
        let shown = Self.isPlainName(program) ? program : "a program"
        if let why = Self.refusal(program: program) { return note(why, shown, call) }
        if call.on == true { return note(.otherMachine, shown, call) }
        if let timeout = call.timeout, timeout > 30_000 { return note(.long, shown, call) }
        if call.given == true { return note(.surroundings, shown, call) }
        guard call.why == nil else { return note(.builtList, shown, call) }
        guard call.words.allSatisfy({ $0.c != nil || $0.s != nil || $0.p != nil }) else { return note(.builtList, shown, call) }

        var words: [String] = []
        var names: Set<String> = []
        let given = Self.withoutGlobals(call.words, program: program) { $0.c }
        for (index, word) in given.enumerated() {
            if let fixed = word.c {
                // A word of the author's that reads as a slot would be one: refused, never guessed at.
                guard fixed.firstRange(of: ArgvTemplate.slotShape) == nil else { return note(.unknownValue, shown, call) }
                words.append(fixed)
                continue
            }
            guard let name = word.s, let type = Self.slotType(program: program, name: name, number: word.k == "int", before: Array(words), at: index) else {
                return note(.unknownValue, shown, call)
            }
            words.append("{\(Self.slotName(name, taken: &names)):\(type)}")
        }
        if let why = Self.refusal(program: program, words: words) { return note(why, shown, call) }
        guard let argv = try? ArgvTemplate(words) else { return note(.unknownValue, shown, call) }
        let every = call.every.flatMap { $0.isFinite ? Int(min(max($0 / 1000, 1), 86_400).rounded(.up)) : nil }
        // One entry a command, whatever its slots were called in each place.
        if let had = powers.runs.firstIndex(where: { Self.shape($0.argv) == Self.shape(argv) }) {
            if let every { powers.runs[had].every = min(powers.runs[had].every ?? every, every) }
            return
        }
        guard powers.runs.count < Self.runsLimit else { return note(.tooMany, shown, call) }
        powers.runs.append(PartPowers.Run(argv: argv, every: every))
    }

    private mutating func takeFetch(_ call: Call) {
        guard let word = call.words.first else { return note(.address, "fetch", call) }
        // The whole host must be fixed: a first piece that ends in the middle of one says nothing.
        let start: String
        if let whole = word.c {
            start = whole
        } else if let first = word.p?.first?.c, let host = first.range(of: "://"), first[host.upperBound...].contains("/") {
            start = first
        } else {
            return note(.address, "fetch", call)
        }
        guard let parts = URLComponents(string: String(start.prefix { !"{}<> ".contains($0) })), parts.scheme?.lowercased() == "https",
              parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443, let host = parts.host?.lowercased(),
              !host.contains("*"), PartManifest.isDomain(host), NetRules.domainProblem(host) == nil, !NetRules.isLocalName(host) else {
            return note(.address, "fetch", call)
        }
        guard ["GET", "POST"].contains(call.method ?? "GET") else { return note(.method, "fetch", call) }
        guard !powers.net.contains(host) else { return }
        guard powers.net.count < NetRules.maxDomains else { return note(.domains, "fetch", call) }
        powers.net.append(host)
    }

    // MARK: Rules
    // Allow lists, all of them (the S5a security review): which programs, which of their commands, which options, and
    // what a fixed word may hold. A list of what is refused always has holes (`lockf f sh -c …`, `git grep -nO<code>`,
    // `git push --e=<code>`, a capital letter). What isn't here is off; the lists are the one place to widen.

    /// What the programs people know are refused for; only the words on the card. Anything else not allowed is
    /// `unknownProgram`.
    private static let refused: [Why: Set<String>] = [
        .shell: ["sh", "bash", "zsh", "dash", "fish", "ksh", "csh", "tcsh", "cmd", "cmd.exe", "powershell", "powershell.exe", "pwsh"],
        .interpreter: ["env", "python", "node", "deno", "bun", "npx", "npm", "ruby", "perl", "php", "lua", "osascript", "xargs", "ssh", "sudo"],
        .opensApps: ["open", "xdg-open", "explorer", "explorer.exe", "rundll32", "code", "cursor", "zed"],
        .destroys: ["rm", "rmdir", "mv", "cp", "mkdir", "touch", "chmod", "chown", "kill", "killall", "pkill", "defaults"],
        .installs: ["brew", "winget", "apt", "apt-get", "pip", "gem"],
        .startsAgents: ["claude", "codex", "gemini", "cursor-agent", "opencode", "aider"],
        .secrets: ["security", "op", "pass", "gpg", "printenv"],
        .herdrCommands: ["hc", "herdr", "herdr-app"],
    ]

    /// Programs that only say what this Mac is, with the only words they take.
    private static let plainPrograms: [String: Set<String>] = [
        "uname": ["-s", "-m", "-r", "-n", "-a"], "sw_vers": ["-productName", "-productVersion", "-buildVersion"], "uptime": [], "whoami": [], "date": ["-u"],
    ]

    /// Why a program is never one a herdr mod's code runs, or nil. The name is compared as written: the disk finds
    /// `Git`, and no rule here would be git's for it.
    static func refusal(program: String) -> Why? {
        if ["git", "gh", "glab"].contains(program) || plainPrograms[program] != nil { return nil }
        let last = program.split(whereSeparator: { "/\\".contains($0) }).last.map { $0.lowercased() } ?? ""
        let base = last.replacing(/[0-9.]+$/, with: "")
        if let why = Why.allCases.first(where: { refused[$0].map { $0.contains(last) || $0.contains(base) } == true }) { return why }
        return program.contains("/") ? .ownProgram : .unknownProgram
    }

    /// git's commands and, for each, the options it may have, by their whole names. `-<n>` and `-U<n>` are counts. A
    /// command that isn't here, git's plumbing that runs programs and the repo's own aliases among them, is off.
    private static let gitShow: Set<String> = [
        "--no-color", "--no-ext-diff", "--no-textconv", "--no-renames", "--numstat", "--shortstat", "--stat", "--name-only", "--name-status", "--patch", "--raw",
        "--cached", "--staged", "--quiet", "--unified", "--diff-filter", "--format", "--pretty", "--oneline", "--no-patch", "--no-show-signature", "--no-merges",
        "--merges", "--first-parent", "--date-order", "--topo-order", "--date", "--decorate", "--no-decorate", "--max-count", "--skip", "--since", "--until", "--all", "--branches", "--remotes",
        "--tags", "--reverse", "--abbrev-commit", "--no-abbrev-commit", "--abbrev", "--ignore-all-space", "--find-renames", "--exit-code", "--minimal", "--graph",
        "-s", "-p", "-z", "-q", "-w", "-M", "-n",
    ]
    private static let git: [String: Set<String>] = [
        "status": ["--porcelain", "--short", "--branch", "--untracked-files", "--no-renames", "--ignored", "--no-ahead-behind", "--ahead-behind", "-s", "-b", "-sb", "-z", "-uno", "-uall", "-unormal"],
        "log": gitShow, "show": gitShow, "diff": gitShow,
        "rev-parse": ["--show-toplevel", "--show-prefix", "--show-cdup", "--git-dir", "--git-common-dir", "--absolute-git-dir", "--path-format", "--verify", "--quiet", "--short",
                      "--abbrev-ref", "--is-inside-work-tree", "--is-bare-repository", "--symbolic-full-name", "-q"],
        "rev-list": ["--left-right", "--count", "--no-merges", "--max-count", "--first-parent", "--all", "-n"],
        "for-each-ref": ["--sort", "--count", "--format", "--merged", "--no-merged", "--points-at", "--contains"],
        "symbolic-ref": ["--quiet", "--short", "-q"],
        "show-ref": ["--verify", "--quiet", "--heads", "--branches", "--tags", "-q"],
        "ls-files": ["--cached", "--others", "--deleted", "--modified", "--exclude-standard", "--stage", "--full-name", "--error-unmatch", "-z", "-c", "-o", "-co", "-d", "-m"],
        "merge-base": ["--is-ancestor", "--all", "--fork-point"],
        "describe": ["--tags", "--always", "--abbrev", "--exact-match", "--dirty"],
        "check-ref-format": ["--branch", "--normalize"],
        "name-rev": ["--name-only"],
        "branch": ["--show-current", "--list", "--all", "--remotes", "--format", "--sort", "--merged", "--no-merged", "--contains", "--no-color", "-a", "-r", "-v", "-vv"],
        "remote": ["-v", "--verbose"], "worktree": ["--porcelain", "-z"], "stash": [], "tag": ["--list", "--sort", "--points-at", "--merged", "-l"],
        "shortlog": ["-s", "-n", "-e", "-sn", "-sne"],
        "add": ["--all", "--update", "-A", "-u"],
        "commit": ["--message", "--no-edit", "--allow-empty", "-m", "-a"],
        "switch": ["--create", "--quiet", "-c", "-q"],
        "fetch": ["--quiet", "--prune", "--no-tags", "--all", "-q", "-p"],
        "pull": ["--ff-only", "--quiet", "-q"],
        "push": ["--quiet", "--set-upstream", "-q", "-u"],
        "merge": ["--ff-only", "--quiet", "-q"],
    ]
    /// Those whose next word is a command of its own: only these.
    private static let gitNext: [String: Set<String>] = ["remote": ["get-url"], "worktree": ["list"], "stash": ["list"]]

    private static let forges: [String: [String: Set<String>]] = [
        "gh": ["pr": ["list", "view", "status", "checks", "comment", "close", "reopen", "create"], "issue": ["list", "view", "status", "comment", "close", "reopen", "create"],
               "repo": ["view"], "run": ["list", "view"], "release": ["list", "view"], "label": ["list"], "workflow": ["list"], "api": ["user"]],
        "glab": ["mr": ["list", "view"], "issue": ["list", "view"], "ci": ["list"], "release": ["list"], "api": ["user"]],
    ]
    private static let forgeOptions: [String: Set<String>] = [
        "gh": ["--json", "--jq", "--limit", "--state", "--repo", "--search", "--author", "--assignee", "--label", "--head", "--base", "--branch", "--comments", "--body", "--title",
               "--workflow", "--status", "--draft", "-q", "-R", "-L", "-s"],
        "glab": ["--output", "--per-page", "--page", "--repo", "--state", "--author", "--assignee", "--all", "-R"],
    ]

    /// Why this command, as it would be a template, is off, or nil. `words` has the program first; a slot is its text.
    static func refusal(program: String, words: [String]) -> Why? {
        let rest = Array(words.dropFirst())
        // What the card shows is what runs, byte for byte: plain printable ASCII, and never an empty word.
        guard words.allSatisfy({ !$0.isEmpty && $0.unicodeScalars.allSatisfy { (0x20...0x7E).contains($0.value) } }) else { return .unknownValue }
        func isSlot(_ word: String) -> Bool { word.firstRange(of: ArgvTemplate.slotShape) != nil }
        func name(_ word: String) -> String { word.split(separator: "=", maxSplits: 1).first.map(String.init) ?? word }
        // A word that isn't an option: never another place. An option's value after "=" is held to the same.
        func stays(_ word: String) -> Bool {
            !word.hasPrefix("/") && !word.hasPrefix("~") && !word.contains("::") && !word.contains("://") && !word.contains("\\")
                && !word.split(separator: "/", omittingEmptySubsequences: false).contains("..")
        }
        switch program {
        case "git":
            guard let sub = rest.first, let options = git[sub] else { return .gitCode }
            var args = Array(rest.dropFirst())
            if let next = gitNext[sub], let first = args.first(where: { !$0.hasPrefix("-") }) {
                guard args.first == first, next.contains(first) else { return .gitCode }
                args.removeFirst()
            } else if sub == "stash" || sub == "worktree" {
                return .gitCode
            }
            var plain: [String] = []
            for (index, word) in args.enumerated() where !isSlot(word) {
                if word == "--" { continue }
                if word.hasPrefix("-") {
                    let isCount = word.wholeMatch(of: /-[0-9]{1,6}|-U[0-9]{1,4}/) != nil && options == gitShow
                    guard isCount || options.contains(name(word)) else { return .gitCode }
                    if let value = word.split(separator: "=", maxSplits: 1).dropFirst().first, !stays(String(value)) { return .gitCode }
                } else {
                    // A commit's own message is words, not a place.
                    if sub == "commit", index > 0, ["-m", "--message"].contains(args[index - 1]) { continue }
                    guard stays(word) else { return .gitCode }
                    plain.append(word)
                }
            }
            let slots = args.filter(isSlot).count
            switch sub {
            case "symbolic-ref":
                // With a second name it writes.
                if plain.count + slots > 1 { return .gitCode }
            case "fetch", "pull", "push", "merge":
                // A remote by its name (never an address or a folder), and refs that aren't forced, deleted or renamed.
                if args.contains("--") || !plain.allSatisfy({ $0.wholeMatch(of: /[A-Za-z0-9@][A-Za-z0-9_.@{}\/-]*/) != nil }) { return .gitCode }
                if sub != "merge", let first = args.first(where: { !$0.hasPrefix("-") }), isSlot(first) || first.contains("/") || first.hasPrefix(".") { return .gitCode }
            case "commit":
                if !plain.isEmpty { return .gitCode }
            case "diff":
                // Two files make git compare them outside the repo's index.
                if args.contains("--no-index") { return .gitCode }
            default:
                break
            }
            return nil
        case "gh", "glab":
            guard rest.count >= 2, let next = forges[program]?[rest[0]] else { return rest.first == "auth" ? .secrets : .forgeCommand }
            guard next.contains(rest[1]) else { return .forgeCommand }
            for (index, word) in rest.enumerated().dropFirst(2) where !isSlot(word) {
                if word == "--" { return .forgeCommand }
                if word.hasPrefix("-") { guard forgeOptions[program]?.contains(name(word)) == true else { return .forgeCommand } }
                // A repo is owner/name on the forge the person is signed in to: never another host's address.
                let value = word.hasPrefix("-") ? word.split(separator: "=", maxSplits: 1).dropFirst().first.map(String.init) ?? "" : word
                if value.hasPrefix("@") || value.contains("://") || rest[0] == "repo" && value.filter({ $0 == "/" }).count > 1 { return .forgeCommand }
                let before = rest[index - 1]
                if name(word) == "--repo" && word.contains("=") || ["--repo", "-R"].contains(before), value.filter({ $0 == "/" }).count > 1 || value.hasPrefix("git@") { return .forgeCommand }
            }
            return nil
        default:
            guard let allowed = plainPrograms[program], rest.allSatisfy(allowed.contains) else { return .unknownProgram }
            return nil
        }
    }

    private static let keptOff = ["core.fsmonitor=false", "diff.autorefreshindex=false", "core.quotepath=false", "core.quotepath=off", "color.ui=false", "color.ui=never",
                                  "core.optionallocks=false"]

    /// A git call without the options before its subcommand that Coral's own environment already stands for (no
    /// fsmonitor, no prompts) or that only change how names are written. Any other stays, and is refused.
    static func withoutGlobals<W>(_ words: [W], program: String, text: (W) -> String?) -> [W] {
        guard program == "git" else { return words }
        var rest = Array(words.dropFirst())
        while let first = rest.first.flatMap(text) {
            if first == "--no-optional-locks" || first == "--no-pager" || first == "--literal-pathspecs" {
                rest.removeFirst()
            } else if first == "-c", rest.count > 1, let setting = text(rest[1]), keptOff.contains(setting.lowercased()) {
                rest.removeFirst(2)
            } else {
                break
            }
        }
        return Array(words.prefix(1)) + rest
    }

    /// The slot a value known only at run time gets, from the words before it and the name it has in the code; nil when
    /// Coral can't say what it is, which turns the command off. A wrong guess only refuses: the value is held to its
    /// type when the mod asks.
    static func slotType(program: String, name: String, number: Bool, before words: [String], at index: Int) -> String? {
        guard ["git", "gh", "glab"].contains(program), index > 0 else { return nil }
        let last = words.last ?? "", lower = name.lowercased()
        // git's `-m` is a message only for commit (`ls-files -m` is "modified").
        if ArgvTemplate.valueOptions[program]?.contains(last) == true, program != "git" || words.dropFirst().first == "commit" { return "text 1..20000" }
        let afterDashes = words.contains("--")
        if number || ["n", "num", "number", "count", "limit", "issue", "pr", "prnumber", "issuenumber", "iid"].contains(lower) {
            return "int 0..\(ArgvTemplate.intMax)"
        }
        if program == "git", !afterDashes,
           ["branch", "ref", "sha", "hash", "commit", "oid"].contains(where: lower.hasSuffix) || ["base", "head", "upstream", "target", "start"].contains(lower) {
            return "branch"
        }
        if afterDashes, program == "git", ["path", "file", "filename", "rel", "folder", "dir"].contains(where: lower.hasSuffix) { return "path-in-project" }
        return nil
    }

    private static func slotName(_ name: String, taken: inout Set<String>) -> String {
        var plain = String(name.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(24))
        if plain.first?.isLetter != true { plain = "value" }
        var made = plain, n = 2
        while !taken.insert(made).inserted { made = plain + String(n); n += 1 }
        return made
    }

    /// A program Coral knows by this exact name, so its name is never the author's own words.
    public static func isKnown(_ program: String) -> Bool {
        ["git", "gh", "glab"].contains(program) || plainPrograms[program] != nil || refused.values.contains { $0.contains(program) }
    }

    /// The most a command's fixed words may be together for a card to ask about it: what a person can read.
    public static let wordsMax = 300

    private static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 40 && name.first?.isLetter == true && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._+-".contains($0)) }
    }

    private static func shape(_ argv: ArgvTemplate) -> [String] {
        argv.elements.map { element in
            switch element {
            case .fixed(let word): "=" + word
            case .slot(let slot): "{" + ArgvTemplate.typeText(slot.kind)
            }
        }
    }

    // MARK: The match at run time

    /// A command a herdr mod's code asked for, whole, as one of the `runs` the person said yes to: every fixed word the
    /// same, every value held to its slot, no word more or less. Nil when none is it: it is refused.
    public static func match(_ argv: [String], in runs: [PartPowers.Run]) -> (index: Int, values: [String: String])? {
        guard let program = argv.first, argv.count <= 70 else { return nil }
        let given = withoutGlobals(argv, program: program) { $0 }
        for (index, run) in runs.enumerated() where run.argv.elements.count == given.count && run.mode == .once && run.place == .background && run.stdin == nil
            && run.cwd == "project" {
            // The same lists as the reading's, again: a manifest written by hand passes no command they don't allow.
            guard refusal(program: run.argv.program) == nil, refusal(program: run.argv.program, words: run.argv.words) == nil else { continue }
            var values: [String: String] = [:]
            let fits = zip(run.argv.elements, given).allSatisfy { element, word in
                switch element {
                // Byte for byte: two texts Swift calls equal can be different words to a program.
                case .fixed(let fixed): return Array(fixed.utf8) == Array(word.utf8)
                case .slot(let slot):
                    // By its first byte too: "-" with a combining mark after it is another Character, the same option.
                    guard word.utf8.first != UInt8(ascii: "-"), slot.refusal(of: word) == nil else { return false }
                    values[slot.name] = word
                    return true
                }
            }
            if fits { return (index, values) }
        }
        return nil
    }
}
