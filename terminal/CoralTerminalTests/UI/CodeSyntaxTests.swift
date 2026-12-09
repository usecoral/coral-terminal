import XCTest
import SwiftUI
@testable import CoralTerminal

/// Syntax colors for code blocks in Chat: which words, strings and comments get a color per language family.
final class CodeSyntaxTests: XCTestCase {
    typealias Pair = (text: String, role: CodeSyntax.Role)

    private func pairs(_ text: String, _ family: CodeSyntax.Family) -> [Pair] {
        CodeSyntax.tokens(text, family: family).map { (String(text[$0.range]), $0.role) }
    }

    private func has(_ list: [Pair], _ text: String, _ role: CodeSyntax.Role,
                     file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(list.contains { $0.text == text && $0.role == role },
                      "expected \(text) as \(role) in \(list.map { "\($0.text):\($0.role)" })", file: file, line: line)
    }

    private func hasNot(_ list: [Pair], _ text: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(list.contains { $0.text == text }, "did not expect \(text) in \(list.map { $0.text })",
                       file: file, line: line)
    }

    private let supabase = """
    -- Agent access (A3)
    create or replace function public.is_workspace_member(ws uuid) returns boolean
      language sql stable security definer set search_path = ''
    as $$
      select coalesce((select auth.jwt()) ->> 'client_id', '') = ''
        and exists (
          select 1 from public.workspace_member m
          where m.workspace_id = ws and m.user_id = (select auth.uid())
        )
    $$;
    """

    // MARK: family

    func testFenceWordsMapToFamilies() {
        XCTAssertEqual(CodeSyntax.family("SQL"), .sql)
        XCTAssertEqual(CodeSyntax.family("plpgsql"), .sql)
        XCTAssertEqual(CodeSyntax.family("zsh"), .shell)
        XCTAssertEqual(CodeSyntax.family("console"), .shell)
        XCTAssertEqual(CodeSyntax.family("ts"), .cLike(.typescript))
        XCTAssertEqual(CodeSyntax.family("tsx"), .cLike(.typescript))
        XCTAssertEqual(CodeSyntax.family("c++"), .cLike(.cpp))
        XCTAssertEqual(CodeSyntax.family("kt"), .cLike(.kotlin))
        XCTAssertEqual(CodeSyntax.family("py"), .python)
        XCTAssertEqual(CodeSyntax.family("yml"), .yaml)
        XCTAssertEqual(CodeSyntax.family("html"), .markup)
        XCTAssertEqual(CodeSyntax.family("ts title=a.ts"), .cLike(.typescript))
    }

    func testUnknownAndDiffHaveNoFamily() {
        XCTAssertNil(CodeSyntax.family(nil))
        XCTAssertNil(CodeSyntax.family(""))
        XCTAssertNil(CodeSyntax.family("diff"))
        XCTAssertNil(CodeSyntax.family("klingon"))
    }

    // MARK: SQL

    func testSupabaseSampleKeywords() {
        let list = pairs(supabase, .sql)
        for word in ["create", "or", "replace", "function", "returns", "language", "stable", "security", "definer",
                     "set", "as", "select", "and", "exists", "from", "where"] {
            has(list, word, .keyword)
        }
    }

    func testSupabaseSampleStringsCommentsFunctions() {
        let list = pairs(supabase, .sql)
        has(list, "'client_id'", .string)
        XCTAssertEqual(list.filter { $0.text == "''" && $0.role == .string }.count, 3, "'', '' and the last ''")
        has(list, "-- Agent access (A3)", .comment)
        has(list, "coalesce", .function)
        has(list, "is_workspace_member", .function)
        has(list, "jwt", .function)
        hasNot(list, "Agent")
        hasNot(list, "search_path")
    }

    func testDollarQuotedBodyIsTokenized() {
        let list = pairs(supabase, .sql)
        XCTAssertEqual(list.filter { $0.text == "$$" }.map { $0.role }, [.keyword, .keyword])
        let selects = list.filter { $0.text == "select" }
        XCTAssertEqual(selects.count, 4)
        XCTAssertTrue(selects.allSatisfy { $0.role == .keyword })
        has(list, "1", .number)
    }

    func testTaggedDollarQuoteAndEscapedQuote() {
        let list = pairs("do $fn$ select 'it''s' $fn$;", .sql)
        XCTAssertEqual(list.filter { $0.text == "$fn$" }.count, 2)
        has(list, "'it''s'", .string)
        has(list, "select", .keyword)
    }

    func testSQLKeywordsAreCaseInsensitiveAndQuotedIdentifiersStayPlain() {
        let list = pairs("SELECT \"select\" FROM t", .sql)
        has(list, "SELECT", .keyword)
        has(list, "FROM", .keyword)
        hasNot(list, "\"select\"")
    }

    // MARK: Shell

    func testShellCommandFlagAndComment() {
        let list = pairs("npm run bench -- --save # save it", .shell)
        has(list, "npm", .function)
        has(list, "# save it", .comment)
        hasNot(list, "--save")
        hasNot(list, "run")
    }

    func testShellHashInsideWordsAndVariables() {
        let quoted = pairs("echo \"a#b\" 'x'", .shell)
        has(quoted, "\"a#b\"", .string)
        has(quoted, "'x'", .string)
        XCTAssertFalse(quoted.contains { $0.role == .comment })
        XCTAssertFalse(pairs("echo a#b", .shell).contains { $0.role == .comment })
        XCTAssertFalse(pairs("echo $# done", .shell).contains { $0.role == .comment })
    }

    func testShellCommandsAfterOperatorsAndKeywords() {
        let list = pairs("if test -f a && grep x b | wc -l; then echo ok; fi", .shell)
        has(list, "if", .keyword)
        has(list, "then", .keyword)
        has(list, "fi", .keyword)
        has(list, "test", .function)
        has(list, "grep", .function)
        has(list, "wc", .function)
        has(list, "echo", .function)
        hasNot(list, "-f")
        hasNot(list, "ok")
    }

    func testShellPromptAssignmentAndSubstitution() {
        let list = pairs("$ FOO=\"x y\" make all $(date)", .shell)
        has(list, "make", .function)
        has(list, "date", .function)
        has(list, "\"x y\"", .string)
        hasNot(list, "all")
    }

    // MARK: C-like

    func testSwiftCommentStringNumberKeywordCall() {
        let text = "let count = 42 // total\nprint(\"say \\\"hi\\\"\")"
        let list = pairs(text, .cLike(.swift))
        has(list, "let", .keyword)
        has(list, "42", .number)
        has(list, "// total", .comment)
        has(list, "print", .function)
        has(list, "\"say \\\"hi\\\"\"", .string)
        hasNot(list, "count")
    }

    func testTypeScriptTemplateAndNumbers() {
        let text = "const n = 0xFF_ff + 1_000.5e3; /* c */ log(`a ${b}\nc`)"
        let list = pairs(text, .cLike(.typescript))
        has(list, "const", .keyword)
        has(list, "0xFF_ff", .number)
        has(list, "1_000.5e3", .number)
        has(list, "/* c */", .comment)
        has(list, "log", .function)
        has(list, "`a ${b}\nc`", .string)
    }

    func testSwiftTripleQuotedString() {
        let list = pairs("let s = \"\"\"\nhello \"quoted\"\n\"\"\"\nlet t = 1", .cLike(.swift))
        has(list, "\"\"\"\nhello \"quoted\"\n\"\"\"", .string)
        has(list, "1", .number)
    }

    func testMemberNamedLikeKeywordIsNotKeyword() {
        let list = pairs("Array.from(x)", .cLike(.javascript))
        has(list, "from", .function)
    }

    func testRustLifetimeIsNotAString() {
        let list = pairs("fn pick<'a>(x: &'a str) -> char { 'z' }", .cLike(.rust))
        has(list, "fn", .keyword)
        has(list, "pick", .function)
        has(list, "'z'", .string)
        XCTAssertEqual(list.filter { $0.role == .string }.count, 1)
    }

    func testCDirective() {
        let list = pairs("#include <stdio.h>\nint main() { return 0; }", .cLike(.c))
        has(list, "#include", .keyword)
        has(list, "int", .keyword)
        has(list, "main", .function)
        has(list, "0", .number)
    }

    // MARK: Python, Ruby

    func testPythonDefTripleQuoteAndComment() {
        let text = "def greet(name):  # hi\n    \"\"\"doc\nstring\"\"\"\n    return f'x' + 1"
        let list = pairs(text, .python)
        has(list, "def", .keyword)
        has(list, "greet", .function)
        has(list, "# hi", .comment)
        has(list, "\"\"\"doc\nstring\"\"\"", .string)
        has(list, "return", .keyword)
        has(list, "'x'", .string)
    }

    func testRubyDefAndSymbolsStayQuiet() {
        let list = pairs("def run!(x)\n  puts \"hi\" # c\nend", .ruby)
        has(list, "def", .keyword)
        has(list, "run!", .function)
        has(list, "end", .keyword)
        has(list, "# c", .comment)
    }

    // MARK: JSON, YAML, TOML, CSS, HTML

    func testJSONKeyVersusValue() {
        let list = pairs("{\"name\": \"coral\", \"n\": -3.5, \"ok\": true, \"x\": null}", .json)
        has(list, "\"name\"", .keyword)
        has(list, "\"coral\"", .string)
        has(list, "\"n\"", .keyword)
        has(list, "-3.5", .number)
        has(list, "true", .keyword)
        has(list, "null", .keyword)
    }

    func testYAMLKeysCommentsAndValues() {
        let text = "# top\nname: coral # inline\nitems:\n  - port: 8080\n  - on: true\nurl: http://x.dev/a\nq: 'it''s'"
        let list = pairs(text, .yaml)
        has(list, "# top", .comment)
        has(list, "name", .keyword)
        has(list, "# inline", .comment)
        has(list, "items", .keyword)
        has(list, "port", .keyword)
        has(list, "8080", .number)
        has(list, "true", .keyword)
        has(list, "url", .keyword)
        has(list, "'it''s'", .string)
        hasNot(list, "coral")
        hasNot(list, "http")
    }

    func testTOMLTableKeyStringNumber() {
        let list = pairs("[package]\nname = \"coral\" # n\nversion = 12\nok = false", .toml)
        has(list, "[package]", .keyword)
        has(list, "name", .keyword)
        has(list, "\"coral\"", .string)
        has(list, "# n", .comment)
        has(list, "12", .number)
        has(list, "false", .keyword)
    }

    func testCSSPropertiesNumbersAndSelectors() {
        let text = "/* c */\na:hover {\n  color: #fff;\n  margin: 0 12px;\n  content: \"x\";\n}\n@media (min-width: 600px) {}"
        let list = pairs(text, .css)
        has(list, "/* c */", .comment)
        has(list, "color", .keyword)
        has(list, "#fff", .number)
        has(list, "margin", .keyword)
        has(list, "12px", .number)
        has(list, "\"x\"", .string)
        has(list, "@media", .keyword)
        hasNot(list, "hover")
    }

    func testHTMLTagsAndAttributeValues() {
        let list = pairs("<!-- c --><div class=\"a\" id='b'>hi</div>", .markup)
        has(list, "<!-- c -->", .comment)
        XCTAssertEqual(list.filter { $0.text == "div" && $0.role == .keyword }.count, 2)
        has(list, "\"a\"", .string)
        has(list, "'b'", .string)
        hasNot(list, "hi")
    }

    // MARK: Never crashes, runs to the end

    func testUnclosedStringRunsToEndOfLine() {
        let swift = pairs("let s = \"abc\nlet t = 1", .cLike(.swift))
        has(swift, "\"abc", .string)
        has(swift, "1", .number)
        let sql = pairs("select 'abc", .sql)
        XCTAssertEqual(sql.last?.text, "'abc")
        XCTAssertEqual(sql.last?.role, .string)
        let shell = pairs("echo \"abc\necho x", .shell)
        has(shell, "\"abc", .string)
    }

    func testUnclosedBlockCommentRunsToEndOfText() {
        let list = pairs("a /* never\nclosed\nat all", .cLike(.go))
        XCTAssertEqual(list.last?.text, "/* never\nclosed\nat all")
        XCTAssertEqual(list.last?.role, .comment)
        XCTAssertEqual(pairs("select /* x", .sql).last?.text, "/* x")
        XCTAssertEqual(pairs("<!-- x", .markup).last?.text, "<!-- x")
    }

    func testOddInputNeverCrashes() {
        let samples = ["", "\"", "'", "`", "\\", "$", "${", "$(", "/*", "//", "\"\"\"", "<", "<a \"", "[", "[[a", "a:",
                       "= 1", "'''", "0x", "1e", "-", "@", "#", "\u{1F600}\"\u{1F600}", "é\\é", "x\\"]
        let families: [CodeSyntax.Family] = [.sql, .shell, .python, .ruby, .json, .yaml, .toml, .css, .scss, .markup,
                                             .cLike(.swift), .cLike(.javascript), .cLike(.rust), .cLike(.c)]
        for family in families {
            for sample in samples {
                let a = CodeSyntax.highlighted(sample, language: language(for: family), base: .primary)
                XCTAssertEqual(String(a.characters), sample)
                _ = CodeSyntax.tokens(sample, family: family)
            }
        }
    }

    // MARK: highlighted

    private func language(for family: CodeSyntax.Family) -> String {
        switch family {
        case .sql: "sql"
        case .shell: "bash"
        case .python: "python"
        case .ruby: "ruby"
        case .json: "json"
        case .yaml: "yaml"
        case .toml: "toml"
        case .css: "css"
        case .scss: "scss"
        case .markup: "html"
        case .cLike(let lang):
            switch lang {
            case .swift: "swift"
            case .javascript: "js"
            case .typescript: "ts"
            case .go: "go"
            case .rust: "rust"
            case .java: "java"
            case .kotlin: "kotlin"
            case .c: "c"
            case .cpp: "cpp"
            case .csharp: "cs"
            }
        }
    }

    func testUnknownLanguageIsOneRunUnchanged() {
        let text = "select 1 -- not colored"
        let a = CodeSyntax.highlighted(text, language: "klingon", base: .primary)
        XCTAssertEqual(String(a.characters), text)
        XCTAssertEqual(a.runs.count, 1)
        XCTAssertEqual(CodeSyntax.highlighted(text, language: nil, base: .primary).runs.count, 1)
        XCTAssertEqual(CodeSyntax.highlighted(text, language: "diff", base: .primary).runs.count, 1)
    }

    func testTooLongIsOneRun() {
        let text = String(repeating: "select 1 -- x\n", count: 2_000)
        XCTAssertGreaterThan(text.utf8.count, CodeSyntax.maxLength)
        let a = CodeSyntax.highlighted(text, language: "sql", base: .primary)
        XCTAssertEqual(String(a.characters), text)
        XCTAssertEqual(a.runs.count, 1)
    }

    func testHighlightedColorsTokensAndKeepsTheText() {
        let a = CodeSyntax.highlighted(supabase, language: "sql", base: .primary)
        XCTAssertEqual(String(a.characters), supabase)
        XCTAssertGreaterThan(a.runs.count, 10)
        XCTAssertTrue(a.runs.contains { $0.foregroundColor == CodeSyntax.keywordColor })
        XCTAssertTrue(a.runs.contains { $0.foregroundColor == CodeSyntax.commentColor })
    }

    func testHighlightedTextAlwaysEqualsInput() {
        let samples: [(String, String)] = [
            ("sql", supabase),
            ("bash", "$ npm run bench -- --save # save it\necho \"a#b\" 'x' $HOME ${PATH}\nFOO=1 cmd | wc -l"),
            ("swift", "let s = \"h\u{E9}llo\" // \u{FC}n\u{EF}\nfunc f() -> Int { 0x1F }"),
            ("ts", "const a = `x\ny`; // c\nasync function g() { await $(1.5e3) }"),
            ("json", "{\"a\": [1, 2.5, true], \"b\": {\"c\": null}}"),
            ("python", "def f(x):\n    '''d'''\n    return x # c"),
            ("ruby", "def a?(b)\n  \"x\" + 'y' # z\nend"),
            ("go", "func main() { fmt.Println(\"hi\") /* c */ }"),
            ("rust", "fn main() { let x: &'static str = \"a\"; println!(\"{}\", x); }"),
            ("c", "#include <stdio.h>\nint main(void) { return 0; }"),
            ("yaml", "a: 1\nb:\n  - c: 'd'\n  - e # f"),
            ("toml", "[a.b]\nk = \"\"\"x\ny\"\"\"\nn = 1_0"),
            ("css", "a { color: #fff; margin: -1.5px } /* c */"),
            ("html", "<p class=\"a\">hi &amp; <b>there</b></p>"),
            ("scss", "// c\n.a { &:hover { color: red } }"),
        ]
        for (language, text) in samples {
            let a = CodeSyntax.highlighted(text, language: language, base: .primary)
            XCTAssertEqual(String(a.characters), text, language)
            let family = CodeSyntax.family(language)
            XCTAssertNotNil(family, language)
            if let family {
                // Tokens are in order and never overlap.
                var end = text.startIndex
                for token in CodeSyntax.tokens(text, family: family) {
                    XCTAssertGreaterThanOrEqual(token.range.lowerBound, end, language)
                    end = token.range.upperBound
                }
            }
        }
    }
}
