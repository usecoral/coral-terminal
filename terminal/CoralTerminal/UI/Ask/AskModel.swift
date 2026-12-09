import CoralKit
import Foundation

// The data behind every ask card (Figma "Coral Terminal · v1", section 5). Payloads hold only what the views
// show. In U they come from `AskFixtures`; T3.6 to T3.8 build them from held hooks and send the answer back.

/// Who is asking: the mark and the name the card says ("Claude 1", "Codex 3").
struct AskAgent: Hashable, Sendable {
    var kind: AgentKind
    var name: String
}

/// One ask waiting on the user.
struct AskRequest: Identifiable, Equatable, Sendable {
    let id: String
    var agent: AskAgent
    var content: AskContent
}

/// Every kind of ask, one case per card family.
enum AskContent: Equatable, Sendable {
    var isSecret: Bool {
        if case .secret = self { return true }
        return false
    }

    /// Q1 to Q6 and Q8: one question or several as steps.
    case questions(QuestionAsk)
    /// Q7: a question marked secret (Codex `isSecret`). Holds only the question: the answer is typed into a
    /// secure field and never kept (`AskCardState.sendSecret`).
    case secret(SecretAsk)
    /// P1 and P2: a plan to approve.
    case plan(PlanAsk)
    /// A1: run a command. `detail` is the command; "Always" uses `alwaysLabel` as its whole title.
    case command(QueueItem.Permission)
    /// A2: change a file.
    case fileChange(FileChangeAsk)
    /// A3: open a website. `detail` is the URL.
    case website(QueueItem.Permission)
    /// A4: use a connected (MCP) tool.
    case tool(ToolAsk)
    /// A5: an MCP server asks for details (elicitation).
    case form(FormAsk)
    /// A6: auto mode blocked a call. `detail` is the call, `reason` says why.
    case autoModeStop(QueueItem.Permission)
    /// A7: Codex wants folders or network beyond its sandbox.
    case moreAccess(MoreAccessAsk)

    /// A short plain line for the Needs you list: what the agent waits on.
    var summary: String {
        switch self {
        case .questions(let ask): return ask.questions.first?.text ?? "Needs an answer"
        case .secret: return "Needs a secret"
        case .plan: return "Approve a plan"
        case .command(let p):
            let command = p.detail ?? p.title
            return "Run " + (command.count > 60 ? String(command.prefix(60)) + "…" : command)
        case .fileChange(let ask):
            let name = ask.files.count == 1 ? (ask.file.split(separator: "/").last.map(String.init) ?? ask.file) : ask.file
            return ask.verb.prefix(1).uppercased() + ask.verb.dropFirst() + " " + name
        case .website(let p):
            let detail = p.detail ?? p.title
            if let host = URL(string: detail)?.host, !host.isEmpty { return "Open " + host }
            return "Open " + detail
        case .tool(let ask): return "Use " + ask.tool
        case .form: return "Fill in a form"
        case .autoModeStop: return "Allow a blocked step"
        case .moreAccess: return "Allow more access"
        }
    }
}

/// Q1 to Q6 and Q8. One question shows as is; several become steps with a review step at the end.
struct QuestionAsk: Equatable, Sendable {
    var questions: [QueueItem.Question]
    /// What the agent wrote just before asking (Q8), Markdown with tables and drawings.
    var context: String?
    /// Shows "Something else" as the last option (single choice). Without it, typing still opens a field
    /// for your own words under the options.
    var ownWordsRow = false
    /// Placeholder of an optional note under the options (Q3). Nil: no note field.
    var notePlaceholder: String?
    /// Answers already given, by step. Fixtures use it to start mid-way (Q4 on step 2, Q5 on the review).
    var preset: [QuestionAnswer?] = []

    var hasSteps: Bool { questions.count > 1 }
}

/// P1 and P2: Claude Code's `ExitPlanMode`.
struct PlanAsk: Equatable, Sendable {
    /// The plan as the agent wrote it (Markdown: headings, lists, tables, code).
    var markdown: String
    /// Opens on "Keep planning" with the note field (P2).
    var startsKeepPlanning = false
    /// Claude Code's auto mode is on this Mac: the first choice is "Yes, auto mode", else "Yes, auto-accept edits".
    var autoMode = true
}

/// A2 (Figma "A2 cases", 739:2230): one file or a patch of several, as files of hunks (the changes view's model).
struct FileChangeAsk: Equatable, Sendable {
    /// What the title says the agent wants to do.
    enum Action: Equatable, Sendable {
        /// "edit src/app.ts"
        case edit
        /// "create src/cache.ts", tagged New.
        case create
        /// "rewrite src/server.ts": a Write over a file that exists, diffed against it, tagged Whole file.
        case rewrite
        /// "delete src/old.ts", tagged Deleted: no diff, and no "Always".
        case delete
        /// "write notes.txt": a Write whose file couldn't be read.
        case write
        /// "change 3 files": a patch of several.
        case several
    }

    var action: Action
    var files: [ChangedFile]
    /// One plain line under the change ("Replaces all 212 lines. Only 46 lines really change.").
    var note: String?
    /// The "Always" button's whole title ("Allow edits this session"); nil when the agent offers none.
    var alwaysTitle: String?
    /// Line numbers come from the file on disk.
    var placed = false

    /// From flat diff lines ("+" added, "-" removed, " " unchanged) with no place in the file: what the agent sent,
    /// shown at once while the file on disk is read, and in samples.
    init(file: String, diff: String, alwaysTitle: String?) {
        let lines = diff.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.isEmpty }
            .map { (String($0.prefix(1)), String($0.dropFirst())) }
        self.init(action: .edit, files: [ChangedFile(path: file, status: .modified,
                                                     segments: ProposedChange.unnumbered(lines))],
                  alwaysTitle: alwaysTitle)
    }

    init(action: Action, files: [ChangedFile], note: String? = nil, alwaysTitle: String?, placed: Bool = false) {
        self.action = action
        self.files = files
        self.note = note
        self.alwaysTitle = alwaysTitle
        self.placed = placed
    }

    /// The file the title names, or "3 files".
    var file: String { files.count == 1 ? files[0].path : "\(files.count) files" }

    /// "edit", "create", "rewrite", "delete", "write", "change".
    var verb: String {
        switch action {
        case .edit: "edit"
        case .create: "create"
        case .rewrite: "rewrite"
        case .delete: "delete"
        case .write: "write"
        case .several: "change"
        }
    }
    var added: Int { files.reduce(0) { $0 + $1.added } }
    var removed: Int { files.reduce(0) { $0 + $1.removed } }

    /// Past Coral's island limits (5 files, 300 changed lines, folded files not counted) the card lists files and
    /// the review opens in its own window, so the terminal, the island and the phone agree (A2.5).
    var tooBig: Bool {
        let counted = files.filter { if case .none = $0.fold { true } else { false } }
        return files.count > DiffRules.islandMaxFiles
            || counted.reduce(0) { $0 + $1.added + $1.removed } > DiffRules.islandMaxLines
    }

    /// Every changed line, for tests: "+" added, "-" removed, " " unchanged.
    var diff: String {
        files.flatMap(\.hunks).flatMap(\.lines).map { line in
            (line.kind == .added ? "+" : line.kind == .removed ? "-" : " ") + line.text
        }.joined(separator: "\n")
    }
}

/// Q7. The question only ("Stripe test key for the checkout tests"); the question itself isn't secret.
struct SecretAsk: Equatable, Sendable {
    var question: String
}

/// A4. The tool's input as named fields, never raw JSON.
struct ToolAsk: Equatable, Sendable {
    struct Field: Equatable, Sendable {
        var label: String
        var value: String
        /// Names and identifiers read better in mono.
        var mono = false
    }

    struct Code: Equatable, Sendable {
        /// "SQL"
        var label: String
        var text: String
        /// A quiet line at the head's right ("Run on Preview first").
        var note: String?
    }

    /// The connected server, as the user named it ("Supabase").
    var server: String
    /// The tool's own name ("apply_migration").
    var tool: String
    var fields: [Field]
    var code: Code?
    /// A production target: the Production tag and never "Always" (T6.1).
    var production: Bool
    /// The "Always" button's whole title; ignored on production.
    var alwaysTitle: String?
}

/// A5. Text, picker and switch fields; Send or Decline.
struct FormAsk: Equatable, Sendable {
    struct Field: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case text(placeholder: String)
            case choice([String])
            case toggle
        }

        enum Number: Equatable, Sendable { case integer, decimal }

        var label: String
        var kind: Kind
        /// The value it starts with.
        var value: FormValue
        /// The schema's name for it, what the reply sends; nil uses the label (samples).
        var key: String? = nil
        /// What each choice sends, in the choices' order, when the schema names them (`enumNames`); nil sends the
        /// choice as shown.
        var choiceValues: [String]? = nil
        /// Send waits until it has a value.
        var required = false
        /// The schema wants a number: typed as text, sent as one.
        var number: Number? = nil

        var replyKey: String { key ?? label }

        /// The value as the reply sends it: a choice as its schema value, a number as a number. Nil when there is
        /// nothing to send (empty text) or it can't be sent (text that isn't the number asked for).
        func reply(_ value: FormValue) -> JSONValue? {
            switch value {
            case .flag(let on): return .bool(on)
            case .choice(let shown):
                guard case .choice(let options) = kind, let values = choiceValues else { return .string(shown) }
                guard let i = options.firstIndex(of: shown), values.indices.contains(i) else { return nil }
                return .string(values[i])
            case .text(let text):
                let trimmed = text.trimmingCharacters(in: .whitespaces)
                switch number {
                // Spaces alone are nothing to send; anything else goes as typed.
                case nil: return trimmed.isEmpty ? nil : .string(text)
                // JSON numbers are doubles here: an integer past 2^53 wouldn't arrive as typed.
                case .integer:
                    return Int64(trimmed).flatMap { $0.magnitude <= 1 << 53 ? .number(Double($0)) : nil }
                case .decimal: return Double(trimmed).flatMap { $0.isFinite ? .number($0) : nil }
                }
            }
        }
    }

    /// The MCP server asking ("Linear").
    var server: String
    /// What the server says it wants, in its own words.
    var message: String? = nil
    var fields: [Field]
}

/// A7.
struct MoreAccessAsk: Equatable, Sendable {
    struct Row: Equatable, Sendable {
        /// "Write", "Network"
        var label: String
        /// A folder or a host.
        var value: String
    }

    var rows: [Row]
    /// Why, in plain words.
    var reason: String
}

// MARK: Answers

/// What the user chose. In U it goes nowhere; T3.6 to T3.8 turn it into the agent's reply.
enum AskAnswer: Equatable, Sendable {
    /// One answer per question, in order.
    case questions([QuestionAnswer])
    /// The plan choice; `note` only with keep planning, exactly as typed.
    case plan(PlanChoice, note: String?)
    case permission(PermissionChoice)
    case form(FormReply)
    /// Q7: a secret was given. Only its length, never the value.
    case secret(characters: Int)
}

struct QuestionAnswer: Equatable, Sendable {
    /// Option indexes, in order. Empty when the answer is only your own words.
    var picks: [Int] = []
    /// Your own words, exactly as typed.
    var ownWords: String?
    /// The optional note (Q3), exactly as typed.
    var note: String?
}

enum PlanChoice: Equatable, Sendable {
    case autoMode, askBeforeEdits, keepPlanning
}

enum PermissionChoice: Equatable, Sendable {
    case allowOnce, always, deny, allowForTask
}

enum FormReply: Equatable, Sendable {
    /// Each field's value by its label.
    case sent([String: FormValue])
    case declined
}

enum FormValue: Equatable, Sendable {
    case text(String)
    case choice(String)
    case flag(Bool)
}

extension AskAnswer {
    /// A plain line for the gallery's "Answered: …" (debug only).
    func summary(for request: AskRequest) -> String {
        switch self {
        case .questions(let answers):
            let questions: [QueueItem.Question]
            if case .questions(let q) = request.content { questions = q.questions } else { questions = [] }
            return answers.enumerated().map { i, a in
                var parts: [String] = []
                let options = questions.indices.contains(i) ? questions[i].options : []
                let picked = a.picks.map { p in options.indices.contains(p) ? "\(p + 1) \(options[p].label)" : "\(p + 1)" }
                if !picked.isEmpty { parts.append("picked " + picked.joined(separator: ", ")) }
                if let words = a.ownWords { parts.append("own words \"\(words)\"") }
                if let note = a.note { parts.append("note \"\(note)\"") }
                return parts.joined(separator: ", ")
            }.joined(separator: " · ")
        case .plan(let choice, let note):
            let name = switch choice {
            case .autoMode:
                if case .plan(let plan) = request.content, !plan.autoMode { "Yes, auto-accept edits" } else { "Yes, auto mode" }
            case .askBeforeEdits: "Yes, ask before edits"
            case .keepPlanning: "Keep planning"
            }
            return note.map { "\(name), note \"\($0)\"" } ?? name
        case .permission(let choice):
            return switch choice {
            case .allowOnce: "Allow once"
            case .always: "Always"
            case .deny: "Deny"
            case .allowForTask: "Allow for this task"
            }
        case .form(.declined):
            return "Declined"
        case .form(.sent(let values)):
            // Each field by the label the card showed (made safe), never the server's raw key.
            let fields: [FormAsk.Field] = if case .form(let f) = request.content { f.fields } else { [] }
            return "Sent " + values.keys.sorted().map { key in
                let name = fields.first { $0.replyKey == key }?.label ?? "a field"
                return switch values[key]! {
                case .text(let s): "\(name) \"\(s)\""
                case .choice(let s): "\(name) \(s)"
                case .flag(let on): "\(name) \(on ? "on" : "off")"
                }
            }.joined(separator: ", ")
        case .secret(let characters):
            return "A secret, \(characters) characters"
        }
    }
}

// MARK: Keys

/// A key press as the cards read it: SwiftUI's `KeyPress` reduced to plain data, so the state machine is pure
/// and the tests can type.
struct AskKey: Equatable, Sendable {
    enum Base: Equatable, Sendable {
        case character(Character)
        case returnKey, escape, tab, up, down, left, right, space, delete
    }

    var base: Base
    var command = false
    var option = false
    var shift = false
    var control = false

    static func char(_ c: Character) -> AskKey { AskKey(base: .character(c)) }

    static let `return` = AskKey(base: .returnKey)
    static let shiftReturn = AskKey(base: .returnKey, shift: true)
    static let escape = AskKey(base: .escape)
    static let tab = AskKey(base: .tab)
    static let backTab = AskKey(base: .tab, shift: true)
    static let up = AskKey(base: .up)
    static let down = AskKey(base: .down)
    static let left = AskKey(base: .left)
    static let right = AskKey(base: .right)
    static let space = AskKey(base: .space)
    static let delete = AskKey(base: .delete)
    /// ⌘↵: Allow.
    static let commandReturn = AskKey(base: .returnKey, command: true)
    /// ⌥⌘↵: Always.
    static let optionCommandReturn = AskKey(base: .returnKey, command: true, option: true)
    /// ⌘⌫: Deny.
    static let commandDelete = AskKey(base: .delete, command: true)
    /// ⌘E: the Terminal face.
    static let commandE = AskKey(base: .character("e"), command: true)
    /// ⌘O: the full plan.
    static let commandO = AskKey(base: .character("o"), command: true)
    /// ⌥D: the full diff. A bare D would type into the message box.
    static let optionD = AskKey(base: .character("d"), option: true)

    var plain: Bool { !command && !option && !control && !shift }

    /// The digit 1 to 9 typed with no modifier, as an option index (0 to 8).
    var optionIndex: Int? {
        guard case .character(let c) = base, !command, !option, !control, let d = c.wholeNumberValue, (1...9).contains(d)
        else { return nil }
        return d - 1
    }

    /// A character that types into a field (no ⌘ or ⌃).
    var typed: Character? {
        guard case .character(let c) = base, !command, !control, Self.isPrintable(c) else { return nil }
        return c
    }

    static func isPrintable(_ c: Character) -> Bool {
        c.unicodeScalars.allSatisfy { s in
            // Arrows and function keys arrive as private-use characters.
            !(0xF700...0xF8FF).contains(s.value) && !CharacterSet.controlCharacters.contains(s)
                && !CharacterSet.newlines.contains(s)
        }
    }

    /// Same key, ignoring letter case ("d" and "D").
    func isLetter(_ letter: Character, command: Bool = false, option: Bool = false) -> Bool {
        guard case .character(let c) = base, self.command == command, self.option == option, !control else { return false }
        return c.lowercased() == String(letter).lowercased()
    }
}
