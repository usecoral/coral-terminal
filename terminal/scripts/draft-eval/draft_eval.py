#!/usr/bin/env python3
"""Do agents mark the emails and messages they write, so Chat can show them as copy cards (`FaceDraft.guide`)?

    draft_eval.py prepare SCRATCH CORAL_TERMINAL
    draft_eval.py run SCRATCH claude|codex|pi [--model M] [--runs 1] [--jobs 3] [--tasks m01,n02]
    draft_eval.py judge SCRATCH

15 asks as a person types them: 10 that write an email or message, 5 that must not get a card. Uses the lead eval's
sample app and kernel sandbox (../lead-eval: a temp HOME, the home folders unreadable, no screen capture), tools
that only read (Codex keeps its shell, held by the sandbox), and the words a released Coral Terminal gives each agent. It spends the person's own usage: ask first.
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
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "lead-eval"))
import lead_eval as lead  # noqa: E402

# Words of the rule that tell it from the other parts of the instructions.
CARD = "Coral shows it as a card"
PI = "/opt/homebrew/lib/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js"
PI_AUTH = os.path.join(lead.REAL_HOME, ".pi/agent/auth.json")


def prepare(scratch, face_binary):
    """The words and tools of a built or installed coral-terminal; the card rule is always this source tree's."""
    os.makedirs(scratch, exist_ok=True)
    ask = [{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}},
           {"jsonrpc": "2.0", "id": 2, "method": "tools/list"}]
    out = subprocess.run([face_binary, "mcp"], input="".join(json.dumps(r) + "\n" for r in ask), text=True,
                         capture_output=True, timeout=20, env=dict(os.environ, CORAL_HOOK_SKIP="1")).stdout
    replies = {m["id"]: m["result"] for m in map(json.loads, out.splitlines()) if "result" in m}
    source = open(os.path.join(lead.TERMINAL, "TerminalKit/Sources/TerminalKit/FaceDraft.swift")).read()
    rule = "".join(json.loads(s) for s in re.findall(r'"(?:[^"\\]|\\.)*"', source.split("static let guide =")[1]))
    words = [w for w in replies[1]["instructions"].split("\n\n") if CARD not in w]
    replies[1]["instructions"] = "\n\n".join(words[:1] + [rule] + words[1:])
    json.dump({"initialize": replies[1], "tools": replies[2]["tools"]}, open(os.path.join(scratch, "face.json"), "w"), indent=1)
    guard = open(os.path.join(lead.TERMINAL, "CoralTerminal/UI/Permissions/AgentGuard.swift")).read()
    script = re.search(r'static let script = #"""\n(.*?)\n"""#', guard, re.S).group(1) + "\n"
    open(os.path.join(scratch, "guard.sh"), "w").write(script)
    shutil.copy(os.path.join(lead.HERE, "stub_mcp.py"), scratch)
    print(rule)


def guides(scratch):
    """(the MCP server's instructions without the lead's guide, the card rule alone), as Release builds have them."""
    words = json.load(open(os.path.join(scratch, "face.json")))["initialize"]["instructions"].split("\n\n")
    rule = next(i for i, w in enumerate(words) if CARD in w)
    preview = next(i for i, w in enumerate(words) if "preview_" in w)
    return "\n\n".join(words[:preview + 1]), words[rule]


def command(scratch, run, agent, model, args, env):
    """The lead eval's command and sandbox, with a released Coral's words."""
    full, rule = guides(scratch)
    face = json.load(open(os.path.join(scratch, "face.json")))
    face["initialize"]["instructions"] = full
    face["tools"] = [t for t in face["tools"] if t["name"].endswith("agent") or "agent" in t["name"] or t["name"].startswith("preview_")]
    own = os.path.join(run, "face.json")
    json.dump(face, open(own, "w"))
    if agent == "claude":
        mcp = os.path.join(run, "mcp.json")
        config = json.load(open(mcp))
        config["mcpServers"]["coral-terminal"]["args"][-1] = own
        json.dump(config, open(mcp, "w"))
        args[args.index("--tools") + 1] = "Read,Glob,Grep"
        if model:
            args[args.index("--model") + 1] = model
        return args
    if agent == "codex":
        # As the guard's SessionStart answer (`guard.sh codex brief`): it adds to the person's own instructions, where
        # `-c developer_instructions` would replace them.
        del args[-2:]
        answer = os.path.join(run, "brief.json")
        json.dump({"hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": rule}}, open(answer, "w"))
        hook = {"type": "command", "command": f"/bin/cat '{answer}'", "timeout": 10}
        hooks = os.path.join(env["CODEX_HOME"], "hooks.json")
        json.dump({"hooks": {"SessionStart": [{"hooks": [hook]}]}}, open(hooks, "w"))
        ident = json.dumps({"event_name": "session_start", "hooks": [dict(hook, **{"async": False})]}, sort_keys=True,
                           separators=(",", ":"))
        with open(os.path.join(env["CODEX_HOME"], "config.toml"), "a") as config:
            config.write(f'[hooks.state.{json.dumps(hooks + ":session_start:0:0")}]\n'
                         f'trusted_hash = "sha256:{hashlib.sha256(ident.encode()).hexdigest()}"\n')
        path = os.path.join(env["CODEX_HOME"], "config.toml")
        text = open(path).read().replace(os.path.join(scratch, "face.json"), own)
        if model:
            text = re.sub(r'^model = .*$', f'model = "{model}"', text, count=1, flags=re.M)
        open(path, "w").write(text)
        return args
    folder = os.path.join(env["HOME"], ".pi/agent")
    os.makedirs(folder)
    os.symlink(PI_AUTH, os.path.join(folder, "auth.json"))
    # The lead eval's profile for Codex, with pi's sign-in in place of Codex's.
    profile = lead.sandbox_profile(run, "codex").replace(lead.CODEX_AUTH, PI_AUTH).replace(
        os.path.dirname(lead.CODEX_AUTH), os.path.dirname(PI_AUTH))
    profile += f'(allow file-read-metadata (literal "{os.path.dirname(os.path.dirname(PI_AUTH))}"))'
    # pi renews its sign-in in place, under a lock beside the real file.
    profile += f'(allow file-read* file-write* (subpath "{PI_AUTH}.lock"))'
    return ["/usr/bin/sandbox-exec", "-p", profile, "/opt/homebrew/bin/node", PI, "--mode", "json", "-p", "--no-session",
            "--no-extensions", "--no-skills", "--tools", "read,grep,find,ls", "--append-system-prompt", full,
            "--model", model or "anthropic/claude-haiku-4-5"]


def run_all(scratch, agent, model, runs, jobs, ids):
    tasks = [t for t in json.load(open(os.path.join(HERE, "tasks.json"))) if not ids or t["id"] in ids]
    tag = agent + (f"_{re.sub('[^A-Za-z0-9.]', '_', model)}" if model else "")

    def one(task):
        # A scratch folder of its own for each run; only the transcript is kept, in SCRATCH/runs.
        home, kept = os.path.join(scratch, "work", f"{tag}-{task['id']}"), os.path.join(scratch, "runs", f"{tag}-{task['id']}")
        for folder in (home, kept):
            shutil.rmtree(folder, ignore_errors=True)
            os.makedirs(folder)
        for name in ("face.json", "guard.sh", "stub_mcp.py"):
            shutil.copy(os.path.join(scratch, name), home)
        # The lead eval knows two agents: pi borrows Codex's folders.
        run, args, env = lead.make_run(home, "claude" if agent == "claude" else "codex", task)
        args = command(home, run, agent, model, args, env)
        line = start(run, args, env, f"{tag}-{task['id']}")
        for name in ("agent.jsonl", "agent.err", "exit.json", "prompt.txt"):
            shutil.copy(os.path.join(run, name), kept)
        shutil.rmtree(home, ignore_errors=True)
        return line

    with concurrent.futures.ThreadPoolExecutor(jobs) as pool:
        for line in pool.map(one, [dict(t, id=f"{t['id']}.{n}") for t in tasks for n in range(1, runs + 1)]):
            print(line, flush=True)


def start(run, args, env, name):
    began = time.time()
    with open(os.path.join(run, "prompt.txt")) as stdin, open(os.path.join(run, "agent.jsonl"), "w") as out, \
            open(os.path.join(run, "agent.err"), "w") as err:
        proc = subprocess.Popen(args, stdin=stdin, stdout=out, stderr=err, env=env, cwd=os.path.join(run, "repo"),
                                start_new_session=True)
        try:
            code = proc.wait(timeout=300)
        except subprocess.TimeoutExpired:
            os.killpg(proc.pid, 9)
            code = "timeout"
    json.dump({"code": code}, open(os.path.join(run, "exit.json"), "w"))
    return f"{name}: {code} in {round(time.time() - began)} s"


def reply(path):
    """The agent's words to the person, in order."""
    said = []
    for line in open(path):
        try:
            e = json.loads(line)
        except ValueError:
            continue
        if e.get("type") == "assistant":
            said += [b["text"] for b in e["message"]["content"] if b.get("type") == "text"]
        elif e.get("type") == "item.completed" and e["item"].get("type") == "agent_message":
            said.append(e["item"]["text"])
        elif e.get("type") == "message_end" and e["message"].get("role") == "assistant":
            said += [b["text"] for b in e["message"]["content"] if b.get("type") == "text"]
    return "\n\n".join(said)


def judge(scratch):
    tasks = {t["id"]: t for t in json.load(open(os.path.join(HERE, "tasks.json")))}
    rows = {}
    for name in sorted(os.listdir(os.path.join(scratch, "runs"))):
        tag, tid = name.rsplit("-", 1)
        want = tasks[tid.split(".")[0]]["kind"]
        words = reply(os.path.join(scratch, "runs", name, "agent.jsonl"))
        cards = re.findall(r"^(`{3,})(email|message)[^\n]*\n(.*?)^\1`*\s*$", words, re.S | re.M)
        kinds = [c[1] for c in cards]
        notes = []
        if not words:
            verdict = "no reply"
        elif want is None:
            verdict = "right" if not cards else "wrong card"
        elif not cards:
            verdict = "no card"
        else:
            verdict = "right"
            if want not in kinds:
                notes.append("kind " + ",".join(kinds))
            for _, kind, body in cards:
                if kind == "email" and not re.search(r"^Subject:", body, re.M):
                    notes.append("no Subject")
                if re.search(r"\*\*|^#+ |\]\(", body, re.M):
                    notes.append("Markdown inside")
        rows.setdefault(tag, []).append((tid, verdict, notes))
    for tag, all_ in rows.items():
        asks = [r for r in all_ if tasks[r[0].split(".")[0]]["kind"]]
        others = [r for r in all_ if not tasks[r[0].split(".")[0]]["kind"]]
        print(f"{tag}: {sum(r[1] == 'right' for r in asks)}/{len(asks)} marked, "
              f"{sum(r[1] == 'wrong card' for r in others)}/{len(others)} cards where none belongs")
        for r in all_:
            if r[1] != "right" or r[2]:
                print("   ", r[0], r[1], "; ".join(r[2]))


def main():
    p = argparse.ArgumentParser()
    p.add_argument("act", choices=["prepare", "run", "judge"])
    p.add_argument("scratch")
    p.add_argument("what", nargs="?")
    p.add_argument("--model")
    p.add_argument("--runs", type=int, default=1)
    p.add_argument("--jobs", type=int, default=3)
    p.add_argument("--tasks", default="")
    a = p.parse_args()
    scratch = lead.check_scratch(a.scratch)
    if a.act == "prepare":
        prepare(scratch, a.what)
    elif a.act == "run":
        run_all(scratch, a.what, a.model, a.runs, a.jobs, [t for t in a.tasks.split(",") if t])
    else:
        judge(scratch)


if __name__ == "__main__":
    main()
