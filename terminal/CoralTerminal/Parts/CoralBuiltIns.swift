import CoralParts
import Foundation

/// What `CORAL.md` lists (`PartGuide.builtInsMarkdown`): what Coral Terminal already does, read from the app's own
/// lists so a new setting, command or shortcut is in it with no edit here. Only `features` is kept by hand: what is
/// neither a Settings row nor a ⌘K command. A new feature of that kind goes in it (the user, 2026-11-19).
@MainActor
enum CoralBuiltIns {
    static func list() -> PartGuide.BuiltIns {
        PartGuide.BuiltIns(settings: settings(), commands: commands(), features: features,
                           sideLayout: LayoutFile.name(.side), topLayout: LayoutFile.name(.top),
                           shortcuts: ShortcutCommand.allCases.map { PartGuide.ShortcutID(id: $0.rawValue, title: $0.title, keys: $0.defaultCombo.shown) })
    }

    /// Pages with nothing a request could ask for.
    static let leftOut: Set<SettingsPage> = [.about]

    /// The Settings rows of this build, but each command's shortcut, which `keys.json`'s list names, and each agent's
    /// skill switch. The file is written at start only, so nothing in it follows a setting: "Ask before quitting"
    /// is listed whatever "When you quit" says.
    static func settings() -> [PartGuide.BuiltIn] {
        let hidden = SettingsIndex.hiddenNow().subtracting([TerminalSettings.Key.askBeforeQuit])
        let shortcutRows = Set(ShortcutCommand.allCases.map { "shortcuts.\($0.rawValue)" })
        let skillRows = Set(AgentSkills.Agent.allCases.map(SettingsIndex.skillRowID))
        return SettingsIndex.rows.filter { row in
            !leftOut.contains(row.page) && !hidden.contains(row.id) && !shortcutRows.contains(row.id) && !skillRows.contains(row.id)
                && (row.page != .mods || PartsRunnerClient.isAvailable)
        }.map { row in
            PartGuide.BuiltIn(name: row.label, place: "Settings › \(row.page.title)", detail: row.detail, switchedBy: switchedBy[row.id])
        }
    }

    /// The settings an agent can switch with a file, by row id. Shortcuts have their own list, `keys.json`'s ids.
    static let switchedBy: [String: String] = [
        TerminalSettings.Key.tabsPlacement: PartGuide.tabsSwitch,
    ]

    static func commands() -> [PartGuide.BuiltIn] {
        CommandList.all.map { item in
            // Coral's own keys, never the person's: the file is written at start only.
            PartGuide.BuiltIn(name: item.title, place: "⌘K",
                              keys: item.name == .tabReopen ? RecentlyClosed.key : item.name.shortcuts.first?.defaultCombo.shown)
        }
    }

    /// Kept by hand: what Coral does that is neither a Settings row nor a ⌘K command.
    static let features: [PartGuide.BuiltIn] = [
        .init(name: "Needs you", place: "the top bar and each tab",
              detail: "an agent waiting on the person turns its tab amber, shows in Needs you and sends a banner"),
        .init(name: "Chat and Terminal", place: "each Claude Code, Codex and Antigravity tab",
              detail: "the same agent as a chat or as its own terminal"),
        .init(name: "Antigravity (agy)", place: "New agent, or agy typed in a tab",
              detail: "Google's agent with Gemini models (Carbon, Argon, Neon); its tab shows working, needs you and done, its questions come as cards, it has Chat, and its own permission prompt turns the tab amber (answer it in the tab); with Settings › Agents › hooks on, Coral adds one \"coral\" entry to ~/.gemini/config/hooks.json"),
        .init(name: "Context meter and Hand off", place: "the inspector",
              detail: "how full the agent's context is; Hand off starts a fresh session with a note"),
        .init(name: "All code", place: "an agent tab's top bar", detail: "every code block of the chat in one list"),
        .init(name: "Files on the right", place: "⌘-click a file path in a tab, or its card › Open on the right",
              detail: "text and code with line numbers (Edit, Copy), Markdown rendered; pictures, PDFs, video and audio shown as themselves; any other file as Quick Look draws it, never as raw bytes"),
        .init(name: "SQL editor", place: "SQL in an agent's reply, or ⌘K › Open SQL from the last reply",
              detail: "opens the SQL on the right; the person picks the Supabase database and presses Run, through the supabase command's own login; rows never reach the agent"),
        .init(name: "Usage", place: "the top bar", detail: "what is left of each agent's plan"),
        .init(name: "Updates", place: "the top bar", detail: "a new version of an agent, ready to install"),
        .init(name: "Running servers", place: "the top bar's Servers button", detail: "the servers the tabs run"),
        .init(name: "Saved prompts", place: "an agent's Chat", detail: "type / to use one"),
        .init(name: "Saved commands and aliases", place: "⇧⌘R, View › Commands, a project's menu › Commands…, or right-click a command in a Terminal tab › Save Command…",
              detail: "shell lines kept for one project or Everywhere, run in a new tab or this one, with an optional alias typed at the prompt in Coral Terminal tabs (a project's only inside its folder); Coral never edits the person's .zshrc"),
        .init(name: "Files on a new agent", place: "the New agent card",
              detail: "paste (⌘V), drop or attach images and files; the agent gets their paths with the task"),
        .init(name: "Restore agents", place: "after a restart", detail: "brings back the agents that were running"),
        .init(name: "Agents start agents", place: "Claude Code and Codex in Coral's tabs get them as MCP tools (the coral-terminal server: start_agent, send_to_agent, wait_for_agents, read_agent_reply, stop_agents, list_my_agents, organize_group); any agent can run coral-terminal start|send|wait|read|stop|list|group in its tab (coral-terminal help); Settings › Agents › Agents can start agents",
              detail: "an agent starts other agents in this project, messages them, waits for them and reads their replies; they join its group; use it instead of running codex exec, claude -p or another agent's CLI in a shell, so the person sees the agent and answers its asks; off until the person turns it on, and Coral asks once per project"),
        .init(name: "History", place: "⌘K › History", detail: "every change to the person's Coral, with Undo and Restore"),
        .init(name: "Share", place: "right-click a mod, a layout made here (⌃⇧L list, Settings › Appearance) or a theme file › Share…, or any agent runs coral-terminal mods share <id | layouts/<name> | themes/<name>>",
              detail: "puts a mod, layout or theme in a public GitHub repo with the person's own gh, for Coral's gallery, after a key scan, Coral's check and their yes; Coral draws the picture"),
        .init(name: "The gallery", place: "usecoral.app/gallery, or Settings › Appearance › Browse the gallery under Layout or Theme",
              detail: "layouts, mods and themes others shared, each a public GitHub repo Coral's check passed, with what it can do as Coral's card says it"),
        .init(name: "Install from the gallery", place: "an entry's Install in Coral on usecoral.app/gallery",
              detail: "Coral fetches that exact commit from GitHub, runs its own check and shows its card; nothing is installed or runs before Install, and Undo takes it out. A newer version with the same powers installs by itself with Restore; one that asks for more shows the card with only what is new. Changing an installed one makes it the person's and stops its updates"),
        .init(name: "Import (from GitHub or herdr)", place: "⌘K › Import from GitHub or herdr…, View › Layout, Settings › Appearance › Layout or Settings › Mods (Import…)",
              detail: "a herdr layout or mod from a GitHub link, a folder or a file: a layout loads as it is (its own window top, smallest window and places for the open tab) with what it lacks named (herdr's own mods it names come from herdr-app on GitHub, pinned, on the same card; pasting herdrdev/herdr-app brings in herdr's own layouts), and one button builds every mod it needs that the repo has a recipe for, all in one closed-in tab; a mod's own code runs as in herdr once the person says yes on one card (the commands read from its code, what is off, all projects or some), held to exactly those commands, and what it tries beyond them is said in its place; one that can't run comes as its recipe, which the person's agent builds in a closed-in tab (its own new folder only, no home folder, no internet), then Add to Coral checks each mod and asks once"),
        .init(name: "Closed-in tab", place: "a tab building a mod from someone else's recipe, marked Closed in",
              detail: "its agent may change only the tab's own new folder; the folder goes when the tab closes, and it never comes back after a restart"),
        .init(name: "Claude's working words", place: "a mod with `spinner` in mod.json (see the guide), Settings › Mods",
              detail: "a mod changes the words Claude Code shows while it works, asked once when the mod is added for all projects or some; Coral cleans and tries the words, and Claude tabs show them as they start"),
        .init(name: "Your mods", place: "Settings › Mods",
              detail: "every mod the person added, each with a switch (off everywhere, what it was allowed kept), its own page with a switch per project, what it did this week and Remove…; a gallery mod also shows its repo, its updates and Restore for the version before"),
        .init(name: "Back to Coral's own", place: "⌃⌥⇧Esc, from anywhere", detail: "Coral's own layout and shortcuts again, with Undo"),
    ]
}
