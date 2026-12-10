#!/bin/zsh
# What herdr's shared layouts use (P4.7, docs/36 §10.1): downloads every `layouts/*.json` of the public
# GitHub repos tagged `herdr-layout` and counts what each one says. The files are read as data, never run.
#
#   herdr-layouts-survey.sh <empty folder to download into>
#
# Needs `gh` signed in. Prints the counts (`herdr_layouts_survey.py`).
set -eu
out=${1:?a folder to download into}
here=${0:A:h}
mkdir -p "$out"
: > "$out/index.txt"
gh search repos --topic herdr-layout --limit 100 --json fullName --jq '.[].fullName' | while read -r repo; do
  paths=$(gh api "repos/$repo/git/trees/HEAD?recursive=1" \
    --jq '.tree[] | select(.type=="blob") | select(.path|test("(^|/)layouts/[^/]+\\.json$")) | select(.size<200000) | .path' \
    2>/dev/null | head -6) || continue
  [ -z "$paths" ] && continue
  i=0
  echo "$paths" | while read -r p; do
    i=$((i+1))
    quoted=$(python3 -I -c 'import sys,urllib.parse;print(urllib.parse.quote(sys.argv[1]))' "$p")
    gh api "repos/$repo/contents/$quoted" -H "Accept: application/vnd.github.raw" > "$out/${repo//\//__}__$i.json" 2>/dev/null || continue
    echo "$repo $p" >> "$out/index.txt"
  done
done
python3 -I "$here/herdr_layouts_survey.py" "$out"
