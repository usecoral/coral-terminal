#!/bin/bash
# Tagged dev builds (T0.11): a Debug build of Coral Terminal with its own bundle id, name, LaunchAgent label, Mach
# names, host socket and data folder, so agents building, running and testing at the same time share nothing with
# each other or with the person's own app and data. It shows as "Coral Terminal Dev NAME" with the amber icon
# (AppIconDev), like every Debug build, so it never passes for the installed app.
#
#   scripts/dev-build.sh --tag NAME --derived-data DIR [build | test [xcodebuild args…] | open [app args…] | stop | clean]
#
#   build  (default) builds and prints the app's path.
#   test   runs the CoralTerminal tests in the tagged build; extra args go to xcodebuild (-only-testing:…).
#   open   builds, then opens the app (open -n -g, so it never takes the person's focus) and prints its pid.
#          For looking or captures pass -CoralTerminalBackground 1: the window opens under every other window, and
#          the run is quiet (-CoralTerminalQuiet 1): no notification, banner, sound or Dock bounce, nothing comes forward.
#   stop   ends this build's app, its socket host and its agent host, by pid and by its own paths only.
#   clean  stop, unregister the agent if this build registered one, delete the data folder and DIR.
#
# NAME: lowercase letters, digits and dashes, up to 24. DIR: the session's scratchpad (e.g. <scratchpad>/dd), never
# inside the repo. Data lives in ~/Library/Application Support/Coral Terminal Dev/NAME. Nothing here ever touches
# the person's own Coral Terminal: no pkill by name, no quit by bundle id.
set -euo pipefail

usage() { sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }

tag="" dd=""
while [ $# -gt 0 ]; do
  case "$1" in
    --tag|--derived-data) [ $# -ge 2 ] || usage
      if [ "$1" = --tag ]; then tag="$2"; else dd="$2"; fi
      shift 2 ;;
    -h|--help) usage ;;
    *) break ;;
  esac
done
action="${1:-build}"
[ $# -gt 0 ] && shift

[ -n "$tag" ] && [ -n "$dd" ] || usage
if ! printf '%s' "$tag" | grep -Eq '^[a-z0-9][a-z0-9-]{0,23}$'; then
  echo "dev-build: bad tag '$tag' (lowercase letters, digits, dashes; up to 24)" >&2; exit 64
fi
here="$(cd "$(dirname "$0")/.." && pwd -P)"
repo="$(cd "$here/.." && pwd -P)"
case "$dd" in /*) ;; *) dd="$PWD/$dd" ;; esac
inside_repo() { case "$1/" in "$here"/*|"$repo"/*) echo "dev-build: put DerivedData outside the repo (the session scratchpad)" >&2; exit 64 ;; esac; }
inside_repo "$dd"
# Resolved, so it matches the paths LaunchServices and ps report (/tmp is /private/tmp).
mkdir -p "$dd"
dd="$(cd "$dd" && pwd -P)"
inside_repo "$dd"
# `clean` deletes DIR: never the home folder, one of its parents or /.
home="$(cd "$HOME" && pwd -P)"
case "$home/" in "$dd"/*|"$dd") echo "dev-build: DIR can't be your home folder or one of its parents" >&2; exit 64 ;; esac
[ "$dd" != / ] || { echo "dev-build: DIR can't be /" >&2; exit 64; }

app="$dd/Build/Products/Debug/Coral Terminal.app"
data="$HOME/Library/Application Support/Coral Terminal Dev/$tag"
settings=(
  CORAL_DEV_TAG="$tag"
  CORAL_DEV_ID_SUFFIX=".debug.$tag"
  CORAL_DEV_NAME_SUFFIX=" $tag"
  CORAL_DEV_LABEL_SUFFIX=".$tag"
)
xcb=(xcodebuild -project "$here/CoralTerminal.xcodeproj" -scheme CoralTerminal -configuration Debug
     -destination 'platform=macOS' -derivedDataPath "$dd")

build() {
  local log="$dd/dev-build-$tag.log"
  mkdir -p "$dd"
  if ! "${xcb[@]}" build "${settings[@]}" >"$log" 2>&1; then
    grep -E "error:|BUILD FAILED" "$log" | head -20 >&2
    echo "dev-build: build failed; full log: $log" >&2; exit 1
  fi
  local got
  got="$(/usr/libexec/PlistBuddy -c "Print :CoralDevTag" "$app/Contents/Info.plist")"
  [ "$got" = "$tag" ] || { echo "dev-build: built app has tag '$got', expected '$tag'" >&2; exit 1; }
}

# Pids of this build's own processes, matched by their full executable path inside "$app".
own_pids() {
  local p
  for p in $(pgrep -f -- "$app/Contents/" || true); do
    case "$(ps -o comm= -p "$p" 2>/dev/null || true)" in "$app/Contents/"*) echo "$p" ;; esac
  done
}

stop() {
  local pids
  pids="$(own_pids)"
  [ -n "$pids" ] || return 0
  # shellcheck disable=SC2086
  kill $pids 2>/dev/null || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    pids="$(own_pids)"; [ -z "$pids" ] && return 0; sleep 0.5
  done
  # shellcheck disable=SC2086
  kill -9 $pids 2>/dev/null || true
}

case "$action" in
  build) build; echo "$app" ;;
  test)
    # The test app (and its socket host) runs outside xcodebuild's process group: a watchdog's SIGINT or SIGTERM
    # stops them here, by their paths.
    trap 'stop; exit 130' INT TERM
    status=0
    "${xcb[@]}" test "${settings[@]}" "$@" || status=$?
    stop
    exit "$status"
    ;;
  open)
    build
    stop
    open -n -g "$app" --args "$@"
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      pid="$(pgrep -f -- "$app/Contents/MacOS/" | head -1 || true)"
      [ -n "$pid" ] && { echo "$pid"; exit 0; }
      sleep 0.5
    done
    echo "dev-build: the app didn't start; see Console for app.usecoral.Terminal" >&2; exit 1
    ;;
  stop) stop ;;
  clean)
    stop
    # Debug builds register their agent only when asked (-CoralTerminalRegisterHostAgent); if this one did, let its
    # own app unregister it so no Login Items entry outlives the build.
    label="app.usecoral.Terminal.pty-host.debug.$tag"
    if launchctl print "gui/$(id -u)/$label" >/dev/null 2>&1 && [ -d "$app" ]; then
      open -n -g "$app" --args -CoralTerminalUnregisterHostAgent YES
      sleep 3
      stop
    fi
    rm -rf "$data"
    # Only a folder that holds nothing but what xcodebuild and this script put there goes whole; anything else in it
    # stays, with only those items removed.
    rm -rf "$dd/Build" "$dd/Logs" "$dd/ModuleCache.noindex" "$dd/SourcePackages" "$dd/Index.noindex" \
      "$dd/info.plist" "$dd"/dev-build-*.log "$dd/CompilationCache.noindex" "$dd/SDKStatCaches.noindex" \
      "$dd/TestResults"
    rmdir "$dd" 2>/dev/null || echo "dev-build: kept $dd (it holds other files)" >&2
    rmdir "$HOME/Library/Application Support/Coral Terminal Dev" 2>/dev/null || true
    ;;
  *) usage ;;
esac
