import CoralParts
import Darwin
import Foundation

/// P8.8 (decided 2026-11-24): what Coral does with a herdr share once it is read
/// (`HerdrShare`), in words the sheet and the cards show. No view here: the routing, the rows and the names, so tests
/// read them as they are.
enum HerdrBringIn {
    /// Whether this build brings things in at all: the read side and the build rooms are Debug-only for now, as the
    /// gallery's install is.
    static var isBuilt: Bool {
        #if MAKE_IT_YOURS
        true
        #else
        false
        #endif
    }

    /// D17.1b: "mira/t3" when `text` is a GitHub link to a repo, for ⌘K's top row; nil for anything else.
    static func gitHubRepo(_ text: String) -> String? {
        #if MAKE_IT_YOURS
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A link, not a word that happens to have a slash: it names github.com.
        guard trimmed.lowercased().contains("github.com/"), case .github(let owner, let repo, _)? = HerdrShare.input(trimmed) else { return nil }
        return "\(owner)/\(repo)"
        #else
        return nil
        #endif
    }

    /// The sheet's words (D17.1a).
    static let title = "Import"
    static let line = "A Coral or herdr mod or layout: a GitHub link, or a herdr folder or file."
    static let placeholder = "github.com/owner/repo"
    static let layoutNote = "A layout loads as it is."
    static let modNote = "A mod runs as it is, held to what you allow."
    /// D17.3c: only these agents can be closed in a build room (`BuildRoom.launch`).
    static let closable: [AgentKind] = [.claudeCode, .codex]

    /// What the agent reads first, as the card shows it: the first `count` lines that aren't blank.
    static func firstLines(_ recipe: String, count: Int = 3) -> [String] {
        Array(recipe.split(separator: "\n", omittingEmptySubsequences: true).map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.prefix(count)).map { PartFinding.plain($0, limit: 120) }
    }

    static func lineCount(_ recipe: String) -> Int { recipe.split(separator: "\n", omittingEmptySubsequences: false).count }

    /// IT WORKS CLOSED IN: the one place it may change, then what it can't reach.
    static let closedIn = (yes: "Its own new folder, for this mod only", no: ["Any file outside it", "Your home folder", "The internet"])
    /// IT WORKS CLOSED IN's first line for a set of mods built together.
    static let closedInSet = "Its own new folder, for these mods only"

    /// The recipe card's title: one mod by its name, a set by its count.
    static func recipeTitle(_ title: String, count: Int) -> String {
        count > 1 ? "Build \(count) mods from its recipe?" : "Build \(title) from its recipe?"
    }

    /// The layout card's one build button under NOT HERE YET (decided 2026-11-24): nil when nothing there can be built.
    /// One room builds at most `BuildGuard.modLimit`; past that the button says so, and the rest stay for a second press.
    static func buildButton(_ count: Int) -> String? {
        switch count {
        case ..<1: nil
        case 1: "Build it"
        case ...BuildGuard.modLimit: "Build the \(count) it needs"
        default: "Build \(BuildGuard.modLimit) of the \(count) it needs"
        }
    }

    /// D17.3c: no agent Coral can close in is on this Mac.
    static func noAgentTitle(_ agent: String) -> String { "\(agent) can't build this one" }
    static let noAgentLine = "A recipe from someone else is built only in a tab Coral can close in: Claude Code or Codex."

    #if MAKE_IT_YOURS
    /// Where a read goes next (D17, routing after Next).
    enum Route: Equatable {
        /// One layout that loads, and nothing else to choose: its card (Z3 with what it lacks).
        case layout(HerdrShare.Layout)
        /// Several things: a short list in the same sheet.
        case pick([Row])
        /// One herdr mod, and no layout: its card (D18.1a), or its recipe's when its code can't run here.
        case mod(HerdrShare.Mod)
        /// Nothing to bring in: why, in a card with OK (D17.4).
        case nothing(title: String, words: String)
    }

    /// A row of the pick list.
    enum Row: Equatable, Identifiable {
        case layout(HerdrShare.Layout)
        /// A layout file that didn't load, with why: listed, never offered.
        case refused(path: String, why: String)
        case mod(HerdrShare.Mod)

        var id: String {
            switch self {
            case .layout(let layout): "layout:" + layout.path
            case .refused(let path, _): "refused:" + path
            case .mod(let mod): "mod:" + mod.id
            }
        }

        var title: String {
            switch self {
            case .layout(let layout): layout.layout.map { $0.title ?? $0.name } ?? layout.path
            case .refused(let path, _): path
            case .mod(let mod): mod.title
            }
        }

        /// The row's second words.
        var detail: String {
            switch self {
            case .layout(let layout):
                let views = layout.views.count
                return "Layout · " + (views == 0 ? "Coral's own pieces" : views == 1 ? "1 view" : "\(views) views")
            case .refused(_, let why): return "Can't load: \(PartFinding.plain(why, limit: 120))"
            case .mod(let mod): return mod.recipe == nil ? "Mod" : "Mod · has a recipe"
            }
        }

        /// The row's button ("Use…", "Build…"); nil when it can't be chosen.
        var verb: String? {
            switch self {
            case .layout: "Use…"
            case .mod: "Run…"
            case .refused: nil
            }
        }
    }

    /// A Coral repo pasted here (mods with Coral's own manifest and no herdr mod), from GitHub: where Coral's install card
    /// fetches it from, at the commit read. Nil for anything else, which `route` answers.
    static func coralRepo(_ read: HerdrShare.Read) -> (owner: String, name: String, commit: String)? {
        // Coral's install card fetches a repo's root: a share in a folder of a repo isn't one it can install.
        guard read.mods.isEmpty, !read.coralMods.isEmpty, case .github(let owner, let name, let commit, _, "") = read.origin else { return nil }
        return (owner, name, commit)
    }

    static func route(_ read: HerdrShare.Read) -> Route {
        let loaded = read.layouts.filter { $0.layout != nil }
        let refused = read.layouts.filter { $0.layout == nil }
        // A mod a loaded layout places is offered on that layout's card (Build it), not on its own.
        let placed = Set(loaded.flatMap(\.views))
        let standalone = read.mods.filter { !placed.contains($0.id) }
        if loaded.count == 1, refused.isEmpty, standalone.isEmpty { return .layout(loaded[0]) }
        if loaded.isEmpty, refused.isEmpty, standalone.count == 1 { return .mod(standalone[0]) }
        let rows: [Row] = loaded.map(Row.layout) + refused.map { .refused(path: $0.path, why: $0.problem ?? "it can't be read") }
            + standalone.map(Row.mod)
        if rows.contains(where: { $0.verb != nil }) { return .pick(rows) }
        // Nothing that can be chosen.
        if read.isEmpty {
            let words = read.coralMods.isEmpty ? "\(read.origin.name) has no herdr layout or mod." : read.emptyWords ?? ""
            return .nothing(title: "Not a herdr repo", words: words)
        }
        if let first = refused.first {
            return .nothing(title: "Can't bring this in", words: HerdrShare.note(first.path, first.problem ?? "it can't be read"))
        }
        return .nothing(title: "Can't bring this in", words: "\(read.origin.name) has nothing Coral can bring in.")
    }

    // MARK: The layout card (D17.2a)

    /// "By @mira · from herdr · commit abc1234 · 3 views, 2 not here": who, from where, and what it lacks.
    static func subtitle(origin: HerdrShare.Origin, views: Int, missing: Int) -> String {
        var parts: [String] = [origin.owner.map { "By @\($0)" } ?? origin.name, "from herdr"]
        if let commit = origin.shortCommit { parts.append("commit \(commit)") }
        if views > 0 {
            let count = views == 1 ? "1 view" : "\(views) views"
            parts.append(missing == 0 ? count : "\(count), \(missing) not here")
        }
        return parts.joined(separator: " · ")
    }

    /// The right side of a row of NOT HERE YET for what can't be built; nil for one that can.
    static func why(_ missing: HerdrShare.Missing) -> String? {
        switch missing {
        case .buildable: nil
        case .noRecipe: "no recipe in this repo"
        case .herdrOwn: "herdr's own"
        case .notInRepo: "not in this repo"
        }
    }

    /// The right side of a NOT HERE YET row that can be built (the button under the box builds them all).
    static let buildableWords = "from its recipe"

    /// The line under NOT HERE YET, for how many of its rows can be built.
    static func notHereLine(buildable: Int) -> String {
        switch buildable {
        case ..<1: "Their places stay empty until they're here."
        case 1: "Their places stay empty until they're here. Build it hands the mod's recipe to your agent."
        default: "Their places stay empty until they're here. One agent builds them all from the recipe, in one tab."
        }
    }

    /// The mods of NOT HERE YET that the share has with a recipe and no agent is building yet, in the layout's order.
    static func buildable(_ missing: [HerdrShare.Missing], building: [String: String]) -> [HerdrShare.Mod] {
        missing.compactMap { item in
            if case .buildable(let mod) = item, building[mod.id] == nil { return mod }
            return nil
        }
    }

    /// What the agent of a set reads as `RECIPE.md`: the share's one recipe when every mod has the same, else each
    /// mod's own under a heading with the folder it is built in (`ids`, the room's, in the order of `mods`). Nil when a
    /// mod has none.
    static func setRecipe(_ mods: [HerdrShare.Mod], ids: [String]) -> String? {
        guard mods.count == ids.count, !mods.isEmpty, mods.allSatisfy({ $0.recipe != nil }) else { return nil }
        let recipes = mods.compactMap(\.recipe)
        if Set(recipes.map(\.path)).count == 1 { return recipes[0].text }
        // A recipe several mods share (the repo's, beside some mods' own) is said once, under all their folders.
        var order: [String] = []
        var folders: [String: [String]] = [:]
        var texts: [String: String] = [:]
        for (recipe, id) in zip(recipes, ids) {
            if folders[recipe.path] == nil { order.append(recipe.path) }
            folders[recipe.path, default: []].append("mods/\(id)/")
            texts[recipe.path] = recipe.text
        }
        return order.map { path in "# For \(folders[path, default: []].joined(separator: ", "))\n\n" + (texts[path] ?? "") }
            .joined(separator: "\n\n")
    }

    /// "Switched to Crew · 2 views not here yet": the toast after Use it (D17.5).
    static func switched(_ name: String, missing: Int) -> String {
        missing == 0 ? "Switched to \(name)" : "Switched to \(name) · \(missing == 1 ? "1 view" : "\(missing) views") not here yet"
    }

    // MARK: The recipe card (D17.3a)

    /// "By @mira on herdr · commit abc1234 · nothing of theirs runs".
    static func recipeLine(_ origin: HerdrShare.Origin) -> String {
        var parts = [origin.owner.map { "By @\($0) on herdr" } ?? "From \(origin.name)"]
        if let commit = origin.shortCommit { parts.append("commit \(commit)") }
        parts.append("nothing of theirs runs")
        return parts.joined(separator: " · ")
    }

    /// "Credit: remixed from @mira".
    static func creditLine(_ origin: HerdrShare.Origin) -> String {
        "Credit: remixed from " + (origin.owner.map { "@\($0)" } ?? origin.name)
    }

    // MARK: Names

    /// The id the mod is built under: the herdr mod's own when a Coral mod may take it and the person has none by it,
    /// else the first free `<id>-2` … `<id>-9`; nil when none is free.
    static func freeID(_ id: String, taken: (String) -> Bool) -> String? {
        let base = String(id.prefix(30))
        for candidate in [base] + (2...9).map({ "\(base)-\($0)" }) where isModID(candidate) && !taken(candidate) {
            return candidate
        }
        return nil
    }

    /// A Coral mod's id that a build room takes.
    static func isModID(_ id: String) -> Bool {
        BuildGuard.isModID(id) && PartFiles.isID(id) && !PartFiles.reservedIDs.contains(id) && !PartFiles.coralsIDs.contains(id)
    }

    /// Whether the config folder has anything by this mod's name (or its version set aside).
    static func hasMod(_ id: String, in folder: ConfigFolder) -> Bool {
        var info = stat()
        let mods = folder.url.appendingPathComponent(PartFiles.modsName, isDirectory: true)
        return [id, id + ".previous"].contains { lstat(mods.appendingPathComponent($0).path, &info) == 0 }
    }

    /// What the mod's `"remixedFrom"` says: `owner/repo` from GitHub, the folder's or the file's name from disk, each
    /// part made a plain id; the mod's own id when nothing else is one.
    static func credit(_ origin: HerdrShare.Origin, modID: String) -> String {
        func plain(_ text: String) -> String {
            let lowered = text.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }
            var slug = String(lowered).split(separator: "-").joined(separator: "-")
            if slug.count > 40 { slug = String(slug.prefix(40)) }
            while slug.hasSuffix("-") { slug.removeLast() }
            return slug
        }
        let said: String = switch origin {
        case .github(let owner, let repo, _, _, _): plain(owner) + "/" + plain(repo)
        case .folder(let name): plain(name)
        case .file(let name): plain((name as NSString).deletingPathExtension)
        }
        return PartManifest.isRemixedFrom(said) ? said : modID
    }

    /// Where a person reads a mod's code: the repo's folder at the commit read, or the folder on disk.
    static func code(_ mod: HerdrShare.Mod, local: URL?) -> URL? {
        switch mod.origin {
        case .github(let owner, let repo, let commit, _, _):
            var url = URLComponents()
            url.scheme = "https"
            url.host = "github.com"
            url.path = "/\(owner)/\(repo)/tree/\(commit)/\(mod.origin.folderPrefix)\(PartFiles.modsName)/\(mod.id)"
            return url.url
        case .folder: return local?.appendingPathComponent("\(PartFiles.modsName)/\(mod.id)", isDirectory: true)
        case .file: return nil
        }
    }

    /// Where a person reads a layout's mods' code (D18.2a): the repo's `mods/` at the commit read, or the folder on disk.
    /// `local`: the layout file on disk, `path` its place in the share.
    static func code(read: HerdrShare.Read, local: URL?, path: String) -> URL? {
        switch read.origin {
        case .github(let owner, let repo, let commit, _, _):
            var url = URLComponents()
            url.scheme = "https"
            url.host = "github.com"
            url.path = "/\(owner)/\(repo)/tree/\(commit)/\(read.origin.folderPrefix)\(PartFiles.modsName)"
            return url.url
        case .folder:
            guard var root = local else { return nil }
            for _ in path.split(separator: "/") { root.deleteLastPathComponent() }
            return root.appendingPathComponent(PartFiles.modsName, isDirectory: true)
        case .file: return nil
        }
    }

    /// The right side of a NOT HERE YET row whose code the share has, when it can be run (D18.2a).
    static let runnableWords = "in this repo"

    /// The line under NOT HERE YET when Run shows.
    static let runLine = "Their places stay empty until they're here. Coral reads their code first and asks once for all."

    /// The layout card's Run under NOT HERE YET (D18.2a): nil when the share has none of their code.
    static func runButton(_ count: Int) -> String? {
        switch count {
        case ..<1: nil
        case 1: "Run it\u{2026}"
        default: "Run the \(count) it needs\u{2026}"
        }
    }

    /// D18.2b's INSTEAD: what Build it does, in Coral's words.
    static let instead = "Your agent builds a Coral version from its recipe"
    static let insteadDetail = "In a closed-in tab: its own new folder, no home folder, no internet"

    /// D18.2b's title: "“Files” can't run in Coral".
    static func cantRunTitle(_ quoted: String) -> String { "\(quoted) can't run in Coral" }

    /// D18.2b's WHY: the reason, as a sentence of Coral's.
    static func cantRunWhy(_ why: String) -> String { why.prefix(1).uppercased() + why.dropFirst() + "." }

    /// The words of a card where none of a layout's mods can run, easy to scan: one reason said once when they all share
    /// it, with the names under it; else one line for each mod, its name first.
    static func cantRunList(_ rows: [(title: String, why: String)]) -> String {
        let reasons = Set(rows.map(\.why))
        if reasons.count == 1, let why = reasons.first, rows.count > 1 {
            return cantRunWhy(why) + "\n\n" + rows.map(\.title).joined(separator: ", ")
        }
        return rows.map { "\($0.title): \($0.why)." }.joined(separator: "\n")
    }

    /// "Clock can't run in Coral: it didn't draw in Coral."
    static func cantRun(_ title: String, _ why: String) -> String { "\(title) can't run in Coral: \(why)." }

    /// What to paste in Import to read the share `origin` names again, as it is now (its default branch, never the
    /// commit read then): a GitHub link, or the folder or file on disk. Nil for a file whose path isn't known.
    static func link(_ origin: HerdrShare.Origin, local: URL?) -> String? {
        switch origin {
        case .github(let owner, let repo, _, _, let at):
            return at.isEmpty ? "https://github.com/\(owner)/\(repo)" : "https://github.com/\(owner)/\(repo)/tree/HEAD/\(at)"
        case .folder, .file:
            return local?.path
        }
    }

    /// A GitHub page of the file read, at the commit read: "Show the file" for a share from GitHub, so a stranger's file
    /// is never opened from Coral's private copy.
    static func fileOnGitHub(_ origin: HerdrShare.Origin, path: String) -> URL? {
        guard case .github(let owner, let repo, let commit, _, _) = origin else { return nil }
        var url = URLComponents()
        url.scheme = "https"
        url.host = "github.com"
        url.path = "/\(owner)/\(repo)/blob/\(commit)/\(origin.folderPrefix)\(path)"
        return url.url
    }
    #endif
}
