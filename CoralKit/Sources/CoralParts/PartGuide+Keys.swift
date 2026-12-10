import Foundation

extension PartGuide {
    /// K5 · key commands (docs/39 section 5, Lane D): `keys` in `mod.json`, the `command` event, the conflict rules.
    static var keysSection: Section {
        Section(markdown: { _ in keysMarkdown }, types: keysTypes)
    }

    static let keysMarkdown = """
    ## Key commands

    `"keys": { "immersive": { "title": "Immersive view", "suggested": "ctrl+opt+i" } }` in `mod.json` gives the person a command: in ⌘K under the mod's name, and in Settings › Keys › Mods, where they change its keys (`keys.json` names it `<id>.immersive`). The keys, or the row, send `onEvent("command", { name: "immersive" }, state, data)` to each copy in that window, as a press: it may `run(…)`, a list too. Nothing is sent when no copy shows there or it has no yes, nor while one of Coral's cards or sheets is up.
    - The suggested keys apply only when free: never Coral's own, the terminal's or macOS's, another mod's (the first keeps them), Esc, Tab, ⌘↩ or ⌘⌫, a ⌃ key alone, an ⌥ key, or an arrow with ⌘ or ⌥. Suggest ⌃⌥ or ⌥⌘ with a letter: a terminal sends ⌃⇧R as ⌃R. At most 4 suggested keys and 16 commands a mod. One that didn't apply is in `.log`.
    - A title that reads like one of Coral's asks ("Allow") or actions is not listed.
    """

    static let keysTypes = """
    declare namespace Coral {
      /** The payload of onEvent("command", …): the name of a command under keys in mod.json. */
      interface CommandEvent { name: string }
    }
    """
}
