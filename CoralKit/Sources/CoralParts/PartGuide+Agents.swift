import Foundation

extension PartGuide {
    /// K10 · starting agents from a mod (docs/39 section 12): `run("agent.start", …)`, `app.agents`, herdr's names.
    static var startSection: Section {
        Section(markdown: { _ in startMarkdown }, types: startTypes)
    }

    static let startMarkdown = """
    ## Starting agents

    - `run("agent.start", { kind, model, task, where, branch, from, project, group }, { onResult })` opens a new agent tab. Needs `"agents": ["start"]`. Only from a press, a menu item or a mod command; 4 a press, 6 a minute, 30 an hour, 8 open tabs and 8 worktrees a project.
    - `kind` and `model` come from `data.app.agents` (herdr's `knownAgents()`): `claudeCode`, `codex`, `copilot`, `openCode`, or `"default"`. Another kind is refused with words. `where`: `"project"`, `"worktree"` (a new branch, `branch` validated, `from` a ref) or `{ tab }` (that tab's folder).
    - With a `task`, Coral's own composer opens filled in and says it is from your mod; nothing starts before the person's Start. A mod's first start in a project always asks that way. After that, a start with no `task` opens at once, at the agent's prompt.
    - Coral builds the command itself, with the person's permission settings: no `argv`, flags, environment or tab name (`mods check` errors on argv and on asks-off flags). herdr's `tab.new { argv: agent.run, task }` is `agent.start { kind, task }`.
    - `onResult` gets `{ ok: true, tab, kind, model, branch, how: "started" | "composer" }` or `{ ok: false, error }`.
    """

    static let startTypes = """
    declare namespace Coral {
      /** One of `data.app.agents`: what `agent.start` takes as `kind` and `model`. */
      interface KnownAgent { kind: "claudeCode" | "codex" | "copilot" | "openCode"; name: string; installed: boolean; isDefault: boolean; models: { id: string; name: string }[] }
      /** `run("agent.start", AgentStart)`: Coral builds the command; no argv. */
      interface AgentStart { kind?: KnownAgent["kind"] | "default"; model?: string; task?: string; where?: "project" | "worktree" | { tab: string }; branch?: string; from?: string; project?: string; group?: string; machine?: string | null }
    }
    """
}
