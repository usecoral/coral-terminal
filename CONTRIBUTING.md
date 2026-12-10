# Contributing to Coral Terminal

Thanks for helping. Bugs, ideas and pull requests are all welcome.

## Before you start

- **A bug or an idea:** open an issue with the template that fits.
- **A security problem:** don't open an issue. See [SECURITY.md](SECURITY.md).
- **A bigger change:** open an issue first, so we can agree on the shape before you build it.

## Build

You need:

- Xcode 26 and its Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
- Zig at the version `terminal/vendor/ghostty/build.zig.zon` names (0.17.0 today)

```sh
git clone --recurse-submodules https://github.com/usecoral/coral-terminal
cd coral-terminal
terminal/scripts/build-ghosttykit.sh       # once per Ghostty pin, about 12 minutes the first time
cd terminal && xcodegen && cd ..
terminal/scripts/dev-build.sh --tag me --derived-data /tmp/coral-dd build
terminal/scripts/dev-build.sh --tag me --derived-data /tmp/coral-dd open
```

A tagged build (`--tag me`) has its own name, bundle id, session host and data folder, so it never touches an installed Coral Terminal or your real tabs. Use one for everything you run by hand.

A Release build stops unless it is signed by Coral's team. To ship your own build of Coral Terminal, see [terminal/FORKING.md](terminal/FORKING.md).

## Test

```sh
terminal/scripts/dev-build.sh --tag me --derived-data /tmp/coral-dd test
(cd CoralKit && swift test)
(cd terminal/TerminalKit && swift test)
```

Tests never use your real data: anything that needs a home folder, socket or database makes its own. New tests should pass the determinism lint (`python3 -I terminal/scripts/test-lint.py`): no sleep-then-assert, no fixed ports, no real hosts. See [terminal/scripts/README-tests.md](terminal/scripts/README-tests.md).

## Pull requests

- Keep each pull request to one change, with tests for what it fixes or adds.
- Say how you checked it: the tests you ran and what you tried in the app.
- UI changes: add a screenshot or a short recording.
- CI builds and runs every test on each pull request.

## Contributor License Agreement

Before we can merge your first pull request, you sign our [Contributor License Agreement](CLA.md). The bot asks on the pull request; it takes a minute and covers every later one. It lets us keep offering Coral Terminal under GPL-3.0 and its libraries under MIT.

## Licenses

The app is GPL-3.0-only. `hook/`, the shell integration (`terminal/ShellIntegration/`) and CoralKit are MIT; each of those folders has its own `LICENSE`. Code you contribute is under the license of the folder it goes in.

## Code of conduct

Be kind and assume good faith. See [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
