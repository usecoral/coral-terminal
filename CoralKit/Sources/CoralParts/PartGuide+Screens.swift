import Foundation

extension PartGuide {
    /// Screen reading (docs/39 section 7, Lane F): `reads: ["screens"]` and the `screen` entry of `data`.
    static var screensSection: Section {
        Section(markdown: { _ in screensMarkdown }, types: screensTypes)
    }

    static let screensMarkdown = """
    ## Terminals' screens

    `"reads": ["screens"]` under powers puts "Read this project's terminals" on the card, amber. Then the `data` entry `s: { screen: "agents", lines: 40, every: "2s" }` gives `s[tabId]` = `{ text, lines, at, cut }` or `{ error }`, for this project's tabs only.
    - `screen`: `"agents"`, `"tabs"` (16 at most), `"open"` (the window's open tab) or a tab's id. Another project's tab is an error, even in All.
    - `lines` 1 to 200 (40 when left out), up to what the screen shows: no history above it. 32 KB a tab, the end kept (`cut`). Text only: no colors or escapes.
    - `every` 2 s at least; without it, it reads when shown and on `{ action: "data.refresh", args: { key: "s" } }`. `{}` until the first read, and while hidden or asleep.
    - `{ error: "hidden while a password is typed" }`, `{ error: "not drawn yet" }` (not opened since Coral started). Nothing is scrubbed: what shows there, secrets too, is in the text. Every read is in the power log.
    """

    static let screensTypes = """
    declare namespace Coral {
      /** A data entry's value for { screen, lines?, every? }: each tab read, by its id. */
      type Screens = Record<string, { text: string; lines: number; at: string; cut: boolean } | { error: string }>;
    }
    """
}
