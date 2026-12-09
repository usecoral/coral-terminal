import Foundation

/// Something wrong with a manifest that reading it as JSON can't catch. An error stops the Part from loading; a
/// warning shows in `coral parts check`.
public struct ManifestIssue: Equatable, Sendable, CustomStringConvertible {
    public enum Level: Sendable {
        case error, warning
    }

    public var level: Level
    public var message: String

    public var description: String { (level == .error ? "error: " : "warning: ") + message }
}

extension PartManifest {
    /// Where a Part may be put (docs/36 §10.2).
    public static let knownSlots: Set<String> = ["pane", "tab", "sidebar", "topbar", "tabbar", "floating", "statusbar", "window", "phone", "island"]
    public static let knownSurfaces: Set<String> = ["terminal", "phone", "island"]
    static let knownReads: Set<String> = ["git", "servers", "files", "transcripts", "screens", "workspace", "usage"]
    static let knownOpens: Set<String> = ["files", "links"]
    static let knownAgents: Set<String> = ["send", "start", "ask", "spinner"]
    /// The shortest time between two runs of a repeating command (§7.3).
    public static let everyFloor = 10

    /// Every rule a manifest must keep, in the order a person would fix them.
    public func issues() -> [ManifestIssue] {
        var found: [ManifestIssue] = []
        func error(_ message: String) { found.append(ManifestIssue(level: .error, message: message)) }
        func warning(_ message: String) { found.append(ManifestIssue(level: .warning, message: message)) }

        if !PartManifest.isID(id) { error("id \"\(id)\" must be lowercase letters, digits and dashes, as pr-board or you/pr-board") }
        if name.isEmpty || name.unicodeScalars.count > 60 || ArgvTemplate.hasHiddenCharacters(name) { error("name must be 1 to 60 plain characters") }
        // The name stands on the sheets it opens and beside its commands: it can't be Coral's own.
        if PartCheck.says(PartCheck.words(.string(name)), "coral") { error("name can't say Coral: that is whose the app is, not this") }
        if let author, author.name.isEmpty || author.name.unicodeScalars.count > 60 || ArgvTemplate.hasHiddenCharacters(author.name) {
            error("the author's name must be 1 to 60 plain characters")
        }
        if let phone, phone.view != "compact" { error("phone: the only view is \"compact\"") }
        if let remixedFrom, !PartManifest.isID(remixedFrom) { error("remixedFrom \"\(remixedFrom)\" is not a mod's id") }
        if let apiIssue { found.append(apiIssue) }
        for surface in surfaces where !PartManifest.knownSurfaces.contains(surface) { error("\"\(surface)\" is not a surface") }
        for slot in slots where !PartManifest.knownSlots.contains(slot) { error("\"\(slot)\" is not a slot") }
        for block in blocks.keys.sorted() where !PartManifest.isBlockName(block) {
            error("\"\(block)\" is not a block name, as coral/list or you/pr-card")
        }
        for channel in channels.publish + channels.subscribe where !PartManifest.isChannel(channel) {
            error("\"\(channel)\" is not a channel name, as pr-board/selected: the id of the mod that publishes it, then a name")
        }
        // A channel is its publisher's (docs/39 section 4.3): only the mod it is named for may publish on it.
        for channel in channels.publish where PartManifest.isChannel(channel) && PartManifest.channelOwner(channel) != id {
            error("\"\(channel)\" is another mod's channel: publish on \(id)/<name>")
        }
        if channels.publish.count > PartManifest.channelsMax || channels.subscribe.count > PartManifest.channelsMax {
            error("at most \(PartManifest.channelsMax) channels to publish and \(PartManifest.channelsMax) to subscribe to")
        }
        for (key, command) in keys.sorted(by: { $0.key < $1.key }) {
            if !ArgvTemplate.isName(key) { error("\"\(key)\" is not a command name") }
            if command.title.isEmpty || command.title.unicodeScalars.count > 60 || ArgvTemplate.hasHiddenCharacters(command.title) {
                error("the command \(key) needs a title of 1 to 60 plain characters")
            }
        }

        switch kind {
        case .block:
            // A block only draws what it is given (§7.4): powers stay in one place per Part.
            if !powers.isEmpty { error("a block has no powers of its own") }
            if !channels.publish.isEmpty || !channels.subscribe.isEmpty { error("a block has no channels of its own") }
            if !keys.isEmpty { error("a block has no key commands of its own") }
            for input in inputs.keys.sorted() where !ArgvTemplate.isName(input) { error("\"\(input)\" is not an input name") }
            // A tree names a block as author/name, so a block's id must be one.
            if PartManifest.isID(id), !PartManifest.isBlockName(id) { error("a block's id says whose it is, as you/\(id)") }
        case .part, .layout:
            if !inputs.isEmpty { error("only a block has inputs") }
            if !states.isEmpty { error("only a block has states") }
        }

        for value in powers.reads where !PartManifest.knownReads.contains(value) {
            if let glob = PartPowers.filesGlob(value), let glob {
                if let problem = PartManifest.globProblem(glob) { error("reads: \"\(value)\": \(problem)") }
            } else {
                error("reads: \"\(value)\" is not something a mod can read")
            }
        }
        for value in powers.writes where value != "files" {
            if let glob = PartPowers.filesGlob(value), let glob {
                if let problem = PartManifest.globProblem(glob) { error("writes: \"\(value)\": \(problem)") }
            } else {
                error("writes: \"\(value)\" is not something a mod can write")
            }
        }
        for value in powers.opens where !PartManifest.knownOpens.contains(value) { error("opens: \"\(value)\" is not something a mod can open") }
        for value in powers.agents where !PartManifest.knownAgents.contains(value) { error("agents: \"\(value)\" is not something a mod can do with agents") }
        spinnerIssues(error: error, warning: warning)
        for domain in powers.net { if let problem = NetRules.domainProblem(domain) { error("net: \"\(domain)\" \(problem)") } }
        if powers.net.count > NetRules.maxDomains { error("a mod declares at most \(NetRules.maxDomains) domains under net") }
        if powers.runs.count > 16 { error("a mod declares at most 16 commands") }
        for run in powers.runs {
            let program = run.argv.program
            if run.cwd != "project", run.cwd != "tab" { error("\(program): cwd is \"project\" or \"tab\"") }
            // A tab's folder is for a run that ends, in the background: a job or a tab of its own has no one tab.
            if run.cwd == "tab", run.mode != .once || run.place != .background { error("\(program): cwd \"tab\" is for a run that ends, in the background") }
            // Every project with a yes: only a data command (it repeats, ends, in the background), and one folder each.
            if run.scope == "granted", run.every == nil || run.mode != .once || run.place != .background {
                error("\(program): scope \"granted\" is for a command with every that ends, in the background")
            }
            if run.scope == "granted", run.cwd == "tab" { error("\(program): scope \"granted\" runs in each project's folder, not each tab's") }
            // While the project is open (I3): a data command only, like scope, and in one project at a time.
            if run.whileOpen, run.every == nil || run.mode != .once || run.place != .background {
                error("\(program): while \"open\" is for a command with every that ends, in the background")
            }
            if run.whileOpen, run.scope == "granted" { error("\(program): while \"open\" runs in its own project; scope \"granted\" doesn't go with it") }
            if let every = run.every {
                if every < PartManifest.everyFloor { error("\(program): every can't be under \(PartManifest.everyFloor)s") }
                if run.mode == .job { error("\(program): a job runs once and stays; it has no every") }
                if run.place == .tab { error("\(program): a command that opens a tab has no every") }
            }
            if run.mode == .job, run.place == .tab { error("\(program): a command is a job or opens a tab, not both") }
        }
        return found
    }

    /// Claude's working words (docs/36 §6.2): the power and the key go together, `ask` needs its own power, and the
    /// limits. A word the cleaning would drop is said as a warning: it is dropped wherever it is used.
    private func spinnerIssues(error: (String) -> Void, warning: (String) -> Void) {
        let power = powers.agents.contains("spinner")
        guard let spinner else {
            if power { error("agents: \"spinner\" needs a spinner key with words or ask") }
            return
        }
        if kind != .part { error("only a mod changes Claude's working words") }
        if !power { error("spinner needs \"spinner\" under powers.agents") }
        if spinner.words.isEmpty, spinner.ask == nil { error("spinner needs words, ask, or both") }
        if spinner.words.count > SpinnerWords.fileMax { error("spinner: at most \(SpinnerWords.fileMax) words") }
        if let ask = spinner.ask {
            if !powers.agents.contains("ask") { error("spinner.ask needs \"ask\" under powers.agents") }
            if ask.trimmingCharacters(in: .whitespaces).isEmpty || ask.count > SpinnerWords.askMax
                || ask.unicodeScalars.count > SpinnerWords.askMax * 4 {
                error("spinner.ask is 1 to \(SpinnerWords.askMax) characters")
            }
            if ArgvTemplate.hasHiddenCharacters(ask) { error("spinner.ask is one line of plain characters") }
        }
        for (index, drop) in SpinnerWords.drops(Array(spinner.words.prefix(SpinnerWords.fileMax))) {
            warning("spinner.words[\(index)] is never shown: \(drop)")
        }
    }

    /// What is wrong with the API version it was written for, if anything. One of `issues()`; the check reports it
    /// under its own rule.
    public var apiIssue: ManifestIssue? {
        switch PartsAPI.support(for: api) {
        case .current: nil
        case .previous: ManifestIssue(level: .warning, message: "api \(api) still runs, and stops with the next Coral")
        case .tooOld: ManifestIssue(level: .error, message: "api \(api) is older than this Coral runs; the mod needs an update")
        case .tooNew: ManifestIssue(level: .error, message: "api \(api) needs a newer Coral")
        }
    }

    /// Whether it may load: no errors.
    public var isValid: Bool { !issues().contains { $0.level == .error } }

    /// Whether `text` may stand in `"remixedFrom"`: what the check takes there, `name` or `author/name`.
    public static func isRemixedFrom(_ text: String) -> Bool { isID(text) }

    static func isID(_ text: String) -> Bool {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        return (1...2).contains(parts.count) && parts.allSatisfy(isSegment)
    }

    /// `author/name`: a block always says whose it is.
    static func isBlockName(_ text: String) -> Bool {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy(isSegment)
    }

    static func isSegment(_ text: Substring) -> Bool {
        guard let first = text.first, first.isASCII, first.isLowercase || first.isNumber, text.count <= 40, text.last != "-" else { return false }
        return text.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") }
    }

    /// Why a `files:<glob>` glob can't be granted, if it can't: it stays inside the project, relative, in plain
    /// characters (letters, digits, `-`, `_`, `.`, `/`, `*`, `?`), with no `..`, no empty part and no hidden part (a
    /// dotfile is never granted, docs/39 section 6.2), at most 200 characters.
    static func globProblem(_ glob: String) -> String? {
        guard !glob.isEmpty, glob.count <= 200 else { return "a glob is 1 to 200 characters, as docs/**" }
        guard glob.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_./*?".contains($0)) }) else {
            return "a glob is letters, digits and - _ . / * ?"
        }
        guard !glob.hasPrefix("/") else { return "a glob is inside the project: no / in front" }
        let parts = glob.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.dropLast().contains(where: \.isEmpty) else { return "a glob has no empty part (//)" }
        guard !parts.contains(where: { $0 == ".." || $0 == "." }) else { return "a glob stays inside the project: no . or .." }
        // A hidden part only written out (`files:.foo/**`, Lane E's review): no wildcard ever reaches one.
        guard !parts.contains(where: { $0.hasPrefix(".") && ($0.contains("*") || $0.contains("?")) }) else {
            return "a hidden file or folder is named in full, with no * or ?"
        }
        // The broker refuses every secret's name whatever the glob says; the clearest ones are said here already.
        guard !parts.contains(where: { let part = $0.lowercased(); return part.hasPrefix(".env") || [".git", ".ssh", ".aws", ".gnupg"].contains(part) }) else {
            return "a glob never names secrets or git's own folder"
        }
        return nil
    }

    /// At most this many channels under each of `publish` and `subscribe`.
    public static let channelsMax = 16

    /// `<id>/<name>`: the id of the mod that publishes it (`pr-board`, `you/pr-board`), then 1 to 4 names joined by
    /// dots (`selected`, `pr.selected`). At most 96 characters.
    static func isChannel(_ text: String) -> Bool {
        guard text.count <= 96, let owner = channelOwner(text), isID(owner) else { return false }
        let parts = text.dropFirst(owner.count + 1).split(separator: ".", omittingEmptySubsequences: false)
        return (1...4).contains(parts.count) && parts.allSatisfy { ArgvTemplate.isName(String($0)) }
    }

    /// The id of the mod a channel is named for: everything before its last `/`. Nil without one.
    public static func channelOwner(_ channel: String) -> String? {
        guard let slash = channel.lastIndex(of: "/") else { return nil }
        return String(channel[..<slash])
    }

    /// A channel's own name, after its owner's id (`selected` in `pr-board/selected`).
    public static func channelName(_ channel: String) -> String {
        channel.lastIndex(of: "/").map { String(channel[channel.index(after: $0)...]) } ?? channel
    }

    /// A host name, optionally `*.` in front for its subdomains. No scheme, port, path or address.
    public static func isDomain(_ text: String) -> Bool {
        let host = text.hasPrefix("*.") ? text.dropFirst(2) : Substring(text)
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, host.count <= 253, labels.last?.contains(where: \.isLetter) == true else { return false }
        return labels.allSatisfy { label in
            !label.isEmpty && label.count <= 63 && label.first != "-" && label.last != "-"
                && label.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") }
        }
    }
}
