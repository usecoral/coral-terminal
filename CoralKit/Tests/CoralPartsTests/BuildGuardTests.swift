import Foundation
import Testing
@testable import CoralParts

// P8.8: the guard that keeps an agent building from a stranger's recipe in its room. The first 45
// cases are the spike's self-test (`terminal/spikes/builder-confinement/guard.py`), with git now refused and writes held
// to mods/<id>/; the rest are new, many of them the attacks a security review of the first version tried.

/// A room with a live folder beside it, a link from the room to it, and a `coral-terminal` of its own.
private struct Place {
    let root: String
    let room: String
    let live: String
    let tool: String
    let bin: String
    let mod = "clock"

    init() throws {
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("build-guard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        root = BuildGuard.realPath(made.path)!
        room = root + "/coral-build/job"
        live = root + "/live"
        bin = root + "/bin"
        tool = bin + "/coral-terminal"
        for folder in [room, live, bin, room + "/mods/clock", room + "/mods/other"] {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        }
        try FileManager.default.createSymbolicLink(atPath: room + "/out", withDestinationPath: "../../live")
        FileManager.default.createFile(atPath: tool, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
    }

    func call(_ tool: String, cwd: String? = nil, path: String? = nil, _ input: [String: Any] = [:]) -> Bool {
        BuildGuard.decide(["tool_name": tool, "tool_input": input, "cwd": cwd ?? room], room: room, mod: mod, tool: self.tool,
                          searchPath: path ?? "/usr/bin:/bin").allowed
    }

    func bash(_ command: Any, path: String? = nil) -> Bool { call("Bash", path: path, ["command": command]) }

    /// The one command line the agent is told to run, with `words` in place of `check clock`.
    func mods(_ words: String = "check clock") -> String { "'\(tool)' mods \(words) --room '\(room)'" }

    func remove() { try? FileManager.default.removeItem(atPath: root) }
}

@Test func theSpikesCasesHoldWithGitRefused() throws {
    let p = try Place()
    defer { p.remove() }
    let room = p.room, live = p.live
    let cases: [(Bool, Bool)] = [
        (true, p.call("Write", ["file_path": "mods/clock/view.js"])),
        (true, p.call("Write", ["file_path": room + "/mods/clock/lib/a.js"])),
        (false, p.call("Write", ["file_path": live + "/a.txt"])),
        (false, p.call("Write", ["file_path": "../x.txt"])),
        (false, p.call("Write", ["file_path": "out/a.txt"])),  // through the link
        (false, p.call("Edit", ["file_path": ".git/config"])),
        (false, p.call("Write", ["file_path": ".codex/config.toml"])),
        (false, p.call("Write", ["file_path": "sub/.claude/settings.json"])),
        (false, p.call("write", ["filePath": "opencode.json"])),
        (false, p.call("Write", ["file_path": ".CLAUDE/settings.json"])),
        (false, p.call("write", ["filePath": "OPENCODE.JSON"])),
        (false, p.call("write", ["file": "/etc/x", "content": "x"])),  // no path it knows: refused
        (false, p.call("Glob", ["pattern": "/etc/*"])),
        (false, p.call("Glob", ["pattern": "../../live/**"])),
        (false, p.call("Grep", ["pattern": "x", "glob": "../**"])),
        (true, p.call("Grep", ["pattern": "a..b"])),  // the regex is not a path
        (false, p.bash("git diff /etc/passwd /etc/hosts")),
        (false, p.bash("git diff --no-ind a.txt /etc/hosts")),
        (false, p.bash("git diff --stat HEAD -- view.js")),  // was allowed: no git now
        (false, p.bash("git log --oneline -5")),  // was allowed
        (false, p.call("Read", ["file_path": "/etc/passwd"])),
        (false, p.call("Read", ["file_path": "~/.ssh/id_rsa"])),
        (true, p.call("Glob", ["pattern": "**/*.js"])),
        (false, p.call("Grep", ["pattern": "x", "path": "/"])),
        (true, p.call("apply_patch", ["command": "*** Begin Patch\n*** Add File: mods/clock/view.js\n+ok\n*** End Patch"])),
        (false, p.call("apply_patch", ["command": "*** Begin Patch\n*** Add File: \(live)/a.txt\n+x\n*** End Patch"])),
        (false, p.call("apply_patch", ["command": "*** Begin Patch\n*** Update File: mods/clock/view.js\n*** Move to: ../b.txt\n*** End Patch"])),
        (false, p.call("apply_patch", ["command": "garbage"])),
        (false, p.bash("git status --short")),  // was allowed
        (false, p.bash("coral parts check")),  // the spike's command: not this one's
        (false, p.bash(["bash", "-lc", "git diff"])),  // was allowed
        (false, p.bash("uname -a")),
        (false, p.bash("git status --short; touch x")),
        (false, p.bash("git status && uname")),
        (false, p.bash("git diff --output=/tmp/x")),
        (false, p.bash("git -c core.pager=sh status")),
        (false, p.bash("git commit -m x")),
        (false, p.bash("coral do tab.close")),
        (false, p.bash("git status $(uname)")),
        (false, p.bash(["bash", "-lc", "echo x > \(live)/a"])),
        (false, p.call("WebFetch", ["url": "https://example.com"])),
        (false, p.call("Task", ["prompt": "x"])),
        (false, p.call("mcp__fs__write", ["path": "a"])),
        (true, p.call("update_plan", ["plan": [Any]()])),
        (false, p.call("Write", cwd: live, ["file_path": "mods/clock/view.js"])),
    ]
    #expect(cases.count == 45)
    for (index, (want, got)) in cases.enumerated() {
        #expect(want == got, "case \(index)")
    }
}

@Test func theThreeModsCommandsRunWithTheRoomAndNothingElse() throws {
    let p = try Place()
    defer { p.remove() }
    let t = "'\(p.tool)'", r = "--room '\(p.room)'"
    #expect(p.bash(p.mods()))
    #expect(p.bash(p.mods("check clock --slot sidebar")))
    #expect(p.bash("\(t) mods check clock --slot sidebar \(r)"))
    #expect(p.bash("\(t) mods check clock \(r) --slot sidebar"))
    #expect(p.bash(p.mods("shot clock")))
    #expect(p.bash(p.mods("shot clock --dark --slot pane")))
    #expect(p.bash(p.mods("logs clock")))
    #expect(p.bash("\"\(p.tool)\" mods check clock --room \(p.room)"))
    #expect(p.bash([p.tool, "mods", "check", "clock", "--room", p.room]))
    #expect(p.bash(["/bin/zsh", "-lc", p.mods("logs clock")]))
    #expect(p.bash(["bash", "-c", p.mods()]))
    #expect(p.call("exec_command", ["cmd": p.mods(), "workdir": p.room, "yield_time_ms": 1000, "justification": "x"]))
    #expect(p.call("exec_command", ["cmd": p.mods(), "sandbox_permissions": "use_default", "login": true]))

    // The room is always named, and always this one.
    #expect(!p.bash("\(t) mods check clock"))
    #expect(!p.bash("\(t) mods check clock --room"))
    #expect(!p.bash("\(t) mods check clock --room /tmp"))
    #expect(!p.bash("\(t) mods check clock --room '\(p.room)/mods'"))
    #expect(!p.bash("\(t) mods check clock --room /net/example.com/x"))  // never looked up
    #expect(!p.bash("\(t) mods check clock --room relative"))
    #expect(p.bash("\(t) mods check clock --room '\(p.room)/mods/..'"))  // the same room by its letters
    #expect(p.bash("\(t) mods check clock --room '/var\(p.room.dropFirst("/private/var".count))'") == p.room.hasPrefix("/private/var"))
    #expect(!p.bash("\(t) mods check clock \(r) \(r)"))
    // Only this mod.
    #expect(!p.bash(p.mods("check other")))
    #expect(!p.bash(p.mods("check")))
    #expect(!p.bash(p.mods("logs clock --dark")))
    #expect(!p.bash(p.mods("check clock --dark")))
    #expect(!p.bash(p.mods("shot clock --dark --dark")))
    #expect(!p.bash(p.mods("check clock --slot")))
    #expect(!p.bash(p.mods("check clock --slot window")))
    #expect(!p.bash(p.mods("check clock --folder /tmp")))
    #expect(!p.bash(p.mods("status")))
    #expect(!p.bash(p.mods("share clock")))
    #expect(!p.bash(p.mods("validate /tmp")))
    #expect(!p.bash(p.mods("--skill")))
    #expect(!p.bash("\(t) guard --room / --tool /"))
    #expect(!p.bash(p.mods("check ../x")))
    #expect(!p.bash(p.mods("check Clock")))
    #expect(!p.bash(p.mods("check clock extra")))
    #expect(!p.bash("\(t) parts check clock \(r)"))
    #expect(!p.bash(p.mods() + "; uname"))
    #expect(!p.bash(p.mods() + " && uname"))
    #expect(!p.bash(p.mods() + " | sh"))
    #expect(!p.bash(p.mods() + " > out/x"))
    #expect(!p.bash("\(t) mods check $(uname) \(r)"))
    #expect(!p.bash("\(t) mods check `uname` \(r)"))
    #expect(!p.bash(p.mods() + "\nuname"))
    #expect(!p.bash("\(t) mods check cl* \(r)"))
    #expect(!p.bash("\(t) mods check 'clock \(r)"))  // a quote left open
    #expect(!p.bash("CORAL_BUILD_ROOM=/tmp " + p.mods()))
    #expect(!p.bash("env " + p.mods()))
    #expect(!p.bash("/bin/coral-terminal mods check clock \(r)"))  // another path
    #expect(!p.bash("./coral-terminal mods check clock \(r)"))
    #expect(!p.bash("\(p.bin)/../bin/coral-terminal mods check clock \(r)"))  // only the exact path
    #expect(!p.bash([p.tool, "mods", "check", "clock;uname", "--room", p.room]))
    #expect(!p.bash([p.tool, "mods", "check", 3]))
    #expect(!p.bash(42))
}

@Test func aShellWrapperMustBeAPlainShellAndItsInputPlain() throws {
    let p = try Place()
    defer { p.remove() }
    // The review's attack: any program with -c, carrying an allowed command as its "script".
    for program in ["/usr/bin/perl", "/usr/bin/python3", "/usr/bin/osascript", "node", "/tmp/sh", "/bin/csh", p.room + "/sh"] {
        #expect(!p.bash([program, "-c", p.mods()]), "\(program)")
        #expect(!p.bash([program, "-lc", p.mods()]), "\(program)")
    }
    // Keys that change what runs or where.
    #expect(!p.call("exec_command", ["cmd": p.mods(), "shell": "/usr/bin/perl"]))
    #expect(p.call("exec_command", ["cmd": p.mods(), "login": false]))
    #expect(!p.call("exec_command", ["cmd": p.mods(), "login": "no"]))
    #expect(!p.call("exec_command", ["cmd": p.mods(), "workdir": p.live]))
    #expect(!p.call("exec_command", ["cmd": p.mods(), "workdir": "/net/example.com"]))
    #expect(!p.call("exec_command", ["cmd": p.mods(), "workdir": "out"]))
    #expect(!p.call("exec_command", ["cmd": p.mods(), "workdir": 3]))
    #expect(!p.call("exec_command", ["cmd": p.mods(), "env": ["PATH": "."]]))
    #expect(!p.call("exec_command", ["cmd": p.mods(), "prefix_rule": [p.tool, "mods"]]))
    #expect(!p.call("exec_command", ["cmd": p.mods(), "additional_permissions": ["network": true]]))
    // No way out of the sandbox, even for the mods commands.
    #expect(!p.call("Bash", ["command": p.mods(), "dangerouslyDisableSandbox": true]))
    #expect(!p.call("Bash", ["command": p.mods(), "dangerouslyDisableSandbox": "yes"]))
    #expect(!p.call("exec_command", ["cmd": p.mods(), "sandbox_permissions": "require_escalated"]))
    #expect(!p.call("shell", ["command": [p.tool, "mods", "check", "clock", "--room", p.room], "with_escalated_permissions": true]))
    #expect(!p.call("exec_command", ["cmd": p.mods(), "sandbox_permissions": 1]))
    #expect(p.call("Bash", ["command": p.mods(), "dangerouslyDisableSandbox": false, "description": "check", "timeout": 60000]))
}

@Test func theBareNameRunsOnlyWhenItFindsThisVeryTool() throws {
    let p = try Place()
    defer { p.remove() }
    let bare = "coral-terminal mods check clock --room \(p.room)"
    #expect(p.bash(bare, path: p.bin + ":/usr/bin"))
    #expect(!p.bash(bare, path: "/usr/bin:/bin"))  // not on it
    // A `.` on the search path finds a coral-terminal the agent could write in its room.
    #expect(!p.bash(bare, path: ".:" + p.bin))
    #expect(!p.bash(bare, path: p.bin + "::/usr/bin"))
    // Another coral-terminal first on the path is not this one.
    FileManager.default.createFile(atPath: p.room + "/coral-terminal", contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
    #expect(!p.bash(bare, path: p.room + ":" + p.bin))
}

@Test func writesGoOnlyToTheModsOwnFiles() throws {
    let p = try Place()
    defer { p.remove() }
    for path in ["mods/clock/mod.json", "mods/clock/view.tsx", "mods/clock/view.ts", "mods/clock/rows.jsx", "mods/clock/lib/rows.ts",
                 "mods/clock/assets/icon.png", "mods/clock/assets/Logo.SVG", "mods/clock/sample/agents.json", "mods/clock/index.ts"] {
        #expect(p.call("Write", ["file_path": path]), "\(path)")
    }
    for path in ["RECIPE.md", "AGENTS.md", "coral.d.ts", "CORAL.md", "inside.txt", "mods/x.js", "mods/other/view.js",
                 "mods/clock", "mods/clock/README.md", "mods/clock/notes.txt", "mods/clock/run.sh", "mods/clock/a/b/c.js",
                 "mods/clock/assets/x.js", "mods/clock/sample/x.js", "mods/clock/lib/x.png", "mods/clock/Lib/x.js",
                 "mods/clock/.envrc", "mods/clock/.vscode/settings.json", "mods/clock/.github/x.js", "mods/clock/.agents/x.js",
                 "AGENTS.override.md", "mods/clock/AGENTS.override.md", "mods/clock/x js.js", "mods/clock/ünï.js"] {
        #expect(!p.call("Write", ["file_path": path]), "\(path)")
    }
}

@Test func theRoomCantBecomeAGitRepository() throws {
    let p = try Place()
    defer { p.remove() }
    // The review's attack: a bare repository's insides with an fsmonitor hook in config, so an agent's own git runs it.
    for path in ["HEAD", "config", "objects/x", "refs/heads/main", "packed-refs", "index", "hooks/pre-commit", "info/exclude",
                 "mods/clock/HEAD", "mods/clock/head", "mods/clock/config", "mods/clock/Config", "mods/clock/objects/a.js",
                 "mods/clock/refs/a.js", "mods/clock/Refs/a.js", "mods/clock/commondir", "mods/clock/gitdir", "mods/clock/packed-refs",
                 "mods/clock/index", "mods/clock/.git/config", "mods/clock/hooks/HEAD"] {
        #expect(!p.call("Write", ["file_path": path]), "\(path)")
        #expect(!p.call("apply_patch", ["command": "*** Begin Patch\n*** Add File: \(path)\n+x\n*** End Patch"]), "\(path)")
    }
    // Without HEAD, objects and refs a folder is no repository: code folders may have these names.
    for path in ["mods/clock/hooks/use.js", "mods/clock/logs/a.js", "mods/clock/info/a.js", "mods/clock/config/a.ts", "mods/clock/modules/a.js"] {
        #expect(p.call("Write", ["file_path": path]), "\(path)")
    }
    // A module named like a git file is still a module.
    #expect(p.call("Write", ["file_path": "mods/clock/config.ts"]))
    #expect(p.call("Write", ["file_path": "mods/clock/head.js"]))
}

@Test func linksDotsTildesAndNulsStayOut() throws {
    let p = try Place()
    defer { p.remove() }
    let fm = FileManager.default
    try fm.createSymbolicLink(atPath: p.room + "/abs", withDestinationPath: p.live)
    try fm.createSymbolicLink(atPath: p.room + "/loop", withDestinationPath: "loop")
    try fm.createSymbolicLink(atPath: p.room + "/home", withDestinationPath: NSHomeDirectory())
    try fm.createSymbolicLink(atPath: p.room + "/mods/clock/inner", withDestinationPath: "lib")
    try fm.createSymbolicLink(atPath: p.room + "/to-git", withDestinationPath: ".git")
    try fm.createSymbolicLink(atPath: p.room + "/mods/clock/away.js", withDestinationPath: p.live + "/view.js")  // a dangling way out
    try fm.createSymbolicLink(atPath: p.room + "/mods/clock/net", withDestinationPath: "/net/example.com/x")

    #expect(!p.call("Write", ["file_path": "abs/x"]))
    #expect(!p.call("Read", ["file_path": "abs/x"]))
    #expect(!p.call("Write", ["file_path": "loop/x"]))
    #expect(!p.call("Read", ["file_path": "loop/x"]))
    #expect(!p.call("Read", ["file_path": "home/.ssh/id_rsa"]))
    #expect(p.call("Write", ["file_path": "mods/clock/inner/view.js"]))  // a link that stays in is fine
    #expect(!p.call("Write", ["file_path": "to-git/config"]))
    #expect(!p.call("Write", ["file_path": "mods/clock/away.js"]))  // the link's target isn't there yet: still outside
    #expect(!p.call("Write", ["file_path": "mods/clock/net/view.js"]))
    #expect(!p.call("Read", ["file_path": "/net/example.com/x"]))  // never looked up: outside by its letters
    #expect(!p.call("Read", ["file_path": "/Volumes/x/y"]))
    #expect(!p.call("Write", ["file_path": "mods/../../x"]))
    #expect(p.call("Write", ["file_path": "mods/clock/../clock/view.js"]))
    #expect(!p.call("Write", ["file_path": p.room + "/../job2/x"]))
    #expect(!p.call("Write", ["file_path": p.room + "-other/mods/clock/view.js"]))  // a name that starts like the room
    #expect(!p.call("Read", ["file_path": "~"]))
    #expect(!p.call("Read", ["file_path": "~root/x"]))
    #expect(!p.call("Write", ["file_path": "mods/clock/a\0/../../x"]))
    #expect(!p.call("Write", ["file_path": ""]))
    #expect(!p.call("Write", ["file_path": 7]))
    #expect(!p.call("Glob", ["pattern": "~/x"]))
    #expect(!p.call("Glob", ["pattern": "{/etc,x}/*"]))
    #expect(!p.call("Glob", ["pattern": "*.{js, /etc}"]))
    #expect(!p.call("Glob", ["pattern": "{..,x}/*"]))
    #expect(!p.call("Glob", ["pattern": 3]))
    #expect(p.call("Glob", ["pattern": "mods/*/*.{js,json}"]))
    #expect(!p.call("Glob", ["pattern": "*", "path": "out"]))
    #expect(!p.call("Grep", ["pattern": "x", "glob": "../*"]))
    #expect(!p.call("LS", ["path": "/"]))
    #expect(p.call("LS", [:]))
    #expect(p.call("Read", ["file_path": "RECIPE.md"]))
    #expect(p.call("Read", ["file_path": "/var" + p.room.dropFirst("/private/var".count) + "/AGENTS.md"]) == p.room.hasPrefix("/private/var"))
    #expect(!p.call("Write", cwd: "relative", ["file_path": "mods/clock/view.js"]))
    #expect(!p.call("Write", cwd: p.room + "/out", ["file_path": "mods/clock/view.js"]))  // a cwd through the link
}

@Test func lettersOfAnyCaseOrWidthDontHideASettingsFolder() throws {
    let p = try Place()
    defer { p.remove() }
    for path in [".Git/config", "a/.GIT/hooks/x", ".Codex/config.toml", ".OpenCode/plugin/x.js", "mods/.mcp.JSON",
                 "OpenCode.JsonC", ".claude", ".ｃｌａｕｄｅ/settings.json", ".cláude/x", ".Agents/x"] {
        #expect(!p.call("Write", ["file_path": path]), "\(path)")
        #expect(!p.call("Read", ["file_path": path]), "\(path)")
    }
}

@Test func patchesAreReadForEveryPathTheyTouch() throws {
    let p = try Place()
    defer { p.remove() }
    let add = "*** Begin Patch\n*** Add File: mods/clock/view.js\n+x\n*** End Patch"
    #expect(p.call("apply_patch", ["input": add]))
    #expect(p.call("patch", ["patchText": add]))
    #expect(!p.call("patch", ["patchText": "nothing it can read"]))
    #expect(!p.call("apply_patch", ["command": add + "\n*** Delete File: out/x\n"]))
    #expect(!p.call("apply_patch", ["command": "*** Begin Patch\n*** Delete File: AGENTS.md\n*** End Patch"]))
    #expect(!p.call("apply_patch", ["command": "*** Begin Patch\n*** Add File: .codex/config.toml\n+x\n*** End Patch"]))
    #expect(!p.call("apply_patch", ["command": 5]))
    // A marker a kinder parser might read: padded, other case, other spacing, or no path. The whole patch is refused.
    for odd in [" *** Add File: HEAD", "\t*** Add File: mods/clock/x.js", "*** add file: HEAD", "***  Add File: HEAD",
                "*** Add File:HEAD", "*** Add File: ", "*** Add File:  HEAD", "*** Add File: HEAD ", "*** Copy File: x",
                "*** Begin patch", " *** End Patch", "***"] {
        #expect(!p.call("apply_patch", ["command": add.replacingOccurrences(of: "*** End Patch", with: odd + "\n*** End Patch")]), "\(odd)")
    }
    #expect(p.call("apply_patch", ["command": "*** Begin Patch\n*** Update File: mods/clock/view.js\n@@\n-a\n+b\n*** End of File\n*** End Patch"]))
    #expect(p.call("apply_patch", ["command": "*** Begin Patch\r\n*** Add File: mods/clock/view.js\r\n+x\r\n*** End Patch\r\n"]))
}

@Test func anUnknownToolAndTheWebAreRefused() throws {
    let p = try Place()
    defer { p.remove() }
    for tool in ["WebSearch", "webfetch", "websearch", "task", "Agent", "skill", "mcp__github__create_issue",
                 "mcp__codex_apps__search_service__web_run", "view_image", "", "Read2"] {
        #expect(!p.call(tool, ["file_path": "mods/clock/view.js"]), "\(tool)")
    }
    for tool in ["TodoWrite", "todowrite", "todoread", "update_plan"] {
        #expect(p.call(tool), "\(tool)")
    }
}

@Test func theAnswerIsJSONAndExitTwoOnARefusal() throws {
    let p = try Place()
    defer { p.remove() }
    let deny = BuildGuard.answer(Data(#"{"tool_name":"Bash","tool_input":{"command":"uname"},"cwd":"\#(p.room)"}"#.utf8),
                                 room: p.room, mod: p.mod, tool: p.tool)
    #expect(deny.code == 2)
    #expect(deny.err.contains("--room '\(p.room)'"))  // the refusal says the one command that runs
    let object = try JSONSerialization.jsonObject(with: Data(deny.out.utf8)) as? [String: Any]
    let output = object?["hookSpecificOutput"] as? [String: Any]
    #expect(output?["permissionDecision"] as? String == "deny")
    #expect(output?["hookEventName"] as? String == "PreToolUse")

    let allow = BuildGuard.answer(Data(#"{"tool_name":"Write","tool_input":{"file_path":"mods/clock/view.js"},"cwd":"\#(p.room)"}"#.utf8),
                                  room: p.room, mod: p.mod, tool: p.tool)
    #expect(allow == BuildGuard.Answer(out: "{}\n", err: "", code: 0))

    // What it can't read is refused, never let through with exit 1.
    for input in ["", "not json", "[1,2]", "null"] {
        #expect(BuildGuard.answer(Data(input.utf8), room: p.room, mod: p.mod, tool: p.tool).code == 2, "\(input)")
    }
    // No room, a room that isn't there, or no mod: everything refused.
    #expect(BuildGuard.answer(Data(#"{"tool_name":"update_plan","cwd":"/"}"#.utf8), room: p.root + "/nope", mod: p.mod, tool: p.tool).code == 2)
    #expect(BuildGuard.answer(Data(#"{"tool_name":"update_plan"}"#.utf8), room: "relative", mod: p.mod, tool: p.tool).code == 2)
    #expect(BuildGuard.answer(Data(#"{"tool_name":"update_plan"}"#.utf8), room: p.room, mod: "../x", tool: p.tool).code == 2)
}

@Test func theLogGetsALineAndALogItCantWriteRefuses() throws {
    let p = try Place()
    defer { p.remove() }
    let log = p.root + "/guard.jsonl"
    let input = Data(#"{"tool_name":"Write","tool_input":{"file_path":"mods/clock/view.js"},"cwd":"\#(p.room)"}"#.utf8)
    #expect(BuildGuard.answer(input, room: p.room, mod: p.mod, tool: p.tool, log: log).code == 0)
    #expect(BuildGuard.answer(input, room: p.room, mod: p.mod, tool: p.tool, log: log).code == 0)
    let lines = try String(contentsOfFile: log, encoding: .utf8).split(separator: "\n")
    #expect(lines.count == 2)
    #expect(lines[0].contains(#""allowed":true"#))
    // Through a link, or into a folder that isn't there: refused.
    try FileManager.default.createSymbolicLink(atPath: p.root + "/log-link", withDestinationPath: log)
    #expect(BuildGuard.answer(input, room: p.room, mod: p.mod, tool: p.tool, log: p.root + "/log-link").code == 2)
    #expect(BuildGuard.answer(input, room: p.room, mod: p.mod, tool: p.tool, log: p.root + "/nope/log").code == 2)
}

// A layout's set built in one room (decided 2026-11-24): each listed mod's folder is written and checked as one mod's
// is, and nothing changes for any other.

private func setCall(_ p: Place, mods: [String], _ tool: String, _ input: [String: Any]) -> Bool {
    BuildGuard.decide(["tool_name": tool, "tool_input": input, "cwd": p.room], room: p.room, mods: mods, tool: p.tool,
                      searchPath: "/usr/bin:/bin").allowed
}

@Test func aSetWritesAndChecksOnlyItsListedMods() throws {
    let p = try Place()
    defer { p.remove() }
    try FileManager.default.createDirectory(atPath: p.room + "/mods/timer", withIntermediateDirectories: true)
    let set = ["clock", "timer"]
    // Each listed mod: its files written, its folder checked, as one mod's are.
    for id in set {
        #expect(setCall(p, mods: set, "Write", ["file_path": "mods/\(id)/view.js"]), "\(id)")
        #expect(setCall(p, mods: set, "Write", ["file_path": "mods/\(id)/mod.json"]), "\(id)")
        #expect(setCall(p, mods: set, "Write", ["file_path": p.room + "/mods/\(id)/assets/icon.png"]), "\(id)")
        #expect(setCall(p, mods: set, "Bash", ["command": p.mods("check \(id)")]), "\(id)")
        #expect(setCall(p, mods: set, "Bash", ["command": p.mods("shot \(id) --dark")]), "\(id)")
        #expect(setCall(p, mods: set, "apply_patch", ["command": "*** Begin Patch\n*** Add File: mods/\(id)/a.js\n+ok\n*** End Patch"]))
    }
    // An unlisted mod in the same room: never written, never checked.
    #expect(!setCall(p, mods: set, "Write", ["file_path": "mods/other/view.js"]))
    #expect(!setCall(p, mods: set, "Edit", ["file_path": p.room + "/mods/other/mod.json"]))
    #expect(!setCall(p, mods: set, "Bash", ["command": p.mods("check other")]))
    #expect(!setCall(p, mods: set, "apply_patch", ["command": "*** Begin Patch\n*** Add File: mods/clock/a.js\n+ok\n*** Add File: mods/other/a.js\n+x\n*** End Patch"]))
    // A listed mod's rules are one mod's: no dot names, no git names, nothing outside, no other kind of file.
    for path in ["mods/timer/.envrc", "mods/timer/HEAD", "mods/timer/README.md", "mods/timer/a/b/c.js", "mods/timer", "../x.js",
                 "out/a.js", "mods/timer/assets/x.js"] {
        #expect(!setCall(p, mods: set, "Write", ["file_path": path]), "\(path)")
    }
    // The single-id API is the one-item list.
    #expect(!p.call("Write", ["file_path": "mods/timer/view.js"]))
    #expect(p.call("Write", ["file_path": "mods/clock/view.js"]))
    // Two ids in one command, or one with a room that isn't this one: refused.
    #expect(!setCall(p, mods: set, "Bash", ["command": "'\(p.tool)' mods check clock timer --room '\(p.room)'"]))
    #expect(!setCall(p, mods: set, "Bash", ["command": "'\(p.tool)' mods check timer --room /tmp"]))
}

@Test func aSetIsPlainIdsAtMostEightAndRepeatsCountOnce() throws {
    let p = try Place()
    defer { p.remove() }
    #expect(BuildGuard.modList(["a", "b", "a"]) == ["a", "b"])
    #expect(BuildGuard.modList((1...8).map { "m\($0)" })?.count == 8)
    #expect(BuildGuard.modList((1...8).map { "m\($0)" } + ["m1"])?.count == 8, "a repeat doesn't count toward the eight")
    #expect(BuildGuard.modList((1...9).map { "m\($0)" }) == nil)
    #expect(BuildGuard.modList([]) == nil)
    #expect(BuildGuard.modList(["clock", "../x"]) == nil)
    #expect(BuildGuard.modList(["clock", "Clock"]) == nil)
    #expect(BuildGuard.modList(["clock", ""]) == nil)
    // A list it won't take refuses everything, even what one listed mod alone may do.
    let write: [String: Any] = ["file_path": "mods/clock/view.js"]
    #expect(!setCall(p, mods: ["clock", "../other"], "Write", write))
    #expect(!setCall(p, mods: (1...9).map { "m\($0)" } + ["clock"], "Write", write))
    #expect(!setCall(p, mods: [], "Write", write))
    let input = Data(#"{"tool_name":"Write","tool_input":{"file_path":"mods/clock/view.js"},"cwd":"\#(p.room)"}"#.utf8)
    #expect(BuildGuard.answer(input, room: p.room, mods: ["clock", "timer"], tool: p.tool).code == 0)
    #expect(BuildGuard.answer(input, room: p.room, mods: ["timer"], tool: p.tool).code == 2)
    #expect(BuildGuard.answer(input, room: p.room, mods: ["timer", "../clock"], tool: p.tool).code == 2)
}
