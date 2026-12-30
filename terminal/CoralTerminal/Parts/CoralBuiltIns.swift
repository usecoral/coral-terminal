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
        .init(name: "Chat and Terminal", place: "each Claude Code, Codex, Antigravity and pi tab",
              detail: "the same agent as a chat or as its own terminal; Settings › General › New agents picks which one new agents open in, from the first frame, and a message sent while the agent starts waits in the queue; when the agent asks something only its own screen shows (folder trust), a line over the message box opens Terminal"),
        .init(name: "pi", place: "New agent, or pi typed in a tab",
              detail: "pi.dev's open-source agent, with the person's own providers; its tab shows working, needs you and done from pi's own status reports. Coral passes pi its extension at each start (nothing written to pi's config): Connections switches hold for pi, and before a risky action (rm -rf, sudo, git push or reset --hard, a script piped from the internet, a write outside the project) pi stops and asks, in its own dialog and, with agents' state on, on Coral's card in the tab, Coral Island and the phone"),
        .init(name: "Antigravity (agy)", place: "New agent, or agy typed in a tab",
              detail: "Google's agent with Gemini models (Carbon, Argon, Neon); its tab shows working, needs you and done, its questions come as cards, it has Chat, and its own permission prompt turns the tab amber (answer it in the tab); with Settings › Agents › hooks on, Coral adds one \"coral\" entry to ~/.gemini/config/hooks.json"),
        .init(name: "Context meter and Hand off", place: "the inspector",
              detail: "how full the agent's context is; Hand off starts a fresh session with a note"),
        .init(name: "Model", place: "an agent tab's top bar, under its name",
              detail: "the model the agent runs on now, from its own session; its effort shows on hover"),
        .init(name: "Change the model or effort", place: "a Claude Code or Codex chat's message box, beside Send",
              detail: "click the model for a list, or the effort word to scroll, drag or arrow through its levels; this chat only, or new chats on the model too"),
        .init(name: "Left open by a finished agent", place: "a done agent's row in the sidebar, and its card (hover, or → in the list)",
              detail: "a dev server its turn left running shows as :3000 and an artifact as Artifact, in grey; click one to open the page beside the agent or the artifact on claude.ai; the card has Stop and Open; the agent counts as done, not working"),
        .init(name: "All code", place: "an agent tab's top bar", detail: "every code block of the chat in one list"),
        .init(name: "Copy cards", place: "an email or message an agent writes in Chat, to paste elsewhere",
              detail: "click the text to edit it, Copy takes only that text, Open in Mail starts a draft (never sent); the person's version goes to the agent with their next message"),
        .init(name: "Files on the right", place: "⌘-click a file path in a tab, or its card › Open on the right",
              detail: "text and code with line numbers (Edit, Copy), Markdown rendered; pictures, PDFs, video and audio shown as themselves; any other file as Quick Look draws it, never as raw bytes"),
        .init(name: "SQL editor", place: "SQL in an agent's reply, or ⌘K › Open SQL from the last reply",
              detail: "opens the SQL on the right; the person picks the Supabase database and presses Run, through the supabase command's own login; rows never reach the agent"),
        .init(name: "Usage", place: "the top bar", detail: "what is left of each agent's plan"),
        .init(name: "Updates", place: "the top bar", detail: "a new version of an agent, ready to install"),
        .init(name: "Updated to and Rate Coral Terminal", place: "a card at the window's top right after Coral Terminal updates; Help › Rate Coral Terminal… or ⌘K any time",
              detail: "up to three lines of what changed (See all opens usecoral.app/log; Settings › General › Show what's new after updates turns it off), then now and then five stars; nothing is sent unless the person presses Send, and then only what the card lists"),
        .init(name: "Running servers", place: "the top bar's Servers button", detail: "the servers the tabs run"),
        .init(name: "Preview", place: "Preview on a server in Running servers or the inspector's Running row, or Open in preview on a web link in a terminal",
              detail: "the server's page beside the agent, full height, laid out at desktop width and fit to the pane (Fit, 100%, Tablet, or a phone: iPhone 16 Pro, iPhone SE, Pixel 9, Galaxy S24, drawn as a phone with its browser's user agent, Rotate ⌥⌘R, Show the phone); reloads when the agent's turn ends; the focus button gives it the window; each project has its own cookies; Mark (⇧⌘M) picks an element or an area, the person says what to change, and Send gives the tab's agent a picture of each with the element and its source line; double-clicking a marked element's text (or Edit text) edits its words in place and sends the old and new words; after a mark a bar draws Rectangle, Circle, Arrow, Pen and Text on the page, burned into the picture and sent as shapes in page pixels; the tab's agent can use the page itself through the coral-terminal tools preview_open, preview_look, preview_click, preview_type, preview_scroll, preview_size, preview_log and preview_screenshot (or coral-terminal preview …), after one yes per project (Settings › Agents › Agents in the preview), with a coral glow on the page, its cursor gliding to each target and a pill saying what it does with Stop (esc); Record (its round button) records the page alone, and its menu sends the last 30 s kept while the pane shows, as key frames, the clip's path and that time's console errors and failed requests; the code button (⌥⌘I) opens the page's Network and Console under it (All, Failed, Fetch; a row opens into its response and timing; Copy as cURL; Send to the agent with an optional note), with Authorization and Cookie headers, the project's .env values, tokens and keys taken out first"),
        .init(name: "Screenshot", place: "⌃⇧⌘S in any app (set on the Shortcuts page), View › Take a Screenshot…, or ⌘K",
              detail: "after a one-time Screen Recording yes, every screen dims: drag an area or press space and click a window; a card then offers Rectangle, Circle, Arrow, Pen, Text and Blur, a note and any open agent; Send gives it the picture as its own pasted image, Add to message puts it in the agent's box (Chat) or prompt (Terminal) without sending; Copy and Save too"),
        .init(name: "Saved prompts", place: "an agent's Chat", detail: "type / to use one"),
        .init(name: "MCP servers", place: "a Claude Code tab's Chat, type /mcp",
              detail: "a card lists the servers and their state, with Sign in, Switch account, Sign out and Try again"),
        .init(name: "Talk to your agents", place: "hold Right ⌥ alone while Coral Terminal is in front, or the mic in an agent's Chat box",
              detail: "the words show live (in the box in Chat, in a pill over a Terminal tab) and go to the agent when the key is let go, queued like typed words while it works; Esc drops them; a plain shell never gets them; on this Mac only, nothing logged; Settings › General › Talking picks the microphone (Automatic keeps Bluetooth headphones out of call quality), turns the key off, and Send when I stop off leaves the words in the box"),
        .init(name: "Saved commands and aliases", place: "⇧⌘R, View › Commands, a project's menu › Commands…, or right-click a command in a Terminal tab › Save Command…",
              detail: "shell lines kept for one project or Everywhere, run in a new tab or this one, with an optional alias typed at the prompt in Coral Terminal tabs (a project's only inside its folder); Coral never edits the person's .zshrc"),
        .init(name: "Files for an agent", place: "the New agent card and an agent's Chat box",
              detail: "paste (⌘V), drop or attach images and files; the agent gets their paths with the task or message"),
        .init(name: "Restore agents", place: "after a restart", detail: "brings back the agents that were running"),
        .init(name: "Put away and Snooze", place: "a tab's menu, ⌘. and ⌥⌘., or ⌘K",
              detail: "Put away takes a tab off the list while it keeps running; Snooze does it until a time (1 hour, tonight, tomorrow, next week, until usage resets, until woken, or a date), and the tab comes back then or sooner when its agent needs the person or gets a message. Idle tabs (7 days by default) and tabs whose PR merged put themselves away; Keep in the list on a tab's menu stops that. A card offers to snooze a tab whose agent hit its limit"),
        .init(name: "Mention an agent", place: "@ in Chat's message box, or Copy mention in a tab's menu, pasted in another agent's message",
              detail: "names another agent's tab in a message, so this agent may send it one message (\"when the tests pass, tell @… to resume\"); it goes in when that agent next stops; a receipt with Cancel, then Open, shows in the chat, and the other chat shows who it came from; needs Agents can start agents (Settings › Agents)"),
        .init(name: "Agents start agents", place: "Claude Code, Codex and pi in Coral's tabs get them as MCP tools (the coral-terminal server: start_agent, send_to_agent, wait_for_agents, read_agent_reply, stop_agents, list_my_agents, organize_group); any agent can run coral-terminal start|send|wait|read|stop|list|group in its tab (coral-terminal help); Settings › Agents › Agents can start agents",
              detail: "an agent starts other agents in this project, messages them, waits for them and reads their replies; they join its group; use it instead of running codex exec, claude -p or another agent's CLI in a shell, so the person sees the agent and answers its asks; off until the person turns it on, and Coral asks once per project"),
        .init(name: "History", place: "⌘K › History", detail: "every change to the person's Coral, with Undo and Restore"),
        .init(name: "Share", place: "right-click a mod, a layout made here (⌃⇧L list, Settings › Appearance) or a theme file › Share…, or any agent runs coral-terminal mods share <id | layouts/<name> | themes/<name>>",
              detail: "puts a mod, layout or theme in a public GitHub repo with the person's own gh, for Coral's gallery, after a key scan, Coral's check and their yes; Coral draws the picture"),
        .init(name: "The gallery", place: "usecoral.app/gallery, or Settings › Appearance › Browse the gallery under Layout or Theme",
              detail: "layouts, mods and themes others shared, each a public GitHub repo Coral's check passed, with what it can do as Coral's card says it"),
        .init(name: "Gallery themes", place: "Settings › Appearance (the grid, More themes…, Random) or ⌘K › Theme…",
              detail: "189 Ghostty themes inside the app, each by its slug (catppuccin-mocha, nord): a pick, a layout's \"theme\" and look.theme take the slug; a person's themes/<slug>.json wins over it. More themes searches them; a dark one sets the Dark side and a light one the Light side, the other side stays. Random tries one of the side shown in every window until Back or Keep; Save as my theme copies it to themes/<name>.json to change. A live preview at the top of Appearance shows the theme, font and cursor"),
        .init(name: "Theme links", place: "coral-terminal://theme?name=<slug> (Open in Coral on usecoral.app), or with background, foreground, selection, cursor and ansi colors for a shared theme",
              detail: "opens a sheet in Settings › Appearance that asks first; a gallery theme joins the grid, a shared one becomes themes/<name>.json under a free name, never over a file; the pick stays until the person picks it; nothing is fetched or run"),
        .init(name: "Install from the gallery", place: "an entry's Install in Coral on usecoral.app/gallery",
              detail: "Coral fetches that exact commit from GitHub, runs its own check and shows its card; nothing is installed or runs before Install, and Undo takes it out. A newer version with the same powers installs by itself with Restore; one that asks for more shows the card with only what is new. Changing an installed one makes it the person's and stops its updates"),
        .init(name: "Import (from GitHub or herdr)", place: "⌘K › Import from GitHub or herdr…, View › Layout, Settings › Appearance › Layout or Settings › Mods (Import…)",
              detail: "a herdr layout or mod from a GitHub link, a folder or a file (a link to a folder of a repo, /tree/<branch>/<folder>, brings in only the share there, fetched file by file at the default branch, a version tag or a commit, so a big repo's share needs no whole download): a layout loads as it is (its own window top, smallest window and places for the open tab) with what it lacks named (herdr's own mods it names come from herdr-app on GitHub, pinned, on the same card; pasting herdrdev/herdr-app brings in herdr's own layouts), and one button builds every mod it needs that the repo has a recipe for, all in one closed-in tab; a mod's own code runs as in herdr once the person says yes on one card (the commands read from its code, what is off, all projects or some), held to exactly those commands, and what it tries beyond them is said in its place; one that can't run comes as its recipe, which the person's agent builds in a closed-in tab (its own new folder only, no home folder, no internet), then Add to Coral checks each mod and asks once"),
        .init(name: "Closed-in tab", place: "a tab building a mod from someone else's recipe, marked Closed in",
              detail: "its agent may change only the tab's own new folder; the folder goes when the tab closes, and it never comes back after a restart"),
        .init(name: "Claude's working words", place: "a mod with `spinner` in mod.json (see the guide), Settings › Mods",
              detail: "a mod changes the words Claude Code shows while it works, asked once when the mod is added for all projects or some; Coral cleans and tries the words, and Claude tabs show them as they start"),
        .init(name: "Your mods", place: "Settings › Mods",
              detail: "every mod the person added, each with a switch (off everywhere, what it was allowed kept), its own page with a switch per project, what it did this week and Remove…; a gallery mod also shows its repo, its updates and Restore for the version before"),
        .init(name: ".env files in new worktrees", place: "Settings › General › New agents",
              detail: "a new worktree gets the repo's .env files git ignores (outside node_modules, other dependency folders and folders ignored whole), cloned with their modes, never overwriting; Copy (the default, with a one-time note), Ask each time or Don't copy"),
        .init(name: "Suggested next message", place: "a Claude Code chat's empty message box",
              detail: "the next prompt Claude Code suggests after a turn shows in grey, as in its own terminal; Tab or → puts it in the box to edit or send, Return never sends it by itself; Claude Code's own /config turns suggestions off"),
        .init(name: "Queued messages", place: "⌘E Chat, above the message box",
              detail: "a message sent from Chat while the agent works (with no image) waits in Coral's queue and goes when the agent stops, one a turn, before anything a mod holds; each can be edited (double-click), moved up or down, removed, or sent now; line comments and notes from the changes view go with the next message"),
        .init(name: "Undo turn", place: "the changes view's header on This turn, and under the agent's last reply in Chat",
              detail: "puts back what the agent's last turn changed (edited and deleted files return, added ones go; ignored files and the person's index stay), with Redo and a note in the next message; each turn's start is pinned under refs/coral/checkpoints (not a branch or the stash, newest 10 a tab); waits while any agent works in the same repo"),
        .init(name: "Worktree setup", place: "a repo's .coral.json ({\"worktree\": {\"setup\": \"pnpm install\"}}), t3.json, .superset/config.json or conductor.json; Settings › General › Worktree setups you allowed",
              detail: "a new worktree runs the repo's setup command in the agent's tab before the agent starts, after the person says yes to that exact command for that repo (a changed command asks again; an agent's or mod's start waits 30 s for the yes, then goes on without it); the repo's ignored node_modules are cloned in first with APFS clonefile so the install is quick; the setup gets CORAL_ROOT_PATH and CORAL_WORKTREE_PATH (and the tool's own names, like CONDUCTOR_ROOT_PATH), and the agent starts whether it succeeds or not (⌃C skips it); a yes also covers the scripts the command names, read from the worktree, so a changed script asks again, and a command naming a file Coral can't check (a link, a folder, over 1 MB) never runs"),
        .init(name: "Back to Coral's own", place: "⌃⌥⇧Esc, from anywhere", detail: "Coral's own layout and shortcuts again, with Undo"),
        .init(name: "Remove a layout", place: "Settings › Appearance › Layout: the × on a card's corner, its right-click menu or ⌫ on it",
              detail: "after a confirm the layout's file goes to the Trash; the one in use hands over to Coral's own, which is never removed"),
    ] + missionFeatures

    #if MISSIONS
    /// MS2.3: what a lead is, for an agent asked to build something Missions already does.
    static let missionFeatures: [PartGuide.BuiltIn] = [
        .init(name: "Missions", place: "Claude Code and Codex in Coral's tabs get the mission tools over MCP (propose_plan, start_step, step_done, offer_decision, request_landing, mission_status, read_usage); coral-terminal mission in any tab; Settings › Missions",
              detail: "big work splits by folder: the agent proposes a plan and leads it, each step runs as its own agent in its own worktree, and the person lands it with one click; a lead changes no files itself (Coral refuses its edits), only a step's own agent says its step is done, and Coral never pushes; the lead's Chat shows a live card with Stop (⌥⌘.) and Edit (⌥⌘E), where the person renames, refolders, reorders, adds or removes steps and picks each step's agent and model, and Apply restarts only the steps they changed; asked in words, the lead proposes a new version that Coral applies the same way, and the card marks what changed (was Opus, New, waits changed) with Show version N and Undo changes (⌥⌘Z); Read full plan on the card opens the plan in a reading pane with an outline (⌘↑ ⌘↓ between sections) and each step's brief as its agent gets it, where Edit (⌥⌘E) changes the plan's Markdown and the lead hears what changed, Save to repo writes a new docs/plans/<name>.md (never committed) and Export saves a copy; Settings › Missions holds the switch, On its own (Ask first: Coral shows the plan and waits for Start; Smart, the default: Coral picks the shape and starts; Hands-off: Smart, plus review notes go to agents and failed checks retry without asking), spend per mission (5 to 50% of the week, default 20) and agents at once (1 to 4, default 3), each taken by a mission when it is proposed and kept for its life, and a read-only list of what always asks (land and push, a second vendor's first look at a repo, destructive commands); with the person's yes to reading usage, Coral meters each mission's share of each vendor's week from its first start (other use of that vendor counts too) and at the limit pauses it: nothing new starts, agents at work finish their turn, and the card asks Add 5% (⌥⌘↵), Finish with the vendor that has room (the paused steps restart there keeping their work) or Stop here (⌥⌘.); on a running split the card has Undo split (⌥⌘Z): the other steps stop with their branches kept and the first step's agent restarts in its own tab with the whole plan and gathers their work; Coral keeps each Undo split (and each Edit that merges steps) on this Mac, and after two of the same folders in a project it runs that plan one agent at a time and says why; Settings › Missions › What Coral learned lists those with Forget; Settings › Missions › Roles shows what each role (reviewer, worker, lead) is told: Coral's own text (Read), the person's ~/.coral/roles/<role>.md and the repo's .coral/roles/<role>.md plus the AGENTS.md, CLAUDE.md and REVIEW.md sections about that role, read from the project's commit, never a step's branch (Open, or Make when missing); workers get these rules in their brief and the lead with read_usage, each rule with an id; rules add up and the repo's win a conflict"),
    ]
    #else
    static let missionFeatures: [PartGuide.BuiltIn] = []
    #endif
}
