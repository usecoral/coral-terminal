import Foundation

extension PartGuide {
    /// K7 · files (docs/39 section 6, Lane E): `reads`/`writes: files`, the `file`, `list` and `watch` entries,
    /// `readFile`, `writeFile`, `watchFolder`, `pickFolder`, drop in and drag out.
    static var filesSection: Section {
        Section(markdown: { _ in
            """
            ## Files

            A mod reaches four places, named by `in`: `"project"` (needs `"reads": ["files"]` (no hidden files) or `["files:docs/**"]`, `"writes"` the same, and the person's yes), `"data"` (its own folder: free, gone with the mod), `"picked:<id>"` (a folder the person chose with `pickFolder`), `"dropped:<id>"` (a file dropped on a node with `onDrop`, for 10 minutes).
            - In `data`: `readme: { file: "README.md", parse: "text" }` (also `"json"`, `"lines"`; `null` until read), `docs: { list: "docs/*.md" }` gives `[{ path, size, modified }]`, `src: { watch: "src/" }` gives `{ seq, paths }`. Each follows the disk.
            - In `onEvent`: `readFile(path, { in, parse, onResult })` answers `{ ok, value, size, truncated }` (192 KB at most); `writeFile(path, text, { in, expected, onResult })` fails with `{ ok: false, current }` when the file changed since `expected`; `watchFolder(path, { onChange })` returns an id for `unwatch`; `pickFolder({ prompt, onResult })` answers `{ ok, id, name }`, from a press only.
            - Text only, 1 MB a file, 8 MB a minute, 16 watches. Never secrets: `.env*`, `.git`, keys, credentials, agents' settings. Never written: hidden files, `CLAUDE.md`, `AGENTS.md`, `Makefile`, anything that can be run. A project write needs a person's press or key.
            """
        }, types: """
        declare namespace Coral {
          /** A data entry that reads one file: in "project" (default), "data" or "picked:<id>". */
          interface DataFile { file: string; in?: string; parse?: "text" | "json" | "lines" }
          /** [{ path, size, modified }] of the files a glob matches. */
          interface DataList { list: string; in?: string }
          /** { seq, paths } after each change under a folder. */
          interface DataWatch { watch: string; in?: string }
          interface DroppedFile { id: string; name: string; size: number }
          interface DropEvent { files: DroppedFile[]; payload?: unknown }
          type FileResult = { ok: true; path: string; value: unknown; size: number; truncated: boolean } | { ok: false; error: string; current?: string };
        }
        """, hostNames: ["readFile", "writeFile", "watchFolder", "unwatch", "pickFolder"])
    }
}
