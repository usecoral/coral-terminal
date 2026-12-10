#!/bin/bash
# Checks terminal/vendor/quickjs against the pinned quickjs-ng release (vendor/QUICKJS.md): downloads the release's
# amalgam, verifies its checksum, applies Coral's patches (vendor/quickjs-patches, in name order) and compares the
# kept files byte for byte.
#
#   scripts/quickjs-check.sh                         check
#   scripts/quickjs-check.sh --update <tag> <sha256> replace the kept files with that release's (then edit QUICKJS.md)
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd -P)"
tag=v0.18.0
sha=6c05066a6b62b483e2ba0f83d7a16688c6958182b214bfd693529434cef84a9e
update=0
if [ "${1:-}" = --update ]; then
  [ $# -eq 3 ] || { echo "usage: quickjs-check.sh --update <tag> <sha256>" >&2; exit 64; }
  update=1 tag="$2" sha="$3"
fi
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
curl -fsSL -o "$tmp/amalgam.zip" "https://github.com/quickjs-ng/quickjs/releases/download/$tag/quickjs-amalgam.zip"
echo "$sha  $tmp/amalgam.zip" | shasum -a 256 -c - >/dev/null \
  || { echo "quickjs-check: the release does not match the checksum" >&2; exit 1; }
unzip -o -q "$tmp/amalgam.zip" -d "$tmp/x"
for p in "$here"/vendor/quickjs-patches/*.patch; do
  [ -e "$p" ] || continue
  patch -s -p1 -d "$tmp/x" < "$p" || { echo "quickjs-check: $(basename "$p") no longer applies to $tag" >&2; exit 1; }
done
curl -fsSL -o "$tmp/LICENSE" "https://raw.githubusercontent.com/quickjs-ng/quickjs/$tag/LICENSE"
status=0
for pair in x/quickjs-amalgam.c:quickjs-amalgam.c x/quickjs.h:quickjs.h LICENSE:LICENSE; do
  from="$tmp/${pair%%:*}" to="$here/vendor/quickjs/${pair##*:}"
  if [ "$update" = 1 ]; then
    cp "$from" "$to"
  elif ! cmp -s "$from" "$to"; then
    echo "quickjs-check: vendor/quickjs/${pair##*:} differs from $tag" >&2
    status=1
  fi
done
[ "$status" = 0 ] && echo "quickjs-check: vendor/quickjs is quickjs-ng $tag"
exit "$status"
