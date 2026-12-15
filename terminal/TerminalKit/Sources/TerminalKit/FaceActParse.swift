import Foundation

/// `coral-terminal`'s act verbs, from argv to a `FaceAct` (AS1). Pure: stdin comes through `stdin` and the tab hint
/// through `tab`, so the tests run it as it is. A failure is a usage error (exit 2), its words for stderr.
///
///     start KIND [--model M] [--task TEXT|-] [--worktree [BRANCH]] [--from REF] [--project NAME] [--on MACHINE] [--name TITLE]
///     send ALIAS (TEXT|-)
///     wait ALIAS... [--until done|stop|ask|any] [--timeout S] [--after SEQ]
///     read ALIAS [--last|--turn N] [--max BYTES]
///     stop ALIAS...
///     list --mine
///     group rename TEXT | group add ALIAS | group remove ALIAS | group new NAME ALIAS...
///     preview open URL | look [--from ID] | click ID | click --text TEXT | type ID TEXT [--enter] | scroll ID | scroll --by PX
///             | size fit|100|tablet|phone | log | shot
public enum FaceActParse {
    public struct Failure: Error, Equatable, Sendable {
        public var message: String

        public init(_ message: String) {
            self.message = message
        }
    }

    /// What `start` takes as KIND. The app maps each to its own kind (`default`: the person's default agent).
    public static let kinds = ["claude", "codex", "copilot", "opencode", "antigravity", "pi", "default"]
    public static let untils = ["done", "stop", "ask", "any"]

    /// Whether argv (after the command word) is an act. `wait --since SEQ` is the read-only wait of before; a `wait`
    /// without `--since` is the act, whose aliases say whom it waits for.
    public static func isAct(command: String, args: [String]) -> Bool {
        switch command {
        case "start", "send", "read", "stop", "list", "group", "preview": true
        case "wait": !args.contains("--since")
        #if MISSIONS
        case "mission": true
        #endif
        default: false
        }
    }

    /// `argv`: the command word first. `tab`: `$CORAL_TERMINAL_TAB`, sent as a hint only. `stdin`: all of standard
    /// input, read only for a `-`; nil when it can't be read. More than `FaceActCaps.valueBytes` is refused.
    public static func parse(_ argv: [String], tab: String? = nil, stdin: @escaping () -> [UInt8]? = { nil }) -> Result<FaceAct, Failure> {
        do {
            var act = try parseThrowing(argv, stdin: stdin)
            if let tab, !tab.isEmpty, tab.utf8.count <= 64 { act.args["tab"] = tab }
            return .success(act)
        } catch let failure as Failure {
            return .failure(failure)
        } catch {
            return .failure(Failure("\(error)"))
        }
    }

    private static func parseThrowing(_ argv: [String], stdin: @escaping () -> [UInt8]?) throws -> FaceAct {
        guard let word = argv.first else { throw Failure("no command; see coral-terminal help") }
        guard let verb = FaceVerb(rawValue: word) else { throw Failure("unknown command \(word); see coral-terminal help") }
        var words = Words(Array(argv.dropFirst()), verb: verb, stdin: stdin)
        var args: [String: String] = [:]
        var targets: [String] = []
        switch verb {
        case .start:
            let kind = try words.positional("start needs KIND: \(kinds.joined(separator: ", "))")
            guard kinds.contains(kind) else { throw Failure("start: KIND is one of \(kinds.joined(separator: ", ")), not \(kind)") }
            args["kind"] = kind
            while let flag = words.next() {
                switch flag {
                case "--model": args["model"] = try words.value(for: flag)
                case "--task": args["task"] = try words.text(for: flag)
                case "--from": args["from"] = try words.value(for: flag)
                case "--project": args["project"] = try words.value(for: flag)
                case "--on": args["on"] = try words.value(for: flag)
                case "--name": args["name"] = try words.value(for: flag)
                case "--worktree":
                    // The branch is optional: a new one is made when none follows.
                    if let branch = words.peek, !branch.hasPrefix("-") {
                        args["worktree"] = try words.value(for: flag)
                    } else {
                        args["worktree"] = ""
                    }
                default: throw words.unknown(flag)
                }
                try words.once(flag)
            }
        case .send:
            targets = [try words.alias()]
            args["text"] = try words.text()
            try words.end()
        case .wait:
            while let word = words.next() {
                switch word {
                case "--until":
                    let until = try words.value(for: word)
                    guard untils.contains(until) else { throw Failure("wait: --until is done, stop, ask or any, not \(until)") }
                    args["until"] = until
                case "--timeout":
                    let value = try words.value(for: word)
                    guard UInt32(value) != nil else { throw Failure("wait: --timeout takes whole seconds") }
                    args["timeout"] = value
                case "--after":
                    let value = try words.value(for: word)
                    guard UInt64(value) != nil else { throw Failure("wait: --after takes a SEQ, a number") }
                    args["after"] = value
                default:
                    guard !word.hasPrefix("-") else { throw words.unknown(word) }
                    targets.append(try words.checkedAlias(word))
                    continue
                }
                try words.once(word)
            }
            guard !targets.isEmpty else { throw Failure("wait needs ALIAS... (or --since SEQ for the read-only wait)") }
        case .read:
            targets = [try words.alias()]
            while let flag = words.next() {
                switch flag {
                case "--last":
                    guard args["mode"] == nil else { throw Failure("read: --last or --turn, not both") }
                    args["mode"] = "last"
                case "--turn":
                    guard args["mode"] == nil else { throw Failure("read: --last or --turn, not both") }
                    let n = try words.value(for: flag)
                    guard let turn = Int(n), turn > 0 else { throw Failure("read: --turn takes a turn number, 1 or more") }
                    args["mode"] = "turn"
                    args["turn"] = String(turn)
                case "--max":
                    let n = try words.value(for: flag)
                    guard let max = Int(n), max > 0 else { throw Failure("read: --max takes bytes, 1 or more") }
                    args["max"] = String(max)
                default: throw words.unknown(flag)
                }
                try words.once(flag)
            }
            if args["mode"] == nil { args["mode"] = "last" }
        case .stop:
            while let word = words.next() {
                guard !word.hasPrefix("-") else { throw words.unknown(word) }
                targets.append(try words.checkedAlias(word))
            }
            guard !targets.isEmpty else { throw Failure("stop needs ALIAS...") }
        case .list:
            guard words.next() == "--mine" else { throw Failure("list takes --mine: the tabs this tab started") }
            try words.end()
        case .group:
            let op = try words.positional("group needs rename, add, remove or new")
            args["op"] = op
            switch op {
            case "rename":
                args["name"] = try words.text()
            case "add", "remove":
                targets = [try words.alias()]
            case "new":
                args["name"] = try words.positional("group new needs NAME and ALIAS...")
                while let word = words.next() {
                    guard !word.hasPrefix("-") else { throw words.unknown(word) }
                    targets.append(try words.checkedAlias(word))
                }
                guard !targets.isEmpty else { throw Failure("group new needs NAME and ALIAS...") }
            default:
                throw Failure("group: rename, add, remove or new, not \(op)")
            }
            try words.end()
        case .preview:
            // Read by `FacePreview.parse`, below.
            break
        #if MISSIONS
        case .mission:
            //     mission propose --title T --steps JSON|- [--body TEXT|-] | start-step STEP | step-done
            //     | decide --questions JSON|- | land [--judge TEXT] | status | usage
            let op = try words.positional("mission needs \(FaceMission.ops.joined(separator: ", "))")
            guard FaceMission.ops.contains(op) else { throw Failure("mission: \(FaceMission.ops.joined(separator: ", ")), not \(op)") }
            args["op"] = op
            switch op {
            case "start-step":
                args["step"] = try words.positional("start-step needs STEP, a step's key")
            case "propose", "decide", "land":
                while let flag = words.next() {
                    switch (op, flag) {
                    case ("propose", "--title"): args["title"] = try words.text(for: flag)
                    case ("propose", "--steps"): args["steps"] = try words.text(for: flag)
                    case ("propose", "--body"): args["body"] = try words.text(for: flag)
                    case ("decide", "--questions"): args["questions"] = try words.text(for: flag)
                    case ("land", "--judge"): args["judge"] = try words.text(for: flag)
                    default: throw words.unknown(flag)
                    }
                    try words.once(flag)
                }
            default:
                break
            }
            try words.end()
        #endif
        }
        // The same tab twice is once.
        if verb == .preview { args = try FacePreview.parse(Array(argv.dropFirst())) }
        var seen = Set<String>()
        targets = targets.filter { seen.insert($0).inserted }
        guard targets.count <= FaceActCaps.targets else { throw Failure("at most \(FaceActCaps.targets) aliases at once") }
        let act = FaceAct(verb: verb, args: args, targets: targets)
        if let failure = validate(act) { throw failure }
        return act
    }

    /// The rules every act keeps however it was made (argv here, or an MCP tool call, `FaceMCP`): each verb's own
    /// keys only, each value of the shape the host and the app read, aliases that are aliases, as many as the verb
    /// takes. Nil when it keeps them.
    public static func validate(_ act: FaceAct) -> Failure? {
        let verb = act.verb.rawValue
        guard act.targets.count <= FaceActCaps.targets else { return Failure("at most \(FaceActCaps.targets) aliases at once") }
        if let bad = act.targets.first(where: { !FaceAct.isAlias($0) }) {
            return Failure("\(bad) isn't an alias: c and a number, such as c7")
        }
        guard Set(act.targets).count == act.targets.count else { return Failure("\(verb): an alias is given twice") }
        let allowed: Set<String> = switch act.verb {
        case .start: ["kind", "model", "task", "worktree", "from", "project", "on", "name"]
        case .send: ["text"]
        case .wait: ["until", "timeout", "after"]
        case .read: ["mode", "turn", "max"]
        case .stop, .list: []
        case .group: ["op", "name"]
        case .preview: ["op", "url", "from", "ref", "text", "enter", "by", "size"]
        #if MISSIONS
        case .mission: ["op", "title", "steps", "body", "step", "questions", "judge"]
        #endif
        }
        if let extra = act.args.keys.sorted().first(where: { $0 != "tab" && !allowed.contains($0) }) {
            return Failure("\(verb): unknown option \(extra)")
        }
        let a = act.args
        func short(_ key: String) -> Bool { a[key].map { !$0.isEmpty && $0.utf8.count <= 256 } ?? true }
        func text(_ key: String) -> Bool { a[key].map { !$0.isEmpty && $0.utf8.count <= FaceActCaps.valueBytes } ?? true }
        switch act.verb {
        case .start:
            guard let kind = a["kind"], kinds.contains(kind) else {
                return Failure("start: the agent is one of \(kinds.joined(separator: ", "))")
            }
            for key in ["model", "from", "project", "on", "name"] where !short(key) { return Failure("start: \(key) is empty or too long") }
            if let branch = a["worktree"], branch.utf8.count > 256 || branch.hasPrefix("-") { return Failure("start: that isn't a branch") }
            guard text("task") else { return Failure("start: the task is empty or over 32 KB") }
        case .send:
            guard a["text"] != nil, text("text") else { return Failure("send: the text is empty or over 32 KB") }
        case .wait:
            if let until = a["until"], !untils.contains(until) { return Failure("wait: until is done, stop, ask or any") }
            if let timeout = a["timeout"], UInt32(timeout) == nil { return Failure("wait: the timeout is whole seconds") }
            if let after = a["after"], UInt64(after) == nil { return Failure("wait: after is a SEQ, a number") }
        case .read:
            switch a["mode"] {
            case "last", nil: guard a["turn"] == nil else { return Failure("read: a turn or the last, not both") }
            case "turn": guard let turn = a["turn"].flatMap({ Int($0) }), turn > 0 else { return Failure("read: the turn is 1 or more") }
            default: return Failure("read: the last reply or a turn")
            }
            if let max = a["max"], (Int(max) ?? 0) <= 0 { return Failure("read: the most bytes is 1 or more") }
        case .stop, .list:
            break
        case .group:
            guard let op = a["op"], ["rename", "add", "remove", "new"].contains(op) else {
                return Failure("group: rename, add, remove or new")
            }
            if op == "rename" || op == "new" {
                guard a["name"] != nil, text("name") else { return Failure("group \(op) needs a name") }
            } else if a["name"] != nil {
                return Failure("group \(op) takes no name")
            }
        case .preview:
            if let failure = FacePreview.validate(a) { return failure }
        #if MISSIONS
        case .mission:
            if let failure = FaceMission.validate(a) { return failure }
        #endif
        }
        guard act.hasRightTargets else {
            switch act.verb {
            case .start, .list, .preview: return Failure("\(verb) takes no aliases")
            #if MISSIONS
            case .mission: return Failure("mission takes no aliases")
            #endif
            case .send, .read: return Failure("\(verb) needs one alias, such as c7")
            default: return Failure("\(verb) needs aliases, such as c7")
            }
        }
        return nil
    }

    /// argv, read left to right.
    private struct Words {
        private var words: [String]
        private let verb: FaceVerb
        private let stdin: () -> [UInt8]?
        private var flags = Set<String>()
        private var readStdin = false

        init(_ words: [String], verb: FaceVerb, stdin: @escaping () -> [UInt8]?) {
            self.words = words
            self.verb = verb
            self.stdin = stdin
        }

        var peek: String? { words.first }

        mutating func next() -> String? {
            words.isEmpty ? nil : words.removeFirst()
        }

        mutating func positional(_ missing: String) throws -> String {
            guard let word = next(), !word.hasPrefix("--") else { throw Failure(missing) }
            return word
        }

        mutating func alias() throws -> String {
            guard let word = next() else { throw Failure("\(verb.rawValue) needs ALIAS, such as c7 (coral-terminal state lists them)") }
            return try checkedAlias(word)
        }

        func checkedAlias(_ word: String) throws -> String {
            guard FaceAct.isAlias(word) else { throw Failure("\(word) isn't an alias: c and a number, such as c7") }
            return word
        }

        mutating func value(for flag: String) throws -> String {
            guard let value = next(), !value.hasPrefix("--") else { throw Failure("\(verb.rawValue): \(flag) needs a value") }
            guard value.utf8.count <= 256 else { throw Failure("\(verb.rawValue): \(flag) is too long") }
            return value
        }

        /// A task or a message: the next word, or all of stdin for `-`, at most `FaceActCaps.valueBytes`.
        mutating func text(for flag: String? = nil) throws -> String {
            let what = flag.map { "\(verb.rawValue): \($0)" } ?? verb.rawValue
            guard let word = next() else { throw Failure("\(what) needs TEXT, or - to read it from stdin") }
            let text: String
            if word == "-" {
                guard !readStdin else { throw Failure("\(what): stdin can be read once") }
                readStdin = true
                guard let bytes = stdin() else { throw Failure("\(what): couldn't read stdin") }
                guard bytes.count <= FaceActCaps.valueBytes else { throw Failure("\(what): stdin is over 32 KB") }
                text = String(decoding: bytes, as: UTF8.self)
            } else {
                text = word
            }
            guard text.utf8.count <= FaceActCaps.valueBytes else { throw Failure("\(what): the text is over 32 KB") }
            guard !text.isEmpty else { throw Failure("\(what): the text is empty") }
            return text
        }

        mutating func once(_ flag: String) throws {
            guard flags.insert(flag).inserted else { throw Failure("\(verb.rawValue): \(flag) is given twice") }
        }

        func end() throws {
            if let extra = words.first { throw Failure("\(verb.rawValue): unexpected \(extra)") }
        }

        func unknown(_ flag: String) -> Failure {
            Failure("\(verb.rawValue): unknown option \(flag); see coral-terminal help")
        }
    }
}
