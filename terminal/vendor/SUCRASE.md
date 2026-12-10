# Sucrase pin

What turns a mod's `view.ts`, `view.tsx` and `view.jsx` into JavaScript (plan P3.9, `docs/36-parts-architecture.md`
§8.1, §8.2): types taken out and JSX made into calls to `coral/jsx-runtime`. It runs **inside the sandboxed
`coral-parts` service only**, on QuickJS, in a runtime of its own made for one load (`coral-parts/qjs_engine.c`,
`transform`). The app never runs it. MIT; the license is `sucrase/LICENSE`.

## Pin

- Sucrase `3.35.1` from npm: `https://registry.npmjs.org/sucrase/-/sucrase-3.35.1.tgz`,
  integrity `sha512-DhuTmvZWux4H1UOnWMB3sk0sbaCVOoQZjv8u1rDoTV0HTdGem9hkAZtl4JZy8P2z4Bg0nT+YMeOFyVr4zcG5Tw==`
  (the registry's own, checked against the download), sha256 `fa555afbe97fb4f4866084a8838cb66ff520aa1adcd211269b2708afda4bc9bf`.
- `sucrase/sucrase.js` is the package's `dist/esm` bundled into one ES module by `deno bundle` (deno 2.9.7, which
  uses esbuild 0.25.5), not minified, so it reads as the package's own files one after another (each begins with
  `// esm/<file>`). Nothing is changed in them. `sucrase/LICENSE` is the package's.
- The package's three dependencies that `transform` reaches are left out and stood in for by the files in
  `sucrase-coral/`, which are Coral's: `ts-interface-checker` (Sucrase checks its options with it; Coral's options
  are fixed, so the stand-in accepts everything), `@jridgewell/gen-mapping` (source maps, never asked for: Sucrase
  keeps every line where it was) and `lines-and-columns` (only for its token dump). The bundle reaches no Node API:
  the `require(` in it is text Sucrase writes for CommonJS output, which Coral never asks for.
- `scripts/sucrase-check.sh` downloads the tarball again, checks the integrity hash, unpacks only
  `package/dist/esm` and `package/LICENSE`, bundles them the same way (printing the deno it uses) and compares the
  result byte for byte. `--update` takes a plain `x.y.z` version and an npm `sha512-` integrity only. `scripts/sucrase-check.sh --update <version> <sha512-…>` replaces the kept
  files. Nothing from the package runs on the Mac doing this: deno only reads the files to bundle them; no install
  script runs.

## Why Sucrase (measured 2026-11-14, Fact unless marked)

- **It runs in QuickJS as it is,** in a context with no `eval`, no `Function`, no Date, no timers, and the Part's
  memory and stack limits. TypeScript and JSX alone; types are stripped, never checked.
- **It keeps lines.** Output line N is input line N (an added import goes at the start of line 1), so an error
  thrown at run time names the line in the person's `.tsx`, and no source map is needed.
- **Size:** 411 KB of source in the runner's bundle; 677 KB of bytecode in the runner's memory once a load first
  needs it; about 1.6 MB of heap for a load's own copy.
- **Others, not taken:** TypeScript's own `transpileModule` (`typescript.js` is about 9 MB, Hypothesis: far past
  the load budget in an interpreter); Babel standalone (about 3 MB, and plugins for each syntax); esbuild, swc and
  Oxc are native code or WebAssembly, which QuickJS doesn't run, and native code in the runner would put a second
  parser of untrusted text outside the engine's limits; `ts-blank-space` and `amaro` need TypeScript or swc behind them.

## Known

- Sucrase is lenient: it strips types without checking them and accepts some code TypeScript would refuse. Agents
  check types with `tsc` against `coral.d.ts` and the `tsconfig.json` Coral writes beside it.
- Its memory grows with the file: about 160 bytes of heap per byte of source (a 128 KB `.tsx` peaked at 21 MB, a
  512 KB one passed 64 MB). With the Part's 32 MB cap one file can be about 150 KB; past that the load stops at the
  memory limit.

## Updating

1. Read the release notes for changes in what `transform` imports (a new dependency needs a stand-in or a reason),
   in line keeping, and in the automatic JSX runtime's import (`<source>/jsx-runtime`).
2. `scripts/sucrase-check.sh --update <version> <sha512-…>` (the `dist.integrity` npm shows), then the pin above.
3. Run `CoralTerminalTests/PartsTypeScriptTests`.
