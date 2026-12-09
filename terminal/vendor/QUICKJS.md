# QuickJS (quickjs-ng) pin

The engine that runs Parts, inside the sandboxed `coral-parts` service only (`docs/36-parts-architecture.md` section 8.1,
picked 2026-11-10 after `terminal/spikes/parts-runner`). Nothing else links it. MIT; the license is `quickjs/LICENSE`.

## Pin

- quickjs-ng `v0.18.0`, the release's `quickjs-amalgam.zip`:
  `https://github.com/quickjs-ng/quickjs/releases/download/v0.18.0/quickjs-amalgam.zip`,
  sha256 `6c05066a6b62b483e2ba0f83d7a16688c6958182b214bfd693529434cef84a9e`.
- Two files from it are kept here: `quickjs/quickjs.h` as it came, and `quickjs/quickjs-amalgam.c` with Coral's
  patches (below) applied and nothing else.
  `quickjs-libc.h` is left out: the amalgam's libc part (files, processes, `std`, `os`) only builds with
  `QJS_BUILD_LIBC`, which nothing here sets, and its `main` only with `TEST`.
- `quickjs/LICENSE` is the repo's file at the same tag.
- `scripts/quickjs-check.sh` downloads the release again, checks it against the checksum above, applies the patches
  in `quickjs-patches/` in name order and compares the files byte for byte. Run it after any change here;
  `scripts/quickjs-check.sh --update <tag> <sha256>` replaces them (a patch that no longer applies stops it).

## Coral patches

Kept as files in `terminal/vendor/quickjs-patches/` and applied in the kept amalgam (each place is marked
`Coral patch (vendor/QUICKJS.md)`). MIT, ours, upstreamable.

- `0001-compiler-out-of-memory.patch` (2026-11-16, code review of 95210417): the compiler went on after an
  allocation failed and then wrote or read past buffers that hadn't grown. Each place:
  - `resolve_labels`: stops before shrinking jumps when its output buffer failed to grow (the `memmove` with a
    negative length below), and doesn't write relocations into it.
  - `js_create_function`: fails a function whose byte code buffer failed to grow before `resolve_variables` reads
    it (it read past the end), and fails cleanly instead of `assert(cpool_idx >= 0)` when `cpool_add` ran out.
  - `js_free_function_def`: doesn't look for atoms in byte code that failed to grow (it can end mid-instruction;
    the atoms stay until the runtime is freed).
  - `js_parse_class`: doesn't patch the constructor's constant pool index or the brand's `push_true` past the end
    of such a buffer.
  - `js_parse_destructuring_element`: doesn't fill `nop`s past the end of such a buffer, nor touch
    `label_slots[-1]` when `new_label` ran out.
  - `push_scope` / `pop_scope`: a push that ran out (most callers go on and pop anyway) is counted in a new
    `scope_lost` field, and the pop owed to it does nothing; before, the pops left `scope_level` at -1 and the next
    variable was written to `scopes[-1]`.

  It also keeps running out of stack the parse's error (`stack_overflow` in `JSParseState`, set by `next_token`):
  the callers' `js_parse_error` replaced it with words such as "missing formal parameter", "invalid property name"
  or "expecting ';'", so 1,600 nested function declarations read as a mistake in the code, not as a limit.

  Found with AddressSanitizer: the `?.y` repro below (280,000 at 32 MB, 340,000 at 40 MB: `negative-size-param`),
  memory caps from 256 KB up on generated shapes and Sucrase's own source, and failing each allocation of a
  compile in turn (Sucrase's 411 KB source, all 3,367; Sucrase's helper modules; generated shapes; modules using
  classes, private fields, static blocks, generators, destructuring, regexps, labels and templates). With only the
  first two places patched, 15 of Sucrase's 3,367 failure points still crashed or asserted; with all of them, none
  on any of these. They are a second line only: the runner's compiler never sees an allocation fail
  (`compile_heap` in `coral-parts/qjs_engine.c` stops the whole compile at its limit instead), since a failure point
  no input here reaches may still be unsafe. Drop the patch when upstream has the same (quickjs-ng/quickjs#2000).

The source is in the repo (3 MB) rather than fetched at build time, so a fresh checkout or worktree builds with no
extra step and no network, and what is built is what was reviewed.

## Build

Compiled by the `coral-parts` target with `-O2 -w` in every configuration (a Debug `-O0` engine is several times
slower, which would make the 50 ms `view()` limit mean something else in tests than in the app). Only `quickjs.h`'s
public API is used (`coral-parts/qjs_engine.c`).

## Known in this version (found 2026-11-10 by the security review of the runner)

- **The compiler isn't safe when an allocation fails.** `resolve_labels` kept shrinking jumps after its output
  buffer failed to grow and called `memmove` with a negative length (input: `export const z = x?.y?.y…` with `?.y`
  280,000 times in a runtime capped at 32 MB), and more places wrote or read past such buffers (patched above, reported
  upstream as quickjs-ng/quickjs#2000 on 2026-12-09). The old guard, a cap "far above what a Part's 512 KB of source can need", didn't
  hold: 500 KB of nested arrow functions reaches 512 MB even on a 256 KB stack (each function is a few hundred bytes
  of bytecode). The runner's compiler now has a heap of its own that stops the whole compile at 64 MB
  (`compile_heap`), so the engine's out-of-memory paths are never taken there; real code needs about 2 MB (Sucrase's
  411 KB source).
- **The interrupt handler is not a hard stop.** `js_promise_constructor` and other native callers take the
  "uncatchable" interrupt and turn it into a rejection, so `for (;;) { new Promise(() => { for (;;) {} }) }` runs on;
  `Array.prototype.join` on a length of 2^32, `indexOf`/`split`/`replace` with very large strings, RegExp
  compilation and BigInt `toString` never poll it; the compiler never polls it. The service's watchdog (`main.swift`)
  is the hard stop. Some shapes compile in time that grows faster than the file: each `(` looks ahead for `=>` up to
  256 levels (`js_parse_skip_parens_token`), so 500 KB of parentheses 100 to 255 deep takes 1.4 to 4.6 s; deep
  `if` chains grow with depth squared (kept to 40 ms by the compiler's 512 KB stack). The runner looks at the clock
  between modules.

Check both again on every update.

## Updating

1. Read the release notes for changes to the memory limit, the interrupt handler, the module loader, bytecode
   (`JS_WriteObject` / `JS_ReadObject`) and `JS_NewContextRaw`: the runner's safety rests on those.
2. `scripts/quickjs-check.sh --update <tag> <sha256>`, then change the pin above.
3. Run `CoralTerminalTests/PartsRunnerTests`: every rule of section 8 has a test there.
