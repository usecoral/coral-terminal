#!/bin/bash
# Tagged dev builds (T0.11): a Debug build of Coral Terminal with its own bundle id, name, LaunchAgent label, Mach
# names, host socket and data folder, so agents building, running and testing at the same time share nothing with
# each other or with the person's own app and data. It shows as "Coral Terminal Dev NAME" with the amber icon
# (AppIconDev), like every Debug build, so it never passes for the installed app.
#
#   scripts/dev-build.sh --tag NAME --derived-data DIR [build | test [xcodebuild args…] | open [app args…] | stop | clean]
#
#   build  (default) builds and prints the app's path.
#   test   builds, then runs the CoralTerminal tests in the tagged build; extra args go to xcodebuild (-only-testing:…).
#          Tests run in 4 processes at once; pass -parallel-testing-enabled NO for one at a time.
#   open   builds, then opens the app (open -n -g, so it never takes the person's focus) and prints its pid.
#          For looking or captures pass -CoralTerminalBackground 1: the window opens under every other window, and
#          the run is quiet (-CoralTerminalQuiet 1): no notification, banner, sound or Dock bounce, nothing comes forward.
#   stop   ends this build's app, its socket host and its agent host, by pid and by its own paths only.
#   clean  stop, unregister the agent if this build registered one, delete the data folder and DIR.
#
# Don't wrap this script in lockf: it takes the locks itself. Builds, one at a time across sessions, hold
# /tmp/coral-xcb.lock; test runs, one at a time, hold /tmp/coral-test.lock, so nobody's build waits for a test run.
# Called under `lockf /tmp/coral-xcb.lock` anyway, it takes neither, and the caller's lock covers all of it.
#
# NAME: lowercase letters, digits and dashes, up to 24. DIR: the session's scratchpad (e.g. <scratchpad>/dd), never
# inside the repo. Data lives in ~/Library/Application Support/Coral Terminal Dev/NAME. Nothing here ever touches
# the person's own Coral Terminal: no pkill by name, no quit by bundle id.
set -euo pipefail

usage() { sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }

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

build_lock="/tmp/coral-xcb.lock"
test_lock="/tmp/coral-test.lock"

# Whether a caller up the process tree runs this under `lockf` on the build lock: taking it again would wait forever.
caller_has_lock() {
  local p=$$ line
  while [ "${p:-0}" -gt 1 ]; do
    line="$(ps -o command= -p "$p" 2>/dev/null || true)"
    case "$line" in lockf\ *"$build_lock"*|/usr/bin/lockf\ *"$build_lock"*) return 0 ;; esac
    p="$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ' || true)"
  done
  return 1
}
wrapped=0
case "$action" in build|test|open) if caller_has_lock; then wrapped=1; fi ;; esac

# locked LOCK CMD…: runs CMD holding LOCK. -k keeps the file, so no two holders lock different files.
locked() {
  local lock="$1"; shift
  if [ "$wrapped" = 1 ]; then "$@"; else /usr/bin/lockf -k "$lock" "$@"; fi
}

build() {
  local log="$dd/dev-build-$tag.log"
  mkdir -p "$dd"
  if ! locked "$build_lock" "${xcb[@]}" build "${settings[@]}" >"$log" 2>&1; then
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
    # NAME=value build settings go to both steps; the rest (-only-testing:…, -resultBundlePath) is for the test run.
    build_args=()
    parallel=(-parallel-testing-enabled YES -parallel-testing-worker-count 4)
    for arg in "$@"; do
      case "$arg" in -parallel-testing-enabled) parallel=() ;;
        -parallel-testing-worker-count) parallel=(${parallel[@]+"${parallel[@]:0:2}"}) ;; -*) ;; *=*) build_args+=("$arg") ;; esac
    done
    status=0
    locked "$build_lock" "${xcb[@]}" build-for-testing "${settings[@]}" ${build_args[@]+"${build_args[@]}"} || status=$?
    if [ "$status" = 0 ]; then
      locked "$test_lock" "${xcb[@]}" test-without-building "${settings[@]}" ${parallel[@]+"${parallel[@]}"} "$@" || status=$?
    fi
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
