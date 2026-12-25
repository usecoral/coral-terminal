import Foundation
import Observation
import SwiftUI
import TerminalKit

/// Starts agents from the start card in a real project (T2.4), one per tab, and closes those tabs. A start: a
/// worktree when asked for, a new tab, the agent's permissions, a one-time start script, then the line that
/// runs it typed into the tab's own shell. The script's status file says whether the agent started; a start
/// that fails leaves the tab a Terminal with a banner (S5). Closing a tab whose start made a worktree asks
/// first whether to remove it (S6). Quick adds (⌘T, a group's "+ ⌄") open a Terminal, or start an agent with
/// its last model and no task, at a `Placement`; they never ask. One per window.
@MainActor
@Observable
final class TabStarter {
    /// Every side effect, so tests run on temp folders and fakes and never start a CLI or touch the home folder.
    struct Seams {
        /// Where the start files go (`~/.coral/start`).
        var home: URL
        var catalog: AgentCatalog
        var permissions: PermissionsStore
        /// The MCP servers configured for this agent kind in the project.
        var servers: @Sendable (_ projectPath: String, _ kind: AgentKind) async -> Set<String>
        var codexTrust: @Sendable (_ codex: URL) async -> CodexHookTrust.Entry?
        /// Coral's hooks for this start (T3.5), or nil: they're off, or Coral Island's cover this agent.
        var agentHooks: @Sendable (_ kind: AgentKind, _ executable: URL) async -> AgentHooks.Launch? = { _, _ in nil }
        /// SW (docs/36 §6.2): the mods' working words for the Claude start Coral is about to make in this project's
        /// folder with this Claude, or nil. Never waits on an ask or a probe.
        var claudeWords: @MainActor (_ projectFolder: String, _ executable: URL) async -> ModSpinner.Draw? = { _, _ in nil }
        /// The start's own settings file holds these words: they are seen now.
        var claudeWordsUsed: @MainActor (_ draw: ModSpinner.Draw) -> Void = { _ in }
        /// The start went without them: they are free for the next start.
        var claudeWordsReleased: @MainActor (_ draw: ModSpinner.Draw) -> Void = { _ in }
        var createWorktree: @Sendable (_ repo: String, _ task: String) async throws -> Worktree
        /// A worktree on a branch a mod named (K10): new branches only, from `from` resolved to its commit (HEAD when nil).
        var createModWorktree: @Sendable (_ repo: String, _ branch: String, _ from: String?) async throws -> Worktree = { _, _, _ in
            throw WorktreeError(message: "No worktrees here.")
        }
        /// docs/42 item 1: the repo's `.env` files git leaves out of a worktree, relative to the repo.
        var envFiles: @Sendable (_ repo: String) async -> [String] = { _ in [] }
        /// Clones them into the worktree; returns the ones copied.
        var copyEnvFiles: @Sendable (_ paths: [String], _ repo: String, _ worktree: String) async -> [String] = { _, _, _ in [] }
        /// The repo's setup command and where it came from (`WorktreeSetup.find`), or nil.
        var findSetup: @Sendable (_ repo: String) async -> WorktreeSetup.Found? = { _ in nil }
        /// Clones the repo's `node_modules` into the worktree; returns the ones cloned.
        var seedDependencies: @Sendable (_ repo: String, _ worktree: String) async -> [String] = { _, _ in [] }
        /// Whether the one-time note that they were copied has shown; asking marks it shown. Tests never show it.
        var envNoticed: @MainActor () -> Bool = { true }
        var repoTop: @Sendable (_ folder: String) async -> String?
        var currentBranch: @Sendable (_ folder: String) async -> String?
        var uncommitted: @Sendable (_ worktree: Worktree) async -> Int?
        /// Returns whether the branch was kept.
        var removeWorktree: @Sendable (_ worktree: Worktree) async throws -> Bool
        /// Each agent's last model, for quick starts.
        var lastStarts: LastStarts
        var pollInterval: Duration = .milliseconds(500)
        var answerTimeout: Duration = .seconds(20)
        /// Waits until every closed tab's host session ended (before their worktree is removed); called with
        /// none too, when no tab had a terminal yet.
        var shellsEnded: @Sendable (_ sessions: [UUID]) async -> Void = { _ in }
        /// The app's settings (T1.6): the default agent and what "+" and ⌘T open. Nil keeps the defaults, so
        /// tests never read the app's file.
        var settings: TerminalSettings? = nil
        /// Whether Claude Code has written the session `id` that ran in `folder` (Reopen, T4.3).
        var claudeSessionWritten: @Sendable (_ id: String, _ folder: String) -> Bool = { id, folder in
            SessionFiles().claudeFile(id: id, folder: folder) != nil
        }
        /// Whether a folder is on this Mac (Reopen, T4.3).
        var folderExists: @Sendable (_ path: String) -> Bool = { path in
            var folder: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && folder.boolValue
        }
        /// This build's `coral-terminal`: what an agent closed in a build room runs its checks with (P8.8).
        var tool: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/coral-terminal").resolvingSymlinksInPath()
        /// Codex's trust for a build room's hook, asked of this Codex with the room's own overrides (P8.8).
        var roomCodexTrust: @Sendable (_ codex: URL, _ overrides: [String]) async -> [CodexHookTrust.Entry]? = { codex, overrides in
            await CodexHookTrust.resolve(codex: codex, overrides: overrides, guard: .default)
        }
        /// Every MCP server this Codex would start, by its own `mcp list` (P8.8): each is turned off in a build room; nil
        /// when Codex didn't answer, and then it doesn't start there.
        var roomCodexServers: @Sendable (_ codex: URL) async -> Set<String>? = { codex in
            #if MAKE_IT_YOURS
            await BuildRoom.codexServers(codex: codex)
            #else
            nil
            #endif
        }

        /// This Mac: the shared catalog, the app's permissions, git, and Codex asked for its hook's trust.
        /// Leftover start files from earlier runs are swept once per app run.
        @MainActor
        static func live(home: URL) -> Seams {
            if !sweptStartFiles {
                sweptStartFiles = true
                Task.detached(priority: .utility) { StartScript.sweep(home: home) }
            }
            return Seams(
                home: home,
                catalog: .shared,
                permissions: .app,
                servers: { path, kind in
                    Set(ConnectionsReader(home: home).mcpServers(projectPath: path)
                        .filter { $0.agent == kind }.map(\.name))
                },
                codexTrust: { codex in await CodexHookTrust.resolve(codex: codex, guard: .default) },
                agentHooks: { kind, executable in await AgentHooks.default.launch(kind: kind, executable: executable) },
                claudeWords: { folder, executable in await ModSpinner.shared?.prepareStart(project: folder, executable: executable) },
                claudeWordsUsed: { draw in ModSpinner.shared?.used(draw) },
                claudeWordsReleased: { draw in ModSpinner.shared?.release(draw) },
                createWorktree: { repo, task in try await Worktrees.create(repo: repo, task: task, home: home) },
                createModWorktree: { repo, branch, from in try await Worktrees.create(repo: repo, branch: branch, from: from, home: home) },
                envFiles: { await WorktreeEnvFiles.list(repo: $0) },
                copyEnvFiles: { paths, repo, worktree in
                    await Task.detached(priority: .userInitiated) {
                        WorktreeEnvFiles.copy(paths, from: repo, to: worktree)
                    }.value
                },
                findSetup: { repo in await Task.detached(priority: .userInitiated) { WorktreeSetup.find(repo: repo) }.value },
                seedDependencies: { repo, worktree in
                    let folders = await WorktreeSetup.dependencyFolders(repo: repo)
                    return await Task.detached(priority: .userInitiated) {
                        WorktreeSetup.seed(folders, from: repo, to: worktree)
                    }.value
                },
                envNoticed: {
                    let key = "CoralTerminalWorktreeEnvNoticed"
                    defer { UserDefaults.standard.set(true, forKey: key) }
                    return UserDefaults.standard.bool(forKey: key)
                },
                repoTop: { await Worktrees.repoTop($0) },
                currentBranch: { await Worktrees.currentBranch($0) },
                uncommitted: { await Worktrees.uncommittedCount($0) },
                removeWorktree: { try await Worktrees.remove($0, home: home).branchKept },
                lastStarts: .shared,
                shellsEnded: { await TabStarter.waitForAll($0) { await SurfaceStore.waitForEnd($0) } },
                settings: .shared)
        }

        @MainActor private static var sweptStartFiles = false
    }

    /// The S6 ask: the tab, its worktree, how many changes aren't committed there, and the other open tabs
    /// whose shells run inside it (a ⌘T Terminal opened from the tab): removing the worktree closes them too.
    struct CloseAsk: Equatable {
        var tab: String
        var worktree: Worktree
        /// Nil while counting, or when git couldn't say.
        var uncommitted: Int?
        /// False until the count came back.
        var counted = false
        /// The other tabs open inside the worktree, in sidebar order, and their titles for the sheet's line.
        var others: [String] = []
        var otherTitles: [String] = []
    }

    @ObservationIgnored let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    @ObservationIgnored let surfaces: SurfaceStore
    @ObservationIgnored let seams: Seams
    /// A tab opened from the card: the window hides the home and gives the tab's terminal the keyboard.
    @ObservationIgnored var onOpened: ((String) -> Void)?
    /// A tab opened by a quick add: the window lights its row, hides the home and focuses its terminal.
    @ObservationIgnored var onQuickAdded: ((String) -> Void)?
    /// Whether the project home is on screen (the window's): ⌘T there opens loose, at the project's end.
    @ObservationIgnored var isHomeShown: () -> Bool = { false }
    /// An agent was asked for where there is no project (Home): the window asks for the project's folder first. An
    /// agent started in the home folder could read all of it, so no start here ever puts one there.
    @ObservationIgnored var pickProjectForAgent: (() -> Void)?
    /// A toast whose pill runs the closure (the window's `WorkspaceUI.showToast(_:action:)`); nil shows it plain.
    @ObservationIgnored var showActionToast: ((Toast, @escaping () -> Void) -> Void)?
    /// Hand off (T5.14), set by the window; its Start opens tabs through `startHandoff`.
    @ObservationIgnored var handoffs: TerminalHandoffs?

    /// The open S6 sheet.
    private(set) var closing: CloseAsk?

    // MARK: A new worktree's .env files and setup (docs/42 item 1)

    /// A question about a worktree just made, while its start waits on the answer: "Copy your .env files?" (the
    /// setting is Ask each time) or "Run this repo's setup?" (a command the person hasn't said yes to yet).
    struct WorktreeAsk: Equatable, Identifiable {
        enum Kind: Equatable { case envFiles([String]), setup(WorktreeSetup.Found) }
        let id = UUID()
        var kind: Kind
        var branch: String
        var isSetup: Bool { if case .setup = kind { true } else { false } }
    }

    /// The asks waiting, oldest first; the window shows the first.
    private(set) var worktreeAsks: [WorktreeAsk] = []
    var worktreeAsk: WorktreeAsk? { worktreeAsks.first }
    @ObservationIgnored private var worktreeAnswers: [UUID: CheckedContinuation<Bool, Never>] = [:]
    /// The setup each new worktree runs before its agent, by the worktree's folder, until its start script takes it.
    @ObservationIgnored private var pendingSetups: [String: StartScript.Setup] = [:]

    /// How long a start an agent or a mod asked for waits on an ask before it goes on without (no files, no setup):
    /// the person may be away, and the agent that asked is waiting on its answer.
    static let worktreeAskWait: Duration = .seconds(30)

    /// Readies a worktree just made: its `.env` files, then its repo's setup (with `node_modules` cloned in first),
    /// which the start script runs before the agent. A start never fails over either. `waitAtMost`: nil (the person's
    /// own start) waits on an ask however long it takes.
    func prepareWorktree(repo: String, into worktree: Worktree, waitAtMost: Duration? = nil, setup: Bool = true) async {
        await bringEnvFiles(repo: repo, into: worktree, waitAtMost: waitAtMost)
        // Read and checked in the worktree, where it runs: one made from another commit has that commit's files.
        guard setup, let found = await seams.findSetup(worktree.path) else { return }
        let path = worktree.path
        guard let approval = await Task.detached(priority: .userInitiated, operation: {
            WorktreeSetup.approval(repo: repo, worktree: path, command: found.command)
        }).value else {
            actions.showToast(Toast(text: "Coral skipped this repo's setup: it runs a file Coral can't check"))
            return
        }
        if !(seams.settings?.worktreeSetupsAllowed.contains(approval) ?? false) {
            guard await ask(.setup(found), branch: worktree.branch, waitAtMost: waitAtMost) else { return }
            seams.settings?.allowWorktreeSetup(approval)
        }
        _ = await seams.seedDependencies(repo, worktree.path)
        pendingSetups[worktree.path] = StartScript.Setup(
            command: found.command, folder: worktree.path, source: found.source.rawValue,
            environment: found.source.environment(root: repo, worktree: worktree.path))
    }

    /// Copies the repo's `.env` files into a worktree just made, as the setting says: at once (with a note the first
    /// time), after the person says yes, or never.
    func bringEnvFiles(repo: String, into worktree: Worktree, waitAtMost: Duration? = nil) async {
        let mode = seams.settings?.worktreeEnvFiles ?? .copy
        guard mode != .off else { return }
        let files = await seams.envFiles(repo)
        guard !files.isEmpty else { return }
        if mode == .ask {
            guard await ask(.envFiles(files), branch: worktree.branch, waitAtMost: waitAtMost) else { return }
        }
        let copied = await seams.copyEnvFiles(files, repo, worktree.path)
        guard !copied.isEmpty, mode == .copy, !seams.envNoticed() else { return }
        let toast = Toast(text: "Copied \(WorktreeEnvFiles.shortList(copied)) into the new worktree", action: "Settings",
                          seconds: 8)
        if let showActionToast {
            showActionToast(toast) { SettingsWindowController.shared.show(page: .general) }
        } else {
            actions.showToast(toast)
        }
    }

    private func ask(_ kind: WorktreeAsk.Kind, branch: String, waitAtMost: Duration?) async -> Bool {
        let ask = WorktreeAsk(kind: kind, branch: branch)
        if let waitAtMost {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: waitAtMost)
                self?.answerWorktreeAsk(ask.id, yes: false)
            }
        }
        return await withCheckedContinuation { continuation in
            worktreeAnswers[ask.id] = continuation
            worktreeAsks.append(ask)
        }
    }

    /// The answer to the ask `id`: yes (Copy, Run it) or no. One already answered (a click on a sheet on its way out,
    /// a wait that ran out) does nothing.
    func answerWorktreeAsk(_ id: UUID, yes: Bool) {
        guard let index = worktreeAsks.firstIndex(where: { $0.id == id }) else { return }
        worktreeAsks.remove(at: index)
        worktreeAnswers.removeValue(forKey: id)?.resume(returning: yes)
    }

    /// Every ask still open is a no: the window is going.
    private func dropWorktreeAsks() {
        for ask in worktreeAsks { answerWorktreeAsk(ask.id, yes: false) }
        pendingSetups = [:]
    }

    /// Whether each project folder is in a git work tree, once read.
    private var gitFolders: [String: Bool] = [:]
    /// The start script each starting tab waits on.
    @ObservationIgnored private var scripts: [String: StartScript] = [:]
    @ObservationIgnored private var polls: [String: Task<Void, Never>] = [:]

    init(actions: CoralActions, surfaces: SurfaceStore, seams: Seams) {
        self.actions = actions
        self.surfaces = surfaces
        self.seams = seams
    }

    var catalog: AgentCatalog { seams.catalog }
    var lastStarts: LastStarts { seams.lastStarts }

    // MARK: Git

    /// Whether the project's folder is a git folder (nil until read, and for a sample project): the worktree
    /// chip is off when it isn't.
    func isGitFolder(_ project: Project) -> Bool? {
        project.folder.flatMap { gitFolders[$0] }
    }

    /// Reads it again (the home shows).
    func refreshGit(_ project: Project) {
        guard let folder = project.folder else { return }
        let repoTop = seams.repoTop
        Task { @MainActor [weak self] in
            let isGit = await repoTop(folder) != nil
            guard let self, self.gitFolders[folder] != isGit else { return }
            self.gitFolders[folder] = isGit
        }
    }

    // MARK: Starting

    /// The start card's ↵ in a real project, loose (not filed) at the top of the project's loose tabs (the
    /// home's card). Returns false (and toasts why) when nothing started, so the card stays with its text;
    /// true once the tab is open, whether or not the agent then starts.
    func start(task: String, kind: AgentKind, model modelID: String?, newWorktree: Bool,
               in project: Project) async -> Bool {
        await start(task: task, kind: kind, model: modelID, newWorktree: newWorktree, in: project, groupID: nil)
    }

    /// The same start filed into `groupID` (nil: loose in the project), or, with `newGroup` (the composer's
    /// "New group…"), into a group made for it whose name is edited in place once the tab is in. `files`: what was
    /// pasted, dropped or attached on the card. Pictures pasted there (in `images`' card folder) are copied into the
    /// new tab's images first, so they last as long as the tab; every path is then listed under the task, and Claude
    /// Code may read their folders without asking (`--add-dir`).
    func start(task: String, kind: AgentKind, model modelID: String?, newWorktree: Bool, in project: Project,
               groupID: String?, newGroup: Bool = false, files: [URL] = [],
               images: PastedImageStore? = nil) async -> Bool {
        guard let folder = project.folder else { return false }
        guard !model.isHome(project.id) else {
            pickProjectForAgent?()
            return false
        }
        guard !TabNames.title(fromTask: task).isEmpty else {
            actions.showToast(Toast(text: "Type a task first"))
            return false
        }
        var worktree: Worktree?
        var working = folder
        if newWorktree {
            guard let top = await seams.repoTop(folder) else {
                gitFolders[folder] = false
                actions.showToast(Toast(text: "Couldn't make a worktree: \(project.name) isn't a git folder"))
                return false
            }
            do {
                let made = try await seams.createWorktree(top, task)
                worktree = made
                await prepareWorktree(repo: top, into: made, setup: kind != .shell)
                working = Worktrees.workingFolder(project: folder, worktree: made)
            } catch {
                actions.showToast(Toast(text: "Couldn't make a worktree: \(Self.message(error))"))
                return false
            }
        }
        var branch = worktree?.branch
        if branch == nil { branch = await seams.currentBranch(folder) }
        guard let tab = actions.openLaunchedTab(title: TabNames.title(fromTask: task), kind: kind,
                                              modelName: modelName(modelID, kind: kind), branch: branch ?? "",
                                              in: project.id, group: groupID, after: nil,
                                              newGroup: newGroup) else { return false }
        // The tab shows at once: its shell must start in the right folder from the first frame.
        surfaces.prepare(tab, folder: working, line: nil)
        let agentName = model.tabs.first { $0.id == tab }?.agentName ?? kind.displayName
        var paths: [String] = []
        if kind != .shell {
            for file in files {
                if let images, StartFiles.isPasted(file, in: images),
                   let copy = await images.saveDropped(file, tab: tab) {
                    images.markSent([copy])
                    paths.append(copy.file.path)
                } else {
                    paths.append(file.path)
                }
            }
        }
        var launch = TabLaunch(kind: kind, agentName: agentName, projectFolder: folder, workingFolder: working,
                               task: StartFiles.task(task, paths: paths), model: modelID, worktree: worktree,
                               state: kind == .shell ? .plain : .starting)
        if kind == .claudeCode { launch.readDirs = StartFiles.readDirs(paths, working: working) }
        actions.setLaunch(launch, for: tab)
        if kind != .shell { lastStarts.record(kind: kind, model: modelID, projectFolder: folder) }
        onOpened?(tab)
        if kind != .shell { await begin(tab, firstTime: true) }
        return true
    }

    /// A start a mod asked for (K10, `agent.start`), settled: by the person's Start on Coral's composer, or, with no
    /// message after the mod's first, by the mod's press alone. The same path as the card's: a worktree when asked for
    /// (on the branch the mod named, new branches only), a tab, the person's own permissions (`begin`), the script.
    /// With no task the agent opens at its own prompt, as ⌘T's quick start does, and the toast names the mod. Never in
    /// Home, never in a project with no folder.
    func startForMod(_ start: ModStart) async -> ModStartOutcome {
        guard start.kind != .shell else { return .failed("a mod starts agents, not Terminals") }
        guard let project = model.projects.first(where: { $0.id == start.projectID }) else { return .failed("that project isn't open") }
        guard !model.isHome(project.id) else { return .failed("agents never start in Home") }
        guard let folder = project.folder else { return .failed("a sample project starts nothing") }
        var worktree: Worktree?
        var working = folder
        switch start.place {
        case .project: break
        case .folder(let tabFolder): working = tabFolder
        case .newWorktree(let branch, let from):
            guard let top = await seams.repoTop(folder) else {
                gitFolders[folder] = false
                return .failed("the project isn't a git folder")
            }
            let name = branch ?? "wt/" + Worktrees.slug(start.task, empty: "agent")
            do {
                let made = try await seams.createModWorktree(top, name, from)
                worktree = made
                await prepareWorktree(repo: top, into: made, waitAtMost: Self.worktreeAskWait)
                working = Worktrees.workingFolder(project: folder, worktree: made)
            } catch {
                // Fixed words: git's own line can quote the branch or a path, and this goes to the mod and the power log.
                return .failed("couldn't make the worktree")
            }
        }
        var branch = worktree?.branch
        if branch == nil { branch = await seams.currentBranch(working) }
        let title = start.task.isEmpty ? TabNames.newSession : TabNames.title(fromTask: start.task)
        guard let tab = actions.openLaunchedTab(title: title.isEmpty ? TabNames.newSession : title, kind: start.kind,
                                              modelName: modelName(start.model, kind: start.kind), branch: branch ?? "",
                                              in: project.id, group: start.groupID, after: nil, newGroup: start.newGroup) else {
            if let worktree { _ = try? await seams.removeWorktree(worktree) }
            return .failed("the tab didn't open")
        }
        let agentName = model.tabs.first { $0.id == tab }?.agentName ?? start.kind.displayName
        // A tab the person didn't open: the toast says whose press it was. Coral's own (not plain), so no layout's
        // notices mod draws, hides or rewords it.
        if let mod = start.announcedBy {
            let filed = model.tabs.first { $0.id == tab }?.groupID.flatMap { model.group($0) }.map { "filed under \($0.name)" } ?? "not filed"
            let place = start.announcedIn.map { " " + $0 } ?? ""
            actions.showToast(Toast(text: "Mod “\(mod)” started \(PreviewPolicy.agentWord(agentName))\(place) · \(filed)", action: "Move", key: "⌘M", tabID: tab))
        }
        surfaces.prepare(tab, folder: working, line: nil)
        actions.setLaunch(TabLaunch(kind: start.kind, agentName: agentName, projectFolder: folder, workingFolder: working,
                                    task: start.task, model: start.model, worktree: worktree, state: .starting), for: tab)
        // A mod's start leaves the person's last agent and model as they were.
        if start.announcedBy == nil { onOpened?(tab) } else { onQuickAdded?(tab) }
        await begin(tab, firstTime: true)
        return .started(tab: tab, branch: branch, worktree: worktree)
    }

    /// AS1 (docs/41 §2.3): a start an agent in a tab asked for, after Coral's checks and the person's yes. The same path
    /// as a mod's (`startForMod`): a worktree when asked for, a tab at the placement the window chose, the person's own
    /// permissions for that kind (`begin`, never flags from the agent), the script. The new tab records who started it and
    /// with what task. It never takes the person's view or keyboard: the tab they had open stays open, and the new tab's
    /// terminal is made at once so its session exists. Never in Home, never in a project with no folder.
    /// `stillMay` is asked again after every wait, right before the tab opens: false aborts, a worktree made here goes.
    func startForAgent(_ start: AgentStart, stillMay: @MainActor () -> Bool = { true }) async -> AgentStartOutcome {
        guard start.kind != .shell else { return .failed("an agent starts agents, not Terminals") }
        guard let project = model.projects.first(where: { $0.id == start.projectID }) else { return .failed("That project isn't open") }
        guard !model.isHome(project.id) else { return .failed("Agents never start in Home") }
        guard let folder = project.folder else { return .failed("A sample project starts nothing") }
        var worktree: Worktree?
        var working = folder
        switch start.place {
        case .project: break
        case .folder(let tabFolder): working = tabFolder
        case .newWorktree(let branch, let from):
            guard let top = await seams.repoTop(folder) else {
                gitFolders[folder] = false
                return .failed("The project isn't a git folder")
            }
            let name = branch ?? "wt/" + Worktrees.slug(start.task, empty: "agent")
            do {
                let made = try await seams.createModWorktree(top, name, from)
                worktree = made
                await prepareWorktree(repo: top, into: made, waitAtMost: Self.worktreeAskWait)
                working = Worktrees.workingFolder(project: folder, worktree: made)
            } catch {
                // Fixed words: git's own line can quote a path.
                return .failed("Couldn't make the worktree")
            }
        }
        var branch = worktree?.branch
        if branch == nil { branch = await seams.currentBranch(working) }
        // The setting, the project's yes or the face's wait may have ended while git worked: nothing opens.
        guard stillMay() else {
            if let worktree { _ = try? await seams.removeWorktree(worktree) }
            return .aborted
        }
        // The lead or its group may have gone while git answered: the tab still opens, loose or after what is left.
        let group = start.groupID.flatMap { model.group($0) }.flatMap { $0.projectID == project.id ? $0.id : nil }
        let after = start.after.flatMap { a in model.tabs.contains { $0.id == a } ? a : nil }
        let shown = model.selectedTabID
        let fallback = start.task.isEmpty ? TabNames.newSession : TabNames.title(fromTask: start.task)
        let title = start.title ?? (fallback.isEmpty ? TabNames.newSession : fallback)
        guard let tab = actions.openLaunchedTab(title: title, kind: start.kind, modelName: modelName(start.model, kind: start.kind),
                                              branch: branch ?? "", in: project.id, group: group, after: after) else {
            if let worktree { _ = try? await seams.removeWorktree(worktree) }
            return .failed("The tab didn't open")
        }
        actions.updateTab(tab) {
            $0.startedBy = start.startedBy
            $0.startedTask = start.task.isEmpty ? nil : String(start.task.prefix(TabItem.startedTaskLimit))
        }
        // The person's view stays where it was: opening a tab selects it.
        if let shown, shown != tab, model.tabs.contains(where: { $0.id == shown }) { _ = actions.perform(.tabFocus(shown)) }
        surfaces.prepare(tab, folder: working, line: nil)
        actions.setLaunch(TabLaunch(kind: start.kind, agentName: model.tabs.first { $0.id == tab }?.agentName ?? start.kind.displayName,
                                    projectFolder: folder, workingFolder: working, task: start.task, model: start.model,
                                    worktree: worktree, state: .starting), for: tab)
        await begin(tab, firstTime: true)
        // The run the lead may act on: this start's, saved with the tab. None (the start failed) holds nothing.
        if let run = model.launches[tab]?.resumeKey { actions.updateTab(tab) { $0.startedRun = run } }
        // Its terminal now, shown or not, so the lead hears its alias: the host has the session from here on.
        if model.launches[tab]?.state == .starting { _ = surfaces.surface(for: tab) }
        return .started(tab: tab, session: surfaces.session(of: tab))
    }

    /// Hand off's Start (T5.14): a new `kind` tab right under `old`, in its group and folder (its worktree too), named
    /// like it, with `prompt` as the task and `readDirs` the folders it may read. Nil when nothing opened.
    func startHandoff(kind: AgentKind, from old: TabItem, prompt: String, readDirs: [String],
                      into target: String? = nil) async -> String? {
        // A target removed since the drop: under the old tab, as the card then says.
        let target = target.flatMap { t in model.projects.contains { $0.id == t } ? t : nil }
        // A build room's agent hands off nothing (P8.8): a note from it would start a plain session outside its room.
        guard model.launches[old.id]?.room == nil, !RoomTab.isInRoom(model.launches[old.id]?.workingFolder ?? "") else { return nil }
        // Never into Home, whoever asked: no agent starts in ~.
        if let target, model.isHome(target) { return nil }
        let here = target == nil || target == old.projectID
        guard let project = model.projects.first(where: { $0.id == (target ?? old.projectID) }), let folder = project.folder
        else { return nil }
        let previous = model.launches[old.id]
        // Into another project (a drop, Figma AG5): at its folder, on top of its loose tabs.
        let working = here ? previous?.workingFolder ?? folder : folder
        // The same agent keeps its model; another one starts on its default.
        let modelID = previous?.kind == kind ? previous?.model : nil
        guard let tab = actions.openLaunchedTab(title: old.title, kind: kind, modelName: modelName(modelID, kind: kind),
                                              branch: here ? old.branch : "", in: project.id,
                                              group: here ? old.groupID : nil, after: here ? old.id : nil)
        else { return nil }
        if !here { fillBranch(of: tab, folder: folder) }
        surfaces.prepare(tab, folder: working, line: nil)
        let agentName = model.tabs.first { $0.id == tab }?.agentName ?? kind.displayName
        var launch = TabLaunch(kind: kind, agentName: agentName, projectFolder: folder, workingFolder: working,
                               task: prompt, model: modelID, worktree: nil, state: .starting)
        launch.readDirs = readDirs
        actions.setLaunch(launch, for: tab)
        onOpened?(tab)
        await begin(tab, firstTime: true)
        return tab
    }

    /// P8.8: a new tab for an agent building a mod from someone else's recipe, closed in `room`, titled with the mod's
    /// name: right after the open tab, in its group, when the open project is a real one; else at the end of the first
    /// real project. Never in Home (no agent starts there, whatever folder it would run in), never in a sample project.
    /// The agent never sees the project's folder, only its room. Nil when nothing opened (the room is then the caller's
    /// to discard).
    func startInRoom(_ room: RoomTab, kind: AgentKind) async -> String? {
        guard kind == .claudeCode || kind == .codex, let place = roomPlacement(),
              let project = model.projects.first(where: { $0.id == place.projectID }), let folder = project.folder,
              let tab = actions.openLaunchedTab(title: room.title, kind: kind, modelName: nil, branch: "", in: project.id,
                                                group: place.groupID, after: place.afterTab) else { return nil }
        surfaces.prepare(tab, folder: room.url.path, line: nil)
        let agentName = model.tabs.first { $0.id == tab }?.agentName ?? kind.displayName
        actions.setLaunch(TabLaunch(kind: kind, agentName: agentName, projectFolder: folder, workingFolder: room.url.path,
                                    task: "", state: .starting, room: room), for: tab)
        onOpened?(tab)
        await begin(tab, firstTime: true)
        return tab
    }

    /// Where a build room's tab goes: by the open tab in the open project when that is a real one, else last in the
    /// first real project; nil with none.
    func roomPlacement() -> Placement? {
        let real = { (project: Project) in !self.model.isHome(project.id) && project.folder != nil }
        if !model.allShown, let project = model.selectedProject, real(project) {
            let tab = isHomeShown() ? nil : model.selectedTab.flatMap { $0.projectID == project.id ? $0 : nil }
            return Placement(projectID: project.id, groupID: tab?.groupID, afterTab: tab?.id, folder: nil)
        }
        return model.projects.first(where: real).map { Placement(projectID: $0.id, groupID: nil, afterTab: nil, folder: nil) }
    }

    /// The agent the start card opens on: Settings' Default agent while it is on this Mac, else the one started
    /// last while it is still on this Mac, else the first one on this Mac; nil before the first look found any.
    func defaultKind() -> AgentKind? {
        Self.defaultKind(settings: seams.settings, lastStarts: lastStarts, catalog: catalog)
    }

    /// The rule itself, for whatever needs the start card's choice without a window (`app.agents`).
    static func defaultKind(settings: TerminalSettings?, lastStarts: LastStarts, catalog: AgentCatalog) -> AgentKind? {
        if let chosen = settings?.defaultAgent, catalog.installed(chosen) != nil { return chosen }
        if let last = lastStarts.lastKind, catalog.installed(last) != nil { return last }
        return catalog.installed.first?.kind
    }

    /// The model the start card opens on for `kind`: its last one in this project, else its last anywhere;
    /// nil is Default.
    func defaultModel(for kind: AgentKind, in project: Project) -> String? {
        guard kind != .shell else { return nil }
        return lastStarts.pick(kind: kind, projectFolder: project.folder)?.model
    }

    /// How many changes aren't committed in a worktree (Overview's Worktrees), nil when git can't say. A sample
    /// launch's worktree is never read.
    func uncommitted(in worktree: Worktree, sample: Bool) async -> Int? {
        guard !sample else { return nil }
        return await seams.uncommitted(worktree)
    }

    /// What the header shows for a model id: its name in the agent's list, else the id; nil (Default) is the
    /// list's default name, or nil when it has none.
    private func modelName(_ modelID: String?, kind: AgentKind) -> String? {
        let list = kind == .shell ? nil : catalog.models[kind]
        return modelID.map { id in list?.options.first { $0.id == id }?.name ?? id } ?? list?.defaultName
    }

    /// The banner's Try again (⌘R): looks for the agent again, then a fresh script (and a new Claude session id,
    /// which Claude never reuses) typed into the tab's own shell.
    func tryAgain(_ tab: String) async {
        guard var launch = model.launches[tab], launch.failure != nil else { return }
        if launch.isSample {
            actions.showToast(Toast(text: "Sample tab: nothing starts"))
            return
        }
        // Starting again right away, so a second ⌘R does nothing.
        launch.state = .starting
        actions.setLaunch(launch, for: tab)
        // Its old name may be taken by now.
        let taken = model.tabs.contains { $0.id != tab && $0.kind == launch.kind && $0.agentName == launch.agentName }
        if taken {
            launch.agentName = model.nextAgentName(launch.kind)
            actions.setLaunch(launch, for: tab)
        }
        actions.updateTab(tab) {
            $0.kind = launch.kind
            $0.agentName = launch.agentName
            $0.status = .working
            $0.detail = ""
            $0.last = "Starting…"
        }
        await catalog.refreshNow()
        await begin(tab, firstTime: false)
    }

    /// The banner's Dismiss (Esc): the banner goes, the tab stays a Terminal.
    func dismissFailure(_ tab: String) {
        guard var launch = model.launches[tab], launch.failure != nil else { return }
        launch.state = .plain
        actions.setLaunch(launch, for: tab)
    }

    /// Permissions, the script, then the line into the tab's shell and polling once it is typed.
    private func begin(_ tab: String, firstTime: Bool) async {
        guard let asked = model.launches[tab] else { return }
        let kind = asked.kind
        // A start right after launch, before the first look for agents ended, waits for it.
        if !catalog.hasLoaded { await catalog.refreshNow() }
        guard let agent = catalog.installed(kind) else {
            fail(tab, .missing(executable: InstalledAgents.executableName(kind)))
            return
        }
        // A build room's tab (P8.8) starts only closed in its room, never through the person's own permissions.
        if let room = asked.room {
            await beginInRoom(tab, room: room, kind: kind, agent: agent.executable, firstTime: firstTime)
            return
        }
        let servers = await seams.servers(asked.projectFolder, kind)
        let hooks = await seams.agentHooks(kind, agent.executable)
        // Coral's hooks bring the guard's trust with theirs.
        let trust = kind == .codex && hooks?.codexArguments == nil ? await seams.codexTrust(agent.executable) : nil
        // Closed while Coral looked.
        guard let launch = model.launches[tab], launch.state == .starting else { return }
        // F.8: company rules Coral can't read fail strict. Not every agent's start can hold "everything off" without
        // the guard (Codex with no hook trust), so none starts.
        if kind != .shell, seams.permissions.refusesAgentStarts() {
            fail(tab, .companyRules)
            return
        }
        // Claude Code only: the words this start's own settings file carries (SW), drawn last, after every check.
        let words = kind == .claudeCode ? await seams.claudeWords(launch.projectFolder, agent.executable) : nil
        // Closed while Coral drew them: they go back.
        guard model.launches[tab]?.state == .starting else {
            if let words { seams.claudeWordsReleased(words) }
            return
        }
        let permission = seams.permissions.startAgent(id: tab, kind: kind, project: launch.projectFolder,
                                                      servers: servers, codexTrust: trust, hooks: hooks, words: words?.setting)
        if let words { permission.ownWords ? seams.claudeWordsUsed(words) : seams.claudeWordsReleased(words) }
        let command = StartCommand.make(kind: kind, executable: agent.executable, launch: permission,
                                        model: launch.model, readDirs: launch.readDirs, resume: launch.resumes)
        run(tab, command: command, launch: launch, task: launch.task, firstTime: firstTime)
    }

    /// P8.8: an agent building a mod from someone else's recipe, closed in its room (`BuildRoom`): the room's own
    /// start goes to `StartCommand` as it is, with its first message as the task. Never the person's permissions, hooks,
    /// model or servers; an agent Coral can't close in fails, and nothing else is ever started in its place.
    private func beginInRoom(_ tab: String, room: RoomTab, kind: AgentKind, agent: URL, firstTime: Bool) async {
        #if MAKE_IT_YOURS
        let buildRoom = room.buildRoom
        let tool = seams.tool
        var trust: [CodexHookTrust.Entry]?
        var servers: Set<String> = []
        if kind == .codex {
            trust = await seams.roomCodexTrust(agent, [buildRoom.codexHookOverride(tool: tool)])
            // Every server this Codex would start, by its own list, each turned off by name. No list, no start.
            guard let listed = await seams.roomCodexServers(agent) else {
                if model.launches[tab]?.state == .starting { fail(tab, .notClosedIn) }
                return
            }
            servers = listed
        }
        guard let launch = model.launches[tab], launch.state == .starting, launch.room == room else { return }
        if seams.permissions.refusesAgentStarts() {
            fail(tab, .companyRules)
            return
        }
        guard let start = buildRoom.launch(for: kind, agent: agent, tool: tool, codexTrust: trust, codexServers: servers) else {
            fail(tab, .notClosedIn)
            return
        }
        let command = StartCommand.make(kind: kind, executable: start.executable, launch: start.permission, model: nil)
        var closed = launch
        closed.workingFolder = start.folder.path
        run(tab, command: command, launch: closed, task: start.message, firstTime: firstTime)
        #else
        fail(tab, .notClosedIn)
        #endif
    }

    /// The script written and its line typed into the tab's shell (or waiting for it), then polled.
    private func run(_ tab: String, command: StartCommand, launch: TabLaunch, task: String, firstTime: Bool) {
        var launch = launch
        let script = StartScript.make(home: seams.home)
        // A worktree made for this start runs its setup first, once: a restart of the tab never runs it again.
        let setup = launch.worktree.flatMap { pendingSetups.removeValue(forKey: $0.path) }
        do {
            try script.write(command: command, workingFolder: launch.workingFolder, agentName: launch.kind.displayName,
                             folderShown: Project.shownPath(launch.workingFolder), task: task, setup: setup)
        } catch {
            fail(tab, .couldNotWrite)
            return
        }
        launch.sessionID = command.sessionID
        launch.scriptID = script.id
        actions.setLaunch(launch, for: tab)
        scripts[tab] = script
        let typed: @MainActor () -> Void = { [weak self] in self?.poll(tab, script) }
        if firstTime {
            surfaces.prepare(tab, folder: launch.workingFolder, line: script.typedLine, onTyped: typed)
        } else {
            surfaces.type(tab, line: script.typedLine, onTyped: typed)
        }
    }

    /// The tab's Last while a new worktree's setup runs.
    nonisolated static let settingUp = "Setting up"

    /// Reads the status file every `pollInterval` from the moment the line was typed; no answer within
    /// `answerTimeout` is a failure. Stops when the tab goes or starts again.
    private func poll(_ tab: String, _ script: StartScript) {
        polls[tab]?.cancel()
        let interval = seams.pollInterval
        let timeout = seams.answerTimeout
        polls[tab] = Task { @MainActor [weak self] in
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: timeout)
            var settingUp = false
            while !Task.isCancelled {
                guard let self else { return }
                guard self.model.launches[tab]?.scriptID == script.id,
                      self.model.launches[tab]?.state == .starting else {
                    if self.model.launches[tab] == nil { self.cleanUp(tab) }
                    return
                }
                if let status = script.readStatus() {
                    guard status == .settingUp else {
                        self.finish(tab, status)
                        return
                    }
                    // The setup may install for minutes: the wait is the setup's own from here.
                    if !settingUp {
                        settingUp = true
                        self.actions.updateTab(tab) { $0.last = Self.settingUp }
                    }
                }
                // A setup may install for as long as it takes; it ends with `started`, or the tab goes.
                if !settingUp, clock.now >= deadline {
                    self.fail(tab, .noAnswer)
                    return
                }
                try? await Task.sleep(for: interval)
            }
        }
    }

    private func finish(_ tab: String, _ status: StartScript.Status) {
        guard var launch = model.launches[tab] else { return }
        switch status {
        case .started:
            cleanUp(tab)
            launch.state = .started
            actions.setLaunch(launch, for: tab)
            actions.updateTab(tab) { $0.last = "Started" }
        case .missing: fail(tab, .missing(executable: InstalledAgents.executableName(launch.kind)))
        case .noFolder: fail(tab, .noFolder)
        case .failed: fail(tab, .failed)
        case .settingUp: break
        }
    }

    /// The tab becomes a Terminal that "didn't start" (S5); the launch keeps what was asked for.
    private func fail(_ tab: String, _ failure: StartFailure) {
        cleanUp(tab)
        guard var launch = model.launches[tab] else { return }
        launch.state = .failed(failure)
        actions.setLaunch(launch, for: tab)
        actions.updateTab(tab) {
            $0.kind = .shell
            $0.agentName = AgentKind.shell.displayName
            $0.status = .idle
            $0.detail = "didn't start"
        }
    }

    /// Removes the tab's start files and stops waiting on them.
    private func cleanUp(_ tab: String) {
        polls.removeValue(forKey: tab)?.cancel()
        scripts.removeValue(forKey: tab)?.cleanUp()
    }

    // MARK: Quick add

    /// Where a quick add puts its tab and starts its shell.
    struct Placement: Equatable, Sendable {
        var projectID: String
        /// nil: loose in the project.
        var groupID: String?
        /// Insert right after this tab; nil: last in the group.
        var afterTab: String?
        /// Where the shell starts; nil: the project's folder (sample: home).
        var folder: String?
    }

    /// ⌘T: right after the open tab, its group, its folder (a launched tab's workingFolder, so a worktree tab's
    /// worktree); with no tab open (the home): loose at the end of the project, the project's folder. In All, and
    /// before there is any project, it is a Terminal with no project: loose on top of Home, in Home's start folder.
    /// `beside` (⌘D): always by the open tab, whatever the sidebar lists.
    func placementForNewTab(beside: Bool = false) -> Placement? {
        if !beside, model.allShown || model.selectedProject == nil { return placementInHome() }
        guard let project = model.selectedProject else { return nil }
        if !isHomeShown(), let tab = model.selectedTab {
            // Beside a build room's tab (P8.8), the project's folder: nothing but its own agent starts in a room.
            let launch = model.launches[tab.id]
            return Placement(projectID: project.id, groupID: tab.groupID, afterTab: tab.id,
                             folder: launch?.room == nil ? launch?.workingFolder ?? project.folder : project.folder)
        }
        return Placement(projectID: project.id, groupID: nil, afterTab: nil, folder: project.folder)
    }

    /// A Terminal with no project (All's ⌘T, ⌥⌘T from anywhere): loose on top of Home, in its start folder.
    func placementInHome() -> Placement {
        Placement(projectID: actions.homeProject(), groupID: nil, afterTab: nil, folder: homeStartFolder)
    }

    /// T2.11 (Figma K6): where a Terminal in Home starts: the folder picked in All's menu, else the one most projects
    /// sit in, else the home folder (`HomeStart`).
    var homeStartFolder: String {
        HomeStart.folder(chosen: seams.settings?.homeStartFolder,
                         projectFolders: model.listedProjects.compactMap(\.folder), home: model.homeFolder,
                         isFolder: HomeStart.isFolder)
    }

    /// "+" on a group: last in the group, the project's folder.
    func placement(forGroup group: TabGroup) -> Placement {
        Placement(projectID: group.projectID, groupID: group.id, afterTab: nil,
                  folder: model.projects.first { $0.id == group.projectID }?.folder)
    }

    /// What "+" and ⌘T open (Settings › General › "+ and ⌘T open"): nil is a plain Terminal. Your last agent
    /// and Same as the open tab fall back to a Terminal when that agent isn't on this Mac, or the open tab is one.
    nonisolated static func newTabKind(_ choice: TerminalSettings.NewTabOpens, lastKind: AgentKind?,
                                       openTab: AgentKind?, installed: (AgentKind) -> Bool) -> AgentKind? {
        let kind: AgentKind? = switch choice {
        case .terminal: nil
        case .lastAgent: lastKind
        case .sameAsOpenTab: openTab
        }
        guard let kind, kind != .shell, installed(kind) else { return nil }
        return kind
    }

    /// True while "+" and ⌘T open a plain Terminal (Settings' "+ and ⌘T open"), so a "Terminal" button may show ⌘T.
    var newTabIsTerminal: Bool { (seams.settings?.newTabOpens ?? .terminal) == .terminal }

    /// "+" and ⌘T: a Terminal, or the agent Settings asks for, at `placement`.
    func openNewTab(at placement: Placement) {
        let kind = Self.newTabKind(seams.settings?.newTabOpens ?? .terminal, lastKind: lastStarts.lastKind,
                                   openTab: model.selectedTab?.kind) { [catalog] in catalog.installed($0) != nil }
        // Home takes Terminals only.
        guard let kind, !model.isHome(placement.projectID) else {
            openTerminal(at: placement)
            return
        }
        Task { await startAgent(kind, at: placement) }
    }

    /// A plain Terminal at `placement`, selected, home hidden, its terminal focused, its row glowing. Real
    /// project: a plain launch whose shell starts in the folder, the branch filled in once git says. Sample:
    /// a sample Terminal tab. `paste`: text put at its prompt, not run (Run in shell), with `title` for the tab.
    /// Returns the new tab's id.
    @discardableResult
    /// `command`: a mod's command tab (docs/36 §7.3): the session starts with it as its process, with no shell; a
    /// sample project runs none.
    func openTerminal(at placement: Placement, paste: String? = nil, title: String? = nil,
                      command: OpenRequest.Create.Command? = nil) -> String? {
        guard let project = model.projects.first(where: { $0.id == placement.projectID }) else { return nil }
        guard let projectFolder = project.folder else {
            // A sample project runs nothing: no command tab there.
            if command != nil { return nil }
            let tab = actions.openSampleTab(kind: .shell, modelName: nil, in: project.id,
                                            group: placement.groupID, after: placement.afterTab)
            if let tab {
                if let title { actions.updateTab(tab) { $0.title = title } }
                if let paste { surfaces.pasteWhenReady(tab, text: paste) }
                onQuickAdded?(tab)
            }
            return tab
        }
        let working = placement.folder ?? projectFolder
        guard let tab = actions.openLaunchedTab(title: title ?? AgentKind.shell.displayName, kind: .shell, modelName: nil,
                                              branch: knownBranch(working), in: project.id, group: placement.groupID,
                                              after: placement.afterTab) else { return nil }
        surfaces.prepare(tab, folder: working, line: nil, command: command)
        if let paste { surfaces.pasteWhenReady(tab, text: paste) }
        actions.setLaunch(TabLaunch(kind: .shell, agentName: AgentKind.shell.displayName, projectFolder: projectFolder,
                                  workingFolder: working, task: "", state: .plain), for: tab)
        onQuickAdded?(tab)
        fillBranch(of: tab, folder: working)
        return tab
    }

    /// Start again (T6.4): a new Terminal right after `tab` in its group (a server started outside Coral: loose in
    /// `project`), in `folder`, named after `command` (one line, its words already quoted). `now`: it runs as the shell
    /// starts; else it waits at the prompt for Return (`ServerWatch.start` says which).
    @discardableResult
    func runServer(_ command: String, in folder: String, beside tab: TabItem?, project: String, now: Bool) -> String? {
        let placement = Placement(projectID: tab?.projectID ?? project, groupID: tab?.groupID, afterTab: tab?.id,
                                  folder: folder)
        guard now else { return openTerminal(at: placement, paste: command, title: Self.title(forCommand: command)) }
        guard let id = openTerminal(at: placement, title: Self.title(forCommand: command)) else { return nil }
        surfaces.prepare(id, folder: folder, line: command)
        return id
    }

    /// A saved command (T2.14): a new Terminal named `title`, after `tab` when given (else at the end of the project),
    /// in `folder`, the line typed and run as the shell starts.
    @discardableResult
    func runCommand(_ command: String, title: String, in folder: String, beside tab: TabItem?, project: String) -> String? {
        let placement = Placement(projectID: tab?.projectID ?? project, groupID: tab?.groupID, afterTab: tab?.id,
                                  folder: folder)
        guard let id = openTerminal(at: placement, title: title) else { return nil }
        surfaces.prepare(id, folder: folder, line: command)
        return id
    }

    /// Run in shell (T5.4): a new Terminal right after `tab`, in its group and folder, named after the command's
    /// first line, with the command at its prompt and not run.
    func runInShell(_ command: String, beside tab: TabItem) {
        guard let project = model.projects.first(where: { $0.id == tab.projectID }) else { return }
        let folder = model.launches[tab.id]?.workingFolder ?? project.folder
        openTerminal(at: Placement(projectID: project.id, groupID: tab.groupID, afterTab: tab.id, folder: folder),
                     paste: command, title: Self.title(forCommand: command))
    }

    /// A Terminal's title from a command: its first line, at most 40 characters.
    nonisolated static func title(forCommand command: String) -> String {
        let first = command.split(separator: "\n").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !first.isEmpty else { return AgentKind.shell.displayName }
        return first.count > 40 ? String(first.prefix(39)) + "…" : first
    }

    /// An agent at `placement` with its last settings (its last model here, else its last anywhere, else
    /// Default) and no task: it opens on its own prompt, in a tab titled "New session". Real project: the same
    /// start as the card's (permissions, script, status). Sample: a sample tab.
    func startAgent(_ kind: AgentKind, at placement: Placement) async {
        guard kind != .shell else {
            openTerminal(at: placement)
            return
        }
        guard let project = model.projects.first(where: { $0.id == placement.projectID }) else { return }
        guard !model.isHome(project.id) else {
            pickProjectForAgent?()
            return
        }
        let modelID = lastStarts.pick(kind: kind, projectFolder: project.folder)?.model
        guard let projectFolder = project.folder else {
            if let tab = actions.openSampleTab(kind: kind, modelName: modelName(modelID, kind: kind), in: project.id,
                                             group: placement.groupID, after: placement.afterTab) {
                onQuickAdded?(tab)
            }
            return
        }
        let working = placement.folder ?? projectFolder
        guard let tab = actions.openLaunchedTab(title: TabNames.newSession, kind: kind,
                                              modelName: modelName(modelID, kind: kind),
                                              branch: knownBranch(working),
                                              in: project.id, group: placement.groupID,
                                              after: placement.afterTab) else { return }
        surfaces.prepare(tab, folder: working, line: nil)
        let agentName = model.tabs.first { $0.id == tab }?.agentName ?? kind.displayName
        actions.setLaunch(TabLaunch(kind: kind, agentName: agentName, projectFolder: projectFolder,
                                  workingFolder: working, task: "", model: modelID, state: .starting), for: tab)
        lastStarts.record(kind: kind, model: modelID, projectFolder: projectFolder)
        onQuickAdded?(tab)
        fillBranch(of: tab, folder: working)
        await begin(tab, firstTime: true)
    }

    /// Reopen (T4.3): a closed tab back where it was, with its own id. An agent with a session id resumes it in its
    /// folder through the same start as any agent (permissions, script, status). Any other comes back as a Terminal in
    /// its folder, and an agent's tab says why: no session to resume, or its folder is gone (a Terminal then opens in
    /// the project's). False when its project is gone or has no folder.
    @discardableResult
    func reopen(_ closed: ClosedTabRecord) -> Bool {
        guard let project = model.projects.first(where: { $0.id == closed.projectID }),
              let projectFolder = project.folder else { return false }
        // A build room's tab never comes back (P8.8): its room went with it, and nothing starts plain in one.
        guard !RoomTab.isInRoom(closed.cwd) else { return false }
        let agent = closed.agent
        let folderThere = seams.folderExists(closed.cwd)
        let working = folderThere ? closed.cwd : projectFolder
        let session = StartCommand.resumable(closed.sessionID)
        // Only a worktree still on disk comes back with the tab, so ⌘W asks about it again.
        let worktree = closed.worktree.flatMap { path in
            closed.worktreeRepo.flatMap { seams.folderExists(path) ? Worktree(repo: $0, path: path, branch: closed.branch ?? "") : nil }
        }
        let why: String? = switch agent {
        case nil: nil
        case _ where !folderThere: "Its folder is gone."
        case _ where session == nil: "No session to resume."
        // An agent no longer on this Mac fails its start like any other: the banner says so and offers Try again.
        default: nil
        }
        let kind = why == nil ? agent ?? .shell : .shell
        // Claude Code writes its session at the first message: a tab closed before one has nothing to resume, so its
        // agent starts fresh, as it was.
        let resumes = kind == .claudeCode ? session.flatMap { seams.claudeSessionWritten($0, working) ? $0 : nil } : session
        guard actions.reopenTab(id: closed.id, projectID: project.id, groupID: closed.groupID, position: closed.position,
                                title: closed.title, kind: kind, agentName: closed.agentName, modelName: closed.model,
                                branch: closed.branch ?? knownBranch(working), why: why,
                                startedBy: closed.startedBy, startedTask: closed.startedTask) else { return false }
        let name = model.tabs.first { $0.id == closed.id }?.agentName ?? kind.displayName
        guard kind != .shell, let session else {
            surfaces.prepare(closed.id, folder: working, line: nil)
            actions.setLaunch(TabLaunch(kind: .shell, agentName: name, projectFolder: projectFolder, workingFolder: working,
                                        task: "", worktree: worktree, state: .plain), for: closed.id)
            onQuickAdded?(closed.id)
            fillBranch(of: closed.id, folder: working)
            return true
        }
        actions.setLaunch(TabLaunch(kind: kind, agentName: name, projectFolder: projectFolder, workingFolder: working,
                                    task: "", model: closed.modelID, sessionID: resumes, resumes: resumes,
                                    worktree: worktree, state: .starting), for: closed.id)
        onQuickAdded?(closed.id)
        fillBranch(of: closed.id, folder: working)
        Task { await begin(closed.id, firstTime: true) }
        return true
    }

    // MARK: Restore after restart (T4.2)

    /// A restored agent tab (`awaitingRestore`) resumes its session in its own folder, where it is, through the same
    /// start as any agent (permissions, script, status). `check` is what `ResumeGuard` found; anything but free, no
    /// session, or a gone folder leaves the tab a Terminal that says why, in the tab and on its hover card. A Claude
    /// session never written (no first message) starts fresh, as Reopen does. `run`: make its terminal now, so the
    /// agent runs before the tab is shown. Returns whether an agent started.
    @discardableResult
    func resumeRestored(_ tab: String, check: ResumeGuard.Check, run: Bool = true) async -> Bool {
        guard var launch = model.launches[tab], launch.state == .awaitingRestore else { return false }
        let name = model.tabs.first { $0.id == tab }?.agentName ?? launch.kind.displayName
        let session = StartCommand.resumable(launch.resumes)
        let why: String? = if launch.room != nil || RoomTab.isInRoom(launch.workingFolder) {
            "It was building a mod closed in its own folder, so \(name) didn't resume."
        } else if !seams.folderExists(launch.workingFolder) {
            "Its folder is gone, so \(name) didn't resume."
        } else if session == nil {
            "No session to resume, so \(name) didn't start."
        } else {
            switch check {
            case .free: nil
            case .running(let pid?): "Its session already runs in process \(pid), so \(name) didn't resume here."
            case .running(nil): "Its session is open in another Codex, so \(name) didn't resume here."
            case .unknown: "Couldn't check whether its session already runs, so \(name) didn't resume."
            }
        }
        if let why {
            skipRestored(tab, why: why)
            return false
        }
        if launch.kind == .claudeCode, let session, !seams.claudeSessionWritten(session, launch.workingFolder) {
            launch.resumes = nil
            launch.sessionID = nil
        }
        launch.state = .starting
        actions.setLaunch(launch, for: tab)
        // Idle until its hooks say otherwise: a resumed agent waits at its prompt, and its state from before the
        // restart no longer holds.
        actions.updateTab(tab) {
            $0.status = .idle
            $0.last = "Resuming…"
            $0.since = nil
        }
        fillBranch(of: tab, folder: launch.workingFolder)
        await begin(tab, firstTime: true)
        // A start that failed (agent gone, company rules) is a Terminal with its banner now.
        guard model.launches[tab]?.state == .starting else { return false }
        if run { _ = surfaces.surface(for: tab) }
        return true
    }

    /// A restored agent tab that won't resume: a Terminal in its folder (the project's when its own is gone) whose
    /// shell first prints `why`, and whose hover card says it too. The tab keeps its agent's session in the database,
    /// so Copy resume command and Recently closed still have it.
    func skipRestored(_ tab: String, why: String) {
        guard let launch = model.launches[tab], launch.state == .awaitingRestore else { return }
        // A build room's tab that won't resume is a Terminal outside it: its room goes (P8.8).
        launch.room?.discard()
        let folder = launch.room == nil && seams.folderExists(launch.workingFolder) ? launch.workingFolder : launch.projectFolder
        actions.setLaunch(TabLaunch(kind: .shell, agentName: AgentKind.shell.displayName,
                                    projectFolder: launch.projectFolder, workingFolder: folder, task: "",
                                    worktree: launch.worktree, state: .plain), for: tab)
        actions.updateTab(tab) {
            $0.kind = .shell
            $0.agentName = AgentKind.shell.displayName
            $0.model = nil
            $0.effort = nil
            $0.status = .idle
            $0.since = nil
            $0.detail = $0.branch
            $0.last = why
        }
        let note = StartScript.make(home: seams.home)
        if (try? note.writeNote("Coral: " + why)) != nil {
            surfaces.prepare(tab, folder: folder, line: note.typedLine)
        } else {
            surfaces.prepare(tab, folder: folder, line: nil)
        }
    }

    /// The ones not picked: they close into Recently closed, agents with their sessions, so ⇧⌘T brings any back.
    func closeRestored(_ tabs: [String]) {
        closeAsked(tabs)
    }

    /// The "⌄" row's second line: "Opus · last used here", "Opus · last used", or the model Default means
    /// ("Opus", else "Default") for an agent never started.
    func reuseLine(for kind: AgentKind, project: Project) -> String {
        guard let pick = lastStarts.pick(kind: kind, projectFolder: project.folder) else {
            return modelName(nil, kind: kind) ?? "Default"
        }
        let name = modelName(pick.model, kind: kind) ?? "Default"
        return name + (pick.here ? " · last used here" : " · last used")
    }

    /// The branch another launched tab in `folder` shows, so a quick add opens with it at once ("" when none
    /// does); `fillBranch` then asks git.
    private func knownBranch(_ folder: String) -> String {
        model.tabs.first { model.launches[$0.id]?.workingFolder == folder && !$0.branch.isEmpty }?.branch ?? ""
    }

    /// A Terminal moved to another project (All by project): when `idle` says its shell sits at an empty prompt, it goes
    /// to the project's folder (`cd`, typed with a leading space so it stays out of the history) and the tab's folder
    /// and branch follow. A shell running something, or with something typed, stays where it is. Home has no folder of
    /// its own to go to. Returns whether the shell was moved.
    @discardableResult
    func follow(_ tab: String, idle: (UUID) -> Bool) -> Bool {
        guard let item = model.tabs.first(where: { $0.id == tab }), item.kind == .shell, !model.isHome(item.projectID),
              let folder = model.projects.first(where: { $0.id == item.projectID })?.folder,
              let session = surfaces.session(of: tab), idle(session), let surface = surfaces.existing(tab) else { return false }
        surface.typeLine(" cd -- " + Shell.quote(folder))
        if var launch = model.launches[tab] {
            launch.projectFolder = folder
            launch.workingFolder = folder
            actions.setLaunch(launch, for: tab)
        }
        actions.updateTab(tab) {
            if $0.detail == $0.branch { $0.detail = "" }
            $0.branch = ""
        }
        fillBranch(of: tab, folder: folder)
        return true
    }

    /// A quick add opens at once; the tab's branch follows when git answers (a Terminal shows it as its detail).
    private func fillBranch(of tab: String, folder: String) {
        let currentBranch = seams.currentBranch
        Task { @MainActor [weak self] in
            guard let branch = await currentBranch(folder), !branch.isEmpty, let self else { return }
            self.actions.updateTab(tab) {
                if $0.kind == .shell, $0.detail == $0.branch { $0.detail = branch }
                $0.branch = branch
            }
        }
    }

    // MARK: Closing

    /// ⌘W and the tab menu's Close: a tab whose start made a worktree asks first (S6); others close at once.
    func requestClose(_ tab: String) {
        guard let worktree = model.launches[tab]?.worktree else {
            close(tab)
            return
        }
        guard closing?.tab != tab else { return }
        let others = tabs(inside: worktree, besides: tab)
        let ask = CloseAsk(tab: tab, worktree: worktree, uncommitted: nil,
                           counted: model.launches[tab]?.isSample == true, others: others,
                           otherTitles: others.compactMap { id in model.tabs.first { $0.id == id }?.title })
        withAnimation(Motion.standard) { closing = ask }
        guard !ask.counted else { return }
        let uncommitted = seams.uncommitted
        Task { @MainActor [weak self] in
            let count = await uncommitted(worktree)
            guard let self, self.closing?.tab == tab else { return }
            withAnimation(Motion.standard) {
                self.closing?.uncommitted = count
                self.closing?.counted = true
            }
        }
    }

    /// The other open tabs whose shell starts in the worktree's folder or a folder inside it, in sidebar order.
    func tabs(inside worktree: Worktree, besides tab: String) -> [String] {
        let root = Worktrees.canonical(worktree.path)
        let inside = { (folder: String) in
            let path = Worktrees.canonical(folder)
            return path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
        }
        let order = model.projects.flatMap { model.sidebarOrder($0.id) }.map(\.id)
        return order.filter { id in
            guard id != tab, let launch = model.launches[id] else { return false }
            return inside(launch.workingFolder)
        }
    }

    /// Keep worktree (↵): the tab closes, the worktree stays where it is, and so do the tabs open in it.
    func closeKeepingWorktree() {
        guard let ask = closing else { return }
        withAnimation(Motion.standard) { closing = nil }
        close(ask.tab)
        actions.showToast(Toast(text: "Kept the worktree · \(Project.shownPath(ask.worktree.path))"))
    }

    /// Remove worktree: the tab closes with every other tab open inside the worktree, their shells end, then
    /// the worktree goes (and its branch, when nothing on it is unmerged). The toast says what happened.
    func closeRemovingWorktree() {
        guard let ask = closing else { return }
        let sample = model.launches[ask.tab]?.isSample == true
        withAnimation(Motion.standard) { closing = nil }
        let closed = [ask.tab] + ask.others.filter { id in model.tabs.contains { $0.id == id } }
        let sessions = closed.compactMap { surfaces.session(of: $0) }
        for tab in closed { close(tab) }
        if sample {
            actions.showToast(Toast(text: "Sample tab: nothing removed"))
            return
        }
        // Everything the removal needs is taken now: it runs to the end even when the window (and this starter)
        // goes while the shells end. Only the toasts need the model, and they skip a model that went.
        let remove = seams.removeWorktree
        let shellsEnded = seams.shellsEnded
        let worktree = ask.worktree
        Task { @MainActor [weak actions = self.actions] in
            // The shells (and the agents in them) end first, so nothing runs in the folder git removes. Closing
            // only asks the host; it ends each session a moment later.
            await shellsEnded(sessions)
            do {
                let branchKept = try await remove(worktree)
                actions?.showToast(Toast(text: branchKept
                    ? "Removed the worktree · kept branch \(worktree.branch), it has commits"
                    : "Removed the worktree"))
            } catch {
                actions?.showToast(Toast(text: "Tab closed. Couldn't remove the worktree: \(Self.message(error))"))
            }
        }
    }

    /// Waits for every session at once, so closing several tabs waits one limit, not one per tab.
    nonisolated static func waitForAll(_ sessions: [UUID], each: @escaping @Sendable (UUID) async -> Void) async {
        await withTaskGroup(of: Void.self) { group in
            for session in sessions { group.addTask { await each(session) } }
        }
    }

    /// Cancel (Esc, a click on the dim): nothing changes.
    func cancelClose() {
        guard closing != nil else { return }
        withAnimation(Motion.standard) { closing = nil }
    }

    /// The window closes: every agent it started is forgotten by the permissions store (its rules file goes),
    /// and the start files of starts still waiting go too.
    func endAll() {
        dropWorktreeAsks()
        for (tab, launch) in model.launches where launch.kind != .shell && !launch.isSample && launch.room == nil {
            seams.permissions.endAgent(id: tab)
        }
        // Build rooms are never kept for a next run (P8.8): their tabs aren't saved, so their rooms go with the window,
        // once their shells (and the agents in them) have ended.
        let rooms = model.launches.compactMap { tab, launch in launch.room.map { (tab, $0) } }
        discardRooms(rooms.map(\.1), after: rooms.compactMap { surfaces.session(of: $0.0) })
        for tab in Array(scripts.keys) { cleanUp(tab) }
    }

    /// Closes `tabs` at once, already asked (a group's Close tabs…). A tab in its own worktree closes without the
    /// worktree sheet: its worktree stays on disk, as Keep does.
    func closeAsked(_ tabs: [String]) {
        for tab in tabs where model.tabs.contains(where: { $0.id == tab }) { close(tab) }
    }

    /// Closes the tab now: its start files go, an agent's switches are forgotten, its shell ends.
    private func close(_ tab: String) {
        let launch = model.launches[tab]
        cleanUp(tab)
        if let launch, launch.kind != .shell, !launch.isSample, launch.room == nil { seams.permissions.endAgent(id: tab) }
        let session = launch?.room == nil ? nil : surfaces.session(of: tab)
        actions.closeTab(tab)
        surfaces.keepOnly(Set(model.tabs.map(\.id)))
        // A build room goes with its tab (P8.8), once its shell (and the agent in it) ended: never from under it.
        if let room = launch?.room { discardRooms([room], after: session.map { [$0] } ?? []) }
    }

    private func discardRooms(_ rooms: [RoomTab], after sessions: [UUID]) {
        guard !rooms.isEmpty else { return }
        let shellsEnded = seams.shellsEnded
        Task { @MainActor in
            await shellsEnded(sessions)
            for room in rooms { room.discard() }
        }
    }

    /// Quitting with the sessions kept (S.1): a build room's agent is never left running with no tab and no Coral.
    /// The host sessions of every room tab, to end now; `discardRoomsNow` after.
    func roomSessions() -> [UUID] {
        model.launches.compactMap { tab, launch in launch.room == nil ? nil : surfaces.session(of: tab) }
    }

    /// The rooms, at once: for the app's last moment, after their sessions were asked to end.
    func discardRoomsNow() {
        for launch in model.launches.values { launch.room?.discard() }
    }

    private static func message(_ error: Error) -> String {
        var text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        while text.hasSuffix(".") { text.removeLast() }
        return text
    }

    // MARK: Sample (Debug)

    #if DEBUG
    /// `-SampleStartFailed 1`: a tab in the open project whose Claude Code didn't start (S5). Sample data only:
    /// nothing is written or run, and Try again only says so.
    func showSampleFailure() {
        guard let project = model.selectedProject,
              let tab = actions.openLaunchedTab(task: "Speed up the search query", kind: .claudeCode,
                                              modelName: "Opus", branch: "main", in: project.id) else { return }
        let folder = project.folder ?? ConnectionsStore.expand(project.path)
        var launch = TabLaunch(kind: .claudeCode, agentName: model.tabs.first { $0.id == tab }?.agentName ?? "Claude",
                               projectFolder: folder, workingFolder: folder, task: "Speed up the search query",
                               state: .starting, isSample: true)
        actions.setLaunch(launch, for: tab)
        launch.state = .failed(.missing(executable: "claude"))
        actions.setLaunch(launch, for: tab)
        actions.updateTab(tab) {
            $0.kind = .shell
            $0.agentName = AgentKind.shell.displayName
            $0.status = .idle
            $0.detail = "didn't start"
        }
        actions.dismissToast()
        onOpened?(tab)
    }

    /// `-SampleCloseWorktree 1`: a tab in its own worktree, closing (S6) with three changes not committed.
    /// Sample data only: Remove closes the tab and removes nothing.
    func showSampleCloseWorktree() {
        guard let project = model.selectedProject,
              let tab = actions.openLaunchedTab(task: "Search p95 under 200 ms", kind: .claudeCode, modelName: "Opus",
                                              branch: "wt/search-p95", in: project.id) else { return }
        let folder = project.folder ?? ConnectionsStore.expand(project.path)
        let worktree = Worktree(repo: folder,
                                path: Worktrees.root(home: URL(fileURLWithPath: NSHomeDirectory()))
                                    .appendingPathComponent("\(project.name)-1a2b3c/search-p95").path,
                                branch: "wt/search-p95")
        let launch = TabLaunch(kind: .claudeCode, agentName: model.tabs.first { $0.id == tab }?.agentName ?? "Claude",
                               projectFolder: folder, workingFolder: worktree.path, task: "Search p95 under 200 ms",
                               worktree: worktree, state: .started, isSample: true)
        actions.setLaunch(launch, for: tab)
        actions.dismissToast()
        onOpened?(tab)
        withAnimation(Motion.standard) {
            closing = CloseAsk(tab: tab, worktree: worktree, uncommitted: 3, counted: true)
        }
    }
    #endif
}

/// A start a mod asked for, as settled (K10): what `TabStarter.startForMod` opens.
struct ModStart: Equatable {
    enum Place: Equatable {
        /// The project's own folder.
        case project
        /// A new worktree on `branch` (nil: `wt/<slug of the task, else "agent">`), from `from` (nil: HEAD).
        case newWorktree(branch: String?, from: String?)
        /// A tab's folder, checked as the project's or one of its repo's listed worktrees just before.
        case folder(String)
    }

    var kind: AgentKind
    /// An id from the agent's own list; nil is Default.
    var model: String?
    /// Its first message, the person's own once they pressed Start; "" opens the agent at its prompt.
    var task: String
    var place: Place
    var projectID: String
    var groupID: String?
    var newGroup = false
    /// The mod's name as Coral draws it, for a start that opened with no composer (its toast); nil for the person's
    /// Start on the composer, which lands as the card's does.
    var announcedBy: String?
    /// The toast's "in web-app" or "in Claude 2's folder" when it starts away from the open project's folder.
    var announcedIn: String? = nil
}

/// A start an agent in a tab asked for, as settled (AS1): what `TabStarter.startForAgent` opens.
struct AgentStart: Equatable {
    var kind: AgentKind
    /// An id from the agent's own list; nil is that kind's default.
    var model: String?
    /// Its first message, cleaned; "" opens the agent at its prompt.
    var task: String
    var place: ModStart.Place
    var projectID: String
    /// Where it goes (`CoralActions.prepareStartedPlacement`): the group, and the tab it goes after.
    var groupID: String?
    var after: String?
    /// `--name`, cleaned; nil names it from the task.
    var title: String?
    /// The tab whose agent asked.
    var startedBy: String
}

/// How an agent's start went: the new tab and its terminal's host session (nil with no engine, as in tests).
enum AgentStartOutcome: Equatable {
    case started(tab: String, session: UUID?)
    case failed(String)
    /// `stillMay` said no before the tab opened: nothing opened, a worktree it made is gone.
    case aborted
}

/// How a mod's start went.
enum ModStartOutcome: Equatable {
    case started(tab: String, branch: String?, worktree: Worktree?)
    case failed(String)
}

/// The files a start card hands its agent: listed under the task, one path a line, and (Claude Code) their folders
/// readable without asking. Pure, so tests pin the rules.
enum StartFiles {
    /// The most files one start takes.
    static let limit = 20

    /// `task`, then a blank line, "Attached:" and each path on its own line. A path holding a line break or another
    /// control character is left out: it would read as more than one line.
    static func task(_ task: String, paths: [String]) -> String {
        let clean = paths.filter(isClean)
        guard !clean.isEmpty else { return task }
        return (task.isEmpty ? "" : task + "\n\n") + header + "\n" + clean.joined(separator: "\n")
    }

    private static let header = "Attached:"

    static func isClean(_ path: String) -> Bool {
        !path.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    /// `task` undone: the words without their "Attached:" lists, and the paths those held. Several messages joined a
    /// blank line apart may each have one.
    static func split(_ text: String) -> (words: String, paths: [String]) {
        var words: [String] = [], paths: [String] = []
        for block in text.components(separatedBy: "\n\n") {
            // Words that ended in a line break leave it at the head of the list.
            let lines = block.drop { $0 == "\n" }.components(separatedBy: "\n")
            if lines.count > 1, lines[0] == header, lines.dropFirst().allSatisfy({ $0.hasPrefix("/") }) {
                paths += lines.dropFirst()
            } else {
                words.append(block)
            }
        }
        return (words.joined(separator: "\n\n"), paths)
    }

    /// The folders outside `working` that hold the files (a folder attached is its own), each once, in order.
    static func readDirs(_ paths: [String], working: String) -> [String] {
        let inside = URL(fileURLWithPath: working).standardizedFileURL.path
        var dirs: [String] = []
        for path in paths {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            var isFolder: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder)
            let dir = exists && isFolder.boolValue ? url.path : url.deletingLastPathComponent().path
            if dir == inside || dir.hasPrefix(inside + "/") { continue }
            if !dirs.contains(dir) { dirs.append(dir) }
        }
        return dirs
    }

    /// Whether `file` is a picture pasted on the card (it sits in the store's own folder), not someone's file.
    @MainActor
    static func isPasted(_ file: URL, in store: PastedImageStore) -> Bool {
        file.standardizedFileURL.path.hasPrefix(store.folder.path + "/")
    }
}
