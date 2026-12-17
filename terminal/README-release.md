# Releasing Coral Terminal

Coral Terminal ships like Coral: a notarized app in a DMG that updates itself with Sparkle 2. It has its own feed, its own Sparkle key and its own versions. One command builds a release. It publishes nothing.

## The command

```
terminal/tools/release.sh <version> <build>
# e.g. terminal/tools/release.sh 0.1.0 1
```

- `version` is what people see (`CFBundleShortVersionString`).
- `build` is a whole number that goes up with every release (`CFBundleVersion`). Sparkle uses it to decide what's newer, so never reuse one.

The script stops when `terminal/`, `CoralKit/` or `hook/` have uncommitted changes (`--allow-dirty` skips that, for trying the script out), when GhosttyKit isn't built (`terminal/scripts/build-ghosttykit.sh`), and when the release has no /log entry.

## Before building: the public repo

The app's code is public at github.com/usecoral/coral-terminal (GPL-3.0), and every DMG ships from code that is there.

1. If pull requests were merged on GitHub since the last sync, bring them in first: `terminal/tools/sync-public.sh <public clone> --bring-in`. A plain sync refuses until they are.
2. Sync and push: `terminal/tools/sync-public.sh <public clone> "<subject>" --push`. Wait for the public repo's CI to pass, then build the DMG from that same commit here.
3. The sync publishes everything committed under `terminal/`, `hook/` and `CoralKit/`, from any session. The export stops on pointers to private files; private plans written as prose in comments or commit messages it can't catch, so keep them out.

## What it does

1. Archives the Release build signed for the team, with the version and build passed in.
2. Exports it for Developer ID and sends it to Apple's notary service, then waits (up to 20 minutes).
3. Checks the notarized app: `codesign --verify`, Gatekeeper, the stapled ticket, the version, the bundle id, no dev tag, the release session host agent, and each helper (`coral-pty-host`, `coral-terminal`, `coral-hook`) signed by the team for Developer ID with its own identifier and the hardened runtime.
4. Builds `CoralTerminal-<version>-<build>.dmg` over `terminal/tools/dmg/` (Figma: Coral Terminal · v2 look › "DMG background · Coral Terminal · T8.2"). The first run asks to let your terminal control Finder.
5. Writes `appcast.xml` signed with Coral Terminal's key, with the release notes embedded, and checks that the key in the keychain is the one the app carries.
6. Deletes the build folder, also when a step fails.

Everything lands in `dist/terminal-<version>-<build>/` (git-ignored); the archive stays in `work/` for its dSYMs.

Before anything goes to Apple, the script runs `scripts/acknowledgements-check.py` on the archived app, with its dSYM for the symbols the archive strips (T1.7): every open source part that ships must be named in `CoralTerminal/Resources/Acknowledgements` with its license text, and nothing listed may be gone. When a dependency or the Ghostty pin changes and it fails, add the part (its text from the source the build used) or move the archive member to the right part in the script's table.

The archived app must carry the crash report relay (T8.3, `CoralCrashURL` and `CoralCrashKey`), read from Coral Island's `app/Config/Relay.local.xcconfig` through `Config/Terminal.xcconfig`; the script stops when it is missing.

## Release notes

`site/lib/log.ts` is the one source, as for Coral. Coral Terminal's entries carry `product: "terminal"`: they count their versions on their own, /log shows them as "Coral Terminal 0.1.0" at `#terminal-0.1.0`, and the iPhone's What's new never shows them. The script runs `site/scripts/release-notes.mjs <version> --html --product terminal`. Ask the user what to write first.

The entry's `highlights` (at most 3 short lines) are what the "Updated to" card shows in the app after the update. The app reads them from `CoralTerminal/Resources/Highlights.json`, never from the network. Make it with `node site/scripts/release-notes.mjs --highlights > terminal/CoralTerminal/Resources/Highlights.json` and commit it with the entry; the script stops when the file is out of date (and rewrites it for you to commit). With no `highlights`, the card shows the title and See all only.

## Publishing

To the release store, the same one as Coral's, never over an existing file:

1. Upload `CoralTerminal-<version>-<build>.dmg`.
2. Upload `appcast.xml` as `terminal/appcast.xml`, with a 60 s cache. It is the only file that is ever overwritten.
3. With `CORAL_DOWNLOADS_BASE` set, the site sends `usecoral.app/terminal/appcast.xml` (`SUFeedURL`, `site/app/terminal/appcast.xml/route.ts`) and `usecoral.app/downloads/<file>` (`site/next.config.ts`) to the release store. Check both:

```
curl -sIL https://usecoral.app/terminal/appcast.xml | head
curl -sIL https://usecoral.app/downloads/CoralTerminal-<version>-<build>.dmg | head
```

4. Turn the site on (S.5). In the site's Vercel Production env, set `CORAL_TERMINAL_DMG_URL` to `https://usecoral.app/downloads/CoralTerminal-<version>-<build>.dmg` (never the store's own URL) and `CORAL_TERMINAL_VERSION` to `<version>`, then redeploy. One switch does three things: `/terminal` swaps the waitlist for Download for Mac (Send to my Mac on phones), the eyebrow reads "New", and Coral Terminal's /log entries show on /log and in the nav (`LOG` in `site/lib/log.ts`; the release notes read `ALL_LOG`, so they work before the switch). Set the entry's `date` to the release day first. After the deploy, run `site/scripts/indexnow.mjs`.
5. Tag the public repo at the synced commit, `v<version>-<build>` (e.g. `v0.2.1-19`), and make a GitHub Release from the tag with the DMG attached and the /log entry as its notes: the GPL wants the source of every shipped build findable.
6. X post for @coralagents, after the release is live. **Ask first:** offer the release's changes from its /log entry and ask whether to make a post and which changes get a card. Build nothing until the answer comes. Then use the `x-posts` skill.

## Updates in the app

Release builds check the feed once a day while Settings › General › Check for updates on its own is on; Check now and Coral Terminal › Check for Updates… check right away. Debug builds, tagged dev builds, the engine gate and the tests never check. The code is `CoralTerminal/App/Updater.swift`.

An update keeps every agent and shell running, whatever Settings › General › When you quit says: Sparkle's quit sets `QuitPlan.forUpdate`, the session host replaces itself in place with the new build's binary once the new bundle is whole (`BinaryWatch`, `Host.upgradeInPlace`), and the relaunched app reattaches. The agent's host is trusted by launchd's record; a socket host (Login Items off) seals its hand-off with a key in the login keychain (`ExecSeal`, item "Coral Terminal session host"). Before the exec it checks that the new binary reads the same key; if not, it keeps its sessions and retires once they end instead of exec'ing.

## The Sparkle key

Coral Terminal's own key, in the login keychain under the account `coral-terminal` (made 2026-11-09). Its public half is `SUPublicEDKey` in `terminal/project.yml`. **If it is lost, installed copies can't update.** Back it up somewhere safe and out of git:

```
<derived data>/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys --account coral-terminal -x coral-terminal-sparkle-key.txt
```

then delete the file. To use it on another Mac: `generate_keys --account coral-terminal -f coral-terminal-sparkle-key.txt`. Never make a new key for this app.

## Testing an update

Updates only replace hosts in team-signed builds (ad-hoc builds pin the app's file hash). A tagged dev build runs the whole flow without touching your real app or data:

- Build N and N+1 of the same tag with `CODE_SIGN_IDENTITY="Apple Development" DEVELOPMENT_TEAM=L5LZ6NU65K` and `CURRENT_PROJECT_VERSION` 1 and 2. Zip N+1, then run `generate_appcast --account coral-terminal` on the folder and serve it on localhost.
- Open N with `-CoralTerminalTestUpdates 1 -SUFeedURL http://127.0.0.1:<port>/appcast.xml`, and `CORAL_TERMINAL_TEST_SEAL=1` in its environment so its socket host seals as Release does (`open -n -g --env CORAL_TERMINAL_TEST_SEAL=1 <app> --args …`). Add `-CoralTerminalRegisterHostAgent YES` for the agent's host instead.
- With an agent streaming, Check now › Install and Relaunch. The tab must keep streaming after the relaunch, in both cases.
