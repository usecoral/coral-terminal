#!/bin/bash
# Checks terminal/vendor/sucrase against the pinned Sucrase release (vendor/SUCRASE.md): downloads the npm tarball,
# verifies its integrity hash (the one the registry publishes), bundles its dist/esm with the three stand-ins in
# vendor/sucrase-coral and compares the result with the kept bundle byte for byte. Nothing from the package is run:
# deno only reads it to bundle it. Needs deno (the version in SUCRASE.md gives the same bytes).
#
#   scripts/sucrase-check.sh                                  check
#   scripts/sucrase-check.sh --update <version> <sha512-…>    replace the kept files with that release's (then edit SUCRASE.md)
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd -P)"
version=3.35.1
integrity=sha512-DhuTmvZWux4H1UOnWMB3sk0sbaCVOoQZjv8u1rDoTV0HTdGem9hkAZtl4JZy8P2z4Bg0nT+YMeOFyVr4zcG5Tw==
update=0
if [ "${1:-}" = --update ]; then
  [ $# -eq 3 ] || { echo "usage: sucrase-check.sh --update <version> <sha512-…>" >&2; exit 64; }
  update=1 version="$2" integrity="$3"
fi
# The version goes into a URL and a path: plain semver only.
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "sucrase-check: $version is not a version like 3.35.1" >&2; exit 64; }
[[ "$integrity" =~ ^sha512-[A-Za-z0-9+/]+=*$ ]] || { echo "sucrase-check: $integrity is not an npm sha512 integrity" >&2; exit 64; }
command -v deno >/dev/null || { echo "sucrase-check: needs deno" >&2; exit 69; }
echo "sucrase-check: bundling with $(deno --version | head -1) (SUCRASE.md names the one that made the kept bundle)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
curl -fsSL -o "$tmp/sucrase.tgz" "https://registry.npmjs.org/sucrase/-/sucrase-$version.tgz"
got="sha512-$(openssl dgst -sha512 -binary "$tmp/sucrase.tgz" | base64)"
[ "$got" = "$integrity" ] || { echo "sucrase-check: the tarball does not match the integrity hash" >&2; exit 1; }
mkdir "$tmp/x" "$tmp/build"
# Only what is used: the ES module build and the license. Nothing else of the package is unpacked.
tar -xzf "$tmp/sucrase.tgz" -C "$tmp/x" package/dist/esm package/LICENSE
cp -R "$tmp/x/package/dist/esm" "$tmp/build/esm"
cp "$here"/vendor/sucrase-coral/*.js "$here"/vendor/sucrase-coral/import_map.json "$tmp/build/"
(cd "$tmp/build" && deno bundle --quiet --no-npm --no-remote --no-config --import-map import_map.json --format esm \
  --platform browser -o "$tmp/sucrase.js" entry.js)
status=0
for pair in sucrase.js:sucrase.js x/package/LICENSE:LICENSE; do
  from="$tmp/${pair%%:*}" to="$here/vendor/sucrase/${pair##*:}"
  if [ "$update" = 1 ]; then
    mkdir -p "$here/vendor/sucrase"
    cp "$from" "$to"
  elif ! cmp -s "$from" "$to"; then
    echo "sucrase-check: vendor/sucrase/${pair##*:} differs from Sucrase $version as bundled here" >&2
    status=1
  fi
done
[ "$status" = 0 ] && echo "sucrase-check: vendor/sucrase is Sucrase $version"
exit "$status"
