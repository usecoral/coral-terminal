# Ask payloads in Hebrew, live

Right-to-left versions of three cards, recorded on 2026-10-25 with Claude Code 2.1.310 (model Haiku 5.5) through `terminal/spikes/ask-live/asklive.py`, as in T0.10. File format, naming and redaction are the same as in `../README.md`. All text is stored as plain UTF-8 (no `\u` escapes).

| File | What it shows | Mixed direction in it |
|---|---|---|
| `he-Q3-claude-PreToolUse` | `AskUserQuestion` with a Hebrew question (`איפה להציג את תוצאות החיפוש?`), header `פריסה`, three Hebrew labels and descriptions, and a `preview` box drawing per option with Hebrew labels inside the box | A description with `search.ts` inside a Hebrew sentence (`...נמצאת ב-search.ts.`); box lines that mix `│ ─ ┌` with Hebrew words and digits (`תוצאה 1`) |
| `he-Q3-claude-PermissionRequest` | The same input on the held event (no `tool_use_id`) | As above |
| `he-Q3-claude-PostToolUse` | Answered in Claude's own dialog: second option (`חלונית צד`) plus a Hebrew note typed into the PTY; `annotations` holds the picked preview and the note | The note ends in a Latin run with a digit run earlier: `חלונית צרה, עד 280 נקודות, והלוגיקה נשארת ב-search.ts` |
| `he-P1-claude-PreToolUse` | `ExitPlanMode` in plan mode: Hebrew Markdown with a `#` heading, a numbered list of 3 steps and a table with Hebrew headers (`קובץ`, `פעולה`); `planFilePath` in `.plans` | `notes.txt` and `cat notes.txt` inside Hebrew sentences; a table row `notes.txt` / `יצירה` |
| `he-P1-claude-PermissionRequest` | The same plan on the held event | As above |
| `he-Q8-claude-PermissionRequest` | `AskUserQuestion` after a Hebrew reply: question `איזו מהן לבנות?`, header `בחירה`, two Hebrew options | Label `שכתוב ranker.ts`; descriptions that mix Latin units into Hebrew (`p95 181 ms, תוספת של 40 MB`) |
| `he-Q8-claude-transcript-message` | The assistant text line before that `tool_use`, from `transcript_path`: a Markdown table with Hebrew headers and cells, then a box drawing in a code block with Hebrew labels and arrows | Table cell `שכתוב שלב הדירוג ב-ranker.ts`, columns of `181 ms` / `+40 MB` next to Hebrew; box line `│  בקשה    │ → │   מטמון   │` where the arrows read left to right |

## Not captured

- **P1 PostToolUse**: it fires only when the plan is approved. The run was stopped at Claude's plan dialog with no approval; a rejection with a Hebrew note was skipped because it makes the model run again (another turn). Stopping fired no `PermissionDenied` or `PostToolUseFailure`.
- **Q8 answer**: the question was left open (the run was stopped at the dialog), as only its request and the text before it were needed.
