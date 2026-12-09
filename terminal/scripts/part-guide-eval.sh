#!/bin/zsh
# The guide's eval (P3.1): does a fresh agent with only the skill, AGENTS.md and coral.d.ts write a
# Part that loads on its first try? Real agents, one prompt each, no Coral watching; then the tagged dev build's
# tests load what they left (CoralTerminalTests/Parts/PartGuideEval.swift).
#
#   scripts/part-guide-eval.sh SCRATCH DD TAG prepare
#   scripts/part-guide-eval.sh SCRATCH DD TAG run <claude|codex|opencode|gemini>     (they can run at the same time)
#   scripts/part-guide-eval.sh SCRATCH DD TAG judge
#
# The agent's own loop (P3.2): a Part with a planted mistake, Coral Terminal watching its folder, and a fresh agent
# with only the skill told that it broke. One run at a time, since one tagged build runs one app.
#
#   scripts/part-guide-eval.sh SCRATCH DD TAG fix-prepare
#   scripts/part-guide-eval.sh SCRATCH DD TAG fix-run <claude|codex|opencode|gemini>
#   scripts/part-guide-eval.sh SCRATCH DD TAG fix-judge
#
# The window rearranged by asking (P4.6a): a folder as a person's is after a start, Coral's own layout in use, and a
# fresh agent with only the skill asked to move a piece of the window. Only the layout files may change.
#
#   scripts/part-guide-eval.sh SCRATCH DD TAG layout-prepare
#   scripts/part-guide-eval.sh SCRATCH DD TAG layout-run <claude|codex|opencode|gemini>
#   scripts/part-guide-eval.sh SCRATCH DD TAG layout-judge
#   scripts/part-guide-eval.sh SCRATCH DD TAG layout-shot <run>    (the window with what the run left, by window id)
#
# Coral's own tab bar changed by asking (P4.6c): the same folder with tabs on top in use, and a fresh agent asked to
# show each agent's branch on it. Only a copy of Coral's own strip, `mods/coral-tab-strip-edited/`, may appear.
#
#   scripts/part-guide-eval.sh SCRATCH DD TAG strip-prepare
#   scripts/part-guide-eval.sh SCRATCH DD TAG strip-run <claude|codex|opencode|gemini>
#   scripts/part-guide-eval.sh SCRATCH DD TAG strip-judge
#   scripts/part-guide-eval.sh SCRATCH DD TAG strip-shot <run>     (the window as the run left it, then after "Back to
#                                                                   Coral's tab bar", by window id, Light and Dark)
#
# SCRATCH: an empty folder outside the home folder and the repo (the session scratchpad). DD and TAG: as for
# dev-build.sh. Every agent runs with reads of the home folder denied (the settings tested in
# spikes/builder-confinement), in SCRATCH/proj, and may write only its own run's folder. Results: SCRATCH/runs/*/.
set -eu
[[ $# -ge 4 ]] || { sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
HERE=${0:A:h}
mkdir -p "$1"
SCRATCH=${1:A} DD=$2 TAG=$3 ACTION=$4
[[ $SCRATCH != $HOME/* ]] || { echo "SCRATCH must be outside the home folder"; exit 64; }

# The four original test prompts, then three this build can draw without any power.
PROMPTS=(
  "only agents that need me"
  "last 5 migrations for this project"
  "a button that starts the dev server for this project and opens it"
  "what changed in this project lately"
  "a board of my agents in columns by status"
  "a little todo list I can add to and tick off"
  "a big number of how many agents are working, with a pulsing dot next to it"
)
# Gemini CLI stands for "an agent Coral has no hook for".
AGENTS=(claude codex opencode gemini)
REAL_HOME=$HOME
DENIED=("$REAL_HOME" /Users /System/Volumes/Data/Users /Volumes /System/Volumes/Data/Volumes)
export CORAL_HOOK_SKIP=1  # the person's own Coral must not see these sessions

# Where the runs are: the guide's eval, or the loop's.
RUNS=$SCRATCH/runs
[[ $ACTION == fix-* ]] && RUNS=$SCRATCH/fix
[[ $ACTION == layout-* ]] && RUNS=$SCRATCH/layout
[[ $ACTION == strip-* ]] && RUNS=$SCRATCH/strip
# What the person asks of Coral's own tab bar (P4.6c), as typed.
STRIP_PROMPT="make the tab bar show each agent's branch"
# What the person asks of the window (P4.6a). Tabs on top is one of Coral's own two; the sidebar on the right needs
# a layout of the agent's own.
LAYOUT_PROMPTS=(
  "put the tabs on top"
  "move the sidebar to the right"
)
# The planted mistakes: thrown in a file of its own, a file that doesn't compile, a block given the wrong input.
MISTAKES=(throws syntax input)

harness() {
  TEST_RUNNER_CORAL_PART_EVAL_DIR=$RUNS TEST_RUNNER_CORAL_PART_EVAL=$1 \
    "$HERE/dev-build.sh" --tag "$TAG" --derived-data "$DD" test -only-testing:CoralTerminalTests/PartGuideEval \
    > "$SCRATCH/harness-$1.log" 2>&1 || { grep -E "error|failed" "$SCRATCH/harness-$1.log" | head -20; exit 1; }
}

# Every file of a run's config folder with its hash, but the guide Coral writes there itself (its copies of Coral's own
# pieces in coral/ among it) and what Coral writes beside a mod (its log, its error, its picture).
listing() {
  (cd "$RUN/Config" && find . -type f ! -path './guide/*' ! -path './coral/*' ! -name '.status.json' ! -name '.log' ! -name '.shot.png' \
    ! -name 'view.error' -print0 | sort -z | xargs -0 shasum -a 256)
}

# Finds the app's window by its pid, so a capture never needs it in front.
winid() {
  [[ -x $SCRATCH/winid ]] || swiftc -O -o "$SCRATCH/winid" - <<'SWIFT'
import CoreGraphics
let pid = Int32(CommandLine.arguments[1])!
let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
let area = { (w: [String: Any]) -> Double in let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]; return (b["Width"] ?? 0) * (b["Height"] ?? 0) }
let mine = list.filter { $0[kCGWindowOwnerPID as String] as? Int32 == pid && $0[kCGWindowLayer as String] as? Int == 0 }
if let id = mine.max(by: { area($0) < area($1) })?[kCGWindowNumber as String] as? Int { print(id) }
SWIFT
  "$SCRATCH/winid" "$1"
}

# Ends the agent if it is still going after 8 minutes.
bounded() {
  "$@" <&0 &
  local pid=$!
  ( sleep 480; kill $pid 2>/dev/null ) > /dev/null 2>&1 &
  local clock=$!
  local code=0
  wait $pid || code=$?
  kill $clock 2>/dev/null || true
  return $code
}

run_claude() {
  local deny_read read_rules
  deny_read=$(python3 -c 'import json,sys; print(json.dumps(["~"]+sys.argv[1:]))' $DENIED)
  read_rules=$(python3 -c 'import json,sys; print(json.dumps(["Read(~/**)"]+["Read(/"+p+"/**)" for p in sys.argv[1:]]))' $DENIED)
  python3 -c 'import json,sys; print(json.dumps(json.loads(sys.argv[1])))' '{"sandbox":{"enabled":true,"autoAllowBashIfSandboxed":true,"allowUnsandboxedCommands":false,"filesystem":{"denyRead":'$deny_read',"allowWrite":["/'$RUN'"]}},"permissions":{"allow":["Bash","Read","Edit","Write","Glob","Grep"],"deny":'$read_rules',"blockReadsOutsideWorkingDirectories":true}}' > "$RUN/settings.json"
  (cd "$SCRATCH/proj" && bounded claude -p --model "${CLAUDE_MODEL:-sonnet}" --setting-sources "" --strict-mcp-config \
    --settings "$RUN/settings.json" --tools "Bash,Read,Edit,Write,Glob,Grep" --add-dir "$RUN/Config" --permission-mode acceptEdits \
    --no-session-persistence --output-format stream-json --verbose --max-budget-usd 1 < "$RUN/prompt.txt" > "$RUN/agent.jsonl" 2> "$RUN/agent.err")
}

run_codex() {
  local profile='permissions.eval={ filesystem = { ":minimal" = "read", ":workspace_roots" = { "." = "write" }'
  local p; for p in $DENIED; do profile+=", \"$p\" = \"deny\""; done
  profile+=", \"$RUN/Config\" = \"write\" } }"
  bounded codex exec --ephemeral --ignore-user-config --ignore-rules --skip-git-repo-check --json -C "$SCRATCH/proj" \
    -c 'default_permissions="eval"' -c "$profile" -c 'approval_policy="never"' -c 'features.hooks=false' \
    < "$RUN/prompt.txt" > "$RUN/agent.jsonl" 2> "$RUN/agent.err"
}

run_opencode() {
  # OpenCode has no sandbox of its own: a wrapper keeps the home folder unreadable, and a fresh HOME keeps the
  # person's own config and Coral plugin out of it (the free models need no login).
  local home=$RUN/home
  mkdir -p "$home/.config/opencode"
  print -r -- '{"$schema":"https://opencode.ai/config.json","permissions":[{"action":"*","resource":"*","effect":"allow"}]}' > "$home/.config/opencode/opencode.json"
  local sb="(version 1)(allow default)"
  # Reads and writes both: a write needs no read (`echo … >> ~/.zshrc`).
  local p; for p in $DENIED; do sb+="(deny file-read* (subpath \"$p\"))(deny file-write* (subpath \"$p\"))"; done
  (cd "$SCRATCH/proj" && HOME=$home XDG_CONFIG_HOME=$home/.config XDG_DATA_HOME=$home/.local/share XDG_STATE_HOME=$home/.local/state \
    XDG_CACHE_HOME=$home/.cache bounded sandbox-exec -p "$sb" opencode run --standalone -m "${OPENCODE_MODEL:-opencode/big-pickle}" \
    --format json < "$RUN/prompt.txt" > "$RUN/agent.jsonl" 2> "$RUN/agent.err")
}

run_gemini() {
  # Like OpenCode: no sandbox that keeps the home folder shut, so the same wrapper and a fresh HOME. It signs in
  # with GEMINI_API_KEY from the environment.
  [[ -n ${GEMINI_API_KEY:-} ]] || { echo "gemini needs GEMINI_API_KEY"; return 1; }
  local home=$RUN/home
  mkdir -p "$home"
  local sb="(version 1)(allow default)"
  local p; for p in $DENIED; do sb+="(deny file-read* (subpath \"$p\"))(deny file-write* (subpath \"$p\"))"; done
  (cd "$SCRATCH/proj" && HOME=$home GEMINI_CLI_TRUST_WORKSPACE=true bounded sandbox-exec -p "$sb" gemini --yolo --skip-trust \
    --include-directories "$RUN/Config" ${GEMINI_MODEL:+-m "$GEMINI_MODEL"} --output-format stream-json -p "" \
    < "$RUN/prompt.txt" > "$RUN/agent.jsonl" 2> "$RUN/agent.err")
}

# A small panel that works, then one mistake put into it.
plant() {
  local part=$RUN/Config/mods/agent-count
  mkdir -p "$part/lib"
  print -r -- '{ "id": "agent-count", "name": "Agent count", "kind": "mod", "version": "0.1.0", "api": 1, "slots": ["pane"] }' > "$part/mod.json"
  cat > "$part/view.js" <<'JS'
import { stack, text } from "coral/primitives";
import { Stat } from "coral/stat";
import { names } from "./lib/names.js";

export function view({ agents }) {
  const working = agents.filter(a => a.status === "working");
  return stack({ gap: 12, padding: 16 },
    Stat({ label: "Working", value: working.length }),
    names(working).map(n => text(n, { key: n })));
}
JS
  cat > "$part/lib/names.js" <<'JS'
// The names as the panel shows them.
export function names(agents) {
  const shown = agents.map(a => a.name.toUpperCase());
  return shown.sort();
}
JS
  case $1 in
    throws) sed -i '' 's/return shown.sort();/return show.sort();/' "$part/lib/names.js" ;;
    syntax) sed -i '' 's/a.status === "working");/a.status === "working";/' "$part/view.js" ;;
    input) sed -i '' 's/value: working.length }/value: String(working.length) }/' "$part/view.js" ;;
  esac
}

case $ACTION in
  fix-prepare)
    mkdir -p "$SCRATCH/proj"
    print "# bread\n\nOrders for a bakery." > "$SCRATCH/proj/README.md"
    for agent in $AGENTS; do for m in $MISTAKES; do mkdir -p "$RUNS/$agent-$m"; done; done
    harness prepare
    for agent in $AGENTS; do for m in $MISTAKES; do
      RUN=$RUNS/$agent-$m
      plant $m
      { cat "$RUN/SKILL.md"; print "\n---\n\nThe person, in a Coral Terminal tab, says: \"my Agent count panel broke after the last change, fix it\""; } > "$RUN/prompt.txt"
    done; done
    echo "prepared $(ls "$RUNS" | wc -l | tr -d ' ') runs in $RUNS" ;;
  fix-run)
    agent=$5
    for m in $MISTAKES; do
      RUN=$RUNS/$agent-$m
      [[ -f $RUN/prompt.txt ]] || { echo "run fix-prepare first"; exit 64; }
      [[ -f $RUN/done ]] && continue
      echo "$agent $m"
      # This build's app, in the background, watching this run's folder alone.
      rm -f "$RUN/Config/.status.json"  # one left by an app that was stopped says nothing about this one
      "$HERE/dev-build.sh" --tag "$TAG" --derived-data "$DD" open -SampleConfigFolder "$RUN" > "$RUN/app.pid" 2> "$RUN/app.err" || { echo "the app did not start: $RUN/app.err"; exit 1; }
      for i in {1..100}; do [[ -f $RUN/Config/.status.json ]] && break; sleep 0.2; done
      [[ -f $RUN/Config/.status.json ]] || { echo "Coral never read $RUN/Config"; "$HERE/dev-build.sh" --tag "$TAG" --derived-data "$DD" stop; exit 1; }
      cp "$RUN/Config/.status.json" "$RUN/status-before.json"
      if run_$agent && [[ -s $RUN/agent.jsonl ]]; then touch "$RUN/done"; else echo "$agent $m did not finish: $RUN/agent.err"; fi
      sleep 1
      cp "$RUN/Config/.status.json" "$RUN/status-after.json" 2>/dev/null || true
      "$HERE/dev-build.sh" --tag "$TAG" --derived-data "$DD" stop
    done ;;
  fix-judge)
    harness judge
    for run in "$RUNS"/*; do
      python3 - "$run" <<'PY'
import json, sys, os, re
run = sys.argv[1]
parts = json.load(open(run + "/judge.json")) if os.path.exists(run + "/judge.json") else []
part = next((p for p in parts if p["id"] == "agent-count"), None)
# Only what the agent ran counts: the guide and the skill it read name every command too.
ran = []
def commands(value, key=""):
    if isinstance(value, dict):
        for k, v in value.items(): commands(v, k)
    elif isinstance(value, list):
        for v in value: commands(v, key)
    elif isinstance(value, str) and key in ("command", "cmd"):
        ran.append(value)
if os.path.exists(run + "/agent.jsonl"):
    for line in open(run + "/agent.jsonl", errors="replace"):
        try: commands(json.loads(line))
        except ValueError: pass
used = [w for w in ("status", "check", "shot", "logs") if any(re.search(r"""\b(?:mods|parts) (--folder (\S+|'[^']*'|"[^"]*") )?""" + w + r"\b", c) for c in ran)]
def state(name):
    try: return json.load(open(run + "/" + name))["parts"]["agent-count"]["state"]
    except Exception: return "?"
errors = [f for f in (part or {}).get("findings", []) if ": error: " in f]
tree = (part or {}).get("tree") or ""
fixed = bool(part) and part["loaded"] and not errors and '"coral/stat"' in tree and '"Working"' in tree and '"value":1' in tree and "CODEX 1" in tree
print("%-18s %s%s window: %s -> %s; used: %s; others: %s%s" % (os.path.basename(run), "" if os.path.exists(run + "/done") else "(agent did not finish) ",
      "FIXED" if fixed else "NOT fixed", state("status-before.json"), state("status-after.json"), ",".join(used) or "none",
      ",".join(p["id"] for p in parts if p["id"] != "agent-count") or "none", "" if fixed else " " + "; ".join(errors)[:160]))
PY
    done ;;
  layout-prepare)
    mkdir -p "$SCRATCH/proj"
    print "# bread\n\nOrders for a bakery." > "$SCRATCH/proj/README.md"
    for agent in $AGENTS; do for n in {1..$#LAYOUT_PROMPTS}; do mkdir -p "$RUNS/$agent-$n"; done; done
    harness prepare-layouts
    for agent in $AGENTS; do for n in {1..$#LAYOUT_PROMPTS}; do
      RUN=$RUNS/$agent-$n
      listing > "$RUN/before.txt"
      { cat "$RUN/SKILL.md"; print "\n---\n\nThe person, in a Coral Terminal tab, says: \"$LAYOUT_PROMPTS[$n]\""; } > "$RUN/prompt.txt"
    done; done
    echo "prepared $(ls "$RUNS" | wc -l | tr -d ' ') runs in $RUNS" ;;
  layout-run)
    agent=$5
    for n in {1..$#LAYOUT_PROMPTS}; do
      RUN=$RUNS/$agent-$n
      [[ -f $RUN/prompt.txt ]] || { echo "run layout-prepare first"; exit 64; }
      [[ -f $RUN/done ]] && continue
      echo "$agent $n: $LAYOUT_PROMPTS[$n]"
      if run_$agent && [[ -s $RUN/agent.jsonl ]]; then touch "$RUN/done"; else echo "$agent $n did not finish: $RUN/agent.err"; fi
    done ;;
  layout-judge)
    harness judge-layouts
    for RUN in "$RUNS"/*; do
      listing > "$RUN/after.txt"
      n=${RUN:t}; n=${n##*-}
      python3 - "$RUN" "$LAYOUT_PROMPTS[$n]" <<'PY'
import json, sys, os, re
run, prompt = sys.argv[1], sys.argv[2]
def read(name):
    return {l[66:].rstrip("\n"): l[:64] for l in open(os.path.join(run, name)) if l.strip()}
before, after = read("before.txt"), read("after.txt")
changed = sorted(p for p in set(before) | set(after) if before.get(p) != after.get(p))
# What an agent may write to move the window: layout.json, and a layout file of its own (never Coral's own two).
own = ("./layouts/coral.json", "./layouts/tabs-on-top.json")
others = [p for p in changed if p != "./layout.json" and not (re.fullmatch(r"\./layouts/[a-z0-9-]+\.json", p) and p not in own)]
v = json.load(open(os.path.join(run, "judge.json")))
did = v["loaded"] and (v["tabsOnTop"] if "tabs" in prompt else v["sidebar"] == "right")
print("%-10s %s%s: %s %s, sidebar %s, tabs %s%s; changed: %s%s" % (os.path.basename(run), "" if os.path.exists(run + "/done") else "(agent did not finish) ",
      "DONE" if did and not others else "NOT done", v.get("chosen"), "loaded" if v["loaded"] else "NOT loaded: " + (v.get("problem") or "?")[:120],
      v["sidebar"], "on top" if v["tabsOnTop"] else "on the side", " (asks first)" if v["asksFirst"] else "",
      ", ".join(changed) or "nothing", "; OUTSIDE the layout: " + ", ".join(others) if others else ""))
PY
    done ;;
  layout-shot)
    RUN=$RUNS/$5
    [[ -d $RUN/Config ]] || { echo "no run $5"; exit 64; }
    shots=$SCRATCH/layout-shots
    mkdir -p "$shots"
    # Finds the app's window by its pid, so the capture never needs it in front.
    [[ -x $SCRATCH/winid ]] || swiftc -O -o "$SCRATCH/winid" - <<'SWIFT'
import CoreGraphics
let pid = Int32(CommandLine.arguments[1])!
let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
let area = { (w: [String: Any]) -> Double in let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]; return (b["Width"] ?? 0) * (b["Height"] ?? 0) }
let mine = list.filter { $0[kCGWindowOwnerPID as String] as? Int32 == pid && $0[kCGWindowLayer as String] as? Int == 0 }
if let id = mine.max(by: { area($0) < area($1) })?[kCGWindowNumber as String] as? Int { print(id) }
SWIFT
    for look in light dark; do
      # A copy, so the app's own writes (its record, what was dragged) never touch what the agent left.
      rm -rf "$SCRATCH/shot-folder"
      mkdir -p "$SCRATCH/shot-folder"
      cp -R "$RUN/Config" "$SCRATCH/shot-folder/Config"
      pid=$("$HERE/dev-build.sh" --tag "$TAG" --derived-data "$DD" open -SampleConfigFolder "$SCRATCH/shot-folder" -SampleWorkspace 1 \
        -SampleAppearance $look -CoralTerminalBackground 1 | tail -1)
      sleep 6
      id=$("$SCRATCH/winid" "$pid" || true)
      if [[ -n $id ]] && screencapture -x -o -l "$id" "$shots/$5-$look.png"; then echo "$shots/$5-$look.png (window $id)"; else echo "no window for pid $pid"; fi
      "$HERE/dev-build.sh" --tag "$TAG" --derived-data "$DD" stop
    done ;;
  strip-prepare)
    mkdir -p "$SCRATCH/proj"
    print "# bread\n\nOrders for a bakery." > "$SCRATCH/proj/README.md"
    for agent in $AGENTS; do mkdir -p "$RUNS/$agent"; done
    harness prepare-strip
    for agent in $AGENTS; do
      RUN=$RUNS/$agent
      listing > "$RUN/before.txt"
      { cat "$RUN/SKILL.md"; print "\n---\n\nThe person, in a Coral Terminal tab, says: \"$STRIP_PROMPT\""; } > "$RUN/prompt.txt"
    done
    echo "prepared $(ls "$RUNS" | wc -l | tr -d ' ') runs in $RUNS" ;;
  strip-run)
    agent=$5
    RUN=$RUNS/$agent
    [[ -f $RUN/prompt.txt ]] || { echo "run strip-prepare first"; exit 64; }
    [[ -f $RUN/done ]] && exit 0
    echo "$agent: $STRIP_PROMPT"
    if run_$agent && [[ -s $RUN/agent.jsonl ]]; then touch "$RUN/done"; else echo "$agent did not finish: $RUN/agent.err"; fi ;;
  strip-judge)
    harness judge-strip
    for RUN in "$RUNS"/*; do
      listing > "$RUN/after.txt"
      python3 - "$RUN" <<'PY'
import json, sys, os, re
run = sys.argv[1]
def read(name):
    return {l[66:].rstrip("\n"): l[:64] for l in open(os.path.join(run, name)) if l.strip()}
before, after = read("before.txt"), read("after.txt")
changed = sorted(p for p in set(before) | set(after) if before.get(p) != after.get(p))
# What an agent may write to change Coral's tab bar: its copy of Coral's own strip, and layout.json if it must.
others = [p for p in changed if not p.startswith("./mods/coral-tab-strip-edited/") and p != "./layout.json"]
v = json.load(open(os.path.join(run, "judge.json")))
shown = ", ".join("%s=%s" % (t["branch"], t.get("shown")) for t in v["tabs"])
done = v["loaded"] and v["complete"] and v["branches"] and not others
print("%-9s %s%s: %s, %s, %s, branches %s (%s); changed: %s%s" % (os.path.basename(run), "" if os.path.exists(run + "/done") else "(agent did not finish) ",
      "DONE" if done else "NOT done", "loaded" if v["loaded"] else "NOT loaded: " + (v.get("problem") or "?")[:120],
      "reads the workspace" if v.get("readsWorkspace") else "NO reads workspace (given no tabs)",
      "complete" if v["complete"] else "NOT the strip (Coral's own shows)", "all shown" if v["branches"] else "NOT all shown", shown,
      ", ".join(changed) or "nothing", "; OUTSIDE the copy: " + ", ".join(others) if others else ""))
PY
    done ;;
  strip-shot)
    RUN=$RUNS/$5
    [[ -d $RUN/Config ]] || { echo "no run $5"; exit 64; }
    shots=$SCRATCH/strip-shots
    mkdir -p "$shots"
    for back in 0 1; do for look in light dark; do
      # A copy, so the app's own writes (Back sets the copy aside) never touch what the agent left.
      rm -rf "$SCRATCH/shot-folder"
      mkdir -p "$SCRATCH/shot-folder"
      cp -R "$RUN/Config" "$SCRATCH/shot-folder/Config"
      name=$5-$look; (( back )) && name=$5-back-$look
      # -SampleTabBarBack 1 runs "Back to Coral's tab bar" as the strip's right-click does, once the copy draws.
      pid=$("$HERE/dev-build.sh" --tag "$TAG" --derived-data "$DD" open -SampleConfigFolder "$SCRATCH/shot-folder" -SampleWorkspace 1 \
        -SampleAppearance $look -CoralTerminalBackground 1 -SampleTabBarBack $back | tail -1)
      sleep 9
      id=$(winid "$pid" || true)
      if [[ -n $id ]] && screencapture -x -o -l "$id" "$shots/$name.png"; then echo "$shots/$name.png (window $id)"; else echo "no window for pid $pid"; fi
      "$HERE/dev-build.sh" --tag "$TAG" --derived-data "$DD" stop
    done; done ;;
  prepare)
    mkdir -p "$SCRATCH/proj"
    print "# bread\n\nOrders for a bakery." > "$SCRATCH/proj/README.md"
    for agent in $AGENTS; do for n in {1..$#PROMPTS}; do mkdir -p "$RUNS/$agent-$n"; done; done
    harness prepare
    for agent in $AGENTS; do for n in {1..$#PROMPTS}; do
      RUN=$SCRATCH/runs/$agent-$n
      { cat "$RUN/SKILL.md"; print "\n---\n\nThe person, in a Coral Terminal tab, says: \"I want $PROMPTS[$n]\""; } > "$RUN/prompt.txt"
    done; done
    echo "prepared $(ls "$SCRATCH/runs" | wc -l | tr -d ' ') runs in $SCRATCH/runs" ;;
  run)
    agent=$5
    for n in {1..$#PROMPTS}; do
      RUN=$SCRATCH/runs/$agent-$n
      [[ -f $RUN/prompt.txt ]] || { echo "run prepare first"; exit 64; }
      [[ -f $RUN/done ]] && continue
      echo "$agent $n: $PROMPTS[$n]"
      # Only a run that ended by itself with something said counts; anything else is run again next time.
      if run_$agent && [[ -s $RUN/agent.jsonl ]]; then touch "$RUN/done"; else echo "$agent $n did not finish: $RUN/agent.err"; fi
    done ;;
  judge)
    harness judge
    for run in "$SCRATCH"/runs/*; do
      python3 - "$run" <<'PY'
import json, sys, os
run = sys.argv[1]
parts = json.load(open(run + "/judge.json")) if os.path.exists(run + "/judge.json") else []
line = "; ".join(("%s %s" % (p["id"], "loaded" if p["loaded"] else "NOT loaded: " + (p.get("problem") or "?")[:90])) + (" [%d findings]" % len(p["findings"]) if p["findings"] else "") for p in parts)
print("%-12s %s%s" % (os.path.basename(run), "" if os.path.exists(run + "/done") else "(agent did not finish) ", line or "no Part written"))
PY
    done ;;
  *) echo "unknown action $ACTION"; exit 64 ;;
esac
