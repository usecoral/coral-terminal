#!/bin/bash
# Missions' off switch (missions-plan.md MS0.3): a build whose Release has no MISSIONS flag must hold no Missions code.
#   scripts/missions-check.sh "<path to Coral Terminal.app>" [--expect on|off]
# With no --expect, project.yml's Release conditions decide: MISSIONS there means on (MS12), else off.
# The words are what Missions code can't be built without: its setting key and the verbs of its mission tools
# (MS2.1). New Missions verbs or settings add their word here.
set -euo pipefail
app="${1:?usage: missions-check.sh <app> [--expect on|off]}"
expect=""
if [ "${2:-}" = --expect ]; then expect="${3:?on or off}"; fi
here="$(cd "$(dirname "$0")/.." && pwd)"
if [ -z "$expect" ]; then
    if grep -A1 '^    Release:' "$here/project.yml" | grep -q 'SWIFT_ACTIVE_COMPILATION_CONDITIONS:.*MISSIONS'; then
        expect=on
    else
        expect=off
    fi
fi
[ -d "$app/Contents/MacOS" ] || { echo "error: $app is not an app" >&2; exit 64; }
dirs=("$app/Contents/MacOS")
[ -d "$app/Contents/Helpers" ] && dirs+=("$app/Contents/Helpers")
found=()
for word in missions.enabled missions.onItsOwn missions.spendPerMission missions.agentsAtOnce propose_plan start_step step_done offer_decision request_landing mission_status missions.learned undo_split missions.roles .coral/roles; do
    if grep -rqa -- "$word" "${dirs[@]}"; then found+=("$word"); fi
done
if [ "$expect" = off ] && [ ${#found[@]} -gt 0 ]; then
    echo "error: Missions is in this build (${found[*]}) but Release has no MISSIONS flag." >&2
    exit 1
fi
if [ "$expect" = on ] && ! printf '%s\n' "${found[@]:-}" | grep -qx missions.enabled; then
    echo "error: Release has the MISSIONS flag but the build has no Missions setting in it." >&2
    exit 1
fi
echo "Missions $expect in this build, as expected."
