import CoralKit
import Foundation

/// K13 · the `editor` primitive (docs/39 section 15): an editable code box a mod places. Its limits, its props and what
/// the check says about it live here, so the guide, `coral.d.ts`, `mods check` and the Mac's renderer read one list.
///
/// A primitive, not a `coral/` block: a block takes plain values and sends nothing (the catalog's own rule), while the
/// editor holds its text while typing and talks back, as `input` does.
public enum PartEditorSpec {
    /// The most text an editor holds, in UTF-8 bytes. Its text goes to the runner in an event, whose values are held to
    /// 256 KB (`RunnerLimits.stateBytes`), and the mod keeps it in its state, held to the same: so a quarter of that.
    public static let bytes = 64 * 1024
    /// The same text as a JSON string (quotes and control characters escaped): under this, the event's values fit with
    /// room for its payload and selection whatever the text holds.
    public static let escapedBytes = 160 * 1024
    /// A change is told this long after typing pauses...
    public static let pauseMs = 300
    /// ...and at least this often while it goes on.
    public static let mostMs = 1_000
    /// What Tab puts in: spaces, so YAML and Python stay valid.
    public static let indent = "  "

    /// The words `language` takes, each one the Mac colors (`CodeSyntax.family`; a test holds the two together).
    public static let languages = ["swift", "ts", "typescript", "tsx", "js", "javascript", "jsx", "json", "py", "python", "go", "rust", "rs",
                                   "rb", "ruby", "java", "kotlin", "kt", "c", "cpp", "cs", "csharp", "sh", "bash", "zsh", "shell", "sql",
                                   "yaml", "yml", "toml", "css", "scss", "html", "xml", "svg"]

    /// The bytes `text` takes as a JSON string, its quotes left out, as the app's `JSONEncoder` writes an event (it
    /// escapes `/` too).
    public static func escapedSize(_ text: String) -> Int {
        var size = 0
        for byte in text.utf8 {
            switch byte {
            case 0x22, 0x5C, 0x2F, 0x08, 0x09, 0x0A, 0x0C, 0x0D: size += 2
            case 0..<0x20: size += 6
            default: size += 1
            }
        }
        return size
    }

    /// `text` with every line break as `\n`: `\r\n`, a lone `\r` and the Unicode line and paragraph separators,
    /// so the editor's line numbers, the `line` a mod is told and the mod's own `split("\n")` agree.
    public static func normalized(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\u{2028}" || $0 == "\u{2029}" }) else { return text }
        return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{2029}", with: "\n")
    }

    /// Whether an editor may hold `text`.
    public static func fits(_ text: String) -> Bool {
        text.utf8.count <= bytes && escapedSize(text) <= escapedBytes
    }

    /// The longest start of `text` an editor may hold, whole characters only.
    public static func cut(_ text: String) -> String {
        guard !fits(text) else { return text }
        var raw = 0, escaped = 0
        var end = text.startIndex
        for index in text.indices {
            let character = String(text[index])
            raw += character.utf8.count
            escaped += escapedSize(character)
            guard raw <= bytes, escaped <= escapedBytes else { break }
            end = text.index(after: index)
        }
        return String(text[..<end])
    }

    /// Where the caret and the selection are, as a mod reads them: `from` and `to` index the JavaScript string
    /// (UTF-16, as `NSRange` does), `line` and `column` (from 1) say where `from` is.
    public static func selection(in text: String, from: Int, to: Int) -> JSONValue {
        let units = Array(text.utf16)
        let from = min(max(from, 0), units.count), to = min(max(to, from), units.count)
        var line = 1, start = 0
        for (offset, unit) in units[..<from].enumerated() where unit == 0x0A {
            line += 1
            start = offset + 1
        }
        return .object(["from": .number(Double(from)), "to": .number(Double(to)), "line": .number(Double(line)),
                        "column": .number(Double(from - start + 1))])
    }

    /// What an editor tells the mod: `{ value, selection, payload? }`.
    public static func payload(value: String, selection: JSONValue, payload: JSONValue?) -> JSONValue {
        var object: [String: JSONValue] = ["value": .string(value), "selection": selection]
        if let payload { object["payload"] = payload }
        return .object(object)
    }

    /// Its own props, for `PartPrimitive.spec`.
    static var spec: PartPrimitiveSpec {
        .init(form: .leaf, summary: "An editable code box: monospace, syntax colors, line numbers, undo, ⌘F to find. It holds its own text while typing; Tab indents, Esc gives the keyboard back.", props: [
            PartProp("label", "string", "What VoiceOver calls it."),
            PartProp("value", "string", "The text, \(bytes / 1024) KB at most. Set it to replace what is typed (a file just read); keep the last onChange value in state."),
            PartProp("language", "string", "Colors for ts, js, json, py, go, rust, swift, sh, sql, yaml, css, html and more; plain when left out."),
            PartProp("lineNumbers", "boolean", "true when left out."),
            PartProp("wrap", "boolean", "Wraps long lines; false when left out."),
            PartProp("onChange", "Handler", "Gets { value, selection, payload? } once typing pauses (\(pauseMs) ms), at least once a second while it goes on, and when it loses the keyboard."),
            PartProp("onSave", "Handler", "Gets { value, selection, payload? } on ⌘S while it has the keyboard."),
            PartProp("payload", "unknown", "Goes to onEvent with the event."),
            PartProp("disabled", "boolean", "Read only: it can still be selected, searched and copied."),
        ])
    }

    /// What `mods check` says about a whole tree's editors: two or more, any of them without a key, can trade places
    /// across draws, and typing would land in the other one.
    static func treeProblems(_ root: PartNode) -> [String] {
        var editors: [PartNode] = []
        func walk(_ node: PartNode) {
            if node.type == PartPrimitive.editor.rawValue { editors.append(node) }
            node.children.forEach(walk)
        }
        walk(root)
        guard editors.count > 1, editors.contains(where: { ($0.key ?? "").isEmpty }) else { return [] }
        return ["\(editors.count) editors and not every one has a key: give each its own, so typing stays in the one it was typed in"]
    }

    /// What `mods check` says about one editor node, besides its label (the check's rule for every control).
    static func problems(_ node: PartNode) -> [(rule: PartFinding.Rule, level: ManifestIssue.Level, message: String)] {
        var found: [(rule: PartFinding.Rule, level: ManifestIssue.Level, message: String)] = []
        if let value = node["value"] {
            if let text = value.string {
                if !fits(text) { found.append((.tree, .warning, "an editor holds \(bytes / 1024) KB; its value is cut there")) }
            } else if value != .null {
                found.append((.tree, .error, "an editor's value is a string"))
            }
        }
        if let language = node["language"]?.string, !languages.contains(language.lowercased()) {
            found.append((.tree, .warning, "\"\(PartFinding.plain(language, limit: 30))\" is not a language the editor colors; it shows plain"))
        }
        for handler in ["onChange", "onSave"] {
            guard let name = node[handler] else { continue }
            guard let text = name.string, (1...64).contains(text.utf8.count), !["key", "pointer", "tick"].contains(text) else {
                found.append((.tree, .error, "an editor's \(handler) is an event name of 1 to 64 bytes, not key, pointer or tick"))
                continue
            }
        }
        // Line by line: the check's reading drops a line break, which would join the last word of one line to the next.
        let lines = node["value"]?.string?.split(whereSeparator: \.isNewline).joined(separator: " ")
        if let word = PartCheck.trustWord(in: lines) {
            // What the person types is theirs; text the mod puts there is held as any of its words.
            found.append((.lookalike, .warning, "an editor's value reads like one of Coral's own asks (\"\(word)\"): use other words"))
        }
        let known = Set(spec.props.map(\.name) + PartCheck.boxProps)
        for name in node.props.keys.sorted() where !known.contains(name) {
            found.append((.tree, .warning, "an editor has no prop \(PartFinding.plain(name, limit: 40)); it reads \(spec.props.map(\.name).joined(separator: ", "))"))
        }
        return found
    }
}
