import Foundation

extension PartGuide {
    /// K14 · a mod asks a model (docs/39 section 18): `agents: ["ask"]` and `ask` from `coral/host`. The person's own
    /// agent answers, headless, with no tools; the mod names no agent and no model.
    static var askSection: Section {
        Section(markdown: { _ in askMarkdown }, types: askTypes)
    }

    static let askMarkdown = """
    ## Asking a model

    `"agents": ["ask"]` under powers puts "Ask Claude with text it writes" on the card (amber: it uses the person's usage). The person's own Claude Code answers (never another agent), on its small model (Haiku), with no tools, no files and no memory of earlier asks.
    - `import { ask } from "coral/host"`, inside `onEvent` (any event): `ask("Name this tab in 3 words: …", { system: "You name terminal tabs.", parse: "text" | "json", onResult: "named" })`. `onEvent("named", { ok: true, text, value, agent, model, ms, cut } | { ok: false, error })`; `value` is the answer read as JSON with `parse: "json"` (a fenced block is fine), else null.
    - 16 KB of text in (`system` and the prompt together), 64 KB back, 60 s. One ask at a time per mod, 30 an hour per mod, 100 an hour for all mods; past a limit the answer is an error. Put everything the model needs in the text: it sees nothing else.
    - Every ask is in the power log by size and time, never its words; the prompt and the answer go only in the mod's own `.log`.
    """

    static let askTypes = """
    declare module "coral/host" {
      /** Asks the person's own agent (needs "ask" under powers.agents); the answer comes as onEvent(onResult, Coral.Answer). */
      export function ask(prompt: string, options: { system?: string; parse?: "text" | "json"; onResult: string }): void;
    }
    declare namespace Coral {
      type Answer = { ok: true; text: string; value: unknown; agent: string; model: string | null; ms: number; cut: boolean } | { ok: false; error: string };
    }
    """
}
