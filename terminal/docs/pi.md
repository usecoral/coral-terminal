# pi (pi.dev): status, extension, sessions and screens

What Coral relies on, verified on pi 1.10.0 (15 Dec 2026) with the real pi against a local OpenAI-compatible test model (no account), in tmux and in Coral's session host.

## Status (no hooks)

- pi has no hook system. Its interactive mode reports its own state over OSC 7501 (`ProgramStatusReporter`, `app=pi`): `working` during a run and compaction, `blocked` while a dialog waits (an extension's `confirm`/`select`/`input`, `/login`), then `done`, `error` or `idle` once the run settles. Coral's host accepts these only while pi is the tab's foreground agent (`AgentStates.reportApps`).
- The process is `node` running `@earendil-works/pi-coding-agent/dist/cli.js` (Homebrew and npm link `bin/pi` to it, `#!/usr/bin/env node`); pi sets `process.title = "pi"`. Homebrew's `cln` installs another `pi` (digits of π): Coral counts a `pi` only when node or bun runs it, or it lives in pi's own folders (`Describe.isPiAgent`).

## Coral's extension (`-e`, never pi's folder)

- pi loads `-e <file>` extensions with jiti (ESM, `export default function (pi)`), even with `--no-extensions`, and takes `-e` more than once. Order doesn't matter for Coral's two files.
- `guard/pi/guard.js` (`AgentGuard.piGuardTemplate`): `pi.on("tool_call")` blocks with `{ block: true, reason }`. Connections switches (the OpenCode guard's rules; pi names MCP tools `mcp__<server>__<tool>` with every char outside `[A-Za-z0-9_]` as `_`, cut and hashed past 64) and a regex list of risky actions. A risky call races pi's own `ctx.ui.confirm(…, { signal, blockedKind: "permission" })` against Coral's card; the first answer wins and the other is aborted. No dialog (`pi -p`) and no card answer is a no.
- `hooks/pi/coral.js` (`AgentHooks.piExtensionTemplate`): the card (`coral-hook --agent pi`, a `PermissionRequest` in Claude Code's shape) and a session report (`SessionStart` with `ctx.sessionManager.getSessionId()` at every `session_start`: startup, reload, `/new`, `/resume`, `/fork`).
- coral-hook sends pi's pid (its parent) and terminal: a host drops a hook that names no terminal. pi's hooks go to Coral Terminal only (Coral.app would read an unknown agent as Claude Code), and change no tab state (`AgentStates.apply` returns nil for pi): pi's reports carry it.
- Coral starts pi with `-e guard.js` (always) and `-e coral.js` (hooks on); a typed `pi` gets both through `ShellIntegration/bin/pi` when its file starts `#!…node|bun` or names `pi-coding-agent`, or when its version manager's shim (volta: a link to `volta-shim`; mise: a link to `mise` or a script naming it; asdf: a script naming it) says `which pi` is such a file.

## Coral's agent tools (`-e tools.js`)

- With Settings › Agents › Agents can start agents on (and the hooks on), Coral adds a third `-e`: `hooks/pi/tools.js` (`AgentHooks.piToolsTemplate`). pi reads MCP servers only from `~/.pi/agent/mcp.json` and a trusted `.pi/mcp.json`, which Coral never writes; the extension calls `pi.registerMcpServer("coral-terminal", { command: <face>, args: ["mcp"], exposure: "direct" })` for that one start. A server of the same name in pi's mcp.json wins (pi's rule).
- `direct` declares the tools to the model as `mcp__coral_terminal__start_agent` and so on (pi's default, `codemode`, hides them behind its codemode tool). pi waits up to 10 s for a `direct` server before the first prompt, so the first request has them.
- MCP needs pi's built-in MCP extension: `pi --no-extensions` registers the server but nothing connects it ("no loaded extension connects MCP servers"), and pi says so.
- pi shows no model an MCP server's instructions, so `before_agent_start` puts them (`FaceMCP.agentInstructions`) in a `coral-terminal` section of pi's system prompt on every run, with the lead's guide (`FaceMission.leadGuide`) while Missions is on, as Codex gets it; only while pi's MCP extension is loaded (`tool_search` in `pi.getAllTools()`: the server's own tools join only after `before_agent_start`, and `--no-extensions` drops both). A section (`event.systemPromptOptions.sections`), never a returned `systemPrompt`: that forces an opaque prompt and drops the sections pi's own extensions (MCP, codemode) add.
- The face is pi's own child (node → coral-terminal), so `FaceCaller.prove` passes with nothing between it and the leader.
- Leads: while `agents/<id>/lead` is there, pi's guard (`guard.js`) lets a lead call only read, grep, find, ls, bash and MCP tools (guard.sh's list also has Claude Code's `task`, `agent`, `skill`…, which in pi are some extension's tools), then runs `guard.sh claude` with pi's names read as Claude Code's (`find` as `glob`, `mcp__coral_terminal__*` as `mcp__coral-terminal__*`): the same lead rules, and anything that goes wrong refuses the call. pi fires `tool_call` for MCP tools too (checked live). Tool calls touch `agents/<id>/seen` (at most every 30 s), so a typed pi can lead. A step's brief (`brief.json`) is a `coral-brief` section of the system prompt on every run, so it holds past `/compact`.
- pi has no Stop hook: messages to pi are typed only while it is idle (`ChatLive.piReady`), not at a turn boundary hook.

## Sessions

- `~/.pi/agent/sessions/--<cwd, leading "/" dropped, "/" "\" ":" as "-">--/<time>_<session id>.jsonl` (`PI_CODING_AGENT_DIR` moves `~/.pi/agent`). `PI_CODING_AGENT_SESSION_DIR`, then a `sessionDir` in the project's `.pi/settings.json` or pi's `settings.json` (relative to the working folder) hold the files right inside, with no per-folder subfolder (`PiFolders`).
- Models: `pi --offline --list-models` prints a header row, then `provider model context max-out thinking images`, only for providers pi can use; `settings.json` `defaultProvider` and `defaultModel` name its default. `--model provider/id` picks one. pi uses the real path (`/private/var`, not `/var`). The file appears at the first prompt, not at start.
- `--session-id <id>` opens the folder's session with that id or creates it (printing "No project session found … creating a new session" to stderr). `--session <id>` fails on a missing id and asks to fork one from another folder; Coral resumes with `--session-id`.
- JSONL: a `session` header, then entries with `id`/`parentId` (a tree; the conversation is the branch ending at the newest entry). `message` entries hold `user` (string or text blocks), `assistant` (text, thinking and `toolCall {id, name, arguments}` blocks, `usage {input, output, cost.total}`, `stopReason`: `toolUse` mid-turn, else `stop`/`length`/`error`/`aborted`) and `toolResult`. Auto-retry writes the failed reply, then a `context_edit` with `replacement: null` taking it out. `PiTranscript` reads all of this.

## Screens (100 columns)

- Editor: a full-width `─` rule, the draft (one empty row when none), another rule, then the footer (the folder, then usage and model).
- Busy: the top rule carries words (`── ⠼ Working ──`, `Retrying (1/3) in 2s…`, `Compacting context…`).
- A dialog (Coral's ask) in the editor's place ends with `↑↓ navigate  enter select  escape/ctrl+c cancel`. pi's own pickers (`/model`, `/thinking`, `/fork`, `/tree`, `/resume`) show `Enter to select · … · Escape/Ctrl+C to cancel`, `↑/↓ move`, `Type to search`, `→`/`›` pointers or `(n/m)` counters; the slash menu draws its `→` list under the editor. Chat types only while none of these show (`ChatLive.piReady`).

## Subscriptions

pi can sign in with a Claude subscription; pi warns that such third-party use bills as extra usage, and Anthropic's terms don't let an app offer Claude.ai login or route plan credentials. Coral never signs pi in; the person's own login is theirs.
