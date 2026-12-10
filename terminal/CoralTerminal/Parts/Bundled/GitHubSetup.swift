import CoralKit
import CoralParts
import Darwin
import Foundation
import Observation
import TerminalKit

/// What Settings › Integrations and the sidebar's hint read about Coral's GitHub mod (I3.5): whether `gh` is here and
/// signed in, which projects have a GitHub remote, whether the hint was answered, and what the mod did this week.
/// Turning it on goes through `BundledMods.setEnabled`; a project's yes still comes only from the consent card, asked
/// for the project the person is in (B1), or from that project's own switch on GitHub's page.
///
/// Privacy (I3.5, the review): nothing here reaches github.com before the person opts in. Signed in or not is read from
/// gh's own `hosts.yml` (whether github.com is there and its `user:`, nothing else kept), and only while the hint is
/// still unanswered for a project with a GitHub remote, or while Settings › Integrations is open. `gh auth status`
/// (which asks github.com) runs only while that page is open.
@MainActor
@Observable
final class GitHubSetup {
    static let shared = GitHubSetup()
    static let mod = "github"

    enum Login: Equatable {
        case unknown
        /// No `gh` on the login PATH outside a project.
        case missing
        case signedOut
        /// Signed in, as this login when gh said one.
        case signedIn(String?)
    }

    var login: Login = .unknown
    /// Whether each folder (as given) has a github.com remote, as last read off the main actor (`GitHubRemoteCache`).
    private(set) var remotes: [String: Bool] = [:]
    /// Bumps when the switch, a project's yes or the hint's answer changes, so views read again.
    private(set) var version = 0

    @ObservationIgnored var settings: () -> TerminalDatabase? = { TerminalSettings.shared.database }
    @ObservationIgnored var searchPath: @Sendable () async -> [String] = {
        await InstalledAgents.loginPATH() ?? ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
    }
    @ObservationIgnored var projects: @MainActor () -> [String] = { PartBroker.shared.projectFolders() }
    /// gh's config folder: `$GH_CONFIG_DIR`, else `$XDG_CONFIG_HOME/gh`, else `~/.config/gh`.
    @ObservationIgnored var ghConfigFolder: () -> String = {
        let env = ProcessInfo.processInfo.environment
        if let dir = env["GH_CONFIG_DIR"], dir.hasPrefix("/") { return dir }
        if let xdg = env["XDG_CONFIG_HOME"], xdg.hasPrefix("/") { return xdg + "/gh" }
        return FileManager.default.homeDirectoryForCurrentUser.path + "/.config/gh"
    }
    @ObservationIgnored private var checkedAt: Date?
    @ObservationIgnored private var checking = false

    static let hintKey = "mods.bundled.github.hint"

    var isOn: Bool {
        _ = version
        return BundledMods.isEnabled(Self.mod)
    }

    /// Where the switch goes (the stored setting and the manager's scan), where the card is asked for the project the
    /// person is in, and how every yes is taken back; tests put their own here.
    @ObservationIgnored var apply: @MainActor (_ on: Bool) -> Void = { BundledMods.setEnabled(id: GitHubSetup.mod, on: $0) }
    @ObservationIgnored var askHere: @MainActor () -> Void = { PartsManager.shared.derive?.askWhenLoaded.insert(GitHubSetup.mod) }
    @ObservationIgnored var takeBack: @MainActor (_ folder: String) -> Void = { ModConsent.shared.takeBack(GitHubSetup.mod, project: $0) }

    /// The master switch. On: the consent card asks for the project the person is in, and only there; other projects
    /// turn on from their own switch on GitHub's page. Off keeps each project's yes.
    func setOn(_ on: Bool) {
        if on { askHere() }
        apply(on)
        version += 1
    }

    /// Off, and each project's yes taken back: on again asks on the card. A project where the person said Don't allow
    /// stays so (`mod_denied` is kept), so no later Allow reaches it.
    func turnOffEverywhere(broker: PartBroker = .shared) {
        // Every grant the store holds for it, not only the projects listed now (one removed from Coral keeps its row).
        let folders = Set(broker.store.grantedProjects(mod: Self.mod)).union(knownProjects().map(\.folder))
        for folder in folders.sorted() { takeBack(folder) }
        setOn(false)
    }

    // MARK: The hint (I3.5c)

    /// Whether the hint was answered on this Mac: it is asked once, never again after Show or Not now.
    var hintAnswered: Bool {
        _ = version
        return ((try? settings()?.setting(Self.hintKey, as: Bool.self)) ?? nil) ?? false
    }

    /// The hint shows only in a build that runs mods, for a project with a GitHub remote, with `gh` signed in, the mod
    /// off, and the hint never answered. Reads only what is kept: nothing is read from disk here (`lookAt`).
    func showsHint(projectFolder: String?) -> Bool {
        #if DEBUG
        // `-SampleGitHubHint 1`: drawn on sample data for screenshots, until answered (the answer is stored nowhere
        // that matters: a tagged build's own settings).
        if LaunchArgument.string("SampleGitHubHint") == "1" { return !hintAnswered }
        #endif
        guard PartsRunnerClient.isAvailable, !hintAnswered, !isOn, case .signedIn = login,
              let projectFolder, remotes[projectFolder] == true else { return false }
        return true
    }

    /// Show: the mod turns on, and the consent card asks for this project only. Not now: never asked again.
    func answerHint(show: Bool) {
        try? settings()?.setSetting(true, for: Self.hintKey)
        version += 1
        if show { setOn(true) }
    }

    /// The hint's project came on screen: whether it has a GitHub remote is read off the main actor and, while the
    /// hint is unanswered and it has one, whether gh is signed in, from gh's own file only.
    func lookAt(_ folder: String?) {
        guard let folder, !hintAnswered, !isOn else { return }
        Task { @MainActor in
            let has = await GitHubRemoteCache.shared.check(folder)
            if remotes[folder] != has { remotes[folder] = has }
            if has { refreshLogin(network: false) }
        }
    }

    /// Whether each of `folders` has a GitHub remote, read off the main actor (GitHub's page).
    func lookAt(all folders: [String]) {
        Task { @MainActor in
            for folder in folders {
                let has = await GitHubRemoteCache.shared.check(folder)
                if remotes[folder] != has { remotes[folder] = has }
            }
        }
    }

    /// Every project Coral holds, for GitHub's page (I3.5b): each with a GitHub remote gets a switch.
    func knownProjects() -> [ProjectRecord] {
        (try? settings()?.projects()) ?? []
    }

    // MARK: A project's own switch (I3.5b)

    /// The manifest of the version that runs, else the bundle's (for what the page shows while it is off).
    func manifest() -> PartManifest? {
        PartsManager.shared.manifest(of: Self.mod) ?? (try? BundledMods.read(Self.mod).manifest)
    }

    /// Whether the mod holds a yes for these exact powers in the project (a grant with a stale hash is off).
    func allowed(_ folder: String, broker: PartBroker = .shared) -> ModGrant? {
        _ = version
        guard let manifest = manifest(), let real = RealPath.of(folder) else { return nil }
        return broker.validGrant(manifest, project: real)
    }

    /// A project's switch: on gives it the yes with no card when the person already said yes to these powers (the
    /// user's rule: same powers, no new card); otherwise, or where they took it back or said Don't allow, the card asks
    /// there, never carried over. Off takes it back there.
    func setAllowed(_ on: Bool, folder: String, broker: PartBroker = .shared, consent: ModConsent = .shared) {
        defer { version += 1 }
        guard on else {
            takeBack(folder)
            return
        }
        guard let manifest = PartsManager.shared.manifest(of: Self.mod), let real = RealPath.of(folder) else { return }
        if broker.store.isDenied(mod: Self.mod, project: real) {
            consent.askAgain(manifest, project: real)
            return
        }
        Task { @MainActor in
            guard case .success(let programs) = await broker.pinPrograms(for: manifest),
                  case .success = broker.extend(manifest, to: real, programs: programs) else {
                consent.shown(manifest, project: real, carryOver: false)
                return
            }
            self.version += 1
        }
    }

    /// "Never for this repo" said on an ask in the project: its sends are off there until turned back on here.
    func sendsOff(_ folder: String, sends: ModSends = .shared) -> Bool {
        _ = version
        guard let real = RealPath.of(folder) else { return false }
        return sends.store.sendsOff(mod: Self.mod, project: real)
    }

    func turnSendsOn(_ folder: String, sends: ModSends = .shared) {
        guard let real = RealPath.of(folder) else { return }
        sends.store.setSendsOff(false, mod: Self.mod, project: real)
        version += 1
    }

    // MARK: gh

    /// Looks again at whether `gh` is here and signed in. `network`: also `gh auth status`, which asks github.com;
    /// only while Settings › Integrations is open. Otherwise gh's own `hosts.yml` alone, at most once a minute.
    func refreshLogin(network: Bool) {
        #if DEBUG
        // `-SampleGitHubLogin signedIn|signedOut|missing`: gh's state for screenshots; gh itself is not run.
        if let sample = LaunchArgument.string("SampleGitHubLogin") {
            login = switch sample {
            case "signedOut": .signedOut
            case "missing": .missing
            default: .signedIn("maya-dev")
            }
            return
        }
        #endif
        if !network, let checkedAt, Date().timeIntervalSince(checkedAt) < 60 { return }
        guard !checking else { return }
        checking = true
        let projects = projects()
        let searchPath = searchPath
        let config = ghConfigFolder()
        Task { @MainActor in
            let path = await searchPath()
            let found = await Task.detached {
                network ? Self.check(searchPath: path, projects: projects) : Self.localCheck(searchPath: path, projects: projects, config: config)
            }.value
            self.login = found
            self.checkedAt = Date()
            self.checking = false
        }
    }

    /// Signed in, from gh's own `hosts.yml`: a `github.com:` entry and its `user:`. Read only, never through a link;
    /// nothing else in it (a token) is kept or used. Nothing is run and nothing reaches the network.
    nonisolated static func localCheck(searchPath: [String], projects: [String], config: String) -> Login {
        guard ProgramPin.find("gh", searchPath: searchPath, projects: projects) != nil else { return .missing }
        guard let text = readFollowingOnce(config + "/hosts.yml") else { return .signedOut }
        var inGitHub = false
        var found = false
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            if !line.hasPrefix(" "), !line.hasPrefix("\t") {
                inGitHub = line.trimmingCharacters(in: .whitespaces) == "github.com:"
                found = found || inGitHub
                continue
            }
            guard inGitHub else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("user:") {
                let user = trimmed.dropFirst("user:".count).trimmingCharacters(in: .whitespaces)
                return .signedIn(loginName(in: "Logged in to github.com account \(user)"))
            }
        }
        return found ? .signedIn(nil) : .signedOut
    }

    /// A regular file's text, following at most one link (gh's config is often a dotfiles link) to a regular file this
    /// user owns, never blocking, at most 64 KB.
    nonisolated static func readFollowingOnce(_ path: String) -> String? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        var target = path
        if info.st_mode & S_IFMT == S_IFLNK {
            guard let link = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else { return nil }
            target = link.hasPrefix("/") ? link : ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(link)
        }
        // The target itself is never a link (O_NOFOLLOW), and must be this user's.
        let fd = Darwin.open(target, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var opened = stat()
        guard fstat(fd, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG, opened.st_uid == geteuid(),
              opened.st_size <= GitHubRemote.maxBytes,
              let data = try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: GitHubRemote.maxBytes) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// `gh auth status --hostname github.com` with the broker's minimal environment and no shell: exit 0 is signed in.
    nonisolated static func check(searchPath: [String], projects: [String]) -> Login {
        guard let found = ProgramPin.find("gh", searchPath: searchPath, projects: projects),
              let gh = ProgramPin.runnable(found, outside: projects) else { return .missing }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: gh)
        process.arguments = ["auth", "status", "--hostname", "github.com"]
        process.environment = PartBroker.environment(program: "gh", searchPath: searchPath, projects: projects,
                                                     home: FileManager.default.homeDirectoryForCurrentUser.path)
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return .missing }
        let deadline = Date().addingTimeInterval(10)
        while process.isRunning, Date() < deadline { usleep(50_000) }
        if process.isRunning { process.terminate(); return .signedOut }
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile().prefix(16 * 1024), as: UTF8.self)
        return process.terminationStatus == 0 ? .signedIn(loginName(in: text)) : .signedOut
    }

    /// "Logged in to github.com account maya-dev (keyring)" or, from older gh, "… as maya-dev": the login when it
    /// is a GitHub login's shape, else nil.
    nonisolated static func loginName(in text: String) -> String? {
        for marker in [" account ", " as "] {
            for line in text.split(separator: "\n") where line.contains("Logged in to") {
                guard let range = line.range(of: marker) else { continue }
                let word = line[range.upperBound...].prefix { !$0.isWhitespace }
                if (1...39).contains(word.count), word.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) {
                    return String(word)
                }
            }
        }
        return nil
    }

    enum SignIn: Equatable {
        case opened
        /// No gh to run (not installed, or none that may run).
        case noGh
        /// No Coral window, or one with no project open and no place for a loose Terminal.
        case noPlace
    }

    /// Opens a Terminal tab running `gh auth login`, Coral's own fixed command (never a mod's): in the front window's
    /// open project, in its folder; else, where the window keeps loose Terminals (All and Home, T2.10), loose in Home
    /// in the home folder. The program by its real path (a Homebrew link resolved and checked), no shell, the broker's
    /// minimal environment less what stops a person answering a login flow.
    func openSignIn() async -> SignIn {
        let path = await searchPath()
        let projects = projects()
        guard let found = ProgramPin.find("gh", searchPath: path, projects: projects),
              let gh = ProgramPin.runnable(found, outside: projects) else { return .noGh }
        guard let controller = WorkspaceWindowController.current else { return .noPlace }
        let model = controller.actions.workspace
        let placement: TabStarter.Placement
        if let project = model.projects.first(where: { $0.id == model.selectedProjectID }), let folder = project.folder {
            placement = TabStarter.Placement(projectID: project.id, groupID: nil, afterTab: nil, folder: folder)
        } else if model.allAvailable {
            placement = TabStarter.Placement(projectID: controller.actions.homeProject(), groupID: nil, afterTab: nil,
                                             folder: model.homeFolder)
        } else {
            return .noPlace
        }
        let home = RealPath.of(FileManager.default.homeDirectoryForCurrentUser.path) ?? NSHomeDirectory()
        var environment = PartBroker.environment(program: "gh", searchPath: path, projects: projects, home: home)
        for key in ["NO_COLOR", "GH_PROMPT_DISABLED", "GIT_TERMINAL_PROMPT", "TERM"] { environment[key] = nil }
        let command = OpenRequest.Create.Command(argv: [gh, "auth", "login"], env: environment)
        guard command.malformed == nil else { return .noGh }
        return controller.starter.openTerminal(at: placement, title: "gh auth login", command: command) != nil ? .opened : .noPlace
    }

    /// The folder of the project open in the window in front, if it has one.
    static func openProjectFolder() -> String? {
        guard let workspace = WorkspaceWindowController.current?.actions.workspace else { return nil }
        return workspace.projects.first { $0.id == workspace.selectedProjectID }?.folder
    }

    static let installURL = URL(string: "https://cli.github.com")!

    // MARK: This week

    struct Week: Equatable {
        var runs = 0
        var lastRun: Date?
        var sends = 0
        var lastSend: Date?
        var refused = 0
    }

    /// What the power log says the mod did in the last 7 days. A scheduled run that ended as the one before is
    /// written once an hour with how many came between ("4 more like it"), so those are counted too.
    nonisolated static func week(_ uses: [PowerUse], now: Date = Date()) -> Week {
        var week = Week()
        for use in uses where now.timeIntervalSince(use.time) < 7 * 24 * 3600 {
            let more = use.reason.flatMap { reason -> Int? in
                guard let match = reason.firstMatch(of: /(\d+) more like it/) else { return nil }
                return Int(match.output.1)
            } ?? 0
            switch (use.power, use.outcome) {
            case ("runs", .ran) where use.summary.hasPrefix("gh pr list"):
                week.runs += 1 + more
                week.lastRun = max(week.lastRun ?? use.time, use.time)
            case ("agents.send", .sent):
                week.sends += 1
                week.lastSend = max(week.lastSend ?? use.time, use.time)
            case (_, .refused):
                week.refused += 1 + more
            default: break
            }
        }
        return week
    }
}
