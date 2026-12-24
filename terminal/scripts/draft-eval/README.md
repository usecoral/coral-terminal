# Copy card eval

Do agents mark the emails and messages they write (`FaceDraft.guide`), so Chat shows them as copy cards? 15 asks as a
person types them: 10 that write an email or message (one in Hebrew), 5 that must not get a card.

```sh
E=$(getconf DARWIN_USER_TEMP_DIR)coral-draft-eval
terminal/scripts/draft-eval/draft_eval.py prepare $E "/Applications/Coral Terminal.app/Contents/Helpers/coral-terminal"
terminal/scripts/draft-eval/draft_eval.py run $E claude --runs 2     # or codex, pi; --model for another model
terminal/scripts/draft-eval/draft_eval.py judge $E
rm -rf $E
```

It spends the person's own usage (about 15 short runs an agent and round): ask first. The sample app and the kernel
sandbox are the lead eval's (`../lead-eval`). Claude Code and pi get tools that only read. Codex keeps its shell, held
by that sandbox, and can read the sign-in file it runs with: never point this at asks or files from outside.
`prepare` takes the tools from any coral-terminal and the card rule from this source tree. Each agent gets the rule the
way a release gives it: Claude Code the MCP server's instructions, Codex the guard's SessionStart answer, pi a part of
its system prompt.

## 2026-12-24, the shipped wording

| Agent | Model | Marked | Cards where none belongs |
|---|---|---|---|
| Claude Code | haiku | 20/20 | 0/10 |
| Claude Code | opus | 10/10 | 0/5 |
| Codex | gpt-6-luna | 20/20 | 3/10 |
| Codex | gpt-6.3-astra | 10/10 | 0/5 |
| pi | claude-haiku-4-5 | 20/20 | 1/10 |

The wrong cards are commit messages and one function, from the two small models. The first wording lost pi's tweets and
LinkedIn posts, so the rule names them. In a tool's description Codex never followed the rule (0/30), and
`-c developer_instructions` would replace the person's own. A reply to a message pasted into the ask often comes as
`message` rather than `email`; that is counted as right.
