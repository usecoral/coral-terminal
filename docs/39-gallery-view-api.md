# 39 · The gallery view API: what a mod sees and calls next (K2, K3, K4, K5, K7, K9, K10, screens, tick, recipes)

2026-11-14 · design only, no code · for the lanes that start once live data is on main · **Fact** = read in the files named · **Hypothesis** = believed, not tested

## 0. Where this starts

- **Fact (survey of the mod gallery, 2026-11-14, "Core, made"):** today 11 → K1 16 → K2 22 → K3 53 → K4 101 → K7 183 → K5 295 → K9 401 → K10 505. Most entries need K1 to K4 **together**. 57 entries miss exactly {K1, K2, K3, K4, K7} and 32 exactly {K1, K2, K3, K4}. Recomputed from the survey data: K2 + K3 + K4 + K5 + K7 **without** K1 make only 48. So nothing here pays off until live data is in.
- **Fact (same recount):** with the screen-read power on top of K1 to K5 and K7, made goes 295 → 309. After K10 it goes 505 → 550.
- **Fact (recount, every tag, polish kept):** K1 to K5 and K7 make 100. Adding K6 makes 209. K6 is not in this spec.
- **Fact (live data in flight, not merged when this was written):** it adds:
  - `CoralParts/ModData.swift`: `data` entries with `run`, `parse`, `values`, `sample`, `keep`, plus `subscribe` entries that are read but serve nothing but `agents`; `ModData.hostKeys`.
  - `Parts/ModDataFeed.swift`: one feed per mod and project. Runs while a copy shows with a yes, `every`, and `data.refresh`.
  - `export const every = "1s"`: `onEvent("tick", { at })`, floor 1 s, no power, stops while hidden or asleep.
  - `command.run` with `onResult` sending back `{ ok, code, stdout, stderr, truncated }`.
  - `PartsManager.composed(name)`, which merges a copy's data. It also edits `PartGuide.swift`, `PartCheck.swift`, `RunnerMessages.swift`, `PartRuntime.swift`, `PartsRunner.swift` and `PartBroker.swift`.
  - Every lane below builds on those names.
- **Fact (G2, the second gallery build run):** World of Codecraft hit these: named actions from a view (focus an agent, select a tab or space, new tab or space); timers; shared state between blocks (selection, minimap camera); every project's data; live data and file reads; one button running several layout actions; keys a mod binds (ctrl-shift-i, j, b); SVG; fonts; window room. The Sonnet pilot under-built ("didn't generate any art"). **Hypothesis there:** "Keep changes small" and "Make only what was asked" cause it.
- **Fact (herdr's public docs, `AGENTS.md` and `herdr.d.ts`):**
  - Reading: `spaces()`, `panes()`, `agents()`, `terminals()`, `focused()`, `window()`, `keys()`, `commands()`, `layouts()`, `themes()`, `on_size_change`.
  - Acting: `run(name, args)` at any time.
  - State: `localStorage` per copy, and `shared` / `setShared` ("every mod sees it").
  - Keys: `nextCommand()` ("reaches shown copies only").
  - Files: `readTextFile`, `writeTextFile(path, text, expected)`, `watchFolder`, `pickFolder`, `on_drop`, `drag_paths`.
  - Time: `cx.timer.every`.
  - Screens: `hc read`.
- **Fact (read-only grep of the 718 downloaded repos, 2026-11-14), how many repos call each API:** `spaces()` 211, `panes()` 200, `shared(` 196, `setShared(` 186, `focused()` 181, `appHome()` 176, `readTextFile(` 173, `agents()` 150, `localStorage` 138, `window()` 138, `nextCommand(` 136, `on_size_change(` 123, `keys()` 116, `watchFolder(` 109, `writeTextFile(` 106, `setAgentOrder(` 90, `pickFolder(` 46, `layouts()` 33, `commands()` 28, `on_drop(` 10.
- **Fact (same grep), call sites of `run("…")`:**
  - pane.focus 1120, space.new 946, space.select 863, layout.select 742, tab.new 673, layout.show 625, layout.hide 593, layout.resize 566, tab.select 564, mod.open 362, agent.focus 357, tab.close 354, tab.rename 348.
  - space.move 257, pane.split 257, terminal.peek 244, tab.move 211, pane.close 201, window.close 199, window.minimize 194, window.maximize 193, app.settings 190, terminal.pin 168, terminal.open 118, space.close 106.
  - pane.zoom 98, space.rename 95, app.palette 92, layout.toggle 90, layout.set 80, terminal.kill 71, pane.go 59, layout.switch 53, app.theme 39.

## 1. Rules every section shares

### 1.1 Reads come in `view(data)`; acts go through one new module, `coral/host`

Coral stays declarative (§8.2): data is pushed into `view()` and the tree stays plain data. Three changes:

1. **`onEvent(name, payload, state, data)`.** A fourth argument, the copy's last composed data, read-only. **Fact:** today `onEvent` has no data (`PartRuntime.event`). A click on a canvas can't map x and y to an agent without it.
2. **`coral/host`.** A host module whose calls inside `onEvent` are queued and returned with that event's reply. The app then applies each one under the rules below. A call inside `view()` throws "view only draws". Runner side: a native collector like `console_log` in `qjs_engine.c` (**Fact:** the native-function pattern exists) and one more field on the event reply in `RunnerMessages.swift`.
3. **`action` on a pressed node takes `Action | Action[]`.** Up to 8, run in order. Layout actions in one press are applied to one copy of the clicks and committed once (all or none). This is G2's "immersive swap became three buttons".

```ts
declare module "coral/host" {
  /** A named Coral action, the same list ⌘K, keys and the command line use. Only inside onEvent, only for an event a
   *  person caused (1.2). At most 8 per event, in order; the first refusal stops the rest. onResult names the event
   *  that gets { ok: true } or { ok: false, error }. */
  export function run(name: string, args?: Record<string, unknown>, options?: { onResult?: string }): void;
  /** This copy's kept values (herdr's localStorage; also a global `localStorage`). Strings, survives a restart. */
  export const localStorage: { getItem(key: string): string | null; setItem(key: string, value: string): void;
                               removeItem(key: string): void; keys(): string[] };
  /** Every copy of this mod sees it as data.shared (herdr's shared / setShared, scoped to the mod: 4.2). */
  export function shared(key: string): unknown;
  export function setShared(key: string, value: unknown): void;
  /** To a channel declared under channels.publish in mod.json (§8.6). */
  export function publish(channel: string, value: unknown): void;
  /** Files (section 6). */
  export function readFile(path: string, o: { in?: FileRoot; parse?: "text" | "json" | "lines"; onResult: string }): void;
  export function writeFile(path: string, text: string, o?: { in?: "project" | "data"; expected?: string | null; onResult?: string }): void;
  export function watchFolder(path: string, o: { in?: FileRoot; onChange: string }): string;
  export function unwatch(id: string): void;
  export function pickFolder(o: { prompt?: string; onResult: string }): void;
  /** Copies words for the person, with Coral's toast naming the mod (3.4). */
  export function copy(text: string): void;
  type FileRoot = "project" | "data" | `picked:${string}` | `dropped:${string}`;
}
```

- **herdr:** `run`, `localStorage`, `shared`, `setShared` and `writeTextFile(expected)` keep herdr's names and meaning. `readTextFile` and `watchFolder` become an event result (`onResult` / `onChange`) instead of a promise: the runner has no promises that wait (**Fact**, §8.1 "As built"). Same capability, other shape, so no rule needs naming.

### 1.2 A person's activation (control rule, named)

`run(…)`, `copy`, `pickFolder` and a press's `action` run only during an event a person caused. Those events are:

- `onPress` (a button or menu item), a sheet action, `reorder`, a toggle or select change, an input's `onSubmit`, an editor's `onSave` (⌘S, K13);
- a `key` event while the mod has the keyboard;
- a mod command (K5);
- a pointer `down`, or an `up` within 500 ms of a `down` on the same node.

Not activations: `tick`, a data change, an `onResult`, pointer `move` / `drag` / `leave`, `focus`, an input's per-keystroke `onChange`, and an editor's paced `onChange`.

- **Differs from herdr (trust rule):** herdr's `run()` works from any timer. In Coral a mod can't move the person's focus or the canvas without a press. Otherwise keys typed into one agent could land in another, or a timer could open tabs.
- **Hypothesis:** few gallery entries need it. The survey has no tag for auto-focus. G2 will show it.
- `localStorage`, `setShared`, `publish` and `writeFile` to the mod's own data folder need no activation.

**Already true and kept (Fact, L3, L4, L11):** only a press yields an action. Nothing that changes the canvas runs while an agent's question is up ("Not changed: answer the agent's question first.").

### 1.3 Where an act runs and for which project

- **Window:** the window that holds the copy's surface, never just the one in front. **Fact:** today it is `menu ?? WorkspaceWindowController.current`. `PartsManager.held[holder]` already knows each window's blocks, so the manager keeps a map from copy to window.
- **Project** (the broker's rule, kept): a pane uses its tab's project. A slot or block uses the window's open project.
- **New:** a floating copy also takes the window's open project. **Fact:** today it has none, so its powers stay refused (an open point of the consent design).

### 1.4 Egress (what can carry data out)

A mod's code can't reach the network (**Fact**, §8.1 sandbox probes). Data leaves only through:

- `runs` (any command), `net`;
- `agents.send` / `agents.start`;
- `url.open` (3.4), the clipboard (3.4);
- a channel to a mod that has one of those (4.3).

The card already marks `files`, `transcripts` and `screens` with ⚠ "Can read and send it out" when the mod has any of these (**Fact**, `ModConsentText.swift:57`). This spec routes every new read through the same rule. **The card is built only from `mod.json` (Fact, §7.2)**, so every read a card must name is declared there, even a free one.

### 1.5 Logging and limits

- Free acts are written to the mod's `.log`, not `power_use`.
- Powers go to `power_use` as the broker does (coalesced; never contents, only lengths and counts).
- At most 30 window actions per mod per 10 s; past that, refused and logged.
- Refused free acts never pause a mod (only refused powers count toward the broker's pause).

## 2. K2 · Workspace data

### 2.1 What a view sees

Opt-in through live data's `subscribe`, so a mod that doesn't ask costs nothing (§5.2: "a Part with no subscriptions … costs zero wakeups").

```ts
// mod.json: "reads": ["workspace"]   (free: never shows a card by itself; named on the card when one shows, 2.3)
export const data = {
  ws:   { subscribe: "workspace", where?: { project?: "open" | "here" | string } },   // all projects unless where
  focus: { subscribe: "focus" },
  app:  { subscribe: "app" },
};

declare namespace Coral {
  type Status = "needsYou" | "working" | "done" | "idle";             // AgentStatus raw values (Fact)
  type AgentKind = "claudeCode" | "codex" | "copilot" | "openCode" | "shell";
  interface Workspace { seq: number; projects: Project[] }            // §5.2's sequence number
  interface Project {
    id: string; name: string;
    /** "~/code/app". For showing only: commands and files take the project, never a path (6, 2.4). */
    path: string;
    color: string;                 // "#RRGGBB"
    pinned: boolean; home: boolean;
    open: boolean;                 // the open project of this copy's window
    status: Status | null;         // most urgent agent: needsYou > working > done > idle (herdr's space status)
    needsYou: number;
    branch: string | null;         // of the project's folder
    groups: { id: string; name: string; tint: string; collapsed: boolean }[];
    tabs: Tab[];                   // in the sidebar's order
  }
  interface Tab {
    id: string; project: string; group: string | null; index: number;
    kind: "agent" | "terminal";
    agent: AgentKind; name: string;            // "Claude 1"; a Terminal: its shell's name
    title: string;                             // may hold words from a prompt: secret-looking runs are masked (2.3)
    model: string | null;
    status: Status | null;                     // null for a Terminal
    since: string | null;                      // ISO: when what the row's time counts began
    pinned: boolean;
    branch: string;                            // "" outside git
    worktree: { path: string; branch: string } | null;   // a worktree Coral made for this tab; path "~/.coral/worktrees/…"
    folder: string | null;                     // "~/…": where its shell says it is (OSC 7); null when unknown
    open: boolean;                             // the open tab of this copy's window
    pair: { with: string; side: "left" | "right"; zoomed: boolean } | null;
    ask: { kind: "perm" | "q" | "plan" | "form" | "net" | "secret"; since: string } | null;   // never the payload (§5.1)
    servers: { port: number; label: string }[];
    handedOffTo: string | null; continuedFrom: string | null;
  }
  interface Focus {
    project: string; tab: string | null; side: "left" | "right" | "only" | null;
    agent: string | null;          // what an agent block shows (L12)
    overview: boolean;
    window: { width: number; height: number; fullScreen: boolean; active: boolean; appearance: "light" | "dark" };
  }
  interface App {
    layout: string; layouts: string[];
    commands: { name: string; args: string[]; title: string }[];      // CoralAction.Name, byName only
    keys: { command: string; keys: string }[];                        // in force, mods' too (5)
    themes: string[];
  }
}
// Always in data, no subscribe (each copy redraws only itself):
//   size: { width: number; height: number }   the copy's own area, whole points
//   here: { tab: string } | null              a pane's own tab (null in a slot, a block, floating)
```

**Facts behind the fields:**
- `Project` has id, name, path (`~` form), color, pinned and folder (`WorkspaceTypes.swift:130`).
- `TabItem` has title, kind, agentName, model, branch, status, pinned, since, handedOffTo and continuedFrom.
- A Coral worktree lives at `~/.coral/worktrees/<repo>-<hash>/<slug>` (`Worktrees.swift`). A tab's worktree is `TabLaunch.workingFolder`.
- The shell's folder comes from Ghostty's `pwd` action (`SurfaceView.shellReportedFolder`).

**Hypothesis:** that folder is known only for shells with integration on.

**What each place sees (Fact for today's keys, `PartData`; the new keys follow the same rule):**

| Place | `project`, `agents` | `workspace` | `focus` | `size` | `here` | Powers run in |
|---|---|---|---|---|---|---|
| Pane beside a tab | that tab's project | every project, `open` from its window | its window | the pane | its tab | the tab's project |
| Slot (sidebar, bar chip, strip, whole tab) or a tree block | the window's open project | same | same | its area (a chip: what opens under it) | null | open project |
| Floating over a node (L10) | open project | same | same | the most room its node gives (it sizes to what it draws, Fact) | null | open project (new, 1.3) |
| Header (L8), menu (L11), notices | its tab, target or open | same | same | its frame | its tab or null | that tab's project |

One copy shown in two windows still reads the window that said so last (**Fact**, known gap, §10.1 L3).

### 2.2 herdr, 1:1 and where it differs

- **1:1:**
  - `spaces()` is `projects`: herdr's space is a place to work named after its folder (AGENTS.md "The model"). Its `tabs` are `tabs`.
  - `agents()` is `tabs` filtered to `kind: "agent"`. The free `agents` key stays as it is.
  - `focused()` is `focus`, `window()` is `focus.window`, `keys()`, `commands()` and `layouts()` are `app`, `on_size_change` is `size`.
  - `panes()` maps to tabs plus `pair`. Coral has no free splits, only pairs (T1.2). That is a model difference, not a rule.
- **Differs, named:**
  - **Trust:** `ask` gives the kind and since, never the payload (§5.1, §11.2).
  - **Privacy:** paths are `~` display strings. A mod never needs an absolute path, because commands and files take a project or a tab (2.4, 6).
  - **Privacy:** secret-looking runs in titles are masked (2.3).
  - herdr's `terminals()`, selection and remote `machine` are not given. Selection is screen data (section 7). Machines wait for K12.

### 2.3 Trust, security, privacy

- **Free, and why it's safe:** a mod with no egress power can't send what it reads anywhere (1.4).
- **A mod that also has egress declares `reads: ["workspace"]`**, so the card can name it. Its row is quiet: "Sees your projects and tabs". **Hypothesis (open):** no amber for it, since titles are masked and no screen or file text is in it.
- **Titles:** masked with `•••` for runs that look like secrets (`ghp_`, `gho_`, `sk-`, `xox[bp]-`, `AKIA…`, `Bearer …`, `password=…`, 32+ hex or base64 characters). This uses one shared scrubber, also used by the publish-only secret scan (§12.5). **Hypothesis:** a help, not a guard (same stance as the lookalike scan).
- **Limits:**
  - The snapshot is built once per model change, at most 10 a second, and cached as JSON. Copies that didn't subscribe are not redrawn.
  - Cut at 256 KB: 64 projects × 128 tabs; title 200 characters. Past that, `truncated: true`.
  - **Hypothesis:** within §21's 50 ms data-push budget with 30 agents. Measure it.
- **Can't be faked:** the data is Coral's. A mod can't write `workspace`, `focus`, `size` or `here`; `ModData.hostKeys` refuses them as data keys.

### 2.4 Per-tab data runs (the GitHub-integration case)

```json
// mod.json
"powers": { "runs": [ { "argv": ["gh", "pr", "view", "--json", "number,state,url", "{b:branch}"], "every": "60s", "cwd": "tab" } ] }
```

```ts
// view.tsx
export const data = { prs: { run: "gh pr view", parse: "json", each: "agents", values: { b: "$branch" } } };
// → prs: Record<tabId, PR | null>; runs.prs.tabs[tabId]: RunStatus
```

- `each: "agents" | "tabs"` runs the entry once per tab of the copy's project. There are at most 16 tabs, each run on the entry's own `every`.
- `$branch`, `$tab` and `$name` are filled by Coral from its own model, then checked by the slot's type as any value is (a `branch` slot refuses `+x`, `-x`, `$(…)`: **Fact**, the broker). A tab with no branch is skipped (`null`).
- `cwd: "tab"` runs in the tab's working folder, which must be one of two things:
  - the project's real folder;
  - a worktree whose `git rev-parse --git-common-dir` is the project's.
  
  The broker resolves it from the tab id; the mod never names a path. A tab in another project is refused.
- **Card:** the command row adds "in each agent's worktree".
- **herdr:** 1:1 with a loop of `exec("gh", …, { cwd: pane.cwd })`. herdr takes any folder. Coral runs only in the project or its own worktrees (control rule, named).

### 2.5 Fits the code

**New files:**
- `terminal/CoralTerminal/Parts/ModWorkspaceData.swift`: builds `workspace`, `focus`, `app` from `WorkspaceReading`, observed, cached, with the scrubber.
- `CoralKit/Sources/CoralParts/SecretScrub.swift`.
- `CoralKit/Sources/CoralParts/PartGuide+Workspace.swift`: field lists in the style of `agentFields`, and the `coral.d.ts` interfaces.

**Changed:**
- `UI/Parts/PartSurface.swift`: `size` via its geometry, rounded, at most 10 a second.
- `PartsManager.composed`: one provider hook, added in Lane 0.

**2.4 changes** `ModData.swift` (`each`), `ModDataFeed.swift` (fan-out targets), `PartBroker.swift` and `Manifest.swift` (`cwd: "tab"`).

### 2.6 Tests

- `ModWorkspaceDataTests`:
  - every project and tab appears, in sidebar order, with branch and worktree;
  - `ask` never carries a payload: a sample ask with a command in it, and the JSON is searched for it;
  - a title with `ghp_…` comes out masked;
  - `open` follows the copy's window, with two windows;
  - a copy that didn't subscribe is not redrawn on a model change (draw count);
  - the 256 KB cut;
  - field lists match `PartGuide` (the existing pattern of holding the guide to the data).
- `PartsManagerTests`: `size` reaches a block's copy and changes on resize. A pane, a slot and a floating copy each get the `project`, `here` and power project in the table.
- `PartBrokerTests`:
  - `cwd: "tab"` runs in a Coral worktree;
  - it refuses a tab of another project, a folder that is a different repo, and a worktree whose common dir differs;
  - `$branch` with `+main` is refused.
- `ModDataFeedTests`: `each` runs once per agent tab, honors the floor, and drops a closed tab.
- `PartCheckTests`: `subscribe: "workspace"` without `reads: ["workspace"]` is an error.
- **Size: M**, plus S for 2.4.

**As built (G2 fixes, 2026-11-15).** "Only one project showed" in both G2 mods had two causes, neither a card (**Fact:** `PartsGalleryG2Tests`, with the sample workspace and each mod's own `data` entries): `reads: ["workspace"]` alone asks no card, and both mods get all four sample projects and draw them. World of Codecraft's districts sit in a `Scroll` that its column shares with a row of buttons that also grows, so a window shows the first card (the run's `window-light.png`; the other three are in the tree, below the fold): the mod's own layout. The Crew Board was judged from `mods shot`, which gave a view no `workspace` at all, so the board fell back to the pane's three agents and drew one job; its agent then wrote that every project waits for a yes, which is wrong. `mods check` and `mods shot` now hand `workspace`, `focus` and `app` from the dev build's sample workspace (four projects, `PartsTool.sampleProvided`), built only for a view that subscribes to one of them and through the window's own `ModWorkspaceData.values` with the view's own entries (so `where` and `reads: ["workspace"]` hold as in the window); their output then says "Drawn with Coral's sample workspace (four made-up projects), not yours". The guide's line says `workspace` asks no card and holds every project at once.

## 3. K3 · Window actions from views

### 3.1 One registry

**Fact:** `CoralAction.Name` is the list ⌘K, keys and the CLI share (`CoralActions.swift`). `byName` already keeps `clipboard.write`, `server.stop` and `server.start` away from names.

Add `var fromViews: ViewTier { .free | .confirm | .never }` as an exhaustive switch, so a new action can't ship without a decision. A view's `action` / `run()` goes through:

```
ModWindowActions.run(name, args, copy, activation)
  → CoralAction(name:arguments:) → tier check → ask-up check → window of the copy → CoralActions.perform
```

`LayoutClicks.Change.actions` and the header, menu and notice routes stay as they are (**Fact**, `WorkspaceWindowController.swift:149`). The new path is tried after them.

### 3.2 The mapping

| herdr command (call sites) | Coral action | Tier | Note |
|---|---|---|---|
| pane.focus 1120, tab.select 564, pane.go 59 | `tab.focus {tab}`, `split.focus.left/right`, `tab.next/previous`, `tab.back/forward` | free | |
| space.select 863 | `project.switch {project}`, `project.jump`, `project.all` | free | |
| layout.select / show / hide / resize / toggle (2,600+), layout.switch 53 | built; `layout.use {layout}` | free | |
| agent.focus 357, agent.next / prev | built (L12) | free | |
| (setAgentOrder, 90 repos) | `agents.order {tabs: string[]}` (new) | free | what `agent.next` follows (herdr's own rule) |
| tab.new 673 (no argv) | `tab.new {project?, kind: "terminal"}`, `terminal.new`, `split.new` | free | |
| tab.new with argv / task | `runs` with `in: "tab"` (built), `agents.start` (K10) | power | |
| space.new 946 with folder | `project.add {folder}` (new arg) | confirm | 3.3 |
| tab.rename 348, space.rename 95 | `tab.rename {tab, name?}`, `project.rename {project, name?}` (names new) | free | with no name: today's inline rename |
| terminal.pin 168 | `tab.pin` | free | |
| tab.move 211, space.move 257 | `tab.move {tab, index}`, `project.move {project, index}` (new) | free | Undo toast, as moves have now |
| pane.zoom 98, pane.close 201 | `split.zoom`, `split.separate` | free | |
| tab.close 354, terminal.kill 71 | `tab.close {tab}` | free for an idle or done tab with no servers; else confirm | 3.3 |
| space.close 106 | `project.remove {project}` (new) | confirm | |
| window.minimize / maximize 194 / 193 | `window.minimize`, `window.zoom`, `window.fullscreen` (new) | free | |
| window.close 199 | `window.close` (new) | confirm if any agent is working or needs you | |
| app.settings 190 | `settings.open {section?}` (new) | free | |
| app.palette 92 | `search.open` | free | |
| mod.open 362 | `yours.show {view}`, `yours.open {view, as: "tab" \| "pane" \| "floating", props?}` (new) | free | |
| layout.set 80 | `layout.set {layout}` (new) | free, with Undo | writes the person's own version; held to every layout rule; never Coral's own (§10.5) |
| app.theme 39 | `look.appearance {light \| dark \| system}` (new); `look.theme {theme}` (2026-11-15: `coral`, `black` or a file of `themes/`); a layout's theme becomes the pick when `layout.use` switches to it | free | |
| terminal.peek 244 | none yet | n/a | recorded; L12 Show here is the nearest |
| `send:<text>`, hc send | `agents.send` | power (K10, D4) | |
| clipboard | `copy(text)` (3.4) | free on activation | not `clipboard.write` by name (Fact, stays) |
| open a URL | `url.open {url}` | power `opens: ["links"]` | 3.4 |
| `server.stop / start`, `layout.reset`, `recipe.save`, `tab.handoff`, `mod.command` of another mod | n/a | never | the way home and the person's own clicks stay theirs |

### 3.3 What asks

The confirm is Coral's own small card in the trust layer, naming the mod: "World of Codecraft wants to close Claude 1. It is working." with Close and Cancel. It is not drawn by the mod, and it arms like the consent card (**Fact**, the consent card's rules: armed 0.8 s after it is drawn in the key window; never answered by Return or Space).

It asks before:
- `tab.close` of an agent that is working or needs you, or of a tab with running servers (a tab in its own worktree already asks, **Fact**);
- `group.close` (asks already, **Fact**);
- `project.remove`;
- `window.close` with agents running;
- `project.add {folder}`.

**`project.add` from a view never carries a yes over** (security, new). The consent design's `extend` grants a mod in a new project with no card (**Fact**). Without this rule, a mod could add `~` as a project and widen its own reach. A project added by a mod's action is marked, and `extend` refuses that mod there.

### 3.4 Links and the clipboard (control rules, named)

- **`url.open`:** needs `opens: ["links"]` (ask once). The card row says "Open links in your browser". It turns amber with "Can read and send it out" when the mod also reads screens, files or transcripts, since a URL can carry what it read. Only http, https and mailto, only on activation, at most 1 per activation. §6 says free; this is a change (open). Opening an app stays `runs` (`/usr/bin/open -a …`).
- **`copy(text)`:** only on activation, once per activation, at most 64 KB. Coral's toast reads "Copied by Orrery: <first 40 characters>".
  - **Why:** `clipboardWrite` is kept from names so nothing can swap what the person is about to paste (**Fact**, `CoralActions.swift:93`). A press plus a toast that names the mod keeps that promise.
  - herdr copies freely, so this differs.

### 3.5 Fits the code

- **New:** `terminal/CoralTerminal/Parts/ModWindowActions.swift` (tiers, activation, rate, window of the copy, all-or-none layout batch, logging) and `terminal/CoralTerminal/UI/Trust/ModActionConfirm.swift`.
- **Changed:**
  - `Core/CoralActions.swift`: the new cases and argument forms, plus `fromViews`.
  - `UI/Window/WorkspaceWindowController.swift`: the `runsAction` closure ends in `ModWindowActions`.
  - `UI/Window/CommandList.swift`: new names show in ⌘K where `byName` allows.

### 3.6 Tests

- `ModWindowActionsTests`:
  - every `Name` has a tier (compiles exhaustively, plus a test that lists them);
  - `tab.focus` from a press runs; from `tick`, a data change, `onResult` or a pointer move it is refused and logged;
  - while an ask is up, a canvas-changing action is refused with the toast;
  - an array of three layout actions lands as one change, and one bad id changes nothing;
  - the 9th action of one press is refused;
  - an action runs in the copy's window with two windows open;
  - `server.stop` and `layout.reset` are refused by name.
- `ModActionConfirmTests` (the arming rules, as `ModConsentTests` does them):
  - closing a working agent shows the card, and Cancel keeps the tab;
  - an idle Terminal closes at once;
  - `project.add` from a view, then the same mod in that project: `extend` refuses and the card asks.
- `TrustLayerTests`: no file outside `UI/Trust` names `ModActionConfirm`.
- `CopyTests`: the toast names the mod; no copy without activation.
- `PartBrokerTests`: `url.open` without `opens: ["links"]` is refused, and so is a `file:` or `javascript:` URL.
- **Size: L.** Many actions, the confirm card, window targeting.

## 4. K4 · View state kept and shared

### 4.1 Shapes

- **Kept per copy:** `localStorage` (1.1).
  - Stored in `terminal.sqlite`, table `mod_store (mod, copy, key, value, updated)`. Back up keeps it (**Fact**: the database is what Back up copies).
  - The copy key is the block's `id` (`PartPlace.name`); the view's own copy is `_`. The guide says to give a block an `id`: **Fact**, a block with no id is known by its place and "taking out an earlier one hands the next its copy".
  - It reaches the runner as data `stored` (a host key) when the copy starts, so `getItem` reads synchronously.
- **Shared by every copy of one mod:** `setShared(key, value)`. Each copy reads it back as `data.shared[key]` or `shared(key)`. Kept across restarts in `mod_store` (under `~shared`), as herdr keeps it: **Fact** (2026-11-19), the Pulse gallery recipe says herdr persists `setShared` and its watchlist survives a restart; this line said "memory only" before. Every copy redraws, coalesced under the existing 30 a second. This is G2's minimap and selection.
- **Between mods:** channels (§8.6).

```json
// mod.json (parsed today, Fact)
"channels": { "publish": ["pr.selected"], "subscribe": ["agent.picked"] }
```

```ts
publish("pr.selected", { number: 412 })      // coral/host
// subscriber's data:
channels: Record<string, unknown>            // the last value of each subscribed channel, memory only
```

### 4.2 herdr, 1:1 and where it differs

- **1:1:** `localStorage` per copy (herdr: "each copy still gets its own … localStorage"); `shared` / `setShared` names.
- **Differs (control rule, named):** herdr's `shared` is seen by every mod. Coral's is one mod's. Between mods only through declared channels, so a mod installed later can't read what another keeps. A channel needs both sides to declare it.

### 4.3 Trust and limits

- **Quotas:**
  - `localStorage`: 1 MB per mod and 64 KB per value (§6's 1 MB, Hypothesis).
  - `shared`: 256 KB per mod.
  - A channel value: 64 KB, at most 10 a second per channel, latest wins.
  - Writes past a quota are refused and logged.
- **Forgetting:** removing the mod forgets its store, as it forgets consent (**Fact**, `PartsManager.remove`).
- **A channel is egress for the subscriber (privacy).** A subscriber with any egress power gets an amber card row: "Reads what other mods share on pr.selected, and can send it out". Otherwise mod A (no powers, reads screens) plus mod B (net) by one author would pass data out with no amber card.
- **Can't be faked:** a channel carries no powers (**Fact**, §8.6). Coral fills `stored`, `shared` and `channels`; a mod can't name them as data keys.

### 4.4 Fits, tests, size

- **New:** `terminal/CoralTerminal/Parts/ModStore.swift`, `terminal/CoralTerminal/Parts/ModChannels.swift`.
- **Migration:** `mod_store` in `Store/TerminalDatabase.swift`, added in Lane 0 with the K7 table. **Fact:** three tests list migrations by name (`TerminalDatabaseTests` ×2, `BackupTests`) and must learn it.
- **Tests:**
  - a value set in one launch is read in the next (a fresh manager over the same store);
  - two blocks of one mod see one `shared`;
  - another mod doesn't see it;
  - a channel reaches only a declared subscriber, and an undeclared publish is refused;
  - quotas;
  - removing the mod empties `mod_store`;
  - the card row for a subscriber with `runs`;
  - `setItem` inside `view()` throws.
- **Size: S to M.**

## 5. K5 · Key commands

### 5.1 Shapes

```json
// mod.json (parsed, not bound: Fact, Manifest.KeyCommand { title, suggested })
"keys": { "immersive": { "title": "Immersive view", "suggested": "ctrl+shift+i" } }
// keys.json (the person's): the command id is <mod>.<name>
{ "api": 1, "keys": { "world-of-codecraft.immersive": "ctrl+shift+i" } }
```

```ts
// each copy of the mod on screen:
onEvent("command", { name: "immersive" }, state, data)   // an activation (1.2): it may run(…)
```

- **Registry:** one new action, `mod.command {mod, name}`, with tier `never` from views. ⌘K lists each as "World of Codecraft: Immersive view". Settings › Keys gets a "Mods" section beside Coral's own. `keys.json` binds it.
- **Fact:** `keys.json` keeps ids it doesn't know as written (`ConfigFiles.swift`), so these survive an older Coral.

### 5.2 Conflicts

**The suggested key applies only when all of these hold:**
- (a) it isn't reserved: `ShortcutMap.reserved` (**Fact**: ⌘Q, ⌘C, ⌃C, ⌃D, ⌃Z, ⌃1 to ⌃9 …), the reset key ⌃⌥⇧Esc (`ResetKey`, **Fact**, checked first in `handleKey`), the trust layer's ⌘↵, ⌥⌘↵, ⌘⌫ and Esc, Tab;
- (b) no Coral shortcut holds it now;
- (c) no other mod holds it (the one that had it first keeps it);
- (d) it isn't a plain ⌃ + letter or an ⌥ + letter or digit (herdr: programs rely on those; ⌥ types characters on a Mac).

**What the person can do:**
- The person may bind (b) to (d) on purpose in Settings or `keys.json`. A clash gets a note on the row, as today.
- (a) never binds, even in `keys.json`.
- A key that didn't apply is said once in the mod's `.log` and on its Settings row.

**When it reaches the mod:**
- Delivered to copies on screen only (herdr: "reaches shown copies only"). Nothing is sent when none shows.
- Never while a trust card, a Coral sheet, secure input or Coral's search box is up.
- It is looked up after Coral's own shortcuts in `handleKey` and before the terminal, so a bound key is not typed into the program.

### 5.3 herdr, 1:1 and where it differs

- **1:1:** a mod command bound to a key, `nextCommand()` as the `command` event, shown copies only.
- **Differs (control rule, named):** a suggested key never takes a program's keys (herdr leaves that to the agent's judgment). The reset key can't be bound.
- **Format, not capability:** herdr's sections (`global`, `layout:`, `terminal`, `mod:`) and prefix chords are not in this step. Coral's `keys.json` maps a command to keys (F.7).

### 5.4 Fits, tests, size

- **New:** `terminal/CoralTerminal/Parts/ModKeyCommands.swift` (registry, conflicts, routing).
- **Changed:** `UI/Settings/ShortcutsPage.swift` (Mods section), `UI/Window/CommandList.swift`, `Store/ConfigFiles.swift` (validation of mod ids), and the one call in `handleKey` (Lane 0 places it).
- **Tests (`ModKeyCommandsTests`):**
  - the suggested key applies when free and is refused when reserved, held by Coral, held by another mod, or a plain ⌃ letter;
  - `keys.json` beats the suggestion;
  - ⌃⌥⇧Esc in `keys.json` never binds;
  - the key reaches shown copies only and none while a trust card is up;
  - the ⌘K row runs it;
  - the command event may run a layout batch (G2's immersive);
  - removing the mod frees the key;
  - a title with "Allow" is not listed (lookalike rule).
- **Size: M.**

## 6. K7 · Files

### 6.1 Shapes

```json
// mod.json
"powers": { "reads": ["files"] | ["files:docs/**"], "writes": ["files"] | ["files:notes/**"] }
```

```ts
export const data = {
  readme: { file: "README.md", parse: "text" },               // in the project
  notes:  { file: "notes.json", in: "data", parse: "json" },  // the mod's own data folder: free
  docs:   { list: "docs/*.md" },                              // [{ path, size, modified }]
  src:    { watch: "src/" },                                  // { seq, paths: string[] } on each change
};
// coral/host (1.1): readFile, writeFile (expected = herdr's), watchFolder/unwatch, pickFolder
// on any node:
//   onDrop: "dropped"         → onEvent("dropped", { files: [{ id, name, size }] })   readable as in: "dropped:<id>"
//   dragFile: "src/app.ts"     a file the person can drag out (to Finder or a terminal); project or data folder only
```

**Where a file may be:**
- `project`: the copy's project, links resolved and still inside (the broker's path rules, **Fact**).
- `data`: `~/Library/Application Support/Coral Terminal/ModData/<id>/`, 0700, opened without following links. This closes an open point of the broker design and §12.4's "mod's own data folder".
- `picked:<id>`: a folder the person chose in the system picker (kept per mod in `mod_picked`, listed in Settings › Mods).
- `dropped:<id>`: dropped files, readable for 10 minutes.

### 6.2 herdr, 1:1 and where it differs

- **1:1:** read, write with `expected`, watch, pick a folder, drop in, drag out; `appHome()` is the data folder.
- **Differs (trust rules, named):**
  - herdr reads anything in home and writes under its own folder. Coral reads only the project (with the card), the mod's own folder, and what the person picked or dropped.
  - Coral never reads or writes `.env*`, `.git/`, `*.pem`, `*.key`, `id_*`, `.ssh/`, `.aws/`, `.npmrc`, `.netrc` (§6: "never dotfiles like .env").
  - Writes never set an execute bit and never write through a link.
  - Writes never touch what runs code or steers an agent: `.claude/`, `.mcp.json`, `CLAUDE.md`, `AGENTS.md`, `.husky/`, `.vscode/`, `.github/`, `.git/hooks`, `Makefile`-style hook files; a `**` never crosses a hidden part (Lane 0 review, 2026-11-14; Lane E holds it with tests).
  - Text only (UTF-8, no NUL), 1 MB per read, 8 MB a minute per mod. At most 16 watches per mod, changes coalesced to 250 ms, `.git/` never reported.

### 6.3 Card and trust

- `reads: files`: "Read this project's files" (**Fact**: the row exists), amber "Can read and send it out" with any egress (**Fact**: the rule exists).
- `writes: files`: "Change this project's files" (**Fact**: the row exists), amber, since a changed `package.json` runs on the person's next install.
- Globs are shown as written.
- The data folder, picked folders and dropped files need no card: the person chose each one (the macOS powerbox idea).
- Every project read and write goes in `power_use` with path and bytes, never the contents.
- **Can't be faked:** files are opened only by the app's broker, never the runner (**Fact**: the runner has no file access).
- Picking `/`, `~` or `~/Library` is refused with words.

### 6.4 Fits, tests, size

- **New:**
  - `terminal/CoralTerminal/Parts/Broker/ModFiles.swift` (scope, read, write, list, refusals; reuses `FileOpenCheck`'s real-type checks and the broker's path resolver);
  - `terminal/CoralTerminal/Parts/ModFileFeed.swift` (data entries and watches, in the style of `ModDataFeed`);
  - `UI/Parts/PartDrop.swift` (drop in, drag out).
- **Migration:** `mod_picked` (Lane 0).
- **Tests (`ModFilesTests`):**
  - reads inside the project pass; `../`, an absolute path, a link pointing out, `.env`, `.git/config` and `id_rsa` are refused;
  - a glob grant refuses outside its glob;
  - `writeFile` with a stale `expected` fails with the current text;
  - a write never makes a file executable and never follows a link;
  - the data folder needs no grant and goes with the mod;
  - a watch reports a change within 500 ms and never `.git/` (**Hypothesis**: the number);
  - a picked folder outside the project reads, and `~` is refused;
  - a dropped file reads, then expires;
  - `dragFile` refuses a path outside;
  - `power_use` holds paths, never contents.
- **Size: L.**

**As built (Lane E, 2026-11-14).** Where it differs from the above, and what it adds:

- **Files.** `Parts/Broker/ModFiles.swift` (rules, descriptor IO, `mod_picked`, the broker's `file.read`, `file.write`, `folder.pick`, drops and drags), `Parts/ModFileFeed.swift` (`file.watch`, `file.unwatch`, the `file`, `list` and `watch` entries as a data provider), `UI/Parts/PartDrop.swift`, `CoralParts/PartGuide+Files.swift`, `ModFilesTests` (16). Small shared steps: `PartsManager.observeCopies` (`synced`, `restarted(copy)`, `removed(mod)`; told from `syncFeeds`, a load, a block started or dropped, a failure, a removal), `PartBroker.noteFiles` (the power log, refusals through `refuse` so they count toward the pause), `PartHost.modName`, `dropFiles`, `dragFile`, `onDrop` and `dragFile` in `PartCheck.boxProps` and the guide's box props, `PartDrop` in `PartBox`.
- **Opening.** Every file is opened by descriptor, each folder from the one above with `O_NOFOLLOW`: a project read resolves links first and must stay inside (checked on the given path and the resolved one, deny list and glob both), then walks the resolved parts, so a link swapped in after the check fails. The data folder and every write follow no link at all. `FileOpenCheck` is not reused: it allows only its six kinds by extension; files here take its rules for text (UTF-8, no NUL) and its plain-file and executable checks, written for descriptors.
- **Names.** Compared folded: composed, full case folding (the Kelvin sign is `k`, the long s `s`), full width as plain, characters that draw nothing taken out. So `.ENV`, `ｉｄ_rsa`, `tls.\u{212A}EY` and `.e\u{200B}nv` meet the rules of `.env`, `id_*` and `*.key`.
- **Stricter than written (decided here):** a write never touches **any hidden part** (the spec's list is all hidden but `CLAUDE.md`, `AGENTS.md` and Makefile; a hidden tool config like `.prettierrc.js` runs code too). Never written by name: `CLAUDE.md`, `CLAUDE.*.md`, `AGENTS.md`, `GEMINI.md`, `Makefile`, `GNUmakefile`, `justfile`, `Rakefile`, `Taskfile.yml`, `lefthook.yml`. A file that can be run, or that has other names (a hard link, which could be `~/.zshrc`), is never written. A write goes to a 0600 temp file renamed over the old one; a new file is 0644, an old one keeps its read and write bits. Folders missing on the way are made (0755 in a project, 0700 in the data folder).
- **Results.** `readFile`'s `onResult`: `{ ok: true, path, value, size, truncated }`, `value` by `parse`. An event's values are at most 256 KB (`RunnerLimits.stateBytes`), so at most 192 KB of text rides in it (`truncated`); JSON larger than that is refused, never cut. A `file` data entry carries up to `ModData.valueBytes` (512 KB). `writeFile`: `{ ok: true, path }`, or `{ ok: false, error, current }` for a stale `expected`. `expected: null` and a missing `expected` are the same (the module sends `null` for both): no check. `pickFolder`: `{ ok: true, id, name }` (the same id for a folder picked before) or `{ ok: false, error }` (cancelled, or refused with words).
- **Picked.** Refused: `/`, home and every folder that holds it, `~/Library` and inside it, `/System`, `/Library`, `/etc`, `/var/db`, `/var/root`, `/var/log`, `/usr`, `/bin`, `/sbin`, `/dev`, `/cores`, `/Applications` and inside them (as real paths: `/etc` is `/private/etc`), and any path with a denied part. Each use resolves the stored path again and refuses when it is no longer that real path. Read only. Not built: the list in Settings › Mods (it needs a design first).
- **Dropped.** Plain files of at most 1 MB, no link, nothing on the deny list (a person's own `id_rsa` dropped on a mod is refused too), at most 32 a drop and 64 kept a mod; each read checks the file is still the dropped one (device and inode). The drop is a `press` (section 1.2, as a row dropped). Read only; in `readFile` the path is ignored, `in: "dropped:<id>"` names it.
- **Drag out.** `dragFile: "src/app.ts"` (project) or `"data:notes.md"` (own folder): a plain file the mod may read there (a project's needs `reads: files` over it and the person's yes; reversed from "no power" in the second review round), no hard link, nothing denied, never a kind that runs when opened. The picture under the pointer is Coral's own, with the file's real name, never the mod's drawing. A project drag is in the power log as `drags.files`.
- **Watches.** One FSEvents stream a watch, the paths gathered 250 ms and told once as `onEvent(onChange, { id, paths, truncated })`, at most 200 paths. Never `.git`, denied names, Coral's own temp files, or what the mod's read glob doesn't cover. A watch ends on `unwatch`, when its copy starts over (`observeCopies`), when the copy's project changes, and when its yes is gone; an id at or under the copy's last one is a runtime that started over unseen (a whole-runner reload), and ends the copy's earlier watches. 16 a mod, `watch` entries included. Measured in the test: under 500 ms from the write to `onChange`.
- **Data entries.** Read while a copy shows in a project with its gate open; re-read 250 ms after a change under their folder (`seq` up for a `watch` entry); `null`, `[]` or `{ seq: 0, paths: [] }` until read and when refused, with a line in `.log`. Their reads are in the power log at most once an hour each.
- **Limits.** 1 MB a read or a write; 8 MB a minute a mod, reads and writes together, each call costing at least 4 KB (so empty writes and refused reads are held too); the data folder at most 64 MB and 2,000 entries; a list looks at 5,000 entries and hands back 500, 12 deep; a watch looks at 5,000 paths of an FSEvents batch and keeps 1,000 (`truncated`).
- **Review round (same day).** An independent security read found: a feed's changed paths shared across mods (fixed: each feed keeps its own); a stale `expected` handing back the file to a mod with a write grant only (fixed: `current` only when it may read it, at most 192 KB, counted against the minute); empty writes free and the data folder unbounded (fixed above); a large install under a watch able to stall the main thread (fixed above); a picked folder's watch not re-checked (fixed: every place but `data` is resolved again before each report). Also: reads now refuse `.mcp.json` and `.claude` too (they often hold an agent's tokens), stricter than the spec's list. Kept by decision: `dragFile` needs no power. The folder picker goes through `TrustSheets.run`, and the highlight's colors are theme tokens (`Theme.dropTint`, `dropOutline`, `dropPill`, `onDropPill`); the pill is #0066D6 so its white words read at 5.3:1.
- **The data folder** is `ModData/<id>/` in the app's support folder (a dev build's own), made 0700 and refused when it or `ModData` is a link or another user's. It goes with the mod on the same removal as `mod_store` (`PartsManager.remove`, also when a mod's folder is renamed).
- **Second review round (code and security, 2026-11-14).**
  - **Roots.** A project whose real folder is `/`, the home folder or one that holds it (Coral's Home project is the home folder), `~/Library` or below, or a system folder is never a root for a mod's files: `ModFileRules.rootRefusal`, also called from `PartBroker.prepare`, so a mod's commands never run there either. Since V1.6 (security audit) every root, a project's too, is also refused when it is a hidden folder of home (`~/.claude`, `~/.ssh`, `~/.config/gh`) or has a secret's name on its path: the deny lists look only below the root, so `~/.claude` as a project let a mod write `settings.json`. Agents' worktrees under `.claude/worktrees` are refused with it (decided 2026-11-18). A view's `project.add` can't offer such a folder either. Picking adds `/private/var/folders`.
  - **Deny lists, wider.** Never read: a name ending `.env`, `.dev.vars`, `.yarnrc.yml`, `.pypirc`, `.git-credentials`, `.pgpass`, `.htpasswd`, `.kube`, `.docker`, `.gnupg`, `.claude.json`, `.codex`, `.gemini`, `.continue`, `.vscode/mcp.json`, `.cursor/mcp.json`, `terraform.tfstate*`, `*.tfvars`, `credentials*`, anything with `secret` in it, `serviceAccount*.json`, `*.ppk`, `*.asc`, `*.p12`, `*.pfx`, `*.jks`, `.secrets`, `.boto`, `.s3cfg`, `.sentryclirc`. Never written besides: `opencode.json(c)`, `crush.json`, `AGENTS.override.md`, `AGENT.md`, `CRUSH.md`, `QWEN.md`, `WARP.md`, `GEMINI.md`, `lefthook*`, `Jenkinsfile`, the CI files (`azure-pipelines.yml`, `bitbucket-pipelines.yml`, `appveyor.yml`, `buildspec.yml`, `cloudbuild.yaml`), `netlify.toml`, `vercel.json`, `mise*.toml`, `devbox.json`, `*.code-workspace`, and kinds that run when opened (`.terminal`, `.command`, `.tool`, `.webloc`, `.fileloc`, `.inetloc`, `.scpt`, `.workflow`, `.app`, `.pkg`). A plain `files` read covers visible files only; a hidden folder is reached by naming it, `files:.storybook/**` (the manifest check now takes a hidden part written out in full, never with `*` or `?`, and never `.env*`, `.git`, `.ssh`, `.aws`, `.gnupg`).
  - **Hardening.** `expected` needs a read grant over the file (no way to test guesses at a file it can't read). A read refuses a file with other names (a hard link). Every file the broker writes carries `com.apple.quarantine`. The pause holds for the data folder, picked folders, drops and picks. The data folder is kept by the mod's storage key, its id and, when it has an author, a mark of the author (`ModData/notes~a1b2c3d4e5f6/`); a picked folder's row keeps the mod's id (so Lane C's sweep at launch of mods gone while Coral was closed finds it) with the mark in front of the picked id (`a1b2c3d4e5f6/p1`). So another author's mod later given the same id inherits nothing; removing a mod removes every author's under its id.
  - **Names.** The pill and VoiceOver say the mod's name plain and cut to 60 characters, and never an app's or Coral's ("Finder", "Coral …", "System Settings" become "a mod").
  - **Feeds.** A copy's runtime starting over restarts its entries; an edit's first draw gets the entries' placeholders (`PartTrial`), so `docs.map` works from the first draw and the guide no longer says `docs ?? []`. A data entry's refusals never count toward the pause and its power-log lines are coalesced by outcome, kept across restarts. A read the minute's budget holds back is retryable: the entry keeps its last value and is read again when the minute is over. A batch of changes is filtered once per root and matched to each entry's path as the disk has it (case and links resolved); the reads run off the main thread. `readFile` parses with `ModData.value` (so `lines` splits `\r\n` as run entries do) and its 192 KB is measured as JSON.
  - **Highlight.** Built only while files are over the node (an always-there overlay would group the mod's area for VoiceOver, as in K6).
- **Drop highlight.** The pill names the mod ("Drop into Notes inbox"); under 120 × 40 pt only the outline shows.

## 7. Screen reading (the 2026-11-14 decision)

### 7.1 Shape

```json
// mod.json
"powers": { "reads": ["screens"] }
```

```ts
export const data = {
  screens: { screen: "agents" | "tabs" | "open", lines: 40, every: "2s" },   // lines 1..200, every ≥ 2s
};
// screens: Record<tabId, { text: string; lines: number; at: string; cut: boolean } | { error: string }>
// a refresh: { action: "data.refresh", args: { key: "screens" } }  (live data's)
```

### 7.2 Rules

From the decision (**Fact**, plan Decisions 2026-11-14 (a)):
- Card row "Read this project's terminals", amber with "Can see anything shown there, including secrets".
- Only the granted project's own tabs, text only, every read in the power log, taken back in Settings › Mods (D3, not built).
- **Fact:** today's row says "See your terminals' screens" (`ModConsentText.swift:110`). It changes to the decision's words.

Coral's own:
- **Scope:** only tabs of the copy's project (the same gate as powers, `projectOf[copy]`), never another project, even in All. A tab id from another project is an error, not data.
- **Hidden:** a tab whose terminal is in secure input (a password being typed) returns `{ error: "hidden while a password is typed" }`.
- **Hypothesis to confirm:** a tab under T6.1's Production mark is not read either.
- **Text only:** control and format characters taken out but `\n` and `\t`; no colors, cursor, selection or pictures. 32 KB per tab, 16 tabs a read.
- **When it runs:** only while a copy shows, with a yes, the Mac awake (the live-data feed rules).
- **Logging:** `power_use` gets `reads.screens` per read with tab count and bytes, coalesced as the broker does; never the text.
- **Not scrubbed:** scrubbing would promise a safety the amber line says isn't there.
- **Still blocked:** typing into a terminal and answering an ask (§6 never). Reading does not open either.
- **Superseded:** §12.1 listed `reads.screens` as "ask each first use (per tab)". The decision makes it per project on the card. Mark §12.1 as superseded (**to confirm**).
- **Differs from herdr (trust rules, named):** herdr's `hc read` reads any terminal on any machine with no ask. Coral reads only the granted project's tabs, asks on the card, and logs every read.

### 7.3 Host and runner path

**The path:** `ModScreenFeed` (app) → `ScreenReader` (app, `Parts/Broker/`) → the tab's `SurfaceView`.

- **Fact:** `SurfaceView.viewportText()` reads the visible screen through `ghostty_surface_read_text` (`UI/Chat/SurfaceView+ScreenText.swift`).
- **Hypothesis:** N lines of history come from the same call with `GHOSTTY_POINT_SCREEN` and a top row offset. Verify against the pinned Ghostty.
- **Hypothesis:** a tab never drawn in this launch has no surface and answers `{ error: "not drawn yet" }`.
- **Open:** whether the PTY host can serve scrollback instead.

The runner gets only the text the feed puts into the copy's data; it never names a surface. The project check happens in the app before any read.

### 7.4 Tests, size

- **Tests (`ScreenReaderTests`):**
  - a sample tab's text arrives without escapes;
  - another project's tab is refused even when the window shows All;
  - secure input hides it;
  - no read without a yes;
  - the every-floor;
  - the 32 KB cut;
  - `power_use` has counts and no text (searched for a planted word).
- **`ModConsentTests`:** the new words and amber.
- **`PartCheckTests`:** a `screen:` entry without `reads: ["screens"]` is an error.
- **Size: M.**

## 8. A view tick timer

**Fact (in flight, live data):** `export const every = "1s"` gives `onEvent("tick", { at })`, floor 1 s, no power. It ticks only while a copy shows and never while the Mac sleeps.

**If it lands as is, nothing here is needed.** If live data drops it, Lane 0 adds exactly that.

- **Differs from herdr (energy control, named):** herdr's timers keep running while a copy is hidden ("poll gently"). Coral's stop (§21's zero idle wakeups).
- **Hypothesis:** sub-second animation stays `loop`, `transition` and K6's text frames, never a tick. herdr's own guide says the same ("Animate natively, never with a timer").
- `tick` is not an activation (1.2).

## 9. Guide change for recipes (G2)

**Fact:** `PartGuide.swift:699` says "Make only what was asked. Leave every other folder here as it is." and `:831` says "History. There is no undo for your edits yet. Keep changes small." The skill repeats the first (`:1062`).

**Change:**

1. Keep "Make only what was asked" for scope. Add right under it:

   > **A recipe or a picture is the whole ask.** When you are given a `RECIPE.md`, a gallery entry or a picture to match, everything it names was asked: every piece, place, state and size. Make each one before you stop. Then go down the recipe line by line against your `mods shot` and the window, and tell the person each line that Coral can't do yet (the section "Not in this build yet"), never leaving one out in silence.

2. Replace "Keep changes small." with: "When you change a mod that already works, change what was asked and leave the rest as it is."
3. The skill gets the same first sentence.

**Tests:**
- `PartGuideTests`: the guide and the skill say both.
- **G2 rerun:** the Sonnet pilot on World of Codecraft's recipe, scored by the recipe's pieces made (a checklist from its RECIPE.md). Before: one strip in 79 s (**Fact**). Done when it builds the districts, rails and canvas.

**Size: S.**

## 10. Build order and lanes

### 10.1 Order (greedy curve, "core, made")

| Step | After | Made |
|---|---|---|
| Live data lands | K1 | 16 |
| Lane 0 seams | nothing a person sees | 16 |
| Lanes A, B, C together | + K2, K3, K4 | 101 (22 and 53 on the way: K2 and K3 alone do little) |
| Lane E | + K7 | 183 |
| Lane D | + K5 | 295 (D alone after K4 gives 154; E alone gives 183, so E first if only one person) |
| Lane F | + screen reading | 309 |
| Next, outside this spec | K9 notifications | 401+ |
| | K10 agents send and start (D4 first) | 505+ (550 with screens) |
| | K6 polish (the draw-gaps lane, parallel throughout) | every-tag curve 100 → 209 |

Lane G (the guide) rides in Lane 0, so every later G2 run uses it.

### 10.2 Lanes and the files each owns

No two lanes share a file. Lane 0 takes every shared seam once.

**Lane 0 · Seams** (waits for live data on main; S to M; one session plus reviews)

- **Runner:**
  - `terminal/coral-parts/qjs_engine.c`: the native effect collector;
  - `terminal/coral-parts/HostModules.swift`: `coral/host`, global `localStorage`;
  - `terminal/coral-parts/PartRuntime.swift`: the `data` argument to `onEvent`, effects in the reply, `view()` refuses them;
  - `terminal/coral-parts/PartsRunner.swift`;
  - `terminal/PartsShared/RunnerMessages.swift`.
- **App:**
  - `terminal/CoralTerminal/Parts/PartsManager.swift`: a provider list for `composed`, an effect dispatcher to handlers by kind, the activation flag on events, the copy-to-window map, floating copies take the open project;
  - `terminal/CoralTerminal/UI/Window/WorkspaceWindowController.swift`: one `ModWindowActions` call after the existing routes, one `ModKeyCommands` call in `handleKey`;
  - `terminal/CoralTerminal/Core/CoralActions.swift`: only `fromViews` with every current name's tier; new names come in Lane B.
- **Shared files, done once:**
  - `CoralKit/Sources/CoralParts/ModData.swift`: new host keys `size`, `here`, `stored`, `shared`, `channels`, `workspace`, `focus`, `app`;
  - `Manifest.swift` and `ManifestCheck.swift`: `reads: workspace | files:<glob> | screens`, `writes: files:<glob>`, `opens: links`, `cwd: "tab"`;
  - `terminal/CoralTerminal/Parts/Broker/ModConsentText.swift`: every new row and amber line;
  - `terminal/CoralTerminal/Store/TerminalDatabase.swift`: migrations `mod_store` and `mod_picked`, plus the three migration-list tests;
  - `CoralKit/Sources/CoralParts/PartGuide.swift`: an extension point so each lane's text and `.d.ts` live in its own `PartGuide+X.swift`, plus section 9's lines;
  - `PartCheck.swift`: the powers scan knows `subscribe` and the `file`, `list`, `watch` and `screen` entries.
- **Stubs:** empty files for every lane below, registered.

**As built (Lane 0, 2026-11-14).** Where it differs from the list above, and what each lane uses:

- **Runner.** `coral/host` takes its two natives (`effect(kind, args)`, `read(section, key)`) from `coral/host-native`, a C module the engine makes itself: nothing of it sits on the global object. A native global `localStorage` has `getItem`, `setItem`, `removeItem` and `keys` only. `getItem` reads `stored` from the call's own data (view's props, onEvent's 4th argument) and, inside an event, what that event set or removed first; values are strings, as the browser's. Every act outside `onEvent` throws: in `view()` "view only draws", at a module's top level "only inside onEvent". At most 64 acts and 2 MB of them as JSON per event (the count checked again after a mod's own `toJSON`). A call that throws drops its acts in the engine, and the promise jobs it left run out right there with no acts, on a 10 ms clock, never inside the next call. `onEvent`'s data is what `view()` last drew with, kept by the runner; the app sends none (no data on every pointer move).
- **Kinds** (`HostActs.kinds` in `RunnerMessages.swift`, one list for the module and the dispatcher; a test holds the runner's output to it): `run`, `copy`, `folder.pick`, `store.set`, `store.remove`, `shared.set`, `channel.publish`, `file.read`, `file.write`, `file.watch`, `file.unwatch`. Which need a person is `ModActivationRules` (below): `file.write` needs one unless `in` is `"data"`. Each act's values are checked against its kind's shape (`ModEffectShape`: its own keys, of their types, names 1 to 64 characters, ids 1 to 32) before any handler sees it. `watchFolder` returns `w1`, `w2`, … made in the runner; a watch is known by its copy and id (`ModEffectShape.watchKey`), and a runtime restarted after a failure counts from `w1` again, so Lane E drops a copy's watches when it restarts.
- **Dispatcher** (`PartsManager.handle(kind) { effect, context in … }`, types in `Parts/ModHost.swift`): each lane registers in its own file's `register(_ manager:)`, all called from `ModLanes.register`. `PartsManager.admit(effect, context)` refuses before a handler sees it: values not the kind's; a kind that needs a person from no activation, from an activation of a kind that may not do it, from a stale press, or past the activation's budget. With no handler: "not in this build yet". A refusal stops the rest of that kind in the event. Refusals go to the mod's `.log` once per copy, kind and reason every 10 s, with a count of those held back. `context` carries the mod, the copy, the event, `activation` (a `ModActivationGrant`), the project, the window, the manifest, `stale` and `answer(event, payload)` for an `onResult` (only to the same version and project; never an activation).
- **Activation** (section 1.2), declared by the view that took it through `PartHost.activate(signal, kind)`, never inferred: `press` (a button, a toggle, a select, a row dropped), `menu` (a menu item), `submit` (Return in a field), `key` (a key with the keyboard, not held down; a row moved by keys), `command` (`PartsManager.sendCommand`), `pointerDown`, and `pointerUp` for an up on the same node within 500 ms, sharing the down's budget so a gesture counts once. Not activations: a keystroke's `onChange`, a wheel step, any sheet's answer (a mod can raise one by itself, under the pointer or before the keys), a key held down, a pointer move, drag or leave, focus, ticks and `onResult`. **The table** (`ModActivationRules`, tested): what opens, switches or moves focus (`CoralAction.Name.opensOrMoves`, an exhaustive switch; `url.open`; `folder.pick`; an unknown name) only from `press`, `menu`, `command` or `pointerDown`; the rest of `run`, `copy` and a project file write from any activation; the other kinds from none. Budget per activation: 8 `run` (a `url.open` counts as one), 1 `copy`, 1 `url.open`, 1 `folder.pick`. `stale`: the tree was drawn for another project than the copy's now, or the press came from a surface of another project or window than the copy's (captured when it was received, checked when its acts are decided); a floating copy's and a block's surface pass their window and project.
- **Providers** (`PartsManager.provide(ModDataProvider(version:values:))`): no `keys` field; what a provider may fill is worked out per copy (`PartsManager.providable`): `size`, `here`, `stored`, `shared`, `channels`; `workspace` and the copy's subscribe key for it only when it subscribed and declared `reads: ["workspace"]`; `focus` and `app` only when subscribed; its other subscribe keys and its lane entries' keys; never what the surface hands a view or a run's key. Nothing of any provider for a copy that is off or can't run in its project. `version(copy)` is read on every draw; the cache is keyed by it and by the version of the mod that loaded, and an edit's trial composes without the cache. `providedDataChanged(copies:)` draws again only the copies on screen whose data changed. `modCopy(name)` and `shownCopies` give what a provider needs.
- **Window of a copy** (section 1.3): `PartsManager.window(ofCopy:)`, the `ObjectIdentifier` of the window's `WorkspaceUI`; blocks, headers, menus, notices and floats from `holdBlocks` (the window that said so last; a window that lets go hands it to another that still holds it), a slot's or pane's own copy from `appeared(_:window:)` and `disappeared(_:window:)`, counted per window, so a closed window hands it to one still showing it or to none. `WorkspaceWindowController.holding(copy:)` resolves it. A floating copy now takes the window's open project, so a floating mod with powers is asked about like any other.
- **Seams in the window.** A press's `action` that the window's own routes and the powers didn't take is admitted as a `run` of that name and handed to `ModWindowActions.run(action, context:)`, with the same context and budget as `run(…)` from `onEvent` (moved from the window's closure into `PartsManager` for that). `ModKeyCommands.handle(event, in:, typing:)` sits after Coral's own shortcuts in `handleKey`, before the `typing` return, so Lane D decides about text fields. Both stubs refuse everything.
- **`fromViews`.** Every current name has a tier. Not in section 3.2's table, decided here (Lane B may narrow, never widen): `tab.reopen` never (it starts an agent again: K10's), `server.open` never (a link: `opens: ["links"]`), `layout.clone` and `layout.add` never (writes or reads a layout file), `group.branch`, `layout.choose`, `yours.pick` and `yours.ask` free.
- **Coral's own servers list as a file (decided 2026-11-16).** This rule stands: no view stops, starts or opens a server on its own press. The list Coral ships as a bundled mod (`Resources/Mods/servers`, `PartsManager.isBundled`) is Coral's own code, signed with the app, and its presses run as the native list's clicks did. A person's edited copy of it is a mod like any other: its press may only bring up Coral's own confirm card naming the server, and the person's click on that card runs it. It was weighed twice and kept.
- **`mod.json`.** `reads: workspace` alone asks nothing (`PartPowers.asksConsent`; `PartPowers.free`); with another power the card names it as a quiet row. `files:<glob>` for `reads` and `writes`: relative, letters, digits and `- _ . / * ?`, no `.` or `..` part, no hidden part, no `//`, at most 200. `cwd: "tab"` only for a run that ends in the background, and the broker still refuses it until Lane A2. `opens: ["links"]`.
- **Card** (`ModConsentText`). Workspace "Sees your projects and tabs", quiet. Screens "Read this project's terminals", amber "Can see anything shown there, including secrets" always. Links "Open links in your browser", amber "Can read and send it out" when the mod reads screens, files, transcripts, git or servers; a link counts as a way out, so with it a files or transcripts read is amber and "Use the internet" is never under It can't. Files rows show the glob as written; a write is amber "Changed files can run code (scripts, hooks, agent settings)" (**open**).
- **Data.** `ModData.Read.others` holds the `file`, `list`, `watch` and `screen` entries for Lanes E and F; they are no longer dropped as unknown, and can't take a provided key. `ModData.hostKeys` stays the surface's keys: a run entry from before named like a provided key (`size`) keeps running, its log says Coral's value never reaches it and how to rename it, and no provider fills that key for it.
- **Check.** `subscribe: "workspace"` needs `reads: ["workspace"]`; `focus` and `app` need nothing. A `screen` entry needs `reads: ["screens"]`; a `file`, `list` or `watch` entry needs `reads: files` (or a glob) unless an `in: "data"`, `picked:` or `dropped:` sits on the same line (a help, not a guard). `import … from "coral/host"` is accepted. `opens: ["links"]` is never called unused; narrowed file grants say "never used" once.
- **Guide.** `PartGuide.Section` (`markdown`, `notYet`, `types`, `hostNames`) in each lane's `PartGuide+<Lane>.swift`; the "Not in this build yet" lines that belong to a lane moved into its file, and a line lists the `coral/host` names still refused. Section 9's lines as written. `coral.d.ts` declares `coral/host`, the global `localStorage` and `Coral.OnEvent` with its four arguments. The guide's size budget in its tests rose by 7 lines and 1.6 KB.
- **Migrations.** `mod_store (mod, copy, key, value, updated)` keyed by mod, copy and key; `mod_picked (mod, id, path, picked_at)` keyed by mod and id.
- **Hardened besides.** The broker refuses `cwd: "tab"` in its own words until Lane A2 (`PartBroker.cwdRefusal`), never running it in the project. Removing a mod forgets its `mod_store` and `mod_picked` rows (`ModPowerStore.forgetKept`, from `PartBroker.forget`); taking a yes back keeps them. Lane E re-checks a picked folder's real path each time it uses it.
- **Not done here** (each lane's to add, or a small shared step before it): a `CommandList` provider for Lane D's ⌘K rows (rows are keyed by `CoralAction.Name`, so it needs `CommandItem` and `SearchPanel` changed; not in Lane 0's brief); the channel subscriber's amber row (section 4.3), which needs a consent key in `ModPowerStore` (Lane C); `url.open` needing `opens: ["links"]` in the check's action table (Lane B).

**As built (Lane B, 2026-11-14, with its review round).** Where it differs from section 3 and what Lane D uses:

- **Names.** New: `tab.move {tab, index}` (clamped to the list), `agents.order {tabs?}` (a window's order for `agent.next`, herdr's `setAgentOrder`; empty or left out clears it; ids up to 128 characters), `window.minimize`, `window.zoom`, `window.fullscreen`, `window.close`, `settings.open {section?}`, `look.appearance {appearance: light | dark | system}`. New arguments: `tab.new {project?, kind?}`, `tab.rename {tab, name?}`, `project.rename {project, name?}`, `project.add {folder?}` (a whole path). Arguments come by the names `CoralAction.Name.arguments` lists; the layout's five keep herdr's (`{ id }`, `{ id, px }`). An unknown key is refused.
- **Not built** (each needs a person's feature Coral doesn't have yet, so a view would get what a person can't do): `project.remove`, `project.move`, `yours.open {as}`, `layout.set`. They stay out of `CoralAction.Name`; a view's call says "not an action Coral has".
- **Every close asks** (decided in review, narrowing section 3.3): from a view, `tab.close` of any tab (an idle Terminal can hold vim, ssh or a migration), `group.close` (on this card, not the window's own sheet, where Return confirmed) and `window.close` always ask. Nothing that asks may sit in a list.
- **`url.open` is no `CoralAction`.** It is the broker's (`PartBroker.openLink`): `opens: ["links"]` and the person's yes; http, https and mailto only (a mail link may carry a subject, nothing else); never this Mac or its link-local network (`localhost`, 127.0.0.0/8, 0.0.0.0, ::1, 169.254.0.0/16, fe80::/10, however spelled); at most 2,000 printable ASCII characters; no name or password before the host; the log keeps scheme and host, never the path. The check needs `"links"` under `powers.opens`. Never in a list.
- **Order of the rules** (`ModWindowActions.run`): the activation (`admit`), the copy's window (a copy in none runs nothing) and its kind there (a notices' copy runs none; a menu's sizes nothing and changes the layout only while its menu is open: L11's rules for `run(…)` too), each name parsed with its tier, the list rules, what each step names still there, an ask that is up, the rate (30 per mod per 10 s) checked, a list's layout changes tried, then what asks or what runs. The rate is spent only on what runs or raises a card, and a refused act gives its activation's budget back (`ModActivationGrant.give`). Every act is written to the mod's `.log`.
- **Lists.** A press's `action: [ … ]` arrives as one `PartAction` named `actions` (`PartAction.list` / `pressed(list:)`), admitted like a run of an unknown name (a press, a menu item, a command or a pointer down) and taking one run of the press's 8 per action. A list that is not one (0, more than 8, an item that is no action, a list in a list) is written to `.log` with its reason (`listProblem`). Its layout changes are tried together with no side effect (`WorkspaceUI.layoutProblem`), and every step's tab, group or project is checked, before any of it runs. `layout.use` can't share a list with the layout's own five.
- **Narrowed here.** `project.add` from a view must name its folder; by its words alone (`lexical`, nothing looked at on disk) it may not be `/`, the home folder, under `~/Library`, `/net`, `/Network`, `/home`, `/Volumes` or `/System/Volumes`, nor hold a character that doesn't show. `tab.new` from a view is always a Terminal. `tab.rename` from a view renames Terminals only, never an agent. `settings.open` never from a pointer's down, and Settings takes no click for 0.5 s after. `look.appearance` from a view shows "Mod “Orrery” set Dark" with Undo. While an ask is up only `tab.pin`, a rename with a name, a color, a tint, `agents.order` and `look.appearance` run.
- **The card** (`UI/Trust/ModActionConfirm.swift`: the model `ModActionAsks` and the view `ModActionConfirm`). Its title labels the mod: "Mod “World of Codecraft” wants to close Claude 1"; a long path is cut in the middle, keeping its last folder. One slot per window and one card per mod; after the person's Cancel the mod raises none for 30 s. Esc cancels; **⌘↩ confirms** (open), and so does VoiceOver's press on the verb once armed; Return alone or held, and Space, never answer; a key restarts the 0.8 s wait. The card goes when its window closes, and when its mod is removed or reloads (`PartsManager`); a mod that changed, paused or is off when the person presses the verb runs nothing (`ModWindowActions.stillMay`). **For Lane D:** ⌘↩ and ⌘⇧↩ are `ModActionAsks.reservedKeys`; no mod key command may take them.
- **`project.add` after Add.** Nothing touches the disk until then. The folder is then looked up off the main thread, at most 2 s (`ModWindowActions.resolve`), held to the same places once its links are followed. A folder that is a project already opens with no mark. A new one is marked "added by a view" (`PartBroker.markAddedByView`, kept in `mod_revoked` under a key no mod id can be) before it is added, and unmarked if the add fails: `extend` refuses every mod there, so each mod's own card asks; taking a mod's yes back everywhere or removing a mod never clears it.
- **Copy.** `copy(text)`: 1 byte to 64 KB, no control or format characters but line breaks and tabs, in the copy's window, toast "Copied by <mod>: <first 40 characters of the first line, whitespace collapsed>…" and "· N lines" when there are more.
- **⌘K seam for Lane D** (`CommandList.swift`): `CommandList.register(CommandProvider(id:rows:))`, `rows: () -> [ProvidedCommand]` (handed nothing of the window), each `ProvidedCommand(mod:modName:id:title:keys:)` with the section "Mod · <name>". Rows are asked for each time the box lists and matched by the actions' rules (`providedMatches`, none on an empty query). Left out: a row whose title is one of Coral's actions', an empty title, a repeat. Keys that are Coral's own or the card's are dropped. Picking one sends the command to its mod's copies on screen as a `.command` activation (`CommandList.sendCommand`, `PartsManager.sendCommand`), so its acts go through `admit`; the provider runs no code of its own. `unregister(id)` takes them away.

**As built (Lanes A and A2, 2026-11-14).** What differs from sections 2.1 to 2.4, and the shapes other lanes build on:

- **Provider.** `ModWorkspaceData`, one per manager (`PartsManager.workspace`), fills `workspace` (under the copy's subscribe key), `focus`, `app`, `size` and `here`. A copy's version is the last stamp that touched what it reads: a model change moves only subscribers' versions, a resize only that copy's. Snapshots are built on demand inside `withObservationTracking`, cached per window, and the redraws they cause are spaced to ten a second. Nothing is built or observed until a copy asks. The window facts no model holds (size, key, full screen, appearance) come from `NSWindow` notifications. `useLiveWindows(manager:broker:)` is wired in `WorkspaceWindowController` next to the broker.
- **Fields, where they differ.** `tab.folder` is where Coral started the tab (`TabLaunch.workingFolder`, `~` form), never the shell's OSC 7 folder: a program in the tab could say any path. `focus.overview` is "no open tab". `app.keys` and `app.themes` are `[]` until Lane D and the themes list exist. `app.commands` lists every `CoralAction.Name` whose `fromViews` is not `never`, with its ⌘K title. Group names and server labels go through the scrubber too, and so do the titles in the free `agents` key and a header's `pane` (else masking `workspace` alone would protect nothing). A tab's `ask.since` is the tab's `since`: an ask carries no time of its own.
- **`where: { project }`** on a `subscribe: "workspace"` entry is read (`ModData.Read.projectFilter`): `"open"`, `"here"` or an id; on any other resource it is dropped with a line.
- **`size` and `here`.** `PartHost.resized` (from `PartSurface`'s geometry, rounded to whole points) carries the size with the tab the surface sits on. `PartPane` and `PaneHeader` pass their tab (`host(…, tab:)`); every other surface passes none, so `here` is null there.
- **Scrubber.** `SecretScrub` (CoralParts) masks GitHub, Slack, OpenAI and Anthropic, Stripe, Supabase and AWS shapes, JWTs, a private key block, `Bearer …`/`Basic …`, `password=`, `token:`, `api_key=` and the like (the name stays), 32+ hex, and 32+ base64 runs that read as random (both cases and a digit, a piece of 20 or more between `/`, `-`, `_`), so long paths and branches of words stay. The publish-only scan (section 12.5) can call it when it lands.
- **Per tab (`each`).** `ModData.Run.each` (`agents` or `tabs`), at most `ModData.maxTabs` (16) in the sidebar's order. Coral fills `$branch`, `$tab`, `$name` (`ModDataFeed.filled`); a `$` word on an entry without `each` is dropped at load. A `$branch` entry skips a tab with no branch (`null`). Values: `<key>: { [tabId]: value | null }`; status: `runs.<key>` is the whole entry's (loading while any tab loads, the first error, the latest `updatedAt`) with `runs.<key>.tabs[tabId]` each tab's own `{ loading, error, updatedAt, code, stderr, truncated }`. A tab's state is kept under the slot `key + "\0" + tabId`. The feed observes the tabs it read and compares them: a tab that closes leaves the map at once and runs no more, a new tab runs, a tab on another branch starts over and runs now; a title or status change plans nothing. A command whose entry has `cwd: "tab"` but no `each` is dropped at load.
- **Across projects (`scope: "granted"`, decided).** `ModData.Run.scope`. The manager works out, on every `syncFeeds`, each project (`knownProjects`) where the mod has a valid yes, isn't off and isn't paused, but only while one of its copies runs somewhere with a yes (`ModDataFeed.update(active:granted:)`). The entry runs there on its own `every`; every shown copy of the mod sees `<key>: { [projectId]: value | null }` and `runs.<key>.projects[projectId]`, of exactly those projects. A project that leaves the set (a yes taken back, Don't allow, a pause, its window closed) is dropped from the map and its values deleted in the same `syncFeeds`; until that runs, `ModDataFeed.grantHolds` (the manager's check of the grant, the gate, the pause and the window) hides it where it is shown and drops a run's output before it is stored. A newly opened project with a yes joins at the next `syncFeeds` (a copy shown, a project switched, a yes given). A keyed entry's whole map is held to `ModData.valueBytes`: past it, the parts that don't fit are `null` and `truncated` is true. A refresh spaces the whole entry, not each tab or project. `each` and `scope: "granted"` together are refused for now. **Not on the card:** the card is built from `mod.json`, and `scope` sits in the view's `data`, so "runs when it shows" now also means "while it shows in another project with a yes". Each project's own yes still gates each run.
- **`cwd: "tab"`.** `CommandRequest.tab`, set only by the feed (`init(_:)` reads no such key, so a `command.run` can't name one). `PartBroker.tabFolder(_:root:)`: the tab is one Coral holds (`tabFolders`, from the windows' models), of this project (its folder's real path is the root), at a folder whose real path is the project's own, or is inside Coral's worktrees root (`worktreesRoot`, real path) and has the same `git rev-parse --path-format=absolute --git-common-dir` as the project (asked with `/usr/bin/git`, no shell, the quiet options and environment, never above the folder). The run's directory, its path slots, its PATH filter and a quiet git read's repo check all use that folder; the yes, the logs and the pinning stay the project's. A press with no tab is refused ("only a data entry with each runs it"). `cwdRefusal` now passes `tab` for a run that ends in the background. The card's row adds "in each tab's folder or worktree" (`ModConsentText.detail`, one line in Lane C's file; the spec's "in each agent's worktree" was wrong for `each: "tabs"` and for tabs in the project's own folder). The folder's real path is checked again right before the spawn, and no program is pinned inside Coral's worktrees root.
- **Guide.** `PartGuide+Workspace.swift`: `workspaceProjectFields`, `workspaceTabFields`, `focusFields`, `appFields` (a test holds them to the built JSON), a section of 7 lines and about 1 KB, `Coral.Project`, `Tab`, `Focus`, `App`, `Size`, `Here` in `coral.d.ts`; `notYet` is nil. The guide's size limits rose by 9 lines and 1.4 KB.
- **For coral-46 (GitHub marks):** per-tab results are `data.<key>[tabId]` and `runs.<key>.tabs[tabId]`, tab ids as in `workspace.projects[].tabs[].id`; across projects `data.<key>[projectId]` and `runs.<key>.projects[projectId]`. An `every` that changes at run time is not built here: the feed reads `every` from the manifest entry once per `setSpec`.
- **Second review round (2026-11-15).**
  - **`scope` is the command's** (decided in the lane): `powers.runs[i].scope: "granted"` in `mod.json`, encoded only when it widens, so a manifest from before keeps its powers hash and adding it asks again. The card's row says "in every project you allow". A view entry may say `scope: "granted"` only for a command that declares it (dropped at load with a line otherwise); the feed marks such a run `CommandRequest.everyProject` and the broker refuses one whose entry doesn't declare it. The check: `granted` needs `every`, a run that ends, the background, and not `cwd: "tab"`.
  - **Broad roots** (Lane E's `ModFileRules.rootRefusal`, which `PartBroker.prepare` calls): `/`, the home folder, anything above it, `~/Library` and below, the system's trees (`/System`, `/Library`, `/usr`, `/bin`, `/sbin`, `/etc`, `/dev`, `/Applications`, `/opt` and below) and folders (`/private`, `/var`, `/Volumes`, `/Users`, `/tmp` themselves) refuse every command run in `prepare`, never join `granted`, and so never take `cwd: "tab"`.
  - **Scrubbed too:** an agent's name in `agents`, a header's `pane.name` (a Terminal's is its title), a notice's title. `SecretScrub.cached` keeps up to 4,096 results so a title redrawn on every tick is scrubbed once.
  - **Scrubber:** `NAME=value` with a secret's name anywhere at a word's end (`DB_PASSWORD=`, `GITHUB_TOKEN=`; `(?<![A-Za-z0-9])` in place of `\b`), `--password x`, `--token=x`, a URL's password (`scheme://user:•••@host`); `name: value` and `Bearer x` only when the value looks like a credential (8+ with a digit, or 16+ mixed case); `Basic x` only when x is base64 of `user:password`. Ordinary titles ("Fix basic auth", "Add token: refresh logic", "Use Bearer tokens") stay. 40-hex SHAs are still masked.
  - **`cwd: "tab"`:** the folder must be one of `git worktree list --porcelain -z` in the project root (not the main tree, not `prunable`), with a `.git` file of its own, asked again right before the spawn with the real path. A folder whose `.git` points into the repo but that the repo doesn't list is refused. The common-dir comparison is gone (no per-sync cache needed: two git spawns per tab run, as before).
  - **Caps:** a granted entry runs in at most 32 projects (by id); a keyed part whose value would pass `ModData.valueBytes` for the whole entry keeps nothing (`error` says so, `truncated`); a refresh counts its whole fan-out (tabs × projects) against 64 parts a mod a minute, and spaces each entry (only one with parts) by `refreshGap`, its record bounded; a run on its way when its yes is taken back is stopped (`CommandSpawn.Limits.cancel`, within a quarter second, "your yes was taken back while it ran").
  - **Feed:** hiding the last copy keeps a granted entry's values and clocks (only a project whose yes went is wiped); a tab change while hidden wipes nothing and is settled when the view draws again; a tab on another branch or closed loses its slot at once, a run on its way included.
  - **Workspace:** each window's `workspace` is cached and observed on its own (a change rebuilds only that window's; a window watched already is not watched twice); `focus` is read fresh and `app` cached until a window fact changes, so a resize rebuilds nothing; a version moves only with what the copy reads. The 256 KB cut counts each project's and tab's bytes once while building. `where: "open"` for a copy no window holds is empty. `ModWorkspaceData.forget` runs when a copy leaves every surface.

**Lane A · K2** (after Lane 0; M):
- `Parts/ModWorkspaceData.swift`
- `CoralParts/SecretScrub.swift`
- `CoralParts/PartGuide+Workspace.swift`
- `UI/Parts/PartSurface.swift`
- tests

**Lane A2 · per-tab runs, 2.4** (after Lane 0; S; the only lane in live data's files):
- `ModData.swift` (`each`)
- `Parts/ModDataFeed.swift`
- `Parts/Broker/PartBroker.swift` (`cwd: "tab"`)
- tests

Lane A2 shares nothing with Lanes E and F because they reach the broker only through their own files.

**Lane B · K3** (after Lane 0; L; the confirm designed first):
- `Core/CoralActions.swift` (new names and arguments)
- `Parts/ModWindowActions.swift`
- `UI/Trust/ModActionConfirm.swift`
- `UI/Window/CommandList.swift`
- `PartGuide+Actions.swift`
- tests

**Lane C · K4** (after Lane 0; S to M):
- `Parts/ModStore.swift`
- `Parts/ModChannels.swift`
- `PartGuide+State.swift`
- tests

**As built (Lane C, 2026-11-14, with its review round).** Where it differs from section 4, and what other lanes can lean on:

- **Kept values.**
  - `ModStore` handles `store.set` and `store.remove` and provides `stored` to every copy, `{}` when it kept nothing.
  - Each mod's values are read once into memory (`ModKeptStore.keptAll`), with a running byte total. A write changes memory and is written through to `mod_store` in one transaction within 1 s, and at once when Coral quits (`willTerminateNotification`). Nothing is read or summed per write.
  - With no database (a build or a test without one), values go to memory only.
  - A mod whose values can't be read keeps nothing new: a write is refused, never counted from zero.
  - Quotas: 64 KB a value and 1 MB a mod, in UTF-8 bytes. A write over a value counts only what it replaces. A key is 1 to 1,024 bytes, kept as NFC. Section 4.3 named no key limit, so that one is new.
  - Values are plain text in the database; the guide says never to keep a secret there.
- **Copy keys** (`ModStore.copyKey`):
  - a block's layout id;
  - its place in the tree when it has none, as `@_0_1`, so the root is `@_`, never the view's own `_`;
  - a menu, the notices and a pane's header without the window's serial: `@_m`, `@_n`, `@_h0`, `@_h1`. They keep across launches, and two windows' menus share one store;
  - `_` for the view's own copy.
- **Events see earlier writes.** An event that waited behind another gets the copy's last-drawn data with `stored`, `shared` and `channels` as they are now (`PartsManager.eventData`). That data goes only when one of the three changed since the draw, so no data rides on every pointer move.
- **Shared.** `ModChannels` handles `shared.set` and provides `shared`, per mod and in memory. `null` forgets a key. Each key's bytes (the key plus its value's JSON) are kept, so the 256 KB check is O(1). Only that mod's copies draw again.
- **Channels** (trust decisions made in the lane):
  - A channel is its publisher's, named `<id>/<name>` (`pr-board/selected`). `ManifestCheck` refuses a publish entry named for another mod, and caps each list at 16.
  - At run time a publish is refused unless the channel is named for the publishing mod and declared. It is also refused from a copy with no project, and from a publisher that has no yes there.
  - A value lives in the publisher copy's project. A subscriber's copy reads it only in that project, and only with its own yes there: subscribing makes `PartManifest.asksConsent` true. Otherwise every subscribed channel reads `null`.
  - A value is at most 64 KB, and a mod's values at most 256 KB in all.
  - A channel takes a value every 100 ms and a mod every 50 ms. A value that comes too soon waits; a later one replaces it, and a direct delivery clears what waited, so an older value never lands after a newer one.
  - A value goes when its publisher loses its yes, is paused or set to Don't allow, or a new version stops publishing on the channel. This is checked on every `PartsManager.whenSynced`, which runs after each `syncFeeds`. It also goes when the publisher is removed.
  - Memory only. A channel carries no activation and no power.
- **Forgetting.**
  - `PartsManager.whenRemoved(_:)` makes memory forget what a removed mod kept, shared and published, including a write still waiting. The database rows go through `forgetKept`. Only the subscribers of the removed mod's channels draw again.
  - At the launch's first scan, every mod with data in the database (grants, consent, revoked, denied, kept, picked) whose folder is gone is forgotten as if it had been removed (`ModPowerStore.modsWithData`). This was chosen over keeping the author with each row, because an author is self-declared.
  - It runs only for the app's own folder (`forgetsMissingMods`, from `mirrorsToDatabase`) and only when `mods/` opens (`PartFiles.modsFolderOpens`), so a folder that can't be listed never wipes anything.
  - Turning a mod off or taking its yes back forgets nothing kept.
- **Card.**
  - A subscriber gets one amber row per channel: "Read what pr-board shares in this project on selected", with "Can read and send it out". This is always shown, because every mod can copy to the clipboard on a press (section 1.4).
  - A publisher that reads anything gets a quiet row per channel: "Shares what it reads with other mods on selected".
  - Keys are `subscribes\0<channel>` and `publishes\0<channel>` (`ModGrant.channelKeys`). `ModGrant.powerKeys(of: manifest, …)` and `hash(of: manifest, …)` take the whole manifest, and a mod with neither key hashes as before.
  - `ModConsentText.hasWayOut` counts `writes` now.
  - Open: by the same clipboard logic, a files or transcripts read would always be amber. That was left as it is.
- **Logging.** A refusal goes to the mod's `.log` through the dispatcher, once per 10 s. Writes that succeed are not logged one by one.
- **Guide.** `PartGuide+State.swift` adds a "Kept and shared state" part: plain text, never a secret, `<id>/<name>` channels, the same project, and 16 channels each way. `stored`, `shared` and `channels` are optional on `Coral.ViewData`. Its not-yet line is gone. The guide's size budget in its tests rose by 6 lines and about 700 bytes.

**As built (Lane D, 2026-11-15).** Where it differs from section 5, and what other lanes can lean on:

- **Registry** (`Parts/ModKeyCommands.swift`). Only the app's own folder's manager registers (`ConfigFolder.movesOldNames`), as `ModKeyCommands.shared`; a test makes its own with stand-in sources. Rows are worked out again only when a mod, the person's words or Coral's shortcuts change, and read by Settings, so what they read is observed. A command is listed only when its name is one `keys.json` can name and its title is 1 to 60 plain characters that don't read like one of Coral's asks (`PartCheck.trustWord`, lookalike letters folded); otherwise it binds nothing and its `.log` says so once.
- **Reserved, never bound, `keys.json` included** (`ModKeyCommands.reserved`): `ShortcutMap.reserved`; every Esc (⌃⌥⇧Esc named "The way home"); every Tab; the ask card's ⌘↩, ⌥⌘↩, ⌘⌫ and ⌘O (`AskKeyRoute.isAnswerKey`); a mod card's ⌘⇧↩ (`ModActionAsks.reservedKeys`).
- **Coral's own keys stay Coral's, `keys.json` included (narrower than 5.2 (b)).** The window reads them before the seam, so a mod given one would never get it: every Shortcuts page command at its keys now and at its default (a moved default is taken and dropped by `ShortcutKeys`), plus ⌥D, ⌥⇧D, ⇧⌘C, ⇧⌘M and ⌃0 (`fixedKeys`). The row says "keys.json: Coral's New tab keeps ⌘T."; Settings refuses to record them ("Coral's New tab uses these keys."). The person may still give a mod another mod's keys or a program's (a plain ⌃ letter, an ⌥ key), with a note on the row.
- **First keeps it.** Which command holds each suggested key is kept in the settings database (`modKeys.held`), so the holder survives a launch whatever order the mods are read in. A claim stands while its command still suggests those keys and they apply to it, or while its mod is found but doesn't run; removing the mod frees it (`whenRemoved`). A suggestion refused is said once in the mod's `.log` and on its row.
- **`keys.json`** (`KeysFile.modCommand`, `KeysFile.modKeys`). `<mod>.<name>`: a folder id, a dot, a command name. Any other id binds nothing and stays as written. `""` or `"none"` is the person's word for no keys. A mod's keys may be ⌥ alone with a key; they need ⌘, ⌃ or ⌥. Two person words on the same keys: the first id keeps them, the other falls back to its suggestion with a note. `TerminalSettings.modKeys`, `setModKey`, `clearModKeys` (Restore puts mods back on their suggestions). The way home (⌃⌥⇧Esc) leaves mods' keys alone when Coral's own shortcuts are all defaults.
- **Delivery** (`ModKeyCommands.take`, from `handle`). Reserved and Coral keys go on. A bound key is taken and dropped, never typed into the program, when held down or while an agent's question, a consent card, a view's action card, a layout ask, a Coral sheet, secure input (Coral's, the system's, or a secure field) or the search box is up. An ⌥ key goes to a text field that has the keyboard. Otherwise `PartsManager.sendCommand`: every copy of the mod on screen, as a `.command` activation, so a list of layout actions runs as from a press.
- **⌘K** registers one `CommandProvider` (`"mods"`) whose rows carry the keys as shown; Lane B's rules drop Coral's titles and keys.
- **Settings › Keys › Mods** (`ShortcutsPage.modsSection`). After Window, hidden when no mod has a command. A row: the title; the mod's name, then " · " and its note; its keys or "Add keys". Recording: "Esc keeps ⌃⇧I. ⌫ resets it." (see the review round).
- **Guide** (`PartGuide+Keys.swift`): a "Key commands" part and `Coral.CommandEvent`; the not-yet line is gone. Its size limits rose by 6 lines and 1 KB.
- **Review round** (a code review and a security review, 13 findings, all fixed with tests; commit after the Lane F merge). Where it changed the above:
  - **Typing keys** (`typingKeys`, widening 5.2 (d)): a suggestion never takes a ⌃ key alone (⌃[, ⌃Space, ⌃/ as well as letters), an ⌥ key, an arrow, ⌫, ↩ or Space with ⌘, ⌥, ⌘⇧ or ⌥⇧, the terminal's own default keys (Ghostty's `Config.zig` at `cec8b92f1`, ⌘ for super: ⌘=, ⌘-, ⌘1 to ⌘9, ⌘ and ⌥ arrows, …) or macOS's (⌥⌘H, ⌃⌘F, ⌃⌘Space, ⇧⌘/, ⌘`, ⌘Space, ⇧⌘3 to 5, …). The person may take one on purpose; the row says "Takes ⌘= from the terminal." In a text field, ⌥ keys and ⌘ with an arrow go to the field.
  - **The window and the yes.** A key goes only to the mod's copies in the window it was pressed in (`sendCommand(_:of:window:)`), and only when one of them shows there with its mod on and its yes in that copy's project. Otherwise the key goes on as any other: nothing is swallowed for a mod that can't run. ⌘K lists only the commands of mods that may run in the window in front, and its row is sent there (`runFromList`). Settings greys an off mod's row ("Off") or one with no yes in the front window's project ("Not allowed in this project").
  - **At reply time.** `admit` asks `PartsManager.commandHeld` for every act of a `.command` activation: a card, a sheet or secure input up in its window by the time the reply comes refuses it.
  - **Caps and claims.** At most 16 commands a mod are listed and 4 of its suggestions apply. A claim lapses when its mod stops listing the command, is off, or hasn't shown for 30 days (`modKeys.seen`, kept per mod, written at most hourly); a mod that hasn't shown for 30 days gets no suggested key. The table a key is looked up in is built once per change (observed inputs, `whenSynced`), never per key press.
  - **The way home** sets aside every mod key and pauses every suggestion in every state (`TerminalSettings.modSuggestionsPaused`); its Undo brings back only the keys not set since. Settings › Keys › Mods then shows "Suggested keys are off" with Turn on, which starts the claims over.
  - **Lookalikes.** A title that reads like one of Coral's actions or shortcuts, folded (case, spaces, punctuation, lookalike letters) or one starting with the other (4 letters at least), is not listed. A mod whose name reads "Coral" shows as "a mod".
  - **Settings.** The rows are an observed property worked out outside the view, so drawing writes no log and no claim. ⌫ while recording puts the mod's suggestion back; the row's menu (and VoiceOver's actions) has "Use suggestion" and "No keys". Keys taken from another command put that one back on its suggestion.
  - **Kept and read.** Mods' keys are kept in the database too (`modKeys.person`), for when `keys.json` can't be used. One parser (`KeysFile.combo(_:optionAlone:escape:)`) and one key reader (`KeyCombo(event:optionAlone:)`); a key written as the letter it types on another layout gets its name, as Coral's own do. A refused suggestion's `.log` line names its own reason, never a `keys.json` note, with the mod's words made plain.

**Lane D · K5** (after Lane 0; M; Settings › Keys › Mods designed first):
- `Parts/ModKeyCommands.swift`
- `UI/Settings/ShortcutsPage.swift`
- `Store/ConfigFiles.swift`
- `PartGuide+Keys.swift`
- tests

Lane D reaches ⌘K through a provider Lane 0 adds to `CommandList`, so it doesn't share Lane B's file.

**Lane E · K7** (after Lane 0; L):
- `Parts/Broker/ModFiles.swift`
- `Parts/ModFileFeed.swift`
- `UI/Parts/PartDrop.swift`
- `PartGuide+Files.swift`
- tests

**Lane F · screens** (after Lane 0; M):
- `Parts/Broker/ScreenReader.swift`
- `Parts/ModScreenFeed.swift`
- `UI/Chat/SurfaceView+ScreenText.swift`
- `PartGuide+Screens.swift`
- tests

**As built (Lane F, 2026-11-15).** Where it differs from section 7, and what is left:
- **Shape.** `{ screen, lines?, every? }` as in 7.1, and `screen` may also be one tab's id (herdr's `hc read <pane>`), so "another project's tab is an error" is a rule a mod can meet. Each read hands the key `Record<tabId, { text, lines, at, cut } | { error }>`; `{}` until the first read, while hidden, asleep or without a yes. At most 4 screen entries a mod. `lines` 1 to 200 (40 when left out); `every` is `"2s"`, `"5m"`, `"1h"` or seconds; under 2 s it reads every 2 s and `.log` says so (held, not refused); without `every` it reads when it shows and on `data.refresh` with its key (once in 2 s). A field that is wrong is written to `.log` once per version.
- **Path.** `ModScreenFeed` (one clock per copy on screen: an `open` entry reads its own window's open tab) asks `ScreenReader` (one per manager, `ScreenReader.of`), which reads through a `ScreenSource`: the app's (`ScreenSource.live`) lists only the asked project's tabs from the workspace of the window that holds the copy (`sidebarOrder(project)`) and reads a tab only from a terminal a window already made (`SurfaceStore.existing`, never `surface(for:)`, which would start a shell). Tests hand in their own.
- **Checks, in the app before any terminal is looked at, on every read:** the manifest has `"screens"` under `reads`; `PartsManager.hasYes` (a grant whose hash still matches, not paused, not Don't allow); the project's real folder is no root Lane E refuses (`ModFileRules.rootRefusal`: the whole disk, the home folder, `~/Library`, a system folder); a power log to write to. Then the source's tabs are held to the project again, so a source that listed another project's tab still never reads it. The feed starts a copy's clock only on the same conditions and the Mac awake (`ModDataFeed.asleep`), from `PartsManager.whenSynced`, and drops what it read the moment one stops holding. After `PartsManager.stop()` it reads nothing (`isStopped`).
- **Another project:** `screen: "open"` while the window's open tab is another project's (All) gives `{ [id]: { error: "another project's tab" } }`; a tab id that is not this project's gives `{ error: "not a tab of this project" }`, the same for one that doesn't exist. Neither terminal is looked at.
- **Password.** `SurfaceView.waitsForPassword` (new, `Engine/SurfaceView.swift`): the host's word that the session waits for a password (`PTYHostClient.watch`), or a binding that turned secure input on. Unlike Secure Input itself it holds whether or not the tab is focused, and a binding's off never clears the host's word. Checked before the read and again after it.
- **Text.** `ScreenReader.plain`: 7- and 8-bit escape sequences (CSI, OSC, DCS, SOS, PM, APC, two-byte ESC) taken out whole, then control, format, line and paragraph separators and surrogates, but `\n` and `\t`; `\r` taken out. Blank lines under the last written one dropped, then the last `lines`, then 32 KB in UTF-8 keeping the end from a line's start (a single longer line keeps its end from a whole character), `cut: true`. 16 tabs a read, in the sidebar's order.
- **History (the Hypothesis, checked): false at the pin.** `SurfaceView.activeText()` reads `GHOSTTY_POINT_ACTIVE` corner to corner: what the program shows, wherever the person scrolled. **Fact** (`vendor/ghostty` at `cec8b92f`, `src/apprt/embedded.zig`, `Point.pin`): an exact point's row is clamped to the screen's own rows (`@min(self.y, screen.pages.rows -| 1)`) for every tag, so `GHOSTTY_POINT_SCREEN` with a row offset reaches only the first rows of the scrollback, never the rows just above the screen. Reading the whole scrollback corner to corner copies up to 10 MB under the renderer's lock on each read. So `lines` gives at most the screen's rows, and the guide says so. History needs a Ghostty API (rows counted from the bottom) or a patch: a task, not built.
- **Not drawn yet:** a tab with no terminal in this launch answers `{ error: "not drawn yet" }`. **Judged: the PTY host does not serve it.** Its `scrollback` request hands out the raw bytes the shell printed (cursor moves, a TUI's redraws, colors), not a screen, so the text would be wrong for any agent; its screen model (`ScreenModel`, libghostty-vt) formats VT for a redraw, not text; and asking the host per read adds a privileged request path beside the window's, with its own password state to keep in step. Revisit if a host request for a session's plain screen text is added (it would need the same password check).
- **Power log** (`power_use`, `reads.screens`): the first read of an entry writes "screens tabs in core-api · 3 tabs" with its bytes; the reads after it within 10 minutes are counted and written as one line ("· 12 more reads · 36 tabs · 2 hidden for a password", bytes summed) when the next read comes after that, when the copy's reads stop, when the mod goes, and when Coral quits. Never the text or a tab's title. A refusal is a `refused` line once a minute per reason; a refusal also goes to the mod's `.log` once per change.
- **Production-marked tabs** are read like any other tab of the project (decided 2026-11-14, overriding 7.2's Hypothesis). No scrubbing.
- **Refresh.** `PartsManager.whenRefreshed` (new, additive): a `data.refresh` with a screen entry's key is taken by the feed (read now, or nothing when asked within 2 s) and never reaches the view's runs; with no key both run.
- **Card, check.** Lane 0's row and check stand ("Read this project's terminals", amber always; a `screen` entry without `reads: ["screens"]` is an error). docs/36 section 12.1's per-tab first-use confirm is marked superseded there.
- **Guide.** `PartGuide+Screens.swift`: a "Terminals' screens" part (6 lines, about 800 bytes; the guide's budgets rose by as much) and `Coral.Screens`; its not-yet line is gone.
- **Tests.** `ScreenReaderTests` (text without escapes, last lines, another project refused in All and from a leaky source, secure input hides, not drawn, no read without a yes or the power, a broad project root never read, the 32 KB cut, 16 tabs, the every-floor and fields, power log counts with a planted word never written), `ModScreenFeedTests` (with the runner: no read without a yes, then the project's tabs; the 2 s floor; refresh and its gap; hidden, asleep and a yes taken back stop it and drop what it read), `ModConsentTests.testReadingTerminalsIsAmberInTheUsersWords`, `PartCheckTests.aScreenEntryNeedsTheScreensRead`, `PartGuideTests.theGuideSaysHowToReadTheTerminals`. The live source (real surfaces) is not unit-tested: tests never make a terminal.
- **Review round (code review and security review, 14 findings, all fixed).** What changed from the lines above:
  - **Secret asks.** A tab whose agent asks a secret question (Coral's `.secret` ask) is hidden like a password prompt while the ask is up and for 10 s after it goes (`SecretAsks`, which follows each window's asks, so one answered between two reads still hides its tab): what the person types into an agent's own screen may show there.
  - **Shared and budgeted reads.** One tab's terminal is read at most once a second whatever asks (copies and entries share it); each mod may make 32 terminal reads in 2 s and all mods together 96; past that a tab says `{ error: "too many reads just now; it reads again soon" }`.
  - **`open` names nothing of another project:** its error is keyed `open`, never by the other tab's id.
  - **The copy's own window only.** `ScreenSource.listing(window, project)` lists from the window that holds the copy (`PartsManager.window(ofCopy:)`), with no window in front standing in; a copy no window holds reads nothing. A tab's text is read from that same window's terminals.
  - **Admitted once per sync, not per read.** `ScreenReader.admit` (the power, a power log, `hasYes`, Lane E's root rule) runs in `ModScreenFeed.synced`; a refused root, a missing log or no yes starts no clock, and the refusal goes to `.log` once per copy and reason and to `power_use` once a minute. A read holds the power and the project again.
  - **No draw for the same text.** A read that saw the same text (only `at` differs) keeps the value it had, so a clock with nothing new draws nothing.
  - **Power log.** Keyed by project id (the folder's name is only words in the line, cut to plain text, a refusal's reason too); counts are written at most a minute apart while reads go on (a timer), so a crash loses at most a minute's count.
  - **Forgetting.** Hiding a copy forgets its read count and its refresh gap; removing a mod forgets every project it was let read.
  - **Fields.** `screen` is a keyword or a UUID-shaped tab id (Coral's ids), anything else a `.log` line; `every: 0` or `"0s"` is under the floor like any other (2 s, with a line); `lines`' bounds come from `ScreenReader.Limits`.
  - **Card.** The amber line is now "Can see anything shown there, including secrets, keep it and send it out": every mod may keep what it read (`localStorage`) and copy it on a press, so the line says so always. `hasWayOut` was not changed: whether the clipboard makes a files or transcripts read amber too stays open (Lane C).
  - **A yes taken back forgets what was kept.** When a project's screens grant is gone (the yes taken back, not a pause or Don't allow), `PartsManager.yesTakenBack` tells Lane C's `ModStore` (forgets every value the mod kept, memory and `mod_store`, not its picked folders) and `ModChannels` (its shared values and channels). Kept values are keyed by copy, not project, so it is all of the mod's, not only that project's. Known this launch only: a yes taken back in an earlier launch is not seen.
- **Left:** history above the screen (a Ghostty API); Settings › Mods to take the yes back (D3, not built: until then it is taken back as any power's is, and the feed stops on the next sync); a dev-build check by hand that a real agent tab reads and that `sudo`'s prompt hides it.

**As built (K3+, 2026-11-15).** The window actions Lane B left out (survey 2026-11-15: `ctl.project-move` 178 entries, `ctl.peek` 177, `ctl.open-mod-pane` 135, `ctl.project-remove` 64, `ctl.layout-edit` 35, `ctl.terminal-ops` 35, `ctl.other-command` 41, `ctl.app-other` 40). The rule from Lane B's review held: each is the person's own first, with its words and Undo, then a name.

- **`project.move {project, index}`** (herdr's `space.move`), free, moves nothing on screen. The person's: the project menu's **Shortcut** submenu, ⌃1 to ⌃9 with the project there now, the current one ticked; the Projects list sorts by last use, so a project's place is the key that opens it (and the order of the tab strip's list and of `workspace.projects`). `index` counts `projects` without the moved one; pinned projects stay ahead of the others (a place across that line is dimmed in the menu, clamped by name). Toast "core-api is ⌃2 now" with Undo and ⌘Z (`WorkspaceUI.showChange`). Runs while an agent's question is up (it moves no canvas).
- **`project.remove {project}`** (herdr's `space.close`), **confirm, always**. The person's: **Remove from Coral…** at the menu's foot and ⌘K "Remove project from Coral…": the window's sheet "Remove core-api from Coral?" with "Its 3 tabs close. Claude 1 is still working. Worktrees stay on disk. Files stay on disk." From a view: Coral's card "Mod “Shepherdr” wants to remove core-api", "Its 3 tabs close · files stay on disk" (or who is working), Remove. Never in a list, never Home. After Remove its tabs close as a group's do (`TabStarter.closeAsked`), then `WorkspaceModel.removeProject` (only with no tab left). **Undo brings back the row, its place, color and groups; its tabs stay closed**, and Recently closed for it goes with the project, as the store already deletes a project's rows. A mod may name any project (herdr's sidebars close any space); the card names it.
- **`tab.peek {tab}`** (herdr's `terminal.peek`), free, opens. The person's: the tab menu's **Peek** (not on the open tab) and ⌘K "Peek at a tab". `PeekCard`: Coral's card over the canvas with no dim (only the trust layer dims the window, so nothing a mod opens can pass for an ask), Coral's name row (mark, name, project, "Opened by <mod>" for a view's), the last 80 lines of the tab's screen read twice a second (`SurfaceView.activeText`), text only, **never the keys** (only Esc and ⌘↩ are its), Open ⌘↩ switches to the tab. Hidden as Lane F's screen read is: while a password is typed or a secret ask is up, "Hidden while a password is typed. Open the tab to see it." A tab never drawn says so. It closes when the tab closes or opens, and with every other overlay. From a view: only a tab of the copy's own project and not the open one (the mod never sees the text, but a view in core-api shouldn't flash web-app's terminal), refused while an ask is up. **Differs from herdr:** look-only (herdr's peek keeps a live terminal with keep-as-tab); Coral's "one agent, one place" (L12) holds.
- **`yours.open {view, as: "tab" | "pane" | "floating"}`** (herdr's `mod.open`, `tab.new {mod}`, `pane.split {mod}`), free, opens. The person's is "Move to" and ⌘K "Move a mod": the same `moveYours` then shown, the toast naming the mod: "Mod “Agenttrail” opened Trail as a floating panel" with Undo. A view the folder holds, into a slot this layout has. **Not yet:** `props` (refused in words, not dropped); herdr's `mod.open` closing it again on a second call.
- **`layout.set {layout}`** (herdr's `layout.set`), free with Undo, opens. A whole layout file as an object (or its text), at most 64 KB. `WorkspaceUI.setWholeLayout` → `CoralLayout.load` (every rule: needs you, search and switching shown, not hidden, not in a stack; names and authors held) → `YoursLayout.replace` (the room it needs; the shown layout's title, author and `cloned_from` kept, so it stays the same layout in the list) → the person's file, **a copy when Coral's own shows, never Coral's file**. Toast "Mod “Crew Board” changed your layout" with Undo (back to Coral's own and the copy goes, as any change); refused: "Not changed: every layout shows needs you: put coral/needs-you back." The person's own version is every edit they already make (Move to, a drop, an agent's save), said with the same toast and Undo.
- **`terminal.scroll {to?: "top" | "bottom", pages?}`**, free, moves nothing but the view of the open tab's history (Ghostty's `scroll_to_top`, `scroll_to_bottom`, `scroll_page_fractional`); ⌘K "Scroll the terminal". Whole pages only, 1 to 100 each way. **`app.hide`**, free on a press (Coral Terminal › Hide is the person's).
- **Left out, by rule:** `terminal.paste`, `terminal.copy`, `terminal.select*` and `send` (a view never types into a program or fills the clipboard from one; `copy(text)` is the way, with its toast); `mod.clone` (writes a mod's files, as `layout.clone` is never); `app.update`, `app.check_updates`, `app.quit` (the person's own); another mod's commands (stays never). **Not yet, a person's feature first:** `tab.settle` (Coral has no settled tabs; a group's fold is the nearest), `app.zoom_*` (no text-size command), `terminal.search` (no find bar in a terminal), `app.help`, `app.whats_new`, `overlay.close`.
- **Code.** `CoralAction` cases `projectMove`, `projectRemove`, `tabPeek`, `terminalScroll`, `appHide`, `yoursOpen`, `layoutSet` with their names, arguments, `fromViews` and `opensOrMoves`; `WorkspaceModel.moveProject`, `removeProject`, `restoreProject` (`RemovedProject`); `WorkspaceWindowController+K3Plus.swift`; `UI/Window/PeekCard.swift`; `ModActionWindow.runForMod` (peek, `yours.open` and `layout.set` with the mod's name) and `removeProjectNow`; `ModWindowActions` (the shapes, the checks, the card); `PartCheck` knows the names; `PartGuide+Actions.swift` lists them with herdr's names and what is left out (3 lines, 1.7 KB; the guide's budgets rose by as much). No site docs page covers Coral Terminal's projects or tabs yet, so none changed.
- **Tests.** `ModWindowActionsK3PlusTests` 11: tiers, words and parsing; the pinned band; a view's move; remove and Undo keep the place and groups; the card asks, Cancel keeps all, Remove takes the project and its tabs, never in a list, never Home; the sheet's words; peek held to the view's project, never the open tab, held while an ask is up; the peek card opens, says so and closes with the overlays; `yours.open`'s places and props; `layout.set`'s shapes and size; `setWholeLayout` refusing a layout without needs you, writing the person's copy, never Coral's file, and Undo.
- **Review round (code review and security review, 14 findings; two decisions made in the lane).** What changed from the lines above:
  - **Remove is soft until its Undo goes.** `WorkspaceModel.removedForUndo` keeps a removed project (and its groups) for the saver, so the database keeps it with its closed tabs, notes and pasted images; Undo brings back the row, place, groups and **Recently closed**. It is let go (`forgetRemoved`) only when its step leaves the window's list (the 21st step, a mod's fourth, a layout switch that clears the list), when the window closes or when Coral quits (`WorkspaceSaver.finish` and its quit observer). Adding the same folder again takes it out of waiting. Each step on the list now has a `discard` (`WorkspaceUI.Change`).
  - **What Remove says, and only that.** The card's line: the folder, "Its 3 tabs close, what runs in them stops", who is working, the servers, "files stay on disk"; the sheet: "Its 3 tabs close and what runs in them stops. Claude 1 is still working. 2 servers run in it. ~/code/core-api stays on disk." Both take a `RemoveSnapshot` (tab ids, who is busy, server count) when they go up and remove nothing if it changed ("changed while the card was up"; the sheet's toast "Not removed: core-api changed while you were asked."). After a mod's Remove its next remove card waits 30 s. **A view removes only its own project, or one where a mod that asks for powers has the person's yes** (decided in review).
  - **`layout.set`.** A mod's set over a layout file of the person's sets that file aside first (`.previous`); the content is marked as the mod's (`author` is the mod's id) and keeps its own title, never the person's; the clicks over the old tree don't carry over (Undo puts them back); a mod's sets while its toast shows merge into one step, and any mod keeps at most 3 steps on the list (`WorkspaceUI.modChanges`), so it can't push the person's off. An agent or Terminal block is set only while the window shows the view's own project (not All), each Terminal block naming a tab of it (`ModWindowActions.holdingRefusal`). The real refusal goes back to the mod (`ModActionWindow.runForMod` returns `ModActionRun`).
  - **Lists.** `layout.set` and `yours.open` can't share a press's list with the layout's clicks (all or none couldn't hold); `app.hide` never shares one.
  - **Peek.** Hidden also while the tab's ask is a secret question, checked again after the text is read; `SecretAsks.watch` runs from the window's start. Any key but ⌘↩ closes it and is consumed, Return and Esc included. It closes with ⌘K, the composer, a top menu, the request box and any tab or project switch; one a mod opened also when an ask arrives. A view can't peek a tab that has an ask up.
  - **Activation and the window.** `project.move` and `terminal.scroll` open or move (`opensOrMoves`), so only a press, a menu item, a command or a pointer down runs them, and `project.move` waits while an agent's question is up. No mod action runs while Coral is hidden or the copy's window isn't visible or is in the Dock (`isShownForMods`).
  - **`project.move`'s `index`** is the ⌃ place from 0 among the listed projects, Home never one (`WorkspaceModel.moveProject(_:toPlace:)`); Home keeps its slot in `projects`. The guide says so.
  - **`yours.open`** opens only the calling mod's own view, and says so when the layout refused the move.
  - After a mod removes the open project, the keys go nowhere (`makeFirstResponder(nil)`), not into the next project's tab.
  - "Remove from Coral…" shows for any project but Home, even the only one. `duplicateLayout` has its own comment and `@discardableResult` back.

**As built (K3++, 2026-11-16).** What K3+ left for later (tally 2026-11-16 lanes: `ctl.other-command` 41 entries, `ctl.app-other` 30, `ctl.terminal-ops` 4; 67 entries use one). Read by what the entries call, each herdr name went one of three ways: built where Coral already has the person's own, split out where it needs a person's feature with no design yet, or left out by rule. Nothing new on screen.

- **`app.help`** (herdr's keys screen, 13 entries: "Keybinds", "All shortcuts"), free on a press, never a pointer's down. A name only: it runs as `settings.open` at Keyboard shortcuts, with Settings' rules (`holdSettingsClicks`). The person's own: Settings… › Keyboard shortcuts, ⌘K "Open Settings". The log and `onResult` name it `settings.open`.
- **`app.whats_new`** (10 entries), free, opens (`opensOrMoves`). Opens `CoralAction.whatsNewPage` (https://usecoral.app/log) in the browser: the page About's "What's new ↗" opens, which now reads the same constant. A fixed page of Coral's carries nothing of the mod's, so it needs no `opens: ["links"]`; it still costs a link's one a press (`ModActivationRules.costs`) and runs on its own, never in a list. No ⌘K row: About's button is the person's.
- **`overlay.close {id?}`** (7 entries; what they do is close themselves when opened as a dialog, or herdr's own peek), free from any activation (it opens and moves nothing, so a view may close itself on its own Esc), runs while an agent's question is up. With no id, from the view's own copy: its floating panel put away as its × does (`WorkspaceUI.closeOverlay`, back with ⌥⌘F or Show); else, or from a block's or a menu's copy, or with `id: "terminal-peek"`: the peek, as its Esc closes it. Any other id is refused in words: no card, sheet, search box or composer is anyone's to close by name.
- **`<mod>.<command>`** (herdr's way to reach a mod's `nextCommand()`; 18 entries call their own: `bloomberg.go`, `queue.filter`, `brunna.refresh`, `git.focus`, `sakwa.sidebar`, …). Sends `onEvent("command", { name })` to the mod's copies in the copy's window (`PartsManager.sendCommand`), as the command's ⌘K row and keys do: the person's own is that row. Only the mod's own id, only a command it lists under `keys` (`ModWindowActions.listsCommand`: `ModKeyCommands`' rules, a title that shows, among the first 16, not a block), no arguments, from a press or a menu item only, never from one of its commands (two can't bounce), never in a list. Coral's names come first: a key whose `<id>.<name>` is one of Coral's actions is Coral's when a view runs it, and the check says so. `PartCheck` knows the mod's own commands, so `action: "<id>.<name>"` is no warning.
- **`terminal.right_click {to}`** (3 entries, all in a layout's terminal menu): already the menu's (L11) as a flip; now `to: "program"` turns "Right-clicks go to the program" on, `"menu"` off, none flips, anything else changes nothing and says so in `.log`. herdr's `terminal` is the one clicked already. Not from a plain view.
- **Split out, a person's feature first** (new UI is designed first; tally counts from the rerun with these tags split, `ctl.settle`, `ctl.app-person-first`, `ctl.terminal-ops`, package "K3+++", 34 entries, 19 need only it):
  - **Settled tabs** (`tab.settle`, `tab.unsettle`: 23 entries, 16 need only this). **Built as Put away: section 19.** Needs: a tab put away from the list while it runs, back when opened or when its agent needs you. Sketch: the tab menu's "Put away" and ⌘K; put-away tabs fold into one "Put away (3)" row at the foot of the project's list, a needs-you brings its tab back up with a toast.
  - **Text size** (`app.zoom_in`, `zoom_out`, `zoom_reset`: 7 entries; with feedback 9, 2 need only these). Needs: View › Bigger, Smaller, Actual Size (⌘+, ⌘-, ⌘0) for the terminal text, as every Mac terminal has. Sketch: three menu items and ⌘K rows, a small "Text 115%" toast with Reset.
  - **Feedback** (`app.feedback`: 7 entries). Needs: a way to tell Coral something. Sketch: a Help menu with "Send Feedback…" opening a short sheet (what happened, include version, Send) or a prefilled mail.
  - **Find in a terminal** (`terminal.search`: 2 entries, 1 needs only it). Needs: ⌘F in a terminal, a find bar over the open tab with matches lit and ↩ ⇧↩ to step. Sketch: Ghostty-style bar at the canvas's top right, Esc closes.
- **Left out, by rule (stays):** another mod's commands (1 entry: `git.collapse` from a sibling mod; `powershell.exe` and `tab.merge`, two strays the survey caught, are now skipped). With the tags split, the tally (after K12a) makes 692 entries, 21 more than 671, none lost; K3+++ would take it to 711.
- **Code.** `CoralAction` cases `appWhatsNew`, `overlayClose`, names `app.help`, `app.whats_new`, `overlay.close` with their tiers (free), `opensOrMoves` and parsing; `ModWindowActions` `Step.command`, `Step.alone` (a link, a page, a command and `app.hide` run on their own), `ownCommand`, `listsCommand`, `sendCommand`; `WorkspaceUI.closeOverlay`; `openWhatsNew` and `runForMod(.overlayClose)` in `WorkspaceWindowController+K3Plus.swift`; `TerminalMenuAction.rightClicksToProgram`; `ModActivationRules` cost "command" (cap 1); `PartCheck` and `PartGuide+Actions.swift` (3 lines more, about 700 bytes; the guide's budgets rose by as much). Survey: `analyze.py` and `status.py` split the tags (`ctl.terminal-menu`, `ctl.own-command` built-diff, `ctl.other-command` blocked).
- **Tests.** `ModWindowActionsK3PlusPlusTests` 8: tiers, words and parsing; help is the Keyboard shortcuts page and never on a pointer's down; What's new on its own; `overlay.close` as the panel's × or the peek's Esc and nothing else; a view's own listed commands only, to its window, with every refusal; the check knows them and says when one is Coral's name; `right_click`'s `to`.
- **Review round (code review and security review, 12 findings).** Fixed: a press running its own command 8 times gave its copies 8 fresh budgets each, so "once a press" for links, copy and starts could be multiplied (both reviews): a command now costs "command", one a press. A pointer's down could run a command whose handler starts an agent (`starting` leaves the down out): a command runs from a press or a menu item only. `CoralActionsTests` and `SearchPanelTests` knew the new names. A bad `to` is said. A key named as Coral's action is warned at check time. About reads `whatsNewPage`. `app.hide` joins `Step.alone`. Left: the copies of a mod all get the command, as from its ⌘K row (one press, N copies: the person's own row does the same); the check's list of commands doesn't apply `ModKeyCommands`' title rules (it can't see the app's titles), so a key with a lookalike title is refused at run time with words.

**As built (I3 wire, 2026-11-15).** The GitHub integration on top of the send queue, as agreed with the GitHub integration work:
- **Exports.** `export function marks(data)` and `export function sends(data)` (`RunnerRequest.derive`, `PartRuntime.derive`): called by `ModDerive` whenever a mod's data in a project changes, with that project's data entries and `runs`; neither may act (an act throws, as in `view()`). `ModMarks` (CoralParts) reads both strictly: six fixed states, `label` 12 and `tip` 200 with hidden, bidi and control characters out, `url` http(s) only, at most 64 tabs; an offer's `ciFailure` field by field, a key of at most 256 plain bytes, the log's last 8 KB. Marks go to `TabMarks` (drawn by `TabMarkView` in the sidebar row and the strip), only for tabs of that project; offers to `ModSends`, which makes Coral's own ask over the message box (`ModSendAskView`). Guide: `PartGuide+Marks.swift`, `Coral.Mark`, `Coral.CIFailure`, `Coral.SendOffer`.
- **`while: "open"`** on a `runs` entry (on the card: "runs while this project is open"; in the powers hash): the entry runs in every project a window holds where the mod has a valid yes, with no copy on screen (`ModDataFeed.open`, worked out in `syncFeeds`). Needs `every`, a run that ends in the background, and not `scope: "granted"`.
- **`$job`** (`ModData.tabWords`): filled per tab from the job the mod's own offer names, so a failed job's log is fetched (`keep: "tail"`) before the ask; an offer's log counts only when the job fetched is its own.
- **`agents.send`** in the broker: `checkSend` (the power, a yes for these exact powers, not paused; refusals count as any power's) and `noteSend` (`power_use` rows `offered`, `asked`, `declined`, `sent`, with the text's length, never the text). Answers kept in `mod_sends` (`mod_send_key`, `mod_send_off`, `mod_send_agent`).
- **Bundled mods** (`Parts/Bundled/BundledMods.swift`, `Resources/Mods/github/`): read from the signed bundle, provenance set only there, off until `BundledMods.setEnabled(id:on:)` (a `setting` row) or Debug `-EnableBundledMod github`; `github` and `coral` refused as folder names. Turned off, its marks and asks go and its yes is kept. Debug `-SampleGitHub failing|running|passed` runs the mod's own code on `sample/`.
- **The one exception to "runs only while a copy shows."** A `while: "open"` command runs with no copy on screen: tab marks have no pane to show in, and a mark on a background tab is what I3 is for. It still needs the project open in a window and a valid yes there, and the card says so.
- **Review round (2026-11-15).** Coral reads each tab's HEAD and upstream tip itself (`TabHeads`, `/usr/bin/git rev-parse` hardened as a quiet read) and hands them as `heads`; an offer is only for one of those commits, and the GitHub mod draws a mark only for a PR at one, from the base repo's owner or the person's gh login. The log that goes is Coral's excerpt (`CILog`) of what the mod's `$job` entry (an `int` slot only) fetched, never an offer's `log`; check, step, key and log are masked. Coral-raised consent asks never carry over (`ModConsent.shown(…, carryOver: false)`): turning GitHub on asks only for the project the person is in, other projects turn on from their own switch in Settings › Integrations, and Turn off everywhere keeps Don't allow. Migration `mod_reserved_ids` wipes what folders named `github` or `coral` had before.
- **Left:** the header's "PR #42 · checks failing" pill and the ask in the Terminal face (files outside this lane); a polling rate that changes at run time; the History link on GitHub's page.
- **Fixed after landing (branch `g2-fix-feed`):** `ModDataFeed` restarting a loop while a run waited its turn left cancelled waiters restarting it back and forth until a slot stayed `loading`. Now each target has one loop for as long as it may run, and nothing cancels it. A refresh, a new yes, a tab or job change or a new version wakes it (`wake`): a loop that sleeps wakes and plans again; one waiting its turn keeps its place in the line and plans again when the turn comes (a view refreshing every 2 s, or `setJobs` from the mod's offers, no longer sends it to the back); one running plans again when the run ends. A loop ends only when it plans and finds its target hidden, asleep, forgotten or without its yes, or nothing due on its own; a change of yes (`clearRefusals`, on every `grantsVersion` change) wakes every target again. `loading` is derived from the one slot each loop waits for or runs (`busy`); the copies draw again when a loop really waits in line and when its run starts and ends.
  - **One rule for clocks.** A slot's clock (its last run, what was added at random, its failures) is never deleted while its target, tab and entry are still there; only its value is (`Slot.blank`). That holds for a tab's job changing, a tab renamed or on another branch, a tab past the cap or with nothing to run, a new version that keeps the entry as it was, and a yes taken back. Only a closed tab, a changed or removed entry, or a forgotten mod loses its clock.
  - **`every` is a ceiling, the floor is not.** A refresh, a new yes, a new job and a tab on another branch can run an entry before its `every` (the card's "every N" is the clock's pace, not a cap on these), but nothing runs within the floor (`PartManifest.everyFloor`, 10 s) of its last run: `next()` waits out the floor for anything due early. A mod trading a tab's job ids fetches a log at most once a floor.
  - **The yes.** Every entry, not only a `scope: "granted"` one, runs and is stored only while `grantHolds`, checked again when its run starts and ends. A copy shows nothing of a target whose own yes doesn't hold now (taken back, its window closed, paused), the granted map included. A sync drops the values (never the clocks) of a target that left and whose yes is gone (`yesGiven`: the grant and the consent gate); one whose window closed or that is paused keeps them, hidden. A change of yes draws every copy again, so no copy keeps what it drew before a take-back. `PartsManager.grantHolds` keeps what it found per version of the grants until the next sync or mod load, and reads the home folder resolved, as `projectsWithYes` does. A shown project in a folder never handed to a mod (home, the disk, a system folder) runs no data, and the mod's log says so once.
  - **Versions.** A run whose entry a new version kept as it was stores its answer; one whose entry changed stores nothing, and the new entry runs for itself. `forget` drops `versions` and `started`, and a forgotten mod's run that ends draws nothing.
  - **Tests** in `ModDataFeedTests`: `testARefreshWhileARunIsOnItsWayDoesNotBounce`, `testLoopsReplacedTwiceWhileWaitingTheirTurnSettle`, `testARefreshKeepsItsPlaceInLine`, `testAJobFlipWaitsTheFloor`, `testATakenBackYesDropsValuesButNotClocks`, `testAClosedWindowHidesValuesAndKeepsClocks`, `testARefreshNeverBeatsTheFloor`, `testANewVersionKeepsAnIdenticalEntrysRunOnly`, `testAForgottenModDrawsNothingMore`.

**Every lane:** `/code-review` and a separate security review before it is called done. Then G1's tally is run again from the survey script with the new statuses, and G2 builds the four named entries plus the most-starred.

**Only Lane 0 and Lane A2 must wait for live data to merge.** The designs for B, D and E (the confirm, Settings › Keys › Mods, the drop highlight) can start now.

### 10.3 Open questions (each changes a lane)

Not part of the public docs.

### Critical files for implementation

- `terminal/CoralTerminal/Parts/PartsManager.swift`
- `terminal/coral-parts/PartRuntime.swift` (with `qjs_engine.c` and `HostModules.swift`)
- `terminal/CoralTerminal/Core/CoralActions.swift`
- `CoralKit/Sources/CoralParts/PartGuide.swift`
- `terminal/CoralTerminal/Parts/Broker/PartBroker.swift` (with `ModConsentText.swift`)
- Live data: `CoralKit/Sources/CoralParts/ModData.swift` and `terminal/CoralTerminal/Parts/ModDataFeed.swift`

## 11. K9 · Notices, sound, badge and window title

**Why.** The gallery survey of 2026-11-15 counts 382 entries that need one of `ui.notify` (359; 46 made whole by it alone), `ui.sound` (56), `ui.badge`, `ui.window-title` and `layout.toast-system`. **Fact** (read from the gallery's code as data, 2026-11-15): `notify({` is called in 359 entries, `playSound(` in 211 files (`"blocked"` 34 times, `"done"` 15, a bundled mp3 in the rest), and `setBadge(` and `setWindowTitle(` in none.

### 11.1 Shape (herdr's names)

```ts
declare module "coral/host" {
  export function notify(n: { title: string; body?: string; level?: "info" | "success" | "warning" | "error"; timeout?: number;
                              onClick?: string; action?: { name: string; args?: Record<string, unknown> } }): string;
  export function playSound(sound: "done" | "success" | "error" | "warning" | "info" | "pop" | "tick"): null;
  export function setBadge(text: string | null): null;
  export function setWindowTitle(title: string | null): null;   // refused: the title is Coral's
}
```

Each is an act (`notify`, `sound`, `badge`, `title`) queued inside `onEvent` like the others (section 1.1). None needs a person's activation (1.2): a CI board notices a failure on a `tick` or an `onResult`. `onClick` is new (a click on the notice as the mod's own event); `action` is herdr's.

### 11.2 Rules (trust and control, named; after the review round of 2026-11-15)

1. **Coral draws it.** Never the mod's tree: Coral's card (surface color, hairline, popover shadow, 12 pt corners), at the top trailing corner of the canvas under the tab's header, 320 wide (the canvas less 24 when narrower). Far from Coral's own toast and from an agent's question. One at a time in a window. **Differs from herdr (trust rule):** a layout's `"toast"` mod (L11) draws only Coral's plain notices, never a mod's.
2. **It names the mod** ("from PR board"; in macOS, the title itself starts "PR board: "), or "a mod" when the mod's name reads as Coral or an ask. A mod whose name is an agent's or a project's name posts nothing.
3. **Never Coral's words.** Title and body are folded as a person reads them (`PartCheck.readAs`: compatibility forms, lookalike letters, hidden characters) and refused when a word starts with an ask stem, or the text with its spaces taken out holds one (`ModNotices.askStems`: need, wait, block, input, approv, login, sign in, reply, respond, password, permission, allow, deny, wants to run, turn on, verify, confirm). Refused too: a title or body that speaks as Coral (`CoralLikeness.speaksAsCoral`: it starts with "Coral", or holds "Coral" then update, restart, required, warning, error, alert and the like; the same fold as K5's command titles), and a title that opens with a live agent's name, an agent tab's title or a project's name (what Coral's own alert says first). Pictographs (emoji, colored circles, warning signs) are dropped. No amber anywhere (a test renders every level in Light and Dark and finds no needs-you amber), no agent mark, no dim, no Allow or Deny.
4. **Other scripts.** A title in any script is kept: the stems are English, so this is a weak spot, and the rule that answers it is that the mod's name always leads (the card's from-line, the macOS title), so nothing reads as Coral's "Claude 1 needs you".
5. **Plain text.** Controls and line breaks as spaces, format characters dropped, title 1 to 80, body to 240, secret-looking runs masked (`SecretScrub`).
6. **Rate and time.** 3 a mod a minute, repeats included; past that counted, and the next says "· 4 more held back". The same words while they show add "×N". 3 to 10 s, held under the pointer, never more than 30 s from when it showed.
7. **Clickjacking.** A notice that comes while the pointer is on the one showing, or while a card of Coral's is up in that window (an ask, consent, a confirm), waits its turn (the newest waits); a card coming up sends the showing one back to wait. A click in the first 0.5 s after a notice showed is not counted.
8. **A click** (`ModActivation.notice`, an activation of its own that `ModActivationRules` keeps out of `opening`, `copy` and a project's `file.write`, so it reaches no `url.open`, `folder.pick`, power or anything that opens or moves). With `onClick`, the pill says "Show PR board": Coral brings the mod's view forward itself (⌘K's Show), then sends `onEvent(onClick, { id })` to the copy that posted it, in its project. With herdr's `action`, only one of Coral's actions that opens and moves nothing, and the pill says its name ("Appearance"); `command.run`, `file.open`, `data.refresh`, `url.open`, `clipboard.write` and every opening action are refused when posted.
9. **macOS** only with `"notify": true` (the card: "Post macOS notifications", quiet line "Notification Center keeps what they say"), the yes in the copy's project, while Coral isn't in front, once a mod a minute, silent, subtitle "PR board · core-api", a thread per mod. A mod never brings up macOS's own permission question. Each carries the mod's load; a click runs only while the same load runs, unmuted, unpaused, not off, the copy in that project. Coral takes back (`removeDeliveredNotifications`) what it posted for a mod that is muted, removed, off, paused, reloaded or whose yes was taken back.
10. **Mute per mod**, notices and sounds apart, in the mod's right-click menu and on the notice; kept; `setMuted` is the seam for Settings › Mods (D3).
11. **Sound** from Coral's set only (`NoticeNames.sounds`, the guide's list too), never the person's needs-you sound; `"blocked"` refused; no files; silent when Coral's sound is "None" or macOS plays no interface sounds; one a mod every 2 s and 6 a minute, one of all mods a second and 12 a minute; not from a paused or off mod or one in no window. **Not read:** Focus and Do Not Disturb (no public API without an entitlement); macOS mutes system sounds itself under some Focus settings.
12. **Badge** 1 to 4 letters, digits or "+", on the copy's own chip in its project, gone on a new load, a project switch, a pause or Don't allow. **Differs from herdr:** herdr's `setBadge` is the Dock's; the Dock's count is Coral's needs-you count.
13. **Window title** stays Coral's: `setWindowTitle` loads and is refused, written in `.log`. 0 gallery entries call it.

### 11.3 As built (K9, 2026-11-15, with its review round)

- `Parts/ModNotices.swift` (the rules, `SlidingLimit` shared by the four rates, `CoralLikeness` shared with K5's `ModKeyCommands`, the macOS post and take-back, mute, sound, badge; every outside thing a seam a test stands in), `UI/Parts/ModNoticeView.swift` (the layer in `MainPane`, which steps the notice back while a card is up; the card; the level mark in Hugeicons; the badge; the mute items), `PartsManager.sendNoticeEvent` / `runNoticeAction` / `project(ofCopy:)` / `loadGeneration(of:)`, `ModActivation.notice`, `AgentAlerts` (a click on a mod's notification), `HostActs`, `ModEffectShape` (`optionalNumber`, `optionalObject`), `HostModules.host`, `ModConsentText`, `PartGuide+Notices.swift` (`NoticeNames`, the guide's section and `coral.d.ts`), `PartCheck` (a `notify(` or `ns.notify(` call uses `"notify": true`; a function of the file's own named `notify` doesn't).
- **Motion:** in from the trailing edge with a fade on `Motion.standard`, out by a 0.2 s fade; Reduce Motion fades only; "×N" changes as a number. **Accessibility:** VoiceOver hears "PR board: CI failed on main. build · 2 checks failed" as an announcement in the notice's own window; one element with the pill's words as its action and "Mute notices from PR board"; never takes the keyboard.
- **Tests (Fact):** `CoralTerminalTests/ModNoticesTests` (18, one per rule above), `ModHostTests`, `ModKeyCommandsTests` (the shared fold), CoralParts `GallerySeamsTests` (notify calls, namespaced and not).
- **Not built:** a badge on a sidebar row; the Island; the muted list in Settings › Mods (D3); a notice where the canvas is folded away; notices stacked as herdr's are; Focus and Do Not Disturb.
- **Weak spots:** the stems are a help, not a guard, and catch honest words ("Waiting on review", "PR approved", "Shallow clone" holds "allow"); other scripts pass the stems; Notification Center keeps what a mod said until Coral takes it back.

## 12. K10 · Start an agent from a mod (`agent.start`)

2026-11-15 · the start half of K10 (the send half, `agents.send`, is I3 and D4) · **Fact** = read in the files or counted from the gallery's code as data · **Hypothesis** = believed, not tested

The send half of K10 (`agents.send`, I3 and D4) is built and owned by another session. This is the start half: a press in a mod's view asks Coral Terminal to open a new agent tab of a kind, maybe in a new git worktree on a branch, maybe with a first message.

### 12.0 Why now

- **Fact (G2's notes, "Ranked blockers"):** the top missing capability of G2. It cut 5 of 9 entries: World of Codecraft (recruiting opens a plain Terminal), Pull Requests ("can't make a worktree and start Claude in it"), Kanban ("New agent opens a new Terminal tab"), Herdboard ("no folder choice, agent picker or worktrees"), Agent Columns (the worktrees menu).
- **Fact (survey 2026-11-15):** `ctl.start-agent` is in 191 entries (15 made whole by it alone); with `ctl.send-text`, K10 is 259 entries (23 alone) and takes "core, made" from 426 to 550 (61%).
- **Fact (doc 39 §3.2, Lane 0):** `tab.new` from a view is always a Terminal; `tab.reopen` is `never` "(it starts an agent again: K10's)". `PartCheck.actions` already maps `agent.start` to `.agents("start")`, `ManifestCheck.knownAgents` already takes `"start"`, and the card already has a bare "Start agents" row (`ModConsentText.swift:98`). Nothing runs it.

### 12.1 What the gallery needs (counted 2026-11-15)

Read as data with `python3 -I`: the 191 entries tagged `ctl.start-agent`, regexes over each entry's own `.js`/`.ts` files in the G1 download. Counts are entries unless "sites". Loose regexes are marked.

| What | Count | Note |
|---|---|---|
| Start calls `run("tab.new" \| "space.new" \| "terminal.open" \| "pane.split", { …argv… })` | 118 entries | sites: tab.new 186, space.new 81, terminal.open 52, pane.split 8 |
| argv taken from herdr's `knownAgents()` list (`argv: a.run`) | 110 | **the main shape:** a mod picks a kind from the host's list, it does not build a command |
| argv as a literal array | 38 | claude 43 sites, codex 15, pi 4; the rest are `sh`, `git`, `node` (Terminal runs, not agents) |
| A first message (`task:`) in the start call | 45 | tab.new 51 sites, space.new 29 |
| A tab name (`name:`) | 94 | herdr's tab title |
| A folder (`folder:`) | 60 | mostly a worktree the mod made itself, or another tab's folder (**Hypothesis**, from samples) |
| `space:` | 110 | mostly the active space (**Hypothesis**) |
| `focus: false` | 0 | every start shows its tab |
| Several starts from one press (a loop around `tab.new`) | 8 | e.g. one tab per Figma frame |
| Starts near a timer | 6 files | the ones read reload a list; none starts on its own (**Hypothesis:** every start is a person's press) |

**Kinds named in their code** (quoted strings, loose): claude 120, codex 95, pi 55, opencode 49, gemini 29, copilot 28, cursor-agent 16, aider 11, kimi 11, droid 9, amp 8, goose 8, qwen 7, crush 7. **Fact:** Coral starts four (`AgentKind`: claudeCode, codex, copilot, openCode).

**Worktrees:** 115 entries name `"worktree"`; 71 run `git worktree add` themselves through `exec` (184 sites); 39 open herdr's own New worktree dialog (`props: { action: "new" }`); 79 name a place (`.herdr/worktrees`, `.worktrees`, `-worktrees`). Branch names, where a template shows: `agent/…`, `task/…`, `pr/…`, `wt/…`, `ticket/…`, `board/…` (12 entries); the rest take a name typed by the person or from herdr's dialog (**Hypothesis**). herdr puts a checkout at `<dir>/<repo>/<branch>`, slashes turned to dashes (Fact, herdr AGENTS.md).

**Flags:** `--model` in 32 entries; `--permission-mode`/`acceptEdits` in 15; `--append-system-prompt` in 13 (Pull Requests' "PR context"). **Asks off:** `blocked.bypass-permissions` is 15 entries, 9 of which start agents (Shepherdr 1,113 stars, herdr-omarchy, herdr-blobs, Herdboard, minimalistic, wrangler, herdr-kelpie, repo-launcher-app, sdd-focused). Across all 896, 18 entries hold `bypassPermissions` (51 sites), `--dangerously-skip-permissions` (42), `--dangerously-bypass-approvals-and-sandbox` (28) or `--yolo` (12). Stays blocked by rule (Decisions 2026-11-14).

**Not K10:** `claude -p` style headless runs (58 entries, loose regex) are commands, not tabs: a K1 `runs` question, recorded apart.

**What this says:** a mod wants "start *this kind*, *there*, maybe *with this message*". It almost never needs its own argv: Coral can build the command itself, which is what keeps asks on.

### 12.2 The API

#### 12.2.1 The call

A named act through `run` (as `url.open` is: the broker's, no `CoralAction`), so the runner and `RunnerMessages` don't change.

```ts
import { run } from "coral/host";
run("agent.start", {
  kind?: "claudeCode" | "codex" | "copilot" | "openCode" | "default",   // default: Settings' Default agent
  model?: string,          // an id from data.app.agents[i].models; left out: that agent's last model here
  task?: string,           // its first message. With one, Coral's composer opens: nothing starts until the person's Start
  where?: "project" | "worktree" | { tab: string },   // default "project"; { tab }: that tab's folder or worktree
  branch?: string,         // with "worktree": the new branch. Left out: wt/<slug of the task, else "agent">
  from?: string,           // with "worktree": a branch or origin/… ref it starts at. Left out: HEAD
  project?: string,        // default the copy's project (1.3)
  group?: string,          // a group of that project; left out: loose, as ⌘N
}, { onResult: "started" });
// onEvent("started", r): { ok: true, tab, kind, model, branch: string | null, how: "started" | "composer" }
//                     or { ok: false, error }   ("not started: you closed it", "Codex isn't on this Mac", …)
```

- **herdr 1:1:** `tab.new {argv: agent.run, task, space, folder}` and the worktree mod's `{branch, argv}` map to `kind`, `task`, `project`, `where`, `branch`. `knownAgents()` is a read: `data.app.agents` (2.2).
- **Differs (trust rule, named):** no `argv`, `name`, `focus`, `machine`, flags or environment. Coral builds the command (`StartCommand.make`) from the person's permissions. An unknown key is refused, never dropped.
- `"default"` and a left-out kind take the start card's choice (`TabStarter.defaultKind()`).

#### 12.2.2 The read: `app.agents` (herdr's `knownAgents`)

`subscribe: "app"` (free, no card) gains `agents: { kind, name, installed, isDefault, models: { id, name }[] }[]`, from `AgentCatalog` and `AgentModelLists`, the same lists as the model chip. **Fact:** `app.commands` and `app.keys` already live there (Lane A).

#### 12.2.3 Manifest and check

```json
"powers": { "agents": ["start"] }
```

- **Recommended: no per-kind list.** Every kind starts with the person's own permission settings, so naming kinds adds no safety, and a kind installed later would need a new card. The power's consent key stays `agents\0start` (Fact, `ModPowerStore.powerKeys`).
- `mods check` (`PartCheck`): a `run("agent.start"` without `agents: ["start"]` is an error (the map exists, Fact). New: `argv`, `--dangerously…`, `--yolo` or `bypassPermissions` inside an `agent.start` or `tab.new` call is an error: "Coral starts the agent itself, with your permission settings; argv isn't taken". The guide (`PartGuide+Agents.swift`) maps herdr's `tab.new {argv, task}` to `agent.start`.

#### 12.2.4 Rules and limits (in the order checked)

1. **Activation:** only a press, a menu item or a mod command (`ModActivation` press, menu, command). Not a pointer down, a key while the mod holds the keyboard, a field's Return, a notice's click, a tick, a data change or an `onResult`. Starting is heavier than a focus move, so it is narrower than `opening`.
2. **Window:** the copy's window, shown (`isShownForMods`); refused while an agent's question is up there ("answer the agent's question first"), as other opening acts are.
3. **Broker** (`checkStart`, the twin of `checkSend`): `agents: ["start"]` declared, the yes for exactly these powers in the target project (the grant hash), not paused, no company rules that refuse starts (`PermissionsStore.refusesAgentStarts`).
4. **Project:** the copy's project; another one only where the mod has its yes for these powers, never one marked "added by a view" (Lane B), never Home (`TabStarter` refuses Home, Fact).
5. **Shape:** `kind` installed on this Mac (`AgentCatalog.installed`); `model` must be in that kind's list and pass `AgentModelLists.isSafeID`, else refused with words ("not one of Claude Code's models here"); `group` of that project; `{ tab }` a tab of that project whose folder is the project's or one of its repo's listed worktrees (A2's `PartBroker.tabFolder`, real path checked again just before the start).
6. **Task:** after `AgentSendText.clean` (no controls but line breaks and tabs, no hidden or format characters, no NUL), 1 byte to 32 KB. `SecretScrub` masks secret-looking runs in what the composer shows; the person can type over them. **Hypothesis:** 32 KB holds an issue body with its comments.
7. **Branch** (only with `"worktree"`): ASCII letters, digits and `. _ / -`; 1 to 80 bytes; no part empty or starting with `.` or `-`; no `..`, `//`, `@{`, `\`; not ending in `/` or `.lock`; not `HEAD`; then `/usr/bin/git check-ref-format --branch`, no shell. **New branches only:** a taken name gets "-2" to "-50" as Coral's own do (`Worktrees.create`), so no existing branch is ever moved. The folder is `~/.coral/worktrees/<repo>-<hash>/<slug(branch)>`: the branch never becomes a path.
8. **From:** the same character rule, then `git rev-parse --verify --quiet --end-of-options <ref>^{commit}`; only the resolved hash reaches `git worktree add -b <branch> <path> <hash>`. A PR's branch must be fetched first by the mod's own `runs` power (amber already).
9. **Counts:** per press, one composer, or up to 4 starts with no task. Per mod, 6 a minute and 30 an hour (`SlidingLimit`, shared with K9). Per mod and project, at most 8 open tabs it started and 8 worktrees it made still on disk. After the person closes a mod's composer, none from that mod for 30 s (Lane B's card rule).
10. **Refusals:** every one goes back as `onResult { ok: false, error }` and a `.log` line; rule 3 to 9 refusals count toward the broker's pause (a start loop is the hostile case), rule 1 and 2 don't (they are the person's timing).

#### 12.2.5 What the person sees

- **The consent card row** (replaces today's bare "Start agents"): "Start agents in new tabs", detail "With your permission settings. A message it writes waits for your Start." Quiet, not amber: its reach is already said by `hasWayOut` and `cannot` ("Run anything else"), Fact.
- **A start with a task:** Coral's own ⌘N composer (`StartCard`, floating), filled in: kind, model, worktree chip with the branch, group, the task. Above the task, Coral's line "From mod “Kanban” · 12 lines". Start (↵) is armed 0.8 s after it shows in the key window, as D4's ↵; a held Return and Space never start. The person may change anything. Esc closes it and nothing starts. **After Start the message is the person's own**: it goes into the prompt file as any start's does (`StartScript`), not in `AgentSendText`'s untrusted frame, since an agent told "this is data" would not do the task.
- **A start with no task:** the tab opens at once, as ⌘T's quick start does ("they never ask", Fact `TabStarter`): the agent sits at its own prompt and does nothing until the person types. Toast: "Mod “Kanban” started Claude 3 · not filed" with Move (today's words plus the mod).
- **First use (D4, folded):** a mod's first start in a project always goes through the composer, even with no task, with one more line: "First start from Kanban. Next time its buttons start agents with no message right away." Its Start is the yes, kept per mod and project. No separate trust card (the D4 decision: folded when every first start passes through a Coral ask).
- **Marked as the mod's:** the tab's hover card says "Started by mod “Kanban”"; the History list of sends lists starts too. No sidebar mark (marks belong to TabMarks and the GitHub mark).
- **Log** (`power_use`, power `agents.start`): `offered` (composer shown), `declined` (Esc), `started`, `failed` (worktree or agent didn't start), `refused` with its reason; summary like "Claude Code · new worktree · task 412 bytes · branch 18 bytes": never the task or the branch text.

### 12.3 Threats: what a hostile mod tries, and what holds

| Try | Held by |
|---|---|
| Spawn loop (a timer, a resize, an `onResult` chain) | Rule 1: only a press, menu item or command; 4 per press; 6 a minute, 30 an hour; 8 open per project; refusals count toward the pause |
| A label that lies ("Refresh" starts agents) | A task never reaches an agent without Coral's composer and the person's Start; a no-task start does nothing and toasts the mod's name |
| Clickjack the composer (teach the person to mash Return) | Armed 0.8 s after it shows; held Return and Space don't count; Coral's surface above every mod surface (a requirement: the composer must sit in the trust layer's order, K9 notices already step back) |
| Start in another project, or in `~` | Rule 4: the yes there for these exact powers; never Home; never a project a view added |
| Worktree path tricks (`../`, a symlink, an absolute path) | The mod never names a path; Coral's root, `slug(branch)` folder, `lstat` before, parents 0700 (Fact `Worktrees.create`); `{ tab }` passes A2's listed-worktree check twice |
| Branch as argv injection (`--upload-pack=…`, `-f`, `$(…)`) | Rule 7: no leading `-`, a narrow character set, `check-ref-format`, its own argv word, `/usr/bin/git`, no shell; `from` reaches git only as a hash |
| Move or clobber an existing branch | New branches only, suffixed when taken |
| Asks off (`--dangerously-skip-permissions`, `--yolo`, `bypassPermissions`) | No argv or flags taken; `StartCommand.make` builds every word from `PermissionsStore.startAgent`; unknown keys refused; `mods check` errors on them. **Fact:** no asks-off flag appears anywhere in `terminal/CoralTerminal` |
| Environment, extra dirs, hooks, resume another session | Not in the call. `readDirs`, `resume` and environment come only from Coral (`TabLaunch`); `tab.reopen` stays `never` |
| Prompt injection through the task | **Can promise:** every word the agent gets first was on screen, cleaned, secret runs masked, before the person's Start; the agent keeps the person's permissions and its asks. **Can't promise:** that the person read all 300 lines, or that text a mod took from an issue or a PR (third parties) is harmless; the line count and "From mod" make the source plain, nothing more |
| Exfiltrate through the task (a screens or files mod puts what it read into a message) | Seen in the composer before Start; `SecretScrub` masks; the card's reads are already amber "send it out" when the mod has a way out (Fact, `hasWayOut` counts `agents`) |
| Later text into the agent it started | `agents.send`: its own ask each time, framed as data (the other session's rules, unchanged) |
| Cost (an expensive model, many agents) | Model only from the list, shown on the composer's chip; a no-task start spends nothing before the person types (**Hypothesis**, to check per kind); counts above |
| Disk (many worktrees of a big repo) | 8 a mod and project; closing the tab asks to remove its worktree (S6, Fact) |
| Pass as Coral or an agent (the name in the toast, the hover card) | `AgentSendText.name` and `claimsCoral` on the mod's name (read-only use of the send session's code); no tab `name` taken, so a title can't read "Claude 1 needs you" (Lane B: views never rename agents) |
| Removed, paused or changed while the composer is up | The fill is dropped and Start re-runs `checkStart` (as `ModSends` re-checks on the yes) |

### 12.4 Seams

**Protocol: no bump.** No PTY host change (the agent starts through the typed line in the tab's own shell, as today; no argv tab), no runner change (`run` with a name). **Fact:** `TerminalKit.protocolVersion` is 12; 13 stays free.

**New:**
- `terminal/CoralTerminal/Parts/ModAgentStarts.swift`: rules 1 to 10, the counts, the 30 s quiet, `ModStartRequest`, building the composer offer, `onResult`, the log lines; registered in `ModLanes.register`.
- `CoralKit/Sources/CoralParts/PartGuide+Agents.swift`: the guide's lines, `coral.d.ts` (`Coral.AgentStart`, `Coral.KnownAgent`), herdr's names.
- Tests: `ModAgentStartsTests`, `WorktreesBranchTests`.

**Changed (free to take):**
- `Parts/ModHost.swift`: `ModActivationRules.allowed` (press, menu, command for `agent.start`), `caps["agent.start"] = 4`, `costs`.
- `Parts/ModWindowActions.swift`: parse `agent.start` beside `url.open` (around line 293), never in a list, hand to `ModAgentStarts`.
- `Parts/Broker/PartBroker.swift`: `checkStart` and `noteStart` beside `checkSend` (**coordinate:** the send session wrote that MARK; additions only).
- `UI/Launch/TabStarter.swift`: `startForMod(_:) async -> ModStartOutcome`, the same path as `start(task:kind:model:newWorktree:in:groupID:)` (worktree, `openLaunchedTab`, `begin` with `PermissionsStore.startAgent`) plus `WorktreeAsk` and `startedBy`; a no-task start as `startAgent(_:at:)` does.
- `UI/Launch/Worktrees.swift`: `create(repo:branch:from:home:)`, `validBranch`, `resolveCommit`.
- `UI/Launch/TabLaunch.swift`: `startedBy: StartedBy?` (mod id and cleaned name). `Store/WorkspaceStore.swift` plus a `started_by` column (migration in `Store/TerminalDatabase.swift`, shared: its three migration-list tests).
- `UI/Window/WorkspaceUI.swift` `showComposer(…, offer:)` and `UI/Window/StartCard.swift`: the filled-in composer, the "From mod" line, first-use line, arming, `onResult` on Start or Esc.
- `UI/Window/HoverCard.swift`: "Started by mod “Kanban”".
- `Parts/ModWorkspaceData.swift` and `PartGuide+Workspace.swift`: `app.agents`.
- `CoralKit/Sources/CoralParts/PartCheck.swift`: the argv and asks-off errors.

**Avoid (another session's):** `Parts/Send/*` (reuse `ModSender`, `AgentSendText.clean`, `name`, `claimsCoral` as they are; if they must move to a shared file, ask that session), `Parts/ModDerive.swift`, `Parts/Bundled/*`, `TabMark(s)`.

**Wait for their follow-up:** `Parts/Broker/ModConsentText.swift` (the row's new words), `ModConsent*`, `Parts/Broker/ModPowerStore.swift` (`PowerUse.power` comment gains `agents.start`; the per mod and project first-use yes, as `mod_sends` keeps send answers), `Parts/ModDataFeed.swift` (nothing needed).

**Docs:** doc 39 gets this as section 12 with an "As built"; docs/36 §12's "Ask each first use" row for `agents.start` points to it. No site docs page covers mods yet (as K3+ found), so none changes.

**Size: M to L.** Most of the start path exists; the composer offer, the branch rules and the tests are the work.

### 12.5 Design before building

The composer, first-use line, start toast and card row were designed before building (decided 2026-11-15, below).

### 12.6 Open choices (each with a recommendation)

1. **No-task starts open at once on a press after the first** (recommended), or every start goes through the composer. At once matches ⌘T's quick start and herdr's "+ menu"; always-composer is one more ↵ each time.
2. **First-use confirm folded into the composer** (recommended), or D4.1's separate trust card.
3. **The mod may name the branch**, validated, new branches only (recommended; 12 entries template one, PR flows need it), or Coral always names `wt/<slug>`.
4. **Checking out an existing branch into the worktree** (so a fix pushes to the PR): later (recommended, after G2 shows the need; it can move a branch the person cares about), or now with `existing: true`.
5. **Several starts with messages from one press** (8 entries): later as one Coral card listing each message (recommended), or not at all.
6. **A tab name from the mod:** no (recommended; Lane B keeps views from renaming agents, and the title comes from the task as Coral's own starts do), or a cleaned title held to K9's ask-word fold.
7. **Kinds Coral doesn't start** (gemini 29, cursor-agent 16, pi 55 loose, …): refused with words now (recommended); adding a kind is a Coral feature of its own, then mods get it for free through `app.agents`.
8. **`--append-system-prompt` style context** (13 entries, Pull Requests): not taken (recommended); the context goes in the first message, where the person sees it.

### 12.7 Tests (Done when)

- `ModAgentStartsTests`: a press starts a no-task Claude Code tab with `PermissionsStore.startAgent` called for it; a tick, a pointer down, a key, a field's Return, a notice click and an `onResult` are refused and logged; `argv`, `name`, a flag key and an unknown kind are refused; a model not in the list is refused; the 5th start of one press, the 7th of a minute and the 9th open tab are refused and count toward the pause; Home, a project with no yes and a view-added project are refused; a task opens the composer and nothing starts until Start; Esc gives `ok: false` and 30 s of quiet; the first start of a mod in a project goes through the composer even with no task; Start re-checks a mod paused meanwhile; the log rows hold lengths, never the task or the branch.
- `WorktreesBranchTests`: `-x`, `a..b`, `x.lock`, `@{`, `HEAD`, a non-ASCII and an 81-byte name are refused; a taken name gets "-2"; the folder is `slug(branch)` under Coral's root; `from` reaches git only as a hash; an existing branch is never moved.
- `PartCheckTests`: `agent.start` without the power, and an `argv` or `--yolo` in a start call, are errors.
- `StartCardTests`: Return in the first 0.8 s doesn't start; the "From mod" line and line count; Reduce Motion.
- The whole suite, then G2 again for the five cut entries; then `/code-review` and a separate security review.

### Choices decided (2026-11-15)

1. No-task starts open at once after the first (choice 1, as recommended).
2. First-use confirm folded into the composer (choice 2, as recommended).
3. The mod may name the branch, validated, new branches only (choice 3, as recommended).
7. Kinds Coral doesn't start are refused with words (choice 7, as recommended).
Choices 4, 5, 6, 8 stand at their recommendations until decided otherwise.

### Decided 2026-11-15

The design was approved with one change: no "Started by mod" hover card. Kept: the composer's source line "From mod “X” · N lines" (the safety mark: the words aren't the person's), the first-use line (the consent), and the start toast for no-message starts (a tab the person didn't open). Attribution is the toast and History. Rationale: after Start the text is the person's instruction to the agent, and a mod may carry third parties' text (issues, PRs), so the source must show before Start.

### 12.8 As built (K10, 2026-11-15)

Where it differs from 12.1 to 12.7, and what other lanes can lean on:

- **Files.** `Parts/ModAgentStarts.swift` (rules 1 to 10, `ModStartRequest`, `ModStartOffer`, `ModStartChoice`, the counts and the 30 s quiet, `ModStartHost` with `WorkspaceWindowController`'s conformance, the Debug sample), registered in `ModLanes.register`. `ModHost`: `ModActivationRules.starting` (press, menu, command), caps `agent.start` 4 and `agent.start.offer` 1 (one composer a press), costs. `ModWindowActions`: `agent.start` goes to `ModAgentStarts` from `run(…)` and from a press's `action`, and is refused in a list. `PartBroker`: `checkStart`, `refuseStart`, `noteStart`, `hasStartYes`, `recordStartYes` (additions only, beside `checkSend`). `TabStarter.startForMod(ModStart) -> ModStartOutcome` and its `createModWorktree` seam. `Worktrees`: `branchProblem`, `gitTakesBranch` (`check-ref-format --branch`), `resolveCommit` (`rev-parse --verify --quiet --end-of-options <ref>^{commit}`, a 40 or 64 hex hash only), `create(repo:branch:from:home:)`. `WorkspaceUI.showComposer(model:offer:)`, `composerOffer`, `composerHoldsOffer`; `QuickComposer` takes the offer's project; `WorkspaceView` steps the person's floating panels (the only mod surfaces drawn above the composer) away while it holds an offer, so Coral's surface is above every mod's (mods over tree nodes are under it already). Debug `-SampleModStart message|first` with `-SampleModStartShot PATH.png` (`SampleMenu`). `StartCard`: the "mod" chip and "From mod “X” · N lines", the first-use line, the branch on the worktree chip, `StartArming` and `ArmingSendButton`. `ModWorkspaceData`: `app.agents`. `ModConsentText`: "Start agents in new tabs" with its quiet line. CoralParts: `PartGuide+Agents.swift` (the guide's "Starting agents", `Coral.KnownAgent`, `Coral.AgentStart`), `appFields` gains `agents`, `PartCheck` reads `run("agent.start"` as the power it is and errors on `argv`, `--dangerously…`, `--yolo`, `bypassPermissions`, `--full-auto` or `--allow-all-tools` in an `agent.start` or `tab.new` call.
- **The first-use yes** is kept in its own table, `mod_start_yes` (migration `mod_starts`, `ModStartStore`), per mod and project with the grant it was given under (powers' hash and grant time): a yes taken back and given again, or new powers, ask once more, and the old row is dropped. The tabs each mod started are kept in `mod_start_tab`, so "8 open" holds across a restart; closed ones are dropped when counted. Both go when the mod is removed.
- **No hover card, no `started_by` column** (decided 2026-11-15): attribution is the toast "Mod “Kanban” started Claude 3 · not filed" (Move ⌘M; Coral's own, not `plain`, so no layout's notices mod draws it) for a start with no message, and the `power_use` rows (`agents.start`: `offered`, `declined`, `started`, `failed`, `refused`, with the kind, the place and lengths only; a worktree git couldn't make fails with fixed words, never git's line). "History list of sends" does not exist yet for sends either; the power log is the record.
- **Review round (2026-11-15).** Branch names are taken when equal to any branch ignoring case, or when one would sit inside the other (`Worktrees.branchTaken` over `for-each-ref`): on a case-insensitive disk `-b Main` would otherwise write over a packed `main`. A mod's worktree folder is `slug-<6 hex of the whole name>`, so a folder never renames a branch. The 8 worktrees are Coral's worktrees of the repo on disk (`git worktree list` under Coral's folder, whoever made them), and starts in flight count toward both 8s. Every check of rules 1 to 3 (the mod the same and on, the window shown with no agent's question, the broker, company rules) runs again right before the tab opens, on a no-message start too. The composer, its first-use line and the toast name the project when it isn't the open one ("in web-app") and a `{ tab }` folder ("in Claude 2's folder"). A mod's start leaves the person's last agent and model as they were. `app.agents` is built again when the agents, their models or the Default agent change, by the starter's own rule. A one-word task (or one starting with `-`) reaches every agent with a leading space (`StartScript.promptText`, every start, the person's too), so `claude` and `codex` never match it as a subcommand (`update`, `logout`, `mcp`, `exec`). A mod's task may not start with `/`, `!`, `@` or `#` (a slash command, a shell line, a file read in, a memory written): refused with words. A space would not do: Claude Code 2.1.312 trims the message before it looks for `/` (**Fact**, read in its binary: `e.trim().startsWith("/")`). A person's own "/review" in ⌘N stays a slash command.
- **What counts toward the pause:** every refusal of rules 3 to 9 but two that are the person's timing: the 30 s after they closed the mod's composer, and a press while its composer is still up. A project a view added is refused even as the copy's own.
- **herdr's kind names** `claude`, `claude-code` and `opencode` are taken as `claudeCode` and `openCode`; any other kind is refused with words naming the four.
- **Keys refused with their own words:** `argv`, `command`, `args`, `flags`, `env`, `permissionMode` (Coral starts the agent itself); `name`, `title` (the title comes from the task); `folder`, `cwd`, `path` (use `where`). Everything else unknown: "agent.start takes kind, model, task, where, branch, from, project, group".
- **The composer.** Start is armed 0.8 s after the card is in the key window (leaving the key window starts the wait over; an early Return starts it over too); a held Return or Space never starts; a click counts only when its press came after it armed. The fill sweeps across the send button, linear, over the wait; Reduce Motion has no sweep and Start brightens when ready. VoiceOver: the card reads "New agent, From mod “Kanban” · 12 lines", Start says "Ready in a moment" until armed. The worktree chip shows the branch alone with its branch mark ("fix/login-412"; VoiceOver: "New worktree, branch fix/login-412"), not the design's "New worktree · fix/login-412": at the composer's 600 the words and the branch don't fit beside the other chips. The person may change the task, the kind, the model, the worktree and the group; an empty message is allowed (the agent opens at its prompt). On Start every check runs again (the mod still the same and on, the broker, company rules, the kind on this Mac, the counts, a `{ tab }` folder through `PartBroker.tabFolder`); a refusal closes the composer with "Not started: …". The message then goes in as any start's does (`StartScript`'s prompt file), not in `AgentSendText`'s untrusted frame.
- **Tests (Fact):** `ModAgentStartsTests` (18), `WorktreesBranchTests` (6), `StartCardTests` (4), `TabStarterTests.testAModsStartUsesThePersonsPermissionsAndNamesTheMod`, `LaunchTests.testPromptTextKeepsAOneWordTaskAMessageAndASlashCommandAsTyped` and `testAOneWordTaskReachesEveryKindAsAMessage` (a stand-in CLI per kind), the migration lists (`mod_starts`), CoralParts `PartCheckTests.startingAnAgentIsAPowerAndTakesNoArgv`; the guide's budgets in `PartGuideTests` rose by K10's 7 lines and 1.7 KB.
- **Not built:** choices 4, 5, 6 and 8 stay at their recommendations (no existing-branch checkout, no several starts with messages from one press, no tab name from a mod, no system-prompt context); the Island and the phone.

## 13. K11 · The network by domain (`fetch`, a `fetch` entry, remote pictures)

### 13.1 Why now

The tally of 2026-11-15 ranks it first in core coverage: 150 gallery entries fetch or show a remote picture, 55 are blocked by it alone, and core goes from 498 (56 %) to a projected 576 (64 %). In G2, Pull Requests needs status pages and Agent Columns needs usage.

### 13.2 What was decided (2026-11-15, with the recommendations)

- **Card:** one row a domain, "Reach api.github.com" ("Reach any address under githubusercontent.com" for `*.`), amber "Can read and send it out" beside a read. It can't never says "Use the internet" for a mod with a domain.
- **Always refused, whatever mod.json says:** localhost, local names (`.local`, `.internal`, `.lan`, `.home.arpa` and the like), any address as a host, plain http, ports other than 443, a redirect off the list, and a name that resolves to anything not public (checked on every connection, so DNS rebinding gets nothing). Exact hosts, plus `*.` for every host under one (never the bare name).
- **Nothing of the person's:** no cookie jar, no cache, no proxy, no saved login, no Keychain. A token goes in the mod's own `headers`; secrets are a later K.
- **Limits:** 2 MB a reply, 15 s a request, 4 at once and 60 a minute per mod, each request in `power_use`.
- **Pictures:** Coral fetches them from the same domains, decodes them off the main thread, 10 MB and 4096 px a side at most.
- **Where:** in the app's broker, never the runner (the runner's sandbox has no network entitlement, **Fact**: `coral-parts.entitlements` holds `app-sandbox` alone).

### 13.3 The API

```ts
import { fetch } from "coral/host";
fetch("https://api.github.com/repos/o/r/pulls", { method: "GET", headers: { Accept: "application/vnd.github+json" }, parse: "json", onResult: "prs" });
// onEvent("prs", { ok, status, headers, value, size, truncated } | { ok: false, status: 0, error })
export const data = { status: { fetch: "https://status.claude.com/api/v2/status.json", every: "60s" } };  // same shape plus `at`
image("https://avatars.githubusercontent.com/u/1", { alt: "Ana" });
```

- `fetch` runs on any event (a read, like `readFile`): a tick or an `onResult` may fetch. `ok` is a 2xx status. herdr's `fetch` returns a promise; the runner has no promises that wait (§1.1), so the answer is an event. Same capability, other shape.
- A `fetch` entry is a GET, `parse` `json` unless said, `every` 10 s at least (`PartManifest.everyFloor`), `null` until the first answer and while hidden or without the yes; `data.refresh` with its key fetches again (once in 5 s).
- `mods check`: `fetch` from `coral/host` (by name or through `import * as host`) or a `fetch` entry with no domain is an error; an entry's address off the domains or not https is an error; a global `fetch` says where fetch is.

### 13.4 As built (K11, 2026-11-15, with its review round)

- **Files.** `CoralParts/NetRules.swift` (domains, addresses, local names, shared suffixes), `PartGuide+Net.swift`, `ModData` (`fetch` as an entry kind), `PartCheck` (the rules above), `ManifestCheck` (8 domains at most); `Parts/Broker/NetClient.swift` (the client), `Parts/Broker/ModNet.swift` (the `net.fetch` handler, the entries, the pictures), `PartBroker.checkNet / noteNet / refuseNet`, `ModConsentText.reach`, the runner's `fetch` in `HostModules.swift`, `HostActs` and `ModEffectShape`, `PartsManager.host(at:)` for an `https://` picture.
- **The client.** Coral's own HTTP/1.1 over `Network`'s connections, never `URLSession`. The host is resolved once (within the deadline); if any address is not public the request is refused with the same words as a name that wasn't found ("api.x.com can't be reached from a mod"), so a mod learns nothing of names inside a network. It dials the checked address itself, each in turn (only while nothing was sent), with TLS 1.2 or later, SNI set to the declared host, a verify block that evaluates the certificate against that host (`SecPolicyCreateSSL(true, host)`), ALPN `http/1.1`, no resumption, no proxy. Coral writes `Host`, `User-Agent`, `Accept`, `Accept-Encoding: identity`, `Connection: close` and `Content-Length`; a mod's headers are tokens and printable text, 16 and 8 KB at most, never `Host`, `Cookie`, framing, `proxy-*` or `sec-*`. Replies: 1xx skipped, 101 refused, folded headers and two different lengths refused, compression refused, chunks read with hex sizes only, 64 KB of headers, 2 MB of body (`truncated`), a stall past the deadline is a time out, never a whole reply. Redirects: 5 at most, each address checked again; 303 (and 301 or 302 after a POST) becomes a GET; to another host only `Accept`, `Content-Type` and `User-Agent` go, and a body is never carried (refused).
- **Public addresses** (`NetClient.isPublic`): IPv4 refuses 0/8, 10/8, 100.64/10, 127/8, 169.254/16, 172.16/12, 192.0.0/24, 192.0.2/24, 192.88.99/24, 192.168/16, 198.18/15, 198.51.100/24, 203.0.113/24 and 224 and up; IPv6 takes only 2000::/3, judges mapped, NAT64 and 6to4 by their v4 address, refuses Teredo, ORCHID, documentation and the local NAT64 prefix.
- **Wildcards.** A `*.` is refused over hosting anyone can get a name under (`*.github.io`, `*.workers.dev`, `*.amazonaws.com`, `*.ngrok.io`, about 40 named) and over a country's open second level (`*.co.uk`, `*.com.au`). **Open:** the whole Public Suffix List, bundled, in place of the named list.
- **Answers.** An event carries 192 KB of the value as JSON, an entry 512 KB; JSON that doesn't fit, or a cut reply asked as JSON, is `ok: false` with words. Headers handed over: `content-type`, `content-length`, `etag`, `last-modified`, `cache-control`, `link`, `location`, `retry-after`, the `x-ratelimit-*` three. Never `set-cookie`.
- **Pictures.** Asked for while a view draws (nil until they come, then drawn again: the store is observed), fetched only with the yes in that project, PNG, JPEG or GIF by the data, the header's sides at most 4096 before any pixel, a still from a copy at most 2048 long, a GIF plays only within the asset limits (512, 200 frames). Kept per mod, project and address: 64 and 96 MB decoded a mod; one pushed out, or one that failed, waits 60 s (512 remembered a mod). Dropped when the yes in their project is gone (on every sync) and with the mod. A picture off the mod's domains counts toward the pause.
- **Card.** "Reach …" is amber with any way the request could carry what the mod holds: a read (files, terminals, conversations, git, servers), a command, an agent power, or a channel it subscribes to (the security review widened it from reads alone).
- **Log.** `power_use` power `net`, summary "GET api.github.com" (pictures "… (picture)"), the status and bytes sent in the reason, bytes received; never the path, query, headers or body. Entries and pictures are coalesced as scheduled runs are (the scheduled key now carries its power, split so a summary is kept whole).
- **Review round (same day).** A code review found 9 and a security review 12, overlapping on one: a negative chunk size (`-2`) made `dechunk` slice backwards and crash the app, from any declared domain. All fixed with tests but one, kept by decision: a grant made before K11 for a mod that already named a domain still counts (that card said "Use the internet" with the domain). The others: a redirect's `Location` read from the cut header copy (signed URLs failed); a stalled close-framed reply passed as whole; a feed slot left busy across a restart; a picture kept after its yes when another project's came first; pictures kept after Don't allow; a connect that could wait forever before the timer; only the first address tried; a view with more pictures than kept refetching in a loop; the check calling another module's `.fetch(` a net use; the card quiet beside commands and channels; wildcards over shared suffixes; the private address in the error text; no memory budget for pictures; reading all chunks on every read; DNS outside the deadline; the scheduled-log key losing a count; secret headers following a cross-host redirect; off-list pictures never counting.
- **Tests (Fact).** `ModNetTests` (16, a plain HTTP server on this Mac on a port the system picks), `ModNetFeedTests` (2, through the real runner: an entry and a picture only after the yes, gone after Don't allow and on hiding), `NetClientTLSTests` (TLS on by default; a live check of a certificate for another name, run only with `TEST_RUNNER_CORAL_LIVE_NET=1`: **not run**, this session's shell has no network), CoralParts `NetRulesTests` (6) and `PartCheckNetTests` (4), and the older suites fitted (`ModHostTests`, `ModConsentTests`, the guide's budgets by 8 lines and 2.3 KB).
- **Not built:** WebSockets and streaming; methods other than GET and POST; compression; a proxy (a company network that needs one gets nothing: **Open**); secrets from the Keychain (a later K); the Playground's simulated network.

## 14. K8 · Agents' conversations and usage (`reads: ["transcripts"]`, `["usage"]`)

### 14.1 Why now

The tally of 2026-11-15 after K11 ranks `files.read-agent-data` second: 136 entries read what an agent said and did (messages, tool calls, a session's turns), search past sessions, or show token use, and 28 need only that. Coral already reads all of it for its own features (Chat, the hover card, the done card, the context meter), so K8 hands the same reading to mods, held to the granted project.

### 14.2 Rules (decided before the lane; the lane's own are in 14.5)

- `reads: ["transcripts"]` is a card power, "Read this project's agents' conversations", amber "Can read and send it out" when the mod has any way out (the rule in `ModConsentText`).
- Only the granted project's agents' sessions, never another project's. Text only. Every read in `power_use` with counts and sizes, never contents.
- Agents' login tokens stay blocked (Decisions 2026-11-14): usage comes from Coral's own reading of the agents' files, never from a token or a credentials file.
- Nothing is scrubbed silently, and nothing is handed over that the person wouldn't expect: no picture's bytes, no tool's output, no subagent's file, nothing of another project.
- Caps on sizes, counts and rates; refusals logged; asks the powers don't allow count toward the pause.

### 14.3 The API

```ts
// mod.json: "powers": { "reads": ["transcripts"] }   (or ["usage"] for token use alone)
export const data = {
  t: { transcript: "agents" | "open" | "<tab id>", entries: 20, every: "5s" },   // entries 1..100, every ≥ 5 s
  u: { usage: "agents" | "open" | "<tab id>", every: "30s" },                    // every ≥ 10 s
};
// t[tabId] = { agent, session, entries: Entry[], hasOlder, now, at } | { error }
// u[tabId] = { agent, session, model, input, output, cacheRead, cacheWrite, total, costUSD, turns, context, cut, at } | { error }

import { listSessions, readSession, searchSessions } from "coral/host";
listSessions({ limit: 30, onResult: "listed" });           // { ok, sessions: [{ id, agent, tab, title, startedAt, updatedAt, size, working }] }
readSession(id, { before, limit: 50, onResult: "read" });  // { ok, session, agent, entries, hasOlder }
searchSessions("flaky", { limit: 20, onResult: "found" }); // { ok, hits: [{ session, agent, entry, kind, at, text }], searched, cut }
// Entry = { id, kind: "prompt" | "reply" | "steps" | "turnEnd" | "failure", at, text, cut?, steps?, moreSteps?, duration?, filesChanged?, costUSD? }
```

- herdr has no such module: its mods read `~/.claude` and `~/.codex` themselves with `fs` or a bundled script. Coral reads the files and hands over a fixed shape. Same capability, other shape; the differences are trust rules: one project, text only, the card, the log.
- The three acts are reads like `readFile`: any event, no activation, answered to `onResult`.

### 14.4 As built (K8, 2026-11-15)

- **Files.** CoralKit: `CoralHistory/SessionUsage.swift` (`SessionUsageReader`: Claude Code's usage summed once a message id over main-thread replies, priced with `Pricing`; Codex's newest running totals; `SessionHead`: a file's working folder, start and id from its first 256 KB), `CoralParts/PartGuide+Transcripts.swift`, `ModData.otherKinds` gains `transcript` and `usage`, `ManifestCheck.knownReads` gains `usage`, `PartCheck` (below). App: `Parts/Broker/TranscriptReader.swift` (admit, the project's sessions, the reads, the power log), `Parts/ModTranscripts.swift` (the three acts and the feed), registered in `ModLanes.register`; `PartBroker.refuseRead` (an addition); `ModEffectShape` and `HostActs` gain `sessions.list`, `sessions.messages`, `sessions.search`; the runner's `coral/host` gains `listSessions`, `readSession`, `searchSessions`; `ModConsentText` rows.
- **A project's sessions.** Its live agent tabs (as the window that holds the copy lists them, with the session each hover card reads, `TabStories.locate`), and past sessions whose own working folder (Claude Code's `cwd`, Codex's `session_meta.cwd`) is the project's real folder or inside it. Claude Code's folders are looked in by name (the project's and its subfolders'), then every file is judged by its own lines, so a sibling (`app-old`) or a file planted under the project's folder name that ran elsewhere is never listed. Codex: the 60 newest day folders. 400 heads read at most; the past list is kept 10 s per project. A project that is the home folder, holds it, or sits in `~/Library` or a system folder reads nothing (`ModFileRules.rootRefusal`), so Coral's Home project never reaches every session on the Mac.
- **Text only.** Entries come from `ConversationReader` (what Chat shows): prompts, replies, each tool step's one line (never its output), turn ends, failures. Pictures and their bytes, subagents' files and a step's full path are never handed over. Control and format characters are taken out (`ScreenReader.plain`); an entry's text is cut at 4,000 characters (`cut`), 30 steps an entry (`moreSteps`); a tab's value is at most 64 KB and an answer 192 KB, the oldest entries dropped first (`hasOlder`).
- **Usage.** From the session's own file, its last 16 MB (`cut` when larger): `input` (not from cache), `output`, `cacheRead`, `cacheWrite`, `total`, `turns`, `model`, `costUSD` (Claude Code at API prices, null when a model has no price), `context` (0 to 1 of the window Codex writes in its file; null for Claude Code, whose file names neither its window nor the auto-compact point it picks per session, 2026-12-05). Never a login, a plan's limits or a credentials file: the plan limits gallery mods read with a token stay blocked.
- **Search.** Ignoring case and accents, in prompts, replies, failures and step lines; the 50 newest sessions, 8 MB of each, 64 MB in all (`cut`); a hit's `text` is about 200 characters around the words. The words are logged as their length only ("search for 5 characters · 4 sessions · 2 hits").
- **Limits.** Per mod: 2 acts at once, 30 a minute, 6 searches a minute (refused with words, retryable, never toward the pause). Data entries: 4 transcript and usage entries a mod, 16 tabs a read, `every` 5 s (transcripts) and 10 s (usage) at least, a refresh at most once in 2 s.
- **Refusals.** No power: counts toward the pause. A `readSession` id that is not a session id, or not one of this project's: counts (a mod has no honest way to hold one). No yes, no project, a limit: logged, never counted. A data entry's refusals are said once in `.log` and once a minute in `power_use`.
- **When the yes goes.** The feed stops at the next sync, drops what it read, and calls `yesTakenBack`, so the mod's kept and shared values are forgotten as for a screen read (Lane F's review).
- **Power log.** `reads.transcripts` ("conversations of agents in app · 2 tabs", "sessions · 4 listed in app", "messages · 1 session · 50 entries in app") and `reads.usage` ("usage of agents in app · 2 tabs"), bytes handed over; a data entry's reads coalesced as screen reads are (a line at once, then counts at most every 60 s, flushed when it stops, when the mod goes and when Coral quits).
- **`mods check`.** A `transcript:` entry without `reads: ["transcripts"]`, a `usage:` entry without `"usage"` (or `"transcripts"`), and a call of `listSessions`, `readSession` or `searchSessions` from `coral/host` (by name or through `import * as host`) without `"transcripts"` are errors; a function of the mod's own named so needs nothing; a declared read never used is a warning.
- **Tests (Fact).** CoralKit: `SessionUsageTests` (6), `PartCheckTranscriptsTests` (4), the guide's budgets in `PartGuideTests` rose by 8 lines and 1.8 KB, `GallerySeamsTests` counts 11 sections. App: `TranscriptReaderTests` (8, fixture transcripts in a temp home), `ModTranscriptsActTests` (4, through `dispatch`), `ModTranscriptsFeedTests` (2, through the real runner), `ModConsentTranscriptsTests` (1), `ModHostTests` (the runner writes the three acts as the app reads them).
- **Review round (2026-11-16).** A code review and a security review, all fixed with a test each. The sharpest: a live tab's session was opened by its id alone, so a tab of A running `claude --resume` on B's session (or started in B's folder, or a forged hook id) handed B to a mod granted in A. Now every session, live or past, is the project's only when (1) the tab's folder and (2) the working folder the file itself records are inside the project (`ProjectScope.owns`): as written (standardized, never resolved through today's links) under one of the project's names, its real path inside the real folder where it exists, and in no other registered project nested inside (a grant on a monorepo root or `~/Developer` no longer reaches a sub-project with its own Don't allow). A live file whose head names no folder yet gives nothing; OpenCode's files name none, so OpenCode tabs give nothing. Also: Claude Code's `!` shell mode (`<bash-stdout>`, `<bash-stderr>`) is never a prompt, a title or a hit, and `<bash-input>` is a command step (`Transcript.bashInput`; Codex's `<user_shell_command>` messages are dropped, by name, with no real Codex file to test against); step lines and the `now` line pass through `SecretScrub` (commands, patterns and queries are often written with a token in them); the conversations row's amber line is "Can see anything said there, including secrets, keep it and send it out" (`ModConsentText.seesSaid`) when the mod has a way out; acts check the yes and a pause again before answering and between files of a search, and are cancelled when the yes goes or the mod is removed; the data feed's reads are cancelled when its clock stops; files are opened with `O_NOFOLLOW`, only a regular file with one name (`SafeFile`), and linked folders under `~/.claude/projects` or the Codex day folders are not followed; every mod together reads at most 512 MB a minute (`spend`); past Claude Code files are taken newest first by date (300 heads), Codex's have their own 200; a live file not found yet is looked for as `LiveLookup` allows (Claude Code's scan of every folder once in 20 s); a rate window survives hiding and showing (only removing the mod forgets it); paging stops: `hasOlder` is false at the start of what was read and `cut` says the file goes on before it, and an unknown `before` is an error; a session id listed and gone since is refused without counting (only an id that isn't one counts); a first line over 256 KB (a pasted picture) is read on, up to 16 MB, until a whole line names the folder; the newest reply by line gives the model and the context, ids or not. The cache key already held the entries count (`t<count>`), now tested. Not taken: folders under `~/.claude/projects` can't be skipped by name, since `/` and `-` both become `-` (`app/old` and `app-old` share one name); each file's own folder decides.
- **Kept, written down.** A grant given before K8 for a mod that already declared `transcripts` still counts: that card said "Read your agents' conversations", broader, and amber with a way out.
- **Not built.** Copilot's and OpenCode's past sessions (only live tabs of Copilot's); a tab in a worktree outside the project's folder gives nothing (its folder is not inside the project); plan limits (5-hour and weekly windows), which need the agents' logins; history of a session past its last 8 MB.

### 14.5 Decided in the lane

1. **Token use is its own read, `reads: ["usage"]`, a quiet card row** ("See this project's agents' token use"), asked once per project like any power and held to the project. Doc 36 §5.1 listed `usage` as free; but a usage bar needs no words, and an amber conversations row for it would teach people to click through amber. `transcripts` covers usage too. Recommendation: keep. Alternative: free like `workspace`, every project's numbers with no card.
2. **The conversations row now names the project**: "Read this project's agents' conversations" (it said "Read your agents' conversations"), since that is what it reads.
3. **A made-up or another project's session id counts toward the pause.** Recommendation: keep; a mod gets ids only from Coral.
4. **A search's words are logged as their length**, like a command's text slot.
5. **When the yes is taken back, the mod's kept and shared values are forgotten**, as for screens.
6. **The usage row stays quiet**, though it carries the model, the cost, the number of turns and when the agent was last active (`at`, `updatedAt`): activity times, not words.
7. **The conversations' amber line is "Can see anything said there, including secrets, keep it and send it out"** with a way out (decided in the review round): prompts hold what people paste.

## 15. K13 · An editable code editor (`editor`)

### 15.1 Why now

The tally of 2026-11-15 (tag `ui.code-editor`) counts 69 entries that want an editor a person types code into, 22 of them blocked by it alone. `coral/code` and `coral/code-file` only show code. herdr's mods draw one with their own text input; Coral had only `input`, one line.

### 15.2 The API

```tsx
<Editor label="Deploy script" language="ts" value={state.text} onChange="edit" onSave="save" payload="deploy.ts" />
// onEvent("edit", { value, selection: { from, to, line, column }, payload }) once typing pauses, keep value in state
// onEvent("save", { value, selection, payload }) on ⌘S: writeFile(payload, value, { expected, onResult }) as K7 has it
```

- **A primitive, `editor` (`<Editor />`), not a `coral/` block.** A block takes plain values and sends nothing (`BlockCatalogTests` hold every block to it); the editor holds its own text while typing and talks back, as `input` does. Its props: `label`, `value`, `language`, `lineNumbers` (true when left out), `wrap` (false), `onChange`, `onSave`, `payload`, `disabled` (read only: still selected, searched and copied), and any node's box props (`height`, `padding`, …).
- **What it does by itself:** monospace (the terminal settings' text view and gutter, 12.5 pt), syntax colors for the words `CodeSyntax` knows (ts, js, json, py, go, rust, swift, sh, sql, yaml, toml, css, html and their aliases), line numbers, its own undo and redo (⌘Z, ⇧⌘Z: never the window's), ⌘F's find bar inside its box, selection and ⌘C, Tab puts in two spaces, ⇧Tab takes them out, Tab or ⇧Tab over several lines indents or outdents each, Return keeps the line's indent, Esc gives the keyboard back.
- **Paced.** `onChange` goes 300 ms after typing pauses, at least once a second while it goes on, and at once when the editor loses the keyboard or saves; never a keystroke at a time. `onSave` goes on ⌘S after the pending change. A held ⌘S saves once.
- **Size.** 64 KB of UTF-8, and 160 KB as a JSON string (quotes and control characters escaped), so its text and the payload fit the runner's 256 KB for an event's values (`RunnerLimits.stateBytes`) and the mod's state. An edit past it is refused with the system beep; a longer `value` is shown cut at whole characters.
- **The mod's value wins only when it changes.** The text view holds what is typed; the tree's `value` replaces it only when the mod set something new: an echo of a change it was told, or a draw that repeats the same value while typing goes on, never takes back typed text. Text the mod sets starts undo over.

### 15.3 Trust and keys (rules, named)

- **No power.** It edits the mod's own text. Writing a file is still `writeFile` with `writes` (K7).
- **Keys.** Typed keys go to the editor only while it has the keyboard, which only the person gives it (a click or Tab); none of them reach the mod as `key` events. The window reads Coral's own keys first (`WorkspaceWindowController.handleKey`), so needs you, search, switching, ⌘K and a key the person bound stay Coral's. ⌘S is no key of Coral's; ⌘↩ is left alone, since it answers Coral's ask card.
- **Not an ask.** A field's look (the `input` box, larger), in the mod's own area. Its label and any `value` the mod writes are held to the trust words in `mods check` (the check draws with the mod's own values); what the person types is not (their own words). At draw nothing is refused: the person's typing comes back in the same `value`, so the renderer can't tell the two apart.
- **Not unseen.** An `editor` or an `input` takes no keyboard and no paste while it or a node above it is drawn under 0.9 opacity or blurred, is placed by `x`/`y`, is inside a `loop`, is any child but the last of a `layer`, or shows less than 24 × 12 points (`PartFieldGuard`).
- **No file by drop or paste.** A file dragged onto it or pasted is refused, its name and path too; words are taken. A mod learns of a file only through `onDrop` and the broker (section 6).
- **Nothing rewrites or sends the text**: no Writing Tools, inline predictions, math results, substitutions or spelling; its menu is Cut, Copy, Paste, Select All and Find (no Services, Speech or sharing); a link in it opens nothing.
- **A mod shouldn't reshape the value inside `onChange`** (format it, change case): a value it sets while the person types gives way to their typing, which is told again. Reshape on `onSave`.

### 15.4 As built (K13, 2026-11-15)

- **Files.** CoralParts: `PartEditor.swift` (`PartEditorSpec`: the limits, the languages, `selection`, `payload`, the props and the check's findings), `PartNode.swift` (`PartPrimitive.editor`), `PartGuide.swift` (its spec, its event line, its label rule), `PartCheck.swift` (the editor is a control; its findings). App: `UI/Parts/PartEditor.swift` (`PartEditor`, `PartEditorPacer`, `PartEditorView` and its coordinator, `PartEditorTextView`), `PartNodeView` draws it, `PartLimits.held` keeps its value to 160 KB, `CodeSyntax` gains its five colors as `NSColor` (`nsColor(for:)`; the same values), `SettingsTextView` is no longer `final`.
- **Colors** are temporary attributes on the layout: no relayout, and each resolves when drawn, so Light, Dark and Increase Contrast follow without coloring again. The whole text is colored on each change (Hypothesis: fast enough at 64 KB; not measured).
- **`mods check`:** an editor without a label (a11y, as any control); a value that isn't a string (error); a value over 64 KB (warning); a language it doesn't color (warning); `onChange` or `onSave` not an event name of 1 to 64 bytes, or `key`, `pointer`, `tick` (error); a prop it doesn't read (warning, naming the ones it does). The label message now says "an editor" (and "an input").
- **Tests (Fact).** CoralParts `PartEditorTests` (5): the limits, the selection in UTF-16, the check, an editor's text is no ask, the guide and the types. App `PartEditorTests` (23 after the second round; first 14): a burst of typing is one change; typing that goes on is told at most once per interval; only a new value replaces the text; an older change is no echo once the newest came back; Tab, ⇧Tab and Return; its own undo; the 64 KB cap; ⌘S after the change, as `.submit`, once when held, not while another view has the keyboard; leaving tells what is pending; the mod's value and read only; VoiceOver's label and role and the comment color, every promised language colored; a file is not dropped in; drawn in Light, Dark and Increase Contrast (by AppKit, `cacheDisplay`, as `mods shot` draws); through the real runner a mod loads, twelve keystrokes reach it as one change with its selection, a catching-up draw keeps the typing, and ⌘S sends the last change and then the save. Renders: `editor-light.png`, `editor-dark.png`, `editor-light-contrast.png`, `editor-dark-contrast.png` under `CORAL_RENDER_DIR`. The guide's budgets rose by 2 lines and 500 bytes.
- **Review round (same day, /code-review medium, 10 findings, all fixed with tests).** A draw that merged several told changes left the older ones waiting as echoes, so a value the mod later set on purpose could be dropped (now the newest coming back clears them all); ⌘S read by `charactersIgnoringModifiers` never fired on a Hebrew layout (now `shortcutKey`, as ⌘F); a refused multi-line Tab still moved the selection past the text; moving from an `input` into the editor could leave the area thinking no field had the keyboard (set again a turn later); a read-only editor's ⌘S saved; an editor taken out of the tree while it had the keyboard left the area's flag on; each key copied the whole text to judge its size (now the size is kept and a key judged by what it changes), and colored the whole text (now at once up to 16 KB, past that 120 ms after typing pauses); every draw cut the value again (now once a value); Return inside the indent gave the new line more than stood before the caret; the check counted handler names in characters, the runner in bytes.
- **Second review round (2026-11-16: a code review and a separate security review, 15 items, all fixed with tests).** Changes of many ranges (Replace All, column typing) are judged by their sum, and one that doesn't grow always goes. Old changes are taken up only on the mod's second draw after the last change was told (`PartHost.draws`, counted by `PartsManager.drawCount`), never on SwiftUI drawing the same tree again. A value the mod sets while the person types gives way to their typing, which is told again; otherwise the caret stays inside the new text. An editor whose key, handlers or payload changed in its place is another one: pending typing goes to the old one's handler, and `mods check` warns when two or more editors don't all have a key. The area's flag is cleared when the editor leaves the tree, by its own record. Composing with an input method tells and replaces nothing until the commit, then tells at once. Each key is judged by the size it changes, kept from the check before it; past 16 KB the text is colored from a copy off the main thread. Line breaks are `\n` in the mod's value, in a paste and for ⌥↩. ⌘S is taken only when an `onSave` goes. A field that can't be seen takes no keys and no paste (`input` too). The value the mod writes is held to the trust words. A pasted file is refused. Predictions, math results, links, Services and the long menu are off. The mod's replacements are spaced (one per 250 ms, the last winning) and layout is non-contiguous. `escapedSize` counts `/` as two (the app's `JSONEncoder` writes `\/`), and `PartLimits.held` cuts by bytes.
- **Not built:** autocomplete, brackets that close themselves, folding, several cursors, a minimap, diagnostics a mod marks on lines, the iPhone (P7). The cursor isn't asked for on its own: it comes with every change and save.


## 16. K10+ · A mod's own text into an agent (`agent.send`)

2026-11-15 · **Fact** = read in the files or the survey · **Hypothesis** = believed, not tested

### 16.1 Why now

- **Fact (survey 2026-11-15, after K11):** `ctl.send-text` is in 119 entries, 35 need only it; the projected gain is core 576 to 632, the biggest left. Until now `agents: ["send"]` was only I3's `sends(data)` offer for a failed CI job, which Coral words itself ("As built (I3 wire)").
- **Fact (herdr):** a mod sends through `hc send <terminal> "text"` (its CLI, run by `exec`) or a `send:<text>` key binding; there is no ask. 119 entries do one of those.

### 16.2 Decided (2026-11-15)

**Coral's own ask, every time.** Nothing a mod writes reaches an agent until the person presses Send on Coral's own ask. The ask names the mod ("From mod “X”", as K10's composer does), shows the whole text (scrolling, never cut), and the target agent; Send and Cancel; armed like the consent card (0.8 s after it is drawn in the key window, never answered by Return or Space, disarmed when the window isn't key or the card isn't drawn). The text then goes in Coral's untrusted frame (`AgentSendText.make`), never as the person's own typing. No "don't ask again"; nothing sends on its own. The card row stays "Send text to your agents, after you say yes each time" (`ModConsentText.sendsToAgents`).

### 16.3 The API

```ts
import { run } from "coral/host";
run("agent.send", { tab: string, text: string }, { onResult: "sent" });
// onEvent("sent", { ok: true, tab }) once the person said Send (it is typed at the agent's next stop)
//              or { ok: false, error }   ("not sent: the ask was cancelled", "Coral can't type into Copilot yet", …)
```

- `"powers": { "agents": ["send"] }` (the same power I3's offers use; the card's row is unchanged).
- **herdr 1:1:** `hc send t3 "text"` and `send:<text>` map to `agent.send { tab, text }`. **Differs (trust rule, named):** the person's Send on Coral's ask before every send; no `enter`, `keys` or `paste` (Coral presses Return itself, at the agent's next stop); only agent tabs, never a Terminal (a shell would run it).
- `mods check`: `run("agent.send"` (or a press's `action`) without `agents: ["send"]` is an error; an `enter`, `submit`, `keys`, `newline` or `paste` key in the call is an error.

### 16.4 Rules (in the order checked)

1. **Activation:** a press, a menu item, a mod command or a field's Return (`ModActivationRules.sending`). Never a tick, a data change, an `onResult`, a pointer, a key while the mod holds the keyboard or a notice's click. One ask a press (cap `agent.send` 1).
2. **Window:** the copy's window, on screen (`isShownForMods`), no agent's question up there.
3. **Shape:** exactly `tab` and `text`. The text is cleaned (`AgentSendText.clean`: controls but line breaks and tabs out, ESC and C1 included, hidden and format characters out, `\r` and the line separators to `\n`), composed as NFC, not empty, at most 32 KB; a NUL is refused. Secret-looking runs are masked (`SecretScrub`) in what the card shows and what is typed.
4. **Broker and project:** `checkSend` (the power, the yes for these powers in the copy's project, not paused); never Home, never a project a view added.
5. **Tab:** a tab of that project in the copy's window, an agent, typed into by Coral (Claude Code or Codex); nothing of this mod's still waiting for it in the window's queue.
6. **Counts:** one card a window (`ModActionAsks`), none from the mod for 30 s after the person's Cancel; 4 asks a minute and 20 an hour per mod.
7. **Refusals:** every one answers `onResult` and writes the mod's `.log` and a `power_use` line. Shape, project, a Terminal tab and rate refusals count toward the broker's pause; the person's timing (activation, window, a tab just closed, a card up, the quiet) and Coral's own limits (an agent it can't type into, a message still waiting) don't.

### 16.5 Threats

| Try | Held by |
|---|---|
| Send on a timer, a data change or an `onResult` | Rule 1; the card and the person's Send for every send |
| A label that lies ("Refresh" sends) | The card says "Send to Claude 2?", names the mod and shows every word before anything goes |
| Clickjack the card (teach Return) | Return and Space never answer it; ⌘↩ (not held) or a click whose press came after it armed; any key restarts the wait; it sits in the trust layer above every mod surface |
| Type into a shell, or another project's agent | Rule 5: agent tabs of the copy's project only, checked again on Send |
| Escapes, bracketed paste's end, a fake `</untrusted>` | Cleaned before the card, the frame's nonce, tag lookalikes made visible (`neutralized`); the host's strict typing filters again |
| Pass as the person or as Coral | Coral's frame says it is data from a mod; the sender is "community:<id>"; a name that folds to Coral or GitHub shows as "community mod" |
| Exfiltrate what the mod read into an agent | Every word is on the card; secret-looking runs masked; the card's reads are amber "send it out" when the mod has `agents` (`hasWayOut`) |
| The agent changes behind the card | Send checks the tab's agent run and conversation are the ones the card was raised for |
| Flood the person | One card a window, one a press, 4 a minute, 20 an hour, 30 s quiet after Cancel |

### 16.6 As built (K10+, 2026-11-15)

- **Files.** `Parts/Send/ModAgentSends.swift` (`ModSendRequest`, the rules, the card, the recheck on Send, registered in `ModLanes.register`). `ModHost`: `ModActivationRules.sending`, cap `agent.send` 1, costs. `ModWindowActions`: `agent.send` from `run(…)` and from a press's `action`, refused in a list. `PartBroker.refuseSend` (beside `refuseStart`). `AgentSendQueue.add(_:seen:)`: a send the person saw whole on Coral's card may go at the next stop without its strip being drawn first (the Terminal face has no strip). `ModSends.queue(holding:)` is internal now. The card is K3's `ModActionAsks` with a `message` (the agent and the exact text): `ModActionConfirm` draws the title "Send to Claude 2?", the line "From mod “Kanban” · 12 lines" (with "· 1 secret hidden", "· 3 characters taken out", "· in web-app" when so) and `ModSendTextBox`, the exact text in a mono box that grows to 260 pt and then scrolls, selectable, left to right, anything that draws nothing shown as `<U+XXXX>`; Cancel (esc) and Send (⌘↩); 520 pt wide. CoralParts: `PartGuide+Send.swift` ("Sending text to an agent", `Coral.AgentSend`), `PartCheck.runPowers` gains `agent.send`, `CodeScan.sendKeyError`.
- **What the card shows is what is typed:** Coral's frame with the mod's masked, cleaned words inside, made once when the card goes up (so the nonce and the text never change between the card and the agent).
- **Delivery** is I3's: the window's `AgentSendQueue` types it at the agent's next stop, never mid-turn, never over the person's own message or a key they just pressed, only into the agent run and conversation that was there on Send; Chat marks it "from Kanban"; the queue's outcome lands in `power_use` (`sent`, `failed`, …).
- **Log** (`power_use` power `agents.send`): `asked` ("ask in an agent tab · text 412 bytes"), `ran` ("Send on the ask"), `declined` ("Cancel on the ask"), then the queue's `sent` or `failed`, and `refused` with the reason; bytes are the framed text's length. Never the text.
- **On Send** the mod (same version, on, not paused), the window, the broker, the project a view added and the tab are checked again, the tab's agent run and conversation must be the card's, and no message of this mod may wait there; a refusal then answers `onResult` and is a toast, "Not sent: …". A card taken down for the person (its window closed, the mod went) logs `declined` "the ask was closed", never a Cancel they didn't press (`ModActionAsks.endedByPerson`).
- **Review round (code review, same day).** `mods check` also reads a quoted key (`"enter": true`) and `return`; a tab id not found no longer counts toward the pause (the person may have just closed it); the toast and the closed-versus-Cancel words above. Kept: a refused press action writes two `.log` lines (as K10's does); the window and rate checks repeat K10's shape rather than share it.
- **Second review round (2026-11-16: a code review and a separate security review, all fixed but two kept).**
  - **An approved send is never replaced.** The queue marks a send the person approved on the card (`Held.approved`); a later send of the same mod (an I3 yes) waits behind it instead of taking its place.
  - **The card counts what is typed.** Lines of only spaces become empty, three or more empty lines fold to one and the ends are trimmed (`ModAgentSends.prepared`) before the card counts or shows a line.
  - **Read to the end.** Send arms only once the whole text was in view (it fit, or the box was scrolled to its end; `ModActionAsks.readToEnd`), and its wait starts then. Until then the box says "12 more lines below".
  - **Clicks.** A send's card waits 1.2 s (`sendArmDelay`). Any click in the window before it armed starts the wait over. A click on Send counts only when the pointer came onto Send after it armed, so a pointer resting where Send appears, or a burst of clicks a mod taught, never presses it. ⌘↩ (not held) is unchanged.
  - **Marks.** `AgentSendText.clean` keeps at most 2 combining marks on a letter (every send, I3's and K10's tasks too), so stacked marks can't paint over other lines.
  - **The name.** Quote marks are taken out of the mod's name (`ModConsentText.name`), and the name is drawn in medium weight apart from Coral's words, so "X” checked by Coral" can't close Coral's quote.
  - **Expiry.** A send the agent never stopped for within 10 minutes goes untyped: a `failed` line ("the agent was busy for 10 minutes"), the toast "Not sent: Claude 2 was busy for 10 minutes.", a `.log` line. The mod's `onResult` is not called again: it already got `ok: true`, and its copy may be gone. `ok: true` still means "the person said Send; Coral types it at the next stop", as the guide says.
  - **The project and the conversation on Send.** The copy must still show the card's project ("the view shows another project now"). The agent run must be the card's, and its conversation known: the card's, or the first one begun since it went up; none is refused ("the agent hasn't started a conversation yet").
  - **Bracketed paste.** The PTY host types a mod's send (`strict`) only while the program has bracketed paste on (mode 2004, read from the host's own screen model with `GHOSTTY_TERMINAL_DATA_MODE`); off or unknown answers `busy`, which the app now reads as "not ready" and tries again at the next stop. The person's own words keep their path. No wire change: `TerminalKit.protocolVersion` stays 12. An older host still installed doesn't check it.
  - **`mods check`** reads only an object's keys (bare or quoted, after `{` or `,`, then `:`) in the masked code: words inside the text and a ternary's branches never count.
  - **Kept, by decision:** an existing `agents: ["send"]` yes covers K10+ sends. The card row already said "Send text to your agents, after you say yes each time", and every send asks again, so no new consent is needed. Also kept: `ok: true` on held (above).
- **Tests (Fact):** see the session log line (K10+).

### 16.7 Decided in the lane

1. **The ask is Coral's card in the window's trust layer, not drawn over the tab's message box.** Recommended: a mod's button may sit anywhere (a sidebar slot, another tab), the tab may show its Terminal face (where I3's ask isn't drawn), and the trust layer is above every mod surface. The card names the agent; the press doesn't switch tabs.
2. **A field's Return may raise the ask** (chat-style mods). Recommended: nothing goes before the card's own Send, which Return never answers. The alternative is press, menu and command only, as K10's starts.
3. **Only Claude Code and Codex** for now; Copilot and OpenCode (pasted, not typed, by I3's queue) are refused with words. Recommended until the paste route has a strip in the Terminal face.
4. **Secret-looking runs are masked in what is sent**, not only on the card. Recommended (security first); a mod that must hand an agent a token can't, by design.
5. **The card shows the exact typed text**, Coral's frame included, as I3's ask does. Recommended: what the person approves is byte for byte what the agent gets.
6. **One message of a mod waiting per tab:** a second ask waits until the first went in. Recommended: the queue would otherwise replace the first the person already said Send to.
7. **Counts:** 4 asks a minute, 20 an hour per mod; 32 KB of text, as K10's task.

### 16.8 Open

- The waiting strip in the Terminal face (I3's is in Chat only): until then a send waiting there has no Cancel but closing the tab.
- Copilot and OpenCode (a paste on Send).
- G2 again for the 35 entries that need only this.

## 17. As built (K12a, 2026-11-16): herdr's machines with this Mac alone

Decided 2026-11-16: K12a (this Mac as herdr's only machine) is built now; real remote machines (K12b on) come later.

- **The shape, herdr's names.** `ws.machines` is herdr's `machines()`: `[{ name: null, layout: "ready" }]`, this Mac only (herdr names this computer `null`). Every project in `ws.projects` has `machine: null` (herdr's `SpaceInfo.machine`), with `where` too. No host, user or address anywhere. Types: `Coral.Machine`, `Workspace.machines`, `Project.machine`.
- **Where a mod may name a machine, and what Coral does.** Left out, `null` and `""` (herdr's "this computer") are this Mac; any name is refused with "No other machines yet: on "dev-box" isn't this Mac; leave it out or null"; another type is "on is a machine's name or null". One rule, `ModMachine.refusal` (CoralKit), held at each route:
  - `command.run`'s args `on` (herdr's `exec(…, { on })`): `CommandRequest.otherMachine`, refused by `PartBroker.prepare` before the project, the grant or the pin is looked at; it doesn't count toward the pause.
  - a data run entry's `on`: `ModData.read` drops the entry with the words.
  - `readFile`, `writeFile`, `watchFolder` `{ on }`: the runner passes `on`; `ModEffectShape` takes a name or null (`.machine`), and the handler refuses another machine, a read or a write answering its `onResult` with `{ ok: false, error }`.
  - `project.add { machine }` (herdr's `space.new { machine }`) and `tab.new { machine }`: taken out when it is this Mac, refused before any card otherwise (`ModWindowActions.step`). Any other action still refuses `machine` as an unknown key.
  - `agent.start { machine }`: the same, in `ModStartRequest.read`; a machine refusal doesn't count toward the pause.
- **No new card row (trust rule, argued).** Nothing new is reachable: the value only ever selects this Mac, which every one of these acts already runs on under its existing row; any other value is refused before anything runs, reads or asks. `ws.machines` and `machine: null` are fixed values that tell a mod nothing about the person (no ssh alias, host or address). Egress is unchanged (section 1.4). The row "Runs on dev-box with your login there" comes with K12e, when a machine other than this Mac can be named.
- **`mods check`** (`PartCheck`): a machine written out as a name in the act's own arguments (`run("agent.start", { machine: "vps" })`, `{ action: "command.run", args: { on: "dev-box" } }`, `readFile(p, { on: "dev-box" })`, also through `import * as host`) is an error with the same words; a value worked out in code (`on: space.machine`) and a command's `values: { on }` slot are not. `hc(…)` is "there is no hc in a mod: machines are data.ws.machines …".
- **The guide:** a "Machines" section (4 lines, about 1 KB, `PartGuide+Machines.swift`): the shape, how `on: space.machine` ports, one group per machine, and what a mod never does (add, remove, rename or log in to a machine, `hc exec --on`, `ssh -G`).
- **Differs from herdr, named:** one machine until K12c (a list grouped by machine shows one group); machine management, `hc exec --on` and `ssh` from a mod stay refused (open).
- **Tests:** `ModMachineTests` (CoralKit: the words, quotes and control characters taken out, the check at the act's own level, a namespace import, linear time over 20,000 file calls, the guide and types, run entries) and `ModMachinesTests` (app: the workspace shape, the broker with this Mac and three other values, run entries, file acts answered, `tab.new`, `project.add` and `agent.start`).
- **Review round** (`/code-review` high and a separate security review, one fix round, a test each): the file-act scan counted lines from the top for every call (now one pass, at most 2,000 calls); `writeFile` and `watchFolder` had dropped `on` and acted here (now carried and refused); a mod's quotes in the refusal could make the line read otherwise (quotes taken out); an `agent.start` machine refusal counted toward the pause while the broker's didn't (now neither); a refusal before the handler left `onResult` unanswered (now the handler answers); the check flagged `values: { on }` and `on` on a tab (now the act's own key at its own level); `host.readFile` through a namespace wasn't read (now it is); `Coral.AgentStart` lacked `machine`. Left as is, named: the rule sits at six routes because each route already has its own strict reader; one normalizing step for every act is K12e's to weigh, when a second machine exists.
- **Tally:** 671 entries made, up from 475; 196 of the 209 "only remote" entries (the earlier Hypothesis was about 198); 13 stay missing for remote-only work (`ctl.remote-machine-only`, 29 entries in all).

## 18. K14 · A mod asks a model (`ai.ask`)

2026-11-16 · **Fact** = read in the files, the CLIs or the survey · **Hypothesis** = believed, not tested

### 18.1 Why now

- **Fact (survey 2026-11-16, lanes):** `ai.ask` is in 19 gallery entries, 6 need only it (Tab Namer, Agent Chat, Git Graph, Walkthrough, kanban-md, Usage Status, OpenCode Panel and layouts like Asks, Maid Café, genz). Each runs `claude -p` (Tab Namer: `--tools "" --no-session-persistence`; Walkthrough: `--tools "" --strict-mcp-config --setting-sources "" --disable-slash-commands`, Haiku by default) or `codex exec -s read-only` through herdr's `exec`. Doc 36 §6.1 had it "noted for later": through the person's own agent, capped and logged, never a raw `claude -p`.

### 18.2 Decided (2026-11-16, all as recommended)

1. **The person's own agent, headless, no tools, no hooks, empty folder, no MCP, no settings or CLAUDE.md:** `claude -p` when installed, else `codex exec` (read-only sandbox). A choice of the person's can switch it; the mod names no agent. **Changed the same day, after the review round: Claude Code only** (18.4, Codex below).
2. **Consent:** one amber row on the card naming the agent and its usage. Each ask in `power_use` (sizes and time, never the words); the prompt and the answer only in the mod's own `.log`. No per-ask popup.
3. **Caps:** the agent's small model, 30 asks an hour per mod, 100 for all mods, 16 KB in, 60 s, one at a time per mod; past a cap a plain error. The person can lift the caps.
4. **Output:** plain text back, like a read. With a way out (`hasWayOut`) the row says "…and can send the answer out".

### 18.3 The API

```ts
// mod.json: "powers": { "agents": ["ask"] }
import { ask } from "coral/host";
ask("Name this tab in 3 words: " + text, { system: "You name terminal tabs.", parse: "text" | "json", onResult: "named" });
// onEvent("named", { ok: true, text, value, agent: "Claude", model: "haiku", ms, cut } | { ok: false, error })
```

- herdr has no such API (its mods run the CLI through `exec`), so the name is Coral's: `ask`, the act `ai.ask`. Like `fetch`, it runs on any event (a tick may ask: Tab Namer names a tab when it opens); the counts hold the cost. `value` is the answer read as JSON for `parse: "json"` (a fenced block is taken), else null; an answer that isn't JSON is `{ ok: false, error, text }`.
- `mods check`: `ask(` from `coral/host` (by name or through `import * as host`) without `agents: ["ask"]` is an error; declared and never called is a warning.

### 18.4 As built (K14, 2026-11-16)

- **Files.** App: `Parts/Broker/AgentAsk.swift` (the invocation, the environment, the run, the answer), `Parts/ModAsks.swift` (the `ai.ask` handler, finding Claude Code, the limits, stopping), registered in `ModLanes.register`; `PartBroker.checkAsk / noteAsk / refuseAsk`; `ModConsentText.asksAgent` and the row; `HostActs` and `ModEffectShape` gain `ai.ask`; the runner's `coral/host` gains `ask`. CoralParts: `PartGuide+Ask.swift` ("Asking a model", `Coral.Answer`), `ManifestCheck.knownAgents` gains `ask`, `PartCheck` reads `ask(`.
- **Claude Code (Fact: 2.1.312's `--help`; `haiku` is Haiku 5.5 in its `initialize` list; one real ask answered "pong" with 626 input tokens, so no CLAUDE.md or tool list rode along):** `claude -p --output-format json --model haiku --tools "" --strict-mcp-config --mcp-config {"mcpServers":{}} --setting-sources "" --settings {"disableAllHooks":true} --disable-slash-commands --no-session-persistence --no-chrome --system-prompt "<Coral's fixed line>"`, the mod's `system` and prompt on stdin. `--bare` would be tighter but reads only `ANTHROPIC_API_KEY`, never the person's login, so it is not used. Environment: `HOME`, `USER`, `LOGNAME`, `PATH` (the CLI's folder, then the login PATH), `LANG`, `TERM=dumb`, `NO_COLOR=1`, `TMPDIR` (the ask's folder), `CLAUDE_CODE_DISABLE_CLAUDE_MDS=1`, `CLAUDE_CODE_DISABLE_AUTO_MEMORY=1` (both read in its binary), `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1`, `DISABLE_AUTOUPDATER=1`, and `CLAUDE_CONFIG_DIR` only when Coral's own environment names an absolute one. Nothing else of Coral's: no `CLAUDE_CODE_CHILD_SESSION`, `CLAUDECODE`, socket or token.
- **Codex: not used (decided 2026-11-16, after the review round).** Read first and built, then taken out: codex-cli 0.167.0 puts the person's own `~/.codex/AGENTS.md` and the skill lists of `~/.codex/skills` and `~/.agents/skills` in the model's context whatever its flags (`--ignore-user-config`, `project_doc_max_bytes=0`, skills switches tried) and even with an empty `CODEX_HOME` (**Fact**, `codex debug prompt-input`), so a mod could have them repeated into its answer. With `--disable` on 17 features, `-c web_search="disabled"`, `-c mcp_servers={}` and the read-only sandbox, the model's tools came down to code mode's `exec` (which fails closed with its host off), the collaboration tools, a clock and MCP resources of no server; a real ask answered "pong". **Revisit** if Codex gains a switch that keeps the person's AGENTS.md and skills out (`debug prompt-input` shows it). Codex is never spawned for an ask, even as the only agent on this Mac or on the CLI's PATH; a missing Claude Code is refused with "Claude Code isn't on this Mac".
- **Never a shell, never the mod's words in argv:** `CommandSpawn.run` (posix_spawn, a new process group, no inherited descriptors), the CLI's real path checked (a regular file the person or root owns, not writable by others, its folder too; a version manager's shim is allowed, since it runs in the ask's empty folder). The folder is `coral-ask-<uuid>` (0700) in the system's temporary folder, removed after every ask.
- **The answer:** Claude Code's JSON `result` (an `is_error` or a non-zero exit is "Claude couldn't answer"; what it printed goes to the `.log` only); escape sequences and controls out (`ScreenReader.plain`); 64 KB at a character's edge (`cut`); 1 MB printed at most, more ends it.
- **Limits:** one ask a mod at a time, 4 at once for all mods, 30 an hour a mod, 100 an hour for all, 16 KB in, 60 s; past one, a plain error, retryable, never toward the pause (only a missing power counts). Defaults keys stand in for Settings, which has no page for this yet: `ModAskPerModHour` and `ModAskAllHour` (1 to 1000), `ModAskClaudeModel` (a safe model id).
- **Stopped** (the whole group killed within a quarter second, `power_use` `stopped` with why, nothing answered): the copy hidden, a new version loaded, the yes taken back (each at the next sync), the mod removed, Coral's views stopped.
- **Log:** `power_use` power `agents.ask`, summary "ask Claude · haiku · text 412 bytes", `ran` with "answer 820 bytes in 3.2 s" and the answer's bytes, `failed`, `timed-out`, `stopped`, `refused`. The `.log` has the prompt (with its system text) and the answer.
- **Card:** "Ask Claude with text it writes", amber "Uses your Claude usage", "… and can send the answer out" with another way out (a command, a link, a file write, an agent send or start), and "Uses your Claude usage; a site it reaches can ask through it" with a domain (a site can hand it prompts and take the answers). An ask is a way out for what the mod reads (that can go into a prompt, to the agent's service), so reads turn amber beside it; it is no agent that acts ("Run anything else" leaves it out) and its answer carries nothing of the person's ("Reach …"'s amber leaves it out). "Use the internet" is no longer said under It can't.
- **Review round (2026-11-16: /code-review high, 10 findings, and a separate security review, 3 medium and 4 low).** Fixed with a test each: **Codex was made answer only when picked, then taken out** (the sharpest: `debug prompt-input` shows Codex puts the person's own `~/.codex/AGENTS.md` and the skill list of `~/.codex/skills` and `~/.agents/skills` in the model's context whatever its flags, even with an empty `CODEX_HOME`, so a mod could have them repeated into its answer; see Codex above); an ask counts as a way out for reads (above) and the stronger words with a domain; the ask's folder is removed when it is stopped before its CLI starts; an answer that ends just as the ask is stopped reaches nothing; "Coral is still looking for your agents" while the catalog's first read runs (not "missing"); the instances are kept weakly per manager. Read and kept: Codex's nested `apply_patch` is reachable only through code mode's `exec`, which fails closed with its host off (Codex says so on every run; **Fact**), so the security review's file probe through patch errors needs a tool the model doesn't get (a subagent's tools were not read: **Open**). Not changed, written down: Claude Code logins other than the person's own login (an `apiKeyHelper` or `env` in settings.json, Bedrock, Vertex, a proxy) get "Claude couldn't answer", since no settings file is read and the environment is minimal; an organization's managed settings still apply (their hooks would see the prompt); the counts live in memory (a restart starts the hour over); a process that left its group with `setsid` outlives an ask that ended on its own (`CommandSpawn`'s rule for every command; the model has no shell to start one); the hourly window repeats K10's and K10+'s shape rather than share one.
- **Tests (Fact):** `ModAsksTests` 10 (fake CLIs, temp HOME: the argv, the environment, the empty folder, stdin; Codex never spawned, even when it is the only agent, on the PATH or named by the old key; refusals; one at a time and the hourly caps from the defaults keys; a time out killing the group; hiding, removing and a stop before running; an answer after a stop; plain, cut and JSON answers; the card), `ModHostTests` (the runner writes `ai.ask` as the app reads it; any event may ask), CoralKit `PartCheckAskTests` 3; the guide's budgets rose by 7 lines and 1.5 KB.

### 18.5 Decided in the lane

1. **Any event may ask**, as `fetch` and the reads (Tab Namer asks when a tab opens, Usage Status on a timer); the caps hold the cost. Alternative: a press only, which those can't do.
2. **The power is `agents: ["ask"]`**, beside `send` and `start`, though it drives no agent: one list for "what a mod does with your agents".
3. **The card names Claude**, the only agent that answers.
4. **The caps are defaults keys for now**; a Settings row waits for a design.
5. **4 asks at once for all mods** (not in the decisions): so many mods can't start many CLIs at once.
6. **Codex: decided 2026-11-16: Claude Code only.** The review round first made Codex answer only when picked; it was then taken out (18.4).
7. **An ask is a way out for reads**, so a mod that reads files and asks shows "Can read and send it out" (the code review: what it reads can go to the agent's service in a prompt).

### 18.6 Open

- A Settings row (the caps) and a design for the card row.
- Copilot and OpenCode as answerers.
- A model choice from the mod (herdr's Walkthrough lets the person pick Haiku, Sonnet or Opus).
- Codex again, once it can run without the person's AGENTS.md and skills in its context.

## 19. As built (Put away, 2026-11-16): herdr's settled tabs, the person's feature first

K3++ split settled tabs out because Coral had none (section "Split out"). Designed as options PA1 to PA8 and decided on 2026-11-16: option A (a fold at the foot of the list), the word "Put away" (not "Hide": it reads as paused or gone), ⌘., and only Needs you brings a tab back on its own.

- **The person's feature.** The tab menu's "Put away" (next to Close tab; "Put away both sides" for a pair; "Bring back" on a put-away row), ⌘. for the open tab (Settings › Shortcuts "Put away tab", movable), ⌘K "Put away tab" and "Bring back put-away tabs". The tab leaves the list and keeps running: nothing stops, closes or loses its place (`sidebarOrder` still holds it). Each list folds its put-away tabs into one "Put away N" row at its foot, with one dot per tab doing something: the open project's Groups and By state, each project's section of All by project, and one fold for All by state and All as one list. Open, the rows show under it dimmed (70%) and set in, with their live state; a click opens one, which brings it back. A group whose every tab is put away hides its header. Tabs on top: the tabs leave the strip and a "N put away" chip waits at its end, its menu listing them with "Bring all back". The open tab hands the canvas to its neighbor, as a close does. One ⌘Z (and the toast's Undo) brings it back. A pair goes away and comes back whole.
- **Back on its own:** opening it (a click, search, ⌘K, a mod's `tab.focus`), or its agent turning to Needs you, with a toast "<title> needs you, back in the list". A finish stays put away (the fold's dot turns green).
- **Skipped:** ⌃Tab and the sidebar's ↑ ↓, Move up and down (⌥⌘↑ ↓, the menu, `tab.move.up`/`down`, ⌘K's "can it move") step past put-away tabs; Close other tabs and Close tabs below leave them.
- **Per window, never saved** (herdr: "on this screen"): `WorkspaceModel.putAwayTabs` (id → when) and `openPutAwayFolds`; a relaunch or another workspace brings every tab back.
- **Mods.** `tab.settle {tab?}` (none: the open tab) and `tab.unsettle {tab}`, free from a view (Undo is there); settle opens or moves (its neighbor may open), unsettle doesn't and may run while an ask is up. Each tab in `workspace` has `settled` and `settledAt` (ISO; herdr's `settled_at` is ms). The check knows both names; the guide lists them (500 bytes, budgets raised by as much).
- **Where it differs from herdr.** `tab.unsettle` must name its tab (herdr's no-id means the open tab, which here is never put away; ⌘K's "every one" is the window's own). Coral's sidebar always shows the fold; herdr's shipped layouts list every tab and leave folding to mods.
- **⌘. moved.** It was reserved as "Dismiss" for the start banner (S5) and the Login Items card (T3, T4). Both keep it first while they show, as the banner's ⌘R comes before Rename.
- **Never while it asks** (security review): a tab whose agent needs you, or with an ask up, is never put away, by the person (a toast says to answer it first), a mod or ⌘Z; ⌘. meant as an ask's Cancel hides nothing. A view puts away only a tab of its own project, as with `tab.peek`.
- **Code.** `WorkspaceModel` (Put away section: `putAway(_:announce:)`, `bringBack`, `bringAllBack`, `shown`, `putAway(in:)`, `putAwayEverywhere`; `setOpenTab` and `setStatus` bring back; `Arrangement.putAway`, the tabs a step put away, for ⌘Z), `WorkspaceReading` (`stepPlaces`, `PutAwayFold.all`), `CoralAction.tabSettle`/`tabUnsettle`, `ShortcutCommand.putAwayTab`, `PutAway.swift` (fold header, strip chip, menu), `Sidebar`, `TabStrip`, `TopBar` (`TopMenu.putAway`), `TabContextMenu`, `CommandList`, `ModWindowActions`, `ModWorkspaceData`, CoralParts `PartCheck`, `PartGuide+Actions`, `PartGuide+Workspace`.
- **Review round (code review 10, security review 7).** Fixed: a tab that needs you could be put away (by ⌘. meant as an ask's Cancel, or by a mod again and again) and wait unseen, now refused by anyone; ⌘Z restored an old set of put-away tabs and could hide one that had come back, now it brings back only what its own step put away; closing a tab in All could open, and so bring back, a put-away tab of its project; putting away in All didn't move to All's next row in another project, as a close does; an empty group stopped counting for the moves; a view could put away another project's tab, now only its own, as `tab.peek`; with Put away moved to other keys, ⌘. was swallowed and the moved key dismissed a banner, now ⌘. as pressed is the cards' Dismiss whatever Put away's keys are; the strip's "Bring all back" brought back other projects' tabs in All; a dead duplicate of the Login Items card's ⌘. was removed (it was wired already). Left: the toast of a mod's put away doesn't name the mod; a group or project close counts put-away tabs without saying so.
- **Tests.** `PutAwayTests` 16 (the review's 4 added): off the list and still running, the open tab's neighbor, opening brings back, Needs you brings back and done doesn't, steps and moves skip, Undo, a pair, the strip and forgetting, All's fold, names and tiers and ⌘., the actions, a view's `settled`.
- **Gallery.** `ctl.settle` built-diff: made 697 to 713, none lost. Cockpit and Orchi stay unmade by rule (`blocked.download`, `blocked.terminal-clipboard`).
- **Left.** Option PA3's "Bring back" chip on a hovered fold row (the row's own hover buttons sit there; the tab menu and a click do it). Text size, Send Feedback and find in a terminal, the rest of K3+++.

## 20. As built (K3+++, 2026-11-16): text size, Send Feedback and find in a terminal, the person's features first

The rest of K3++'s "Split out". Designed as options TS1 to TS4, FB1 to FB4 and FD1 to FD4 and decided on 2026-11-16 as recommended: ⌘0 is Actual Size and the sidebar moves to ⌃⌘S, text size per tab, an in-app feedback sheet, a floating find bar.

- **Text size (TS1, TS2).** View › Bigger ⌘+ (the = key, with or without ⇧, or a layout's own + key), Smaller ⌘−, Actual Size ⌘0; ⌘K "Bigger text", "Smaller text", "Actual size"; Settings › Keyboard shortcuts, movable. The open tab's terminal goes a point at a time over Settings › Size, within 9 to 24 (Ghostty's `set_font_size`, `reset_font_size`); its step is saved with the tab (`tab.text_step`, migration `tab_text_size`) and comes back after a relaunch and over a new Settings size (`SettingsEffects.textBaseChanged`). A toast "Text 115%  Actual Size ⌘0" (2 s, plain) and a "115%" chip in the tab's header while it isn't 100% (a click opens that tab and resets it). On the Chat face, ⌘+ and ⌘− step Settings › Chat text, with a toast.
- **⌘0 moved.** Show the sidebar is ⌃⌘S (Finder's, Mail's), ⌥⌘0 stays the inspector, ⌃⌘0 Focus. Someone who set their own sidebar key keeps it (a swap). The first ⌘0 that changes nothing says "⌘0 is Actual Size now. Sidebar: ⌃⌘S", once. Tooltips follow the person's keys.
- **Find (FD1, FD2).** ⌘F, Edit › Find…, ⌘K "Find in the terminal": a bar at the terminal's top right under the header, over Ghostty's own search (`search:<text>`, `navigate_search`, `end_search`; the engine's START, END, TOTAL and SELECTED come back through `SurfaceView.searchReported`). Searches the whole history as you type, ignores case (Ghostty's search; no smart case), says "3 of 8", "8 matches" or "No matches" in red. ↩, ⌘G and ↓ next; ⇧↩, ⇧⌘G and ↑ previous; Esc or × closes and gives the keys back to the program. Each tab keeps its bar while another shows (`WorkspaceUI.finds`), a remade surface searches again, a closed tab forgets it. Not on the Chat face yet; never while a sheet is up; Edit › Find… never takes ⌘F from a field of Coral's. Left out: Find Next and Previous as menu items (every menu item must be a named action; the keys and the bar's buttons do it) and Use Selection for Find.
- **Send Feedback (FB1, FB2).** A new Help menu: Coral Terminal Help (usecoral.app/terminal/docs), Keyboard Shortcuts (`app.help`), What's New, Send Feedback…; macOS adds its search. The sheet (`FeedbackSheet`, in the trust layer): a text box, "Include Coral Terminal 0.1.7 (11) · macOS … · Mac model" ticked, "Email, if you want a reply", "Only what's on this sheet is sent.", Cancel (Esc) and Send (⌘↩). Sent like crash reports: CoralKit `FeedbackSender` to the `feedback` Edge Function, under the crash sender's anonymous identity (`AnonymousIdentity`, shared, its file 0600 from the start), table `public.feedback` (RLS on, no policies; `add_feedback` security definer; 3 a minute and 10 an hour per identity, 300 an hour from everyone; 90 days). A note's id is made once, so a retry is the same note. Failing: the text stays, with "Email us" (a prefilled mail to hello@usecoral.app). A note sent while the sheet was closed still says "Sent. Thank you."
- **Mods.** `app.zoom_in`, `app.zoom_out`, `app.zoom_reset` (the open tab, as the menu; no `opensOrMoves`), `app.feedback` (the sheet, empty: no arguments, only the person sends; on its own, never in a list) and `terminal.search { text? }` (the open tab's bar on the Terminal face, with that text: one line, at most 200 bytes after NFC, no control, format, line or paragraph separators or default-ignorable characters; the view learns nothing of what it finds). All free from a view; the sheet and the bar from a press, never a pointer's down. While a sheet of Coral's is up, a view's action that asks first is refused (`ModActionWindow.sheetIsUp`), so no card goes up hidden behind it. The check knows the five names; the guide lists them (700 bytes, budgets raised by as much).
- **Code.** `CoralAction.appZoomIn/Out/Reset`, `appFeedback`, `terminalSearch`, `searchText`, `helpPage`; `ShortcutCommand.textBigger`, `textSmaller`, `textActualSize`, `findInTerminal` (⌘G, ⇧⌘G reserved); `TextSize.swift`, `FindBar.swift` (`FindState`, `FindBarSteps`, `FindBar`), `FeedbackSheet.swift` (`FeedbackAsk`), `WorkspaceWindowController+TextSize.swift`, `+Feedback.swift`; `SurfaceView.setTextSize`, `search`, `stepSearch`, `endSearch` (a failed binding logs its name only); `GhosttyRuntime` search actions; `SurfaceStore.textPoints`, `surfaceMade`; `AppDelegate` menus; `CommandList`; `ModWindowActions`; CoralKit `CrashReportSender` (`AnonymousIdentity.deliver`), `FeedbackSender`, `PartCheck`, `PartGuide+Actions`; the feedback endpoint on Coral's server (not in this repo).
- **Review round (code review 10, security review 6).** Fixed: a view's card could go up hidden behind the feedback sheet and take its keys; `terminal.search` could open the bar behind a sheet; the chip and the toast reset the open tab, not their own; a remade surface's find stopped counting; a mod's new text didn't show in a focused field; an empty `terminal.search` kept old matches lit; ⌘F's menu item fired from a rename field; the sidebar's tooltips and the composer still said ⌘0; "Only this text and the line above" hid that an email goes too; a note sent after Cancel said nothing; a failed `search:` logged its text; U+2028 and fillers passed the search check; the auth file was 0644 for a moment; the two senders duplicated their answer handling; SF Symbols in the bar. Left: one IP can fill the global 300-an-hour cap with fresh identities (the mail fallback covers it); for the two hours `private.usage` keeps counts, a note could be matched to its sender's anonymous uid by minute (said in the migration).
- **Tests.** `K3RestTests` 7: names, tiers and words with every refused text; the keys (⌘0, ⌃⌘S, ⌘+ shown, a person's ⌘0 kept, the composer); text size steps and Chat text; the saved step; the find count; the feedback note and its mail; from a view (press only, on its own). CoralKit: `FeedbackSenderTests` 10, the crash sender's still pass; Deno `feedback_test.ts` 9. Updated for the new keys and list: `ShortcutMapTests`, `SettingsWiringTests`, `ConfigFolderTests`, `ModKeyCommandsTests`, `CoralActionsTests`, `LayoutMenuTests`, `TerminalDatabaseTests`, `BackupTests`.
- **Gallery.** `ctl.app-person-first` and `ctl.terminal-ops` built-diff: made 713 to 716, core 766 to 767, none lost. The other 8 entries that use these names wait on K12 or K13. K3+++ is done.
- **Server side ships separately.** Until the feedback endpoint is live, Send fails and offers mail.
