# Upstream notes for patches 0003, 0004 and PR #11079 (not posted)

Fact sheets for the user to turn into Ghostty posts **in their own words**. Ghostty's rules (checked 2026-10-26):
- Bugs go in an ["Issue Triage" discussion](https://github.com/ghostty-org/ghostty/discussions/new?category=issue-triage) with the template filled in completely, not an issue.
- PRs from unvouched users are closed automatically. A first PR needs a [Vouch Request discussion](https://github.com/ghostty-org/ghostty/discussions/new?category=vouch-request) written "in your own voice, don't have an AI write this".
- All AI use must be disclosed, and AI text must be reviewed and edited by a human ([AI_POLICY.md](https://github.com/ghostty-org/ghostty/blob/main/AI_POLICY.md)).

So nothing below is meant to be pasted. Searched 2026-10-26: no open issue or discussion matches either one (`27;2;13`, "synchronized output render twice").

## 0003: two frames per synchronized update

- **What:** since the display link parks while idle (after 1.3.1), every renderer wake draws a frame. In `src/termio/Thread.zig` `drainMailbox`, every mailbox message sets `redraw = true`, including `start_synchronized_output`. The output batch that carried `CSI ? 2026 h` already queued a render under the renderer state lock, so this second wake draws a frame with nothing new.
- **Who hits it:** any app that wraps each screen update in mode 2026. Claude Code does this for every update.
- **Evidence (Metal System Trace, one window replaying a recorded Claude Code session, 10 s):**
  - Ghostty.app built at `cec8b92`: 212 frames.
  - The 1.3.1 release: 122.
  - `cec8b92` with the one-line change: 128.
  - Temporary counters at the pin: 562 renderer wakes for 279 output batches, 247 of them from `start_synchronized_output`.
- **Fix:** skip `redraw` for `.start_synchronized_output` only (the patch is 1 line plus a comment).
- **Checked by hand:**
  - an update whose end marker arrives 0.3 s after its start still shows;
  - an update whose end is the last byte for 30 s still shows.
- **Ask:** the template wants Ghostty version, macOS version and config. Use a Ghostty.app built from current `main`, not GhosttyKit inside Coral.

## 0004: Shift+Enter prints `;2;13~` in shells

- **What:** with no keyboard protocol on, Shift+Enter sends `ESC [27;2;13~` (`src/input/function_keys.zig`, the `.enter` entry). zsh and bash print it as `;2;13~`. Same in 1.3.1.
  - Terminal.app, iTerm2 and xterm's default send a plain CR unless the program asked for modifyOtherKeys state 2.
- **Fix:** send `ESC [27;2;13~` only under modifyOtherKeys state 2, a plain `\r` otherwise.
  - The Kitty keyboard protocol is encoded before this table, so Claude Code and Codex still get `CSI 13;2u`.
  - Two `legacy` encoder tests added; `legacy` tests pass 129 of 129.
- **Risk to name honestly:** maintainers may see the current behaviour as intended (xterm PC-style keys). Lead with the question rather than the patch.
- **Related:** discussion [#14716](https://github.com/ghostty-org/ghostty/discussions/14716) (Ctrl+[, Ctrl+I, Ctrl+M in zsh/bash with the default config) is about legacy key encoding too; read it before posting.

## PR #11079 (RTL shaping): numbers and notes for its thread

For a comment on DiaaEddin's PR, not a new post. Check the thread first: the 2026-10-28 notes say a maintainer asked for benchmarks, and the PR moved from the 1.4.0 milestone to 1.5.0. Everything below is about the PR's own code as merged onto `cec8b92` and ported to Zig 0.17 (our patch 0005); say that it was tested on a port, not on the PR's head.

- **Benchmarks (macOS, Apple silicon, Release build with CoreText, 10-minute run replaying 6 recorded Claude Code sessions, against Ghostty.app 1.3.1 in the same run):**
  - End to end: not measured cleanly yet. Our 10-minute gate gave `cat` of a 1 GB log 3.78 s with the PR against 3.28 s without it, but those runs were two nights apart with other app changes in between; CPU, GPU, wakeups, memory and a `yes` flood were within noise. A same-night A/B with only the Ghostty library swapped is pending (a first try was flawed and is withdrawn). Don't quote an end-to-end number until it's in.
  - Per row, the PR's bidi step costs about 620 ns for a 160-column ASCII row and about 2 µs for a mixed Hebrew row (microbenchmark of `resolveRowLayout`'s bidi part, ReleaseFast).
- **Fast path (our patch 0006, about 40 lines plus tests):** in `resolveRowLayout`, skip itijah when no codepoint in the row has bidi class R, AL or AN or is an explicit embedding, override or isolate; the row is then one LTR run `[0, max)`. In an LTR paragraph with none of those, UAX #9 gives every level 0 (W7, N1/N2, L1), so the output is the same; a test checks it against itijah. ASCII skips the class lookup. Result: 620 ns to 48 ns per ASCII row, Hebrew unchanged. It also skips the per-row `u21` allocation for those rows. Offer it as a suggestion; it's small enough to fold into the PR. It may fit better inside itijah's `resolveVisualLayoutScratch` (one place that knows the bidi classes, covered by the conformance files); ask which the author prefers.
- **Chakma test drift with uucode:** at `cec8b92`'s uucode, U+1112C is not zero-width, so the PR's LTR anchor fallback anchors the second Chakma cluster at x=1 and the HarfBuzz test expectation moves. Marks are told apart by `width_zero_in_grapheme`, a width property that changes with uucode versions; bidi class NSM or general category Mn would not drift.
- **Review points in the PR's code (Hypothesis unless marked; none seen to misrender):**
  - The LTR anchor fallback can give a cluster lower than one already emitted, and only RTL or non-monotonic runs are sorted, so an Indic ligature case could hand the renderer cells out of order.
  - `bidi_helpers.isArabicCombiningMark` hard-codes ranges and misses Arabic Extended-A/B marks U+0897..U+089F, U+08CA..U+08E1, U+08E3..U+08FF (Fact, source); itijah's NSM class would cover them.
  - The bidi fields sit in uucode's shared `runtime` table, so lookups that only need emoji or case folding carry them too; a separate table would keep the cost in the shaper.
  - `GhosttyZig.zig` adds itijah to the `vt` module, which never imports it (Fact, grep).
  - In `coretext.zig` the sort branch keeps `@branchHint(.cold)` though it now runs for every RTL run.
  - A wide character inside an RTL run (for example a fullwidth `!` between Hebrew words) gets the cluster of the right cell of its pair, so its glyph draws one cell too far right, over the next glyph (Fact: a CoreText test on our port fails before a two-line fix in `RunIterator.next` that starts it at the tail's cell; our patch 0007).
- **Our side, if asked:** the port to Zig 0.17 needed `itijah` built on Ghostty's uucode module (no separate fetch) and a few API renames; itijah passes the full Unicode 18 `BidiTest` and `BidiCharacterTest` files on that build.

## Disclosure line for any post

State that Claude Code (Opus) found and wrote the patch with the user and ran the measurements, and that the user reviewed and edited the text.
