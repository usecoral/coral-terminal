#if MAKE_IT_YOURS
import AppKit
import CoralKit
import CoralParts
import SwiftUI

/// `coral-terminal mods status | check | logs | shot` (P3.2; docs/36 §8.5, §12.5, §13.1): the loop an agent runs by
/// itself after it saved a Part. The command line starts this app's own executable with `--mods-tool` and the
/// words after `parts`; it answers on stdout and ends before any window, menu or store exists. So `check` and
/// `shot` use the real runner and the real renderer, in a process of their own, whether or not Coral Terminal is
/// open, and nothing here talks to the window that is.
///
/// - `status` reads what the open window wrote (`.status.json`): whether the newest save of each Part loaded.
/// - `check <id>` tries the folder as the window would (`PartTrial`) with sample data and prints the findings.
/// - `logs <id>` prints the end of the Part's `.log`.
/// - `shot <id>` draws what `check` drew into `mods/<id>/.shot.png` and prints its path.
///
/// Exit: 0 fine, 1 something to fix (a finding that is an error, a Part that isn't loaded), 2 not a command, 3 Coral
/// Terminal isn't running (`status`), 4 the runner can't be reached from here.
///
/// Debug builds only, like every Parts surface until Parts ship.
@MainActor
enum PartsTool {
    static let flag = PartGuide.toolFlag
    /// The picture's size in points: about the right pane of a window.
    static let shotSize = CGSize(width: 480, height: 640)

    /// The room a place of the window gives a view (P4.1), for `shot --slot`: the sizes the window itself uses when
    /// the layout asks for none.
    @MainActor static func size(for slot: LayoutSlot) -> CGSize {
        switch slot {
        case .sidebar: CGSize(width: Sidebar.width - 8, height: YoursSection.height)
        case .topbar: CGSize(width: YoursPopover.width - 16, height: 360)
        case .statusbar: CGSize(width: 900, height: LayoutStrip.height)
        case .floating: CGSize(width: YoursPanel.width - 8, height: YoursPanel.height)
        case .tab: CGSize(width: 960, height: 640)
        // A block of the tree has the room its node gives it: until a shot can be told that, the pane's.
        case .pane, .columns, .tabbar, .window: shotSize
        }
    }
    static let logLines = 100
    /// How long `status` waits for the window to read a save it hasn't yet.
    static let unreadWait: Duration = .seconds(2)

    /// Runs the tool and ends the process when the app was started for it; returns at once otherwise.
    static func runIfAsked() {
        let arguments = CommandLine.arguments
        guard arguments.count > 1, arguments[1] == flag else { return }
        Task { @MainActor in
            let reply = await run(Array(arguments.dropFirst(2)))
            FileHandle.standardOutput.write(Data(reply.out.utf8))
            FileHandle.standardError.write(Data(reply.err.utf8))
            exit(reply.code)
        }
        while true { RunLoop.main.run(mode: .default, before: .distantFuture) }
    }

    struct Reply: Equatable {
        var code: Int32 = 0
        var out = ""
        var err = ""

        static func failure(_ code: Int32, _ message: String) -> Reply { Reply(code: code, err: "coral-terminal: \(message)\n") }
    }

    /// `[--folder PATH] COMMAND [ID] [--dark] [--slot NAME]`. `--folder` names a config folder other than this build's
    /// own; `--slot` draws the view as that place of the window would (P4.1): its data's `slot` and its room.
    ///
    /// P8.8: `--room PATH` (an agent closed in a room, `BuildRoom`) makes `check`, `shot` and `logs` read the mod from
    /// that room instead, and nothing else runs. A path that isn't a room Coral made is refused, never taken for the
    /// config folder. In a closed-in tab (`CORAL_BUILD_ROOM` set) a command without `--room`, or naming another room,
    /// is refused too, so a lost flag can never reach the person's own folder.
    static func run(_ arguments: [String], environment: [String: String] = ProcessInfo.processInfo.environment,
                    roomParent: URL? = BuildRoom.parent) async -> Reply {
        var words = arguments
        var folder = ConfigFolder.app
        var named: String?
        if let at = words.firstIndex(of: BuildRoom.roomFlag) {
            guard at + 1 < words.count else { return .failure(2, "\(BuildRoom.roomFlag) needs a room's full path") }
            named = words[at + 1]
            words.removeSubrange(at...at + 1)
        }
        let told = environment[BuildRoom.environmentVariable]
        if named != nil || told != nil {
            guard let named else { return .failure(2, "in a room for building a mod, every command names it: \(BuildRoom.roomFlag) PATH") }
            guard let room = BuildRoom.room(at: named, parent: roomParent),
                  told.map({ BuildRoom.room(at: $0, parent: roomParent) == room }) ?? true else {
                return .failure(2, "\(BuildRoom.roomFlag) names no room Coral made for building a mod")
            }
            guard words.first != PartGuide.folderFlag, let first = words.first, ["check", "shot", "logs"].contains(first) else {
                return .failure(2, "in a room for building a mod, only mods check, shot and logs run")
            }
            folder = ConfigFolder(url: room, mirrorsToDatabase: false, opensItself: true)
        }
        let namedFolder = words.first == PartGuide.folderFlag
        if namedFolder {
            guard words.count >= 2, words[1].hasPrefix("/") else { return .failure(2, "--folder needs a full path") }
            // Named by hand: a path that isn't there is a slip, not a folder to make.
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: words[1], isDirectory: &isFolder), isFolder.boolValue else {
                return .failure(2, "\(PartGuide.folderFlag): no folder at that path")
            }
            folder = ConfigFolder(url: URL(fileURLWithPath: words[1], isDirectory: true), mirrorsToDatabase: false)
            words.removeFirst(2)
        }
        let dark = words.contains("--dark")
        words.removeAll { $0 == "--dark" }
        var slot = LayoutSlot.pane
        if let at = words.firstIndex(of: "--slot") {
            guard at + 1 < words.count, let named = LayoutSlot(rawValue: words[at + 1]), LayoutSlot.forViews.contains(named) else {
                return .failure(2, "--slot is one of \(LayoutSlot.forViews.map(\.rawValue).joined(separator: ", "))")
            }
            slot = named
            words.removeSubrange(at...at + 1)
        }
        guard let command = words.first else { return .failure(2, "mods needs a command") }
        if command == "validate" {
            guard words.count == 2, words[1].hasPrefix("/") else { return .failure(2, "mods validate takes a repo's folder, by its full path") }
            // A repo is checked as the gallery checks it (each mod drawn in the pane), never in a folder or a place picked here.
            guard !namedFolder, slot == .pane else { return .failure(2, "mods validate takes no --folder or --slot") }
            return await validate(URL(fileURLWithPath: words[1], isDirectory: true), dark: dark)
        }
        #if DEBUG
        // P8.7: Coral's own seed repos are put together exactly as Share puts a person's together, then written to a
        // new folder instead of pushed (Share pushes only to the signed-in person's account; the seed goes to an org).
        // Debug builds only, and not listed in the guide: no agent is told of it.
        if command == "draft" {
            guard words.count == 3, let thing = ShareDraft.Thing(words[1]), words[2].hasPrefix("/") else {
                return .failure(2, "mods draft takes a name (a mod's id, layouts/<name> or themes/<name>) and a new folder's full path")
            }
            guard slot == .pane else { return .failure(2, "mods draft takes no --slot: a share's picture is drawn as the gallery draws it") }
            return await draft(thing, from: folder, to: URL(fileURLWithPath: words[2], isDirectory: true), dark: dark)
        }
        #endif
        let id = words.dropFirst().first
        guard words.count <= 2, id.map(PartFiles.isID) != false else { return .failure(2, "mods \(command) takes one id: the folder's name in mods/") }
        switch (command, id) {
        case ("status", _): return await status(id, in: folder)
        case ("check", let id?): return await check(id, in: folder, dark: dark, slot: slot).reply
        case ("logs", let id?): return logs(id, in: folder)
        case ("shot", let id?): return await shot(id, in: folder, dark: dark, slot: slot)
        case ("check", nil), ("logs", nil), ("shot", nil): return .failure(2, "mods \(command) needs an id: the folder's name in mods/")
        default: return .failure(2, "mods \(command) is no command")
        }
    }

    // MARK: validate (P8.1)

    /// What `mods validate` found in a repo: a line per finding, and whether the gallery would list it.
    struct Validated: Equatable {
        var read = ShareRepo.Read()
        var lines: [String] = []
        var failed = false
        /// Why the mods weren't tried, when the runner can't be reached (exit 4).
        var noRunner: String?
    }

    /// A repo about to be shared, or shared: what `ShareRepo` finds without a runner, then each mod tried as `check`
    /// tries one, in the repo itself. Exit 0 with `ok: …` when the gallery would list it, 1 otherwise.
    static func validate(_ root: URL, dark: Bool) async -> Reply {
        let found = await validated(root, dark: dark)
        var lines = found.lines
        if let noRunner = found.noRunner {
            return Reply(code: 4, out: lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n", err: noRunner)
        }
        if !found.failed { lines.append("ok: \(found.read.contents.summary)") }
        return Reply(code: found.failed ? 1 : 0, out: lines.joined(separator: "\n") + "\n")
    }

    static func validated(_ root: URL, dark: Bool) async -> Validated {
        let (staged, read) = ShareRepo.stageAndRead(root)
        defer { staged?.discard() }
        var found = Validated(read: read, lines: read.findings.map(\.line), failed: !read.findings.isEmpty)
        if let staged, !read.tooMany {
            for id in read.contents.mods {
                let checked = await check(id, in: staged.folder, dark: dark)
                // No runner here: what was found without one still stands, and the reason it stopped is said.
                guard checked.reply.code != 4 else {
                    found.noRunner = checked.reply.err
                    found.failed = true
                    return found
                }
                found.failed = found.failed || checked.reply.code != 0
                // Each finding is the mod's: `view.js:4: error: …` becomes `mods/<id>/view.js:4: error: …`. Its `ok`
                // and its counts are left out (the last line says the whole repo's), the sample line said once.
                for line in checked.reply.out.split(separator: "\n").map(String.init) where line != "ok" {
                    if line.range(of: #"^\d+ (error|warning)s?(, \d+ warnings?)?$"#, options: .regularExpression) != nil { continue }
                    if line == sampleLine {
                        if !found.lines.contains(line) { found.lines.append(line) }
                    } else {
                        found.lines.append("mods/\(id)" + (line.hasPrefix(":") ? "" : "/") + line)
                    }
                }
            }
        }
        return found
    }

    // MARK: share (P8.2)

    /// A share put together and checked, before anything is pushed: the repo as it will go public, what kept a
    /// piece out, any key or token, and the gallery's own check of the result.
    struct PreparedShare {
        var draft: ShareDraft.Draft
        var check: Validated
        /// Every line to say, the copy's first (by their place in the config folder), then the keys, then the check's.
        var lines: [String]
        /// The lines that aren't keys: what the sheet lists under Fix first.
        var fixes: [String]
        /// Coral drew the picture from the copy.
        var drawn: Bool
        /// No finding, no secret, and the check passed: the sheet may offer Share.
        var ready: Bool { fixes.isEmpty && draft.secrets.isEmpty && !check.failed }
    }

    /// Copies `thing` into a private repo, draws its picture from that copy, scans every file and checks the
    /// repo as the gallery will. Nil when the private folder or the config folder can't be opened. The caller
    /// discards `draft.staged` once it is pushed or let go.
    static func prepareShare(_ thing: ShareDraft.Thing, from folder: ConfigFolder, dark: Bool) async -> PreparedShare? {
        guard var draft = ShareDraft.prepare(thing, from: folder) else { return nil }
        // Drawn from the copy, so the gallery's picture is what the shared files draw. Tried whatever else was found:
        // a missing recipe is no reason to also ask for a picture that is Coral's to draw.
        var png: Data?
        switch thing {
        case .mod(let id):
            let checked = await check(id, in: draft.staged.folder, dark: dark)
            if let source = checked.source, let tree = checked.trial?.tree, checked.trial?.passes == true {
                png = await picture(of: tree, source: source, dark: dark, svgs: checked.trial?.svgs ?? [:])
            }
            // A mod that only changes Claude's working words draws nothing of its own: Claude's line is its picture.
            if png == nil { png = await SharePicture.words(id, in: draft.staged.folder) }
        case .layout(let name):
            png = await SharePicture.layout(name, in: draft.staged.folder, dark: dark)
        case .theme(let name):
            png = await SharePicture.theme(name, in: draft.staged.folder)
        }
        if let draw = SharePicture.drawnInstead { png = draw(thing) }
        // Too large for the gallery is not drawn: the person can't redraw a picture that is Coral's.
        if let made = png, made.count > ShareRepo.previewBytes { png = nil }
        let drawn = png.map { ShareDraft.setPreview($0, in: draft) } ?? false
        ShareDraft.scan(&draft)
        let found = await validated(draft.url, dark: dark)
        // What the copy already said, by its place in the config folder, the check doesn't say again in its words: a
        // missing recipe or picture, a mod or a theme a layout names.
        let said = draft.findings.map(\.path)
        let saidAlready: (String) -> Bool = { line in
            if line == "\(ShareRepo.recipe): error: is missing", said.contains(thing.recipePath) { return true }
            // The picture is Coral's: what kept it from being drawn is said below, or by what the copy found.
            if line == "\(ShareRepo.preview): error: is missing" { return true }
            return said.contains { line.contains("there is no \($0)/") || line.contains("there is no \($0) ") }
        }
        // Errors only: the sample line and a warning say something true, and stop nothing (`ready` says the same).
        let errors = found.lines.filter { !saidAlready($0) && $0 != sampleLine && !$0.contains(": warning:") }
        var fixes = draft.findings.map(\.line) + errors
        // Only when nothing else says why: the check always fails on the missing picture itself (`saidAlready`).
        if !drawn, draft.findings.isEmpty, errors.isEmpty {
            fixes.append("\(ShareRepo.preview): error: Coral couldn't draw the \(thing.kindWord)'s picture")
        }
        if let noRunner = found.noRunner { fixes.append(noRunner.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let secrets = draft.secrets.map { "\($0.text): error: looks like a key: remove it, then share again" }
        var keys = Array(secrets.prefix(ShareDraft.secretsShown))
        if secrets.count > ShareDraft.secretsShown { keys.append("…and \(secrets.count - ShareDraft.secretsShown) more that look like keys") }
        let copied = draft.findings.count
        let lines = Array(fixes.prefix(copied)) + keys + fixes.dropFirst(copied)
        return PreparedShare(draft: draft, check: found, lines: lines, fixes: fixes, drawn: drawn)
    }

    #if DEBUG
    /// `mods draft`: the share as Share would push it, copied to `out` (which must not exist yet), only when it is
    /// ready (no finding, no key, the gallery's check passed): a copy holding a key is never written anywhere. Exit 1
    /// with what to fix otherwise, and nothing written. Nothing is pushed.
    static func draft(_ thing: ShareDraft.Thing, from folder: ConfigFolder, to out: URL, dark: Bool) async -> Reply {
        guard !FileManager.default.fileExists(atPath: out.path) else { return .failure(2, "mods draft: \(out.path) is already there") }
        guard let prepared = await prepareShare(thing, from: folder, dark: dark) else {
            return .failure(1, "mods draft: couldn't put \(thing.name) together")
        }
        defer { prepared.draft.staged.discard() }
        let said = prepared.lines.map { $0 + "\n" }.joined()
        guard prepared.ready else { return Reply(code: 1, err: said + "nothing was written\n") }
        do {
            try FileManager.default.copyItem(at: prepared.draft.url, to: out)
        } catch {
            return .failure(1, "mods draft: couldn't write \(out.path): \(error.localizedDescription)")
        }
        return Reply(code: 0, out: said + "ok: \(out.path)\n")
    }
    #endif

    /// The share sheet's summary of a prepared share: what goes public, what to fix, what it can do.
    static func summary(of prepared: PreparedShare) -> ShareSummary {
        let draft = prepared.draft
        let picture = try? Data(contentsOf: draft.url.appendingPathComponent(ShareRepo.preview))
        var powers: [ModConsentRow] = []
        for id in prepared.check.read.contents.mods {
            // The manifest Coral loads: mod.json, else the older part.json (PartFiles.read), so a mod that asks for
            // powers in part.json never reads as asking for nothing.
            let folder = draft.url.appendingPathComponent("mods/\(id)")
            guard let data = [PartFiles.manifestName, PartFiles.oldManifestName].lazy
                    .compactMap({ PartFiles.plainFile(at: folder.appendingPathComponent($0), limit: PartFiles.manifestBytes) }).first,
                  let manifest = try? PartManifest.read(data) else { continue }
            for row in ModConsentText.rows(manifest, programs: [:]) where !powers.contains(where: { $0.text == row.text }) {
                powers.append(row)
            }
        }
        // What the copy and the check found, without the `error:` a terminal reads: the sheet says it in a box.
        let fixes = prepared.fixes.map { $0.replacingOccurrences(of: ": error: ", with: ": ") }
        return ShareSummary(pieces: ShareSummary.pieces(files: draft.files, previewDrawn: prepared.drawn, picture: picture),
                            secrets: draft.secrets, fixes: fixes, checkPassed: !prepared.check.failed, powers: powers)
    }

    // MARK: status

    static func status(_ only: String?, in folder: ConfigFolder) async -> Reply {
        guard let first = PartFiles.status(in: folder), isThisApp(first.pid) else {
            return .failure(3, "Coral Terminal isn't running, so nothing is loaded. `mods check <id>` tries a folder without it.")
        }
        let clock = ContinuousClock()
        let start = clock.now
        var lines: [String] = []
        var fine = true
        repeat {
            let status = PartFiles.status(in: folder) ?? first
            // The file's keys are anyone's who can write the folder: only what could be a folder's name is printed.
            let ids = only.map { [$0] } ?? Set(PartFiles.ids(in: folder) + status.parts.keys.filter(PartFiles.isID)).sorted()
            lines = []
            fine = true
            var unread = false
            for id in ids {
                let result: Result<PartSource, PartProblem>
                do throws(PartProblem) {
                    result = .success(try PartFiles.read(id, in: folder))
                } catch {
                    result = .failure(error)
                }
                let entry = status.parts[id]
                if !PartFiles.exists(id, in: folder) {
                    // A folder that was taken away is news only to whoever asked for it by name.
                    if only != nil { fine = false }
                    if only != nil || entry != nil { lines.append("\(id) gone") }
                } else if let entry, entry.fingerprint == PartFiles.fingerprint(result) {
                    switch entry.state {
                    case .loaded:
                        // What the window found, drawn with its own data, a line each under the mod; the file is
                        // anyone's who can write the folder, so each is held plain and short again.
                        let notes = (entry.notes ?? []).prefix(PartsStatus.Part.notesCap).map { "  " + PartFinding.plain($0, limit: 400) }
                        let pointer = notes.isEmpty ? ": mods check \(id)" : ", as the window drew it"
                        lines.append("\(id) loaded" + (entry.warnings > 0 ? " (\(entry.warnings) finding\(entry.warnings == 1 ? "" : "s")\(pointer))" : ""))
                        lines += notes
                    case .lastGood, .error, .stopped:
                        fine = false
                        lines.append("\(id) \(entry.state.rawValue) " + PartFinding.plain(entry.problem ?? "", limit: 300))
                    }
                } else {
                    unread = true
                    fine = false
                    lines.append("\(id) unread")
                }
            }
            // A save from a moment ago: the window reads it within a moment, and then the answer is a real one.
            guard unread, clock.now - start < unreadWait else { break }
            try? await Task.sleep(for: .milliseconds(100))
        } while true
        return Reply(code: fine ? 0 : 1, out: lines.map { $0 + "\n" }.joined())
    }

    /// Whether `pid` is this very app, running: a status file outlives the app that wrote it, and its pid may be
    /// anyone's by now.
    static func isThisApp(_ pid: Int32) -> Bool {
        guard pid > 0, let mine = Bundle.main.executableURL?.resolvingSymlinksInPath().path else { return false }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return false }
        return URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath().path == mine
    }

    // MARK: check

    struct Checked {
        var reply: Reply
        var source: PartSource?
        var trial: PartTrial?
    }

    /// `props` and `room`: a block of a layout's tree as the layout gives it (a share's picture, P8.7); nil is the
    /// slot's own, as `check` and `shot` draw it.
    static func check(_ id: String, in folder: ConfigFolder, dark: Bool, slot: LayoutSlot = .pane,
                      props: JSONValue? = nil, room: CGSize? = nil) async -> Checked {
        let source: PartSource
        do throws(PartProblem) {
            source = try PartFiles.read(id, in: folder)
        } catch {
            return Checked(reply: Reply(code: 1, out: PartTrial(error, id: id).report + "\n"))
        }
        guard PartsRunnerClient.isAvailable else {
            return Checked(reply: .failure(4, SafeStart.isOn ? "mods are off: Coral was opened in a safe start. Open it again without ⌥"
                                                              : "this build carries no runner for mods"))
        }
        let client = PartsRunnerClient()
        // Asked first, with nothing of the Part's: a runner that can't be reached is this place's doing (a sandbox
        // around the command that keeps it from being started), never the view's.
        guard await client.stats() != nil else {
            return Checked(reply: .failure(4, "the runner can't be started from here (a sandbox around this command?). `mods status \(id)` and mods/\(id)/view.error need no runner: they say what the open Coral Terminal found."))
        }
        var drawn = sample(dark: dark, slot: slot, props: props)
        // A copy of one of Coral's own pieces (P4.6 c) reads what the window gives that piece: the sample's tabs.
        if case .object(var object) = drawn {
            for (key, value) in PartsManager.promised(id, sample: true) { object[key] = value }
            drawn = .object(object)
        }
        let data = String(decoding: RunnerCoding.encode(drawn), as: UTF8.self)
        // A view's `data` commands are never run here: each draws with its entry's `sample` (P2.8).
        let now = Date()
        let said = SampleSaid()
        let trial = await PartTrial.run(source, id: id, as: id, data: data, client: client, fill: { ModData.samples($0, at: now) },
                                        provide: sampleProvided(source.manifest, dark: dark, slot: slot, room: room, said: said))
        guard trial.answered else {
            return Checked(reply: .failure(4, "the runner stopped answering. `mods status \(id)` needs no runner."))
        }
        let sampled = said.used ? sampleLine + "\n" : ""
        return Checked(reply: Reply(code: trial.errors.isEmpty ? 0 : 1, out: trial.report + "\n" + sampled), source: source, trial: trial)
    }

    /// What a view is drawn with here: a project and one agent in each of three states, so a list, a filter and an
    /// empty case all have something to show. The same fields a pane hands a Part (`PartData`).
    static func sample(dark: Bool, slot: LayoutSlot = .pane, props: JSONValue? = nil) -> JSONValue {
        func tab(_ id: String, _ kind: AgentKind, _ name: String, _ status: AgentStatus, _ title: String) -> TabItem {
            TabItem(id: id, projectID: "p", groupID: nil, title: title, kind: kind, agentName: name, model: nil, branch: "main",
                    status: status, detail: "", last: "", lastSeen: "")
        }
        return .object(["project": .object(["name": .string("core-api")]), "theme": .string(dark ? "dark" : "light"),
                        "slot": .string(slot.rawValue), "props": props ?? .object([:]), "agents": .array([
            PartData.agent(tab("t1", .claudeCode, "Claude 1", .needsYou, "Add the orders migration")),
            PartData.agent(tab("t2", .codex, "Codex 1", .working, "Fix the flaky auth test")),
            PartData.agent(tab("t3", .openCode, "OpenCode 1", .done, "Bump the README badge")),
        ])])
    }

    /// Whether a check drew with the sample workspace, so its output can say so.
    @MainActor final class SampleSaid {
        var used = false
    }

    /// What `check` and `shot` add when the sample workspace stood in: the person never takes it for their own.
    static let sampleLine = "Drawn with Coral's sample workspace (four made-up projects), not yours: the window gives the mod your own."

    /// `workspace`, `focus` and `app` as a dev build started with `-SampleWorkspace YES` gives them: the sample's four
    /// projects (G2, 2026-11-15: with none, a board drew only the pane's three agents, and its agent thought every other
    /// project waited for a yes). Built only for a view that subscribes to one of them, through the window's own
    /// `ModWorkspaceData.values` with the view's own entries, so `where` and `reads: ["workspace"]` hold as there.
    static func sampleProvided(_ manifest: PartManifest, dark: Bool, slot: LayoutSlot = .pane, room: CGSize? = nil,
                               said: SampleSaid = SampleSaid()) -> @MainActor @Sendable (ModData.Read) -> [String: JSONValue] {
        { read in
            let asked = Set(read.subscribes.values)
            guard !asked.isDisjoint(with: ["workspace", "focus", "app"]) else { return [:] }
            let model = WorkspaceModel(source: SampleWorkspace(busy: false, many: false), homeFolder: "/nonexistent-home")
            let room = room ?? size(for: slot)
            let feed = ModWorkspaceData()
            feed.windows = { [.init(id: "shot", model: model, width: Double(room.width), height: Double(room.height), active: true, dark: dark)] }
            let copy = ModCopy(name: manifest.id, mod: manifest.id, block: nil, project: model.selectedProjectID, window: AnyHashable("shot"),
                               read: read, manifest: manifest)
            let allowed = PartsManager.providable(copy)
            let values = feed.values(copy).filter { read.subscribes[$0.key] != nil && allowed.contains($0.key) }
            if !values.isEmpty { said.used = true }
            return values
        }
    }

    // MARK: logs

    static func logs(_ id: String, in folder: ConfigFolder) -> Reply {
        guard let text = PartFiles.logText(for: id, in: folder) else { return Reply() }
        // A Part's own words, on their way to a terminal: nothing in them moves the cursor or sets a title.
        let plain = String(String.UnicodeScalarView(text.unicodeScalars.filter {
            $0 == "\n" || $0 == "\t" || ($0.properties.generalCategory != .control && $0.properties.generalCategory != .format)
        }))
        let lines = plain.split(separator: "\n", omittingEmptySubsequences: false).suffix(logLines + 1)
        return Reply(out: lines.joined(separator: "\n"))
    }

    // MARK: shot

    static func shot(_ id: String, in folder: ConfigFolder, dark: Bool, slot: LayoutSlot = .pane) async -> Reply {
        let checked = await check(id, in: folder, dark: dark, slot: slot)
        guard let source = checked.source, let tree = checked.trial?.tree, checked.trial?.passes == true else {
            // Nothing to draw: what `check` says is why.
            return checked.reply.code == 0 ? .failure(1, "\(id) drew nothing") : checked.reply
        }
        guard let png = await picture(of: tree, source: source, dark: dark, slot: slot, svgs: checked.trial?.svgs ?? [:]) else {
            return .failure(1, "the picture could not be drawn")
        }
        guard let path = PartFiles.setShot(png, for: id, in: folder) else { return .failure(1, "the picture could not be written into mods/\(id)") }
        return Reply(out: path + "\n" + (checked.reply.out.contains(sampleLine) ? sampleLine + "\n" : ""))
    }

    /// The tree drawn by the renderer the window uses, in a window that is never shown: no screen is read, so no
    /// screen-recording permission is asked.
    /// `svgs`: the SVGs the trial read and drew in time; any other SVG is left out, as the window leaves it.
    static func picture(of tree: PartNode, source: PartSource, dark: Bool, slot: LayoutSlot = .pane,
                        svgs: [String: PartSVGPicture] = [:], room: CGSize? = nil, look: ShownLook? = nil) async -> Data? {
        let shotSize = room ?? size(for: slot)
        // Within the mod's budget, as the window draws them, and decoded off the main thread (S6b security audit).
        let rasters = source.assets.filter { !PartSVG.sniff($0.value) }
        let (stills, allowed) = await Task.detached(priority: .userInitiated) {
            (PartPictures.stills(rasters), PartPictures.withinBudget(rasters))
        }.value
        var pictures: [String: PartPicture] = stills.mapValues { PartPicture(image: NSImage(cgImage: $0.image, size: $0.size)) }
        for (path, data) in rasters where stills[path] == nil && allowed.contains(path) {
            // An animated GIF, which AppKit plays from the file itself.
            if let picture = PartPictures.picture(data) { pictures[path] = picture }
        }
        for (path, svg) in svgs { pictures[path] = PartPictures.vector(svg) }
        let host = PartHost(send: { _ in }, picture: { pictures[$0] })
        // A strip's view is centered top to bottom, as the window lays it out.
        let view = PartSurface(tree: tree, host: host, name: source.manifest.name, alignment: slot == .statusbar ? .leading : .topLeading)
            .frame(width: shotSize.width, height: shotSize.height)
            .background(Theme.canvas)
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.partDrawsSVGInPlace, true)
            // A block of a layout's picture sees the layout's look, as the window hands it to every view.
            .environment(\.look, look)
        return await png(of: view, size: shotSize, dark: dark)
    }

    /// A SwiftUI view drawn offscreen at `size`, as a PNG: a borderless window that is never shown.
    static func png(of view: some View, size: CGSize, dark: Bool) async -> Data? {
        // Under the tests this is the app itself: its Dock icon and its look are not this picture's to change.
        if CommandLine.arguments.contains(flag) {
            NSApplication.shared.setActivationPolicy(.prohibited)
            NSApplication.shared.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        }
        let frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = frame
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        // One turn for what settles after the first layout (the area's own size, a picture).
        try? await Task.sleep(for: .milliseconds(150))
        hosting.layoutSubtreeIfNeeded()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return nil }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        window.contentView = nil
        return bitmap.representation(using: .png, properties: [:])
    }
}
#endif
