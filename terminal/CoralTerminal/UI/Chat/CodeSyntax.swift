import SwiftUI
import AppKit

/// Colors code by token: keywords, strings, comments, numbers, function names. A small tokenizer per language
/// family, not a parser: an unknown language or a block too long to color comes back in one color.
enum CodeSyntax {
    enum Role: Equatable, Sendable { case keyword, string, comment, number, function, plain }

    /// One colored span of the text. Plain text between tokens is not listed.
    struct Token: Equatable, Sendable { var range: Range<String.Index>; var role: Role }

    /// The languages that share the C-style tokenizer (`//` and `/* */` comments, braces), each with its own keywords.
    enum Lang: Equatable, Sendable { case swift, javascript, typescript, go, rust, java, kotlin, c, cpp, csharp }

    /// One tokenizer per family.
    enum Family: Equatable, Sendable {
        case sql, shell, python, ruby, json, yaml, toml, css, scss, markup
        case cLike(Lang)
    }

    /// Above this many UTF-8 bytes a block is not colored at all.
    nonisolated static let maxLength = 20_000

    // MARK: Palette (4.5:1 on the code block fill in both themes)

    nonisolated static let keywordColor = Color(nsColor: keywordNS)
    nonisolated static let stringColor = Color(nsColor: stringNS)
    nonisolated static let commentColor = Color(nsColor: commentNS)
    nonisolated static let numberColor = Color(nsColor: numberNS)
    nonisolated static let functionColor = Color(nsColor: functionNS)

    // The same five for AppKit text (a mod's editor, K13), resolved at each draw so they follow Light and Dark.
    nonisolated static let keywordNS = Theme.dynamicNS(light: (0x0550AE, 1), dark: (0x6CB6FF, 1))
    nonisolated static let stringNS = Theme.dynamicNS(light: (0x0A7B3E, 1), dark: (0x7EE787, 1))
    nonisolated static let commentNS = Theme.dynamicNS(light: (0x6E7781, 1), dark: (0x8B949E, 1))
    nonisolated static let numberNS = Theme.dynamicNS(light: (0x953800, 1), dark: (0xFFA657, 1))
    nonisolated static let functionNS = Theme.dynamicNS(light: (0x8250DF, 1), dark: (0xD2A8FF, 1))

    /// The AppKit color for a role, nil for `.plain`.
    nonisolated static func nsColor(for role: Role) -> NSColor? {
        switch role {
        case .keyword: keywordNS
        case .string: stringNS
        case .comment: commentNS
        case .number: numberNS
        case .function: functionNS
        case .plain: nil
        }
    }

    /// The color for a role, nil for `.plain` (the caller's base color).
    nonisolated static func color(for role: Role) -> Color? {
        switch role {
        case .keyword: keywordColor
        case .string: stringColor
        case .comment: commentColor
        case .number: numberColor
        case .function: functionColor
        case .plain: nil
        }
    }

    // MARK: API

    /// The language family for a fence word ("sql", "bash", "swift", "ts", "py"...), nil when unknown.
    nonisolated static func family(_ language: String?) -> Family? {
        guard var word = language?.lowercased() else { return nil }
        if let cut = word.firstIndex(where: { $0 == " " || $0 == "{" || $0 == "," || $0 == "\t" }) {
            word = String(word[..<cut])
        }
        switch word {
        case "sql", "pgsql", "postgres", "postgresql", "plpgsql": return .sql
        case "bash", "sh", "zsh", "shell", "console", "fish": return .shell
        case "swift": return .cLike(.swift)
        case "js", "javascript", "jsx", "mjs", "cjs": return .cLike(.javascript)
        case "ts", "typescript", "tsx": return .cLike(.typescript)
        case "json", "jsonc", "json5": return .json
        case "python", "py": return .python
        case "go", "golang": return .cLike(.go)
        case "rust", "rs": return .cLike(.rust)
        case "ruby", "rb": return .ruby
        case "java": return .cLike(.java)
        case "kotlin", "kt": return .cLike(.kotlin)
        case "c", "h": return .cLike(.c)
        case "cpp", "c++", "cc", "hpp": return .cLike(.cpp)
        case "cs", "csharp", "c#": return .cLike(.csharp)
        case "yaml", "yml": return .yaml
        case "toml": return .toml
        case "css": return .css
        case "scss": return .scss
        case "html", "xml", "svg", "htm": return .markup
        default: return nil
        }
    }

    /// Tokens in order, covering only colored spans (plain text between them is not listed). Linear time, never traps
    /// on unbalanced quotes or comments.
    nonisolated static func tokens(_ text: String, family: Family) -> [Token] {
        var lexer = Lexer(Array(text.utf8))
        switch family {
        case .sql: lexer.sql()
        case .shell: lexer.shell()
        case .python: lexer.hashLanguage(python: true)
        case .ruby: lexer.hashLanguage(python: false)
        case .json: lexer.json()
        case .yaml: lexer.config(yaml: true)
        case .toml: lexer.config(yaml: false)
        case .css: lexer.css(scss: false)
        case .scss: lexer.css(scss: true)
        case .markup: lexer.markup()
        case .cLike(let lang): lexer.cLike(lang)
        }
        // Spans are byte offsets in order; walk the UTF-8 view once to turn them into String indices.
        let utf8 = text.utf8
        var cursor = utf8.startIndex
        var offset = 0
        var result: [Token] = []
        result.reserveCapacity(lexer.spans.count)
        for span in lexer.spans {
            guard span.start >= offset, span.end > span.start, span.end <= lexer.n else { continue }
            let from = utf8.index(cursor, offsetBy: span.start - offset)
            let to = utf8.index(from, offsetBy: span.end - span.start)
            result.append(Token(range: from..<to, role: span.role))
            cursor = to
            offset = span.end
        }
        return result
    }

    /// The text as an AttributedString, each token in its role's color; `base` for the rest. Over 20_000 characters,
    /// or no family: the whole text in `base`.
    nonisolated static func highlighted(_ text: String, language: String?, base: Color,
                                        limit: Int = maxLength) -> AttributedString {
        guard text.utf8.count <= limit, let family = family(language) else {
            return piece(text, base)
        }
        let scalars = text.unicodeScalars
        var out = AttributedString()
        var cursor = text.startIndex
        for token in tokens(text, family: family) where token.range.lowerBound >= cursor {
            if cursor < token.range.lowerBound {
                out.append(piece(String(scalars[cursor..<token.range.lowerBound]), base))
            }
            out.append(piece(String(scalars[token.range]), color(for: token.role) ?? base))
            cursor = token.range.upperBound
        }
        if cursor < text.endIndex { out.append(piece(String(scalars[cursor...]), base)) }
        return out
    }

    private nonisolated static func piece(_ text: String, _ color: Color) -> AttributedString {
        var s = AttributedString(text)
        s.foregroundColor = color
        return s
    }
}

// MARK: - Keyword sets

private func words(_ list: String) -> Set<String> {
    Set(list.split(separator: " ").map(String.init))
}

private let sqlKeywords = words("""
select from where create table or replace function returns language stable security definer invoker set as and \
exists policy on for to using drop if insert into values update delete alter add column index primary key \
references not null default unique constraint grant revoke begin commit rollback join left right inner outer \
group by order limit offset having union all distinct case when then else end in is like ilike between with \
returning trigger view schema enable row level cascade declare do true false volatile immutable check foreign \
extension type temporary temp only unlogged materialized cross full natural \
bigserial serial text int integer bigint smallint numeric boolean bool uuid timestamptz timestamp jsonb json \
varchar char date time interval bytea real
""")

private let shellKeywords = words("if then else elif fi for while until do done case esac in function return export local readonly source alias unset")
/// Shell keywords after which a command comes next.
private let shellOpeners = words("if then else elif do while until")

private let pythonKeywords = words("""
False None True and as assert async await break class continue def del elif else except finally for from global \
if import in is lambda nonlocal not or pass raise return try while with yield
""")

private let rubyKeywords = words("""
BEGIN END alias and begin break case class def defined do else elsif end ensure false for if in module next nil \
not or redo rescue retry return self super then true undef unless until when while yield require require_relative \
include extend
""")

private func keywords(for lang: CodeSyntax.Lang) -> Set<String> {
    switch lang {
    case .swift: swiftKeywords
    case .javascript: javascriptKeywords
    case .typescript: typescriptKeywords
    case .go: goKeywords
    case .rust: rustKeywords
    case .java: javaKeywords
    case .kotlin: kotlinKeywords
    case .c: cKeywords
    case .cpp: cppKeywords
    case .csharp: csharpKeywords
    }
}

private let swiftKeywords = words("""
associatedtype async await actor as break case catch class continue default defer deinit do else enum extension \
fallthrough false fileprivate final for func guard if import in indirect init inout internal is let nil \
nonisolated open operator override private protocol public repeat rethrows return self Self static struct \
subscript super switch throw throws true try typealias var where while some any lazy weak unowned mutating \
nonmutating convenience required get set willSet didSet
""")

private let javascriptKeywords = words("""
async await break case catch class const continue debugger default delete do else export extends false finally \
for from function if import in instanceof let new null of return static super switch this throw true try typeof \
undefined var void while with yield as get set
""")

private let typescriptKeywords = javascriptKeywords.union(words("""
interface type enum implements private public protected readonly abstract declare namespace module keyof infer \
is unknown never any string number boolean symbol bigint object satisfies
"""))

private let goKeywords = words("""
break case chan const continue default defer else fallthrough for func go goto if import interface map package \
range return select struct switch type var true false nil iota string int int8 int16 int32 int64 uint uint8 \
uint16 uint32 uint64 bool byte rune error float32 float64 any
""")

private let rustKeywords = words("""
as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move \
mut pub ref return self Self static struct super trait true type unsafe use where while i8 i16 i32 i64 i128 \
isize u8 u16 u32 u64 u128 usize f32 f64 bool str char
""")

private let javaKeywords = words("""
abstract assert boolean break byte case catch char class const continue default do double else enum extends \
final finally float for goto if implements import instanceof int interface long native new null package private \
protected public return short static strictfp super switch synchronized this throw throws transient true false \
try void volatile while var record sealed permits yield
""")

private let kotlinKeywords = words("""
as break class continue do else false for fun if in interface is null object package return super this throw \
true try typealias val var when while by catch constructor finally import init abstract companion const data \
enum external final infix inline inner internal lateinit open operator out override private protected public \
sealed suspend vararg
""")

private let cKeywords = words("""
auto break case char const continue default do double else enum extern float for goto if inline int long \
register restrict return short signed sizeof static struct switch typedef union unsigned void volatile while \
NULL true false bool
""")

private let cppKeywords = cKeywords.union(words("""
catch class constexpr const_cast delete dynamic_cast explicit export friend mutable namespace new noexcept \
nullptr operator private protected public reinterpret_cast static_cast template this throw try typeid typename \
using virtual override final
"""))

private let csharpKeywords = words("""
abstract as base bool break byte case catch char checked class const continue decimal default delegate do \
double else enum event explicit extern false finally fixed float for foreach goto if implicit in int interface \
internal is lock long namespace new null object operator out override params private protected public readonly \
ref return sbyte sealed short sizeof stackalloc static string struct switch this throw true try typeof uint ulong \
unchecked unsafe ushort using virtual void volatile while var async await record init get set yield
""")

// MARK: - Bytes

/// ASCII bytes the tokenizers look for.
private enum K {
    static let nl = UInt8(ascii: "\n")
    static let cr = UInt8(ascii: "\r")
    static let sp = UInt8(ascii: " ")
    static let tab = UInt8(ascii: "\t")
    static let dq = UInt8(ascii: "\"")
    static let sq = UInt8(ascii: "'")
    static let bt = UInt8(ascii: "`")
    static let bs = UInt8(ascii: "\\")
    static let slash = UInt8(ascii: "/")
    static let star = UInt8(ascii: "*")
    static let hash = UInt8(ascii: "#")
    static let dollar = UInt8(ascii: "$")
    static let dash = UInt8(ascii: "-")
    static let plus = UInt8(ascii: "+")
    static let under = UInt8(ascii: "_")
    static let dot = UInt8(ascii: ".")
    static let lparen = UInt8(ascii: "(")
    static let rparen = UInt8(ascii: ")")
    static let lbrace = UInt8(ascii: "{")
    static let rbrace = UInt8(ascii: "}")
    static let lbrack = UInt8(ascii: "[")
    static let rbrack = UInt8(ascii: "]")
    static let colon = UInt8(ascii: ":")
    static let eq = UInt8(ascii: "=")
    static let semi = UInt8(ascii: ";")
    static let pipe = UInt8(ascii: "|")
    static let amp = UInt8(ascii: "&")
    static let lt = UInt8(ascii: "<")
    static let gt = UInt8(ascii: ">")
    static let bang = UInt8(ascii: "!")
    static let at = UInt8(ascii: "@")
    static let pct = UInt8(ascii: "%")
    static let comma = UInt8(ascii: ",")
    static let tilde = UInt8(ascii: "~")
    static let quest = UInt8(ascii: "?")
}

private func isDigit(_ c: UInt8) -> Bool { c >= 48 && c <= 57 }
private func isAlpha(_ c: UInt8) -> Bool { let l = c | 0x20; return l >= 97 && l <= 122 }
/// Bytes of 0x80 and up (UTF-8 pieces) count as letters, so a name is never cut inside a character.
private func isIdentStart(_ c: UInt8) -> Bool { isAlpha(c) || c == K.under || c >= 0x80 }
private func isIdentChar(_ c: UInt8) -> Bool { isIdentStart(c) || isDigit(c) }
private func isBlank(_ c: UInt8) -> Bool { c == K.sp || c == K.tab || c == K.cr }

// MARK: - Lexer

/// Scans UTF-8 bytes once, left to right, and records colored spans as byte offsets. Every span ends at an ASCII
/// byte or the end of the text, so none cuts a character in half.
private struct Lexer {
    typealias Role = CodeSyntax.Role
    struct Span { var start: Int; var end: Int; var role: Role }

    let b: [UInt8]
    let n: Int
    var spans: [Span] = []
    /// Set once a search for a closing double (0) or single (1) quote reached the end of the text, so later
    /// unclosed quotes do not search again (keeps the scan linear).
    var noClose = [false, false]

    init(_ bytes: [UInt8]) {
        b = bytes
        n = bytes.count
    }

    mutating func emit(_ start: Int, _ end: Int, _ role: Role) {
        if end > start { spans.append(Span(start: start, end: end, role: role)) }
    }

    /// The byte at `i`, or 0 outside the text.
    func at(_ i: Int) -> UInt8 { i >= 0 && i < n ? b[i] : 0 }

    func lineEnd(_ i: Int) -> Int {
        var j = i
        while j < n && b[j] != K.nl { j += 1 }
        return j
    }

    func word(_ start: Int, _ end: Int) -> String { String(decoding: b[start..<end], as: UTF8.self) }

    /// End (exclusive) of a quoted string starting at `i`. A backslash skips the next byte. Unclosed: to the end of
    /// the line, or to the end of the text when `multiline`.
    func quoted(_ i: Int, _ q: UInt8, multiline: Bool = false) -> Int {
        var j = i + 1
        while j < n {
            let c = b[j]
            if c == K.bs {
                if !multiline && at(j + 1) == K.nl { return j + 1 }
                j += 2
                continue
            }
            if c == q { return j + 1 }
            if c == K.nl && !multiline { return j }
            j += 1
        }
        return n
    }

    /// End of a triple-quoted string starting at `i`; unclosed runs to the end of the text.
    func triple(_ i: Int, _ q: UInt8) -> Int {
        var j = i + 3
        while j < n {
            if b[j] == K.bs { j += 2; continue }
            if b[j] == q && at(j + 1) == q && at(j + 2) == q { return j + 3 }
            j += 1
        }
        return n
    }

    /// A string that may span lines when it is closed; when it is not, it ends at the end of its line.
    mutating func looseString(_ i: Int, _ q: UInt8, escapes: Bool) -> Int {
        let which = q == K.dq ? 0 : 1
        if !noClose[which] {
            var j = i + 1
            while j < n {
                let d = b[j]
                if escapes && d == K.bs { j += 2; continue }
                if d == q { return j + 1 }
                j += 1
            }
            noClose[which] = true
        }
        return lineEnd(i)
    }

    /// End of a `/* */` comment starting at `i`; unclosed runs to the end of the text.
    func blockComment(_ i: Int) -> Int {
        var j = i + 2
        while j < n {
            if b[j] == K.star && at(j + 1) == K.slash { return j + 2 }
            j += 1
        }
        return n
    }

    /// End of a number starting at `i`: decimal, hex, floats, underscores, exponent, and optionally a type suffix.
    func numberEnd(_ i: Int, suffix: Bool) -> Int {
        var j = i
        if b[j] == UInt8(ascii: "0"), j + 1 < n, [UInt8(ascii: "x"), UInt8(ascii: "b"), UInt8(ascii: "o")].contains(b[j + 1] | 0x20) {
            j += 2
            while j < n && (isIdentChar(b[j]) && b[j] < 0x80) { j += 1 }
            return j
        }
        while j < n && (isDigit(b[j]) || b[j] == K.under) { j += 1 }
        if j + 1 < n && b[j] == K.dot && isDigit(b[j + 1]) {
            j += 1
            while j < n && (isDigit(b[j]) || b[j] == K.under) { j += 1 }
        }
        if j < n && (b[j] | 0x20) == UInt8(ascii: "e") {
            var k = j + 1
            if k < n && (b[k] == K.plus || b[k] == K.dash) { k += 1 }
            if k < n && isDigit(b[k]) {
                j = k
                while j < n && isDigit(b[j]) { j += 1 }
            }
        }
        if suffix { while j < n && isIdentChar(b[j]) && b[j] < 0x80 { j += 1 } }
        return j
    }

    /// True when the text before `i` on its line is only spaces.
    func onlyIndentBefore(_ i: Int) -> Bool {
        var k = i - 1
        while k >= 0 && (b[k] == K.sp || b[k] == K.tab) { k -= 1 }
        return k < 0 || b[k] == K.nl
    }

    // MARK: SQL

    /// Keywords (any case), 'strings' with '' escapes, -- and /* */ comments, numbers, name( calls. Dollar-quoted
    /// bodies hold code: the `$tag$` markers are keywords and the body is tokenized like the rest.
    mutating func sql() {
        var i = 0
        while i < n {
            let c = b[i]
            if c == K.dash && at(i + 1) == K.dash {
                let e = lineEnd(i); emit(i, e, .comment); i = e; continue
            }
            if c == K.slash && at(i + 1) == K.star {
                let e = blockComment(i); emit(i, e, .comment); i = e; continue
            }
            if c == K.sq {
                var j = i + 1
                var end = n
                while j < n {
                    if b[j] == K.sq {
                        if at(j + 1) == K.sq { j += 2; continue }
                        end = j + 1
                        break
                    }
                    j += 1
                }
                emit(i, end, .string); i = end; continue
            }
            if c == K.dq {
                // "Quoted identifiers" stay plain.
                var j = i + 1
                while j < n && b[j] != K.nl {
                    if b[j] == K.dq {
                        if at(j + 1) == K.dq { j += 2; continue }
                        j += 1
                        break
                    }
                    j += 1
                }
                i = max(j, i + 1); continue
            }
            if c == K.dollar {
                var j = i + 1
                if isAlpha(at(j)) || at(j) == K.under {
                    while j < n && b[j] < 0x80 && isIdentChar(b[j]) { j += 1 }
                }
                if at(j) == K.dollar {
                    emit(i, j + 1, .keyword); i = j + 1; continue
                }
                // $1 parameters stay plain.
                i += 1
                while i < n && isDigit(b[i]) { i += 1 }
                continue
            }
            if isDigit(c) {
                let e = numberEnd(i, suffix: false); emit(i, e, .number); i = e; continue
            }
            if isIdentStart(c) {
                var j = i + 1
                while j < n && isIdentChar(b[j]) { j += 1 }
                if sqlKeywords.contains(word(i, j).lowercased()) {
                    emit(i, j, .keyword)
                } else if at(j) == K.lparen {
                    emit(i, j, .function)
                }
                i = j; continue
            }
            i += 1
        }
    }

    // MARK: Shell

    /// Comments at the start of a word, 'strings' and "strings", keywords, the first word of each command as a
    /// function, and `$VAR` / `${VAR}` in the number color (shell has no better role for them). Flags stay plain.
    mutating func shell() {
        var i = 0
        var cmd = true            // the next word is where a command goes
        var defName = false       // the word after `function`
        var assignPending = false // `FOO="x"`: the string belongs to the assignment, a command still follows
        while i < n {
            let c = b[i]
            if isBlank(c) { i += 1; continue }
            if c == K.nl { cmd = true; assignPending = false; i += 1; continue }
            if c == K.hash {
                let e = lineEnd(i); emit(i, e, .comment); i = e; continue
            }
            if c == K.sq || c == K.dq {
                let e = looseString(i, c, escapes: c == K.dq)
                emit(i, e, .string)
                i = e
                if assignPending { assignPending = false } else { cmd = false }
                continue
            }
            if c == K.dollar {
                let nx = at(i + 1)
                var e = i + 1
                var colored = true
                if nx == K.lbrace {
                    var j = i + 2
                    while j < n && b[j] != K.rbrace && b[j] != K.nl { j += 1 }
                    e = b[min(j, n - 1)] == K.rbrace ? j + 1 : j
                } else if nx == K.lparen {
                    i += 2; cmd = true; assignPending = false; continue
                } else if isIdentStart(nx) {
                    e = i + 2
                    while e < n && isIdentChar(b[e]) { e += 1 }
                } else if isDigit(nx) || nx == K.quest || nx == K.hash || nx == K.at || nx == K.star
                            || nx == K.bang || nx == K.dollar || nx == K.dash {
                    e = i + 2
                } else {
                    colored = false
                    if (nx == K.sp || nx == K.tab) && cmd { i += 1; continue } // a `$ ` prompt
                }
                if colored { emit(i, e, .number) }
                i = max(e, i + 1)
                if assignPending { assignPending = false } else { cmd = false }
                continue
            }
            if c == K.pipe || c == K.semi || c == K.lparen || c == K.bt {
                cmd = true; assignPending = false; i += 1; continue
            }
            if c == K.amp {
                // `2>&1` and `&>` are redirects, not command separators.
                if i > 0 && (b[i - 1] == K.gt || b[i - 1] == K.lt) || at(i + 1) == K.gt {
                    i += 1
                } else {
                    cmd = true; assignPending = false; i += 1
                }
                continue
            }
            if c == K.rparen { cmd = false; i += 1; continue }
            if c == K.lt || c == K.gt { i += 1; continue }

            // A word, up to a space or an operator. A backslash keeps the next byte in the word.
            let s = i
            var j = i
            while j < n {
                let d = b[j]
                if d == K.bs { j += 2; continue }
                if isBlank(d) || d == K.nl || d == K.sq || d == K.dq || d == K.dollar || d == K.pipe || d == K.amp
                    || d == K.semi || d == K.lparen || d == K.rparen || d == K.lt || d == K.gt || d == K.bt { break }
                j += 1
            }
            j = min(j, n)
            if j <= s { i += 1; continue }
            let text = word(s, j)
            i = j
            assignPending = false
            if defName {
                emit(s, j, .function); defName = false; cmd = false; continue
            }
            if cmd {
                if text == "{" || text == "!" { continue }
                if shellKeywords.contains(text) {
                    emit(s, j, .keyword)
                    if text == "function" { defName = true }
                    cmd = shellOpeners.contains(text)
                    continue
                }
                if isAssignment(s, j) {
                    let nx = at(j)
                    assignPending = nx == K.sq || nx == K.dq || nx == K.dollar
                    continue
                }
                let first = b[s]
                if isAlpha(first) || first == K.under || first == K.dot || first == K.slash || first == K.tilde {
                    emit(s, j, .function)
                }
                cmd = false
            } else if text == "in" {
                emit(s, j, .keyword)
            }
        }
    }

    /// True for `NAME=...` words.
    func isAssignment(_ s: Int, _ e: Int) -> Bool {
        guard s < e, isAlpha(b[s]) || b[s] == K.under else { return false }
        var k = s + 1
        while k < e && isIdentChar(b[k]) && b[k] < 0x80 { k += 1 }
        return k < e && b[k] == K.eq
    }

    // MARK: C-like

    /// `//` and `/* */` comments, strings (templates in JS and TS, triple quotes in Swift and friends), numbers,
    /// keywords, name( calls, and the name after `func` or `fn`.
    mutating func cLike(_ lang: CodeSyntax.Lang) {
        let kw = keywords(for: lang)
        let isScript = lang == .javascript || lang == .typescript
        let defWords: Set<String> = ["func", "fn", "function", "fun"]
        let tripleQuotes = lang == .swift || lang == .kotlin || lang == .java || lang == .csharp
        let backticks = isScript || lang == .go
        let directives = lang == .c || lang == .cpp || lang == .csharp
        var afterDef = false
        var i = 0
        while i < n {
            let c = b[i]
            if c == K.slash && at(i + 1) == K.slash {
                let e = lineEnd(i); emit(i, e, .comment); i = e; continue
            }
            if c == K.slash && at(i + 1) == K.star {
                let e = blockComment(i); emit(i, e, .comment); i = e; afterDef = false; continue
            }
            if c == K.dq {
                let e = tripleQuotes && at(i + 1) == K.dq && at(i + 2) == K.dq ? triple(i, K.dq) : quoted(i, K.dq)
                emit(i, e, .string); i = e; afterDef = false; continue
            }
            if c == K.sq {
                if lang == .rust && isIdentStart(at(i + 1)) && at(i + 2) != K.sq {
                    i += 1; continue // a lifetime such as 'a, not a character
                }
                let e = quoted(i, K.sq)
                emit(i, e, .string); i = e; afterDef = false; continue
            }
            if c == K.bt && backticks {
                let e = quoted(i, K.bt, multiline: true)
                emit(i, e, .string); i = e; afterDef = false; continue
            }
            if c == K.hash && directives && onlyIndentBefore(i) {
                var j = i + 1
                while j < n && isAlpha(b[j]) { j += 1 }
                emit(i, j, .keyword); i = max(j, i + 1); continue
            }
            if isDigit(c) {
                let e = numberEnd(i, suffix: true)
                emit(i, e, .number); i = e; afterDef = false; continue
            }
            if isIdentStart(c) || (isScript && c == K.dollar) {
                var j = i + 1
                while j < n && (isIdentChar(b[j]) || (isScript && b[j] == K.dollar)) { j += 1 }
                let text = word(i, j)
                let member = i > 0 && b[i - 1] == K.dot
                var isKeyword = false
                if kw.contains(text) && !member {
                    emit(i, j, .keyword); isKeyword = true
                } else if afterDef && !member {
                    emit(i, j, .function)
                } else if at(j) == K.lparen || (lang == .rust && at(j) == K.bang && at(j + 1) == K.lparen) {
                    emit(i, j, .function)
                }
                afterDef = isKeyword && defWords.contains(text)
                i = j; continue
            }
            if !isBlank(c) && c != K.nl { afterDef = false }
            i += 1
        }
    }

    // MARK: Python and Ruby

    /// `#` comments, strings (triple quotes in Python), keywords, name( calls, and the name after `def` or `class`.
    mutating func hashLanguage(python: Bool) {
        let kw = python ? pythonKeywords : rubyKeywords
        let defWords: Set<String> = python ? ["def", "class"] : ["def", "class", "module"]
        var afterDef = false
        var i = 0
        while i < n {
            let c = b[i]
            if c == K.hash {
                let e = lineEnd(i); emit(i, e, .comment); i = e; continue
            }
            if c == K.dq || c == K.sq {
                let e: Int
                if python {
                    e = at(i + 1) == c && at(i + 2) == c ? triple(i, c) : quoted(i, c)
                } else {
                    e = looseString(i, c, escapes: true)
                }
                emit(i, e, .string); i = e; afterDef = false; continue
            }
            if isDigit(c) {
                let e = numberEnd(i, suffix: true)
                emit(i, e, .number); i = e; afterDef = false; continue
            }
            if isIdentStart(c) {
                var j = i + 1
                while j < n && isIdentChar(b[j]) { j += 1 }
                if !python && (at(j) == K.quest || at(j) == K.bang) && at(j + 1) != K.eq { j += 1 }
                let text = word(i, j)
                let member = i > 0 && b[i - 1] == K.dot
                var isKeyword = false
                if kw.contains(text) && !member {
                    emit(i, j, .keyword); isKeyword = true
                } else if afterDef {
                    emit(i, j, .function)
                } else if at(j) == K.lparen {
                    emit(i, j, .function)
                }
                afterDef = isKeyword && defWords.contains(text)
                i = j; continue
            }
            if !isBlank(c) && c != K.nl { afterDef = false }
            i += 1
        }
    }

    // MARK: JSON

    /// Keys (strings followed by `:`) as keywords, other strings, numbers, true/false/null as keywords, and `//`
    /// comments for JSON with comments.
    mutating func json() {
        var i = 0
        while i < n {
            let c = b[i]
            if c == K.slash && at(i + 1) == K.slash {
                let e = lineEnd(i); emit(i, e, .comment); i = e; continue
            }
            if c == K.slash && at(i + 1) == K.star {
                let e = blockComment(i); emit(i, e, .comment); i = e; continue
            }
            if c == K.dq {
                let e = quoted(i, K.dq)
                var k = e
                while k < n && (isBlank(b[k]) || b[k] == K.nl) { k += 1 }
                let closed = e - i >= 2 && b[e - 1] == K.dq
                emit(i, e, closed && at(k) == K.colon ? .keyword : .string)
                i = e; continue
            }
            if isDigit(c) || (c == K.dash && isDigit(at(i + 1))) {
                let e = numberEnd(c == K.dash ? i + 1 : i, suffix: false)
                emit(i, e, .number); i = e; continue
            }
            if isIdentStart(c) {
                var j = i + 1
                while j < n && isIdentChar(b[j]) { j += 1 }
                let text = word(i, j)
                if text == "true" || text == "false" || text == "null" { emit(i, j, .keyword) }
                i = j; continue
            }
            i += 1
        }
    }

    // MARK: YAML and TOML

    /// `#` comments, keys before `:` (YAML) or `=` (TOML) and `[table]` headers as keywords, quoted strings,
    /// numbers, true/false/null.
    mutating func config(yaml: Bool) {
        var i = 0
        while i < n {
            var le = lineEnd(i)
            while i < le && (b[i] == K.sp || b[i] == K.tab) { i += 1 }
            if i >= le { i = le + 1; continue }
            let indent = i
            var p = i
            if yaml {
                while p < le && b[p] == K.dash && (p + 1 == le || b[p + 1] == K.sp) {
                    p = min(p + 2, le)
                    while p < le && b[p] == K.sp { p += 1 }
                }
            }
            if p < le {
                if !yaml && b[p] == K.lbrack {
                    var r = p
                    while r < le && b[r] == K.lbrack { r += 1 }
                    while r < le && b[r] != K.rbrack { r += 1 }
                    while r < le && b[r] == K.rbrack { r += 1 }
                    emit(p, r, .keyword)
                    p = r
                } else if let key = findKey(p, le, yaml: yaml) {
                    emit(p, key.end, .keyword)
                    p = key.valueStart
                }
            }
            var q = p
            while q < le {
                let c = b[q]
                if c == K.hash && (q == indent || b[q - 1] == K.sp || b[q - 1] == K.tab) {
                    emit(q, le, .comment); q = le; break
                }
                if c == K.dq || c == K.sq {
                    var e: Int
                    if !yaml && at(q + 1) == c && at(q + 2) == c {
                        e = triple(q, c)
                    } else {
                        e = lineString(q, le, yamlSingleEscape: yaml)
                    }
                    emit(q, e, .string)
                    if e > le { le = lineEnd(e) }
                    e = min(e, n)
                    q = e
                    continue
                }
                if isAlpha(c) || isDigit(c) || c == K.dash || c == K.plus || c == K.dot || c == K.tilde {
                    var e = q
                    while e < le && isWordByte(b[e]) { e += 1 }
                    if e == q { q += 1; continue }
                    if isNumberWord(q, e) {
                        emit(q, e, .number)
                    } else if isConfigKeyword(q, e, yaml: yaml) {
                        emit(q, e, .keyword)
                    }
                    q = e
                    continue
                }
                q += 1
            }
            i = max(le, q) + 1
        }
    }

    /// End (exclusive) of a one-line quoted string starting at `q`, never past `le`.
    func lineString(_ q: Int, _ le: Int, yamlSingleEscape: Bool) -> Int {
        let c = b[q]
        var e = q + 1
        while e < le {
            let d = b[e]
            if c == K.dq && d == K.bs { e += 2; continue }
            if d == c {
                if c == K.sq && yamlSingleEscape && e + 1 < le && b[e + 1] == K.sq { e += 2; continue }
                return e + 1
            }
            e += 1
        }
        return le
    }

    /// The key at the start of a YAML or TOML line: where it ends and where the value starts.
    func findKey(_ p: Int, _ le: Int, yaml: Bool) -> (end: Int, valueStart: Int)? {
        let c = b[p]
        if c == K.hash { return nil }
        if c == K.dq || c == K.sq {
            let e = lineString(p, le, yamlSingleEscape: yaml)
            guard e > p + 1, b[e - 1] == c else { return nil }
            var k = e
            while k < le && (b[k] == K.sp || b[k] == K.tab) { k += 1 }
            guard k < le else { return nil }
            if yaml {
                if b[k] == K.colon && (k + 1 == le || isBlank(b[k + 1])) { return (e, k + 1) }
            } else if b[k] == K.eq {
                return (e, k + 1)
            }
            return nil
        }
        if yaml && (c == K.lbrace || c == K.lbrack) { return nil }
        var j = p
        while j < le {
            let d = b[j]
            if yaml {
                if d == K.colon && (j + 1 == le || isBlank(b[j + 1])) {
                    guard j > p else { return nil }
                    return (trimmedEnd(p, j), j + 1)
                }
                if d == K.hash && j > p && isBlank(b[j - 1]) { return nil }
            } else if d == K.eq {
                guard j > p else { return nil }
                return (trimmedEnd(p, j), j + 1)
            }
            if d == K.dq || d == K.sq { return nil }
            j += 1
        }
        return nil
    }

    func trimmedEnd(_ start: Int, _ end: Int) -> Int {
        var e = end
        while e > start && (b[e - 1] == K.sp || b[e - 1] == K.tab) { e -= 1 }
        return e
    }

    func isWordByte(_ c: UInt8) -> Bool {
        (isAlpha(c) && c < 0x80) || isDigit(c) || c == K.under || c == K.dot || c == K.dash || c == K.plus
            || c == K.colon || c == K.slash || c == K.at || c == K.pct || c == K.tilde
    }

    /// True when `s..<e` is a whole number: sign, digits with underscores, fraction, exponent, or 0x/0o/0b.
    func isNumberWord(_ s: Int, _ e: Int) -> Bool {
        var k = s
        if b[k] == K.plus || b[k] == K.dash { k += 1 }
        guard k < e else { return false }
        if b[k] == UInt8(ascii: "0"), k + 1 < e,
           [UInt8(ascii: "x"), UInt8(ascii: "o"), UInt8(ascii: "b")].contains(b[k + 1] | 0x20) {
            return k + 2 < e && (k + 2..<e).allSatisfy { isIdentChar(b[$0]) && b[$0] < 0x80 }
        }
        var digits = 0
        while k < e && (isDigit(b[k]) || b[k] == K.under) { k += 1; digits += 1 }
        guard digits > 0 else { return false }
        if k < e && b[k] == K.dot {
            k += 1
            while k < e && (isDigit(b[k]) || b[k] == K.under) { k += 1 }
        }
        if k < e && (b[k] | 0x20) == UInt8(ascii: "e") {
            k += 1
            if k < e && (b[k] == K.plus || b[k] == K.dash) { k += 1 }
            let before = k
            while k < e && isDigit(b[k]) { k += 1 }
            if k == before { return false }
        }
        return k == e
    }

    func isConfigKeyword(_ s: Int, _ e: Int, yaml: Bool) -> Bool {
        let text = word(s, e)
        switch text {
        case "true", "false", "null", "~": return true
        case "True", "False", "Null", "TRUE", "FALSE", "NULL", "yes", "no", "on", "off", "Yes", "No", "On", "Off":
            return yaml
        default: return false
        }
    }

    // MARK: CSS

    /// Comments, strings, properties before `:` as keywords, `@rules`, hex colors and numbers with units, name( calls.
    /// SCSS also has `//` comments.
    mutating func css(scss: Bool) {
        var depth = 0
        var i = 0
        func isNameStart(_ c: UInt8) -> Bool { isAlpha(c) || c == K.under || c >= 0x80 }
        func isNameByte(_ c: UInt8) -> Bool { isNameStart(c) || isDigit(c) || c == K.dash }
        while i < n {
            let c = b[i]
            if c == K.slash && at(i + 1) == K.star {
                let e = blockComment(i); emit(i, e, .comment); i = e; continue
            }
            if scss && c == K.slash && at(i + 1) == K.slash && (i == 0 || b[i - 1] != K.colon) {
                let e = lineEnd(i); emit(i, e, .comment); i = e; continue
            }
            if c == K.dq || c == K.sq {
                let e = quoted(i, c); emit(i, e, .string); i = e; continue
            }
            if c == K.lbrace { depth += 1; i += 1; continue }
            if c == K.rbrace { depth = max(0, depth - 1); i += 1; continue }
            if c == K.at && isAlpha(at(i + 1)) {
                var j = i + 1
                while j < n && isNameByte(b[j]) { j += 1 }
                emit(i, j, .keyword); i = j; continue
            }
            if c == K.hash && depth > 0 && isNameByte(at(i + 1)) {
                var j = i + 1
                while j < n && isNameByte(b[j]) { j += 1 }
                emit(i, j, .number); i = j; continue
            }
            let signedNumber = (c == K.dash || c == K.plus)
                && (isDigit(at(i + 1)) || (at(i + 1) == K.dot && isDigit(at(i + 2))))
            if isDigit(c) || (c == K.dot && isDigit(at(i + 1))) || signedNumber {
                var j = i
                if c == K.dash || c == K.plus { j += 1 }
                if b[j] == K.dot {
                    j += 1
                    while j < n && isDigit(b[j]) { j += 1 }
                } else {
                    j = numberEnd(j, suffix: false)
                }
                while j < n && ((isAlpha(b[j]) && b[j] < 0x80) || b[j] == K.pct) { j += 1 }
                emit(i, j, .number); i = j; continue
            }
            if isNameStart(c) || (c == K.dash && (isNameStart(at(i + 1)) || at(i + 1) == K.dash)) {
                var j = i + 1
                while j < n && isNameByte(b[j]) { j += 1 }
                var k = j
                while k < n && (b[k] == K.sp || b[k] == K.tab) { k += 1 }
                if depth > 0 && at(k) == K.colon && isDeclaration(after: k) {
                    emit(i, j, .keyword)
                } else if at(j) == K.lparen {
                    emit(i, j, .function)
                }
                i = j; continue
            }
            i += 1
        }
    }

    /// True when the colon at `colon` starts a declaration (`;`, `}` or the line end comes before any `{`).
    func isDeclaration(after colon: Int) -> Bool {
        var j = colon + 1
        while j < n {
            let d = b[j]
            if d == K.lbrace { return false }
            if d == K.semi || d == K.rbrace || d == K.nl { return true }
            j += 1
        }
        return true
    }

    // MARK: HTML and XML

    /// Tag names as keywords, quoted attribute values as strings, `<!-- -->` comments. Everything else stays plain.
    mutating func markup() {
        var inTag = false
        var i = 0
        while i < n {
            let c = b[i]
            if !inTag {
                if c == K.lt {
                    if at(i + 1) == K.bang && at(i + 2) == K.dash && at(i + 3) == K.dash {
                        var j = i + 4
                        var e = n
                        while j + 2 < n {
                            if b[j] == K.dash && b[j + 1] == K.dash && b[j + 2] == K.gt { e = j + 3; break }
                            j += 1
                        }
                        emit(i, e, .comment); i = e; continue
                    }
                    let nx = at(i + 1)
                    if isAlpha(nx) || nx == K.slash || nx == K.bang || nx == K.quest {
                        inTag = true
                        var j = i + 1
                        if !isAlpha(nx) { j += 1 }
                        let s = j
                        while j < n && ((isIdentChar(b[j]) && b[j] < 0x80) || b[j] == K.dash || b[j] == K.colon || b[j] == K.dot) { j += 1 }
                        emit(s, j, .keyword)
                        i = max(j, i + 1); continue
                    }
                }
                i += 1; continue
            }
            if c == K.gt { inTag = false; i += 1; continue }
            if c == K.dq || c == K.sq {
                let e = looseString(i, c, escapes: false)
                emit(i, e, .string); i = e; continue
            }
            i += 1
        }
    }
}
