# Building and forking Coral Terminal

## To work on Coral Terminal

Build a tagged dev build. It runs beside an installed Coral Terminal and never touches it: its own bundle id, name, data folder (`~/Library/Application Support/Coral Terminal Dev/<tag>`), session host and Mach name, and no `coral-terminal://` links. It has no update feed.

```sh
terminal/scripts/dev-build.sh --tag NAME --derived-data <folder outside the repo> build   # or: test, open, stop, clean
```

A Debug build without a tag uses the same data folder as the installed app, and it only runs from Xcode's Run or under the tests. Use a tag unless you mean to.

## Why a Release build stops

A Release build carries Coral's identity: the bundle id `app.usecoral.Terminal`, its data folder, session host label and socket, Coral's update feed and the `coral-terminal://` scheme. Built by anyone but Coral, it would share an installed Coral Terminal's data, fight it for the socket, and update itself to Coral's own build. So the build stops unless it is signed by Coral's team (`project.yml`, "Check Release is Coral's").

## To ship your own build

The code is GPL-3.0, so you may ship a fork under the same license. The names "Coral" and "Coral Terminal" and the logo are not part of the license: a fork ships under its own name and icon. Change every one of these:

| What | Where |
|---|---|
| Bundle ids `app.usecoral.Terminal`, `.pty-host`, `.face`, `.parts`, `.parts-own` | `project.yml`; `TerminalKit/Sources/TerminalKit/HostXPC.swift` (`HostIdentity`); the LaunchAgent plist in `CoralTerminal/Resources/LaunchAgents/` (file name and label); every other file `grep -rl app.usecoral.Terminal` finds |
| Signing team `L5LZ6NU65K` | `HostXPC.swift` (`HostIdentity.team`), `../hook/Sources/coral-hook/Transport.swift`, the check in `project.yml`, `tools/release.sh` |
| Update feed and its public key | `SUFeedURL`, `SUPublicEDKey` in `project.yml`: your own feed, signed with your own Sparkle key, or remove both |
| URL scheme `coral-terminal` | `CFBundleURLTypes` in `project.yml` |
| App name and data folder "Coral Terminal" | `PRODUCT_NAME`, `CFBundleName` and `CFBundleDisplayName` in `project.yml`, and the "Coral Terminal" folder names in the code |
| Icon | `CoralTerminal/Resources/AppIcon.icon` (and `AppIconDev.icon` for Debug) |
| Crash reports | Leave `Config/Relay.local.xcconfig` out (then the app never sends any), or point it at your own relay |

Then a Release build signed by your team works the way Coral's does.
