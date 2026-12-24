# Test tools

Two small Python 3 tools (standard library only) for `CoralTerminalTests`. Run them from the repo root.

## Determinism lint

```
python3 -I terminal/scripts/test-lint.py [paths]
```

With no path it scans `terminal/CoralTerminalTests`. Each hit prints as `file:line: rule: message`.

Rules:

- `sleep-then-assert`: a sleep (`usleep`, `Thread.sleep`, `Task.sleep`, `sleep(`) followed within a few lines, in the same function, by an assert with no wait or poll between. A sleep inside a `while`, `repeat` or `for` polling loop is fine.
- `duration-assert`: an assert on elapsed time (`timeIntervalSince(`, clocks, `XCTAssertLessThan(elapsed`).
- `fixed-port`: a literal port (`localhost:3000`, `htons(8080)`, `port: 8080` next to bind/listen/connect code). Bind port 0 and read it back.
- `live-host`: a test that touches the real user's state (`HostSocket.defaultPath()`, `HostSocket.runFolder()` without `home:`, `AgentGuard.appSupportFolder`, `TerminalDatabase()`, `NSHomeDirectory()`, `homeDirectoryForCurrentUser`) or a real https host used to connect.

To keep a hit, put a comment on the same line or the line above:

```
// lint: allow <rule>: <reason>
```

The reason is required. Without one the hit stays and a `bad-exemption` hit is added. Put the comment on the line that is reported (for `sleep-then-assert`, the sleep line).

Exit codes: 0 no hits, 1 at least one hit.

Its own tests: `python3 -I terminal/scripts/test_lint_test.py`.

## Hung-test watchdog

```
python3 -I terminal/scripts/test-watchdog.py --silence 120 [--no-kill] [--report FILE] -- xcodebuild test ...
```

Runs the command under a pseudo-terminal and prints its output unchanged. It follows each test that has started and not yet passed, failed or skipped (XCTest and Swift Testing lines). If nothing is printed for `--silence` seconds (default 120), it prints a banner with the stuck test names and how long they have run. Then, unless `--no-kill`, it sends SIGINT, waits 10 s, SIGTERM, waits 10 s, SIGKILL to the process group it started (never anything else).

In a parallel run (`dev-build.sh test`'s default) xcodebuild prints no line when a test starts, so a hang is still stopped but not named: run again with `-parallel-testing-enabled NO` to see which test it is.

`--report FILE` writes the stuck test names, one per line (empty if no test was running).

Exit codes: 124 the watchdog stopped a hang; otherwise the command's own status (128 plus the signal number if it died on a signal).

Its own tests: `python3 -I terminal/scripts/test_watchdog_test.py` (takes about 15 s).
