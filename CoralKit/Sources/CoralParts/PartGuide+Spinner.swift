import Foundation

extension PartGuide {
    /// SW · Claude's working words (docs/36 §6.2): `spinner` in `mod.json` and `"agents": ["spinner"]`. Coral cleans
    /// the words, tries them on the person's Claude Code and writes them; the mod never writes any agent's settings.
    static var spinnerSection: Section {
        Section(markdown: { _ in spinnerMarkdown }, types: "")
    }

    static let spinnerMarkdown = """
    ## Claude's working words

    A mod can change the words Claude Code shows while it works ("Dilly-dallying…") into its own: dad jokes, pirate talk. It needs no `view.js` and no slot, only `mod.json`:
    ```json
    { "id": "dad-jokes", "name": "Dad jokes", "kind": "mod", "version": "1.0.0", "api": 1,
      "powers": { "agents": ["spinner", "ask"] },
      "spinner": { "mode": "replace", "words": ["Reading a book on anti-gravity"], "ask": "Short dad jokes about code, coffee and computers." } }
    ```
    - `"agents": ["spinner"]` and `spinner` go together (one without the other is an error). `mode`: `replace` (the default) or `append`. `words`: at most \(SpinnerWords.fileMax). `ask`: at most \(SpinnerWords.askMax) characters, and needs `"ask"` under powers too; Coral asks the person's Claude for fresh words with it, ahead of time, sending only that text. At least one of `words` and `ask`.
    - Each word is 2 to 60 characters on one line, plain letters, digits, simple punctuation and emoji. Coral drops, never fixes, a word that could pass for Coral or Claude speaking (approve, allow, password, sudo, Coral, Claude…) or looks like an address or a command (`/`, `@`, `://`, `$`, `` ` ``, `<`, `>`, `|`, `{`, `}`). Leave off the trailing "…": Claude adds its own.
    - The person is asked once, when the mod is added, for all their projects or some; nothing asks at a Claude start. Words reach Claude tabs as they start (never mid-turn), and a typed `claude` while Coral's hooks are on. A changed `spinner` asks again.
    - Check it with `mods check <id>`; Settings › Mods shows a word from it and whether Claude took them.
    """
}
