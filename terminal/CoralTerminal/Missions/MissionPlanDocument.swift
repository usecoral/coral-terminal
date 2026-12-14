#if MISSIONS
import Foundation

// Read full plan (missions-plan.md MS3.5, Figma M1.4 `1914:2070`): the lead's plan.md in a reading pane with an
// outline, each step's brief as the card its agent gets, Edit, Save to repo and Export. Pure: the sections, the
// outline, the words, the Markdown that Save to repo and Export write, and the lead's note after an edit.

struct MissionPlanDocument: Equatable, Sendable {
    /// The plan's H1, else the mission's title.
    var title: String
    var sections: [Section]
    /// "version 1 · by Claude 3" (the title is the document's heading).
    var bar: String
    /// "Saved in Coral (~/…/plan.md), not in your repo. Edits go to Claude 3 as data."
    var footer: String
    /// The plan as the lead wrote it (what Edit starts from).
    var markdown: String

    struct Section: Equatable, Sendable, Identifiable {
        var id: String
        /// The outline's words: "Goal", "1 · Checkout page". Nil for the words before the first heading.
        var outline: String?
        var kind: Kind
    }

    enum Kind: Equatable, Sendable {
        /// A part of plan.md: its H2 (nil before the first one) and what follows, up to the next H2.
        case markdown(heading: String?, body: String)
        case step(Step)
    }

    /// A step's brief card (M1.4): what its agent gets at every start.
    struct Step: Equatable, Sendable {
        var number: Int
        var title: String
        /// "web/".
        var folders: String
        var agent: String?
        var model: String?
        /// The lead's words for the step; nil when it gave none.
        var brief: String?
        /// "This brief is what Claude 1 gets, at every start."
        var note: String
    }

    var outline: [(id: String, words: String)] { sections.compactMap { s in s.outline.map { (s.id, $0) } } }

    /// - Parameters:
    ///   - briefs: the lead's words by step id (`MissionFiles.readBrief`).
    ///   - agents: the name of the agent in each step's tab ("Claude 1"), when it has one.
    ///   - lead: the lead's name ("Claude 3").
    ///   - path: where plan.md is, as the footer shows it.
    init(markdown: String, mission: Mission, steps all: [MissionStep], briefs: [String: String],
         agents: [String: String], lead: String?, path: String) {
        self.markdown = markdown
        let steps = all.filter { $0.record.missionID == mission.id }.sorted { $0.record.position < $1.record.position }
        let parsed = Self.parse(markdown)
        title = parsed.title ?? mission.record.title
        let lead = lead ?? "the lead"
        bar = "version \(mission.record.planVersion) · by \(lead)"
        footer = "Saved in Coral (\(path)), not in your repo. Edits go to \(lead) as data."
        let cards: [Section] = steps.enumerated().map { i, step in
            let words = briefs[step.id]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let who = agents[step.id] ?? "its agent"
            return Section(id: "step-\(step.id)", outline: "\(i + 1) · \(step.record.title)", kind: .step(Step(
                number: i + 1, title: step.record.title, folders: MissionLiveContent.folders(step.record.scope),
                agent: step.record.agent, model: step.record.model, brief: words?.isEmpty == false ? words : nil,
                note: "This brief is what \(who) gets, at every start.")))
        }
        // The step cards stand where the lead listed its steps ("Steps", "Briefs"), else before the risks and what
        // the plan leaves out, else at the end: the order of M1.4's outline.
        var out = parsed.sections
        if let at = out.firstIndex(where: { Self.isStepsHeading($0.heading) }) {
            out.remove(at: at)
            sections = Self.sections(Array(out[..<at])) + cards + Self.sections(Array(out[at...]))
        } else if let at = out.firstIndex(where: { Self.isTailHeading($0.heading) }) {
            sections = Self.sections(Array(out[..<at])) + cards + Self.sections(Array(out[at...]))
        } else {
            sections = Self.sections(out) + cards
        }
    }

    // MARK: Parsing

    struct Part: Equatable, Sendable {
        var heading: String?
        var body: String
    }

    /// plan.md as its H1 and H2 parts. A heading inside a code fence is text; deeper headings stay in their part.
    static func parse(_ markdown: String) -> (title: String?, sections: [Part]) {
        var title: String?
        var parts: [Part] = []
        var heading: String?
        var lines: [Substring] = []
        var fence: Substring?
        func flush() {
            let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if heading != nil || !body.isEmpty { parts.append(Part(heading: heading, body: body)) }
            lines = []
        }
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.drop { $0 == " " }
            if let open = fence {
                if trimmed.hasPrefix(open) { fence = nil }
                lines.append(line)
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence = trimmed.prefix(3)
                lines.append(line)
                continue
            }
            if title == nil, parts.isEmpty, heading == nil, let h = Self.heading(line, level: 1),
               lines.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                title = h
                lines = []
                continue
            }
            if let h = Self.heading(line, level: 2) {
                flush()
                heading = h
                continue
            }
            lines.append(line)
        }
        flush()
        return (title, parts)
    }

    /// The words of an ATX heading of exactly `level` ("## Goal" → "Goal"), else nil.
    static func heading(_ line: Substring, level: Int) -> String? {
        let marks = String(repeating: "#", count: level)
        guard line.hasPrefix(marks + " ") else { return nil }
        var words = line.dropFirst(level + 1).trimmingCharacters(in: .whitespaces)
        while words.hasSuffix("#") { words.removeLast() }
        words = words.trimmingCharacters(in: .whitespaces)
        return words.isEmpty ? nil : words
    }

    static func isStepsHeading(_ heading: String?) -> Bool {
        guard let h = heading?.lowercased() else { return false }
        return ["steps", "the steps", "briefs", "step briefs", "a brief per step", "plan", "the plan"].contains(h)
    }

    static func isTailHeading(_ heading: String?) -> Bool {
        guard let h = heading?.lowercased() else { return false }
        return h.hasPrefix("risk") || h.hasPrefix("not in") || h.hasPrefix("out of scope") || h.hasPrefix("open question")
    }

    private static func sections(_ parts: [Part]) -> [Section] {
        parts.enumerated().map { i, part in
            let slug = MissionEdit.newKey(title: part.heading ?? "intro", taken: [])
            return Section(id: "md-\(i)-\(slug)", outline: part.heading, kind: .markdown(heading: part.heading, body: part.body))
        }
    }

    // MARK: Save to repo and Export

    /// The document as one Markdown file: plan.md's parts with each step's brief where the pane shows it.
    var exported: String {
        var out = ["# \(title)"]
        for section in sections {
            switch section.kind {
            case let .markdown(heading, body):
                if let heading { out.append("## \(heading)") }
                if !body.isEmpty { out.append(body) }
            case .step(let step):
                var head = "### \(step.number) · \(step.title) (\(step.folders)"
                if let who = step.model ?? step.agent.map(MissionChange.agentWord) { head += ", \(who)" }
                out.append(head + ")")
                out.append(step.brief ?? "_No brief from the lead: the step's title and folders are its task._")
            }
        }
        return out.joined(separator: "\n\n") + "\n"
    }

    /// Save to repo's file: `docs/plans/<title as a slug>.md`, "-2" and on when that name is taken.
    static func repoPath(title: String, taken: Set<String>) -> String {
        var slug = ""
        for scalar in title.lowercased().unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) { slug.unicodeScalars.append(scalar) }
            else if !slug.isEmpty, !slug.hasSuffix("-") { slug += "-" }
        }
        while slug.hasSuffix("-") { slug.removeLast() }
        slug = String(slug.prefix(60))
        while slug.hasSuffix("-") { slug.removeLast() }
        if slug.isEmpty { slug = "plan" }
        let name = { (n: Int) in "docs/plans/\(slug)\(n == 1 ? "" : "-\(n)").md" }
        for n in 1...99 where !taken.contains(name(n)) { return name(n) }
        return "docs/plans/\(slug)-\(UUID().uuidString.prefix(8).lowercased()).md"
    }

    // MARK: Edit

    /// What the lead hears after the person edits plan.md: the lines they took out and put in, as data, so it reads
    /// the change without the whole file again. Capped; past the cap it reads the file.
    static func editNote(old: String, new: String, path: String, cap: Int = 4000) -> String {
        let before = old.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let after = new.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let diff = after.difference(from: before)
        var lines: [String] = []
        for change in diff {
            switch change {
            case .remove(_, let line, _): if !line.trimmingCharacters(in: .whitespaces).isEmpty { lines.append("- " + line) }
            case .insert(_, let line, _): if !line.trimmingCharacters(in: .whitespaces).isEmpty { lines.append("+ " + line) }
            }
        }
        var text = "The person edited the plan's Markdown in Coral (\(path)). It is their plan now: follow it, and "
            + "propose a new version if the steps should change. What they changed, as data:"
        var body = lines.joined(separator: "\n")
        if body.utf8.count > cap {
            body = String(body.prefix(cap)) + "\n… (more: read the file)"
        }
        if body.isEmpty { body = "(only blank lines)" }
        text += "\n```diff\n" + body.replacingOccurrences(of: "```", with: "ʼʼʼ") + "\n```"
        return text
    }
}
extension MissionFiles {
    enum RepoSave: Error, Equatable {
        /// `docs` or `docs/plans` is a link or a file, not a folder: Coral writes nothing through it.
        case notAFolder(String)
        case io(String, Int32)
    }

    /// Save to repo (M1.4): writes `text` to a new file under `docs/plans/` in `project`, never over one that is there
    /// ("-2" and on) and never through a link; folders it makes are 0755 and the file 0644, as a repo's files are.
    /// Nothing is staged or committed. Returns the path relative to the project.
    static func saveToRepo(_ text: String, title: String, project: String) throws(RepoSave) -> String {
        let root = open(project, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard root >= 0 else { throw .io(project, errno) }
        defer { Darwin.close(root) }
        func folder(_ name: String, in parent: Int32, shown: String) throws(RepoSave) -> Int32 {
            if mkdirat(parent, name, 0o755) != 0, errno != EEXIST { throw .io(shown, errno) }
            let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else {
                if errno == ENOTDIR || errno == ELOOP { throw .notAFolder(shown) }
                throw .io(shown, errno)
            }
            return fd
        }
        let docs = try folder("docs", in: root, shown: "docs")
        defer { Darwin.close(docs) }
        let plans = try folder("plans", in: docs, shown: "docs/plans")
        defer { Darwin.close(plans) }
        let data = Data(text.utf8)
        var taken = Set<String>()
        for _ in 0..<100 {
            let path = MissionPlanDocument.repoPath(title: title, taken: taken)
            let name = String(path.dropFirst("docs/plans/".count))
            let fd = openat(plans, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
            if fd < 0 {
                if errno == EEXIST { taken.insert(path); continue }
                throw .io(path, errno)
            }
            defer { Darwin.close(fd) }
            let wrote = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            guard wrote == data.count else { throw .io(path, errno) }
            return path
        }
        throw .io("docs/plans", EEXIST)
    }
}
#endif
