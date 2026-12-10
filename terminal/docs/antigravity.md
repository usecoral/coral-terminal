# Antigravity CLI (`agy`): hooks, log and transcripts

What Coral relies on, verified on `agy` 1.5.26 (8 Dec 2026) in a throwaway project with workspace hooks.

## Hooks

- **Where:** global `~/.gemini/config/hooks.json`, workspace `.agents/hooks.json` (trusted folders only), and plugins' own `hooks.json`; all load together. Hooks in `~/.gemini/antigravity-cli/settings.json` are not read.
- **Shape:** the top level maps a hook *name* to its events, so a tool can own one key and never touch the user's: `{"coral": {"PreToolUse": [{"matcher": "*", "hooks": [{"type": "command", "command": "…", "timeout": 3600}]}], "Stop": [{"type": "command", "command": "…"}]}}`. Tool events take `matcher` groups; `SessionStart`, `PreInvocation`, `PostInvocation` and `Stop` take handlers directly. Timeout is in seconds (default 30).
- **No hook for one start:** agy takes no hook for a single launch; hooks come only from the files above.
- **Events:** `SessionStart` (first turn of a new conversation, not on resume), `PreInvocation` and `PostInvocation` (around each model call; `invocationNum` starts at 0 on every turn, so `PreInvocation` #0 is the user's prompt), `PreToolUse`, `PostToolUse`, `Stop`. No session end, no notification, no permission event.
- **Stdin (camelCase):** `conversationId`, `rootConversationId`, `hookEventName`, `cwd`, `workspacePaths`, `transcriptPath`, `artifactDirectoryPath`, `modelName`, `lastUserInput`. Tool events add `toolCall {id, name, args}` and `stepIdx`; `PostToolUse` adds `result` and `error`. `Stop` adds `terminationReason` (`NO_TOOL_CALL`, `ERROR`, `USER_CANCELED`, …), `error`, `fullyIdle`, `executionNum` and `continuationActive` (stays false even after a hook's continue).
- **Process:** the hook's parent is the `agy` process itself (its TTY is the session's). The full environment is inherited, plus `ANTIGRAVITY_CONVERSATION_ID`. A hook in an `agy` started from Claude Code also sees Claude's `CLAUDE_CODE_MESSAGING_SOCKET`: never use it.
- **Tool names seen:** `run_command` (`CommandLine`, `WaitMsBeforeAsync`, `BypassSandbox`), `write_file` (`Path`, `Content`, `Overwrite`), `ask_question` (`questions: [{question, options: [String], is_multi_select}]`).
- **`PreToolUse` replies:** `{"decision": "allow"}` or no output defers to agy's own policy (its prompt still shows); `auto_approve` runs a call that would have prompted, with no prompt; `deny` with `reason` blocks it and the model reads `Error: tool call denied by pre-tool hook: <reason>`. While the hook runs, the terminal shows "Running…" and no prompt, so there is no race.
- **Questions:** hold `PreToolUse` for `ask_question` and deny it with the answer as the reason; the model uses it ("You chose Blue").
- **Context and notes:** `SessionStart` and `PreInvocation` take `{"injectSteps": [{"systemMessage": {"systemMessage": "…"}}]}` (unseen by the user) or `[{"userMessage": "…"}]` (shown as a prompt line). `Stop` with `{"decision": "continue", "reason": "…"}` runs another turn with the reason; agy keeps no loop guard, so send a note once.

## Its own permission prompt and the log

No hook fires when agy shows its own prompt, and Esc fires none either. Its CLI log, `~/.gemini/antigravity-cli/log/cli-<YYYYMMDD_HHMMSS>.log` (one per process), writes:

- `Surfacing tool confirmation: "Bash" at step 12` when the prompt shows,
- `Responding to tool confirmation: convID=<id>, stepIdx=12, approved=true|false` when it is answered,
- `Cancelling conversation <id>` on Esc.

The surfacing line has no conversation id; the `Sending user message to conversation <id>` lines earlier in the same file name it.

The prompt's menu: a command shows "1. Yes, run command / 2. Yes, and always allow in this conversation for commands that start with … / 3. … (Persist to settings.json) / 4. No, cancel"; a file write shows "1. Yes, allow creation / 2. No, deny creation". One digit answers at once (no Return). Esc cancels the whole turn ("Interrupted · What should Antigravity CLI do instead?").

## Transcript

`~/.gemini/antigravity-cli/brain/<conversation>/.system_generated/logs/transcript_full.jsonl`, one step per line: `{step_index, source (USER_EXPLICIT | MODEL), type (USER_INPUT | PLANNER_RESPONSE | GENERIC …), status, created_at, content, model, input_tokens, cache_read_tokens, output_tokens, tool_calls: [{name, args}]}`. The user's prompt is wrapped in `<USER_REQUEST>…</USER_REQUEST>`; the last `PLANNER_RESPONSE` with `content` is the reply.

## Modes, resume and start

- **Modes:** auto (the default: edits and safe commands run without asking, and a call can retry outside the sandbox without a prompt), accept-edits, plan, and "request review" (Shift+Tab cycles). `--dangerously-skip-permissions` reportedly skips `PreToolUse` (not tested).
- **Resume and start:** `agy --conversation <id>` (`-r`); `agy -i "<prompt>"` starts interactive with a first prompt; `agy -p` is headless (a call that needs approval is soft-denied); `agy acp` is an ACP stdio server; `agy models` lists model ids.
