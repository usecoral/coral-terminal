import CoralParts
import Foundation

/// One line of the consent card: a power from `mod.json`, in plain words or, for a command, exactly as it runs.
struct ModConsentRow: Equatable, Identifiable {
    /// The power as consent keeps it (`ModGrant.powerKeys`).
    let id: String
    /// "Read this project's git", or a command: the program's full pinned path, then its whole template.
    let text: String
    let isCommand: Bool
    /// "runs when it shows, then every minute", "it reads what this prints", "keeps running", "opens a tab", the
    /// domain for `net`.
    var detail: String?
    /// The amber line: the command runs with the person's login (`CommandRisk.amber`), or a read that can also send
    /// what it read out.
    var warning: String?
    /// Asked for since the person last said yes (Figma S3).
    var fresh = false
}

/// What the consent card says (P2.5, docs/36 §12.2): built only from the manifest Coral read and the programs it
/// pinned. Nothing the mod's README, description or code says reaches it.
enum ModConsentText {
    static let login = "Runs with your login"
    /// A quiet git read that prints file contents (`CommandRisk.showsContents`, O1.6b).
    static let showsFiles = "Can show what your files hold, .env and keys too"

    /// A command's amber line: its login, else file contents it can print.
    static func warning(_ run: PartPowers.Run) -> String? {
        if PartBroker.risk(of: run) == .amber { return login }
        return CommandRisk.showsContents(run) ? showsFiles : nil
    }
    static let sendsOut = "Can read and send it out"
    /// The amber line of reading a project's terminals, always (the user, 2026-11-14): no scrubbing promises otherwise.
    /// It also says the rest, always true: every mod may keep what it read (`localStorage`) and copy it on a press,
    /// so it can send it out (Lane F's review).
    static let seesSecrets = "Can see anything shown there, including secrets, keep it and send it out"
    /// K8's review (the lead, for the user's word): the conversations row with a way out says the same, since prompts
    /// hold what people paste, secrets too.
    static let seesSaid = "Can see anything said there, including secrets, keep it and send it out"
    /// The amber line of changing a project's files (docs/39 section 6.3): scripts, hooks and an agent's settings are
    /// files too. Pending the user's final word.
    static let changesWhatRuns = "Changed files can run code (scripts, hooks, agent settings)"
    /// `agents: ["send"]` (I3, D4): every send waits for the person's yes on Coral's own ask in the tab.
    static let sendsToAgents = "Send text to your agents, after you say yes each time"
    /// K10 (`agents.start`): the row and its quiet line.
    static let startsAgents = "Start agents in new tabs"
    static let startsAgentsDetail = "With your permission settings. A message it writes waits for your Start."

    /// SW (`agents: ["spinner"]`, docs/36 §6.2): not amber. The words are cleaned by Coral and shown only in Claude's own
    /// working line; the mod never writes any agent's settings.
    static let changesWords = "Change the words \(AgentAsk.agentName) shows while it works"
    /// SW2 (Figma SW2.1): what Claude's line would show, a still sample under the row. Only Coral's cleaned words
    /// (`SpinnerWords.clean`), the mod's file's, never an answer of an ask; nil when the file has none.
    struct WordsPreview: Equatable {
        /// The word drawn as Claude's line.
        var word: String
        /// The line under it: two more of its words, or how many it has and that nothing is asked.
        var line: String
    }

    static func preview(_ manifest: PartManifest) -> WordsPreview? {
        guard let spinner = manifest.spinner else { return nil }
        let words = SpinnerWords.clean(spinner.words, limit: SpinnerWords.fileMax)
        let asks = manifest.powers.agents.contains("ask") && !(spinner.ask ?? "").isEmpty
        guard let first = words.first else { return nil }
        if asks {
            let also = words.dropFirst().prefix(2)
            return WordsPreview(word: first, line: also.isEmpty ? freshWords : "Also: " + also.joined(separator: " \u{00B7} "))
        }
        return WordsPreview(word: first, line: (words.count == 1 ? "1 word" : "\(words.count) words") + " from its file \u{00B7} nothing is asked")
    }

    /// Under the row of a mod whose words all come from Coral's ask.
    static let freshWords = "Fresh words from your \(AgentAsk.agentName), asked by Coral"
    /// Drawn after the sample word, as Claude's own line has it: so it reads as Claude's line, not Coral's.
    static let previewTail = "(3s \u{00B7} \u{2193} 200 tokens)"

    /// SW2's YOUR YES COVERS.
    static let wordsCover = "\(AgentAsk.agentName) tabs show its words when they start. Off any time in Settings \u{203A} Mods."
    static func coverNote(_ scope: ModConsentAsk.Scope) -> String? {
        if scope.places.isEmpty { return "Every project, as Claude starts there." }
        return scope.someOnly ? "Other projects show Claude's own words." : "A new project gets them too."
    }

    /// Agent powers that act on nothing: an ask answers with text, the working words are only shown.
    static let quietAgentPowers: Set<String> = ["ask", "spinner"]

    /// K14 (`agents: ["ask"]`): the row names Claude, the only agent that answers (the user, 2026-11-16), always amber
    /// for the person's usage, and says the answer can leave when the mod has a way out (as K8's rows do).
    static let asksAgent = "Ask \(AgentAsk.agentName) with text it writes"
    static func asksAgentWarning(wayOut: Bool, reachesSites: Bool) -> String {
        let usage = "Uses your \(AgentAsk.agentName) usage"
        // A site it reaches can hand it prompts and take the answers: the person's agent working for the site (review).
        if reachesSites { return usage + "; a site it reaches can ask through it" }
        return usage + (wayOut ? " and can send the answer out" : "")
    }

    static func title(_ ask: ModConsentAsk) -> String {
        let name = "\u{201C}\(name(ask.manifest.name))\u{201D}"
        // SW2: asked when added, for every project at once: no project in the title.
        if ask.words != nil { return ask.fresh.isEmpty ? "Allow \(name)?" : "\(name) wants more" }
        return ask.fresh.isEmpty ? "Allow \(name) in \(ask.projectName)?" : "\(name) wants more in \(ask.projectName)"
    }

    /// The mod's name as the card prints it inside Coral's quotes: with no quote marks of its own, so a name can't
    /// close the quote and go on as Coral's words (`x” in web-app`).
    static func name(_ name: String) -> String {
        String(name.unicodeScalars.filter { !"\"\u{201C}\u{201D}\u{201E}\u{201F}\u{00AB}\u{00BB}\u{2033}\u{FF02}".unicodeScalars.contains($0) })
    }

    /// The one short line under the title (B2).
    static let line = "Read from its files, not from what the AI says."

    /// The line under the title with whose mod it is first (I3): "Made by Coral" only for a mod read from Coral's own
    /// bundle (`ModConsentAsk.bundled`), "Community mod" for every other.
    static func line(_ ask: ModConsentAsk) -> String {
        (ask.bundled ? "Made by Coral. " : "Community mod. ") + line
    }
    /// Beside the buttons (B2).
    static let note = "Asks again if it wants more."

    /// Every power, commands first, in the manifest's order. A power named twice is one power: it is listed once, so
    /// each row is one consent key and no two rows share one.
    static func rows(_ manifest: PartManifest, programs: [String: String], fresh: Set<String> = []) -> [ModConsentRow] {
        let powers = manifest.powers
        var rows: [ModConsentRow] = []
        for run in powers.runs {
            rows.append(ModConsentRow(id: ModGrant.powerKey(of: run, programs: programs), text: command(run, programs: programs),
                                      isCommand: true, detail: detail(run), warning: warning(run)))
        }
        // What it reads can leave the Mac: through a command, a site, an agent it sends text to or starts, or a link it
        // opens (docs/39 section 1.4).
        let sends = hasWayOut(powers)
        // Anything it reads that a link or a request could carry: terminals, conversations, files, git (branches,
        // commits, remotes) and the servers running.
        let readsOut = powers.reads.contains { ["screens", "transcripts", "git", "servers"].contains($0) || PartPowers.filesGlob($0) != nil }
        // K11: one row a domain, so a new one is marked new alone (S3). Amber with anything a request could carry: what
        // it reads, a command's output, what an agent or another mod hands it (the security review).
        // An ask's answer comes from the mod's own words, so it carries nothing of the person's (K14).
        let netCarries = readsOut || !powers.runs.isEmpty || powers.agents.contains { !quietAgentPowers.contains($0) }
            || !manifest.channels.subscribe.isEmpty
        for domain in powers.net {
            rows.append(ModConsentRow(id: "net\u{0}\(domain)", text: reach(domain), isCommand: false, warning: netCarries ? sendsOut : nil))
        }
        for what in powers.reads {
            let glob = PartPowers.filesGlob(what)
            let kind = glob == nil ? what : "files"
            // Projects and tabs stay a quiet line, even with a way out: titles are masked (the user, 2026-11-14).
            let warning = kind == "screens" ? seesSecrets : sends && kind == "transcripts" ? seesSaid : sends && kind == "files" ? sendsOut : nil
            // A glob is shown as written (docs/39 section 6.3).
            let text = (reads[kind] ?? "Read \(what)") + (glob.flatMap { $0 }.map { ": \($0)" } ?? "")
            rows.append(ModConsentRow(id: "reads\u{0}\(what)", text: text, isCommand: false, warning: warning))
        }
        for what in powers.writes {
            let glob = PartPowers.filesGlob(what).flatMap { $0 }
            rows.append(ModConsentRow(id: "writes\u{0}\(what)", text: "Change this project's files" + (glob.map { ": \($0)" } ?? ""),
                                      isCommand: false, warning: changesWhatRuns))
        }
        for what in powers.opens {
            // A link can carry what the mod read (docs/39 section 3.4).
            let row = what == "links"
                ? ModConsentRow(id: "opens\u{0}\(what)", text: "Open links in your browser", isCommand: false, warning: readsOut ? sendsOut : nil)
                : ModConsentRow(id: "opens\u{0}\(what)", text: "Open this project's files in their apps", isCommand: false)
            rows.append(row)
        }
        for what in powers.agents {
            // K10: quiet, not amber. Its reach is said by `hasWayOut` and "Run anything else" under It can't.
            switch what {
            case "send": rows.append(ModConsentRow(id: "agents\u{0}\(what)", text: sendsToAgents, isCommand: false))
            case "spinner": rows.append(ModConsentRow(id: "agents\u{0}\(what)", text: changesWords, isCommand: false))
            case "ask":
                rows.append(ModConsentRow(id: "agents\u{0}\(what)", text: asksAgent, isCommand: false,
                                          warning: asksAgentWarning(wayOut: hasWayOut(powers, countingAsks: false),
                                                                    reachesSites: !powers.net.isEmpty)))
            default: rows.append(ModConsentRow(id: "agents\u{0}\(what)", text: startsAgents, isCommand: false, detail: startsAgentsDetail))
            }
        }
        // macOS keeps what a notification says in Notification Center, so the card says so (K9). Notices in the window
        // need no power.
        if powers.notify {
            rows.append(ModConsentRow(id: "notify", text: "Post macOS notifications", isCommand: false,
                                      detail: "Notification Center keeps what they say"))
        }
        // Channels (docs/39 section 4.3): what other mods share can leave through this one (a copy on a press is
        // always a way out), and what this one reads reaches other mods. A channel is named for its publisher.
        for channel in manifest.channels.subscribe {
            let owner = PartFinding.plain(PartManifest.channelOwner(channel) ?? "?", limit: 64)
            rows.append(ModConsentRow(id: "subscribes\u{0}\(channel)",
                                      text: "Read what \(owner) shares in this project on \(PartFinding.plain(PartManifest.channelName(channel), limit: 64))",
                                      isCommand: false, warning: sendsOut))
        }
        if !powers.reads.isEmpty {
            for channel in manifest.channels.publish {
                rows.append(ModConsentRow(id: "publishes\u{0}\(channel)",
                                          text: "Shares what it reads with other mods on \(PartFinding.plain(PartManifest.channelName(channel), limit: 64))",
                                          isCommand: false))
            }
        }
        var seen = Set<String>()
        return rows.filter { seen.insert($0.id).inserted }.map { row in
            var row = row
            // New words, ask or mode (SW, F4) mark the working-words row as new.
            row.fresh = fresh.contains(row.id) || (row.id == "agents\u{0}spinner" && fresh.contains { $0.hasPrefix("spinner\u{0}") })
            return row
        }
    }

    /// Whether what the mod reads can leave the Mac through a power it declares: a command, a site, an agent it sends
    /// text to or starts, a link it opens, or a file it writes (docs/39 section 1.4). The clipboard is open to every mod
    /// on a press, so a channel's row is amber whatever this says.
    static func hasWayOut(_ powers: PartPowers) -> Bool {
        hasWayOut(powers, countingAsks: true)
    }

    /// `countingAsks`: an ask is a way out for what the mod reads (what it reads can go in the prompt, to the agent's
    /// service; the review round), but not for the ask's own answer.
    static func hasWayOut(_ powers: PartPowers, countingAsks: Bool) -> Bool {
        !powers.runs.isEmpty || !powers.net.isEmpty || powers.agents.contains { $0 != "spinner" && (countingAsks || $0 != "ask") }
            || powers.opens.contains("links")
            || !powers.writes.isEmpty
    }

    /// What it can't do, said only where it is true. A mod that runs any command, or drives an agent, has the person's
    /// rights through it, so it never says "Use the internet" or "Change files" under It can't (§12.2).
    /// An agent it sends text to or starts can run commands, use the internet and change files too, so it counts as
    /// a command here.
    static func cannot(_ powers: PartPowers) -> [String] {
        // An ask (K14) is no agent that acts: it answers with text, no tools.
        guard powers.runs.isEmpty, !powers.agents.contains(where: { !quietAgentPowers.contains($0) }) else { return ["Run anything else"] }
        var lines = ["Run commands"]
        // A link it opens reaches any site; an ask's text goes to the agent's service.
        if powers.net.isEmpty, !powers.opens.contains("links"), !powers.agents.contains("ask") { lines.append("Use the internet") }
        if powers.writes.isEmpty { lines.append("Change files") }
        // SW2: said only when it reads nothing of a project's code, git, terminals or agents' conversations.
        let readsCode = powers.reads.contains { ["files", "git", "transcripts", "screens"].contains($0) || PartPowers.filesGlob($0) != nil }
        if !readsCode { lines.append("Read your code or chats") }
        return lines
    }

    /// What VoiceOver says as the card comes up: the title, then both lists in full, the new ones first.
    static func spoken(_ ask: ModConsentAsk) -> String {
        let rows = rows(ask.manifest, programs: ask.programs, fresh: ask.fresh)
        func said(_ row: ModConsentRow) -> String { [row.text, row.detail, row.warning].compactMap { $0 }.joined(separator: ", ") }
        if !ask.fresh.isEmpty {
            let new = rows.filter(\.fresh).map(said).joined(separator: "; ")
            let still = rows.filter { !$0.fresh }.map(said).joined(separator: "; ")
            return "\(title(ask)). New: \(new).\(still.isEmpty ? "" : " Still: \(still).")" + covers(ask)
        }
        return "\(title(ask)). It can: \(rows.map(said).joined(separator: "; ")). It can't: \(cannot(ask.manifest.powers).joined(separator: ", "))." + covers(ask)
    }

    /// SW2: what VoiceOver says of YOUR YES COVERS.
    private static func covers(_ ask: ModConsentAsk) -> String {
        guard let scope = ask.words else { return "" }
        let which = scope.places.isEmpty ? "" : scope.someOnly ? " Some projects: \(scope.ticked.count)." : " All \(scope.places.count) projects."
        return " Your yes covers: \(wordsCover)" + which
    }

    // MARK: Pieces

    /// A `net` row (K11): "Reach github.com", or "Reach any address under githubusercontent.com" for `*.`.
    static func reach(_ domain: String) -> String {
        domain.hasPrefix("*.") ? "Reach any address under \(domain.dropFirst(2))" : "Reach \(domain)"
    }

    static let reads = [
        "git": "Read this project's git",
        "servers": "See your running servers",
        "files": "Read this project's files",
        "transcripts": "Read this project's agents' conversations",
        // K8: token counts only, no words: a quiet line.
        "usage": "See this project's agents' token use",
        "screens": "Read this project's terminals",
        "workspace": "Sees your projects and tabs",
    ]

    /// The program's full pinned path, then every word of the template as `mod.json` has it, slots with their types.
    /// A word that could read as two, or as quoting, is put in single quotes the way a shell would read it back
    /// (`'it'\''s here'`), so the line reads as exactly the words that run.
    static func command(_ run: PartPowers.Run, programs: [String: String]) -> String {
        var words = [quoted(programs[run.argv.program] ?? run.argv.program)]
        for element in run.argv.elements.dropFirst() {
            switch element {
            case .fixed(let word): words.append(quoted(word))
            case .slot(let slot): words.append("{\(slot.name):\(ArgvTemplate.typeText(slot.kind))}")
            }
        }
        if let stdin = run.stdin { words.append("< {\(stdin.name):\(ArgvTemplate.typeText(stdin.kind))}") }
        return words.joined(separator: " ")
    }

    static func quoted(_ word: String) -> String {
        let plain = !word.isEmpty && !word.unicodeScalars.contains {
            $0.properties.isWhitespace || $0.properties.generalCategory == .spaceSeparator || "'\"\\{}".unicodeScalars.contains($0)
        }
        return plain ? word : "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func detail(_ run: PartPowers.Run) -> String? {
        var parts: [String] = []
        if run.place == .tab { parts.append("opens a tab") }
        if run.mode == .job { parts.append("keeps running") }
        // What the data feed does (P2.8): a command with `every` runs with no press, when a view shows and then on its
        // clock, never faster and only while one is on screen; the mod reads what it prints.
        if let every = run.every { parts.append((run.whileOpen ? "runs while this project is open, then " : "runs when it shows, then ") + Self.every(every)) }
        if run.mode == .once, run.place == .background { parts.append("it reads what this prints") }
        // docs/39 section 2.4: once per tab, in its own folder (the project's or a worktree Coral made of it).
        if run.cwd == "tab" { parts.append("in each tab's folder or worktree") }
        // The lead's decision of 2026-11-14: a command a view may run in every project with a yes says so.
        if run.scope == "granted" { parts.append("in every project you allow") }
        let text = run.stdin != nil || run.argv.slots.contains { if case .text = $0.kind { true } else { false } }
        if text { parts.append("with text you or this mod writes") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func every(_ seconds: Int) -> String {
        switch seconds {
        case 60: "every minute"
        case 3600: "every hour"
        case let s where s % 3600 == 0: "every \(s / 3600) hours"
        case let s where s % 60 == 0: "every \(s / 60) minutes"
        default: "every \(seconds) s"
        }
    }
}

#if DEBUG
/// The sample cards of `-SampleModConsent` (renders only): a PR board that runs gh and a quiet git read, and the same
/// board once an edit added a push and a site.
enum ModConsentSample {
    static func ask(_ kind: String, project: String) -> ModConsentAsk? {
        let first = """
        { "argv": ["gh", "pr", "list", "--json", "number,title,statusCheckRollup", "--limit", "{limit:int 1..100}"], "every": "60s" },
        { "argv": ["git", "status", "--short"] }
        """
        let more = first + """
        , { "argv": ["git", "push", "origin", "{branch:branch}"] }
        """
        let json = { (runs: String, extra: String) in
            #"{ "id": "pr-board", "name": "PR board", "kind": "mod", "version": "1.1.0", "api": 1, "powers": { "runs": [\#(runs)], "reads": ["git"]\#(extra) } }"#
        }
        let programs = ["gh": "/opt/homebrew/bin/gh", "git": "/usr/bin/git"]
        guard let before = try? PartManifest.read(Data(json(first, "").utf8)),
              let after = try? PartManifest.read(Data(json(more, #", "net": ["api.github.com"]"#).utf8)) else { return nil }
        switch kind {
        case "github":
            // Coral's own GitHub mod as the bundle has it, its programs as this Mac would pin them.
            guard let source = try? BundledMods.read("github") else { return nil }
            var ask = ModConsentAsk(manifest: source.manifest, project: project, programs: ["gh": "/opt/homebrew/bin/gh"], fresh: [])
            ask.bundled = true
            return ask
        case "first":
            return ModConsentAsk(manifest: before, project: project, programs: programs, fresh: [])
        case "more":
            let fresh = ModGrant.powerKeys(of: after.powers, programs: programs).subtracting(ModGrant.powerKeys(of: before.powers, programs: programs))
            return ModConsentAsk(manifest: after, project: project, programs: programs, fresh: fresh)
        default:
            return nil
        }
    }
}
#endif
