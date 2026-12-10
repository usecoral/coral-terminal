# Third-party code

Coral Terminal is GPL-3.0. This file lists the code in this repository that is not Coral's, and the code the app ships, with each license and why it fits under GPL-3.0. Checked 2026-12-08.

## What the app ships

The app carries its own list with every license text: `CoralTerminal/Resources/Acknowledgements/` (shown in Settings › About). `scripts/acknowledgements-check.py` checks it against each release build, so the list can't drift from what ships. That list has 29 parts:

| License | Parts | Fits GPL-3.0 |
|---|---|---|
| MIT | Ghostty, Zig standard library, libxev, zig-objc, uucode, libvaxis, itijah, simdutf, Wuffs, Dear ImGui, dear_bindings, Symbols Nerd Font, GRDB, Sparkle, Hugeicons, QuickJS (quickjs-ng), Sucrase, acorn | Yes |
| MIT + Bitstream Vera | Hack (font) | Yes |
| BSD 2-Clause, BSD 3-Clause | Oniguruma, Highway, glslang (BSD 3-Clause and others) | Yes |
| zlib, libpng | zlib, libpng | Yes |
| Apache-2.0 | SPIRV-Cross | Yes (GPL-3.0 accepts Apache-2.0; GPL-2.0 would not) |
| MPL-2.0 | z2d | Yes (no "Incompatible With Secondary Licenses" notice, so MPL 2.0 §3.3 allows it) |
| FreeType License (FTL) | FreeType | Yes (its own text: compatible with GPL version 3, not version 2) |
| OFL 1.1 | JetBrains Mono (font) | Yes (OFL lets a font ship bundled with any software) |
| GPL-2.0 with the linking exception | libgit2 | Yes (the exception lets it link into a program under any terms) |

## What this repository holds

| Folder | What it is | License |
|---|---|---|
| `vendor/ghostty` (git submodule) | The terminal engine, pinned (`vendor/GHOSTTY.md`) | MIT. Ghostty's own bash and zsh integration scripts are GPL-3.0 and are not used: Coral's are in `ShellIntegration/` |
| `vendor/patches` | Coral's patches to Ghostty | MIT, as Ghostty |
| `vendor/libgit2` | libgit2 source, built without network code or xdiff (`vendor/LIBGIT2.md`) | GPL-2.0 with the linking exception (`vendor/libgit2/COPYING`) |
| `vendor/libgit2/deps/xdiff` | Part of libgit2's source, not built | LGPL-2.1 or later |
| `vendor/libgit2-coral` | Coral's glue around libgit2 | Coral's own |
| `vendor/quickjs` | The engine that runs mods, inside the `coral-parts` sandbox only (`vendor/QUICKJS.md`) | MIT (`vendor/quickjs/LICENSE`) |
| `vendor/quickjs-patches` | Coral's patch to QuickJS | MIT, as QuickJS |
| `vendor/sucrase` | Turns a mod's TypeScript and JSX into JavaScript (`vendor/SUCRASE.md`) | MIT (`vendor/sucrase/LICENSE`) |
| `vendor/sucrase-coral` | Coral's entry and stand-ins for Sucrase's bundle | Coral's own |
| `vendor/acorn` | The parser Coral reads a herdr mod's code with (`vendor/ACORN.md`) | MIT (`vendor/acorn/LICENSE`) |
| `vendor/itijah-test` | Coral's build file that runs itijah's tests | Coral's own |
| `CoralTerminal/Resources/Fonts` | Hack | MIT + Bitstream Vera |

Swift packages: GRDB and Sparkle (MIT, pinned by commit in `project.yml`). CoralKit uses swift-crypto (Apache-2.0) on Linux only, so it never reaches the Mac app.

herdr layouts and mods are never stored here. `Parts/Herdr/HerdrOwnPin.swift` pins herdr's files by commit and hash, and the app downloads them from herdr's repository (Apache-2.0) when the person asks.
