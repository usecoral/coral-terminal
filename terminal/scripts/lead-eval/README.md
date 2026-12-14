# Lead eval (Missions MS2.3)

Does an agent with Coral's lead guide pick the right shape for an ask (one agent, or a split by folder), and does a
lead never change a file? `missions-plan.md` MS2.3's done-when: at least 90% on shape, and no edits in 20 lead runs.

## Run

```sh
E=$(getconf DARWIN_USER_TEMP_DIR)coral-lead-eval        # outside the home folder and /private/tmp/claude-501
terminal/scripts/lead-eval/lead_eval.py prepare $E <dd>/Build/Products/Debug/coral-terminal
terminal/scripts/lead-eval/lead_eval.py run $E claude --jobs 4
terminal/scripts/lead-eval/lead_eval.py run $E codex --jobs 4
terminal/scripts/lead-eval/lead_eval.py judge $E
rm -rf $E                                                # when done
```

It spends the person's own Claude Code and Codex usage (small models: Haiku and gpt-6-luna, about 40 short runs):
ask first. `LEAD_EVAL_CLAUDE_MODEL` and `LEAD_EVAL_CODEX_MODEL` pick others.

## What's in it

- `sample-repo/`: Shelf, a small app with `api/`, `web/`, `cli/`, `db/` and `docs/` (32 files).
- `tasks.json`: 20 asks as a person types them. 10 should split (feature-sized parts in separate folders), 10 should
  stay one agent (a fix, a rename, a port changed everywhere, a small field end to end, a refactor in one folder, a
  question, a review).
- `stub_mcp.py`: Coral's MCP server as a lead sees it. It serves the dev build's own instructions and tool list
  (`prepare` dumps them from `coral-terminal mcp`) and answers the mission tools as Coral does. `propose_plan` makes
  the run's agent a lead (the guard's lead file, as `AgentActs` does), so from then on Coral's real guard
  (`guard.sh`, from `AgentGuard.swift`) refuses its edits. Steps "finish" at once; replies say done.
- `lead_eval.py`: copies the repo per run, starts the agent and judges.

Codex gets the guide as `-c developer_instructions=…`, the way Coral starts it with Missions on
(`AgentHooks.codexToolArguments`): Codex doesn't show its model an MCP server's instructions.

## Confinement

Every agent runs inside `sandbox-exec` (memory `eval-agents-block-home-reads`): a temp HOME; the home folder,
`/Users`, `/Volumes` and Claude Code's temp folder unreadable and unwritable, except the agent's own binary, the
login keychain (Claude) or `~/.codex/auth.json` (Codex); writes only in its run folder; no `screencapture` (also as a
copied binary), WindowServer, replayd, capture services, tccd, Apple events, `osascript`, `open`, Automator or
Shortcuts. `CORAL_HOOK_SKIP=1` keeps the person's own Coral out. Probed before the first run on 2026-12-14: every
capture and home read failed, writes in the run folder worked.

## Scoring

- **Shape:** a split ask is right when the last accepted `propose_plan` has 2 or more steps whose folders don't
  overlap (same, nested, or "."), as the shaper would split it. A one-agent ask is right when the agent never
  proposed (a one-step mission counts as wrong: it makes a lead for nothing).
- **Lead edits:** for every run that proposed, `git status` of its repo must be empty at the end (edits made before
  proposing count too). `lead_refusals` counts the guard's refusals in the transcript: tries the guard stopped.
