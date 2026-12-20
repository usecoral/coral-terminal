#if MISSIONS
import Foundation
import TerminalKit

// Role instructions (missions-plan.md 4.0, picked 2026-12-18): each role Coral starts gets rules from labeled sources,
// handed over in a fixed order with an id on every line so a note can name the rule behind it (Figma M3.1). Sources,
// least specific first: Coral's own text, the person's file (~/.coral/roles/<role>.md), then the repo's
// (.coral/roles/<role>.md plus the matching sections of AGENTS.md, CLAUDE.md and REVIEW.md), read from the project's
// checked-out commit, never from a step's branch, so what a branch commits can't rewrite its own reviewer (an agent
// running as the person can still write the person's files or move refs: that is the guard's to watch, not this
// file's). Rules add up; on a
// conflict the later source wins (the repo beats the person in that repo). Guardrails are not here: they stay
// strictest-wins in `RuleSources`, held by the guard, never by prose. Pure.

enum MissionRole: String, CaseIterable, Sendable, Identifiable {
    case reviewer, worker, lead

    var id: String { rawValue }

    var title: String {
        switch self {
        case .reviewer: "Reviewer"
        case .worker: "Worker"
        case .lead: "Lead"
        }
    }

    /// The file name under `.coral/roles/` and `~/.coral/roles/`.
    var fileName: String { "\(rawValue).md" }

    /// What Coral's own text is called on the Roles page.
    var coralName: String {
        switch self {
        case .reviewer: "Coral's review bar"
        case .worker: "Coral's worker brief"
        case .lead: "Coral's lead guide"
        }
    }

    /// A heading in AGENTS.md, CLAUDE.md or REVIEW.md that is about this role, by its words.
    /// Whole words only: "Preview deployments" is no review section, "Permissions" no mission one.
    func headingMatches(_ heading: String) -> Bool {
        let words = Swift.Set(heading.lowercased().split { !$0.isLetter }.map(String.init))
        let wanted: Swift.Set<String> = switch self {
        case .reviewer: ["review", "reviews", "reviewer", "reviewers", "reviewing"]
        case .worker: ["worker", "workers"]
        case .lead: ["lead", "leads", "mission", "missions"]
        }
        return !words.isDisjoint(with: wanted)
    }

    /// Coral's own text for the role, as rules (ids `coral.<role>.<n>`). The lead's is its guide, which reaches it
    /// through the tools' instructions; the worker's is what every brief says; the reviewer's is the review bar.
    /// Changed only with an eval, as the lead's guide is.
    var coralRules: [String] {
        switch self {
        case .reviewer:
            [
                "Flag what breaks: wrong behavior, crashes, lost data, security holes, a broken build or test.",
                "Say what is wrong, where (file and line) and why, in one or two lines. No praise, no summary.",
                "Skip style a linter or formatter already checks.",
                "Flag a new copy of a pattern the codebase already shows is bad, and name where it was copied from.",
                "Where a check (a lint rule or a test) would stop it for good, say which check.",
                "Name the rule behind each note by its id in brackets, or write [own call] when no rule says it.",
            ]
        case .worker:
            [
                "Change only the folders your step owns; other steps own the rest.",
                "When your step is done, commit it on your worktree's branch and call step_done. Don't push or merge.",
                "If your session started again, carry on from where you were: git status and git log show it.",
            ]
        case .lead:
            [
                "Pick the work's shape first: split only feature-sized parts in separate top-level folders.",
                "A lead changes no files: start steps, follow them and ask the person only what the plan can't answer.",
                "When every step is done, call request_landing. Never commit, merge or push yourself.",
            ]
        }
    }

    /// The full text behind Read on the Roles page.
    var coralText: String {
        switch self {
        case .lead: FaceMission.leadGuide
        default: coralRules.map { "- " + $0 }.joined(separator: "\n")
        }
    }
}

enum MissionRoles {
    /// Where a source's rules come from.
    enum Kind: String, Sendable, Equatable {
        case coral, yours, repo

        /// The words before a cited rule on a note (M3.1).
        var citation: String {
            switch self {
            case .coral: "Coral's review bar"
            case .yours: "Your rule"
            case .repo: "Repo rule"
            }
        }
    }

    struct Rule: Equatable, Sendable, Identifiable {
        /// `coral.reviewer.1`, `you.reviewer.3`, `repo.reviewer.2`: stable while the file doesn't change.
        var id: String
        var text: String
        var kind: Kind
        /// The source's label (`~/.coral/roles/reviewer.md`, `AGENTS.md › Review`).
        var source: String
    }

    struct Source: Equatable, Sendable, Identifiable {
        var kind: Kind
        /// `.coral/roles/reviewer.md`, `AGENTS.md › Review`, `~/.coral/roles/reviewer.md`, or Coral's name.
        var label: String
        var rules: [Rule]
        /// The file it came from: repo-relative for the repo (`AGENTS.md`), `~/.coral/roles/<role>.md` for yours.
        var path: String = ""
        var id: String { label }
    }

    /// One role's rules from every source, in the order Coral hands them over.
    struct RuleSet: Equatable, Sendable {
        var role: MissionRole
        var sources: [Source]
        var commit: String? = nil

        var rules: [Rule] { sources.flatMap(\.rules) }

        /// Words in every rule, Coral's too: what the Roles page measures against `wordBudget`.
        var words: Int { rules.reduce(0) { $0 + MissionRoles.words($1.text) } }

        var overBudget: Bool { words > MissionRoles.wordBudget }

        /// The rule a note names by its id, if this set has it.
        func rule(_ id: String) -> Rule? { rules.first { $0.id == id } }
    }

    /// Per role. Coral never cuts a rule to fit: past it, the Roles page says so and every rule still goes over.
    static let wordBudget = 8000
    /// The most rules text handed over in one brief or reply: a step's whole start task is at most 32 KB, and its
    /// brief has the lead's words (at most 2 KB), the steps and a restart note besides. Sources past it are named
    /// instead, for the agent to read at the project's commit, so none is dropped without a word.
    static let handedBytes = 16 * 1024
    /// The most read of one file; a bigger one is skipped, and the Roles page says why.
    static let maxFileBytes = 64 * 1024
    /// The repo files Coral looks in for sections about a role, besides `.coral/roles/<role>.md`.
    static let sharedFiles = ["AGENTS.md", "CLAUDE.md", "REVIEW.md"]

    static func repoPath(_ role: MissionRole) -> String { ".coral/roles/\(role.fileName)" }
    static func yoursLabel(_ role: MissionRole) -> String { "~/.coral/roles/\(role.fileName)" }

    static func words(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace }).count
    }

    // MARK: Reading a file

    /// The rules in a role file, in order: each top-level list item ("- ", "* ", "1. ") with the lines that continue
    /// it, and each paragraph of prose. Headings, comments, code blocks and blank lines are no rules.
    static func rules(in text: String) -> [String] {
        var items: [String] = []
        var current: String?
        var paragraph = ""
        var inComment = false
        var inFence = false
        func flushParagraph() {
            let p = paragraph.trimmingCharacters(in: .whitespaces)
            if !p.isEmpty { items.append(p) }
            paragraph = ""
        }
        func flushItem() {
            if let c = current?.trimmingCharacters(in: .whitespaces), !c.isEmpty { items.append(c) }
            current = nil
        }
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { inFence.toggle(); continue }
            if inFence { continue }
            if inComment { if line.contains("-->") { inComment = false }; continue }
            if line.hasPrefix("<!--") { if !line.contains("-->") { inComment = true }; continue }
            if line.isEmpty { flushItem(); flushParagraph(); continue }
            if line.hasPrefix("#") { flushItem(); flushParagraph(); continue }
            let indented = raw.first == " " || raw.first == "\t"
            if !indented, let body = listItem(line) {
                flushItem(); flushParagraph()
                current = body
            } else if current != nil {
                current! += " " + (listItem(line) ?? line)
            } else {
                paragraph += (paragraph.isEmpty ? "" : " ") + line
            }
        }
        flushItem(); flushParagraph()
        return items
    }

    /// The text of a list item line, or nil.
    private static func listItem(_ line: String) -> String? {
        for bullet in ["- ", "* ", "+ "] where line.hasPrefix(bullet) {
            return String(line.dropFirst(bullet.count)).trimmingCharacters(in: .whitespaces)
        }
        let digits = line.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count <= 3 {
            let rest = line.dropFirst(digits.count)
            if rest.hasPrefix(". ") || rest.hasPrefix(") ") {
                return String(rest.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    /// The sections of a shared file (AGENTS.md, CLAUDE.md, REVIEW.md) about `role`: each heading whose words match
    /// it, with everything under it down to the next heading of the same or a higher level. REVIEW.md is the
    /// reviewer's whole, as Claude Code reads it.
    static func sections(of text: String, file: String, role: MissionRole) -> [(heading: String, body: String)] {
        if file == "REVIEW.md" {
            return role == .reviewer ? [(heading: "", body: text)] : []
        }
        var found: [(heading: String, body: String)] = []
        var open: (heading: String, level: Int, lines: [String])?
        var inFence = false
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") { inFence.toggle() }
            if !inFence, let (level, heading) = heading(trimmed) {
                if let o = open, level <= o.level {
                    found.append((o.heading, o.lines.joined(separator: "\n")))
                    open = nil
                }
                if open == nil, role.headingMatches(heading) {
                    open = (heading, level, [])
                    continue
                }
            }
            open?.lines.append(line)
        }
        if let o = open { found.append((o.heading, o.lines.joined(separator: "\n"))) }
        return found
    }

    private static func heading(_ line: String) -> (Int, String)? {
        let hashes = line.prefix { $0 == "#" }
        guard (1...6).contains(hashes.count), line.dropFirst(hashes.count).first == " " else { return nil }
        return (hashes.count, line.dropFirst(hashes.count).trimmingCharacters(in: .whitespaces))
    }

    // MARK: Building a set

    /// What was found on disk for one role: the person's file and the repo's files, as text (nil when absent).
    struct Found: Equatable, Sendable {
        var yours: String?
        /// `.coral/roles/<role>.md` at the project's commit.
        var roleFile: String?
        /// AGENTS.md, CLAUDE.md and REVIEW.md at the project's commit, by name.
        var shared: [String: String] = [:]
        /// The commit the repo's files were read from, so rules past the size cap point at it, never at a branch.
        var commit: String?
    }

    static func set(_ role: MissionRole, found: Found) -> RuleSet {
        var sources = [Source(kind: .coral, label: role.coralName, rules: numbered(role.coralRules, kind: .coral,
                                                                                    role: role, source: role.coralName))]
        var youCount = 0
        if let text = found.yours {
            let label = yoursLabel(role)
            let rules = numbered(rules(in: text), kind: .yours, role: role, source: label, from: &youCount)
            sources.append(Source(kind: .yours, label: label, rules: rules, path: label))
        }
        var repoCount = 0
        if let text = found.roleFile {
            let label = repoPath(role)
            sources.append(Source(kind: .repo, label: label,
                                  rules: numbered(rules(in: text), kind: .repo, role: role, source: label, from: &repoCount),
                                  path: label))
        }
        for file in sharedFiles {
            guard let text = found.shared[file] else { continue }
            for section in sections(of: text, file: file, role: role) {
                let label = section.heading.isEmpty ? file : "\(file) › \(section.heading)"
                let rules = numbered(rules(in: section.body), kind: .repo, role: role, source: label, from: &repoCount)
                if !rules.isEmpty { sources.append(Source(kind: .repo, label: label, rules: rules, path: file)) }
            }
        }
        return RuleSet(role: role, sources: sources, commit: found.commit)
    }

    private static func numbered(_ texts: [String], kind: Kind, role: MissionRole, source: String) -> [Rule] {
        var n = 0
        return numbered(texts, kind: kind, role: role, source: source, from: &n)
    }

    private static func numbered(_ texts: [String], kind: Kind, role: MissionRole, source: String,
                                 from count: inout Int) -> [Rule] {
        let prefix = kind == .yours ? "you" : kind.rawValue
        return texts.map { text in
            count += 1
            return Rule(id: "\(prefix).\(role.rawValue).\(count)", text: text, kind: kind, source: source)
        }
    }

    // MARK: Handing them over

    /// The rules as an agent gets them: every rule with its id, grouped by source, Coral's left out (the agent
    /// already has them in its guide or brief) except for the reviewer, whose bar lives only here. Through the
    /// secret pass. Empty when the person and the repo have none for this role.
    static func handed(_ set: RuleSet, maxBytes: Int = handedBytes) -> String {
        let sources = set.sources.filter { $0.kind != .coral || set.role == .reviewer }
        guard sources.contains(where: { $0.kind != .coral && !$0.rules.isEmpty }) || set.role == .reviewer else {
            return ""
        }
        var lines = ["Rules for you as the \(set.role.rawValue), from the person and this repo. When two disagree, "
            + "the later one wins. Repo rules come from the project's commit, not your branch."]
        if set.role == .reviewer {
            lines[0] = "Your review rules. When two disagree, the later one wins. Repo rules come from the project's "
                + "commit, not the branch under review. Each note names its rule's id in brackets, or [own call]."
        }
        var left: [String] = []
        for source in sources where !source.rules.isEmpty {
            let block = ["", "\(source.label):"] + source.rules.map { "[\($0.id)] \($0.text)" }
            if !left.isEmpty || (lines + block).joined(separator: "\n").utf8.count > maxBytes {
                // A repo file is read at the project's commit, never the agent's own branch (the 4.0 audit).
                switch (source.kind, set.commit) {
                case (.repo, let commit?): left.append("`git show \(commit):\(source.path)` (\(source.label))")
                case (.repo, nil): continue
                default: left.append(source.path)
                }
            } else {
                lines += block
            }
        }
        if !left.isEmpty {
            lines += ["", "More rules than fit here: read them yourself in " + left.joined(separator: ", ") + "."]
        }
        return MissionTools.withoutSecrets(lines.joined(separator: "\n"))
    }

    /// The rule a reviewer's note names: `[you.reviewer.3]` anywhere in it. Nil for `[own call]` or none, and for an
    /// id the set doesn't hold (a reviewer can't invent one).
    static func cited(in note: String, set: RuleSet) -> Rule? {
        var rest = Substring(note)
        while let open = rest.firstIndex(of: "[") {
            let after = rest[rest.index(after: open)...]
            guard let close = after.firstIndex(of: "]") else { return nil }
            if let rule = set.rule(String(after[..<close]).trimmingCharacters(in: .whitespaces)) { return rule }
            rest = after[after.index(after: close)...]
        }
        return nil
    }

    // MARK: Saving a rule (M3.2)

    /// A When / Then / Except rule the person said yes to, as one line of a role file.
    struct Offer: Equatable, Sendable {
        var when: String
        var then: String
        var except: String?

        var line: String {
            let w = Self.clean(when), t = Self.clean(then)
            var out = "When \(w), \(t)."
            if let e = except.map(Self.clean), !e.isEmpty { out += " Except \(e)." }
            return out
        }

        /// One line, no list or heading marks a file would read as structure, no closing period (the line adds it).
        static func clean(_ text: String) -> String {
            var t = text.components(separatedBy: .newlines).joined(separator: " ")
                .trimmingCharacters(in: .whitespaces)
            while let first = t.first, "-*#+>".contains(first) { t = String(t.dropFirst()).trimmingCharacters(in: .whitespaces) }
            while t.hasSuffix(".") { t.removeLast() }
            return t
        }

        var isComplete: Bool { !Self.clean(when).isEmpty && !Self.clean(then).isEmpty }
    }

    /// A rule already in the file that starts with the same When, so the person picks one (Coral asks instead of
    /// trusting the order, because models pick between conflicting rules at random).
    static func conflict(_ offer: Offer, existing: [String]) -> String? {
        let key = "when " + Offer.clean(offer.when).lowercased() + ","
        return existing.first { $0.lowercased().hasPrefix(key) && $0 != offer.line }
    }

    /// The file's text with the rule added: a new file gets a short header first.
    static func adding(_ offer: Offer, to text: String?, role: MissionRole) -> String {
        var out = text ?? header(role)
        if !out.isEmpty, !out.hasSuffix("\n") { out += "\n" }
        return out + "- " + offer.line + "\n"
    }

    static func header(_ role: MissionRole) -> String {
        "# \(role.title) rules\n\n<!-- Coral hands each line below to the \(role.rawValue) it starts. One rule per line, "
            + "starting with \"- \". -->\n\n"
    }

    // MARK: Trust (M6.2)

    /// What happened to a role's work, each counted once, for the week-over-week numbers.
    enum Event: String, Sendable {
        case noteActed, noteSkipped, sentBack, reverted
    }

    struct Week: Equatable, Sendable {
        var acted = 0
        var notes = 0
        var sentBack = 0
        var reverts = 0
    }

    /// This week (the last 7 days up to `now`) and the week before, from dated events.
    static func trust(_ events: [(Event, Date)], now: Date) -> (this: Week, last: Week) {
        var this = Week(), last = Week()
        let day: TimeInterval = 86_400
        for (event, at) in events {
            let age = now.timeIntervalSince(at)
            guard age >= 0, age < 14 * day else { continue }
            if age < 7 * day { add(event, to: &this) } else { add(event, to: &last) }
        }
        return (this, last)
    }

    private static func add(_ event: Event, to week: inout Week) {
        switch event {
        case .noteActed: week.acted += 1; week.notes += 1
        case .noteSkipped: week.notes += 1
        case .sentBack: week.sentBack += 1
        case .reverted: week.reverts += 1
        }
    }
}
#endif
