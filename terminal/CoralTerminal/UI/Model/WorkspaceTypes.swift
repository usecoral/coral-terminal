import Foundation

/// Which agent runs in a tab. Plain shells get the terminal mark.
enum AgentKind: String, Sendable, CaseIterable {
    case claudeCode, codex, copilot, openCode, antigravity, pi, shell

    /// The tool's name in plain words, as the hover card and toasts say it.
    var displayName: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .copilot: "Copilot"
        case .openCode: "OpenCode"
        case .antigravity: "Antigravity"
        case .pi: "pi"
        case .shell: "Terminal"
        }
    }
}

/// Coral's four states. The ring around an agent mark shows them: amber needs you, a spinning blue arc
/// while working, green when done, nothing when idle.
enum AgentStatus: String, Sendable, CaseIterable {
    case needsYou, working, done, idle

    /// Order of the By state sections and of the group header's dots.
    var rank: Int {
        switch self {
        case .needsYou: 0
        case .working: 1
        case .done: 2
        case .idle: 3
        }
    }

    var sectionTitle: String {
        switch self {
        case .needsYou: "Needs you"
        case .working: "Working"
        case .done: "Done"
        case .idle: "Idle"
        }
    }

    /// The next state in the debug cycle (U.2): idle → working → needs you → done → idle.
    var next: AgentStatus {
        switch self {
        case .idle: .working
        case .working: .needsYou
        case .needsYou: .done
        case .done: .idle
        }
    }
}

/// An sRGB color as plain data, so the value types stay free of SwiftUI.
struct RGB: Hashable, Sendable {
    let r: Double, g: Double, b: Double

    init(hex: UInt32) {
        r = Double((hex >> 16) & 0xFF) / 255
        g = Double((hex >> 8) & 0xFF) / 255
        b = Double(hex & 0xFF) / 255
    }
}

/// A group's color. `none` draws the neutral capsule and no bar (Figma screen 5, the swatch row).
enum GroupTint: String, Sendable, CaseIterable {
    case none, purple, green, orange, blue, pink, teal, red

    var rgb: RGB? { Palette.group(self) }
}

/// A project's tile color: the colors new projects take in turn (`Palette.projects`), by name for menus, ⌘K and the
/// CLI.
enum ProjectColor: String, Sendable, CaseIterable {
    case coral, blue, green, purple, orange, teal

    var rgb: RGB { Palette.projects[Self.allCases.firstIndex(of: self) ?? 0] }

    /// The named color `rgb` is, if it is one.
    init?(_ rgb: RGB) {
        guard let color = Self.allCases.first(where: { $0.rgb == rgb }) else { return nil }
        self = color
    }

    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

/// Coral's offer to group loose tabs that share a branch (T2.6, screen 6, Figma "New from + · A"): 2 or more loose
/// tabs of a project on the same branch, not its main one.
struct GroupSuggestion: Equatable, Sendable {
    let projectID: String
    let branch: String
    /// The loose tabs on it, in sidebar order.
    let tabIDs: [String]

    /// Branches every tab of a project may sit on: never offered.
    static let mainBranches: Set<String> = ["main", "master", "trunk"]

    /// The group's first name: the branch's last part ("wt/search-p95" → "search-p95").
    var name: String { Self.name(for: branch) }

    static func name(for branch: String) -> String {
        branch.split(separator: "/").last.map(String.init) ?? branch
    }

    static func offered(_ branch: String) -> Bool { !branch.isEmpty && !mainBranches.contains(branch) }
}

/// How All lists every project's tabs (Figma "All · 4"): its header's menu picks one.
enum AllSort: String, Sendable, CaseIterable {
    case byProject, byState, list

    /// Its line in All's menu and in ⌘K.
    var title: String {
        switch self {
        case .byProject: "Show by project"
        case .byState: "Show by state"
        case .list: "Show as one list"
        }
    }
}

/// One project's part of All by project: the project and its open tabs in sidebar order.
struct AllSection: Identifiable, Sendable {
    var project: Project
    var tabs: [TabItem]
    var id: String { project.id }
}

struct Project: Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    /// Shown with `~` for the home folder.
    var path: String
    var color: RGB
    /// Pinned projects list first.
    var pinned = false
    /// The folder on this Mac, absolute with links resolved; nil for a sample project, where nothing runs.
    var folder: String? = nil

    /// What the home folder's project is called: the section of All that holds the Terminals with no project.
    static let homeName = "Home"

    /// Two letters for the project tile: "core-api" → "CO".
    var initials: String { String(name.filter(\.isLetter).prefix(2)).uppercased() }

    /// `path` as the window shows it: "~/code/app" inside the home folder, else as it is.
    static func shownPath(_ path: String, home: String = NSHomeDirectory()) -> String {
        let home = (home as NSString).standardizingPath
        // A home of "/" would turn every path into "~...".
        guard home != "/" else { return path }
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}

struct TabGroup: Identifiable, Hashable, Sendable {
    let id: String
    let projectID: String
    var name: String
    var tint: GroupTint
}

/// Two tabs shown side by side as one pair (T1.2, Figma C1 to C3), like Chrome's split view. Each side stays a whole
/// tab with its own session; the pair is only how they show. The right one sits right under the left in the sidebar.
struct TabSplit: Hashable, Sendable {
    var left: String
    var right: String
    /// The left side's part of the width, 0...1.
    var share: Double = 0.5
    /// Show one side (⇧⌘↩): the open side fills the canvas, the other waits.
    var zoomed = false

    /// The narrowest a side gets while the gap is dragged, in points.
    static let minSide: Double = 280
    /// Under this a side's header keeps only the face switch and the changes chip.
    static let fullHeaderWidth: Double = 720

    func contains(_ tab: String) -> Bool { left == tab || right == tab }

    /// The tab on the other side of `tab`; nil when `tab` isn't in the pair.
    func other(than tab: String) -> String? {
        if tab == left { return right }
        if tab == right { return left }
        return nil
    }
}

struct TabItem: Identifiable, Hashable, Sendable {
    let id: String
    var projectID: String
    /// nil: the tab sits loose in its project, under no group.
    var groupID: String?
    var title: String
    var kind: AgentKind
    /// "Claude 1", "Codex 3". Shells use the shell's name.
    var agentName: String
    /// "Claude" for "Claude 1": the number only keeps `agentName` unique.
    var shortName: String { PreviewPolicy.agentWord(agentName) }
    /// How another tab's words name this agent: its title, one line of at most 40 characters (a title can come from a
    /// program), or "Claude" with none.
    var otherName: String {
        let line = title.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        guard isAgent, !line.isEmpty, line != agentName else { return shortName }
        return line.count > 40 ? line.prefix(39) + "…" : line
    }
    /// "Opus", "GPT-5". nil for shells.
    var model: String?
    /// "medium": how hard its model thinks, as the agent's own file says (`SessionModel`). nil when unknown.
    var effort: String? = nil
    /// "wt/search-p95", "main".
    var branch: String
    var status: AgentStatus
    /// Shells: what the row says under the title. Agents: the row's time as fixed words ("9m"), for a sample row and
    /// any other with no `since`.
    var detail: String
    var pinned = false
    /// Hover card (screen 2): where it stopped, what comes next.
    var last: String
    var next: String?
    /// "yesterday 18:40".
    var lastSeen: String

    var isAgent: Bool { kind != .shell }

    /// Hand off (T5.14): the agent is writing its note, or the note waits on the card.
    var handingOff = false
    /// Hand off: the tab that took this one's work. The row dims and says "handed off".
    var handedOffTo: String?
    /// Hand off: the agent whose work this tab took ("Claude 1").
    var continuedFrom: String?
    /// T0.15: its agent has run a while and no hook of its reached Coral, so its state is unknown: the plain mark,
    /// "no hooks" on the row, and in the header a way to turn them on. Its first hook clears it.
    var noHooks = false
    /// R.5: when what the row's time counts began: a working agent's turn, a waiting one's wait, a done one's end.
    /// nil when it isn't known or nothing counts (idle, a Terminal, a sample row).
    var since: Date?
    /// The moment `time` is told as of. The model moves it on when the words change (`WorkspaceModel.refreshTimes`).
    var asOf: Date?
    /// What its agent left running after its turn ended (Figma BG-A), as the host last said. While the tab is working:
    /// `inBackground`. Once done, what it left open: `leftOpen`.
    var background: BackgroundWork?
    /// Its terminal's text, in points over Settings › Size (⌘+ ⌘−, Figma TS2). 0 is Actual Size. Kept across relaunch.
    var textStep = 0
    /// The id of the agent tab that started this one. It stays when the person drags the tab elsewhere: where a tab
    /// shows is not who it works for. The other tab may be gone.
    var startedBy: String?
    /// The first `startedTaskLimit` characters of the task it was started with, for the hover card.
    var startedTask: String?
    /// The agent run it was started with (`TabLaunch.resumeKey`), saved: what the lead may act on. A run that gives way
    /// to another in this tab ends the lineage (`AgentTrees.keepsLineage`); none means the lead may act on nothing.
    var startedRun: String?
    /// Hand off: the id of the tab this one continues. `continuedFrom` keeps the name the row says.
    var continuedFromTab: String?
    static let startedTaskLimit = 2_000

    /// The turn ended and work still runs: the ring lets go and a dot keeps circling (BG-A).
    var inBackground: BackgroundWork? {
        guard isAgent, status == .working, let background, !background.running.isEmpty else { return nil }
        return background
    }

    /// The turn is done and left a server or an artifact open for you (Figma BG-D): the ring is done's, and the row and
    /// the card open them.
    var leftOpen: BackgroundWork? {
        guard isAgent, status == .done, handedOffTo == nil, let background, !background.open.isEmpty else { return nil }
        return background
    }

    /// The row's second line: "Claude · needs you", "Codex · working", "zsh · 2 panes"; a hand off adds
    /// "handed off" or "from Claude 1".
    var subtitle: String {
        guard isAgent else { return detail.isEmpty ? shortName : "\(shortName) · \(detail)" }
        if handedOffTo != nil { return "\(shortName) · handed off" }
        if handingOff, status != .needsYou { return "\(shortName) · handing off" }
        let state = switch status {
        case .needsYou: "needs you"
        case .working: "working"
        case .done: "done"
        case .idle: noHooks ? "no hooks" : "idle"
        }
        return [shortName, state, continuedFrom.map { "from \(PreviewPolicy.agentWord($0))" }].compactMap { $0 }.joined(separator: " · ")
    }

    /// What a sidebar row says under the title (T2.12, Figma HV1).
    enum RowLine: Equatable, Sendable {
        /// `subtitle`'s words: the tab asks something of you or explains a dimmed row.
        case words(String)
        /// The branch, as Warp shows it.
        case branch(String)
        /// The folder's name, for a tab outside a git repo.
        case folder(String)
    }

    /// The branch under the title, as Warp shows it: the ring already tells the state, so "Claude 1 · working" said it
    /// twice. The words come back only when they ask something of you or explain a dimmed row: needs you, handing off,
    /// handed off, no hooks. A tab outside a repo shows its folder's name (`folder`); with neither, the words.
    func rowLine(folder: String?) -> RowLine {
        if isAgent, status == .needsYou || handedOffTo != nil || handingOff || (noHooks && status == .idle) {
            return .words(subtitle)
        }
        if !branch.isEmpty { return .branch(branch) }
        if let folder, !folder.isEmpty { return .folder(folder) }
        return .words(subtitle)
    }

    /// The small time at the end of a row: how long a working agent has been at it ("9m") or a waiting one has
    /// waited, or when a done one finished ("35m ago"). nil for shells and idle agents.
    var time: String? {
        guard isAgent, status != .idle else { return nil }
        if let since { return TabTime.text(status, since: since, now: asOf ?? since) }
        return detail.isEmpty ? nil : detail
    }

    /// `time` as VoiceOver says it after the state: "for 9 minutes", "35 minutes ago".
    var spokenTime: String? {
        guard let since else { return time }
        return time == nil ? nil : TabTime.spoken(status, since: since, now: asOf ?? since)
    }

    /// The header's second line: "Opus · wt/search-p95".
    /// A tab in a folder that isn't a git folder has no branch: an empty one is left out.
    var headerLine: String { [model, branch].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ") }
}

/// What an agent left running after its turn ended (Figma BG-A): its background shells, subagents and monitors.
struct BackgroundWork: Hashable, Sendable {
    struct Task: Hashable, Sendable, Identifiable {
        enum Kind: Hashable, Sendable {
            case agent, shell, monitor
            /// Any other of Claude Code's kinds ("workflow", "cloud session"), in its words.
            case other(String)

            init(_ word: String) {
                switch word {
                case "subagent", "teammate": self = .agent
                case "shell", "server": self = .shell
                case "monitor": self = .monitor
                default: self = .other(word)
                }
            }

            /// "Agent", "Shell", "Monitor", "Workflow".
            var name: String {
                switch self {
                case .agent: "Agent"
                case .shell: "Shell"
                case .monitor: "Monitor"
                case .other(let word): word.prefix(1).uppercased() + word.dropFirst()
                }
            }
        }

        let id: String
        var kind: Kind
        /// What it does: "Counting core-mode entries", "npm run bench".
        var label: String
        /// When Coral first heard of it.
        var since: Date
        /// The port a shell serves (BG-D).
        var port: Int? = nil
        /// An artifact's page.
        var link: URL? = nil

        /// Left open for you, rather than work the agent goes on from by itself.
        var isOpen: Bool { port != nil || link != nil }
        /// ":3000", "Artifact": what the row says and opens.
        var short: String? { port.map { ":\($0)" } ?? (link == nil ? nil : "Artifact") }
        /// "Server", "Artifact", "Agent".
        var kindName: String { port != nil ? "Server" : link != nil ? "Artifact" : kind.name }
        /// "server on port 3000", "artifact".
        var spoken: String { port.map { "server on port \($0)" } ?? kindName.lowercased() }
    }

    /// When the turn that left them running ended.
    var turnEnded: Date
    var tasks: [Task]

    /// What the agent goes on from by itself once it ends.
    var running: [Task] { tasks.filter { !$0.isOpen } }
    /// What is only left open for you: servers first, then artifacts.
    var open: [Task] { tasks.filter { $0.port != nil } + tasks.filter { $0.port == nil && $0.link != nil } }

    /// At most this many are named in a row; the rest are "+1".
    static let named = 2

    /// "3 running".
    var count: String { "\(running.count) running" }

    /// "1 agent, 2 shells, 1 monitor", for VoiceOver: each kind once, in the order it first shows.
    var spokenKinds: String {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for task in running {
            let name = task.kind.name.lowercased()
            if counts[name] == nil { order.append(name) }
            counts[name, default: 0] += 1
        }
        return order.map { name in
            let count = counts[name] ?? 0
            return "\(count) \(name)\(count == 1 ? "" : "s")"
        }.joined(separator: ", ")
    }
}

/// The right panel for one tab (screen 1).
struct TabInspector: Hashable, Sendable {
    struct Row: Hashable, Sendable {
        var label: String
        var value: String
        /// A Changes row's file: clicking it opens the Changes view on that file.
        var path: String? = nil
    }

    var thisTurn: [Row]
    var changes: [Row]
    /// 0...1
    var contextUsed: Double
    var handOffAt: Double
    var running: [Row]
}

/// Everything the window shows. `WorkspaceSource` hands one over; T2 replaces the sample with the database.
struct WorkspaceSnapshot: Sendable {
    var projects: [Project]
    var groups: [TabGroup]
    var tabs: [TabItem]
    /// The ask each tab waits on, by tab id (U: fixtures; T3.4 and T3.6 to T3.8: held hooks).
    var asks: [String: AskRequest]
    var inspectors: [String: TabInspector]
    /// Lines said in sessions, for the search box (U: fixtures; T5.2 and T5.3 bring the index).
    var sessionHits: [SessionHit] = []
}

/// A line said in a session, for the search box's "Said in sessions" (U: sample lines; T5.2 and T5.3 bring the index).
struct SessionHit: Identifiable, Hashable, Sendable {
    let id: String
    var projectID: String
    /// "Claude 1"
    var agentName: String
    /// The line as said.
    var text: String
    /// "2h", "yesterday"
    var when: String
    /// The open tab it belongs to; nil for a closed session.
    var tabID: String?
}

/// A dev server running in a tab, for the top bar's Servers view.
struct ServerItem: Identifiable, Hashable, Sendable {
    /// "\(tabID)\(port)"
    let id: String
    /// ":3000"
    var port: String
    /// "api dev server"
    var label: String
    /// Empty for a server started outside Coral's tabs (`projectID` says whose it is).
    var tabID: String
    /// The tab's agentName ("Claude 1", "zsh"); outside a tab, the app it was started in ("Cursor"), or empty.
    var owner: String
    /// A server started outside Coral's tabs: the project whose folder it runs in.
    var projectID: String? = nil
    /// T6.4, a real server: the process listening (nil for a sample row), the words and folder it was started with
    /// (what Start again runs), and whether it was stopped from here.
    var pid: Int32? = nil
    var arguments: [String] = []
    var folder: String? = nil
    var stopped = false
    /// Heard in an agent's tab: Start then waits for Return (the words come from the process, which can rewrite them,
    /// and running them would step outside the agent's guard).
    var inAgentTab = false

    /// 3000 from ":3000".
    var portNumber: Int? { Int(port.dropFirst()) }
    /// A mod's job (`PartBroker.jobs`, docs/36 §7.3): no tab, and Stop ends it. Nil for a tab's server; `owner` is then
    /// the mod's name.
    var job: String? = nil
}

/// One project's servers in the Servers view.
struct ServerGroup: Identifiable, Sendable {
    var project: Project
    var servers: [ServerItem]
    var id: String { project.id }
}

/// One row of the top bar's "Needs you" list.
struct NeedsYouItem: Identifiable, Sendable {
    var tab: TabItem
    var project: Project
    /// What it waits on: the ask's summary, else the tab's title.
    var line: String
    var id: String { tab.id }
}

enum SearchResult: Hashable, Sendable { case tab(String), project(String), session(String) }

/// What the search box lists, in four sections.
struct SearchResults: Equatable, Sendable {
    var tabsHere: [TabItem] = []
    var tabsElsewhere: [TabItem] = []
    var projects: [Project] = []
    var sessions: [SessionHit] = []
    var isEmpty: Bool { tabsHere.isEmpty && tabsElsewhere.isEmpty && projects.isEmpty && sessions.isEmpty }
    /// Every result in the order the panel lists them, for ↑ ↓ and ↵.
    var order: [SearchResult] {
        tabsHere.map { .tab($0.id) } + tabsElsewhere.map { .tab($0.id) } + projects.map { .project($0.id) }
            + sessions.map { .session($0.id) }
    }
}

/// Where the window's data comes from. U uses `SampleWorkspace`; T2.1 to T2.3 bring the real one.
protocol WorkspaceSource {
    func snapshot() -> WorkspaceSnapshot
}
