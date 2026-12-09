import CoralParts
import Foundation

/// What D18.1a's card says (P8.9 S5c): Coral's own words about what Coral's reader read. Of the author's there is the
/// mod's name, held to Coral's rules (`HerdrShare.title`), each command's fixed words exactly as they run, and for what
/// is off a program's or a site's name in plain characters.
struct HerdrRunCard: Equatable {
    struct Row: Equatable, Identifiable {
        let id: Int
        /// The command, each word apart as a shell would read it back, a value as ‹what it is›.
        let text: String
        /// What VoiceOver says: the same without the marks.
        let spoken: String
        let detail: String
        let warning: String?
    }

    struct OffRow: Equatable, Identifiable {
        let what: String
        let why: String
        var id: String { what + "\u{0}" + why }
    }

    struct Place: Equatable, Identifiable {
        /// The project's real folder.
        let id: String
        let name: String
    }

    /// The row for `sees` (Figma D18.1a's words), and what it covers.
    static let seesText = "Show your projects and their tabs"
    static let seesDetail = "Names, folders, branches, running servers and how each agent is doing"

    /// Rows shown before the rest fold (the D18 notes).
    static let rowsShown = 5, offShown = 3, placesShown = 5

    var title: String
    var line: String
    var rows: [Row]
    /// It reads every project and its tabs (S3: herdr's spaces, agents, panes or terminals). Free in Coral, and said.
    var sees: Bool
    var off: [OffRow]
    var sentence: String
    /// The projects a yes can cover, the open one first.
    var places: [Place]
    /// The author's code where it can be read: the repo at the commit read, or the folder on disk.
    var code: URL?
    var codeWords: String
    /// Its recipe is there, so a Coral version can be built instead.
    var canBuild: Bool

    /// D18.2a (S6): a layout's mods by what they run. Empty for one mod's card (D18.1a).
    var groups: [Group] = []
    /// D18.2a's CAN'T RUN: the layout's mods that didn't pass, each with why and whether it can be built instead.
    var cantRun: [CantRow] = []
    /// How many mods the yes covers: 1 on D18.1a.
    var runCount = 1

    /// A layout's mods on one card (D18.2a), not one mod's.
    var isSet: Bool { !groups.isEmpty || !cantRun.isEmpty }
    /// The coral button's word.
    var button: String { isSet ? (runCount == 1 ? "Run 1 mod" : "Run \(runCount) mods") : "Run it" }

    /// Whether there is anything to choose projects for.
    var asksWhere: Bool { !rows.isEmpty && !places.isEmpty }

    init(title name: String, owner: String?, from: String, slot: String?, powers: HerdrPowers, places: [Place], code: URL?, codeFiles: Int, canBuild: Bool) {
        title = Self.ask(name)
        line = [owner.map { "By @\($0)" }, from, slot.map { "goes in the \($0)" }].compactMap { $0 }.joined(separator: " · ")
        let runs = powers.powers.runs
        sees = powers.powers.reads.contains("workspace")
        rows = runs.enumerated().map { index, run in
            Row(id: index, text: Self.command(run, spoken: false), spoken: Self.command(run, spoken: true),
                detail: run.every.map { "up to \(ModConsentText.every($0))" } ?? "from a press",
                warning: ModConsentText.warning(run))
        }
        var seen = Set<String>()
        off = powers.off.map { OffRow(what: Self.what($0), why: $0.why.rawValue) }.filter { seen.insert($0.id).inserted }
        sentence = Self.sentence(name, runs, sees: sees)
        self.places = places
        self.code = code
        codeWords = "\(code?.isFileURL == true ? "Show its folder" : "Read its code") · \(codeFiles == 1 ? "1 file" : "\(codeFiles) files")"
        self.canBuild = canBuild
    }

    /// D18.2a's row: mods that run the same programs, named together, with what they run in Coral's words; `rows` are
    /// the exact commands, shown when the row is opened (›).
    struct Group: Equatable, Identifiable {
        let id: String
        let names: String
        let detail: String
        let rows: [Row]
    }

    struct CantRow: Equatable, Identifiable {
        /// The mod's folder in the share.
        let id: String
        let title: String
        let why: String
        let canBuild: Bool
    }

    /// One of a layout's mods as Coral read it.
    struct SetMod {
        let id: String
        let title: String
        let powers: HerdrPowers
        var sees: Bool { powers.powers.reads.contains("workspace") }
    }

    /// D18.2a (P8.9 S6): every mod a herdr layout places that the share has, on one card with one yes. `mods` passed
    /// Coral's read and check; `cant` didn't. Mods are grouped by the programs they run; a command is one row only when
    /// it is the same run in every way (its risk with it), and a group says in its line whatever the yes lets it do:
    /// read your projects, run with your login, on a timer. What is off is said once with how many mods it touches.
    static func layout(_ name: String, owner: String?, from: String, mods: [SetMod], cant: [CantRow], places: [Place], code: URL?) -> HerdrRunCard {
        var card = HerdrRunCard(title: name, owner: owner, from: from, slot: nil, powers: HerdrPowers(), places: places, code: code,
                                codeFiles: 0, canBuild: false)
        card.title = "Run \(mods.count + cant.count == 1 ? "1 mod" : "\(mods.count + cant.count) mods") for \(quoted(name))?"
        card.line = [owner.map { "By @\($0)" }, from, "one yes for all"].compactMap { $0 }.joined(separator: " · ")
        card.codeWords = code?.isFileURL == true ? "Show the folder" : "Read the code"
        card.runCount = mods.count
        card.cantRun = cant
        card.sees = mods.contains(where: \.sees)

        // Every distinct run once, in the order first read.
        var runs: [PartPowers.Run] = []
        for mod in mods { for run in mod.powers.powers.runs where !runs.contains(run) { runs.append(run) } }
        card.rows = runs.enumerated().map { index, run in row(index, run) }

        // Grouped by the programs each mod runs, in the order the layout's mods come.
        var order: [String] = []
        var members: [String: [SetMod]] = [:]
        for mod in mods {
            let key = Array(Set(mod.powers.powers.runs.map(\.argv.program))).sorted().joined(separator: " ")
            if members[key] == nil { order.append(key) }
            members[key, default: []].append(mod)
        }
        card.groups = order.map { key in
            let group = members[key] ?? []
            let own = group.flatMap(\.powers.powers.runs)
            let rows = zip(runs, card.rows).filter { own.contains($0.0) }.map(\.1)
            return Group(id: key.isEmpty ? "none" : key, names: group.map { quoted($0.title) }.joined(separator: ", "),
                         detail: groupDetail(own, sees: group.contains(where: \.sees)), rows: rows)
        }

        // What is off, once each, with how many mods it touches.
        var offOrder: [OffRow] = []
        var touched: [String: Set<String>] = [:]
        for mod in mods {
            for off in mod.powers.off {
                let row = OffRow(what: what(off), why: off.why.rawValue)
                if touched[row.id] == nil { offOrder.append(row) }
                touched[row.id, default: []].insert(mod.id)
            }
        }
        card.off = offOrder.map { row in
            let count = touched[row.id]?.count ?? 1
            return count > 1 ? OffRow(what: "\(row.what), in \(count) mods", why: row.why) : row
        }
        card.sentence = setSentence(mods.count, mods.flatMap(\.powers.powers.runs), sees: card.sees)
        return card
    }

    /// A set's groups show their commands from the start when the card can hold them all (D18.1a's fold, at 5).
    var groupsOpen: Bool { rows.count <= Self.rowsShown }

    private static func row(_ index: Int, _ run: PartPowers.Run) -> Row {
        Row(id: index, text: command(run, spoken: false), spoken: command(run, spoken: true),
            detail: run.every.map { "up to \(ModConsentText.every($0))" } ?? "from a press",
            warning: ModConsentText.warning(run))
    }

    /// "git and gh": the programs, each once, a program Coral doesn't know by its kind.
    private static func programs(_ runs: [PartPowers.Run]) -> String {
        let names = runs.map(\.argv.program).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            .map { HerdrPowers.isKnown($0) ? $0 : "a program" }
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return names.count == 1 ? names[0] : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
    }

    /// "git, with your login, up to every 10 s; shows your projects and tabs": a group's line, everything its yes covers.
    static func groupDetail(_ runs: [PartPowers.Run], sees: Bool) -> String {
        let shows = sees ? "shows your projects and tabs" : nil
        guard !runs.isEmpty else { return [shows, "nothing to allow"].compactMap { $0 }.joined(separator: ", ") }
        var words = [programs(runs)]
        if runs.allSatisfy({ PartBroker.risk(of: $0) == .quiet }) { words.append("read only") }
        if runs.contains(where: { PartBroker.risk(of: $0) == .amber }) { words.append(ModConsentText.login.lowercased()) }
        if runs.contains(where: { PartBroker.risk(of: $0) == .quiet && CommandRisk.showsContents($0) }) { words.append("can show file contents") }
        if let every = runs.compactMap(\.every).min() { words.append("up to \(ModConsentText.every(every))") }
        return words.joined(separator: ", ") + (shows.map { "; " + $0 } ?? "")
    }

    static func setSentence(_ count: Int, _ runs: [PartPowers.Run], sees: Bool = false) -> String {
        let one = count == 1
        let stopped = one ? "Anything else it tries from a press is stopped, and you are told."
                          : "Anything else they try from a press is stopped, and you are told."
        let view = sees ? (one ? "draws your projects and tabs" : "draw your projects and tabs") : (one ? "draws its view" : "draw their views")
        guard !runs.isEmpty else {
            return (one ? "This one \(view) and runs nothing. " : "These \(count) \(view) and run nothing. ") + stopped
        }
        let distinct = runs.reduce(into: [PartPowers.Run]()) { if !$0.contains($1) { $0.append($1) } }
        let quiet = runs.allSatisfy { PartBroker.risk(of: $0) == .quiet }
        let what = distinct.count == 1 ? "1 \(programs(runs)) command" : "\(distinct.count) \(programs(runs)) commands"
        return (one ? "This one \(view) and may run " : "These \(count) \(view) and may run ") + what + (quiet ? ", read only," : "")
            + (one ? " while it shows. " : " while they show. ") + stopped
    }

    /// Projects of one name told apart by the folder they are in.
    static func apart(_ places: [Place]) -> [Place] {
        places.map { place in
            guard places.contains(where: { $0.name == place.name && $0.id != place.id }) else { return place }
            let parent = ((place.id as NSString).deletingLastPathComponent as NSString).lastPathComponent
            return Place(id: place.id, name: "\(place.name) (\(PartFinding.plain(parent, limit: 40)))")
        }
    }

    /// One command as the card shows it. A value is named by its type, never by what the author called it.
    static func command(_ run: PartPowers.Run, spoken: Bool) -> String {
        run.argv.elements.map { element in
            switch element {
            case .fixed(let word): return ModConsentText.quoted(word)
            case .slot(let slot): return spoken ? value(slot.kind) : "\u{2039}\(value(slot.kind))\u{203A}"
            }
        }.joined(separator: " ")
    }

    private static func value(_ kind: ArgvSlot.Kind) -> String {
        switch kind {
        case .int: "a number"
        case .branch: "a branch"
        case .pathInProject: "a file in the project"
        case .text: "text it writes"
        case .oneOf(let words): words.joined(separator: " or ")
        }
    }

    /// What is off, in plain words: a program or a site by its name, anything else in Coral's words.
    static func what(_ off: HerdrPowers.Off) -> String {
        switch off.why {
        case .files: return "Files"
        case .herdrCommands: return "herdr's commands"
        case .unreadable: return "Some of its code"
        case .address, .method, .domains: return "The internet"
        case .sockets: return "Raw connections"
        case .clipboard: return "The clipboard"
        case .keys: return "Shortcuts"
        case .tooMany: return "More commands"
        case .chosenProgram: return "A program"
        case .internet: return PartManifest.isDomain(off.what) ? off.what : "The internet"
        default: return HerdrPowers.isKnown(off.what) ? off.what : "A program"
        }
    }

    static func quoted(_ name: String) -> String { "\u{201C}\(ModConsentText.name(name))\u{201D}" }
    static func ask(_ name: String) -> String { "Run \(quoted(name)) from herdr?" }

    static func sentence(_ name: String, _ runs: [PartPowers.Run], sees: Bool = false) -> String {
        // The author's word for it, in Coral's quotes as on the consent card: it can't go on as Coral's sentence.
        let name = quoted(name)
        let view = sees ? "draws your projects and tabs" : "draws its view"
        guard !runs.isEmpty else { return "\(name) \(view) and runs nothing. A command it tries from a press is stopped, and you are told." }
        let stopped = "Any other command it tries from a press is stopped, and you are told."
        let what = runs.count == 1 ? "this command" : "these \(runs.count) commands"
        let quiet = runs.allSatisfy { PartBroker.risk(of: $0) == .quiet }
        return "\(name) may run \(what)\(quiet ? ", read only," : "") while it shows. \(stopped)"
    }

    /// What VoiceOver says as the card comes up: Coral's words and counts. The commands themselves are read row by row,
    /// so no fixed word of the author's runs on into Coral's sentence.
    var spoken: String {
        var words = ["\(title) \(line)."]
        let runs = rows.isEmpty ? nil : rows.count == 1 ? "run 1 command" : "run \(rows.count) commands"
        let will = [sees ? Self.seesText.lowercased() : nil, runs].compactMap { $0 }
        words.append("It will: " + (will.isEmpty ? "draw its view, nothing more" : will.joined(separator: ", ")) + ".")
        if isSet {
            words.append(groups.map { "\($0.names): \($0.detail)" }.joined(separator: ". ") + ".")
            if !cantRun.isEmpty { words.append("Can't run: \(cantRun.map(\.title).map(Self.quoted).joined(separator: ", ")).") }
        }
        if !off.isEmpty { words.append("Off in Coral: \(off.count).") }
        words.append("Your yes covers: \(sentence)")
        return words.joined(separator: " ")
    }
}
