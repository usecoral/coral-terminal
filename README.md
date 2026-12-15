# Coral Terminal

**Juggle agents, not context.**

Coral Terminal is a free Mac terminal for people who run several coding agents at once: Claude Code, Codex, GitHub Copilot and OpenCode. Each project gets its own tabs and agents, and every tab shows whether its agent is working, done or waiting on you. When one asks something, you answer it right there.

It's a real terminal too. Plain tabs run your shell as usual, on the same engine as [Ghostty](https://ghostty.org).

![Coral Terminal](docs/screenshot.png)

## What it does

- **See every agent at a glance.** A ring around each agent's icon: blue while it works, amber when it needs you, green when it's done.
- **Answer where you are.** Claude Code and Codex questions, permissions and plans come as cards in the tab. Answer with a key.
- **Keep every project apart.** Tabs, groups and agents are filed under their project. ⌃1 to ⌃9 jumps between them.
- **Lose nothing.** Quit, update or crash, and your agents and shells keep running. They come back where they were.
- **Read an agent like a chat.** Switch a Claude Code, Codex or Antigravity tab between its own terminal screen and a Chat view with ⌘E.
- **Make it yours.** Ask your agent to change Coral Terminal's layout, theme or panels. Mods ask before they reach anything.

No account, no analytics. Your sessions stay on your Mac.

## Install

Download it from [usecoral.app/terminal](https://usecoral.app/terminal) and drag it to Applications. It needs macOS 14 or later, on Apple silicon or Intel, and updates itself.

Docs: [usecoral.app/terminal/docs](https://usecoral.app/terminal/docs)

## How it works

The window never runs your shell. A small background helper, `coral-pty-host`, owns every terminal, so your agents keep running when the app quits, crashes or updates. Agents report to it through `coral-hook`, and mods run in a sandbox of their own.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/how-it-works-dark.svg">
  <img src="docs/how-it-works-light.svg" width="720" alt="The app sends keys, resizes and your answers to coral-pty-host, the session helper, and gets back output, asks and agent states. The helper owns the terminal your shell and agent run in. The agent runs coral-hook, which sends the helper events and asks that wait for you, and coral-terminal, which sends requests to start or message other agents. The app also runs mods in coral-parts, a sandbox, which sends back what to draw and requests.">
</picture>

More in the docs: [How it works](https://usecoral.app/terminal/docs/how-it-works).

## Build from source

You need Xcode 26 with its Metal Toolchain, [XcodeGen](https://github.com/yonaskolb/XcodeGen) and Zig 0.17.0.

```sh
git clone --recurse-submodules https://github.com/usecoral/coral-terminal
cd coral-terminal
terminal/scripts/build-ghosttykit.sh
cd terminal && xcodegen && cd ..
terminal/scripts/dev-build.sh --tag me --derived-data /tmp/coral-dd build
terminal/scripts/dev-build.sh --tag me --derived-data /tmp/coral-dd open
```

A tagged build runs beside an installed Coral Terminal and never touches its data. [CONTRIBUTING.md](CONTRIBUTING.md) has the details, and [terminal/FORKING.md](terminal/FORKING.md) covers shipping your own build.

## What's in this repo

| Folder | What | License |
|---|---|---|
| `terminal/` | The app, its session host and helpers | GPL-3.0 |
| `terminal/ShellIntegration/` | The shell scripts that report prompts and folders | MIT |
| `hook/` | `coral-hook`, which agents' hooks run to report their state | MIT |
| `CoralKit/` | Shared Swift packages: agent history, hooks, protocol | MIT |

The Ghostty engine is a submodule at `terminal/vendor/ghostty`, with Coral's patches in `terminal/vendor/patches`.

## Contributing

Bugs, ideas and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md). Security problems go to [SECURITY.md](SECURITY.md), not an issue.

## License

Coral Terminal is GPL-3.0-only ([LICENSE](LICENSE)); the folders above marked MIT carry their own license file. The name "Coral Terminal" and the logo are not covered by either license: see [TRADEMARK.md](TRADEMARK.md).
