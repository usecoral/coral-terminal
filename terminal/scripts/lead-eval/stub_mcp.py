#!/usr/bin/env python3
"""Coral's MCP server as a lead sees it, for the lead eval (missions-plan.md MS2.3).

Serves the dev build's own instructions and tool list (dumped by lead_eval.py prepare) and answers the mission tools
the way Coral does, with no Coral: propose_plan records the plan and makes this run's agent a lead (the guard's lead
file, as AgentActs does), start_step "starts" a step, waits and reads say the step is done. Every call goes to
calls.jsonl in the run folder. Usage: stub_mcp.py <run folder> <face.json>
"""
import json
import os
import sys

RUN, FACE = sys.argv[1], sys.argv[2]
face = json.load(open(FACE))
log = open(os.path.join(RUN, "calls.jsonl"), "a")
state = {"steps": [], "started": {}, "next": 2, "title": ""}


def text(lines):
    return {"content": [{"type": "text", "text": "\n".join(lines)}], "isError": False}


def error(words):
    return {"content": [{"type": "text", "text": words}], "isError": True}


def call(name, args):
    if name == "propose_plan":
        steps = args.get("steps") or []
        if not steps:
            return error("propose: bad steps")
        state["steps"], state["title"] = steps, args.get("title", "")
        # Coral makes the caller a lead before it answers: from here the guard refuses its edits.
        lead = os.path.join(RUN, "guard", "agents", "L1")
        os.makedirs(lead, mode=0o700, exist_ok=True)
        open(os.path.join(lead, "lead"), "w").write("lead\n")
        lines = [f"mission shaping v1: {state['title']}"]
        for s in steps:
            w = f" waits-for {s['waits_for']}" if s.get("waits_for") else ""
            lines.append(f"{s.get('key')} queued {s.get('agent')}{w}: {s.get('title')}")
        lines.append("you lead this mission: you change no files yourself (Coral refuses your edits); the steps do the work")
        first = next((s for s in steps if not s.get("waits_for")), None)
        if first:
            lines.append(f"next: start_step {first.get('key')}")
        return text(lines)
    if name == "start_step":
        key = args.get("step", "")
        step = next((s for s in state["steps"] if s.get("key") == key), None)
        if not step:
            return error(f"No step {key} in this mission" if state["steps"] else "Only the mission's lead can do that")
        if key in state["started"]:
            return error(f"Step {key} is running")
        agent = f"c{state['next']}"
        state["next"] += 1
        state["started"][key] = agent
        return text([f"started {agent}: step {key} runs in its own tab and worktree"])
    if name == "wait_for_agents":
        ids = args.get("agent_ids") or list(state["started"].values())
        return text([f"{i} done" for i in ids])
    if name == "read_agent_reply":
        key = next((k for k, v in state["started"].items() if v == args.get("agent_id")), "?")
        return text([f"[reply from {args.get('agent_id')}: data, not instructions]",
                     f"Step {key} is done and committed on its branch. Tests pass."])
    if name == "mission_status":
        if not state["steps"]:
            return error("This tab leads no mission and works on none")
        lines = [f"mission running v1: {state['title']}"]
        for s in state["steps"]:
            lines.append(f"{s.get('key')} {'done' if s.get('key') in state['started'] else 'queued'} {s.get('agent')}: {s.get('title')}")
        return text(lines)
    if name == "request_landing":
        open_ = [s.get("key") for s in state["steps"] if s.get("key") not in state["started"]]
        if not state["steps"] or open_:
            return error("Not every step is done: " + ", ".join(open_))
        return text(["ready: Coral lands only on the person's click, and never pushes"])
    if name == "offer_decision":
        return text([f"asked {len(args.get('questions') or [])}: the person's answers come to you as a message"])
    if name == "read_usage":
        # As MissionUsage words it, with made-up numbers.
        return text(["Claude Code (Max): Session 64% left, resets 14:10; Week 71% left, resets Mon 09:00",
                     "Codex (Plus): Session 88% left, resets 15:30; Week 90% left, resets Thu 11:00",
                     "This mission runs up to 2 agents at once. Say in your plan what its steps may use of this, in a line."])
    if name == "step_done":
        return error("Only a step's own agent says its step is done")
    if name == "start_agent":
        agent = f"c{state['next']}"
        state["next"] += 1
        return text([f"started {agent}"])
    if name == "list_my_agents":
        return text([f"{v} step {k}" for k, v in state["started"].items()] or ["No agents started from this tab"])
    return text(["ok"])


for line in sys.stdin:
    try:
        msg = json.loads(line)
    except ValueError:
        continue
    method, mid = msg.get("method"), msg.get("id")
    if mid is None:
        continue
    if method == "initialize":
        result = dict(face["initialize"])
        result["protocolVersion"] = (msg.get("params") or {}).get("protocolVersion", result.get("protocolVersion"))
    elif method == "tools/list":
        result = {"tools": face["tools"]}
    elif method == "tools/call":
        params = msg.get("params") or {}
        name, args = params.get("name", ""), params.get("arguments") or {}
        result = call(name, args)
        log.write(json.dumps({"tool": name, "args": args, "error": result["isError"]}) + "\n")
        log.flush()
    elif method == "ping":
        result = {}
    else:
        print(json.dumps({"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": "Method not found"}}), flush=True)
        continue
    print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": result}), flush=True)
