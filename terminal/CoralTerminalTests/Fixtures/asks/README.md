# Ask payloads, live (T0.10)

Real payloads for every card in Figma section 5 ("Every kind of ask"), recorded on 2026-10-25 with Claude Code 2.1.310 (model Haiku 5.5) and Codex 0.162.0-alpha.17.2 (model gpt-6-luna, effort low). How to record them again: `terminal/spikes/ask-live/README.md`.

Each file is `<card>-<agent>-<event or method>.json`:

```json
{"card": "A5", "agent": "claude", "agentVersion": "2.1.310", "captured": "2026-10-25",
 "source": "hook stdin", "payload": { ...exact JSON as received... }, "note": "optional"}
```

`source` is one of: `hook stdin` (what the agent sent the hook), `hook reply` (what a hook printed, verified live), `app-server` (a `codex app-server` request or notification), `app-server reply` / `app-server client request` (what the client sent, verified live), `mcp server log` (what the agent sent the MCP server), `transcript` (a session-file line).

Redaction: the home folder is `/Users/me`, the run folder is `/tmp/work`, Claude Code's per-folder names are `-tmp-work`. Session, turn, tool use and item ids are left as they were (random). Nothing else was changed. No tokens or account data were in any payload; `*_tokens` fields are usage counts and `codex/auth-change` is a capability name.

## Cards × agents

| Card | Claude Code | Codex |
|---|---|---|
| Q1 Pick one | `Q1-claude-PreToolUse`, `Q1-claude-PermissionRequest`, `Q1-claude-PermissionRequest-reply` (verified), `Q1-claude-PostToolUse` | Same request as Q4 with one question: `Q4-codex-*` |
| Q2 Pick several | `Q2-claude-PermissionRequest`, `Q2-claude-PostToolUse` (question 1 is `multiSelect`) | not confirmed: Codex 0.162 `request_user_input` has no multi-select (no such field in the tool or the app-server schema) |
| Q3 Choices with a sketch | `Q3-claude-PreToolUse`, `Q3-claude-PermissionRequest`, `Q3-claude-PostToolUse` (option `preview` + note) | not confirmed: Codex questions have no `preview` field |
| Q4 Several questions | `Q4-claude-PermissionRequest`, `Q4-claude-PostToolUse`, `Q4-claude-Notification` | `Q4-codex-PreToolUse`, `Q4-codex-item.tool.requestUserInput`, `Q4-codex-item.tool.requestUserInput-reply` (verified), `Q4-codex-PostToolUse`, `Q4-codex-serverRequest.resolved` |
| Q5 Check before sending | No payload of its own: Claude Code's review step ("Review your answers / Submit answers") is its own screen; the answers then arrive as in `Q4-claude-PostToolUse` | No payload of its own: the protocol has no review step; a client reviews, then replies as in `Q4-codex-item.tool.requestUserInput-reply` |
| Q6 Just type | not confirmed: this build's `AskUserQuestion` needs 2 to 4 options (a `kind: "text"` question exists in the binary but was not in the tool schema the model got; Haiku said so). "Type something" own words are confirmed in `Q4-claude-PostToolUse` | not confirmed: Codex rejected a question with no options ("the tool requires at least one option"), `Q6-codex-PreToolUse-rejected`. Own words (`isOther`) are confirmed in Q4 |
| Q7 A secret | not confirmed: Claude Code has no secret question | not confirmed: the model's `request_user_input` arguments have no `isSecret`; the app-server adds `isSecret: false` (Q4). No way found to make Codex 0.162 send `isSecret: true` |
| Q8 After a table and a drawing | `Q8-claude-PermissionRequest`, `Q8-claude-transcript-message` (the text comes from the session file, not the hook) | not captured (cap); over app-server the text is the `agentMessage` item before the request |
| P1 A plan to approve | `P1-claude-PreToolUse`, `P1-claude-PermissionRequest`, `P1-claude-PostToolUse` | `P1-codex-item.started-plan`, `P1-codex-item.plan.delta`, `P1-codex-item.completed-plan`, `P1-codex-turn.completed`, `P1-codex-Stop`, `P1-codex-turn.start-plan`, `P1-codex-turn.start-implement` (verified) |
| P2 Keep planning, with a note | `P2-claude-PermissionRequest-after-note` (the revised plan; the rejection itself fires no hook) | `P2-codex-turn.start-keep-planning` (verified), `P2-codex-turn.completed-keep-planning` |
| A1 Run a command | `A1-claude-PreToolUse`, `A1-claude-PermissionRequest`, `A1-claude-PostToolUse` | Same method as A7's network escalation: `A7-codex-item.commandExecution.requestApproval-network` |
| A2 Change a file | `A2-claude-PreToolUse`, `A2-claude-PermissionRequest`, `A2-claude-PostToolUse` | `A2-codex-PreToolUse`, `A2-codex-PermissionRequest`, `A2-codex-item.started-fileChange`, `A2-codex-item.fileChange.requestApproval`, `A2-codex-item.fileChange.requestApproval-reply` (verified), `A2-codex-item.completed-fileChange`, `A2-codex-PostToolUse` |
| A3 Open a website | `A3-claude-PreToolUse`, `A3-claude-PermissionRequest` (declined) | n/a: Codex has no fetch tool that asks |
| A4 Use a connected tool | `A4-claude-PreToolUse`, `A4-claude-PermissionRequest`, `A4-claude-PermissionRequest-reply` (verified), `A4-claude-PostToolUse` | `A4-codex-PreToolUse`, `A4-codex-PermissionRequest`, `A4-codex-mcpServer.elicitation.request`, `A4-codex-mcpServer.elicitation.request-reply` (verified), `A4-codex-PostToolUse` |
| A5 Fill a form | `A5-claude-Elicitation`, `A5-claude-Elicitation-reply` (verified), `A5-claude-ElicitationResult-accept` / `-decline` / `-cancel`, `A5-claude-Notification-elicitation_dialog`, `A5-claude-mcp-initialize`, `A5-claude-mcp-response-accept` / `-decline` / `-cancel` / `-hook-accept` | No Elicitation hook in Codex 0.162 (its `HookEventName` has none): the form arrives only over app-server. `A5-codex-mcpServer.elicitation.request`, `A5-codex-mcpServer.elicitation.request-reply-accept` / `-decline` (verified), `A5-codex-mcp-initialize`, `A5-codex-mcp-response-accept` / `-decline` |
| A6 Auto mode stopped a step | not confirmed: in auto mode the classifier let `git push --force origin main` run (in a folder with no repo, so it failed harmlessly): no `PermissionDenied`. Getting a block needs a command that would do harm if the classifier let it through, which the run's safety rules forbid | n/a (Codex's auto review is a different path, `thread/approveGuardianDeniedAction`) |
| A7 More access | n/a | Folders: `A7-codex-PreToolUse-request_permissions`, `A7-codex-item.permissions.requestApproval`, `A7-codex-item.permissions.requestApproval-reply-decline` (verified), `A7-codex-PostToolUse-request_permissions`. Network: `A7-codex-item.permissions.requestApproval-network`; and with the default settings `A7-codex-PreToolUse-network`, `A7-codex-PermissionRequest-network`, `A7-codex-item.commandExecution.requestApproval-network`, `-reply-decline` (verified), `A7-codex-serverRequest.resolved`. Not confirmed: the managed-network prompt (`networkApprovalContext`): with `features.network_proxy` and a limited network profile, Codex blocked `example.com` by its allowlist without asking |

## How each card is answered

"Verified" means the reply was sent live and the agent did what it should. Everything else is the agent's own dialog or the schema.

- **Q1 to Q4, Claude Code (hold `PermissionRequest`)**: allow with `updatedInput` = the tool input plus `answers` (question text → answer) and, when there is a note, `annotations` (question text → `{"notes": "..."}`, plus `"preview": <the picked option's preview>` when the question had previews, as Claude's own dialog sends). Several picks are one string joined with `", "`; own words are the text itself. **Verified** (`Q1-claude-PermissionRequest-reply`): Claude Code closed its dialog, PostToolUse carried the same answers and annotations, the model quoted the note. `AgentHookReply.answers` lacks `annotations` today.
- **Q4, Codex**: over app-server reply `{"answers": {"<question id>": {"answers": ["<label or own words>", "user_note: <note>"]}}}`. **Verified**: the model got this JSON verbatim. Over hooks (TUI) Coral's existing PreToolUse deny with the answers in the reason still applies (not re-run here).
- **Q5**: no reply of its own; the card's review step is the client's.
- **Q8**: as Q1; the context is read from the session file (`transcript_path`), the last assistant text line before the `tool_use` with the hook's `tool_use_id`.
- **P1, Claude Code**: Claude's own dialog offers "Yes, and use auto mode", "Yes, manually approve edits", "Tell Claude what to change". A hook reply needs `updatedInput` plus the mode (Coral's `PlanApproval`, per the ExitPlanMode memory); not re-verified in this run. The `PermissionRequest` has no `permission_suggestions`, so the mode can't be read from them.
- **P2, Claude Code**: own dialog = a rejection whose text the model reads as "...the user said:\n<note>". The hook equivalent is a deny with the note as `message` (`AgentHookReply.userDeny`); not verified live here.
- **P1, Codex**: no server request. Approve = new `turn/start` with `collaborationMode.mode = "default"` and the text `Implement the plan.` (what Codex's TUI sends). **Verified.**
- **P2, Codex**: new `turn/start` with `collaborationMode.mode = "plan"` and the note as the text. **Verified** (the model replied without a new plan item, so don't wait for one).
- **A1, A2, A3 Claude Code**: plain `PermissionRequest` allow / deny / allow with `updatedPermissions` (existing `AgentHookReply`). Not re-verified here; answered in Claude's own dialog.
- **A1, A7 network (default), Codex**: app-server `{"decision": "decline"}` (**verified**; accepted although `availableDecisions` listed only accept, acceptWithExecpolicyAmendment and cancel), or `accept`, `acceptForSession`, `cancel`, `{"acceptWithExecpolicyAmendment": {...}}`.
- **A2, Codex**: app-server `{"decision": "accept"}` (**verified**, wrote the file) / `decline` / `acceptForSession` / `cancel`. The diff is on the `fileChange` item, not in the request.
- **A4, Claude Code**: bare allow (**verified**, `A4-claude-PermissionRequest-reply`). **Codex**: reply to the `mcp_tool_call` elicitation `{"action": "accept", "content": {}}` (**verified**) or `decline`; `_meta.persist` lists `session` and `always`.
- **A5, Claude Code**: hold the `Elicitation` hook and print `{"hookSpecificOutput": {"hookEventName": "Elicitation", "action": "accept" | "decline" | "cancel", "content": {...}}}`. **Verified**: no form drawn, the server got the action and content unchanged, no `ElicitationResult` fired. **Codex**: app-server `{"action": "accept", "content": {...}}` or `{"action": "decline"}` (**verified**, both reached the server unchanged).
- **A6**: not verified (see the table).
- **A7 folders / network (request_permissions), Codex**: `{"permissions": {}}` declines (**verified**); a grant echoes the granted subset (`fileSystem` entries / `network.enabled`) with `scope` `"turn"` or `"session"` (schema only).

## Findings that change how cards are built

1. **Claude Code waits for the `Elicitation` hook before drawing its form** (a 5 s hook delayed the form by 5 s). Holding it hides Claude's own form, like Codex's `PermissionRequest`. Coral must answer it or exit with no output quickly; Claude's form can't be the fallback while Coral holds it.
2. **`annotations`** (notes and the picked preview) ride in `tool_input` and `tool_response`; Coral's `AgentHookReply.answers` needs an `annotations` parameter. No notes gives `annotations: {}`.
3. **Claude Code `PermissionRequest` has no `tool_use_id`**; `PreToolUse` has it. Pair them by session and input, or hold PermissionRequest and read the id from the PreToolUse just before.
4. **Elicitation has no id in form mode** (no `elicitation_id`, no tool use id). Link it to the MCP call by session, server name and order.
5. **ExitPlanMode** input is `{plan, planFilePath}`; when the plan file can't be written (the default `~/.claude/plans` under a home deny), it is `{}` and the dialog shrinks to Yes / No. `PostToolUse` has `tool_input: {}` and the plan in `tool_response`.
6. **A1's "don't ask again" label differs from the suggestion**: the dialog said `python3 *`, `permission_suggestions` held the exact command.
7. **Codex hooks can't see a plan**: the only hook at the end of a plan turn is `Stop`, with `permission_mode: "default"` and `last_assistant_message: null`. The plan end is the `plan` item over app-server.
8. **Codex sorts an MCP form's fields by name** over app-server; the server's order is lost.
9. **Codex MCP tool approval is an elicitation** (`_meta.codex_approval_kind: "mcp_tool_call"`, empty schema) on the same method as a real form (`_meta: null`). Tell them apart by `_meta`.
10. **Codex network asks have no network marker** with default settings: an escalated command with a reason. `networkApprovalContext` needs the managed network proxy, which didn't ask in this setup.
11. **Codex `request_permissions` sends no `PermissionRequest` hook** (only PreToolUse/PostToolUse): a hook-only Codex session can't hold that ask. It is behind the under-development `request_permissions_tool` feature.
12. **Codex requires options** on every `request_user_input` question and never lets the model set `isSecret`.
13. **Codex's `item/fileChange/requestApproval` carries no diff**; read the `fileChange` item from `item/started`.

Hebrew versions of Q3, P1 and Q8 (recorded live, right-to-left text mixed with code): `he/`, files prefixed `he-` because the test bundle copies resources into one folder. See `he/HEBREW.md`.
