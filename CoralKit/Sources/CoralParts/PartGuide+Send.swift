import Foundation

extension PartGuide {
    /// K10+ · a mod's own text into an agent (docs/39 section 16): `run("agent.send", …)`, herdr's names.
    static var sendSection: Section {
        Section(markdown: { _ in sendMarkdown }, types: sendTypes)
    }

    static let sendMarkdown = """
    ## Sending text to an agent

    - `run("agent.send", { tab, text }, { onResult })` asks to send your text to an agent tab of this project. Needs `"agents": ["send"]`. Only from a press, a menu item, a mod command or a field's Return; one a press, 4 a minute, 20 an hour.
    - Coral shows its own ask every time, with your mod's name and the whole text; nothing goes before the person's Send. Then Coral types it at the agent's next stop, marked as data from your mod, never as the person's words.
    - `tab` is an agent tab's id from `data.workspace.tabs` (Claude Code or Codex), never a Terminal. `text`: up to 32 KB; controls but line breaks and tabs are taken out, secret-looking runs masked. Coral presses Return itself: no `enter` or `keys`.
    - herdr's `hc send <terminal> "text"` and a `send:` key are `agent.send { tab, text }`.
    - `onResult` gets `{ ok: true, tab }` once the person said Send, or `{ ok: false, error }`.
    """

    static let sendTypes = """
    declare namespace Coral {
      /** `run("agent.send", AgentSend)`: Coral asks the person every time, then types it at the agent's next stop. */
      interface AgentSend { tab: string; text: string }
    }
    """
}
