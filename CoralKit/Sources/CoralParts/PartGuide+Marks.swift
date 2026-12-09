import Foundation

extension PartGuide {
    /// I3: `export function marks(data)` and `export function sends(data)`, `while: "open"` and `$job`.
    static var marksSection: Section {
        Section(markdown: { _ in marksMarkdown }, types: marksTypes)
    }

    static let marksMarkdown = """
    ## Marks on tabs and sends to agents

    - `export function marks(data)` returns `{ [tabId]: Coral.Mark | null }`. Coral draws each mark at the end of the tab's line, the same shape and colour per `state` for every mod. Only tabs of a project where the mod has a yes; `null` clears. `label` 12 characters, `tip` 200. A click opens `url` only with `"opens": ["links"]`, http or https.
    - `export function sends(data)` returns `{ [tabId]: Coral.SendOffer | null }`. Coral turns an offer into its own ask in that agent's tab and words the message itself; nothing goes before the person's yes. Needs `"agents": ["send"]`. A key is asked once, ever. Only for a `commit` that is the tab's HEAD or upstream tip (`data.heads[tabId]`, Coral's). Coral fetches a `job`'s log itself through a data entry `{ job: "$job" }` (an `int` slot, `each: "agents"`) and makes the excerpt; an offer's own `log` is never sent.
    - Both get `data` (the mod's data entries, `runs`, and Coral's `heads`) and run again when it changes. They only return values: no `coral/host`.
    - A command with `"while": "open"` runs while its project is open, with no copy on screen, so marks keep up.
    """

    static let marksTypes = """
    declare namespace Coral {
      /** What `marks(data)` returns for a tab. failing is the error colour, never Coral's amber. */
      interface Mark { state: "running" | "passed" | "failing" | "changes" | "draft" | "merged"; label: string; tip: string; url?: string }
      /** A failing check, field by field: Coral writes the message. job: an Actions job id, whose log Coral fetches; log: null with a job, "" without. */
      interface CIFailure { pr: number; check: string; step?: string | null; commit: string; job?: string | number | null; log: string | null }
      /** What `sends(data)` returns for a tab: Coral asks the person before anything goes. */
      interface SendOffer { key: string; ciFailure: CIFailure }
    }
    """
}
