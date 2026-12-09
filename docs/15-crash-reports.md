# Crash reports

Coral collects crash reports only. There are no analytics, and no third-party service or SDK. After a crash, Coral asks once, with one line on what happened, "Show what's sent" with the exact report text, and **Don't send** / **Send**. Nothing leaves the Mac without a click on Send. With **Never send** (in Coral Terminal: Settings › Privacy › Crash reports), Coral doesn't keep its crash note at all.

Coral Terminal and Coral Island (a separate app) share this code and use the same format. The sections below describe the shared design with Coral Island's file names; "Coral Terminal (T8.3)" lists what differs in Coral Terminal.

## How a crash is found

Coral uses two sources, in this order:

1. **macOS's own report**: `~/Library/Logs/DiagnosticReports/Coral-*.ips`. It is the richest source, with every thread and Apple's symbols. Coral reads it on the next launch; no library is needed because Coral isn't sandboxed.
2. **Coral's own note**: a signal handler (`CoralKit/Sources/CoralCrashHandler/CrashHandler.c`) catches SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP, SIGABRT and SIGSYS. It writes `~/Library/Application Support/Coral/Crash/last-crash.txt`: the signal, its code, the fault address, the crashed thread's return addresses (walked from the frame pointers) and the images they fall in. Then it hands the signal back so the process dies as before, and macOS still writes its report from the original fault (checked: a handler that restores the old action and re-raises still leaves `EXC_BAD_ACCESS` with the original frames in the `.ips`). The handler is plain C and async-signal-safe. It uses only access/open/write/close/sigaction/raise/time/getpid and `vm_read_overwrite`, which fails instead of faulting on a bad address. It has static buffers, runs on an alternate stack (so a stack overflow on the main thread can still be noted), and has no malloc, locks, Swift or Objective-C. An uncaught NSException adds its name, never its reason.

On the next launch, Coral picks macOS's report for the same pid when it exists. If there's a note but no matching report, it waits up to about 8 s, because macOS writes the report a few seconds after the crash. After that it uses the note. A macOS report with no note (for example, a crash before the handler was installed) is used too. Each crash is asked about once: picking one deletes the note and moves the "last seen" time. The first launch with this feature starts that clock, so old reports are never asked about. Reports from test runs hosted in Coral (Xcode's test bundle injected) are skipped.

### Why both, and why not MetricKit

- **The `.ips` can be missing.** macOS keeps at most 25 reports of one type per process name. Past that, osanalyticshelper logs "Report of type '309' not saved because the limit of 25 logs has been reached". That is why the 2026-10-11 11:36 crash (a SIGSEGV at pc 0x0 from resizing an NSWindow inside a SwiftUI callback) left no report. Unit test runs crash the test host, which is also "Coral", so a developer's Mac fills those 25 slots quickly, and a user's Mac can too after a crash loop. Reports are also not written when a debugger catches the crash, or when the process is killed with SIGKILL (jetsam or a watchdog). In the SIGKILL case, Coral's handler can't run either.
- **MetricKit doesn't deliver here.** Apple documents that diagnostics arrive "immediately" from iOS 15 and macOS 12 (MXMetricManager docs). In a probe app on macOS 26.5.2, ad-hoc signed and then signed with an Apple Development identity, `ReportCrash` logged "<bundle id> is not a MetricKit client" and no `MXDiagnosticPayload` arrived on the next launch. `pastDiagnosticPayloads` stayed empty for 60 s. metrickitd also refuses ad-hoc builds ("Bundle is not codesigned"). Its crash diagnostics also come from the same ReportCrash pass that writes the `.ips`, so they would add nothing when that report exists.
- **PLCrashReporter** (MIT, sends nothing) would work, but it is a large dependency with its own Mach exception handling. The note only has to cover what the `.ips` misses, and 300 lines of C do that.

## What the report holds

`CrashReportBuilder` builds the report from an allow-list. It reads only the fields below and never copies a source and deletes from it:

- Coral version and build, macOS version and build, Mac model identifier (e.g. `Mac16,10`), CPU architecture
- crash time in UTC, rounded down to the minute
- exception type, signal, subtype and codes (from the `.ips`), or the signal, code and fault address (from the note), plus an uncaught exception's name if it matches `[A-Za-z][A-Za-z0-9_]*`
- frames: the crashed thread (64), other threads (16 each, up to 24 threads, while they fit) and the last exception backtrace. Each frame is the image's file name, the offset and the symbol, for Coral's own images (anything inside `Coral.app/Contents/`) and Apple's (`/System/`, `/usr/lib/`, `/usr/libexec/`). Any other image is printed as `(other)`, with no name, offset or symbol.
- a random report id

Everything else is never read: paths, host and user names, serial numbers, the crash reporter key and device ids, environment, arguments, the `asi` messages (which can hold a Swift `fatalError` message or dyld environment), thread and queue names, source file paths, parent process, and other apps. Each allowed value must also match a pattern, or it becomes `unknown`/`Mac`. A last pass replaces the home folder and any `/Users/<name>` with `~`, and the user and host names with `<user>`/`<host>`, in case one hid in an allowed field. Reports are capped at 60 KB. Tests plant a home path, host name, serial, environment variables, an API key, a project name, another app's library and its symbols in a sample `.ips`, and check that none survive (`CrashReportBuilderTests`).

## Sending

**Send** posts `{id, appVersion, osVersion, model, report}` to Coral's crash endpoint (server code not in this repo). `report` is exactly the text the prompt showed, and the other fields are already in it. The sender (`CrashReportSender`) signs in anonymously with an identity of its own, stored in `Crash/auth.json` (mode 600). Because of that, a report can't be tied to anything else the app signs in for, and the two never race to refresh one token. If the build has no relay configured, the prompt says sending isn't set up in this copy, and Send is disabled.

On the server:

- One table holds `id, received_at, app, app_version, os_version, model, report`. `app` is `island` or `terminal`, read from the report's first line. The report is at most 64 KB. Row-level security is on with no policies, and the public roles have no grants: only the endpoint writes. No uid is stored.
- Counting and storing happen in one transaction. The limits are 3 a minute and 10 an hour per anonymous identity, and 600 an hour from everyone together, so fresh anonymous identities can't flood the table. Anonymous sign-ins are also limited to 30 an hour per IP. A repeated id is a no-op.
- Reports older than 90 days are deleted daily.
- The endpoint verifies the sign-in token, caps the body size, validates every field, and answers 204, 400, 401, 413 or 429.

## Coral Terminal (T8.3)

Coral Terminal uses the same code, shared through CoralKit: `CoralCrash` (the allow-list builder, the inbox that finds the last crash, the sender) and `CoralCrashHandler` (the C handler). What differs per app is a `CrashApp`: the name on the report's first line ("Coral Terminal crash report"), the bundle, the main executable, the module names trimmed from the summary, and the helpers whose crashes count too (`coral-pty-host`, `coral-hook`, `coral-terminal`). A helper's report adds a `Part:` line with its name from that fixed list; nothing else about the process is read.

- **Where it looks.** macOS's reports for the app and the three helpers, and two notes in `~/Library/Application Support/Coral Terminal/Crash`: `last-crash.txt` (the app's handler) and `pty-host-crash.txt` (the pty host's, `coral-pty-host/HostCrash.swift`). The newest note wins, through macOS's report for the same pid when there is one; both notes are deleted once one is asked about. The clock is the file `last-seen` (0600). A tagged dev build looks in `Coral Terminal Dev/<tag>/Crash`. macOS writes user folders in its reports as `/Users/USER`, so a dev build can also pick up the installed app's helpers' reports. The clock only moves to the newest crash looked at, never to "now", so a macOS report written a few seconds after a look is still found; a helper's report, which macOS leaves without a version, takes the note's or the running app's. Settings that didn't come from the app's own database (a fallback, a sample run) turn crash reports off for that run, so a fallback never undoes Never send.
- **When it asks.** The app's own crash: at the next launch, 1.5 s after the window is up. A helper's crash: while the app runs, as soon as its note or report lands (a file watch on both folders). Either way only once no key was pressed for 2 s, and ↵ or Space does nothing for the sheet's first 0.6 s, so a key meant for a tab never sends a report. Files are read off the main thread.
- **The ask** (`UI/Trust/CrashReportSheet.swift`): a sheet on the window, like T3.5's hook sheet. The title says the app or "A part of Coral Terminal" quit, one line says what happened, three facts say what is sent, what never is and where it goes, and "Show what's sent" opens the exact text. Esc is Don't send, ↵ presses the ringed control, Tab moves the ring through "Show what's sent", Don't send and Send. A click outside doesn't answer it.
- **Never send** (Settings › Privacy › Crash reports). The app uninstalls its handler, deletes the notes, and creates the file `off`. The pty host is long-lived and can't read the settings database, so its handler checks for `off` (`access`, async-signal-safe) before writing.
- **Sending.** `CoralCrashURL` and `CoralCrashKey` in Info.plist come from `terminal/Config/Terminal.xcconfig`, which reads the git-ignored `terminal/Config/Relay.local.xcconfig` (copy `Relay.example.xcconfig` to make it). Without it the app sends no reports: the ask says sending isn't set up. `tools/release.sh` refuses an app without them. The sender's own anonymous identity is `Crash/auth.json`.
- **Debug switches:** `-CoralTerminalCrashNow` (a real SIGSEGV 2 s after launch), `-CoralTerminalSimulateCrash`, `-CoralTerminalCrashExpand 1`, `-CoralTerminalCrashSend 1`, `-CoralTerminalCrashRelayURL`/`-CoralTerminalCrashRelayKey`, and `-CoralTerminalBackground 1` (the window opens without taking the keyboard). To crash a helper: `kill -SEGV` its pid.

## Developing

Coral Terminal's debug switches are listed above. Coral Island (a separate app) has its own launch arguments and prompt window, which aren't part of this repo.
