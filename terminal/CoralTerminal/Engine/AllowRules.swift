import Foundation

/// A Claude Code permission rule the agent asked the person to allow (Figma AL1 to AL5): "Bash(gh pr close *)" as it
/// goes into `permissions.allow` in a settings file. The agent can't edit its own allowlist, so it writes the rules
/// in its reply; Coral offers to add them, on the person's click.
struct AllowRule: Equatable, Hashable, Sendable {
    /// The rule as written: "Bash(gh pr close *)", "WebFetch(domain:docs.stripe.com)", "WebSearch".
    let text: String
    /// "Bash", "Read", "mcp__github__create_issue".
    let tool: String
    /// What is inside the parentheses, or nil for the whole tool.
    let pattern: String?

    /// How much the rule lets the agent do without asking.
    enum Reach: Equatable, Sendable {
        /// Reads and looks only.
        case reads
        /// Can change things: files, PRs, the remote.
        case changes
        /// Lets it do anything of its kind (AL4): never one click.
        case broad
    }

    init?(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text.count <= AllowRules.maxLength else { return nil }
        // Nothing that draws nothing or reorders what shows: the card must show exactly what goes in the file.
        guard !text.unicodeScalars.contains(where: {
            $0.properties.generalCategory == .format || $0.properties.generalCategory == .control
                || $0.properties.generalCategory == .lineSeparator || $0.properties.generalCategory == .paragraphSeparator
        }) else { return nil }
        if let open = text.firstIndex(of: "(") {
            guard text.hasSuffix(")") else { return nil }
            tool = String(text[..<open])
            pattern = String(text[text.index(after: open)..<text.index(before: text.endIndex)])
        } else {
            tool = text
            pattern = nil
        }
        guard AllowRules.isTool(tool), pattern.map({ !$0.contains("\n") }) ?? true else { return nil }
        self.text = text
    }

    var reach: Reach { AllowRules.reach(self) }

    /// What it allows, in plain words, for the card: "only reads", "can change things", "any command".
    var meaning: String { AllowRules.meaning(self) }
}

/// Finding the rules in an agent's reply and on its screen, what each allows, and adding them to a settings file's
/// `permissions.allow` without touching anything else in it. Pure.
enum AllowRules {
    static let maxLength = 300

    /// Claude Code's tools that a rule can name; an MCP tool is "mcp__server" or "mcp__server__tool".
    static let tools: Set<String> = [
        "Bash", "Read", "Edit", "MultiEdit", "Write", "Glob", "Grep", "LS", "WebFetch", "WebSearch", "NotebookEdit",
        "NotebookRead", "Task", "TodoWrite", "Skill", "SlashCommand",
    ]

    nonisolated static func isTool(_ name: String) -> Bool {
        if tools.contains(name) { return true }
        guard name.hasPrefix("mcp__"), name.count > 5 else { return false }
        return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
    }

    // MARK: In a reply

    /// What a reply asks to allow: the rules on lines that hold rules and nothing else (a JSON array's line, a list
    /// item, a code line), in order and once each. Only in a reply that talks about allowing or permissions, so a
    /// rule quoted in passing ("Read" as a word) is never one. A bare tool name counts only in quotes or backticks.
    nonisolated static func rules(inReply text: String) -> [AllowRule] {
        let lower = text.lowercased()
        guard ["allow", "permission"].contains(where: lower.contains) else { return [] }
        var found: [AllowRule] = []
        // Rules shown under "deny" or "ask" in a settings example are what the agent suggests blocking: never offered.
        var skipping = false
        for line in text.split(whereSeparator: \.isNewline) {
            let s = String(line)
            if s.range(of: #""(deny|ask)"\s*:\s*\["#, options: .regularExpression) != nil {
                skipping = !s.contains("]")
                continue
            }
            if s.range(of: #""allow"\s*:\s*\["#, options: .regularExpression) != nil { skipping = false }
            if skipping {
                if s.contains("]") { skipping = false }
                continue
            }
            for rule in rulesOnLine(s) where !found.contains(rule) {
                found.append(rule)
            }
        }
        return found
    }

    /// The settings file the reply names for them, as written: ".claude/settings.json",
    /// "/Users/me/ops/.claude/settings.local.json", "~/.claude/settings.json". Nil when it names none.
    nonisolated static func namedFile(inReply text: String) -> String? {
        let pattern = #"[~/\w.-]*\.claude/settings(\.local)?\.json"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let names = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text).map { String(text[$0]) } }
        // A passing mention of the home file never wins over the project's: the narrower one does.
        return names.first { !$0.hasPrefix("~") } ?? names.first
    }

    /// The rules on one line when the line holds rules and nothing else: `"Bash(gh pr close *)",`,
    /// `- \`Bash(npm test)\``, `["Read(./src/**)", "WebSearch"]`. Empty otherwise.
    nonisolated static func rulesOnLine(_ line: String) -> [AllowRule] {
        var s = Substring(line).drop(while: { $0 == " " || $0 == "\t" })
        for mark in ["> ", "- ", "* ", "+ "] where s.hasPrefix(mark) {
            s = s.dropFirst(mark.count)
            break
        }
        s = s.drop(while: { $0 == " " })
        let body = s.trimmingCharacters(in: CharacterSet(charactersIn: " \t,[]"))
        guard !body.isEmpty else { return [] }
        var rules: [AllowRule] = []
        // Quoted or backticked rules, separated by commas and spaces only.
        let wrapped = #"^([\"`])([^\"`]+)\1$"#
        let items = splitItems(body)
        if items.count > 1 || items.first.map({ $0.range(of: wrapped, options: .regularExpression) != nil }) == true {
            for item in items {
                guard item.range(of: wrapped, options: .regularExpression) != nil,
                      let rule = AllowRule(String(item.dropFirst().dropLast())) else { return [] }
                rules.append(rule)
            }
            return rules
        }
        // One rule with nothing around it: it needs its parentheses, so a lone word never counts.
        guard body.contains("("), let rule = AllowRule(body) else { return [] }
        return [rule]
    }

    /// "\"a\", \"b\"" → ["\"a\"", "\"b\""]: split at commas outside quotes and parentheses.
    private nonisolated static func splitItems(_ s: String) -> [String] {
        var items: [String] = []
        var current = ""
        var quote: Character?
        var depth = 0
        for c in s {
            if let q = quote {
                current.append(c)
                if c == q { quote = nil }
                continue
            }
            switch c {
            case "\"", "`":
                quote = c
                current.append(c)
            case "(":
                depth += 1
                current.append(c)
            case ")":
                depth -= 1
                current.append(c)
            case "," where depth == 0:
                items.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            default:
                current.append(c)
            }
        }
        let last = current.trimmingCharacters(in: .whitespaces)
        if !last.isEmpty { items.append(last) }
        return items
    }

    // MARK: On the screen

    /// The rule a row of the screen shows and the columns it covers (its quotes included, a trailing comma not): the
    /// row holds that one rule and nothing else, after an indent. One character per cell, as for links.
    nonisolated static func find(in row: String) -> (rule: AllowRule, columns: Range<Int>)? {
        let chars = Array(row)
        var start = 0
        while start < chars.count, chars[start] == " " { start += 1 }
        guard start > 0 || (chars.first.map { "\"`".contains($0) } ?? false) else { return nil }
        var end = chars.count
        while end > start, chars[end - 1].isWhitespace || chars[end - 1] == "," { end -= 1 }
        guard end > start else { return nil }
        let rules = rulesOnLine(String(chars[start..<end]))
        guard rules.count == 1 else { return nil }
        return (rules[0], start..<end)
    }

    // MARK: What a rule allows

    /// Programs that run whatever code they are given: allowing them is allowing anything.
    private static let runsAnything: Set<String> = [
        "sh", "bash", "zsh", "fish", "dash", "ksh", "eval", "exec", "sudo", "doas", "su", "env", "xargs", "python",
        "python3", "node", "deno", "bun", "ruby", "perl", "php", "npx", "bunx", "pnpx", "osascript", "rm", "curl",
        "wget", "find", "awk", "gawk", "make", "docker", "podman", "ssh", "scp", "rsync", "nc", "ncat", "socat", "dd",
        "chmod", "chown", "kill", "pkill", "killall", "open", "launchctl", "crontab", "security", "defaults",
    ]

    /// Words that, as a command's verb, only look: `gh pr view`, `git log`, `kubectl get`.
    private static let lookVerbs: Set<String> = [
        "view", "list", "ls", "checks", "status", "diff", "log", "show", "get", "describe", "cat", "head", "tail",
        "grep", "rg", "wc", "which", "pwd", "tree", "whoami", "version", "--version", "help", "--help", "search",
        "blame", "info", "outdated", "audit",
    ]

    nonisolated static func reach(_ rule: AllowRule) -> AllowRule.Reach {
        let pattern = rule.pattern?.trimmingCharacters(in: .whitespaces)
        switch rule.tool {
        case "Bash":
            guard let pattern else { return .broad }
            // The old prefix form "npm run test:*" reads as "npm run test *".
            let command = pattern.hasSuffix(":*") ? String(pattern.dropLast(2)) + " *" : pattern
            let words = command.split(separator: " ").map(String.init).filter { $0 != "*" }
            guard let program = words.first.map({ ($0 as NSString).lastPathComponent }),
                  !program.contains("*") else { return .broad }
            if runsAnything.contains(program) { return .broad }
            // A whole program ("git *", "gh *", "npm *", "cat *"): its subcommands and flags reach anything (git -c,
            // gh api, npm scripts, any file). One click needs at least a subcommand.
            if words.count == 1, command.contains("*"), !["ls", "pwd", "which", "tree", "whoami"].contains(program) {
                return .broad
            }
            // The last word that isn't a flag or a wildcard names what it does.
            let verbs = words.dropFirst().filter { !$0.hasPrefix("-") && !$0.contains("*") }
            if program == "git", verbs.first == "branch" || verbs.first == "remote" || verbs.first == "stash" {
                return words.count == 2 || verbs.last == "list" ? .reads : .changes
            }
            // Only a plain look: no wildcard before the end, nothing that runs another command inside.
            let runsInside = words.contains { ["exec", "run", "eval", "-c", "--", "-e", "x", "dlx"].contains($0) }
            let midWildcard = command.dropLast(command.hasSuffix(" *") ? 2 : 0).contains("*")
            if !runsInside, !midWildcard {
                if lookVerbs.contains(program) { return .reads }
                if let verb = verbs.last, lookVerbs.contains(verb) { return .reads }
            }
            return .changes
        case "Read", "Glob", "Grep", "LS", "NotebookRead":
            guard let pattern else { return .reads }
            return everything(pattern) || sensitive(pattern) ? .broad : .reads
        case "Edit", "MultiEdit", "Write", "NotebookEdit":
            guard let pattern else { return .broad }
            // Claude's own settings (it could allow itself anything), shell startup files, keys: never one click.
            return everything(pattern) || sensitive(pattern) ? .broad : .changes
        case "WebFetch":
            guard let pattern, pattern.hasPrefix("domain:"), pattern.count > 7, !pattern.contains("*") else {
                return .broad
            }
            return .reads
        case "WebSearch":
            return .reads
        default:
            return .changes
        }
    }

    /// A path pattern that covers every file, or every file of the home folder (keys and passwords live there).
    private nonisolated static func everything(_ pattern: String) -> Bool {
        let p = pattern.trimmingCharacters(in: .whitespaces)
        return ["*", "**", "/**", "//**", "~/**", "~", "/", "//", "~/*", "/*", "//*", "**/*"].contains(p)
    }

    /// A path pattern that reaches Claude's settings, shell startup files, git hooks, keys or credentials.
    private nonisolated static func sensitive(_ pattern: String) -> Bool {
        let p = pattern.lowercased()
        let marks = [".claude", ".ssh", ".aws", ".gnupg", ".config/gh", ".kube", ".docker", ".netrc", ".npmrc", ".pypirc",
                     ".env", ".zshrc", ".zprofile", ".zshenv", ".bashrc", ".bash_profile", ".profile", ".gitconfig",
                     ".git/hooks", ".git/config", "keychains", "credentials", "id_rsa", "id_ed25519", ".pem", ".p12",
                     ".key", "secrets"]
        return marks.contains { p.contains($0) }
    }

    nonisolated static func meaning(_ rule: AllowRule) -> String {
        switch reach(rule) {
        case .broad:
            switch rule.tool {
            case "Bash":
                let words = (rule.pattern ?? "").split(separator: " ").filter { $0 != "*" && !$0.hasSuffix(":*") }
                if words.count == 1, let program = words.first, !program.contains("*"), !runsAnything.contains(String(program)) {
                    return "any \(program) command"
                }
                return "any command, no asking"
            case "Read", "Glob", "Grep", "LS", "NotebookRead":
                return rule.pattern.map(sensitive) == true ? "reads keys or settings" : "reads every file"
            case "WebFetch": return "any website"
            default: return rule.pattern.map(sensitive) == true ? "changes settings or keys" : "changes any file"
            }
        case .reads:
            if rule.tool == "WebFetch", let domain = rule.pattern?.dropFirst(7) { return "reads pages on \(domain)" }
            if rule.tool == "WebSearch" { return "searches the web" }
            return "only reads"
        case .changes:
            return "can change things"
        }
    }

    // MARK: The settings file

    enum EditError: Error, Equatable {
        /// Not JSON Coral can read, or not an object at the top: never overwritten.
        case unreadable
        /// `permissions` or `permissions.allow` is there but isn't what Claude Code reads (not an object, an array).
        case unexpectedShape
    }

    /// The settings file with `rules` added at the end of `permissions.allow`, every other byte as it was: the
    /// indent and line style of the file are followed, and nothing is reordered. Rules already there are skipped.
    /// Empty data makes a new file. The result is checked: it must read back as the old object plus the new rules.
    nonisolated static func adding(_ rules: [AllowRule], to data: Data) throws -> Data {
        let old = try object(data)
        let have = try allow(in: old)
        let new = rules.map(\.text).reduce(into: [String]()) { list, rule in
            if !have.contains(rule), !list.contains(rule) { list.append(rule) }
        }
        guard !new.isEmpty else { return data }
        let text = String(decoding: data, as: UTF8.self)
        let edited: String
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            edited = "{\n  \"permissions\": {\n    \"allow\": [\n"
                + new.map { "      " + quoted($0) }.joined(separator: ",\n") + "\n    ]\n  }\n}\n"
        } else {
            edited = try insert(new, into: text)
        }
        let result = Data(edited.utf8)
        // What it reads back as must be exactly the old settings with the rules added.
        var expected = old
        var permissions = (old["permissions"] as? [String: Any]) ?? [:]
        permissions["allow"] = have + new
        expected["permissions"] = permissions
        guard NSDictionary(dictionary: try object(result)).isEqual(to: expected) else { throw EditError.unreadable }
        return result
    }

    /// The settings file with `rules` taken out of `permissions.allow` (Undo), every other byte as it was. Rules
    /// that aren't there are skipped.
    nonisolated static func removing(_ rules: [AllowRule], from data: Data) throws -> Data {
        let old = try object(data)
        let have = try allow(in: old)
        let gone = Set(rules.map(\.text))
        guard have.contains(where: gone.contains) else { return data }
        var text = String(decoding: data, as: UTF8.self)
        // One item at a time, the file read again after each cut, so no position is ever stale.
        while true {
            var scanner = JSONSpans(text)
            guard let allow = try scanner.allowArray() else { throw EditError.unreadable }
            guard let index = allow.items.lastIndex(where: { gone.contains($0.value) }) else { break }
            let item = allow.items[index]
            if index > 0 {
                // From the end of the one before (its comma goes too), through this item.
                text.removeSubrange(allow.items[index - 1].range.upperBound..<item.range.upperBound)
            } else if allow.items.count > 1 {
                // The first: through to where the next one starts.
                text.removeSubrange(item.range.lowerBound..<allow.items[1].range.lowerBound)
            } else {
                text.removeSubrange(item.range)
            }
        }
        // A list left empty keeps its brackets on one line.
        var last = JSONSpans(text)
        if let again = try last.allowArray(), again.items.isEmpty {
            text.replaceSubrange(again.inside, with: "")
        }
        let result = Data(text.utf8)
        var expected = old
        var permissions = (old["permissions"] as? [String: Any]) ?? [:]
        permissions["allow"] = have.filter { !gone.contains($0) }
        expected["permissions"] = permissions
        guard NSDictionary(dictionary: try object(result)).isEqual(to: expected) else { throw EditError.unreadable }
        return result
    }

    /// The rules in `permissions.allow` now.
    nonisolated static func allowed(in data: Data) throws -> [String] {
        try allow(in: object(data))
    }

    private nonisolated static func object(_ data: Data) throws -> [String: Any] {
        if String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw EditError.unreadable
        }
        return object
    }

    private nonisolated static func allow(in object: [String: Any]) throws -> [String] {
        guard let permissions = object["permissions"] else { return [] }
        guard let dict = permissions as? [String: Any] else { throw EditError.unexpectedShape }
        guard let allow = dict["allow"] else { return [] }
        guard let list = allow as? [Any], list.allSatisfy({ $0 is String }) else { throw EditError.unexpectedShape }
        return list as? [String] ?? []
    }

    /// A rule as a JSON string, quotes and backslashes escaped.
    nonisolated static func quoted(_ rule: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [rule], options: [.withoutEscapingSlashes]),
              let array = String(data: data, encoding: .utf8) else { return "\"\(rule)\"" }
        return String(array.dropFirst().dropLast())
    }

    private nonisolated static func insert(_ rules: [String], into text: String) throws -> String {
        var text = text
        var scanner = JSONSpans(text)
        let unit = indentUnit(text)
        if let allow = try scanner.allowArray() {
            if let last = allow.items.last {
                if line(of: last.range.lowerBound, in: text) == line(of: allow.close, in: text) {
                    // All on one line: ["a", "b"] goes on the same way.
                    text.insert(contentsOf: rules.map { ", " + quoted($0) }.joined(), at: last.range.upperBound)
                } else {
                    let pad = indent(at: last.range.lowerBound, in: text)
                    text.insert(contentsOf: rules.map { ",\n" + pad + quoted($0) }.joined(), at: last.range.upperBound)
                }
            } else {
                let pad = indent(at: allow.key, in: text)
                let body = "\n" + rules.map { pad + unit + quoted($0) }.joined(separator: ",\n") + "\n" + pad
                text.replaceSubrange(allow.inside, with: body)
            }
            return text
        }
        let list = { (pad: String) in
            "\"allow\": [\n" + rules.map { pad + unit + quoted($0) }.joined(separator: ",\n") + "\n" + pad + "]"
        }
        scanner = JSONSpans(text)
        if let permissions = try scanner.permissionsObject() {
            let pad = indent(at: permissions.key, in: text) + unit
            try addMember(list(pad), to: permissions.object, pad: pad, in: &text)
            return text
        }
        scanner = JSONSpans(text)
        guard let top = try scanner.topObject() else { throw EditError.unreadable }
        let pad = unit
        let member = "\"permissions\": {\n" + pad + unit + list(pad + unit) + "\n" + pad + "}"
        try addMember(member, to: top, pad: pad, in: &text)
        return text
    }

    /// Adds `"key": value` as the object's first member, on its own line.
    private nonisolated static func addMember(_ member: String, to object: JSONSpans.Object, pad: String,
                                              in text: inout String) throws {
        let closePad = String(pad.dropLast(indentUnit(text).count))
        if object.empty {
            text.replaceSubrange(object.inside, with: "\n" + pad + member + "\n" + closePad)
        } else {
            text.insert(contentsOf: "\n" + pad + member + ",", at: object.inside.lowerBound)
        }
    }

    /// The file's own indent step: the first indented line's leading spaces or tab, else two spaces.
    private nonisolated static func indentUnit(_ text: String) -> String {
        for line in text.split(separator: "\n") {
            let lead = line.prefix(while: { $0 == " " || $0 == "\t" })
            if !lead.isEmpty, lead.count < line.count { return String(lead) }
        }
        return "  "
    }

    private nonisolated static func indent(at index: String.Index, in text: String) -> String {
        let start = text[..<index].lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
        return String(text[start..<index].prefix(while: { $0 == " " || $0 == "\t" }))
    }

    private nonisolated static func line(of index: String.Index, in text: String) -> Int {
        text[..<index].reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
    }
}

/// Where things are in a settings file's text: the top object, `permissions` and its `allow` list, each item's
/// range. A small reader for strict JSON (what Claude Code reads); anything else throws, and the file is left alone.
struct JSONSpans {
    struct Object {
        /// Between the braces.
        let inside: Range<String.Index>
        let empty: Bool
        let members: [(key: String, keyStart: String.Index, value: Range<String.Index>)]
    }

    struct Member {
        /// Where its key's quote starts.
        let key: String.Index
        let object: Object
    }

    struct List {
        let key: String.Index
        /// Between the brackets.
        let inside: Range<String.Index>
        let close: String.Index
        let items: [(value: String, range: Range<String.Index>)]
    }

    private let text: String
    private var i: String.Index

    init(_ text: String) {
        self.text = text
        i = text.startIndex
    }

    mutating func topObject() throws -> Object? {
        i = text.startIndex
        skip()
        guard i < text.endIndex, text[i] == "{" else { return nil }
        return try object()
    }

    mutating func permissionsObject() throws -> Member? {
        guard let top = try topObject(), let member = top.members.last(where: { $0.key == "permissions" }) else {
            return nil
        }
        i = member.value.lowerBound
        guard text[i] == "{" else { throw AllowRules.EditError.unexpectedShape }
        return Member(key: member.keyStart, object: try object())
    }

    mutating func allowArray() throws -> List? {
        guard let permissions = try permissionsObject(),
              let member = permissions.object.members.last(where: { $0.key == "allow" }) else { return nil }
        i = member.value.lowerBound
        guard text[i] == "[" else { throw AllowRules.EditError.unexpectedShape }
        let open = i
        i = text.index(after: i)
        var items: [(String, Range<String.Index>)] = []
        skip()
        while i < text.endIndex, text[i] != "]" {
            let start = i
            guard text[i] == "\"" else { throw AllowRules.EditError.unexpectedShape }
            let value = try string()
            items.append((value, start..<i))
            skip()
            if i < text.endIndex, text[i] == "," {
                i = text.index(after: i)
                skip()
            }
        }
        guard i < text.endIndex else { throw AllowRules.EditError.unreadable }
        return List(key: member.keyStart, inside: text.index(after: open)..<i, close: i, items: items)
    }

    private mutating func object() throws -> Object {
        let open = i
        i = text.index(after: i)
        var members: [(String, String.Index, Range<String.Index>)] = []
        skip()
        while i < text.endIndex, text[i] != "}" {
            let keyStart = i
            guard text[i] == "\"" else { throw AllowRules.EditError.unreadable }
            let key = try string()
            skip()
            guard i < text.endIndex, text[i] == ":" else { throw AllowRules.EditError.unreadable }
            i = text.index(after: i)
            skip()
            let start = i
            try value()
            members.append((key, keyStart, start..<i))
            skip()
            if i < text.endIndex, text[i] == "," {
                i = text.index(after: i)
                skip()
            }
        }
        guard i < text.endIndex else { throw AllowRules.EditError.unreadable }
        let inside = text.index(after: open)..<i
        i = text.index(after: i)
        return Object(inside: inside, empty: members.isEmpty, members: members)
    }

    private mutating func value() throws {
        guard i < text.endIndex else { throw AllowRules.EditError.unreadable }
        switch text[i] {
        case "{":
            _ = try object()
        case "[":
            i = text.index(after: i)
            skip()
            while i < text.endIndex, text[i] != "]" {
                try value()
                skip()
                if i < text.endIndex, text[i] == "," {
                    i = text.index(after: i)
                    skip()
                }
            }
            guard i < text.endIndex else { throw AllowRules.EditError.unreadable }
            i = text.index(after: i)
        case "\"":
            _ = try string()
        default:
            // A number, true, false or null: up to the next delimiter.
            while i < text.endIndex, !",}] \t\r\n".contains(text[i]) { i = text.index(after: i) }
        }
    }

    /// Reads a string at its opening quote and returns its value, escapes decoded by JSONSerialization.
    private mutating func string() throws -> String {
        let start = i
        i = text.index(after: i)
        while i < text.endIndex, text[i] != "\"" {
            if text[i] == "\\" { i = text.index(after: i) }
            guard i < text.endIndex else { break }
            i = text.index(after: i)
        }
        guard i < text.endIndex else { throw AllowRules.EditError.unreadable }
        i = text.index(after: i)
        let literal = String(text[start..<i])
        guard let data = "[\(literal)]".data(using: .utf8),
              let decoded = (try? JSONSerialization.jsonObject(with: data)) as? [String], let value = decoded.first
        else { throw AllowRules.EditError.unreadable }
        return value
    }

    private mutating func skip() {
        while i < text.endIndex, text[i].isWhitespace { i = text.index(after: i) }
    }
}
