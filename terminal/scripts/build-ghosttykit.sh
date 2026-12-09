#!/usr/bin/env bash
# Builds terminal/Frameworks/GhosttyKit.xcframework (the app's surfaces) and GhosttyVt.xcframework (libghostty-vt, the
# session host's screen model, T4.1) from the pinned Ghostty submodule (terminal/vendor/ghostty), both from one tree.
# Coral's patches in terminal/vendor/patches/*.patch are applied for the build and taken out again after it.
# Results are cached per Ghostty commit, patches, Zig version and build flags, so a second run is a copy.
# See terminal/vendor/GHOSTTY.md for the pin and what ends up in the framework.
#
#   terminal/scripts/build-ghosttykit.sh [--clean]
#
#   ZIG                   path to the zig binary to use (default: ~/.local/zig/<version>/zig, then zig on PATH)
#   CORAL_GHOSTTY_CACHE   cache folder (default: ~/Library/Caches/CoralTerminal/ghosttykit)
set -euo pipefail

usage() { echo "usage: $0 [--clean]" >&2; exit 2; }

clean=0
for arg in "$@"; do
    case "$arg" in
        --clean) clean=1 ;;
        *) usage ;;
    esac
done

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
sub_rel="terminal/vendor/ghostty"
sub="$repo/$sub_rel"
frameworks="$repo/terminal/Frameworks"
cache="${CORAL_GHOSTTY_CACHE:-$HOME/Library/Caches/CoralTerminal/ghosttykit}"
patches_dir="$repo/terminal/vendor/patches"

# The flags are part of each product's cache key: changing one must never reuse an old build.
kit_flags=(
    -Demit-xcframework=true
    -Dxcframework-target=universal
    -Demit-macos-app=false
    -Dsentry=false
    -Di18n=false
    -Doptimize=ReleaseFast
)
vt_flags=(
    -Demit-lib-vt=true
    -Demit-xcframework=true
    -Dxcframework-target=universal
    -Doptimize=ReleaseFast
)

step() { printf '\n==> %s\n' "$*"; }
fail() { echo "error: $*" >&2; exit 1; }

step "Checking the Ghostty submodule"
status="$(git -C "$repo" submodule status -- "$sub_rel" 2>/dev/null || true)"
[[ -n "$status" ]] || fail "$sub_rel is not a submodule of this repo"
case "${status:0:1}" in
    -) fail "the Ghostty submodule is not checked out. Run: git submodule update --init $sub_rel" ;;
    +) fail "the Ghostty submodule is not at the pinned commit. Run: git submodule update --init $sub_rel" ;;
    U) fail "the Ghostty submodule has a merge conflict; resolve it, then run: git submodule update --init $sub_rel" ;;
esac
commit="$(git -C "$sub" rev-parse HEAD)"
[[ -f "$sub/build.zig.zon" ]] || fail "$sub_rel/build.zig.zon is missing. Run: git submodule update --init $sub_rel"
echo "Ghostty $commit"

step "Checking Coral's patches"
patches=()
for p in "$patches_dir"/*.patch; do [[ -e "$p" ]] && patches+=("$p"); done
# Clean up after a build that was killed before it could take its patches out. Only a changed tree can hold one:
# on a clean tree, a patch that applies only in reverse is already upstream at this pin.
if [[ -n "$(git -C "$sub" status --porcelain)" ]]; then
    for (( i=${#patches[@]}-1; i>=0; i-- )); do
        if ! git -C "$sub" apply --check "${patches[i]}" 2>/dev/null \
            && git -C "$sub" apply --reverse --check "${patches[i]}" 2>/dev/null; then
            git -C "$sub" apply --reverse "${patches[i]}"
        fi
    done
fi
[[ -z "$(git -C "$sub" status --porcelain)" ]] \
    || fail "$sub_rel has changes of its own; commit or remove them, then run this again"
# A patch may build on an earlier one (0006 on 0005), so check them stacked in name order, as the build applies them.
# They stack in a throwaway index, so this check writes nothing to the tree.
check_index="$(mktemp "${TMPDIR:-/tmp}/ghosttykit-check.XXXXXX")"
trap 'rm -f "$check_index"' EXIT
GIT_INDEX_FILE="$check_index" git -C "$sub" read-tree HEAD
for p in ${patches[@]+"${patches[@]}"}; do
    if ! GIT_INDEX_FILE="$check_index" git -C "$sub" apply --cached "$p" 2>/dev/null; then
        GIT_INDEX_FILE="$check_index" git -C "$sub" apply --cached --reverse --check "$p" 2>/dev/null \
            && fail "$(basename "$p") is already in Ghostty $commit or in a patch before it; delete it from terminal/vendor/patches"
        fail "$(basename "$p") no longer applies to Ghostty $commit on top of the patches before it; update it"
    fi
    echo "$(basename "$p")"
done
rm -f "$check_index"
trap - EXIT
patches_sha="$(cat /dev/null ${patches[@]+"${patches[@]}"} | shasum -a 256 | cut -c1-12)"

step "Checking Zig"
zig_version="$(sed -n 's/^[[:space:]]*\.minimum_zig_version[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$sub/build.zig.zon")"
[[ -n "$zig_version" ]] || fail "couldn't read minimum_zig_version from $sub_rel/build.zig.zon"

case "$(uname -m)" in
    arm64) zig_arch="aarch64" ;;
    x86_64) zig_arch="x86_64" ;;
    *) zig_arch="$(uname -m)" ;;
esac
zig_tarball="zig-$zig_arch-macos-$zig_version.tar.xz"
install_help="Install Zig $zig_version from ziglang.org (check the SHA-256 against the \"shasum\" for $zig_version / $zig_arch-macos in https://ziglang.org/download/index.json):

    curl -fLO https://ziglang.org/download/$zig_version/$zig_tarball
    shasum -a 256 $zig_tarball
    mkdir -p ~/.local/zig/$zig_version && tar -xJf $zig_tarball -C ~/.local/zig/$zig_version --strip-components=1

or point ZIG at a zig $zig_version binary."

if [[ -n "${ZIG:-}" ]]; then
    zig="$ZIG"
    [[ -x "$zig" ]] || fail "ZIG is set to \"$zig\", which is not an executable. $install_help"
elif [[ -x "$HOME/.local/zig/$zig_version/zig" ]]; then
    zig="$HOME/.local/zig/$zig_version/zig"
elif command -v zig > /dev/null; then
    zig="$(command -v zig)"
else
    fail "Zig $zig_version is not installed. $install_help"
fi
found_version="$("$zig" version 2>/dev/null || true)"
# Ghostty only builds with the exact Zig it names; newer Zig releases break the build.
[[ "$found_version" == "$zig_version" ]] \
    || fail "Ghostty at this commit needs Zig $zig_version, but $zig is \"${found_version:-unknown}\". $install_help"
echo "Zig $found_version at $zig"

step "Checking Xcode and the Metal Toolchain"
xcode_line="$(xcodebuild -version 2>/dev/null | head -n 1 || true)"
[[ "$xcode_line" =~ ^Xcode\ ([0-9]+) ]] \
    || fail "xcodebuild doesn't work. Install Xcode 26 or newer, then run: sudo xcode-select --switch /Applications/Xcode.app"
(( BASH_REMATCH[1] >= 26 )) \
    || fail "found $xcode_line, Ghostty needs Xcode 26 or newer. Install it, then run: sudo xcode-select --switch /Applications/Xcode.app"
xcrun -f metal > /dev/null 2>&1 && xcrun metal -v > /dev/null 2>&1 \
    || fail "the Metal Toolchain is missing. Run: xcodebuild -downloadComponent MetalToolchain"
echo "$xcode_line, Metal Toolchain ok"

# Each product has its own key, so a change to one product's flags rebuilds only that product.
key_for() { printf '%s\n' "$@" | shasum -a 256 | cut -c1-12; }
kit_entry="$cache/$commit-$patches_sha-$zig_version-$(key_for "${kit_flags[@]}")"
vt_entry="$cache/vt-$commit-$patches_sha-$zig_version-$(key_for "${vt_flags[@]}")"

# install_output NAME ENTRY: copies ENTRY/NAME.xcframework into Frameworks.
install_output() {
    local name="$1" entry="$2" out="$frameworks/$1.xcframework"
    mkdir -p "$frameworks"
    local tmp="$frameworks/.$name.xcframework.tmp.$$" old="$frameworks/.$name.xcframework.old.$$"
    rm -rf "$tmp" "$old"
    cp -R "$entry/$name.xcframework" "$tmp"
    # Swap in one rename so a reader never sees a half-copied framework.
    if [[ -e "$out" ]]; then mv "$out" "$old"; fi
    mv "$tmp" "$out"
    rm -rf "$old"
    echo "$out"
}

finish() {
    step "Done"
    install_output GhosttyKit "$kit_entry"
    install_output GhosttyVt "$vt_entry"
    echo "Ghostty $commit, Zig $zig_version, ${#patches[@]} Coral patch(es)"
}

if [[ "$clean" -eq 1 ]]; then
    step "Removing the cached builds for this commit"
    rm -rf "$kit_entry" "$vt_entry"
fi

need_kit=1 need_vt=1
[[ -d "$kit_entry/GhosttyKit.xcframework" ]] && need_kit=0
[[ -d "$vt_entry/GhosttyVt.xcframework" ]] && need_vt=0
if (( !need_kit && !need_vt )); then
    step "Using the cached builds"
    finish
    exit 0
fi

mkdir -p "$cache"
# Ghostty writes the framework to a fixed path inside its own tree, so two builds at once would clobber each other.
lock="$cache/.lock"
mkdir "$lock" 2> /dev/null || fail "another GhosttyKit build is running (or one crashed: remove $lock)"
work="$cache/.work.$$"
applied=()
unpatch() {
    for (( i=${#applied[@]}-1; i>=0; i-- )); do git -C "$sub" apply --reverse "${applied[i]}"; done
    applied=()
}
trap 'unpatch; rm -rf "$lock" "$work"' EXIT
mkdir -p "$work"

for p in ${patches[@]+"${patches[@]}"}; do
    git -C "$sub" apply "$p" || fail "couldn't apply $(basename "$p")"
    applied+=("$p")
done

# zig_build PREFIX FLAGS...: Zig's caches, fetched packages and install prefix all go under the cache folder so nothing
# lands in the repo. Zig 0.17 takes the global cache only from the environment and keeps packages in <project>/zig-pkg
# by default.
zig_build() {
    local prefix="$1"; shift
    echo "$zig build $*"
    (
        cd "$sub"
        ZIG_GLOBAL_CACHE_DIR="$cache/zig-global-cache" "$zig" build "$@" \
            --cache-dir "$cache/zig-local-cache" \
            --pkg-dir "$cache/zig-pkg" \
            --prefix "$prefix"
    ) || fail "zig build failed (see the output above)"
}

# store BUILT NAME ENTRY: moves a built framework into its cache entry as NAME.xcframework.
store() {
    local built="$1" name="$2" entry="$3"
    [[ -f "$built/Info.plist" ]] || fail "zig build finished but $built is missing"
    rm -rf "$work/entry"
    mkdir -p "$work/entry"
    mv "$built" "$work/entry/$name.xcframework"
    rm -rf "$entry"
    mv "$work/entry" "$entry"
}

if (( need_kit )); then
    step "Building GhosttyKit (takes several minutes the first time)"
    started=$SECONDS
    zig_build "$work/prefix" "${kit_flags[@]}"
    store "$sub/macos/GhosttyKit.xcframework" GhosttyKit "$kit_entry"
    echo "Built in $(( SECONDS - started )) s"
fi

if (( need_vt )); then
    step "Building libghostty-vt"
    started=$SECONDS
    zig_build "$work/prefix-vt" "${vt_flags[@]}"
    # Xcode copies every linked framework's headers into one include folder, and GhosttyKit's module map is already at
    # its top: this one moves into GhosttyVt/, where clang looks for a module of that name.
    for headers in "$work/prefix-vt/lib/ghostty-vt.xcframework"/*/Headers; do
        mkdir "$headers/GhosttyVt"
        sed 's|umbrella header "ghostty/vt.h"|umbrella header "../ghostty/vt.h"|' "$headers/module.modulemap" \
            > "$headers/GhosttyVt/module.modulemap"
        grep -q '"../ghostty/vt.h"' "$headers/GhosttyVt/module.modulemap" || fail "libghostty-vt's module map changed"
        rm "$headers/module.modulemap"
    done
    store "$work/prefix-vt/lib/ghostty-vt.xcframework" GhosttyVt "$vt_entry"
    echo "Built in $(( SECONDS - started )) s"
fi
unpatch

dirty="$(git -C "$sub" status --porcelain)"
if [[ -n "$dirty" ]]; then
    echo "warning: the build left changes in $sub_rel:" >&2
    echo "$dirty" >&2
fi

finish
