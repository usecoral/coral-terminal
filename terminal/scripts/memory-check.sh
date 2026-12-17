#!/bin/bash
# Memory's off switch (docs/44-memory-in-terminal.md MEM3.1): a build whose Release has no CORAL_MEMORY flag must hold
# no Memory extension seam or bundled coral-memory helper.
#   scripts/memory-check.sh "<path to Coral Terminal.app>" [--expect on|off]
# With no --expect, project.yml's Release conditions decide: CORAL_MEMORY there means on (MEM6), else off.
set -euo pipefail
app="${1:?usage: memory-check.sh <app> [--expect on|off]}"
expect=""
if [ "${2:-}" = --expect ]; then expect="${3:?on or off}"; fi
here="$(cd "$(dirname "$0")/.." && pwd)"
if [ -z "$expect" ]; then
    if grep -A1 '^    Release:' "$here/project.yml" | grep -q 'SWIFT_ACTIVE_COMPILATION_CONDITIONS:.*CORAL_MEMORY'; then
        expect=on
    else
        expect=off
    fi
fi
case "$expect" in
    on|off) ;;
    *) echo "error: --expect must be on or off (got '$expect')" >&2; exit 64 ;;
esac
[ -d "$app/Contents/MacOS" ] || { echo "error: $app is not an app" >&2; exit 64; }
dirs=("$app/Contents/MacOS")
[ -d "$app/Contents/Helpers" ] && dirs+=("$app/Contents/Helpers")
[ -d "$app/Contents/XPCServices" ] && dirs+=("$app/Contents/XPCServices")
found=()
if [ -e "$app/Contents/Helpers/coral-memory" ] || [ -L "$app/Contents/Helpers/coral-memory" ]; then
    found+=("Helpers/coral-memory")
fi
for word in coral-memory-copilot-mcp.json CoralTerminalMemoryChanged opencode-memory; do
    if grep -rqa -- "$word" "${dirs[@]}"; then found+=("$word"); fi
done
if [ "$expect" = off ] && [ ${#found[@]} -gt 0 ]; then
    echo "error: Memory is in this build (${found[*]}) but Release has no CORAL_MEMORY flag." >&2
    exit 1
fi
if [ "$expect" = on ] && ! printf '%s\n' "${found[@]:-}" | grep -qx CoralTerminalMemoryChanged; then
    echo "error: Release has the CORAL_MEMORY flag but the build has no Memory seam in it." >&2
    exit 1
fi
echo "Memory $expect in this build, as expected."
