#!/bin/bash
# Checks terminal/vendor/libgit2 against the pinned libgit2 release (vendor/LIBGIT2.md): downloads the release's
# source archive, verifies its checksum and compares every kept file byte for byte. A kept file the release doesn't
# have, or anything there that isn't a plain file, fails too. Also checks that the template of the generated
# features header (vendor/libgit2-coral/git2_features.h) is the one that header was made from, and that the license
# text About shows ends with the release's COPYING.
#
#   scripts/libgit2-check.sh                         check
#   scripts/libgit2-check.sh --update <tag> <sha256> replace the kept files with that release's (then follow
#                                                    "Updating" in LIBGIT2.md: this only swaps the files)
#   scripts/libgit2-check.sh --imports <libgit2.a>   fail when the built library asks the system for a way to start
#                                                    a program, load code or open a socket. The `git2` target runs
#                                                    this after every build (project.yml), so a file that brings one
#                                                    in stops the build. No download.
set -euo pipefail
if [ "${1:-}" = --imports ]; then
  [ $# -eq 2 ] && [ -f "$2" ] || { echo "usage: libgit2-check.sh --imports <libgit2.a>" >&2; exit 64; }
  # Every architecture in the archive. A name may carry a variant suffix ($NOCANCEL, $DARWIN_EXTSN).
  banned='^_(fork|vfork|exec[a-z]*|fexecve|posix_spawn[a-z_]*|system|popen|dlopen|dlsym|NSTask|socket|socketpair|connect|connectx|bind|listen|accept|getaddrinfo|gethostbyname[0-9a-z_]*|send|sendto|sendmsg|recv|recvfrom|recvmsg)(\$.*)?$'
  listed="$(nm -u "$2" 2>/dev/null | awk 'NF { print $NF }')"
  [ -n "$listed" ] || { echo "error: libgit2-check: nothing could be read from $2" >&2; exit 1; }
  found="$(printf '%s\n' "$listed" | grep -E "$banned" | sort -u | tr '\n' ' ' || true)"
  if [ -n "$found" ]; then
    echo "error: libgit2-check: the built libgit2 imports $found(terminal/vendor/LIBGIT2.md, \"What is left out\")" >&2
    exit 1
  fi
  exit 0
fi
here="$(cd "$(dirname "$0")/.." && pwd -P)"
tag=v1.9.7
sha=1a4fbe7589e814777ae76b64734ad80f4ecad22cd33a22682a2aaea4ae5375e7
# sha256 of the release's src/util/git2_features.h.in, which libgit2-coral/git2_features.h was generated from.
features_in=5fd9c7d8bd78459d7028011d3714f21344e8cf764a9e58ca34389dbc1b8a4b69
update=0
if [ "${1:-}" = --update ]; then
  [ $# -eq 3 ] || { echo "usage: libgit2-check.sh --update <tag> <sha256>" >&2; exit 64; }
  update=1 tag="$2" sha="$3"
fi
kept="$here/vendor/libgit2"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
curl -fsSL -o "$tmp/libgit2.tar.gz" "https://github.com/libgit2/libgit2/archive/refs/tags/$tag.tar.gz"
# Before anything is unpacked.
echo "$sha  $tmp/libgit2.tar.gz" | shasum -a 256 -c - >/dev/null \
  || { echo "libgit2-check: the release does not match the checksum" >&2; exit 1; }
mkdir "$tmp/x"
tar -xzf "$tmp/libgit2.tar.gz" -C "$tmp/x" --strip-components 1

status=0
odd="$(find "$kept" ! -type f ! -type d | head -5)"
if [ -n "$odd" ]; then
  echo "libgit2-check: not a plain file: $odd" >&2
  status=1
fi
count=0
while IFS= read -r -d '' file; do
  name="${file#"$kept/"}"
  count=$((count + 1))
  if [ ! -f "$tmp/x/$name" ] || [ -L "$tmp/x/$name" ]; then
    echo "libgit2-check: vendor/libgit2/$name is not a file of $tag" >&2
    status=1
  elif [ "$update" = 1 ]; then
    cp "$tmp/x/$name" "$file"
  elif ! cmp -s "$tmp/x/$name" "$file"; then
    echo "libgit2-check: vendor/libgit2/$name differs from $tag" >&2
    status=1
  fi
done < <(find "$kept" -type f -print0)

if ! echo "$features_in  $tmp/x/src/util/git2_features.h.in" | shasum -a 256 -c - >/dev/null 2>&1; then
  echo "libgit2-check: src/util/git2_features.h.in of $tag is not the one vendor/libgit2-coral/git2_features.h was" \
    "made from: generate it again (LIBGIT2.md) and set features_in here" >&2
  status=1
fi
if [ "$update" = 1 ]; then
  echo "libgit2-check: replaced $count files with $tag's. Now LIBGIT2.md, \"Updating\"." >&2
  exit "$status"
fi
license="$here/CoralTerminal/Resources/Acknowledgements/libgit2.txt"
if ! tail -c "$(wc -c < "$kept/COPYING" | tr -d ' ')" "$license" | cmp -s - "$kept/COPYING"; then
  echo "libgit2-check: Acknowledgements/libgit2.txt does not end with vendor/libgit2/COPYING" >&2
  status=1
fi
[ "$status" = 0 ] && echo "libgit2-check: vendor/libgit2 is libgit2 $tag ($count files)"
exit "$status"
