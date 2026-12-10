import CoralKit
import CoralParts
import Foundation

/// One try of a Part's files (P3.2; docs/36 §8.4 step 2, §12.5): this build's own rules, a load in the runner beside
/// whatever runs, one draw, and the check on all of it. The manager runs it on every save and puts the Part in place
/// only when it passes; `coral-terminal parts check` runs the same thing and prints it, so the command and the
/// window never disagree about a folder.
struct PartTrial: Sendable {
    /// Everything found, in the order the check gives it.
    var findings: [PartFinding] = []
    /// What it drew, when it got that far.
    var tree: PartNode?
    /// What its code wrote with console.log while it was tried.
    var log: String?
    /// The save's SVG pictures, read and drawn once here (V1.4).
    var svgs: [String: PartSVGPicture] = [:]
    /// False when the runner gave no answer of the Part's own (it wasn't there, or was full): the same files are
    /// worth trying again.
    var answered = true

    var errors: [PartFinding] { findings.filter { $0.level == .error } }
    /// The errors that keep a save out of the window. What the check only reads off the code's text (`code`,
    /// `powers`) is a help for its author and guards nothing (§12.5): a name that looks like `fetch` may be the
    /// Part's own, and the runner is what decides whether the code runs. Those are reported and never refuse.
    var refusals: [PartFinding] { errors.filter { !PartTrial.advisory.contains($0.rule) || $0.file == PartFiles.manifestName } }
    /// Everything said that didn't refuse it.
    var remarks: Int { findings.count - refusals.count }
    /// The first of those, a line each as `mods check` prints them, held short: what `mods status` says.
    var remarkLines: [String]? {
        let refused = Set(refusals.map(\.description))
        let lines = findings.map(\.description).filter { !refused.contains($0) }
        return lines.isEmpty ? nil : lines.prefix(PartsStatus.Part.notesCap).map { PartFinding.plain($0, limit: 400) }
    }
    var passes: Bool { answered && refusals.isEmpty }

    static let advisory: Set<PartFinding.Rule> = [.code, .powers]

    /// What `view.error` and `parts check` say: a line per finding, then the count.
    var report: String { PartCheck.report(findings) }

    /// What the pane says to a person: the errors in plain words, with the place when there is one.
    var words: String {
        refusals.map { error in (error.line.map { "\(error.file):\($0): " } ?? "") + error.message }.joined(separator: "\n")
    }

    /// A folder that couldn't even be read.
    init(_ problem: PartProblem, id: String) {
        // `manifest`, the rule for a package that can't be taken as one, whichever file it is about.
        // `part.json`: a mod from before M1 that has no `mod.json`.
        let manifest = [PartFiles.manifestName, PartFiles.oldManifestName].first { problem.description.hasPrefix($0) }
        findings = [PartFinding(.manifest, .error, file: manifest ?? id + "/", problem.description)]
    }

    /// The runner's own refusal of a load, as a finding: where it was thrown when it could tell, and what the
    /// Part's code threw marked as the Part's words (it shows under Coral's titles, and an agent reads it from
    /// `view.error`). `name` is what it was loaded as, which never shows.
    init(refused reply: RunnerReply, id: String, as name: String, view: String = PartSource.entry) {
        answered = PartTrial.isOwnAnswer(reply)
        log = reply.log
        findings = [PartFinding(.render, .error, file: reply.file ?? view, line: reply.file == nil ? nil : reply.line,
                                PartTrial.said(reply, id: id, as: name))]
    }

    private init() {}

    static func said(_ reply: RunnerReply, id: String, as name: String) -> String {
        var text = reply.error ?? reply.status.rawValue
        if name != id { text = text.replacingOccurrences(of: name + "/", with: id + "/").replacingOccurrences(of: name, with: id) }
        return reply.status == .exception ? "Its code said: " + text : text
    }

    /// False when the reply is not about this Part's files at all: the runner wasn't there, or was full.
    static func isOwnAnswer(_ reply: RunnerReply) -> Bool {
        let full = reply.status == .refused && reply.error?.contains("mods at most") == true
        return !(reply.status == .unavailable || reply.runnerEnded == true || full)
    }

    /// Tries `source` under `name` (the Part's id, or the name an edit is tried under beside the version that
    /// runs) with `data` (a JSON object), and takes it out of the runner again.
    /// `fill`: what each command its `data` runs stands at in this draw (P2.8): the placeholders, as a fresh copy
    /// first draws before any run, or the entries' samples for `mods check` and `mods shot`. Nothing is run here.
    /// `provide`: what Coral's own feeds give its `subscribe` entries here (`mods check` and `mods shot`: the sample
    /// workspace); the manager's own trial has them in `data` already.
    static func run(_ source: PartSource, id: String, as name: String, data: String, client: PartsRunnerClient,
                    fill: @Sendable (ModData.Read) -> [String: JSONValue] = ModData.placeholders,
                    provide: @MainActor @Sendable (ModData.Read) -> [String: JSONValue] = { _ in [:] }) async -> PartTrial {
        var trial = PartTrial()
        // What this build holds a mod to. Powers load: the broker uses them only after the card's yes (P2.4, P2.5).
        var own: [PartFinding] = []
        if source.manifest.kind != .part {
            own.append(PartFinding(.manifest, .error, file: PartFiles.manifestName, "kind must be \"mod\" for a folder in mods/"))
        }
        if source.manifest.api != PartsAPI.current {
            own.append(PartFinding(.api, .error, file: PartFiles.manifestName, "api \(source.manifest.api) is not this build's (\(PartsAPI.current))"))
        }
        // A picture that won't be drawn says why (V1.4): its place in the tree shows nothing. An SVG read here is kept
        // for the window, so it isn't read again on the main thread.
        for (path, bytes) in source.assets.sorted(by: { $0.key < $1.key }) {
            let result: Result<PartSVGPicture?, PartSVG.Refusal> = PartSVG.sniff(bytes)
                ? PartPictures.svg(bytes).map { Optional($0) } : PartPictures.raster(bytes).map { _ -> PartSVGPicture? in nil }
            switch result {
            case .success(let svg?): trial.svgs[path] = svg
            case .success(nil): break
            case .failure(let why): own.append(PartFinding(.tree, .warning, file: path, "not drawn: " + why.reason))
            }
        }
        func check(_ draws: [PartCheck.Draw]) -> [PartFinding] {
            let found = PartCheck(manifest: source.manifestData, code: source.files, draws: draws).findings()
            // The person's own blocks came with the files (`blocks/<name>/view.js`); the check's catalog is Coral's.
            let kept = found.filter { finding in
                finding.rule != .blocks || !source.blocks.keys.contains { finding.message.hasPrefix(PartSource.blockName($0) + " ") }
            }
            return own.filter { mine in !kept.contains { $0.rule == mine.rule && $0.level == .error && $0.file == mine.file } } + kept
        }
        // Nothing is run that the manifest alone already rules out.
        let found = check([])
        trial.findings = found
        guard trial.refusals.isEmpty else { return trial }
        // A mod that only changes Claude's working words (SW) has no code to load or draw: its manifest is all of it.
        guard source.hasView else { return trial }

        func said(_ reply: RunnerReply) -> String { PartTrial.said(reply, id: id, as: name) }
        let ownAnswer = PartTrial.isOwnAnswer

        let loaded = await client.load(part: name, entry: "\(name)/\(source.entryFile)", files: source.modules(as: name))
        guard loaded.status == .ok else {
            trial = PartTrial(refused: loaded, id: id, as: name, view: source.entryFile)
            trial.findings = found + trial.findings
            return trial
        }
        // What its `data` runs: each entry's value beside the pane's data, and what Coral drops from it said.
        let reads = ModData.read(loaded.data)
        let dataNotes = reads.problems.map { PartFinding(.powers, .warning, file: source.entryFile, $0) }
        var data = data
        // Every view gets `runs`, `{}` when its data runs nothing, as the manager draws it.
        var filled = reads.runs.isEmpty ? [ModData.statusKey: JSONValue.object([:])] : fill(reads)
        // The `file`, `list` and `watch` entries as a fresh copy first draws them (docs/39 section 6, Lane E).
        filled.merge(ModFileFeed.placeholders(reads)) { mine, _ in mine }
        filled.merge(await provide(reads)) { mine, _ in mine }
        if let base = try? JSONDecoder().decode(JSONValue.self, from: Data(data.utf8)),
           let merged = String(data: RunnerCoding.encode(ModData.merge(base, filled)), encoding: .utf8) {
            data = merged
        }
        let drawn = await client.render(part: name, data: data)
        await client.unload(part: name)
        let draw: PartCheck.Draw
        switch drawn {
        case .tree(let tree, let ms, let log):
            trial.tree = PartLimits.held(tree)
            trial.log = [loaded.log, log].compactMap { $0 }.joined().nonEmpty
            draw = PartCheck.Draw(source: source.entryFile, outcome: .tree(tree), milliseconds: ms)
        case .failed(let reply, _):
            trial.answered = ownAnswer(reply)
            trial.log = [loaded.log, reply.log].compactMap { $0 }.joined().nonEmpty
            draw = PartCheck.Draw(source: source.entryFile, outcome: .failed(said(reply)), errorFile: reply.file, errorLine: reply.line)
        case .superseded:
            // Nobody else draws under a trial's name.
            draw = PartCheck.Draw(source: source.entryFile, outcome: .failed("the draw was dropped"))
        }
        let checked = check([draw])
        trial.findings = checked + dataNotes + entryFindings(reads, source: source, besides: checked)
        return trial
    }

    /// Each run entry the window's load drops (`ModData.entry`, the rule `ModDataFeed.setSpec` holds it to), from the
    /// `data` the runner found: what the code's text alone can't tell (a run built from a constant, a scope, `$job`).
    /// At the line that writes its run when one does. One the check already named from the text is said once.
    /// Two `$job` entries are dropped together first (`ModData.withoutJobClash`), as the load drops them.
    static func entryFindings(_ reads: ModData.Read, source: PartSource, besides found: [PartFinding]) -> [PartFinding] {
        let clash = ModData.withoutJobClash(reads.runs)
        let together = clash.problem.map { [PartFinding(.powers, .error, file: source.entryFile, $0)] } ?? []
        return together + clash.runs.compactMap { run in
            guard case .failure(let dropped) = ModData.entry(run, in: source.manifest.powers) else { return nil }
            let quoted = "\"" + run.run + "\""
            // Said once: only when the text's own finding is about these words and for this reason.
            if found.contains(where: { $0.rule == .powers && $0.level == .error && $0.message.hasPrefix(quoted) && $0.message.contains(dropped.reason) }) {
                return nil
            }
            let place = line(of: quoted, key: run.key, in: source)
            return PartFinding(.powers, .error, file: place?.file ?? source.entryFile, line: place?.line, dropped.message)
        }
    }

    /// The line of the mod's code that writes this entry's run, its view first: the one that also names the entry's
    /// key, else one inside the `data` export, else the first that holds `text` (a button may use the same words).
    static func line(of text: String, key: String, in source: PartSource) -> (file: String, line: Int)? {
        let files = [source.entryFile] + source.files.keys.filter { $0 != source.entryFile }.sorted()
        var inData: (file: String, line: Int)?, any: (file: String, line: Int)?
        for file in files {
            guard let code = source.files[file] else { continue }
            var data = false
            for (index, line) in code.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                if line.contains("export const data") { data = true }
                if line.contains(text) {
                    let keyed = line.range(of: #"(^|[\s{,"'])"# + NSRegularExpression.escapedPattern(for: key) + #"["']?\s*:"#, options: .regularExpression) != nil
                    if keyed { return (file, index + 1) }
                    if data, inData == nil { inData = (file, index + 1) }
                    if any == nil { any = (file, index + 1) }
                }
                // The export ends at a line that closes it.
                if data, line.hasPrefix("}") { data = false }
            }
        }
        return inData ?? any
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
