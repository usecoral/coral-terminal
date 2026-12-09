import Foundation

/// SQL as the editor reads it (Figma SQ1 to SQ7): the fenced sql blocks of a reply, where the screen shows one, what
/// a statement would throw away, and the order of its columns. Not a parser: what it can't follow, it says so. Pure.
nonisolated enum SQLScan {
    static let languages: Set<String> = ["sql", "pgsql", "postgres", "postgresql", "plpgsql"]
    /// A block longer than this is left to Open and Copy.
    static let maxBytes = 200_000

    // MARK: In a reply

    /// Every fenced sql block of a reply, as written, once each.
    static func blocks(inReply text: String) -> [String] {
        var found: [String] = []
        var body: [String]?
        var fence = ""
        var isSQL = false
        for raw in text.components(separatedBy: "\n") {
            let row = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            let trimmed = row.trimmingCharacters(in: .whitespaces)
            if let lines = body {
                guard trimmed.hasPrefix(fence), trimmed.allSatisfy({ $0 == "`" }) else {
                    body?.append(row)
                    continue
                }
                body = nil
                let sql = trimBlank(lines).joined(separator: "\n")
                if isSQL, isOffered(sql), !found.contains(sql) { found.append(sql) }
            } else if trimmed.hasPrefix("```") {
                fence = String(trimmed.prefix { $0 == "`" })
                let word = trimmed.dropFirst(fence.count).split(whereSeparator: \.isWhitespace).first
                isSQL = languages.contains(word?.lowercased() ?? "")
                body = []
            }
        }
        return found
    }

    /// Not empty, not huge, and nothing in it that draws nothing or reorders what shows.
    static func isOffered(_ sql: String) -> Bool {
        !sql.isEmpty && sql.utf8.count <= maxBytes && !sql.unicodeScalars.contains {
            let category = $0.properties.generalCategory
            return category == .format || category == .lineSeparator || category == .paragraphSeparator
                || (category == .control && $0 != "\t" && $0 != "\n")
        }
    }

    private static func trimBlank(_ lines: [String]) -> [String] {
        var out = lines
        while out.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { out.removeFirst() }
        while out.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { out.removeLast() }
        return out
    }

    // MARK: On the screen

    /// Where the screen shows a block: its lines in order after the reply's indent, all of them, blank rows between
    /// them allowed. Each hit is the SQL and its rows with their columns.
    static func spots(in rows: [String], among blocks: [String]) -> [(sql: String, rows: [(row: Int, columns: Range<Int>)])] {
        let shown = rows.map { row -> (text: String, columns: Range<Int>)? in
            let chars = Array(row)
            var start = 0
            while start < chars.count, chars[start] == " " { start += 1 }
            var end = chars.count
            while end > start, chars[end - 1].isWhitespace { end -= 1 }
            guard end > start else { return nil }
            return (String(chars[start..<end]), start..<end)
        }
        var hits: [(String, [(Int, Range<Int>)])] = []
        for sql in blocks {
            let want = sql.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard let first = want.first, want.contains(where: { $0.count >= 3 }) else { continue }
            var row = 0
            while row < shown.count {
                guard shown[row]?.text == first, (shown[row]?.columns.lowerBound ?? 0) >= 2 else {
                    row += 1
                    continue
                }
                var hit: [(Int, Range<Int>)] = []
                var at = row
                for line in want {
                    while at < shown.count, shown[at] == nil { at += 1 }
                    guard at < shown.count, let here = shown[at], here.text == line, here.columns.lowerBound >= 2 else { break }
                    hit.append((at, here.columns))
                    at += 1
                }
                if hit.count == want.count {
                    hits.append((sql, hit))
                    row = at
                } else {
                    row += 1
                }
            }
        }
        // A longer block that covers a row has it: never an older, shorter one's first lines. Then the newest.
        let kept = hits.enumerated().filter { index, hit in
            let rows = Set(hit.1.map(\.0))
            return !hits.enumerated().contains { other, rival in
                guard other != index, rival.1.contains(where: { rows.contains($0.0) }) else { return false }
                return rival.1.count > hit.1.count || (rival.1.count == hit.1.count && other > index)
            }
        }.map(\.element)
        return kept.map { (sql: $0.0, rows: $0.1.map { (row: $0.0, columns: $0.1) }) }
    }

    // MARK: Tokens

    struct Token: Equatable, Sendable {
        enum Kind: Equatable, Sendable { case word, quoted, string, symbol }
        var kind: Kind
        /// A word in lower case, a quoted name without its quotes, a symbol's character.
        var text: String
        /// How many brackets it is inside.
        var depth: Int
    }

    /// The statements' tokens, comments left out. Nil when a quote or a comment never ends.
    static func statements(_ sql: String) -> [[Token]]? {
        let c = Array(sql.unicodeScalars)
        var i = 0
        var depth = 0
        var all: [[Token]] = []
        var now: [Token] = []
        func at(_ k: Int) -> Unicode.Scalar? { k < c.count ? c[k] : nil }
        func isStart(_ s: Unicode.Scalar) -> Bool { s == "_" || s.properties.isAlphabetic || s.value > 127 }
        func isPart(_ s: Unicode.Scalar) -> Bool { isStart(s) || (s.value >= 48 && s.value <= 57) || s == "$" }
        func isBlank(_ s: Unicode.Scalar) -> Bool { s == " " || (s.value >= 9 && s.value <= 13) }
        /// From an opening quote: the text inside and the place after the closing one.
        func quoted(_ start: Int, _ mark: Unicode.Scalar, escapes: Bool) -> (String, Int)? {
            var k = start + 1
            var out = String.UnicodeScalarView()
            while k < c.count {
                if escapes, c[k] == "\\" {
                    guard k + 1 < c.count else { return nil }
                    out.append(c[k + 1])
                    k += 2
                } else if c[k] == mark {
                    if at(k + 1) == mark {
                        out.append(mark)
                        k += 2
                    } else {
                        return (String(out), k + 1)
                    }
                } else {
                    out.append(c[k])
                    k += 1
                }
            }
            return nil
        }
        while i < c.count {
            let s = c[i]
            // Postgres' own blanks only: to it any other blank (a no-break space) is a letter of a name.
            if isBlank(s) {
                i += 1
            } else if s == "-", at(i + 1) == "-" {
                while i < c.count, c[i] != "\n", c[i] != "\r" { i += 1 }
            } else if s == "/", at(i + 1) == "*" {
                var open = 1
                i += 2
                while open > 0 {
                    guard i < c.count else { return nil }
                    if c[i] == "/", at(i + 1) == "*" {
                        open += 1
                        i += 2
                    } else if c[i] == "*", at(i + 1) == "/" {
                        open -= 1
                        i += 2
                    } else {
                        i += 1
                    }
                }
            } else if s == "'" {
                guard let (text, next) = quoted(i, "'", escapes: false) else { return nil }
                now.append(Token(kind: .string, text: text, depth: depth))
                i = next
            } else if s == "\"" {
                guard let (text, next) = quoted(i, "\"", escapes: false) else { return nil }
                now.append(Token(kind: .quoted, text: text, depth: depth))
                i = next
            } else if s == "$" {
                // $tag$ … $tag$, or a parameter ($1).
                var k = i + 1
                if let first = at(k), first != "$", !isStart(first) {
                    now.append(Token(kind: .symbol, text: "$", depth: depth))
                    i += 1
                    continue
                }
                while let t = at(k), t != "$", isPart(t) { k += 1 }
                guard at(k) == "$" else {
                    now.append(Token(kind: .symbol, text: "$", depth: depth))
                    i += 1
                    continue
                }
                let tag = Array(c[i...k])
                var end = k + 1
                var closed = false
                while end + tag.count <= c.count {
                    if c[end] == "$", Array(c[end..<(end + tag.count)]) == tag {
                        closed = true
                        break
                    }
                    end += 1
                }
                guard closed else { return nil }
                now.append(Token(kind: .string, text: "", depth: depth))
                i = end + tag.count
            } else if isStart(s) {
                var k = i
                while let t = at(k), isPart(t) { k += 1 }
                let word = String(String.UnicodeScalarView(c[i..<k])).lowercased()
                // E'…': its backslashes escape.
                if word == "e", at(k) == "'" {
                    guard let (text, next) = quoted(k, "'", escapes: true) else { return nil }
                    now.append(Token(kind: .string, text: text, depth: depth))
                    i = next
                } else {
                    now.append(Token(kind: .word, text: word, depth: depth))
                    i = k
                }
            } else if s == ";" {
                if depth == 0 {
                    if !now.isEmpty { all.append(now) }
                    now = []
                } else {
                    // A rule's or an SQL function's body: kept in its statement.
                    now.append(Token(kind: .symbol, text: ";", depth: depth))
                }
                i += 1
            } else {
                if s == ")" || s == "]" { depth = max(0, depth - 1) }
                now.append(Token(kind: .symbol, text: String(s), depth: depth))
                if s == "(" || s == "[" { depth += 1 }
                i += 1
            }
        }
        if !now.isEmpty { all.append(now) }
        return all
    }

    // MARK: What it would throw away (SQ5)

    struct Danger: Equatable, Sendable {
        let title: String
        let detail: String
    }

    static let unread = Danger(title: "Coral can't read what this does", detail: "Check it yourself before it runs.")

    /// What to ask about before the SQL runs: something that loses data, or anything Coral doesn't fully follow. Nil
    /// only when every statement is of a kind it knows. A function a statement calls can still do anything.
    static func danger(_ sql: String) -> Danger? {
        // Blanks Postgres reads as letters, and scalars that don't show: the SQL isn't what it looks like.
        let odd = sql.unicodeScalars.contains {
            $0.value > 127 && ($0.properties.isWhitespace || $0.properties.isDefaultIgnorableCodePoint
                || [.format, .control, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory))
        }
        // With this off, a backslash changes where a string ends.
        guard !odd, !sql.lowercased().contains("standard_conforming_strings"), let all = statements(sql) else { return unread }
        var asks: Danger?
        for tokens in all {
            guard let found = danger(in: tokens) else { continue }
            if found != unread { return found }
            asks = asks ?? found
        }
        if let asks { return asks }
        // Made here and fired by the next statement: nothing about that one shows it.
        let makes: Set<String> = ["function", "procedure", "trigger", "rule", "operator", "aggregate", "cast", "extension"]
        if all.count > 1, all.contains(where: { $0.first?.text == "create" && $0.prefix(5).contains { $0.kind == .word && makes.contains($0.text) } }) {
            return unread
        }
        return nil
    }

    private static func danger(in tokens: [Token]) -> Danger? {
        let words = tokens.map { $0.kind == .word ? $0.text : "" }
        func symbol(_ k: Int) -> String { tokens.indices.contains(k) && tokens[k].kind == .symbol ? tokens[k].text : "" }
        for k in tokens.indices {
            // Strings side by side join, and the second reads by the first one's rules.
            if tokens[k].kind == .string, k + 1 < tokens.count, tokens[k + 1].kind == .string { return unread }
            // U&"…" spells a name in escapes.
            if words[k] == "u", symbol(k + 1) == "&" { return unread }
            // Another schema's function (cron.schedule): it can do anything.
            if k >= 2, symbol(k) == "(", symbol(k - 2) == ".", k >= 3, tokens[k - 1].kind != .symbol,
               words[k - 3] != "pg_catalog", ["select", "values", "with", "explain"].contains(words[0]) { return unread }
        }
        /// The name from `index`, after the words to skip: the last part of "schema.table".
        func name(_ index: Int, _ skipping: Set<String>) -> String {
            var k = index
            while k < tokens.count, skipping.contains(words[k]) { k += 1 }
            var last: String?
            while k < tokens.count, tokens[k].kind == .word || tokens[k].kind == .quoted {
                last = tokens[k].text
                guard symbol(k + 1) == "." else { break }
                k += 2
            }
            return last.map { String($0.prefix(60)) } ?? "a table"
        }
        /// Whether a word that changes rows is in it: anything but "for update" and "for no key update".
        func changes(allowing: Set<String> = []) -> Bool {
            words.indices.contains { k in
                let before = k > 0 ? words[k - 1] : ""
                switch words[k] {
                case "delete", "merge", "truncate", "insert": return !allowing.contains(words[k])
                case "update":
                    if before == "for" || (before == "key" && k > 1 && words[k - 2] == "no") { return false }
                    return !(before == "do" && allowing.contains("do update"))
                default: return false
                }
            }
        }
        switch words[0] {
        case "select", "values", "with", "explain":
            return changes() ? unread : nil
        case "insert":
            return changes(allowing: ["insert", "do update"]) || words.filter { $0 == "insert" }.count > 1 ? unread : nil
        case "delete":
            guard words.count > 1, words[1] == "from" else { return unread }
            guard !isFiltered(tokens, words) else { return inner(words) ? unread : nil }
            return Danger(title: "This deletes every row in \(name(2, ["only"]))", detail: "Its where is missing, or keeps no row out.")
        case "update":
            guard !isFiltered(tokens, words) else { return inner(words) ? unread : nil }
            return Danger(title: "This changes every row in \(name(1, ["only"]))", detail: "Its where is missing, or keeps no row out.")
        case "drop":
            let kind = words.count > 1 && !words[1].isEmpty ? words[1] : "object"
            return Danger(title: "This drops the \(kind) \(name(2, ["if", "exists", "view", "concurrently"]))", detail: "What is in it goes too.")
        case "truncate":
            return Danger(title: "This empties \(name(1, ["table", "only"]))", detail: "Every row goes.")
        case "alter":
            guard words.count > 1, ["table", "type", "index", "sequence", "view", "policy", "schema", "domain", "publication"].contains(words[1])
            else { return unread }
            for k in words.indices where words[k] == "drop" {
                let next = k + 1 < words.count ? words[k + 1] : ""
                if next == "constraint" { continue }
                // "alter [column] x drop not null": the column stays.
                let column = k >= 2 && (words[k - 2] == "alter" || words[k - 2] == "column")
                if column, k - 2 > 0, next == "default" || next == "not" || next == "identity" || next == "expression" { continue }
                return Danger(title: "This drops \(name(k + 1, ["column", "attribute", "if", "exists"])) from \(name(2, ["if", "exists", "only"]))",
                              detail: "What is in it goes too.")
            }
            if let k = words.firstIndex(of: "disable"), k + 1 < words.count, words[k + 1] == "row" {
                return Danger(title: "This turns row security off on \(name(2, ["if", "exists", "only"]))", detail: "Anyone who can reach the table sees every row.")
            }
            return nil
        case "create":
            // Nothing runs now, but for a query it is filled from.
            return words.prefix(4).contains("table") && words.contains("with") && changes(allowing: ["insert"]) && words.contains("as")
                && !words.contains("references") ? unread : nil
        case "grant", "revoke", "comment", "begin", "start", "commit", "end", "rollback", "savepoint", "release", "abort",
             "show", "set", "reset", "analyze", "refresh":
            return nil
        default:
            return unread
        }
    }

    /// A delete or update inside another: its own rows aren't followed.
    private static func inner(_ words: [String]) -> Bool {
        words.dropFirst().contains { ["delete", "update", "merge", "truncate", "insert"].contains($0) }
    }

    /// The statement's own `where`, outside brackets and before `returning`, and it isn't always true.
    private static func isFiltered(_ tokens: [Token], _ words: [String]) -> Bool {
        let end = words.indices.first { words[$0] == "returning" && tokens[$0].depth == 0 } ?? tokens.count
        guard let at = (1..<max(1, end)).first(where: { k in
            words[k] == "where" && tokens[k].depth == 0 && words[k - 1] != "as" && tokens[k - 1].text != "."
        }) else { return false }
        let clause = (at + 1)..<max(at + 1, end)
        let fixed: Set<String> = ["", "true", "false", "and", "or", "not", "is", "null", "in", "like", "ilike", "between"]
        guard clause.contains(where: { !fixed.contains(words[$0]) || tokens[$0].kind == .quoted }) else { return false }
        // "or true", "or 1 = 1".
        for k in clause where words[k] == "or" {
            var next = k + 1
            while next < end, tokens[next].text == "(" || words[next] == "not" { next += 1 }
            guard next < end else { return false }
            if words[next] == "true" || words[next] == "false" || tokens[next].kind == .string
                || (tokens[next].kind == .symbol && tokens[next].text.allSatisfy(\.isNumber)) { return false }
        }
        return true
    }

    // MARK: Columns

    /// The names the last statement's columns come back under, in order, when they can be told from the SQL: the
    /// `returning` or `select` list, a plain name each. The command gives the rows with no order of their own.
    static func columns(_ sql: String) -> [String]? {
        guard let tokens = statements(sql)?.last else { return nil }
        var list: ArraySlice<Token>
        if let at = tokens.lastIndex(where: { $0.depth == 0 && $0.kind == .word && $0.text == "returning" }) {
            list = tokens[(at + 1)...]
        } else if let at = tokens.firstIndex(where: { $0.depth == 0 && $0.kind == .word && $0.text == "select" }) {
            list = tokens[(at + 1)...]
            let ends: Set<String> = ["from", "where", "limit", "order", "union", "group", "intersect", "except"]
            if let end = list.firstIndex(where: { $0.depth == 0 && $0.kind == .word && ends.contains($0.text) }) {
                list = list[..<end]
            }
        } else {
            return nil
        }
        var names: [String] = []
        for item in list.split(whereSeparator: { $0.depth == 0 && $0.kind == .symbol && $0.text == "," }) {
            guard let last = item.last else { return nil }
            if last.kind == .word || last.kind == .quoted {
                names.append(last.text)
            } else if last.text == ")", item.first?.kind == .word, item.dropFirst().first?.text == "(" {
                // now() comes back as "now".
                names.append(item.first?.text ?? "")
            } else {
                return nil
            }
        }
        return names.isEmpty ? nil : names
    }

    static func statementCount(_ sql: String) -> Int { statements(sql)?.count ?? 1 }
}
