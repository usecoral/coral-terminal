#!/usr/bin/env bash
# Assembles the open-source tree from what is committed at HEAD, into an empty folder:
# terminal/, hook/, CoralKit/ and speech/ in the same layout as this repo, so every relative path keeps working.
# Left out: terminal/spikes (prototypes and evidence from a real Mac), CoralKit's CoralRelay and its tests (and
# with them supabase-swift). The Ghostty submodule is kept as a submodule at the same pin.
#
#   terminal/tools/export-public.sh <empty folder outside this repo>
#
# The result is a git repo with every file staged and nothing committed. It publishes nothing.
set -euo pipefail

fail() { echo "export-public: $*" >&2; exit 1; }
[[ $# -eq 1 ]] || fail "usage: export-public.sh <empty folder outside this repo>"
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
mkdir -p "$1"
dest="$(cd "$1" && pwd -P)"
case "$dest/" in "$repo"/*) fail "put the export outside the repo" ;; esac
[[ -z "$(ls -A "$dest")" ]] || fail "$dest is not empty"

# Committed files only: nothing untracked or uncommitted can leak in.
git -C "$repo" archive --format=tar HEAD terminal hook CoralKit speech | tar -x -C "$dest"

rm -rf "$dest/terminal/spikes" "$dest/CoralKit/Sources/CoralRelay" "$dest/CoralKit/Tests/CoralRelayTests" \
       "$dest/CoralKit/Package.resolved"
rmdir "$dest/terminal/vendor/ghostty" 2>/dev/null || true

# Files that belong at the top of the public repo (SECURITY.md and later README, LICENSE, CONTRIBUTING.md).
if [[ -d "$dest/terminal/public-root" ]]; then
  # Dot folders too (.github).
  for f in "$dest/terminal/public-root/"* "$dest/terminal/public-root/".[!.]*; do
    [[ -e "$f" ]] || continue
    [[ -e "$dest/$(basename "$f")" ]] && fail "$(basename "$f") already exists at the top"
    mv "$f" "$dest/"
  done
  rmdir "$dest/terminal/public-root"
fi

# CoralKit's manifest without the relay: its product, target, test target and supabase-swift.
python3 -I - "$dest/CoralKit/Package.swift" <<'EOF'
import re, sys
path = sys.argv[1]
s = open(path).read()
cuts = [
    r'\n *\.library\(name: "CoralRelay", targets: \["CoralRelay"\]\),',
    r'\n *\.package\(url: "https://github\.com/supabase/supabase-swift", exact: "[^"]+"\),',
    r'\n *// The Supabase relay transport\.\n *\.target\(name: "CoralRelay", dependencies: \[\n(?: *[^\n]*\n)*? *\]\),',
    r'\n *\.testTarget\(name: "CoralRelayTests", dependencies: \["CoralRelay", "CoralKit"\]\),',
]
for cut in cuts:
    s, n = re.subn(cut, "", s)
    if n != 1:
        sys.exit(f"export-public: CoralKit/Package.swift changed shape; update the cut {cut!r}")
s = s.replace("supabase-swift 2.55 needs it below 5.", "kept below 5 as Coral's own build pins it.")
open(path, "w").write(s)
EOF

leftover="$(grep -rlE 'CoralRelay|supabase-swift' "$dest" --include='*.swift' --include='*.yml' || true)"
[[ -z "$leftover" ]] || fail "still names the relay: $leftover"

# Pointers to private things (plan files, notes, design file, home folder): any session's commit could bring one
# in, and every sync publishes all of them. The words live in the private repo's public-guard.txt, one fixed string
# a line, so this public script doesn't name them. Task ids (T1.6) are fine.
guard="$repo/public-guard.txt"
[[ -s "$guard" ]] || fail "no $guard; the export checks every file against it"
leaks="$(grep -rnIF -f "$guard" "$dest" --exclude-dir=.git || true)"
[[ -z "$leaks" ]] || fail "points at private things; reword these first:
$leaks"

pin="$(git -C "$repo" ls-tree HEAD terminal/vendor/ghostty | awk '{print $3}')"
[[ -n "$pin" ]] || fail "no Ghostty pin at HEAD"
cat > "$dest/.gitmodules" <<EOF
[submodule "terminal/vendor/ghostty"]
	path = terminal/vendor/ghostty
	url = https://github.com/ghostty-org/ghostty
	shallow = true
EOF

git -C "$dest" init -q -b main
git -C "$dest" add -A
git -C "$dest" update-index --add --cacheinfo "160000,$pin,terminal/vendor/ghostty"
echo "export-public: $(git -C "$dest" ls-files | wc -l | tr -d ' ') files staged in $dest (Ghostty pinned at $pin)"
echo "export-public: next: git -C \"$dest\" submodule update --init --depth 1, then terminal/scripts/build-ghosttykit.sh"
