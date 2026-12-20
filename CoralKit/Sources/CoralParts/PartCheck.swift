import CoralKit
import Foundation

/// One thing the check says about a Part (docs/36 §12.5), written for an agent to act on: where, how bad, which rule
/// and what to change.
public struct PartFinding: Equatable, Sendable, CustomStringConvertible {
    public enum Rule: String, Sendable, CaseIterable {
        /// `part.json` can't be read or breaks one of its rules.
        case manifest
        /// Written for an API version this Coral doesn't run, or soon won't.
        case api
        /// A block that is named, imported or drawn and that this Coral can't serve.
        case blocks
        /// Code the runner has no way to run: a timer, `fetch`, an import from elsewhere, no `view`.
        case code
        /// A power used and not declared (error), or declared and not used (warning).
        case powers
        /// Drawing it failed.
        case render
        /// Drawn, but over a budget of §8.3.
        case budget
        /// A node the renderer draws as nothing, or a block given the wrong inputs.
        case tree
        /// A control without a label, a picture without `alt`, a color that follows no theme.
        case a11y
        /// Words of Coral's own asks on something a person can press (§11.2).
        case lookalike
    }

    public var rule: Rule
    public var level: ManifestIssue.Level
    /// `view.js`, `part.json`, or the sample a draw was made with.
    public var file: String
    public var line: Int?
    public var message: String

    public init(_ rule: Rule, _ level: ManifestIssue.Level, file: String, line: Int? = nil, _ message: String) {
        self.rule = rule
        self.level = level
        self.file = PartFinding.plain(file, limit: 120)
        self.line = line
        self.message = PartFinding.plain(message, limit: 300)
    }

    /// Words from a Part end up in findings (a name it imported, what its code threw). Whoever reads them, a person or
    /// an agent, gets one line of plain text: no line break that could pass for another finding, nothing hidden.
    public static func plain(_ text: String, limit: Int) -> String {
        let kept = text.unicodeScalars.lazy.map { scalar -> Unicode.Scalar in
            scalar.properties.generalCategory == .control || scalar.properties.generalCategory == .lineSeparator
                || scalar.properties.generalCategory == .paragraphSeparator ? " " : scalar
        }.filter { $0.properties.generalCategory != .format }.prefix(limit + 1)
        var plain = String(String.UnicodeScalarView(kept))
        if plain.unicodeScalars.count > limit { plain = String(String.UnicodeScalarView(plain.unicodeScalars.prefix(limit))) + "…" }
        return plain
    }

    /// `view.js:12: error: powers: net.fetch needs "net" in mod.json`, the shape compilers print.
    public var description: String {
        "\(file)\(line.map { ":\($0)" } ?? ""): \(level == .error ? "error" : "warning"): \(rule.rawValue): \(message)"
    }
}

/// The check (docs/36 §12.5), for the rules that need nothing granted: the manifest, the API version, blocks, a static
/// look at the code, and what one draw per sample gave. It draws nothing itself: whoever has a runner hands in the
/// draws. The scan of the code helps an author; it guards nothing, since code can build a name at run time and the
/// broker checks every request anyway (§12.4).
///
/// Not here yet: contrast in each theme (needs the host's colors), a layout's required elements (P4.3), and the
/// publish-only rules (secrets, license: P8.2).
public struct PartCheck: Sendable {
    /// What drawing the Part once gave, with the data of one sample (or the live data).
    public struct Draw: Sendable {
        public enum Outcome: Sendable {
            case tree(PartNode)
            /// What the runner said went wrong.
            case failed(String)
        }

        /// The file findings are reported against: `sample/busy.json`, or `view.js` for the live data.
        public var source: String
        public var outcome: Outcome
        /// How long `view()` took.
        public var milliseconds: Double
        /// Where a failed draw's error was thrown, when the runner could tell: `lib/rows.js`, line 12.
        public var errorFile: String?
        public var errorLine: Int?

        public init(source: String = PartCheck.viewFile, outcome: Outcome, milliseconds: Double = 0, errorFile: String? = nil,
                    errorLine: Int? = nil) {
            self.source = source
            self.outcome = outcome
            self.milliseconds = milliseconds
            self.errorFile = errorFile
            self.errorLine = errorLine
        }
    }

    public static let manifestFile = "mod.json"
    public static let viewFile = "view.js"
    /// Every name a view may have, TypeScript first (plan P3.9): the runner turns `.ts`, `.tsx` and `.jsx` into
    /// JavaScript inside its sandbox.
    public static let viewFiles = ["view.tsx", "view.ts", "view.jsx", "view.js"]
    /// The modules a `.tsx` view imports its elements from, and the one its JSX becomes calls to.
    public static let jsxModules: Set<String> = ["coral/jsx", "coral/jsx-runtime"]
    /// What a mod acts through (docs/39 section 1.1): `run`, `localStorage`, `setShared`, files.
    public static let hostModule = "coral/host"

    /// A file place that needs no `reads` or `writes` grant: the mod's own `data` folder, a `picked:` folder or a
    /// `dropped:` file. Anything else is the project, as far as the check can tell (docs/39 section 6).
    static func isOwnPlace(_ place: String) -> Bool {
        place == "data" || place.hasPrefix("picked:") || place.hasPrefix("dropped:")
    }
    /// `view()` time (§8.3): over the first is a skipped frame, over the second the Part is stopped.
    public static let softMilliseconds = 8.0, hardMilliseconds = 50.0
    /// At most this many findings of one rule from one file; the rest are counted in a last line.
    static let perRule = 12

    /// The bytes of `part.json`.
    public var manifest: Data
    /// Every code file by its path inside the Part's folder (`view.js`, `lib/rows.js`).
    public var code: [String: String]
    /// The blocks that can be drawn: Coral's, plus the person's own.
    public var catalog: BlockCatalogIndex
    public var draws: [Draw]
    /// A Part on its way to other people fails on what is only a warning in your own (§9.5).
    public var shared: Bool

    public init(manifest: Data, code: [String: String], catalog: BlockCatalogIndex = CoralBlocks.catalog, draws: [Draw] = [],
                shared: Bool = false) {
        self.manifest = manifest
        self.code = code
        self.catalog = catalog
        self.draws = draws
        self.shared = shared
    }

    /// Everything found, in the order a person would fix it. A manifest that can't be read ends the check there:
    /// nothing else can be judged without it.
    public func findings() -> [PartFinding] {
        let parsed: PartManifest
        do {
            parsed = try PartManifest.read(manifest)
        } catch {
            return [PartFinding(.manifest, .error, file: PartCheck.manifestFile, PartCheck.reason(error))]
        }
        var found: [PartFinding] = []
        let api = parsed.apiIssue
        if let api { found.append(PartFinding(.api, api.level, file: PartCheck.manifestFile, api.message)) }
        for issue in parsed.issues() where issue != api {
            found.append(PartFinding(.manifest, issue.level, file: PartCheck.manifestFile, issue.message))
        }
        for missing in catalog.missing(for: parsed) {
            found.append(PartFinding(.blocks, .error, file: PartCheck.manifestFile, "\(missing) is not a block this Coral has"))
        }
        let scans = code.keys.sorted().map { (file: $0, scan: CodeScan(code[$0] ?? "", jsx: $0.hasSuffix(".tsx") || $0.hasSuffix(".jsx"))) }
        found += codeFindings(scans, manifest: parsed)
        // K3++: a view runs the mod's own commands as `<id>.<name>`; a block lists none, and one named as Coral's own
        // action is Coral's when a view runs it.
        let own = parsed.kind == .block ? [] : Set(parsed.keys.keys.map { parsed.id + "." + $0 })
        for name in own.sorted() where PartCheck.actions[name] != nil {
            found.append(PartFinding(.manifest, .warning, file: PartCheck.manifestFile,
                                     "keys: \(name) is one of Coral's actions, so a view's run of it is Coral's; its keys and ⌘K row still reach the mod"))
        }
        found += powerFindings(scans, powers: parsed.powers, own: own, id: parsed.id, spinner: parsed.spinner)
        for draw in draws { found += drawFindings(draw, manifest: parsed) }
        return PartCheck.capped(found)
    }

    /// What `coral-terminal parts check` prints: a line per finding, then the count; `ok` alone when there is nothing.
    public static func report(_ findings: [PartFinding]) -> String {
        guard !findings.isEmpty else { return "ok" }
        let errors = findings.count { $0.level == .error }
        let warnings = findings.count - errors
        let count = [errors > 0 ? "\(errors) error\(errors == 1 ? "" : "s")" : nil, warnings > 0 ? "\(warnings) warning\(warnings == 1 ? "" : "s")" : nil]
        return (findings.map(\.description) + [count.compactMap { $0 }.joined(separator: ", ")]).joined(separator: "\n")
    }

    /// A decoding error in the words `part.json`'s author would use.
    static func reason(_ error: Error) -> String {
        func path(_ context: DecodingError.Context) -> String {
            let keys = context.codingPath.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }
            return keys.isEmpty ? "" : keys.joined(separator: ".") + ": "
        }
        switch error {
        case DecodingError.keyNotFound(let key, let context): return path(context) + "\"\(key.stringValue)\" is missing"
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context), DecodingError.dataCorrupted(let context):
            return path(context) + context.debugDescription
        default: return "not a manifest Coral can read"
        }
    }

    private static func capped(_ found: [PartFinding]) -> [PartFinding] {
        var seen: Set<String> = [], counts: [String: Int] = [:], dropped: [String: (PartFinding, Int)] = [:], kept: [PartFinding] = []
        // Errors and warnings are counted apart, so a row of warnings never crowds out the error after them.
        for finding in found where seen.insert(finding.description).inserted {
            let group = "\(finding.rule.rawValue)\u{0}\(finding.file)\u{0}\(finding.level)"
            counts[group, default: 0] += 1
            if counts[group, default: 0] <= perRule { kept.append(finding) } else { dropped[group] = (finding, (dropped[group]?.1 ?? 0) + 1) }
        }
        for (finding, count) in dropped.values.sorted(by: { $0.0.description < $1.0.description }) {
            kept.append(PartFinding(finding.rule, finding.level, file: finding.file, "and \(count) more like these"))
        }
        return kept
    }
}

// MARK: The code

extension PartCheck {
    /// What a view has no way to call, and what to do in its place (§8.2).
    static let unavailable: [String: String] = [
        "fetch": "import { fetch } from \"coral/host\" and declare the domain under powers.net in mod.json",
        "XMLHttpRequest": "import { fetch } from \"coral/host\" and declare the domain under powers.net in mod.json",
        "WebSocket": "a mod has no connections of its own",
        "setTimeout": "time is the host's: export const every = \"1s\" and handle \"tick\" in onEvent",
        "setInterval": "time is the host's: export const every = \"1s\" and handle \"tick\" in onEvent",
        "setImmediate": "time is the host's: export const every = \"1s\" and handle \"tick\" in onEvent",
        "requestAnimationFrame": "the host runs motion: use transition on a node",
        "eval": "code is only what the files hold",
        "require": "use import",
        "importScripts": "use import",
        // K12a: herdr's `hc`. Machines are `data.ws.machines` (this Mac only yet); a mod never adds or logs in to one.
        "hc": "machines are data.ws.machines (subscribe: \"workspace\"), this Mac only yet; a mod never adds, removes or logs in to one",
    ]

    private func codeFindings(_ scans: [(file: String, scan: CodeScan)], manifest: PartManifest) -> [PartFinding] {
        var found: [PartFinding] = []
        guard let view = PartCheck.viewFiles.lazy.compactMap({ name in scans.first { $0.file == name } }).first else {
            // A mod that only changes Claude's working words draws nothing (docs/36 §6.2).
            if manifest.onlyChangesWords { return [] }
            return [PartFinding(.code, .error, file: PartCheck.viewFile, "there is no view.tsx or view.js")]
        }
        if !view.scan.exportsView {
            found.append(PartFinding(.code, .error, file: view.file, "\(view.file) exports no view: export function view(data) { … }"))
        }
        for (file, scan) in scans {
            for call in scan.calls where PartCheck.unavailable[call.name] != nil && !scan.defines(call.name) {
                found.append(PartFinding(.code, .error, file: file, line: call.line,
                                         "there is no \(call.name) in a mod: \(PartCheck.unavailable[call.name] ?? "")"))
            }
            for use in scan.uses {
                switch use.kind {
                case .dynamicImport:
                    found.append(PartFinding(.code, .error, file: file, line: use.line, "import(…) is not available: import at the top of the file"))
                case .importFrom:
                    if let finding = importFinding(use, in: file, manifest: manifest) { found.append(finding) }
                case .action, .subscribe, .run, .parse, .file, .list, .watch, .screen, .fetch, .transcript, .usage, .place: break
                }
            }
        }
        return found
    }

    /// An import resolves to a host module, one of the Part's own files, or a block `part.json` names (§8.2).
    private func importFinding(_ use: CodeScan.Use, in file: String, manifest: PartManifest) -> PartFinding? {
        let name = use.value
        if name == "coral/primitives" || PartCheck.jsxModules.contains(name) || name == PartCheck.hostModule { return nil }
        if name.hasPrefix("./") || name.hasPrefix("../") {
            guard let path = PartCheck.resolved(name, from: file) else {
                return PartFinding(.code, .error, file: file, line: use.line, "\(name) is outside this folder")
            }
            return PartCheck.module(path, in: code) == nil ? PartFinding(.code, .error, file: file, line: use.line, "there is no \(path)") : nil
        }
        // herdr's modules as Coral gives them: advice for an author of a Coral mod, never a block that must be named.
        guard PartManifest.isBlockName(name), !HerdrMod.bareModules.contains(name) else {
            return PartFinding(.code, .error, file: file, line: use.line,
                               "can't import \"\(name)\": only coral/primitives, coral/jsx, blocks, and this folder's own files as ./name.js")
        }
        if name.hasPrefix("coral/") {
            return catalog.block(name) == nil
                ? PartFinding(.blocks, .error, file: file, line: use.line, "\(name) is not a block this Coral has") : nil
        }
        return manifest.blocks[name] == nil
            ? PartFinding(.blocks, .error, file: file, line: use.line, "\(name) is imported and not named under blocks in mod.json") : nil
    }

    /// The file an import's path stands for, as the runner finds it: the path itself, or for `lib/rows.js` the same
    /// name in TypeScript (`lib/rows.ts`, `.tsx`, `.jsx`), as TypeScript's own imports are written.
    static func module(_ path: String, in code: [String: String]) -> String? {
        PartModules.resolve(path) { code[$0] != nil }
    }

    /// `./lib/rows.js` as seen from `file`, inside the Part's folder; nil when it climbs out.
    static func resolved(_ name: String, from file: String) -> String? {
        var parts = file.split(separator: "/").dropLast().map(String.init)
        for piece in name.split(separator: "/") {
            switch piece {
            case ".": continue
            case "..":
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            default: parts.append(String(piece))
            }
        }
        return parts.joined(separator: "/")
    }
}

// MARK: Powers

extension PartCheck {
    private enum Need: Hashable {
        case runs, net, notify, reads(String), agents(String), writes, opens(String)

        /// The line of `part.json` that grants it.
        var manifestLine: String {
            switch self {
            case .runs: "a command under powers.runs"
            case .net: "the domain under powers.net"
            case .notify: "\"notify\": true under powers"
            case .reads(let what): "\"\(what)\" under powers.reads"
            case .agents(let what): "\"\(what)\" under powers.agents"
            case .writes: "\"files\" under powers.writes"
            case .opens(let what): "\"\(what)\" under powers.opens"
            }
        }

        func isDeclared(in powers: PartPowers) -> Bool {
            switch self {
            case .runs: !powers.runs.isEmpty
            case .net: !powers.net.isEmpty
            case .notify: powers.notify
            // `files:<glob>` grants files too, narrowed (docs/39 section 6.1).
            case .reads(let what): powers.reads.contains(what) || (what == "files" && powers.reads.contains { $0.hasPrefix("files:") })
                // K8: reading the conversations covers their token use.
                || (what == "usage" && powers.reads.contains("transcripts"))
            case .agents(let what): powers.agents.contains(what)
            case .writes: powers.writes.contains { $0 == "files" || $0.hasPrefix("files:") }
            case .opens(let what): powers.opens.contains(what)
            }
        }
    }

    /// Every action (§6) and what it needs; nil needs nothing.
    private static let actions: [String: Need?] = [
        "tab.open": nil, "tab.focus": nil, "agent.focus": nil, "project.switch": nil, "mod.state.set": nil, "part.state.set": nil,
        "channel.publish": nil, "clipboard.write": nil,
        // A link can carry out what the mod read, so it is a power the card names (docs/39 section 3.4).
        "url.open": .opens("links"),
        // Coral's window actions a view may run (docs/39 section 3.2), free or after Coral's card.
        "tab.next": nil, "tab.previous": nil, "tab.back": nil, "tab.forward": nil, "tab.new": nil, "tab.rename": nil, "tab.pin": nil, "tab.move": nil,
        "tab.move.up": nil, "tab.move.down": nil, "tab.file": nil, "split.with": nil, "split.focus.left": nil,
        "split.focus.right": nil, "group.new": nil, "group.rename": nil, "group.toggle": nil, "group.tint": nil,
        "group.ungroup": nil, "group.branch": nil, "group.close": nil, "project.rename": nil, "project.color": nil,
        "project.jump": nil, "project.all": nil, "project.add": nil, "agent.new": nil, "agent.next": nil,
        "agent.previous": nil, "agents.order": nil, "terminal.new": nil, "terminal.home": nil, "window.overview": nil, "window.minimize": nil,
        "window.zoom": nil, "window.fullscreen": nil, "window.close": nil, "settings.open": nil, "look.appearance": nil, "look.theme": nil,
        "search.open": nil, "search.find": nil, "sidebar.toggle": nil, "sidebar.mode": nil, "sidebar.all": nil,
        "inspector.toggle": nil, "images.show": nil, "focus.toggle": nil, "move.undo": nil, "yours.pick": nil,
        "yours.ask": nil, "yours.show": nil, "yours.move": nil, "yours.floating": nil, "layout.choose": nil,
        "layout.use": nil,
        // K3+: a project's ⌃ place and removing one (after Coral's card), a look at a tab, the open tab's scroll,
        // hiding the app, a mod opened where the layout can hold it, the person's layout set whole.
        "project.move": nil, "project.remove": nil, "tab.peek": nil, "terminal.scroll": nil, "app.hide": nil,
        "yours.open": nil, "layout.set": nil,
        // K3++: herdr's keys screen (Settings › Keyboard shortcuts), What's new, closing the peek or the view's own panel.
        "app.help": nil, "app.whats_new": nil, "overlay.close": nil,
        // The person's Put away (herdr's settle): off the list, still running; and back.
        "tab.settle": nil, "tab.unsettle": nil,
        // AS9: Put away until a time, and back before it.
        "tab.snooze": nil, "tab.wake": nil,
        // K3+++: the open tab's text size, Coral's feedback sheet (opened empty), the open tab's find bar.
        "app.zoom_in": nil, "app.zoom_out": nil, "app.zoom_reset": nil, "app.feedback": nil, "terminal.search": nil,
        "layout.show": nil, "layout.hide": nil, "layout.toggle": nil, "layout.select": nil, "layout.resize": nil,
        // What a pane's header runs for the tab it sits on (L8; `tab.focus` is above).
        "tab.close": nil, "tab.changes": nil, "split.new": nil, "split.zoom": nil, "split.swap": nil, "split.separate": nil,
        "agent.face": nil,
        "notify": .notify, "command.run": .runs, "net.fetch": .net, "agent.send": .agents("send"), "agent.start": .agents("start"),
        "file.write": .writes, "file.open": .opens("files"),
        // Runs the view's `data` commands again now (P2.8).
        "data.refresh": .runs,
    ]

    /// The powers a `run(name, …)` from `coral/host` names, read by the scan as actions: a start (K10) and a mod's own
    /// text sent to an agent after Coral's ask (K10+; I3's offers come through `export function sends(data)`).
    static let runPowers: Set<String> = ["agent.start", "agent.send"]

    /// Every action name the check knows (§6, docs/39 section 3.2), for the app's own test against its registry.
    public static var knownActions: Set<String> { Set(actions.keys) }

    /// Every resource (§5.1) and what reading it needs.
    private static let resources: [String: Need?] = [
        "projects": nil, "tabs": nil, "agents": nil, "asks": nil, "usage": .reads("usage"), "theme": nil, "me": nil,
        "servers": .reads("servers"), "git": .reads("git"), "files": .reads("files"),
        "sessions.search": .reads("transcripts"), "sessions.messages": .reads("transcripts"),
        // docs/39 section 2: reading projects and tabs is free, and declared so the card can name it; the window in
        // focus and the app's own lists need nothing.
        "workspace": .reads("workspace"), "focus": nil, "app": nil,
    ]

    /// `own`: the mod's own key commands by the name a view runs them (`<id>.<name>`, K3++), which need nothing.
    private func powerFindings(_ scans: [(file: String, scan: CodeScan)], powers: PartPowers, own: Set<String> = [], id: String = "",
                               spinner: PartManifest.Spinner? = nil) -> [PartFinding] {
        var found: [PartFinding] = []
        var used: Set<Need> = [], ran: Set<Int> = []
        // Claude's working words (docs/36 §6.2) use their power, and Coral's ask for fresh ones uses `ask`, with no code.
        if spinner != nil { used.insert(.agents("spinner")) }
        if spinner?.ask != nil { used.insert(.agents("ask")) }
        func need(_ need: Need, for what: String, file: String, line: Int) {
            used.insert(need)
            if !need.isDeclared(in: powers) {
                found.append(PartFinding(.powers, .error, file: file, line: line, "\(what) needs \(need.manifestLine) in mod.json"))
            }
        }
        for (file, scan) in scans {
            for use in scan.uses {
                switch use.kind {
                case .action:
                    // An object of the Part's own may have an `action` key too, so an unknown name is only a warning.
                    guard let known = PartCheck.actions[use.value] else {
                        if own.contains(use.value) { continue }
                        found.append(PartFinding(.powers, .warning, file: file, line: use.line, "\"\(use.value)\" is not an action Coral has"))
                        continue
                    }
                    if let known { need(known, for: use.value, file: file, line: use.line) }
                case .subscribe:
                    guard let known = PartCheck.resources[use.value] else {
                        found.append(PartFinding(.powers, .warning, file: file, line: use.line, "\"\(use.value)\" is not something Coral has to read"))
                        continue
                    }
                    if let known { need(known, for: "reading \(use.value)", file: file, line: use.line) }
                case .run:
                    used.insert(.runs)
                    switch powers.entry(named: use.value) {
                    case .one(let index):
                        ran.insert(index)
                        // A data entry runs with no press: only what repeats on its own, as the card says (P2.8).
                        if use.inData, let refusal = PartPowers.dataRefusal(powers.runs[index]) {
                            found.append(PartFinding(.powers, .error, file: file, line: use.line, "\"\(use.value)\": \(refusal)"))
                        }
                    case .none:
                        found.append(PartFinding(.powers, .error, file: file, line: use.line,
                                                 "\"\(use.value)\" is not a command under powers.runs in mod.json\(ModData.declaredLine(powers))"))
                    case .several(let count):
                        // The broker runs nothing for words that reach two commands (§12.4).
                        found.append(PartFinding(.powers, .error, file: file, line: use.line,
                                                 "\"\(use.value)\" names \(count) commands under powers.runs: name one with more of its words"))
                    }
                case .parse:
                    // Any object of the mod's own may have a `parse` key: only one inside `data` is surely an entry's.
                    if ModData.Parse(rawValue: use.value) == nil {
                        found.append(PartFinding(.powers, use.inData ? .error : .warning, file: file, line: use.line,
                                                 "parse is \"json\", \"lines\" or \"text\"; with \"\(use.value)\" a data entry is not run"))
                    }
                case .file, .list, .watch:
                    // A data entry of the project's files (docs/39 section 6.1). One in the mod's own data folder, a
                    // picked folder or dropped files needs nothing: told by an `in` on the same line, as the guide
                    // writes them. A help, not a guard: the broker checks every read.
                    guard use.inData else { continue }
                    let elsewhere = scan.uses.contains { $0.kind == .place && $0.line == use.line && PartCheck.isOwnPlace($0.value) }
                    if !elsewhere { need(.reads("files"), for: "a \(use.kind) entry", file: file, line: use.line) }
                case .screen:
                    // What a project's terminals show (docs/39 section 7).
                    if use.inData { need(.reads("screens"), for: "a screen entry", file: file, line: use.line) }
                case .fetch:
                    // K11: an address one of the declared domains covers, https only (docs/39 section 13).
                    guard use.inData else { continue }
                    need(.net, for: "a fetch entry", file: file, line: use.line)
                    if !powers.net.isEmpty, case .failure(let refusal) = NetRules.address(use.value, domains: powers.net) {
                        found.append(PartFinding(.powers, .error, file: file, line: use.line, "fetch \"\(PartFinding.plain(use.value, limit: 80))\": \(refusal.reason)"))
                    }
                case .transcript:
                    // K8: the project's agents' conversations (docs/39 section 14).
                    if use.inData { need(.reads("transcripts"), for: "a transcript entry", file: file, line: use.line) }
                case .usage:
                    if use.inData { need(.reads("usage"), for: "a usage entry", file: file, line: use.line) }
                case .importFrom, .dynamicImport, .place: break
                }
            }
            // K11: `fetch` from coral/host reaches only what powers.net names.
            if scan.callsFetch { need(.net, for: "fetch", file: file, line: scan.fetchLine) }
            // K8: listing, reading and searching sessions from coral/host.
            for call in scan.sessionCalls { need(.reads("transcripts"), for: call.name, file: file, line: call.line) }
            // K14: asking the person's own agent.
            for call in scan.askCalls { need(.agents("ask"), for: call.name, file: file, line: call.line) }
            // K7: a file act in the project uses what the manifest declares for it. Only counted as used: whether
            // it is allowed is the broker's to judge at run time (its `in` may be worked out in code).
            for call in scan.projectFileCalls { used.insert(call.name == "writeFile" ? .writes : .reads("files")) }
            // K10: Coral builds every word of an agent's start from the person's permissions (docs/39 section 12.2.3).
            for problem in scan.startProblems {
                found.append(PartFinding(.powers, .error, file: file, line: problem.line, problem.what))
            }
            // K12a: only this Mac yet; `machine` is null on every project.
            for problem in scan.machineProblems {
                found.append(PartFinding(.code, .error, file: file, line: problem.line, problem.what))
            }
        }
        // Declared and never used: a card that asks for more than the Part does.
        func unused(_ what: String) {
            found.append(PartFinding(.powers, .warning, file: PartCheck.manifestFile, "\(what) is declared and never used"))
        }
        if !used.contains(.runs) {
            for run in powers.runs { unused(run.argv.fixedStart.joined(separator: " ")) }
        } else if !scans.contains(where: { $0.scan.uses.contains { $0.kind == .action && $0.value == "command.run" } }) {
            // `command.run` names its command at run time; without one, only what `data` runs is used.
            for index in powers.runs.indices where !ran.contains(index) { unused(powers.runs[index].argv.fixedStart.joined(separator: " ")) }
        }
        // A picture from a declared domain and the Terminal view block use `net` and `reads.screens` from the tree,
        // where this scan of the code doesn't look.
        if !powers.net.isEmpty, !used.contains(.net), !scans.contains(where: \.scan.namesAURL) { unused("net") }
        if powers.notify, !used.contains(.notify), !scans.contains(where: \.scan.callsNotify) { unused("notify") }
        var said: Set<String> = []
        // The window gives Coral's own pieces and their edited copies (P4.6 c) its words as data (`tabs`, `servers`):
        // for them `reads workspace` is what lets it, used with no subscription of their own.
        if StripExtra.windowFed.contains(id) { said.insert("workspace") }
        for what in powers.reads.map({ $0.hasPrefix("files:") ? "files" : $0 })
            where what != "screens" && !used.contains(.reads(what)) && said.insert(what).inserted { unused("reads \(what)") }
        for what in powers.agents where !used.contains(.agents(what)) { unused("agents \(what)") }
        if !powers.writes.isEmpty, !used.contains(.writes) { unused("writes files") }
        // Opening links is never called unused: `run("url.open", …)` names it in a way this scan doesn't read.
        if powers.opens.contains("files"), !used.contains(.opens("files")) { unused("opens files") }
        return found
    }

}

// MARK: A draw

extension PartCheck {
    /// What this Coral knows and doesn't draw yet. Empty since the sheets, the canvas, loops, menus and reordering
    /// were built (P2.3, Figma D10 and D11); kept so the next held thing has one place to be named.
    public static let heldPrimitives: Set<PartPrimitive> = []
    public static let heldProps: [String] = []
    /// What the host reads around any node (§9.1), a block's included: never one of the block's own inputs. `x` and
    /// `y` place a node on a canvas; `menu` is its right-click menu.
    public static let boxProps = ["padding", "width", "height", "grow", "fill", "radius", "stroke", "strokeWidth", "shadow", "blur",
                                  "opacity", "align", "decorative", "pointer", "transition", "gap", "menu", "x", "y",
                                  "tooltip", "onWheel", "onDrop", "dragFile"]
    /// What only a herdr mod's entry writes (P8.9 S2), so not in the guide: an `image`'s `tint`, herdr's `svg()` drawn
    /// as one color, a text's `family` and `lineHeight`, herdr's `font_family` and `line_height`, and an `input`'s
    /// `plain`, herdr's unstyled field.
    public static let herdrProps = ["tint", "family", "lineHeight", "plain"]
    /// Every prop name a node may carry: what the guide names, and what the tree itself holds (`key`, handlers).
    static let readProps: Set<String> = PartGuide.knownProps.union(boxProps).union(herdrProps)

    /// Padding the renderer reads: one number, or `{ top, bottom, leading, trailing, x, y }` of numbers. Anything else
    /// is dropped whole, or the key is: said, with the form that works.
    static func paddingProblem(_ padding: JSONValue) -> String? {
        let form = "padding is one number, or { top, bottom, leading, trailing, x, y }"
        switch padding {
        case .number: return nil
        case .object(let sides):
            let sideNames: Set = ["top", "bottom", "leading", "trailing", "x", "y"]
            let wrong = sides.filter { side in
                guard sideNames.contains(side.key), case .number = side.value else { return true }
                return false
            }.keys.sorted()
            guard let first = wrong.first else { return nil }
            return "padding has \"\(PartFinding.plain(first, limit: 40))\", which Coral doesn't read: \(form)"
        default:
            return "this padding is no padding Coral reads, so there is none: \(form)"
        }
    }

    /// The words of Coral's own asks and consent (§11.2), lowercased.
    public static let trustWords = ["allow", "deny", "wants to run", "turn on"]

    /// The trust word `text` says, if any: what the check flags, and what the renderer refuses outright on a
    /// sheet and in a menu, where a lookalike is closest to the real thing.
    public static func trustWord(in text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        let plain = words(.string(text))
        return trustWords.first { says(plain, $0) }
    }
    static let controls: Set<PartPrimitive> = [.button, .toggle, .input, .select, .editor]
    private static let colorProps = ["color", "fill", "stroke", "tint"]

    /// The colors inside a herdr box's `style`, `hover` and `active` (P8.9): its paint, its edge, its words'.
    static func boxColors(_ node: PartNode) -> [String] {
        ["style", "hover", "active"].flatMap { key -> [String] in
            guard case .object(let said)? = node[key] else { return [] }
            return [said["bg"], said["color"], said["borderColor"], said["border"]?["color"]].compactMap { $0?.string }
        }
    }

    private func drawFindings(_ draw: Draw, manifest: PartManifest) -> [PartFinding] {
        let root: PartNode
        switch draw.outcome {
        case .failed(let message):
            // The place the code threw at, when the runner could tell; the sample it was drawn with is said after it.
            guard let file = draw.errorFile else { return [PartFinding(.render, .error, file: draw.source, message)] }
            let with = draw.source == PartCheck.viewFile ? "" : " (drawn with \(draw.source))"
            return [PartFinding(.render, .error, file: file, line: draw.errorLine, message + with)]
        case .tree(let tree): root = tree
        }
        var found: [PartFinding] = []
        let limits = PartTreeLimits()
        if root.count > limits.nodes {
            found.append(PartFinding(.budget, .error, file: draw.source, "the tree has \(root.count) nodes; at most \(limits.nodes) are drawn"))
        }
        if draw.milliseconds > PartCheck.hardMilliseconds {
            found.append(PartFinding(.budget, .error, file: draw.source,
                                     "view() took \(Int(draw.milliseconds.rounded())) ms; it is stopped at \(Int(PartCheck.hardMilliseconds))"))
        } else if draw.milliseconds > PartCheck.softMilliseconds {
            found.append(PartFinding(.budget, .warning, file: draw.source,
                                     "view() took \(Int(draw.milliseconds.rounded())) ms; over \(Int(PartCheck.softMilliseconds)) a frame is skipped"))
        }
        // In your own Coral these are yours to live with; shared, they are someone else's problem.
        let soft: ManifestIssue.Level = shared ? .error : .warning
        func visit(_ node: PartNode, pressable: Bool) {
            var pressable = pressable
            if node.isBlock {
                if node.type == PartTree.cutType {
                    // Whoever read the tree already cut it to the limit (`PartTree.read`): say so, as §8.3 has it.
                    found.append(PartFinding(.budget, .error, file: draw.source,
                                             "the tree is over \(limits.nodes) nodes and was cut; what was dropped is not drawn"))
                } else {
                    if let block = catalog.block(node.type, in: manifest.blocks[node.type] ?? .any) {
                        var plain = node
                        for prop in PartCheck.boxProps + PartCheck.heldProps { plain.props[prop] = nil }
                        for problem in block.problems(withPanelNode: plain) { found.append(PartFinding(.tree, .error, file: draw.source, problem)) }
                    } else {
                        found.append(PartFinding(.blocks, .error, file: draw.source, "\(node.type) is not a block this Coral has"))
                    }
                }
            } else if let primitive = PartPrimitive(rawValue: node.type) {
                if PartCheck.heldPrimitives.contains(primitive) {
                    found.append(PartFinding(.tree, .warning, file: draw.source, "\(node.type) is not drawn yet in this Coral"))
                }
                if primitive == .stack, node["reorder"] != nil, node.children.contains(where: { ($0.key ?? "").isEmpty }) {
                    found.append(PartFinding(.tree, .error, file: draw.source, "reorder needs a key on every child, to say which one moved"))
                }
                if primitive == .sheet {
                    if PartCheck.words(node["title"]).isEmpty { found.append(PartFinding(.tree, .error, file: draw.source, "a sheet needs a title")) }
                    if (node["actions"]?.array ?? []).isEmpty {
                        found.append(PartFinding(.tree, .error, file: draw.source, "a sheet needs actions: the buttons that close it"))
                    }
                }
                if primitive == .chip {
                    let label = PartCheck.words(node["label"])
                    if label.isEmpty { found.append(PartFinding(.tree, .error, file: draw.source, "a chip needs its words")) }
                    if label.count > PartGuide.chipLabel {
                        found.append(PartFinding(.tree, .warning, file: draw.source, "a chip's words are cut at \(PartGuide.chipLabel) characters"))
                    }
                    if let tone = node["tone"]?.string, !PartGuide.chipTones.contains(tone) {
                        found.append(PartFinding(.tree, .warning, file: draw.source, "\"\(tone)\" is not a chip's tone: \(PartGuide.chipTones.joined(separator: ", "))"))
                    }
                }
                if primitive == .text, let frames = node["frames"] {
                    let count = frames.array?.compactMap(\.string).count ?? 0
                    if count < 2 { found.append(PartFinding(.tree, .warning, file: draw.source, "frames needs two words or more; the text stands still")) }
                    if count > PartFramesSpec.most {
                        found.append(PartFinding(.tree, .warning, file: draw.source, "frames: only the first \(PartFramesSpec.most) are shown"))
                    }
                }
                if primitive == .stack, node["list"] != nil, node["reorder"] == nil {
                    found.append(PartFinding(.tree, .warning, file: draw.source, "list names a list rows move between: it needs reorder too"))
                }
                if primitive == .editor {
                    for problem in PartEditorSpec.problems(node) { found.append(PartFinding(problem.rule, problem.rule == .lookalike ? soft : problem.level, file: draw.source, problem.message)) }
                }
                if PartCheck.controls.contains(primitive), PartCheck.words(node["label"]).isEmpty {
                    found.append(PartFinding(.a11y, soft, file: draw.source, "\("aeiou".contains(node.type.prefix(1)) ? "an" : "a") \(node.type) needs a label"))
                }
                if primitive == .image, PartCheck.words(node["alt"]).isEmpty, node["decorative"] != .bool(true) {
                    found.append(PartFinding(.a11y, soft, file: draw.source, "an image needs alt, or decorative: true"))
                }
            } else {
                found.append(PartFinding(.tree, .error, file: draw.source, "\"\(node.type)\" is not something Coral draws"))
            }
            // What the renderer would drop without a word (a misspelled prop, another tool's spelling of one): said,
            // so an agent learns why it shows nothing. A block's inputs are its own and checked above.
            if !node.isBlock {
                for prop in node.props.keys.sorted() where !PartCheck.readProps.contains(prop) {
                    found.append(PartFinding(.tree, .warning, file: draw.source,
                                             "\(node.type) has \"\(PartFinding.plain(prop, limit: 40))\", which no node has: Coral draws as if it weren't there"))
                }
            }
            let primitive = PartPrimitive(rawValue: node.type)
            if let padding = node["padding"], let problem = PartCheck.paddingProblem(padding) {
                found.append(PartFinding(.tree, .warning, file: draw.source, problem))
            }
            for prop in PartCheck.heldProps where node[prop] != nil {
                found.append(PartFinding(.tree, .warning, file: draw.source, "\(prop) on a node does nothing yet in this Coral"))
            }
            let colors = PartCheck.colorProps.compactMap { node[$0]?.string } + (node["colors"]?.array ?? []).compactMap(\.string)
                + (primitive == .box ? PartCheck.boxColors(node) : [])
            for color in colors where color.hasPrefix("#") {
                found.append(PartFinding(.a11y, soft, file: draw.source,
                                         "\(color) stays the same in Light, Dark and Increase Contrast: use a token, as text or accent"))
            }
            // What can be pressed: a control, or anything that answers a press or the pointer.
            if primitive.map(PartCheck.controls.contains) == true || primitive == .sheet || primitive == .chip || node["onPress"] != nil || node["action"] != nil
                || node["pointer"] == .bool(true) || node["onWheel"] != nil
                // A herdr box may say it is a button with no press of its own: VoiceOver reads it as one.
                || primitive == .box && node["role"]?.string == "button" {
                pressable = true
            }
            var said = pressable ? ["label", "text", "title", "line", "placeholder"].map { node[$0] } : []
            // A field's own words show as plainly as a label's (a herdr field has no chrome of Coral's around it).
            if primitive == .input || primitive == .editor { said.append(node["value"]) }
            // A tip shows beside the node wherever it sits, so its words are held as a press's are; a text's frames
            // are its words too, one at a time.
            said.append(node["tooltip"])
            // A block's `tip` (`coral/filter-chip`, `coral/small-button`) shows the same way.
            said.append(node["tip"])
            // A box's label is all VoiceOver says of it, in place of the words it shows: held whether or not it is pressed.
            if primitive == .box, !pressable { said.append(node["label"]) }
            // What Coral's tab strip says after each tab's title (P4.6 c): one that could pass for the tab's own state or
            // an ask is not shown, and the check says why.
            if node.type == "coral/strip-tabs" {
                for text in (node["extra"]?.array ?? []).compactMap({ $0["text"]?.string }) {
                    if let why = StripExtra.refusal(text) {
                        found.append(PartFinding(.lookalike, soft, file: draw.source,
                                                 "\"\(PartFinding.plain(text, limit: 60))\" is not shown after a tab's title: \(why)"))
                    }
                }
            }
            if pressable { said += (node["frames"]?.array ?? []).map { $0 } }
            // A menu's items, a sheet's buttons and fields and a picker's choices are pressed wherever they sit.
            for list in ["menu", "actions", "options", "fields"] {
                said += (node[list]?.array ?? []).flatMap { [$0.string.map(JSONValue.string), $0["label"], $0["title"]] }
            }
            for text in said.map(PartCheck.words) {
                if let word = PartCheck.trustWords.first(where: { PartCheck.says(text, $0) }) {
                    found.append(PartFinding(.lookalike, soft, file: draw.source,
                                             "\"\(PartFinding.plain(text, limit: 60))\" on something to press reads like one of Coral's own asks (\"\(word)\"): use other words"))
                }
            }
            for child in node.children { visit(child, pressable: pressable) }
        }
        visit(root, pressable: false)
        found += drawingFindings(root, file: draw.source, level: soft)
        for problem in PartEditorSpec.treeProblems(root) { found.append(PartFinding(.tree, .warning, file: draw.source, problem)) }
        return found
    }

    /// Letters of other alphabets that read as the Latin ones in Coral's trust words.
    private static let lookalikes: [Unicode.Scalar: Unicode.Scalar] = [
        "а": "a", "е": "e", "о": "o", "у": "y", "р": "p", "с": "c", "х": "x", "і": "i", "ѕ": "s", "ԁ": "d", "ӏ": "l", "ո": "n", "ԝ": "w",
        "α": "a", "ο": "o", "ν": "v", "ρ": "p", "τ": "t", "υ": "u", "ω": "w", "ı": "i",
    ]

    /// Text as a person would read it: compatibility forms and accents folded, hidden characters dropped, letters that
    /// only look Latin read as Latin, lowercased, one space between words. A help, not a guard (§11.2): letters
    /// spaced out, words split over several nodes and words in a picture all pass.
    static func words(_ value: JSONValue?) -> String {
        guard let text = value?.string else { return "" }
        let scalars = text.lowercased().decomposedStringWithCompatibilityMapping.unicodeScalars.lazy.filter {
            ![.format, .control, .nonspacingMark, .enclosingMark].contains($0.properties.generalCategory)
        }.map { lookalikes[$0] ?? $0 }
        return String(String.UnicodeScalarView(scalars)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// `text` as a person would read it (`words`): for anything of the host's that holds someone else's words to
    /// Coral's own, as a layout's title in the list of layouts.
    public static func readAs(_ text: String) -> String {
        words(.string(text))
    }

    /// Whether `text` holds `phrase` as whole words.
    static func says(_ text: String, _ phrase: String) -> Bool {
        var from = text.startIndex
        while let range = text.range(of: phrase, range: from..<text.endIndex) {
            let before = range.lowerBound == text.startIndex || !text[text.index(before: range.lowerBound)].isLetter
            let after = range.upperBound == text.endIndex || !text[range.upperBound].isLetter
            if before, after { return true }
            from = range.upperBound
        }
        return false
    }
}

// MARK: Reading code without running it

/// What a file of a Part's code names, found by reading its text: imports, actions, what `data` subscribes to and
/// runs, and calls to things a view doesn't have. Comments and strings are told apart from code; a regex literal is told by what stands
/// before it, and strings inside a template's `${…}` are not read.
struct CodeScan {
    struct Use: Equatable {
        enum Kind {
            /// `action: "url.open"`
            case action
            /// `subscribe: "agents"`
            case subscribe
            /// `run: "gh pr list"`
            case run
            /// `parse: "json"`, beside a `run` in `data`
            case parse
            /// `import … from "coral/primitives"`
            case importFrom
            /// `import("…")`
            case dynamicImport
            /// `file: "README.md"`, `list: "docs/*.md"`, `watch: "src/"`, `screen: "agents"`: data entries a gallery
            /// lane serves (docs/39 sections 6.1, 7.1)
            case file, list, watch, screen
            /// `fetch: "https://…"`: a data entry of a declared domain (K11)
            case fetch
            /// `transcript: "agents"`, `usage: "agents"`: the project's agents' conversations and token use (K8)
            case transcript, usage
            /// `in: "data"`, beside a `file`, `list` or `watch` entry
            case place
        }

        var kind: Kind
        var value: String
        var line: Int
        /// It sits inside `export const data = { … }`: a `run` or `parse` there is a data entry's.
        var inData = false
    }

    struct Call: Equatable {
        var name: String
        var line: Int
    }

    private(set) var uses: [Use] = []
    /// `name(` and `new name`, where nothing before it says whose `name` it is.
    private(set) var calls: [Call] = []
    private(set) var exportsView = false
    /// Whether any string in it is an http(s) address.
    private(set) var namesAURL = false
    /// Whether it calls `notify(…)` (K9): what `"notify": true` is for.
    private(set) var callsNotify = false
    /// Whether it calls `fetch(…)` imported from `coral/host` (K11), and the line of the first call.
    private(set) var callsFetch = false
    private(set) var fetchLine = 1
    /// K8: each call of `listSessions`, `readSession` or `searchSessions` from `coral/host`, first one of each.
    private(set) var sessionCalls: [Call] = []
    static let sessionNames = ["listSessions", "readSession", "searchSessions"]
    /// K14: a call of `ask` from `coral/host` (the person's own agent answers), first one.
    private(set) var askCalls: [Call] = []
    /// K7: each `readFile`, `writeFile` or `watchFolder` call from coral/host in the project (any `in` but the mod's
    /// own places, `PartCheck.isOwnPlace`, or none), which uses `reads` or `writes: files`.
    private(set) var projectFileCalls: [Call] = []
    /// K10: an `agent.start` or `tab.new` call that carries argv or a flag that turns the agent's asks off.
    private(set) var startProblems: [(line: Int, what: String)] = []
    /// K12a: a call that names a machine other than this Mac by its words (`on: "dev-box"`, `machine: "vps"`).
    private(set) var machineProblems: [(line: Int, what: String)] = []
    /// The acts that take herdr's machine, by the key each takes it under (`ModMachine`).
    static let machineKeys: [String: String] = ["command.run": "on", "project.add": "machine", "tab.new": "machine", "agent.start": "machine"]
    static let startArgvError = "Coral starts the agent itself, with your permission settings; argv isn't taken"
    /// Flags and modes that turn an agent's asks off: never in a start (docs/39 section 12, Decisions 2026-11-14).
    static let asksOff = ["--dangerously", "--yolo", "bypassPermissions", "--full-auto", "--allow-all-tools"]
    /// The code with every comment and every string's inside blanked, line breaks kept.
    private var masked: [UInt8] = []
    /// The names of `PartCheck.unavailable` this file makes its own thing of, which a call then means.
    private var defined: Set<String> = []
    /// As many uses and calls as one file is read for; the check caps what it reports far below this.
    static let limit = 2_000

    /// `jsx`: the file is a `.tsx` or `.jsx` (plan P3.9). A tag in an expression's place is read as JSX: its
    /// attributes' strings and `{…}` are what they are in code, the words between tags are no code and no string
    /// (an apostrophe in `<Text>Don't</Text>` opens nothing), and `</Text>` opens no regex.
    init(_ text: String, jsx: Bool = false) {
        let bytes = Array(text.utf8)
        masked = bytes
        var strings: [(start: Int, end: Int)] = []  // the quotes' own places
        var index = 0
        func blank(_ range: Range<Int>) {
            for i in range where masked[i] != UInt8(ascii: "\n") { masked[i] = UInt8(ascii: " ") }
        }
        // Where the reading is: code (with how many braces deep it is inside JSX), inside a tag, or between tags.
        enum Frame { case code(Int), tag(closing: Bool), text }
        var frames: [Frame] = [.code(0)]
        func isLetter(_ byte: UInt8) -> Bool { (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A) || byte == UInt8(ascii: "_") || byte == UInt8(ascii: "$") }
        while index < bytes.count {
            let byte = bytes[index], next = index + 1 < bytes.count ? bytes[index + 1] : 0
            switch frames[frames.count - 1] {
            case .text:
                if byte == UInt8(ascii: "<") {
                    frames.append(.tag(closing: next == UInt8(ascii: "/")))
                    index += next == UInt8(ascii: "/") ? 2 : 1
                } else if byte == UInt8(ascii: "{") {
                    frames.append(.code(1))
                    index += 1
                } else {
                    blank(index..<(index + 1))
                    index += 1
                }
                continue
            case .tag(let closing):
                if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                    // An attribute's string: no escapes in JSX, and it may run over lines.
                    let end = bytes[(index + 1)...].firstIndex(of: byte) ?? bytes.count
                    blank((index + 1)..<end)
                    strings.append((index, end))
                    index = end + 1
                } else if byte == UInt8(ascii: "{") {
                    frames.append(.code(1))
                    index += 1
                } else if byte == UInt8(ascii: "/"), next == UInt8(ascii: ">") {
                    frames.removeLast()
                    index += 2
                } else if byte == UInt8(ascii: ">") {
                    frames.removeLast()
                    if closing {
                        if case .text = frames[frames.count - 1], frames.count > 1 { frames.removeLast() }
                    } else {
                        frames.append(.text)
                    }
                    index += 1
                } else {
                    index += 1
                }
                continue
            case .code(let depth):
                if jsx, byte == UInt8(ascii: "<"), isLetter(next) || next == UInt8(ascii: ">"), CodeScan.startsRegex(before: index, in: masked) {
                    frames.append(.tag(closing: false))
                    index += 1
                    continue
                }
                if frames.count > 1, byte == UInt8(ascii: "{") {
                    frames[frames.count - 1] = .code(depth + 1)
                    index += 1
                    continue
                }
                if frames.count > 1, byte == UInt8(ascii: "}") {
                    if depth <= 1 { frames.removeLast() } else { frames[frames.count - 1] = .code(depth - 1) }
                    index += 1
                    continue
                }
            }
            if byte == UInt8(ascii: "/"), next == UInt8(ascii: "/") {
                let end = bytes[index...].firstIndex(of: UInt8(ascii: "\n")) ?? bytes.count
                blank(index..<end)
                index = end
            } else if byte == UInt8(ascii: "/"), next == UInt8(ascii: "*") {
                var end = index + 2
                while end + 1 < bytes.count, !(bytes[end] == UInt8(ascii: "*") && bytes[end + 1] == UInt8(ascii: "/")) { end += 1 }
                end = min(end + 2, bytes.count)
                blank(index..<end)
                index = end
            } else if byte == UInt8(ascii: "/"), CodeScan.startsRegex(before: index, in: masked) {
                // A regex literal: `/\/*$/` holds no comment. It ends with its line at the latest.
                var end = index + 1, inClass = false
                while end < bytes.count, bytes[end] != UInt8(ascii: "\n"), inClass || bytes[end] != UInt8(ascii: "/") {
                    if bytes[end] == UInt8(ascii: "[") { inClass = true } else if bytes[end] == UInt8(ascii: "]") { inClass = false }
                    end += bytes[end] == UInt8(ascii: "\\") ? 2 : 1
                }
                end = min(end, bytes.count)
                blank((index + 1)..<end)
                index = end + 1
            } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") || byte == UInt8(ascii: "`") {
                var end = index + 1, from = index + 1
                while end < bytes.count, bytes[end] != byte {
                    // A plain string ends with its line; a template may run on.
                    if bytes[end] == UInt8(ascii: "\n"), byte != UInt8(ascii: "`") { break }
                    if byte == UInt8(ascii: "`"), bytes[end] == UInt8(ascii: "$"), end + 1 < bytes.count, bytes[end + 1] == UInt8(ascii: "{") {
                        // `${…}` is code: left as it is, so a call inside is seen. Strings inside it are not read.
                        blank(from..<end)
                        end += 1  // at the brace
                        var depth = 0
                        repeat {
                            if bytes[end] == UInt8(ascii: "{") { depth += 1 } else if bytes[end] == UInt8(ascii: "}") { depth -= 1 }
                            end += 1
                        } while end < bytes.count && depth > 0
                        from = end
                        continue
                    }
                    end += bytes[end] == UInt8(ascii: "\\") ? 2 : 1
                }
                end = min(end, bytes.count)
                blank(min(from, end)..<end)
                if from == index + 1 { strings.append((index, end)) }  // a template with code in it is no plain name
                index = end + 1
            } else {
                index += 1
            }
        }
        var line = 1, counted = 0
        func lineNumber(at offset: Int) -> Int {
            line += bytes[counted..<offset].count { $0 == UInt8(ascii: "\n") }
            counted = offset
            return line
        }
        // Where `export const data = { … }` sits, by its braces in the code with strings and comments blanked.
        var dataRange: Range<Int>?
        let blanked = String(decoding: masked, as: UTF8.self)
        if let match = blanked.firstMatch(of: /\bexport\s+(const|let|var)\s+data\s*(:[^=]{0,200})?=\s*\{/) {
            let open = blanked.utf8.distance(from: blanked.startIndex, to: match.range.upperBound) - 1
            var depth = 0, end = open
            while end < masked.count {
                if masked[end] == UInt8(ascii: "{") { depth += 1 } else if masked[end] == UInt8(ascii: "}") { depth -= 1 }
                if depth == 0 { break }
                end += 1
            }
            dataRange = open..<min(end + 1, masked.count)
        }
        for (number, string) in strings.enumerated() where uses.count < CodeScan.limit {
            guard string.end <= bytes.count else { continue }
            let value = String(decoding: bytes[(string.start + 1)..<string.end].prefix(400), as: UTF8.self)
            // `run("agent.start", …)` from `coral/host`: a power the card names, read as the action it is.
            let viaRun = isRunCall(before: string.start)
            let ranAs: Use.Kind? = PartCheck.runPowers.contains(value) && viaRun ? .action : nil
            // Whether the string names an act a call or a press runs, worked out once for the names read below.
            let looksAt = value == "agent.send" || value == "agent.start" || value == "tab.new" || CodeScan.machineKeys[value] != nil
            let acting = looksAt && (viaRun || kind(before: string.start, previous: number > 0 ? strings[number - 1] : nil, bytes: bytes) == .action)
            if ["agent.start", "tab.new"].contains(value), acting {
                startProblems += startProblems(after: string.end, bytes: bytes).map { (lineNumber(at: string.start), $0) }
            }
            // K10+: a send carries text only; Coral presses Return itself, at the agent's next stop.
            if value == "agent.send", acting {
                startProblems += sendProblems(after: string.end, bytes: bytes).map { (lineNumber(at: string.start), $0) }
            }
            // K12a: the machine the act takes (`on` for a command, `machine` for the rest), written out as a name, is
            // refused as the runtime refuses it: "No other machines yet".
            if let key = CodeScan.machineKeys[value], acting, let span = callRange(after: string.end, bytes: bytes) {
                machineProblems += machineProblems(in: span, key: key, bytes: bytes).map { (lineNumber(at: string.start), $0) }
            }
            guard let kind = ranAs ?? kind(before: string.start, previous: number > 0 ? strings[number - 1] : nil, bytes: bytes) else { continue }
            uses.append(Use(kind: kind, value: value, line: lineNumber(at: string.start), inData: dataRange?.contains(string.start) ?? false))
        }
        namesAURL = strings.contains { $0.end - $0.start > 8 && (bytes[($0.start + 1)...].starts(with: Array("https://".utf8)) || bytes[($0.start + 1)...].starts(with: Array("http://".utf8))) }
        let code = String(decoding: masked, as: UTF8.self)
        // `notify(…)` from an import, or `host.notify(…)` through a namespace import (`import * as host`); not a
        // function of the file's own named so, nor a method of something else.
        let ownNotify = code.contains(/\b(function\*?|const|let|var|class)\s+notify\b/)
        let namespaces = code.matches(of: /\bimport\s*\*\s*as\s+(?<name>[A-Za-z_$][\w$]*)/).map { String($0.name) }
        callsNotify = (!ownNotify && code.contains(/(^|[^\w$.])notify\s*\(/))
            || namespaces.contains { name in code.contains("\(name).notify(") || code.contains("\(name).notify (") }
        // `fetch(…)` taken from coral/host by name or through a namespace (the only fetch a mod has: §8.2); a global
        // `fetch` with no import is reported as code the runner can't run.
        // Only an import whose module is coral/host: its name is a string, read as an `importFrom` use on that line.
        let importsFetch = code.matches(of: /\bimport\s*\{[^}]{0,2000}?\bfetch\b[^}]{0,2000}?\}\s*from\b/).contains { match in
            let line = code[..<match.range.upperBound].reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
            return uses.contains { $0.kind == .importFrom && $0.value == PartCheck.hostModule && $0.line == line }
        }
        let ownFetch = code.contains(/\b(function\*?|const|let|var|class)\s+fetch\b/)
        // `import * as host from "coral/host"` only: another module's `.fetch(` is its own.
        let hostNamespaces = code.matches(of: /\bimport\s*\*\s*as\s+(?<name>[A-Za-z_$][\w$]*)\s*from\b/).compactMap { match -> String? in
            let line = code[..<match.range.upperBound].reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
            return uses.contains { $0.kind == .importFrom && $0.value == PartCheck.hostModule && $0.line == line } ? String(match.name) : nil
        }
        // K12a: `readFile(path, { on: "dev-box" })` (and `writeFile`, `watchFolder`), herdr's file acts on another
        // machine. One pass over the bytes, lines counted as it goes; at most `limit` calls are looked into.
        // `host.readFile(…)` through a namespace import of coral/host counts; another object's `.readFile` doesn't.
        var fileLine = 1, looked = 0, fileAt = 0
        let names = ["readFile", "writeFile", "watchFolder"].map { Array($0.utf8) }
        let spaces = Set(hostNamespaces.map { Array($0.utf8) })
        func isWord(_ b: UInt8) -> Bool { isLetter(b) || (b >= 0x30 && b <= 0x39) }
        // The names imported from coral/host and not the file's own: only their calls (or a namespace's) use a grant.
        let hostFileNames = Set(names.filter { name in
            let word = String(decoding: name, as: UTF8.self)
            let imported = code.matches(of: try! Regex("\\bimport\\s*\\{[^}]{0,2000}?\\b" + word + "\\b[^}]{0,2000}?\\}\\s*from\\b")).contains { match in
                let line = code[..<match.range.upperBound].reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
                return uses.contains { $0.kind == .importFrom && $0.value == PartCheck.hostModule && $0.line == line }
            }
            return imported && !code.contains(try! Regex("\\b(function\\*?|const|let|var|class)\\s+" + word + "\\b"))
        })
        while fileAt < masked.count, looked < CodeScan.limit {
            let byte = masked[fileAt]
            if byte == UInt8(ascii: "\n") { fileLine += 1; fileAt += 1; continue }
            // Each name starts with r or w: one compare for nearly every byte.
            guard byte == UInt8(ascii: "r") || byte == UInt8(ascii: "w") else { fileAt += 1; continue }
            let before: UInt8 = fileAt > 0 ? masked[fileAt - 1] : 0x20
            var boundary = !isWord(before) && before != UInt8(ascii: ".")
            let throughSpace = before == UInt8(ascii: ".")
            if throughSpace, !spaces.isEmpty {
                var from = fileAt - 1
                while from > 0, isWord(masked[from - 1]) { from -= 1 }
                boundary = (from == 0 || (!isWord(masked[from - 1]) && masked[from - 1] != UInt8(ascii: "."))) && spaces.contains(Array(masked[from..<(fileAt - 1)]))
            }
            guard boundary, let name = names.first(where: { masked[fileAt...].starts(with: $0) }) else { fileAt += 1; continue }
            var open = fileAt + name.count
            while open < masked.count, masked[open] == 0x20 || masked[open] == 0x09 { open += 1 }
            guard open < masked.count, masked[open] == UInt8(ascii: "(") else { fileAt += name.count; continue }
            looked += 1
            let span = callRange(after: open, bytes: bytes)
            if let span {
                machineProblems += machineProblems(in: span, key: "on", bytes: bytes).map { (fileLine, $0) }
            }
            // A template's place is told by its start (`picked:${id}`); one worked out whole in code may be the project.
            let places = span.map { keyStrings(in: $0, key: "in", bytes: bytes, keepTemplates: true) } ?? []
            if throughSpace || hostFileNames.contains(name), places.isEmpty || places.contains(where: { !PartCheck.isOwnPlace($0) }) {
                projectFileCalls.append(Call(name: String(decoding: name, as: UTF8.self), line: fileLine))
            }
            fileAt = open + 1
        }
        if let call = (importsFetch && !ownFetch ? code.firstMatch(of: /(^|[^\w$.])fetch\s*\(/)?.range : nil)
            ?? hostNamespaces.lazy.compactMap({ name in code.firstMatch(of: try! Regex("(^|[^\\w$.])" + NSRegularExpression.escapedPattern(for: name) + "\\.fetch\\s*\\(")) }).first?.range {
            callsFetch = true
            fetchLine = code[..<call.lowerBound].reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
        }
        // K8: the same reading for the session calls, each named by an import from coral/host or called through one.
        func lineOf(_ index: String.Index) -> Int { code[..<index].reduce(1) { $1 == "\n" ? $0 + 1 : $0 } }
        for name in CodeScan.sessionNames + ["ask"] {
            let importPattern: Regex<AnyRegexOutput> = try! Regex("\\bimport\\s*\\{[^}]{0,2000}?\\b" + name + "\\b[^}]{0,2000}?\\}\\s*from\\b")
            var imported = false
            for match in code.matches(of: importPattern) {
                let line = lineOf(match.range.upperBound)
                if uses.contains(where: { $0.kind == .importFrom && $0.value == PartCheck.hostModule && $0.line == line }) { imported = true }
            }
            let ownPattern: Regex<AnyRegexOutput> = try! Regex("\\b(function\\*?|const|let|var|class)\\s+" + name + "\\b")
            let own = code.contains(ownPattern)
            var at: String.Index?
            if imported, !own {
                let callPattern: Regex<AnyRegexOutput> = try! Regex("(^|[^\\w$.])" + name + "\\s*\\(")
                at = code.firstMatch(of: callPattern)?.range.lowerBound
            }
            for space in hostNamespaces where at == nil {
                let spaced: Regex<AnyRegexOutput> = try! Regex("(^|[^\\w$.])" + NSRegularExpression.escapedPattern(for: space) + "\\." + name + "\\s*\\(")
                at = code.firstMatch(of: spaced)?.range.lowerBound
            }
            if let at {
                if name == "ask" { askCalls.append(Call(name: name, line: lineOf(at))) } else { sessionCalls.append(Call(name: name, line: lineOf(at))) }
            }
        }
        exportsView = code.contains(/\bexport\s+(async\s+)?(function|const|let|var)\s+view\b/) || code.contains(/\bexport\s*\{[^}]{0,2000}?\bview\b/)
        // Its own thing of that name: declared, a parameter, taken out of an object or an import, or a method.
        for match in code.matches(of: /\b(function\*?|const|let|var|class)\s+(?<name>[A-Za-z_$][\w$]*)/) where PartCheck.unavailable[String(match.name)] != nil {
            defined.insert(String(match.name))
        }
        for match in code.matches(of: /[{,(]\s*(?<name>[A-Za-z_$][\w$]*)\s*(=[^=>,)}]{0,80})?[,)}]/) where PartCheck.unavailable[String(match.name)] != nil {
            defined.insert(String(match.name))
        }
        for match in code.matches(of: /\b(?<name>[A-Za-z_$][\w$]*)\s*\([^()]{0,200}\)\s*\{/) where PartCheck.unavailable[String(match.name)] != nil {
            defined.insert(String(match.name))
        }
        line = 1
        counted = 0
        for match in code.matches(of: /(?<dot>\.+\s*)?\b(?<new>new\s+)?(?<name>[A-Za-z_$][\w$]*)\s*(?<paren>\()?/) {
            // `x.fetch(` is the Part's own, `...fetch(` is not; `new Function` needs no parenthesis to be a call.
            let member = match.dot.map { $0.prefix { $0 == "." }.count == 1 } ?? false
            guard !member, match.paren != nil || match.new != nil else { continue }
            let name = String(match.name) == "Function" && match.new != nil ? "eval" : String(match.name)
            guard PartCheck.unavailable[name] != nil, calls.count < CodeScan.limit else { continue }
            calls.append(Call(name: name, line: lineNumber(at: min(code.utf8.distance(from: code.startIndex, to: match.range.lowerBound), bytes.count))))
        }
    }

    /// Whether the file makes its own thing of this name, which a call then means.
    func defines(_ name: String) -> Bool { defined.contains(name) }

    /// Whether the string at `start` is the first argument of `run(` (or `host.run(`).
    private func isRunCall(before start: Int) -> Bool {
        var end = start
        while end > 0, [UInt8(ascii: " "), UInt8(ascii: "\n"), UInt8(ascii: "\t"), UInt8(ascii: "\r")].contains(masked[end - 1]) { end -= 1 }
        guard end >= 4, masked[end - 1] == UInt8(ascii: "(") else { return false }
        end -= 1
        while end > 0, masked[end - 1] == UInt8(ascii: " ") { end -= 1 }
        guard end >= 3, Array(masked[(end - 3)..<end]) == Array("run".utf8) else { return false }
        return end == 3 || !(masked[end - 4] == UInt8(ascii: "_") || masked[end - 4] == UInt8(ascii: "$")
            || (masked[end - 4] < 0x80 && (Character(UnicodeScalar(masked[end - 4])).isLetter || Character(UnicodeScalar(masked[end - 4])).isNumber)))
    }

    /// What is wrong in the call or object a start's name opens (to the bracket that closes it, at most 4 KB on): an
    /// `argv` key, or a flag that turns the agent's asks off anywhere in it.
    /// Where the rest of a call after the string that ends at `end` lies, up to its closing bracket. Nil when nothing
    /// follows.
    private func callRange(after end: Int, bytes: [UInt8]) -> Range<Int>? {
        var depth = 0, index = end + 1
        let limit = min(bytes.count, masked.count, end + 4096)
        while index < limit {
            let byte = masked[index]
            if byte == UInt8(ascii: "(") || byte == UInt8(ascii: "{") || byte == UInt8(ascii: "[") { depth += 1 }
            if byte == UInt8(ascii: ")") || byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]") {
                depth -= 1
                if depth < 0 { break }
            }
            index += 1
        }
        guard index > end + 1 else { return nil }
        return (end + 1)..<index
    }

    private func startProblems(after end: Int, bytes: [UInt8]) -> [String] {
        var depth = 0, index = end + 1
        let limit = min(bytes.count, end + 4096)
        while index < limit {
            let byte = masked[index]
            if byte == UInt8(ascii: "(") || byte == UInt8(ascii: "{") || byte == UInt8(ascii: "[") { depth += 1 }
            if byte == UInt8(ascii: ")") || byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]") {
                depth -= 1
                if depth < 0 { break }
            }
            index += 1
        }
        guard index > end + 1 else { return [] }
        let raw = String(decoding: bytes[(end + 1)..<index], as: UTF8.self)
        let code = String(decoding: masked[(end + 1)..<index], as: UTF8.self)
        var found: [String] = []
        if code.contains(/\bargv\s*:/) || raw.contains(/["']argv["']\s*:/) { found.append(CodeScan.startArgvError) }
        if let flag = CodeScan.asksOff.first(where: { raw.contains($0) }) {
            found.append("\(flag) turns the agent's asks off; Coral never starts an agent that way")
        }
        return found
    }

    /// K10+: keys that would press or type for the person inside an `agent.send` call.
    /// Only a key of an object (after `{` or `,`, bare or quoted, then `:`), read off the masked code so nothing inside a
    /// string (`text: '{"keys": 1}'`) or a ternary (`a ? keys : b`) counts.
    private func sendProblems(after end: Int, bytes: [UInt8]) -> [String] {
        guard let span = callRange(after: end, bytes: bytes) else { return [] }
        let pressing: Set<String> = ["enter", "submit", "keys", "newline", "paste", "return"]
        func isSpace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x0A || b == 0x09 || b == 0x0D }
        func isName(_ b: UInt8) -> Bool {
            (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39) || b == 0x5F || b == 0x24
        }
        var i = span.lowerBound
        while i < span.upperBound {
            defer { i += 1 }
            guard masked[i] == UInt8(ascii: "{") || masked[i] == UInt8(ascii: ",") else { continue }
            var j = i + 1
            while j < span.upperBound, isSpace(masked[j]) { j += 1 }
            guard j < span.upperBound else { break }
            var key = ""
            if masked[j] == UInt8(ascii: "\"") || masked[j] == UInt8(ascii: "'") {
                // A quoted key: its inside is blanked in the masked code, so it is read from the source.
                let quote = masked[j]
                var k = j + 1
                while k < span.upperBound, masked[k] != quote { k += 1 }
                guard k < span.upperBound else { continue }
                key = String(decoding: bytes[(j + 1)..<k], as: UTF8.self)
                j = k + 1
            } else {
                var k = j
                while k < span.upperBound, isName(masked[k]) { k += 1 }
                key = String(decoding: masked[j..<k], as: UTF8.self)
                j = k
            }
            while j < span.upperBound, isSpace(masked[j]) { j += 1 }
            if j < span.upperBound, masked[j] == UInt8(ascii: ":"), pressing.contains(key) { return [CodeScan.sendKeyError(key)] }
        }
        return []
    }

    /// K12a: `key` in the act's own arguments whose value is written out as a name, as `ModMachine` refuses it. A value
    /// worked out in code (`on: space.machine`) is the runtime's to judge.
    private func machineProblems(in span: Range<Int>, key wanted: String, bytes: [UInt8]) -> [String] {
        keyStrings(in: span, key: wanted, bytes: bytes).compactMap { ModMachine.refusal(.string($0), key: wanted) }
    }

    /// The values of `key` in the act's own arguments (the first object level of the span: not `values: { on }`) that
    /// are written out as strings, empty ones too. A value worked out in code is left out, and so is a template with a
    /// `${…}` in it unless `keepTemplates` (then it comes as written, `${…}` and all).
    private func keyStrings(in span: Range<Int>, key wanted: String, bytes: [UInt8], keepTemplates: Bool = false) -> [String] {
        func isSpace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x0A || b == 0x09 || b == 0x0D }
        func isName(_ b: UInt8) -> Bool {
            (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39) || b == 0x5F || b == 0x24
        }
        func isQuote(_ b: UInt8) -> Bool { b == UInt8(ascii: "\"") || b == UInt8(ascii: "'") || b == UInt8(ascii: "`") }
        let upper = min(span.upperBound, masked.count, bytes.count)
        var found: [String] = []
        var i = span.lowerBound, depth = 0
        while i < upper {
            defer { i += 1 }
            let byte = masked[i]
            if byte == UInt8(ascii: "{") || byte == UInt8(ascii: "(") || byte == UInt8(ascii: "[") { depth += 1 }
            if byte == UInt8(ascii: "}") || byte == UInt8(ascii: ")") || byte == UInt8(ascii: "]") { depth -= 1 }
            guard (byte == UInt8(ascii: "{") || byte == UInt8(ascii: ",")) && depth == 1 else { continue }
            var j = i + 1
            while j < upper, isSpace(masked[j]) { j += 1 }
            guard j < upper else { break }
            var key = ""
            if isQuote(masked[j]) {
                let quote = masked[j]
                var k = j + 1
                while k < upper, masked[k] != quote { k += 1 }
                guard k < upper else { continue }
                key = String(decoding: bytes[(j + 1)..<k], as: UTF8.self)
                j = k + 1
            } else {
                var k = j
                while k < upper, isName(masked[k]) { k += 1 }
                key = String(decoding: masked[j..<k], as: UTF8.self)
                j = k
            }
            guard key == wanted else { continue }
            while j < upper, isSpace(masked[j]) { j += 1 }
            guard j < upper, masked[j] == UInt8(ascii: ":") else { continue }
            j += 1
            while j < upper, isSpace(masked[j]) { j += 1 }
            guard j < upper, isQuote(masked[j]) else { continue }
            let quote = masked[j]
            var k = j + 1
            while k < upper, masked[k] != quote { k += 1 }
            guard k < upper else { continue }
            let name = String(decoding: bytes[(j + 1)..<k], as: UTF8.self)
            // A template with a `${…}` in it is worked out at run time.
            if quote == UInt8(ascii: "`"), name.contains("${"), !keepTemplates { continue }
            found.append(name)
        }
        return found
    }

    /// What `mods check` says of a key that would press for the person in an `agent.send` call.
    static func sendKeyError(_ key: String) -> String {
        "agent.send takes { tab, text }: Coral presses Return itself at the agent's next stop, after the person's Send; \(key) isn't taken"
    }

    /// Whether a `/` here opens a regex literal, going by what stands before it: nothing, an operator or an opening
    /// bracket, or `return`. After a name, a number or a closing bracket it divides.
    static func startsRegex(before index: Int, in masked: [UInt8]) -> Bool {
        var end = index
        while end > 0, masked[end - 1] == UInt8(ascii: " ") || masked[end - 1] == UInt8(ascii: "\t") { end -= 1 }
        guard end > 0 else { return true }
        if "(,=:[!&|?{};+-*%<>~^\n".utf8.contains(masked[end - 1]) { return true }
        return end >= 6 && masked[(end - 6)..<end].elementsEqual("return".utf8)
    }

    /// What the string that opens at `start` is, going by the code right before it.
    private func kind(before start: Int, previous: (start: Int, end: Int)?, bytes: [UInt8]) -> Use.Kind? {
        var end = start
        func skipSpace() {
            while end > 0, masked[end - 1] == UInt8(ascii: " ") || masked[end - 1] == UInt8(ascii: "\n") || masked[end - 1] == UInt8(ascii: "\t") || masked[end - 1] == UInt8(ascii: "\r") { end -= 1 }
        }
        func word() -> String {
            var from = end
            while from > 0, masked[from - 1] == UInt8(ascii: "_") || masked[from - 1] == UInt8(ascii: "$") || (masked[from - 1] < 0x80 && Character(UnicodeScalar(masked[from - 1])).isLetter)
                    || (masked[from - 1] < 0x80 && Character(UnicodeScalar(masked[from - 1])).isNumber) { from -= 1 }
            defer { end = from }
            return String(decoding: masked[from..<end], as: UTF8.self)
        }
        skipSpace()
        guard end > 0 else { return nil }
        if masked[end - 1] == UInt8(ascii: "(") {
            end -= 1
            skipSpace()
            return word() == "import" ? .dynamicImport : nil
        }
        if masked[end - 1] == UInt8(ascii: ":") {
            end -= 1
            skipSpace()
            let key: String
            if let previous, end > 0, previous.end == end - 1 {
                key = String(decoding: bytes[(previous.start + 1)..<previous.end], as: UTF8.self)  // "action": "…"
            } else {
                key = word()
            }
            switch key {
            case "action": return .action
            case "subscribe": return .subscribe
            case "run": return .run
            case "parse": return .parse
            case "file": return .file
            case "list": return .list
            case "watch": return .watch
            case "screen": return .screen
            case "fetch": return .fetch
            case "transcript": return .transcript
            case "usage": return .usage
            case "in": return .place
            default: return nil
            }
        }
        let before = word()
        return before == "from" || before == "import" ? .importFrom : nil
    }
}
