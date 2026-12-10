import Foundation

extension PartGuide {
    /// K4 · view state kept and shared (docs/39 section 4, Lane C): `localStorage`, `shared` / `setShared`, channels.
    static var stateSection: Section {
        Section(markdown: { _ in stateMarkdown }, types: stateTypes,
                hostNames: ["localStorage.setItem", "localStorage.removeItem", "setShared", "publish"])
    }

    static let stateMarkdown = """
    ## Kept and shared state

    Set inside `onEvent` only (`view()` throws "view only draws"), with no press needed. A write past a limit is refused and written to `.log`.

    - `localStorage.setItem(key, value)` keeps a string for this copy across restarts; `getItem` reads it at once, in `view()` too (`data.stored`). A block keeps its own by its `id`, so give each block an `id`. 64 KB a value, 1 MB a mod. It is plain text in Coral's database: never keep a secret there.
    - `setShared(key, value)` from `coral/host`: every copy of this mod, and no other mod, reads `data.shared[key]` or `shared(key)`; `null` forgets it. Kept across restarts, as herdr keeps it: a watchlist or a paused switch every copy follows. 256 KB a mod. Plain text in Coral's database: never a secret.
    - A channel is named for the mod that publishes it, `<its id>/<name>`, and both mods declare it in `mod.json`: `"channels": { "publish": ["pr-board/selected"] }` in `pr-board`, `"subscribe"` in the other. `publish("pr-board/selected", value)`; the other reads `data.channels["pr-board/selected"]` in the same project, `null` until one comes. 64 KB a value, 10 a second, the latest wins; 16 channels each way. Subscribing puts an amber line on the card.
    """

    static let stateTypes = """
    declare namespace Coral {
      interface ViewData<S = unknown> {
        /** This copy's kept values (localStorage), by key. */
        stored?: Record<string, string>;
        /** What the copies of this mod shared with setShared. */
        shared?: Record<string, unknown>;
        /** The last value on each channel under channels.subscribe in mod.json; null until one came. */
        channels?: Record<string, unknown>;
      }
    }
    """
}
