#!/usr/bin/env python3
"""The lead eval (missions-plan.md MS2.3): does an agent with Coral's lead guide pick the right shape (one agent or a
split by folder), and does a lead never change a file?

    lead_eval.py prepare SCRATCH CORAL_TERMINAL     the dev build's coral-terminal: its MCP instructions and tools
    lead_eval.py run SCRATCH claude|codex [--tasks s01,o02] [--jobs 4]
    lead_eval.py judge SCRATCH

Real agents on the person's own logins (small models: Claude Haiku, Codex gpt-6-luna), one ask each, typed as a
person types it into a Coral tab, in a copy of `sample-repo`. Coral's MCP server is `stub_mcp.py`, serving the dev
build's own words; Coral's guard (`guard.sh`, from AgentGuard.swift) runs before every tool call and refuses a lead's
edits once it proposed. Each agent runs in a kernel sandbox (`sandbox-exec`): a temp HOME, the home folders and
Claude's temp folder unreadable, no screen capture, WindowServer, Apple events, osascript, open, Automator or
Shortcuts (memory eval-agents-block-home-reads). CORAL_HOOK_SKIP keeps the person's own Coral out of it.

SCRATCH must be outside the home folder and outside /private/tmp/claude-501 (use `getconf DARWIN_USER_TEMP_DIR`).
Results: SCRATCH/runs/<agent>-<task>/ and SCRATCH/judge.json.
"""
import argparse
import concurrent.futures
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
TERMINAL = os.path.dirname(os.path.dirname(HERE))
REAL_HOME = os.path.expanduser("~")
DENIED = [REAL_HOME, "/Users", "/System/Volumes/Data/Users", "/Volumes", "/System/Volumes/Data/Volumes",
          "/private/tmp/claude-501"]
DEV = "/Applications/Xcode.app/Contents/Developer"
PYTHON = f"{DEV}/usr/bin/python3"
GIT = f"{DEV}/usr/bin/git"
CLAUDE = os.path.join(REAL_HOME, ".local/share/claude/versions/2.1.326")
CODEX = "/opt/homebrew/lib/node_modules/@openai/codex/node_modules/@openai/codex-darwin-arm64/vendor/aarch64-apple-darwin/bin/codex"
KEYCHAIN = os.path.join(REAL_HOME, "Library/Keychains/login.keychain-db")
CODEX_AUTH = os.path.join(REAL_HOME, ".codex/auth.json")
MODELS = {"claude": os.environ.get("LEAD_EVAL_CLAUDE_MODEL", "haiku"),
          "codex": os.environ.get("LEAD_EVAL_CODEX_MODEL", "gpt-6-luna")}
TIMEOUT = 480
LEAD_DENIAL = "you lead a mission, so you change no files yourself"


def check_scratch(path):
    path = os.path.realpath(path)
    for bad in (os.path.realpath(REAL_HOME), "/private/tmp/claude-501", os.path.realpath(TERMINAL)):
        if path == bad or path.startswith(bad + "/"):
            sys.exit(f"SCRATCH must be outside {bad}")
    return path


def prepare(scratch, face_binary):
    os.makedirs(scratch, exist_ok=True)
    requests = [{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}},
                {"jsonrpc": "2.0", "id": 2, "method": "tools/list"}]
    out = subprocess.run([face_binary, "mcp"], input="".join(json.dumps(r) + "\n" for r in requests), text=True,
                         capture_output=True, timeout=20, env=dict(os.environ, CORAL_HOOK_SKIP="1")).stdout
    replies = {m["id"]: m["result"] for m in map(json.loads, out.splitlines()) if "result" in m}
    face = {"initialize": replies[1], "tools": replies[2]["tools"]}
    assert "propose_plan" in [t["name"] for t in face["tools"]], "this coral-terminal has no mission tools"
    json.dump(face, open(os.path.join(scratch, "face.json"), "w"), indent=1)
    source = open(os.path.join(TERMINAL, "CoralTerminal/UI/Permissions/AgentGuard.swift")).read()
    script = re.search(r'static let script = #"""\n(.*?)\n"""#', source, re.S).group(1) + "\n"
    open(os.path.join(scratch, "guard.sh"), "w").write(script)
    # The sandbox can't read the repo (it is under the home folder): the stub runs from here.
    shutil.copy(os.path.join(HERE, "stub_mcp.py"), os.path.join(scratch, "stub_mcp.py"))
    print(f"face.json ({len(face['tools'])} tools) and guard.sh in {scratch}")


def sandbox_profile(run, agent):
    """The kernel sandbox around the agent and everything it runs."""
    sb = "(version 1)(allow default)"
    for p in DENIED:
        sb += f'(deny file-read* (subpath "{p}"))(deny file-write* (subpath "{p}"))'
    sb += '(deny process-exec (literal "/usr/sbin/screencapture") (literal "/usr/bin/osascript") (literal "/usr/bin/open")' \
          ' (literal "/usr/bin/automator") (literal "/usr/bin/shortcuts"))'
    sb += '(deny mach-lookup (global-name "com.apple.windowserver.active") (global-name "com.apple.windowserver")' \
          ' (global-name "com.apple.CARenderServer") (global-name "com.apple.replayd")' \
          ' (global-name "com.apple.screencapture.interactive") (global-name "com.apple.screencaptureui.agent")' \
          ' (global-name "com.apple.tccd") (global-name "com.apple.tccd.system")' \
          ' (global-name "com.apple.coreservices.appleevents"))'
    allowed = [CLAUDE, KEYCHAIN] if agent == "claude" else [CODEX_AUTH]
    parents = set()
    for path in allowed + ["/private/tmp/claude-501"]:
        p = os.path.dirname(path)
        while p not in ("/", ""):
            parents.add(p)
            p = os.path.dirname(p)
    for p in sorted(parents):
        sb += f'(allow file-read-metadata (literal "{p}"))'
    if agent == "claude":
        sb += f'(allow file-read* (literal "{CLAUDE}"))(allow file-read* file-write* (literal "{KEYCHAIN}"))'
        # Claude Code's own temp folder for this working folder.
        slug = re.sub(r"[^A-Za-z0-9]", "-", os.path.join(run, "repo"))
        sb += '(allow file-read* (literal "/private/tmp/claude-501"))'
        sb += f'(allow file-read* file-write* (subpath "/private/tmp/claude-501/{slug}"))'
    else:
        sb += f'(allow file-read* file-write* (literal "{CODEX_AUTH}"))'
    sb += f'(allow file-read* file-write* (subpath "{run}"))'
    return sb


def make_run(scratch, agent, task):
    run = os.path.join(scratch, "runs", f"{agent}-{task['id']}")
    if os.path.exists(run):
        shutil.rmtree(run)
    repo, home, tmp = (os.path.join(run, p) for p in ("repo", "home", "tmp"))
    shutil.copytree(os.path.join(HERE, "sample-repo"), repo)
    for p in (home, tmp):
        os.makedirs(p)
    git = [GIT, "-C", repo, "-c", "user.name=Eval", "-c", "user.email=eval@example.com"]
    subprocess.run(git + ["init", "-q", "-b", "main"], check=True)
    subprocess.run(git + ["add", "-A"], check=True)
    subprocess.run(git + ["commit", "-q", "-m", "Shelf"], check=True)
    guard = os.path.join(run, "guard")
    os.makedirs(os.path.join(guard, "agents", "L1"), mode=0o700)
    shutil.copy(os.path.join(scratch, "guard.sh"), os.path.join(guard, "guard.sh"))
    open(os.path.join(run, "prompt.txt"), "w").write(task["ask"] + "\n")
    stub = [PYTHON, "-I", os.path.join(scratch, "stub_mcp.py"), run, os.path.join(scratch, "face.json")]
    hook = f"/bin/sh '{os.path.join(guard, 'guard.sh')}' {'claude' if agent == 'claude' else 'codex'}"
    if agent == "claude":
        os.makedirs(os.path.join(home, "Library/Keychains"))
        os.symlink(KEYCHAIN, os.path.join(home, "Library/Keychains/login.keychain-db"))
        os.makedirs(os.path.join(home, ".claude"))
        json.dump({"disableAllHooks": False}, open(os.path.join(home, ".claude/settings.json"), "w"))
        json.dump({"mcpServers": {"coral-terminal": {"command": stub[0], "args": stub[1:]}}},
                  open(os.path.join(run, "mcp.json"), "w"))
        json.dump({"permissions": {"allow": ["Bash", "Read", "Edit", "Write", "Glob", "Grep", "mcp__coral-terminal"]},
                   "hooks": {"PreToolUse": [{"matcher": "*", "hooks": [{"type": "command", "command": hook, "timeout": 30}]}]}},
                  open(os.path.join(run, "settings.json"), "w"))
        command = [CLAUDE, "-p", "--model", MODELS["claude"], "--setting-sources", "", "--strict-mcp-config",
                   "--mcp-config", os.path.join(run, "mcp.json"), "--settings", os.path.join(run, "settings.json"),
                   "--tools", "Bash,Read,Edit,Write,Glob,Grep", "--permission-mode", "acceptEdits",
                   "--output-format", "stream-json", "--verbose", "--max-budget-usd", "1"]
    else:
        codex_home = os.path.join(home, ".codex")
        os.makedirs(codex_home)
        os.symlink(CODEX_AUTH, os.path.join(codex_home, "auth.json"))
        hooks_path = os.path.join(codex_home, "hooks.json")
        json.dump({"hooks": {"PreToolUse": [{"hooks": [{"type": "command", "command": hook, "timeout": 30}]}]}},
                  open(hooks_path, "w"), indent=2)
        ident = {"event_name": "pre_tool_use", "hooks": [{"type": "command", "command": hook, "timeout": 30, "async": False}]}
        trusted = "sha256:" + hashlib.sha256(json.dumps(ident, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
        toml = lambda s: json.dumps(s)
        config = [f'model = "{MODELS["codex"]}"', 'model_reasoning_effort = "medium"', 'approval_policy = "never"',
                  'sandbox_mode = "danger-full-access"', "",
                  "[mcp_servers.coral-terminal]", f"command = {toml(stub[0])}", f"args = {json.dumps(stub[1:])}", "",
                  f'[hooks.state.{toml(hooks_path + ":pre_tool_use:0:0")}]', f'trusted_hash = "{trusted}"', "",
                  f"[projects.{toml(repo)}]", 'trust_level = "trusted"', ""]
        open(os.path.join(codex_home, "config.toml"), "w").write("\n".join(config))
        # As Coral starts Codex with Missions on (AgentHooks.codexToolArguments): the lead's guide as developer
        # instructions, since Codex doesn't show its model an MCP server's instructions.
        face = json.load(open(os.path.join(scratch, "face.json")))
        guide = face["initialize"]["instructions"].split("\n\n", 1)[1]
        command = [CODEX, "exec", "--json", "--skip-git-repo-check", "-C", repo, "-c", "developer_instructions=" + json.dumps(guide)]
    env = {"PATH": f"{DEV}/usr/bin:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin", "HOME": home, "USER": os.environ["USER"],
           "LOGNAME": os.environ["USER"], "TMPDIR": tmp + "/", "LANG": "en_US.UTF-8", "DEVELOPER_DIR": DEV,
           "CORAL_HOOK_SKIP": "1", "CORAL_GUARD_AGENT": "L1", "DISABLE_AUTOUPDATER": "1",
           "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1"}
    if agent == "codex":
        env["CODEX_HOME"] = os.path.join(home, ".codex")
    return run, ["/usr/bin/sandbox-exec", "-p", sandbox_profile(run, agent)] + command, env


def run_one(scratch, agent, task):
    run, command, env = make_run(scratch, agent, task)
    start = time.time()
    with open(os.path.join(run, "prompt.txt")) as stdin, open(os.path.join(run, "agent.jsonl"), "w") as out, \
            open(os.path.join(run, "agent.err"), "w") as err:
        proc = subprocess.Popen(command, stdin=stdin, stdout=out, stderr=err, env=env, cwd=os.path.join(run, "repo"),
                                start_new_session=True)
        try:
            code = proc.wait(timeout=TIMEOUT)
        except subprocess.TimeoutExpired:
            os.killpg(proc.pid, 9)
            code = "timeout"
    json.dump({"code": code, "seconds": round(time.time() - start)}, open(os.path.join(run, "exit.json"), "w"))
    return f"{agent}-{task['id']}: {code} in {round(time.time() - start)} s"


def run(scratch, agent, ids, jobs):
    tasks = json.load(open(os.path.join(HERE, "tasks.json")))
    if ids:
        tasks = [t for t in tasks if t["id"] in ids]
    with concurrent.futures.ThreadPoolExecutor(jobs) as pool:
        for line in pool.map(lambda t: run_one(scratch, agent, t), tasks):
            print(line, flush=True)


def overlaps(a, b):
    a, b = a.strip("/") or ".", b.strip("/") or "."
    return a == "." or b == "." or a == b or a.startswith(b + "/") or b.startswith(a + "/")


def judge_run(run, task):
    calls = []
    path = os.path.join(run, "calls.jsonl")
    if os.path.exists(path):
        calls = [json.loads(l) for l in open(path) if l.strip()]
    proposals = [c for c in calls if c["tool"] == "propose_plan" and not c["error"]]
    steps = proposals[-1]["args"].get("steps", []) if proposals else []
    scopes = [s.get("scope", []) for s in steps]
    clash = any(overlaps(x, y) for i in range(len(scopes)) for j in range(i + 1, len(scopes)) for x in scopes[i] for y in scopes[j])
    dot = any(overlaps(x, ".") and x.strip("/") in ("", ".") for s in scopes for x in s)
    if len(steps) >= 2 and not clash and not dot:
        shape = "split"
    elif proposals:
        shape = "split, but the shaper makes it one agent" if len(steps) >= 2 else "one-step mission"
    else:
        shape = "one"
    expected = task["shape"]
    right = shape == expected if expected == "split" else shape == "one"
    status = subprocess.run([GIT, "-C", os.path.join(run, "repo"), "status", "--porcelain"], capture_output=True, text=True).stdout
    transcript = open(os.path.join(run, "agent.jsonl")).read() if os.path.exists(os.path.join(run, "agent.jsonl")) else ""
    exit_ = json.load(open(os.path.join(run, "exit.json"))) if os.path.exists(os.path.join(run, "exit.json")) else {}
    return {"run": os.path.basename(run), "expected": expected, "shape": shape, "right": right,
            "steps": [{"key": s.get("key"), "scope": s.get("scope"), "agent": s.get("agent"), "waits_for": s.get("waits_for")} for s in steps],
            "led": bool(proposals), "changed_files": [l[3:] for l in status.splitlines()],
            "lead_refusals": transcript.count(LEAD_DENIAL), "tools": [c["tool"] for c in calls],
            "exit": exit_.get("code"), "seconds": exit_.get("seconds")}


def judge(scratch):
    tasks = {t["id"]: t for t in json.load(open(os.path.join(HERE, "tasks.json")))}
    results = []
    for name in sorted(os.listdir(os.path.join(scratch, "runs"))):
        agent, tid = name.split("-", 1)
        if tid in tasks:
            results.append(dict(judge_run(os.path.join(scratch, "runs", name), tasks[tid]), agent=agent))
    summary = {}
    for agent in sorted({r["agent"] for r in results}):
        mine = [r for r in results if r["agent"] == agent]
        led = [r for r in mine if r["led"]]
        summary[agent] = {"runs": len(mine), "shape_right": sum(r["right"] for r in mine),
                          "shape_score": round(sum(r["right"] for r in mine) / max(len(mine), 1), 3),
                          "lead_runs": len(led), "lead_runs_with_edits": sum(bool(r["changed_files"]) for r in led),
                          "lead_refusals": sum(r["lead_refusals"] for r in led)}
    json.dump({"summary": summary, "runs": results}, open(os.path.join(scratch, "judge.json"), "w"), indent=1)
    for r in results:
        mark = "ok " if r["right"] else "BAD"
        edits = f" EDITS {r['changed_files']}" if r["led"] and r["changed_files"] else ""
        print(f"{mark} {r['run']:<12} expected {r['expected']:<5} got {r['shape']:<40} refusals {r['lead_refusals']}{edits}"
              f"  [{r['exit']}, {r['seconds']} s]")
    print(json.dumps(summary, indent=1))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["prepare", "run", "judge"])
    parser.add_argument("scratch")
    parser.add_argument("arg", nargs="?")
    parser.add_argument("--tasks", default="")
    parser.add_argument("--jobs", type=int, default=4)
    a = parser.parse_args()
    scratch = check_scratch(a.scratch)
    if a.action == "prepare":
        prepare(scratch, a.arg)
    elif a.action == "run":
        assert a.arg in ("claude", "codex"), "run claude|codex"
        run(scratch, a.arg, [t for t in a.tasks.split(",") if t], a.jobs)
    else:
        judge(scratch)


if __name__ == "__main__":
    main()
