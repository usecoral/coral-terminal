import Foundation

/// The Settings window's pages, in sidebar order.
enum SettingsPage: String, CaseIterable, Identifiable, Sendable {
    case general, appearance, mods, integrations, agents
    #if MISSIONS
    /// MS3.6 (Figma M6): Missions' switch, how much Coral does on its own, its limits and what always asks.
    case missions
    #endif
    #if CORAL_MEMORY
    /// MEM4.1: Coral Memory separable extension page.
    case memory
    #endif
    case notifications, keyboardShortcuts, savedPrompts, savedCommands, connections, terminalSettings, coralAndiPhone,
         privacy, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .mods: "Mods"
        case .integrations: "Integrations"
        case .agents: "Agents"
        #if MISSIONS
        case .missions: "Missions"
        #endif
        #if CORAL_MEMORY
        case .memory: "Memory"
        #endif
        case .notifications: "Notifications"
        case .keyboardShortcuts: "Keyboard shortcuts"
        case .savedPrompts: "Saved prompts"
        case .savedCommands: "Saved commands"
        case .connections: "Connections"
        case .terminalSettings: "Terminal settings"
        case .coralAndiPhone: "Coral Island"
        case .privacy: "Privacy"
        case .about: "About"
        }
    }

    /// The pages this build shows: Mods only where Parts run (V1.2).
    static var shown: [SettingsPage] {
        PartsRunnerClient.isAvailable ? allCases : allCases.filter { $0 != .mods }
    }

    /// The ↗ rows: they open a screen in the main window instead of a page here.
    var opensElsewhere: Bool { self == .connections || self == .terminalSettings }

    /// The sidebar draws a hairline after this page.
    var dividerAfter: Bool { self == .keyboardShortcuts || self == .coralAndiPhone }

    /// The nav row's icon.
    var icon: HugeIcon {
        switch self {
        case .general: .slidersHorizontal
        case .appearance: .contrast
        case .mods: .dashboardSquare
        case .integrations: .globe
        case .agents: .asterisk
        #if MISSIONS
        case .missions: .users
        #endif
        #if CORAL_MEMORY
        case .memory: .brain
        #endif
        case .notifications: .notification
        case .keyboardShortcuts: .keyboard
        case .savedPrompts: .bookmark
        case .savedCommands: .terminal
        case .connections: .plug
        case .terminalSettings: .terminal
        case .coralAndiPhone: .smartPhone
        case .privacy: .shield
        case .about: .informationCircle
        }
    }

    /// The line under the page title.
    var subtitle: String {
        switch self {
        case .general: "How Coral Terminal starts, opens new agents and quits."
        case .appearance: "One theme, in Light and in Dark, on every surface."
        // V1.2 (Figma H2b): the page's line belongs to the list of mods, which isn't built yet.
        case .mods: "Turn one off, or take back what it can do."
        case .integrations: "Coral's own. Off until you turn one on."
        case .agents: "The agents Coral found on this Mac."
        #if MISSIONS
        case .missions: "How much Coral does on its own."
        #endif
        #if CORAL_MEMORY
        case .memory: "Notes and decisions your agents carry into future sessions. Off until you turn it on."
        #endif
        case .notifications: "When Coral Terminal lets you know."
        case .keyboardShortcuts: "Click a shortcut, then press the new keys."
        case .coralAndiPhone: "Coral Terminal works on its own. Coral Island adds the notch and your iPhone."
        case .savedPrompts: "Type / in any agent's Chat to use one."
        case .savedCommands: "Press ⇧⌘R in any tab to run one."
        case .privacy: "No account, no analytics. Your sessions stay on this Mac."
        default: "Coming next."
        }
    }
}

/// One row of a page, for the search box. The pages take their labels from here, so the two never drift.
struct SettingsRowInfo: Identifiable, Hashable, Sendable {
    /// The setting key, or a stable id for info rows ("agents.refresh").
    let id: String
    let page: SettingsPage
    let label: String
    /// The second line, when it has one.
    let detail: String?
    /// Words a person may search for that aren't on screen ("dark mode", "login item").
    let extraWords: [String]

    init(_ id: String, _ page: SettingsPage, _ label: String, detail: String? = nil, extra: [String] = []) {
        self.id = id
        self.page = page
        self.label = label
        self.detail = detail
        self.extraWords = extra
    }
}

/// Every page and row the window shows, for the sidebar and the search box. Pure.
enum SettingsIndex {
    /// Rows the window leaves out for the settings as they are: the ask before quitting shows only when quitting
    /// ends agents (S.1); rows whose task isn't done (S.2) only in a build that shows it.
    @MainActor static func hiddenNow(_ settings: TerminalSettings = .shared,
                                     shows: (Unfinished) -> Bool = Unfinished.shows) -> Set<String> {
        var hidden: Set<String> = settings.whenYouQuit == .keepRunning ? [TerminalSettings.Key.askBeforeQuit] : []
        let unfinished: [(Unfinished, String)] = [(.onLaunch, K.onLaunch), (.nameAndGroup, K.askNameAndGroup)]
        for (surface, key) in unfinished where !shows(surface) { hidden.insert(key) }
        // Changing Coral by asking shows only in a build that runs it (`PartsManager.isAvailable` reads the same).
        // And only for the agents found on this Mac, as the page draws them.
        let found = PartsRunnerClient.isAvailable
            ? Set(AgentSkills.places(home: FileManager.default.homeDirectoryForCurrentUser).map(\.agent)) : []
        hidden.formUnion(AgentSkills.Agent.allCases.filter { !found.contains($0) }.map(skillRowID))
        // The layouts (L9) too.
        if !PartsRunnerClient.isAvailable { hidden.formUnion([K.layoutChoice, LayoutCards.resetRow, ModsPage.listRow, ModsPage.historyRow, ModsPage.backRow]) }
        // Bring in from herdr (P8.8): only where it is built and Parts run.
        if !PartsRunnerClient.isAvailable || !HerdrBringIn.isBuilt { hidden.insert(LayoutCards.herdrRow) }
        return hidden
    }

    /// "agents.skill.claudeCode": the row of an agent's switch under Changing Coral by asking.
    static func skillRowID(_ agent: AgentSkills.Agent) -> String { "agents.skill.\(agent.rawValue)" }

    typealias K = TerminalSettings.Key

    /// Changing Coral by asking: one switch per agent's skills folder (Debug builds only for now). On its own, since
    /// a second closure inside `rows` is more than the compiler will type-check.
    private static let skillRows: [SettingsRowInfo] = AgentSkills.Agent.allCases.map { agent in
        SettingsRowInfo(skillRowID(agent), .agents, agent.name, detail: AgentSkills.shownPath(for: agent),
                        extra: ["skill", "skills", "changing coral by asking", "ask", "guide", "window", "SKILL.md"])
    }

    /// Missions (missions-plan.md MS0.3): its switch, in builds with MISSIONS only.
    #if MISSIONS
    private static let missionsRows: [SettingsRowInfo] = [
        .init(K.missions, .missions, "Missions",
              detail: "A lead agent splits big work across agents.",
              extra: ["mission", "lead", "split", "plan", "land", "orchestra", "team"]),
        .init(K.missionMode, .missions, "On its own",
              detail: "How much Coral does before it asks you.",
              extra: ["autonomy", "act first", "start", "control"]),
    ] + MissionMode.allCases.map { mode in
        SettingsRowInfo(MissionsPage.modeRow(mode), .missions, mode.title, detail: mode.line,
                        extra: ["on its own", "start", "autonomy", "auto", "act first", "hands off"])
    } + [
        .init(K.missionSpend, .missions, "Spend per mission",
              detail: "Coral pauses here and asks. It never goes over.",
              extra: ["budget", "usage", "limit", "quota", "week", "cost", "percent"]),
        .init(K.missionAgents, .missions, "Agents at once",
              detail: "Per mission. One agent is the default; Coral splits only when it pays.",
              extra: ["parallel", "concurrent", "limit", "split", "how many"]),
        .init(MissionsPage.landRow, .missions, "Land and push",
              detail: "Your code reaching main or GitHub is always your click.",
              extra: ["always asks", "merge", "push", "main", "github"]),
        .init(MissionsPage.vendorRow, .missions, "A second vendor sees this repo",
              detail: "Once per project, before Codex reviews Claude's work, or the other way.",
              extra: ["always asks", "review", "codex", "claude", "share", "privacy"]),
        .init(MissionsPage.destructiveRow, .missions, "Destructive commands",
              detail: "Deleting data, force pushes, dropping tables.",
              extra: ["always asks", "rm -rf", "force push", "drop table", "delete"]),
        .init(RolesPage.rowID, .missions, "Roles",
              detail: "What the reviewer, workers and lead are told: Coral's text, yours and the repo's.",
              extra: ["roles", "rules", "reviewer rules", "review rules", "instructions", "AGENTS.md", "CLAUDE.md",
                      "REVIEW.md", ".coral/roles", "trust", "reverts", "sent back"]),
        .init(MissionsPage.learnedRow, .missions, "What Coral learned",
              detail: "Splits you undid twice. Forget one and Coral may split it again.",
              extra: ["what coral learned", "taste", "learned", "undo split", "forget", "preferences"]),
    ]
    #else
    private static let missionsRows: [SettingsRowInfo] = []
    #endif

    #if CORAL_MEMORY
    private static let memoryRows: [SettingsRowInfo] = [
        .init(MemoryPage.enabledRow, .memory, "Coral Memory",
              detail: "Carries your preferences and project decisions across agent sessions. Off attaches nothing.",
              extra: ["extension", "remember", "recall", "context", "notes", "decisions", "USER.md", "INDEX.md"]),
        .init(MemoryPage.learnRow, .memory, "Learn from sessions",
              detail: "Distills durable work preferences and decisions in the background with Claude Code.",
              extra: ["haiku", "consolidate", "distill", "background", "claude"]),
        .init(MemoryPage.injectRow, .memory, "Inject notes and read tools",
              detail: "Gives picked agents USER.md, INDEX.md and coral-memory search tools at session start.",
              extra: ["mcp", "memory_search", "memory_read", "session_search", "context", "compaction"]),
        .init(MemoryPage.retentionRow, .memory, "Keep session index for",
              detail: "Older session index entries prune automatically.",
              extra: ["retention", "days", "30", "90", "180", "365", "prune"]),
        .init(MemoryPage.agentsRow, .memory, "Agents using Memory",
              detail: "Pick which coding agents receive notes and search tools.",
              extra: ["claude", "codex", "copilot", "opencode", "antigravity", "pi", "vendors"]),
        .init(MemoryPage.antigravityGlobalRow, .memory, "Include Antigravity outside Coral Terminal",
              detail: "Off: Memory runs only inside Coral Terminal tabs.",
              extra: ["agy", "gemini", "global", "outside"]),
        .init(MemoryPage.firstRunRow, .memory, "Learn from past sessions",
              detail: "Scans recent transcripts on this Mac with a hard $2.00 cost cap.",
              extra: ["past", "import", "estimate", "first run", "cap", "transcripts"]),
        .init(MemoryPage.browserRow, .memory, "Files in Memory",
              detail: "Browse, search, edit and forget lines in USER.md, INDEX.md, decisions.md and archive.md.",
              extra: ["USER.md", "archive.md", "decisions.md", "forget", "edit", "search", "fts"]),
        .init(MemoryPage.neverSaveRow, .memory, "Never save",
              detail: "Topics or phrases Coral will never learn again.",
              extra: ["block", "do not save", "never learn", "filter"]),
        .init(MemoryPage.projectsRow, .memory, "Per-project Memory",
              detail: "Opt a repository out of Memory, or forget everything learned for a project.",
              extra: ["opt out", "exclude", "forget project", "repository"]),
        .init(MemoryPage.deleteAllRow, .memory, "Delete all Memory data",
              detail: "Deletes every note, archive, git history and session index, and turns Coral Memory off.",
              extra: ["delete everything", "clear memory", "purge"]),
        .init("integrations.memory", .integrations, "Coral Memory",
              detail: "Notes and decisions carried across agent sessions",
              extra: ["memory", "extension", "notes", "decisions"]),
    ]
    #else
    private static let memoryRows: [SettingsRowInfo] = []
    #endif

    static let rows: [SettingsRowInfo] = [
        // ST1 General
        .init(K.onLaunch, .general, "On launch", extra: ["start", "startup", "open", "overview", "last project"]),
        .init(K.openAtLogin, .general, "Open at login", extra: ["login item", "startup", "boot", "launch"]),
        .init(K.menuBarIcon, .general, "Show in menu bar",
              extra: ["menu bar", "menubar", "status bar", "status item", "icon", "tray", "top bar"]),
        .init(K.newTabOpens, .general, "+ and ⌘T open",
              extra: ["new tab", "plus", "command t", "cmd t", "terminal", "shell", "last agent"]),
        .init(K.homeStartFolder, .general, "New Terminals in Home start in",
              detail: "Home holds the Terminals that aren't in a project. ⌥⌘T opens one from anywhere.",
              extra: ["home", "folder", "start", "code", "clone", "option command t", "all", "working directory"]),
        .init(K.repoOffersOff, .general, "Repos you put off",
              detail: "Coral offers a repo you clone or cd into as a project, once. Not now puts it off for good.",
              extra: ["not now", "repo", "clone", "git", "offer", "project", "card"]),
        .init(K.defaultAgent, .general, "Default agent",
              extra: ["new agent", "claude", "codex", "opencode", "copilot", "last one used"]),
        .init(K.newAgentFace, .general, "Open new agents in", extra: ["chat", "terminal", "face", "view"]),
        .init(K.askNameAndGroup, .general, "Ask for a name and group",
              detail: "Off: Coral names and files new tabs for you.", extra: ["rename", "title"]),
        .init(K.worktreeEnvFiles, .general, ".env files in new worktrees",
              detail: "Git leaves them out of a worktree. Coral clones them in, so tests and dev servers start.",
              extra: ["env", "dotenv", "environment", "secrets", "worktree", "copy", "clone", "variables"]),
        .init(K.worktreeSetupsAllowed, .general, "Worktree setups you allowed",
              detail: "A repo can name a setup command (conductor.json, t3.json, .coral.json). Coral asks before it runs one.",
              extra: ["setup", "install", "pnpm", "npm", "worktree", "script", "conductor", "t3", "node_modules", "allow"]),
        // Talking (Figma V1.7).
        .init(K.talkMicrophone, .general, "Microphone",
              detail: "Avoids Bluetooth headphones' mic, so they keep full sound.",
              extra: ["mic", "microphone", "input", "airpods", "bluetooth", "headset", "voice", "talk", "speech", "dictation"]),
        .init(K.talkKey, .general, "Hold to talk", detail: "Same key in Coral HQ's island.",
              extra: ["voice", "talk", "speak", "speech", "dictation", "option", "right option", "alt", "key", "push to talk"]),
        .init(K.talkSendWhenStop, .general, "Send when I stop",
              detail: "Off: words wait in the box until you press ↵.",
              extra: ["voice", "talk", "send", "auto send", "draft", "let go", "release", "dictation"]),
        .init(K.whenYouQuit, .general, "When you quit", detail: GeneralPage.quitDetail(.keepRunning),
              extra: ["quit", "keep running", "end them", "stop", "background", "close", "option command q"]),
        .init(K.askBeforeQuit, .general, "Ask before quitting while agents work",
              extra: ["quit", "confirm", "close", "warn", "end them"]),
        .init(K.askBeforeClose, .general, "Ask before closing a tab that's working",
              extra: ["close", "tab", "command w", "confirm", "warn", "running", "sure"]),
        .init(K.checkForUpdates, .general, "Check for updates on its own",
              extra: ["update", "automatic", "auto update", "sparkle"]),
        .init(K.whatsNewAfterUpdates, .general, "Show what's new after updates",
              extra: ["whats new", "what's new", "changelog", "release notes", "update", "highlights", "card", "rate", "rating"]),
        .init("general.version", .general, "Version", extra: ["check now", "update", "build", "release"]),
        .init(K.suggestAsYouType, .general, "Suggest as you type",
              detail: "Grey text from your history, this project first.",
              extra: ["autocomplete", "autosuggest", "suggestion", "history", "terminal", "shell", "grey", "gray", "warp", "fish"]),
        .init(K.suggestChoicesOnTab, .general, "Show choices on Tab",
              detail: "Your shell's own choices, in a list. bash and fish keep their own Tab.",
              extra: ["autocomplete", "completion", "tab", "list", "terminal", "shell"]),
        .init(K.editorInPane, .general, "Open your editor in Coral",
              detail: "git commit, ctrl+g and crontab -e open on the right. Off when you set EDITOR yourself.",
              extra: ["editor", "EDITOR", "vim", "vi", "nano", "git commit", "ctrl+g", "crontab", "pane", "edit"]),
        // AP1 (Figma AP1): Tabs and Snooze.
        .init(K.putAwayIdle, .general, "Put away idle tabs",
              detail: "Quiet ones only. A tab that needs you stays.",
              extra: ["auto", "automatic", "idle", "archive", "settle", "put away", "clean up", "days", "tidy"]),
        .init(K.putAwayMerged, .general, "Put away when its PR merges",
              detail: "Uses the PR mark on the tab.",
              extra: ["pull request", "merged", "github", "auto", "put away", "archive", "mark"]),
        .init(K.keepOpenPR, .general, "Keep tabs with an open PR",
              detail: "Never put away while its PR is open.",
              extra: ["pull request", "open", "github", "auto", "put away", "keep", "mark"]),
        .init(K.atLimit, .general, "When an agent hits its limit",
              extra: ["snooze", "usage", "limit", "quota", "reset", "out", "plan", "rate limit", "ask"]),
        .init("general.commandHistory", .general, "Command history",
              extra: ["clear history", "forget commands", "privacy", "history", "commands", "suggestions", "erase"]),
        .init(K.suggestGreyFrom, .general, "Grey text from",
              extra: ["autosuggestions", "autosuggest", "fish", "ble.sh", "plugin", "suggestion"]),
        // ST2 Appearance
        .init(K.layoutChoice, .appearance, "Layout",
              extra: ["layouts", "mod", "mods", "skin", "skins", "arrangement", "build your own", "coral's own", "window", "choose a layout"]),
        .init(LayoutCards.resetRow, .appearance, "Back to Coral's own",
              detail: "From anywhere. Undo brings your layout back.",
              extra: ["reset", "default", "layout", "control option shift escape", "way back", "undo"]),
        .init(LayoutCards.herdrRow, .appearance, "Import",
              detail: "A Coral or herdr layout or mod, from a GitHub link.",
              extra: ["herdr", "bring in", "bring", "import", "layout", "mod", "recipe", "folder", "file"]),
        .init(AppearancePage.layoutsGalleryRow, .appearance, "From the community",
              detail: "Layouts people made and shared, on Coral's site.",
              extra: ["gallery", "browse", "layouts", "share", "shared", "community", "download"]),
        .init(K.theme, .appearance, "Appearance", extra: ["dark mode", "light mode", "match mac"]),
        .init(K.colorTheme, .appearance, "Theme", detail: AppearancePage.themeDetail,
              extra: ["themes", "color", "colors", "colour", "palette", "charcoal", "black", "background", "skin", "make your own",
                      "random", "dice", "surprise", "preview"]),
        .init(K.addedThemes, .appearance, "More themes",
              detail: "189 themes from Ghostty to search and try. A link from Coral's site adds one too.",
              extra: ["ghostty", "catppuccin", "tokyo night", "nord", "gruvbox", "rose pine", "solarized", "kanagawa",
                      "everforest", "github", "one dark", "flexoki", "search themes", "add theme", "save as my theme"]),
        .init(AppearancePage.themesGalleryRow, .appearance, "From the community",
              detail: "Themes people made and shared, on Coral's site.",
              extra: ["gallery", "browse", "themes", "share", "shared", "community", "download"]),
        .init(K.tabsPlacement, .appearance, "Show tabs",
              detail: "Top puts every group in a strip above the chat.", extra: ["side", "top", "sidebar", "strip"]),
        .init(K.terminalFont, .appearance, "Terminal font", extra: ["typeface", "monospace", "mono", "family"]),
        .init(K.terminalFontSize, .appearance, "Size", extra: ["font size", "text size", "bigger", "smaller", "zoom"]),
        .init(K.chatText, .appearance, "Chat text", extra: ["font size", "text size", "bigger", "smaller", "larger"]),
        .init(K.chatWidth, .appearance, "Chat width", detail: "Or drag either edge of a chat. Double-click it for the default.",
              extra: ["column", "wide", "wider", "narrow", "narrower", "full width", "resize", "line length"]),
        .init(K.cursorShape, .appearance, "Shape", extra: ["cursor", "caret", "block", "bar", "underline"]),
        .init(K.cursorBlink, .appearance, "Blink", extra: ["cursor", "caret", "blinking"]),
        // D3.1 Mods: every mod the person added, each with its switch and its page.
        .init(ModsPage.listRow, .mods, "Your mods", detail: "Turn one off, take back what it can do, or remove it.",
              extra: ["mod", "mods", "turn off", "disable", "enable", "remove", "uninstall", "delete", "powers", "allowed",
                      "permissions", "gallery", "updates", "restore", "version", "this week", "power log",
                      "herdr", "bring in", "import", "make one"]),
        .init(ModsPage.addRow, .mods, "Add a mod", detail: "Ask your agent, or import one from a GitHub link.",
              extra: ["import", "install", "github", "link", "repo", "herdr", "bring in", "make one", "add"]),
        // V1.2 Mods (Figma H2b): Your Coral.
        .init(ModsPage.historyRow, .mods, "History", detail: "Every change to your Coral, kept. Undo or restore any of them.",
              extra: ["undo", "restore", "changes", "versions", "before", "after", "kept", "your coral", "mod", "mods", "layout", "theme"]),
        .init(ModsPage.backRow, .mods, "Back to Coral's own", detail: "Every mod off, Coral's layout on. Undo brings them back.",
              extra: ["reset", "default", "mods off", "turn off", "way back", "undo", "your coral"]),
        // I3.5 Integrations: Coral's own mods, found from Mods too.
        .init("integrations.github", .integrations, "GitHub", detail: "PRs and checks on each agent's tab",
              extra: ["mods", "mod", "integration", "pull request", "pr", "prs", "checks", "ci", "gh", "github cli",
                      "failing", "tell the agent", "never for this repo", "turn off everywhere"]),
        // ST3 Agents
        .init("agents.claudeCode", .agents, AgentKind.claudeCode.displayName,
              extra: ["claude", "installed", "found", "version", "path", "install"]),
        .init("agents.codex", .agents, AgentKind.codex.displayName,
              extra: ["openai", "installed", "found", "version", "path", "install"]),
        .init("agents.openCode", .agents, AgentKind.openCode.displayName,
              extra: ["installed", "found", "version", "path", "install"]),
        .init("agents.copilot", .agents, AgentKind.copilot.displayName,
              extra: ["github", "copilot cli", "installed", "found", "version", "path", "install"]),
        .init("agents.antigravity", .agents, AgentKind.antigravity.displayName,
              extra: ["agy", "google", "gemini", "carbon", "installed", "found", "version", "path", "install"]),
        .init("agents.pi", .agents, AgentKind.pi.displayName,
              extra: ["pi.dev", "pi agent", "installed", "found", "version", "path", "install"]),
        .init(K.handOffAt, .agents, "Offer Hand off at",
              detail: "The Context row turns amber and offers a fresh session.",
              extra: ["hand off", "handoff", "context", "full", "percent", "fresh session", "compact", "off"]),
        .init(K.previewStartSize, .general, "Start size",
              detail: "How a new preview lays out its page: Fit, 100%, Tablet or a phone.",
              extra: ["preview", "phone", "iphone", "pixel", "galaxy", "tablet", "fit", "zoom", "size", "mobile"]),
        .init(K.previewReplay, .general, "Instant replay",
              detail: "Keeps the last 30 s of the preview in memory, so Record's menu can send it. Off: pictures only while recording.",
              extra: ["preview", "replay", "record", "last 30", "memory", "battery", "clip"]),
        .init(K.previewOpensLinks, .general, "Open localhost links in the preview",
              detail: "⌘-click on a localhost link in a terminal opens it beside the tab instead of in your browser.",
              extra: ["preview", "links", "localhost", "browser", "cmd click", "open"]),
        .init(K.agentUpdates, .agents, "Show agent updates",
              detail: "Checks npm for new versions once a day. Only the package name is sent.",
              extra: ["update", "updates", "upgrade", "new version", "npm", "brew", "latest", "outdated", "skip"]),
        .init(K.agentsStartAgents, .agents, "Agents can start agents",
              detail: "An agent in a tab can start agent tabs, message them and read their replies. Coral asks once per project.",
              extra: ["start agents", "subagents", "children", "lead", "orchestrate", "spawn", "coral-terminal start", "face", "allow"]),
        .init(AgentsPage.grantsRow, .agents, "Projects that allowed it",
              detail: "Revoke one and Coral asks again there.",
              extra: ["revoke", "allowed", "grant", "agents start agents", "consent"]),
        .init(AgentsPage.previewGrantsRow, .agents, "Projects whose agents use the preview",
              detail: "Agents there can open, read, click and type in the preview. Stop allowing and Coral asks again.",
              extra: ["preview", "browser", "click", "allow", "revoke", "consent", "agents in the preview"]),
        .init("agents.hooks", .agents, "Show agents' state",
              detail: "Agents run here get Coral's hook for states and ask cards. Their settings stay as they are.",
              extra: ["hooks", "hook", "states", "asks", "cards", "consent", "working", "done"]),
        .init("agents.whenCoralOpen", .agents, "When Coral Island is open",
              detail: "Asks show in your notch and on your iPhone too. Answer anywhere.",
              extra: ["asks", "answers", "island", "notch", "iphone", "phone", "coral island", "coral.app"]),
        .init("agents.ownSettings", .agents, "Agents' own settings",
              detail: "Coral Terminal never writes to them.",
              extra: ["hooks", "hook", "settings.json", "config"]),
        .init("agents.refresh", .agents, "Look for agents again", extra: ["refresh", "rescan", "find", "detect"]),
        ] + skillRows + missionsRows + memoryRows + [
        // ↗ pages
        .init("connections.open", .connections, "Connections",
              extra: ["mcp", "servers", "tools", "plugins", "skills"]),
        .init("terminalSettings.open", .terminalSettings, "Terminal settings",
              extra: ["shell", "secrets", "environment", "path", "aliases", "startup file"]),
        // ST5 Notifications
        .init(K.notifyNeedsYou, .notifications, "An agent needs you",
              detail: "A banner and a sound. Answer right from the banner.",
              extra: ["alert", "notify", "notification", "ask", "waiting"]),
        .init(K.notifyFinished, .notifications, "An agent finishes", detail: "A banner, no sound.",
              extra: ["alert", "notify", "notification", "done", "finished"]),
        .init(K.notifyOnlyWhenAway, .notifications, "Only while I'm in another app",
              detail: "Here, the tab's ring already shows it.", extra: ["alert", "focus", "away", "background"]),
        .init(K.notifySound, .notifications, "Sound", extra: ["alert", "sound", "chime", "mute", "silent"]),
        .init(K.dockBadge, .notifications, "Badge on the Dock icon", detail: "How many agents need you.",
              extra: ["badge", "dock", "count"]),
        .init("notifications.withCoral", .notifications, "When Coral Island is open",
              detail: "Your notch and iPhone tell you too.",
              extra: ["island", "notch", "iphone", "phone", "alert", "coral island", "coral.app"]),
        .init("notifications.macOS", .notifications, "Allowed in macOS",
              extra: ["permission", "system settings", "focus", "not allowed", "alert", "banner"]),
        // ST6 Keyboard shortcuts
        ] + ShortcutCommand.allCases.map { c in
            SettingsRowInfo("shortcuts.\(c.rawValue)", .keyboardShortcuts, c.title,
                            extra: ["shortcut", "hotkey", "keybinding", "keys", c.section.lowercased()])
        } + [
        .init("shortcuts.jumpToProject", .keyboardShortcuts, "Jump to a project",
              extra: ["shortcut", "hotkey", "keybinding", "control 1", "switch project"]),
        .init("shortcuts.all", .keyboardShortcuts, "All: every project's tabs",
              extra: ["shortcut", "hotkey", "keybinding", "control 0", "all projects", "all tabs"]),
        .init("shortcuts.terminalKeys", .keyboardShortcuts, "Keys inside a Terminal tab",
              detail: "Set in Terminal settings.", extra: ["shortcut", "hotkey", "keybinding", "shell"]),
        .init(K.suggestAcceptKey, .keyboardShortcuts, "Accept suggestion",
              detail: "End always accepts too.",
              extra: ["shortcut", "keybinding", "autosuggestion", "autocomplete", "grey text", "right arrow", "tab"]),
        .init("shortcuts.showChoices", .keyboardShortcuts, "Show choices",
              detail: "Your shell's own choices, in a list.", extra: ["shortcut", "keybinding", "tab", "completion"]),
        .init(K.shortcuts, .keyboardShortcuts, "Restore the defaults",
              extra: ["shortcut", "hotkey", "keybinding", "reset", "restore"]),
        // ST4 Saved prompts
        .init("savedPrompts.page", .savedPrompts, "Saved prompts",
              extra: ["snippets", "templates", "slash", "commands", "new prompt", "blanks"]),
        .init("savedPrompts.agentCommands", .savedPrompts, "Show the agent's own / commands too",
              detail: "Read from the agent's files. Never copied here.",
              extra: ["slash", "commands", "skills", "claude", "codex", "menu"]),
        .init("savedPrompts.storage", .savedPrompts, "Stored on this Mac as plain text",
              detail: "Coral won't save anything that looks like a key.",
              extra: ["data", "finder", "keys", "tokens", "secrets", "privacy"]),
        // T2.14 Saved commands
        .init("savedCommands.page", .savedCommands, "Saved commands",
              extra: ["commands", "aliases", "alias", "scripts", "run", "snippets", "workflows", "favorites"]),
        .init("savedCommands.offer", .savedCommands, "Offer to save a line I run often",
              detail: "After a longer line runs 3 times in a project in a week. Never agent starts or quick commands like ls.",
              extra: ["suggest", "repeat", "history", "offer"]),
        .init("savedCommands.aliases", .savedCommands, "Aliases work in Coral Terminal tabs",
              detail: "Coral never changes your shell's own files. Copy as Alias Line takes one to another terminal.",
              extra: ["alias", "rc file", "dotfiles", "fish", "shell"]),
        .init("savedCommands.storage", .savedCommands, "Stored on this Mac",
              detail: "Coral won't save anything that looks like a key.",
              extra: ["data", "keys", "tokens", "secrets", "privacy"]),
        // ST7 Coral Island
        .init("coral.app", .coralAndiPhone, "Coral Island",
              extra: ["coral", "coral.app", "notch", "mac app", "install", "get coral"]),
        .init("coral.island", .coralAndiPhone, "The island",
              detail: "Asks and status at the top of the screen. Answer from there.", extra: ["notch", "coral"]),
        .init("coral.iphone", .coralAndiPhone, "Your iPhone",
              detail: "Paired in Coral Island. Agents here show on the phone like any terminal.",
              extra: ["phone", "pair", "pairing", "mobile", "coral"]),
        .init("coral.names", .coralAndiPhone, "Same names and colors",
              detail: "A tab's name and its project's color match on the island and the phone.", extra: ["coral"]),
        .init("coral.answerOnce", .coralAndiPhone, "Answer once",
              detail: "Answered here, on the island or the phone: the other two clear.", extra: ["coral", "asks"]),
        .init("coral.open", .coralAndiPhone, "Pairing, Pro and the island's own settings",
              detail: "They live in Coral Island.", extra: ["coral", "pro", "open coral", "relay"]),
        // ST8 Privacy
        .init(K.crashReports, .privacy, "When Coral Terminal crashes",
              detail: "It shows you the report and asks before sending it. Never your sessions or keys.",
              extra: ["crash", "crash reports", "send", "diagnostics", "data"]),
        .init("privacy.data", .privacy, "Projects, tabs and history",
              extra: ["data", "database", "folder", "storage", "disk", "finder", "privacy"]),
        .init("privacy.backup", .privacy, "Back up",
              detail: "One file you keep anywhere. Coral also saves one each day.",
              extra: ["backup", "export", "import", "restore", "time machine", "move to a new mac", "save"]),
        .init("privacy.restore", .privacy, "Restore from a backup",
              detail: "Pick a backup. Coral Terminal restarts with it.",
              extra: ["backup", "export", "import", "restore", "time machine", "move to a new mac"]),
        .init("privacy.commandHistory", .privacy, "Command history", detail: "Kept for suggestions. Clear it in General.",
              extra: ["clear history", "forget commands", "commands", "suggestions"]),
        .init("privacy.recentlyClosed", .privacy, "Recently closed tabs", detail: PrivacyActions.keptFor,
              extra: ["data", "delete", "clear", "history", "privacy"]),
        .init("privacy.secrets", .privacy, "Secret answers",
              detail: "Typed in a secure field, sent to the agent, then dropped. Copies of your shell file, made "
                  + "before Coral edits it, can hold secrets: they're deleted once 7 days old, or with Erase all.",
              extra: ["password", "token", "secure", "data", "privacy", "backup", "shell file"]),
        .init("privacy.usage", .privacy, "Plan usage",
              detail: "Read from each tool's own account for the top bar's Usage button.",
              extra: ["usage", "limits", "plan", "claude", "codex", "copilot", "grok", "keychain", "sign-in"]),
        .init("privacy.erase", .privacy, "Erase all Coral Terminal data",
              detail: "Projects, tabs, history, settings and shell file copies. Worktrees stay.",
              extra: ["delete", "reset", "wipe", "remove", "clear everything", "erase"]),
        .init("privacy.policy", .privacy, "What Coral keeps and why", detail: "usecoral.app/privacy",
              extra: ["policy", "data", "privacy"]),
        // ST9 About
        .init("about.app", .about, "Coral Terminal",
              extra: ["about", "version", "website", "what's new", "release notes", "log"]),
        ] + AboutHeadline.make().map { a in
            SettingsRowInfo("about.\(a.id)", .about, a.name, detail: a.role,
                            extra: ["license", "acknowledgements", "credits", "open source", a.license.lowercased()])
        } + [
        ] + (CoralAction.showsSourceCode ? [
            SettingsRowInfo("about.source", .about, "Source code", detail: "Open source under GPL-3.0",
                            extra: ["source", "source code", "github", "gpl", "open source", "repository", "repo",
                                    "contribute", "fork"]),
        ] : []) + [
            // T1.7: every shipped part's name finds the Acknowledgements row, which opens all of them.
            SettingsRowInfo("about.acknowledgements", .about, "Acknowledgements",
                            detail: "Every license, in full, inside the app",
                            extra: ["license", "licenses", "credits", "open source", "legal", "notices"]
                                + Acknowledgement.all.flatMap { [$0.name.lowercased(), $0.license.lowercased()] }),
            SettingsRowInfo("about.welcome", .about, "Welcome",
                            detail: "Your agent, projects and how agents talk to you, again",
                            extra: ["welcome", "onboarding", "first run", "setup", "tour", "get started"]),
        ]

    /// The row with this id. Pages read their labels through it.
    static func row(_ id: String) -> SettingsRowInfo? {
        rows.first { $0.id == id }
    }

    /// Rows whose label, detail, page title or extra words contain every word of `query`, ignoring case and
    /// diacritics. An empty or whitespace query matches nothing (the window then shows every page normally).
    /// `hidden`: rows the window doesn't draw now (`hiddenNow`), which search mustn't point at.
    static func matches(_ query: String, hidden: Set<String> = []) -> [SettingsRowInfo] {
        let words = query.split(whereSeparator: \.isWhitespace).map { fold(String($0)) }
        guard !words.isEmpty else { return [] }
        return rows.filter { row in
            guard !hidden.contains(row.id) else { return false }
            let text = fold(([row.label, row.detail ?? "", row.page.title] + row.extraWords).joined(separator: " "))
            return words.allSatisfy { text.contains($0) }
        }
    }

    /// The pages that have a match, in sidebar order.
    static func pages(matching query: String, hidden: Set<String> = []) -> [SettingsPage] {
        let hit = Set(matches(query, hidden: hidden).map(\.page))
        return SettingsPage.shown.filter { hit.contains($0) }
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}
