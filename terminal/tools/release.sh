#!/usr/bin/env bash
# Builds a Coral Terminal release on this Mac: a notarized, stapled Coral Terminal.app, CoralTerminal-<version>-<build>.dmg
# and a Sparkle-signed appcast.xml in dist/terminal-<version>-<build>/. Publishes nothing. See terminal/README-release.md.
#
#   terminal/tools/release.sh <version> <build> [--allow-dirty]
#   e.g. terminal/tools/release.sh 0.1.0 1
set -euo pipefail

usage() { echo "usage: $0 <version> <build> [--allow-dirty]" >&2; exit 2; }

version=""
build=""
allow_dirty=0
for arg in "$@"; do
    case "$arg" in
        --allow-dirty) allow_dirty=1 ;;
        -*) usage ;;
        *) if [[ -z "$version" ]]; then version="$arg"; elif [[ -z "$build" ]]; then build="$arg"; else usage; fi ;;
    esac
done
[[ -n "$version" && -n "$build" ]] || usage
[[ "$version" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || { echo "Version must look like 1.2.3, got \"$version\"." >&2; exit 2; }
# Sparkle compares CFBundleVersion to decide what is newer, so it must be a plain number that only goes up.
[[ "$build" =~ ^[0-9]+$ ]] || { echo "Build must be a whole number, got \"$build\"." >&2; exit 2; }

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
terminal="$repo/terminal"
# Keyed by version and build: a rebuild of a version never deletes the archive (and dSYMs) of a build people run.
out="$repo/dist/terminal-$version-$build"
work="$out/work"
# Build output stays inside the release's own git-ignored folder and goes when the release is done.
derived="$work/dd"
team="L5LZ6NU65K"
# Coral Terminal's own Sparkle key (SUPublicEDKey in terminal/project.yml), never Coral's.
sparkle_account="coral-terminal"
download_prefix="${CORAL_DOWNLOAD_PREFIX:-https://usecoral.app/downloads/}"
# Every build gets its own file name: a name reused for a rebuild can be served from a browser's or the CDN's cache.
release="$version-$build"
app_name="Coral Terminal"

step() { printf '\n==> %s\n' "$*"; }
fail() { echo "error: $*" >&2; exit 1; }

# Other sessions work in this tree too; only the paths that end up in the app have to be committed.
if [[ "$allow_dirty" -eq 0 ]]; then
    dirty="$(git -C "$repo" status --porcelain -- terminal CoralKit hook)"
    if [[ -n "$dirty" ]]; then
        echo "Uncommitted changes under terminal/, CoralKit/ or hook/:" >&2
        echo "$dirty" >&2
        fail "commit them first, or pass --allow-dirty"
    fi
fi

# The update window shows release notes from Coral Terminal's /log entry for this version: fail before the slow steps.
notes() { node "$repo/site/scripts/release-notes.mjs" "$version" "$1" --product terminal 2>/dev/null; }
notes --html > /dev/null || fail "write the Coral Terminal /log entry for $version first (product: \"terminal\" in site/lib/log.ts)"

# The "Updated to" card after an update shows the /log entry's `highlights`, read from the app, never fetched.
highlights="$terminal/CoralTerminal/Resources/Highlights.json"
if ! node "$repo/site/scripts/release-notes.mjs" --highlights | cmp -s - "$highlights"; then
    node "$repo/site/scripts/release-notes.mjs" --highlights > "$highlights"
    fail "the in-app highlights changed: commit terminal/CoralTerminal/Resources/Highlights.json, then run this again"
fi

[[ -f "$terminal/Frameworks/GhosttyKit.xcframework/Info.plist" && -f "$terminal/Frameworks/GhosttyVt.xcframework/Info.plist" ]] \
    || fail "GhosttyKit is missing: run terminal/scripts/build-ghosttykit.sh first"
for f in background.png background@2x.png; do
    [[ -f "$terminal/tools/dmg/$f" ]] || fail "terminal/tools/dmg/$f is missing"
done

# One xcodebuild at a time across sessions, with the same lock every session takes: `lockf` on this file (a mkdir
# lock on the same path never comes free once lockf has made the file). -k keeps the file, so no two holders lock
# different files.
lock="/tmp/coral-xcb.lock"
# Build output is 1 to 6 GB and goes whether the release finished or not; the archive stays in work/.
cleanup() { rm -rf "$derived"; }
trap cleanup EXIT

rm -rf "$out"
mkdir -p "$work"
archive="$work/CoralTerminal.xcarchive"

step "Generating the project and archiving $app_name $version ($build)"
(cd "$terminal" && xcodegen generate -q)
/usr/bin/lockf -k "$lock" xcodebuild archive -project "$terminal/CoralTerminal.xcodeproj" -scheme CoralTerminal -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$derived" -archivePath "$archive" \
    -allowProvisioningUpdates CODE_SIGN_STYLE=Automatic DEVELOPMENT_TEAM="$team" CODE_SIGN_IDENTITY="Apple Development" \
    MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" -quiet

# V1.6 security audit: the packages are the exact ones project.yml pins, down to the commit, before Sparkle's tools
# touch the update key. A tag moved upstream stops the release here.
step "Checking the packages are the pinned ones"
python3 -I "$terminal/tools/pinned-packages.py" "$derived/SourcePackages/workspace-state.json" \
    || fail "a package isn't the pinned revision (above). Check the tag upstream before changing the pin."

# T1.7: About's acknowledgements must name everything that ships, before anything goes to Apple.
step "Checking the acknowledgements against the build"
python3 -I "$terminal/scripts/acknowledgements-check.py" "$archive/Products/Applications/$app_name.app" \
    --symbols "$archive/dSYMs/$app_name.app.dSYM/Contents/Resources/DWARF/$app_name" \
    || fail "the acknowledgements don't match the build (above). Fix CoralTerminal/Resources/Acknowledgements first."

# O1.6e: Debug and engine-gate code (`#if DEBUG || CORAL_GATE`: the ask auto-answer, smoke-test switches) never
# ships. Their launch-argument names are in the binary only when that code is.
step "Checking no Debug or gate code is in the build"
for word in CoralTerminalAnswerAsks CoralTerminalSmokeWindows CoralTerminalGateBefore; do
    if grep -rqa -- "$word" "$archive/Products/Applications/$app_name.app/Contents/MacOS" \
        "$archive/Products/Applications/$app_name.app/Contents/Helpers"; then
        fail "the build has Debug or gate code in it ($word). Build Release without DEBUG or CORAL_GATE."
    fi
done

# Missions (missions-plan.md MS0.3) ships only once project.yml's Release has MISSIONS (MS12).
step "Checking Missions is in the build only if Release turns it on"
"$terminal/scripts/missions-check.sh" "$archive/Products/Applications/$app_name.app" \
    || fail "Missions doesn't match project.yml's Release flags (above)."

# Memory (docs/44-memory-in-terminal.md MEM3.1) ships only once project.yml's Release has CORAL_MEMORY (MEM6).
step "Checking Memory is in the build only if Release turns it on"
"$terminal/scripts/memory-check.sh" "$archive/Products/Applications/$app_name.app" \
    || fail "Memory doesn't match project.yml's Release flags (above)."

# Xcode's signed-in account signs with the cloud-managed Developer ID certificate and uploads to Apple's notary
# service in one step, as for Coral.
step "Exporting for Developer ID and submitting for notarization"
export_options="$work/ExportOptions.plist"
cat > "$export_options" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>developer-id</string>
    <key>teamID</key>
    <string>$team</string>
    <key>signingStyle</key>
    <string>automatic</string>
    <key>destination</key>
    <string>upload</string>
</dict>
</plist>
EOF
xcodebuild -exportArchive -archivePath "$archive" -exportPath "$work/notary" \
    -exportOptionsPlist "$export_options" -allowProvisioningUpdates

step "Waiting for Apple to notarize (checks every 30 s, up to 20 min)"
deadline=$((SECONDS + 20 * 60))
until xcodebuild -exportNotarizedApp -archivePath "$archive" -exportPath "$work/notarized" >"$work/notarized.log" 2>&1; do
    if ((SECONDS >= deadline)); then
        tail -5 "$work/notarized.log" >&2
        fail "not notarized after 20 minutes. Check the archive in Xcode's Organizer, then run the script again."
    fi
    echo "   not yet, trying again in 30 s"
    sleep 30
done

app="$out/$app_name.app"
ditto "$work/notarized/$app_name.app" "$app"
xcrun stapler validate "$app" >/dev/null 2>&1 || xcrun stapler staple "$app"

step "Checking the app"
codesign --verify --deep --strict "$app"
spctl -a -vv -t exec "$app" 2>&1 | tee "$work/spctl.txt"
grep -q "source=Notarized Developer ID" "$work/spctl.txt" || fail "Gatekeeper doesn't see a notarized Developer ID app"
xcrun stapler validate "$app"
plist="$app/Contents/Info.plist"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")" == "$version" ]] \
    || fail "the app's CFBundleShortVersionString isn't $version"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")" == "$build" ]] \
    || fail "the app's CFBundleVersion isn't $build"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")" == "app.usecoral.Terminal" ]] \
    || fail "the app's bundle id isn't app.usecoral.Terminal"
[[ -z "$(/usr/libexec/PlistBuddy -c 'Print :CoralDevTag' "$plist" 2>/dev/null)" ]] || fail "the app carries a dev tag"
# T8.3: crash reports need Coral's relay (Config/Terminal.xcconfig reads Relay.local.xcconfig); without it
# the ask could never send.
crash_url="$(/usr/libexec/PlistBuddy -c 'Print :CoralCrashURL' "$plist" 2>/dev/null || true)"
crash_key="$(/usr/libexec/PlistBuddy -c 'Print :CoralCrashKey' "$plist" 2>/dev/null || true)"
[[ "$crash_url" =~ ^https://[a-z0-9]+\.supabase\.co$ && "$crash_key" == sb_publishable_* ]] \
  || fail "no crash report relay in the app; make terminal/Config/Relay.local.xcconfig (or app/Config/ in the monorepo)"
[[ -f "$app/Contents/Library/LaunchAgents/app.usecoral.Terminal.pty-host.plist" ]] \
    || fail "the app doesn't carry the release session host agent"
# The helpers are what the host and the app check each other by (HostIdentity): our team, their own identifier, the
# hardened runtime, every one of them signed for Developer ID like the app.
check_helper() {
    local path="$app/Contents/Helpers/$1" identifier="$2" info
    [[ -x "$path" ]] || fail "Helpers/$1 is missing"
    info="$(codesign -dvv "$path" 2>&1)"
    grep -q "^Identifier=$identifier\$" <<<"$info" || fail "Helpers/$1 isn't signed as $identifier"
    grep -q "^TeamIdentifier=$team\$" <<<"$info" || fail "Helpers/$1 isn't signed by team $team"
    grep -q "^Authority=Developer ID Application" <<<"$info" || fail "Helpers/$1 isn't signed for Developer ID"
    grep -q "flags=.*runtime" <<<"$info" || fail "Helpers/$1 doesn't have the hardened runtime"
}
check_helper coral-pty-host app.usecoral.Terminal.pty-host
check_helper coral-terminal app.usecoral.Terminal.face
check_helper coral-hook coral-hook

# V1.6 security audit: the Parts runners run the person's mods and Coral's own pieces apart. Both or neither; each
# signed like the helpers, and with App Sandbox and nothing else (no get-task-allow, no test rights). Export re-signs
# nested code, so this is read from the app that ships.
check_runner() {
    local path="$app/Contents/XPCServices/$1.xpc" identifier="$2" info
    info="$(codesign -dvv "$path" 2>&1)"
    grep -q "^Identifier=$identifier\$" <<<"$info" || fail "XPCServices/$1 isn't signed as $identifier"
    grep -q "^TeamIdentifier=$team\$" <<<"$info" || fail "XPCServices/$1 isn't signed by team $team"
    grep -q "^Authority=Developer ID Application" <<<"$info" || fail "XPCServices/$1 isn't signed for Developer ID"
    grep -q "flags=.*runtime" <<<"$info" || fail "XPCServices/$1 doesn't have the hardened runtime"
    codesign -d --entitlements - --xml "$path" 2>/dev/null | python3 -I -c 'import plistlib, sys
d = plistlib.loads(sys.stdin.buffer.read())
sys.exit(0 if d == {"com.apple.security.app-sandbox": True} else 1)' \
        || fail "XPCServices/$1 has entitlements other than App Sandbox alone"
}
runners=0
for runner in coral-parts coral-parts-own; do [[ -d "$app/Contents/XPCServices/$runner.xpc" ]] && runners=$((runners + 1)); done
if ((runners == 2)); then
    check_runner coral-parts app.usecoral.Terminal.parts
    check_runner coral-parts-own app.usecoral.Terminal.parts-own
else
    # Make it yours ships (V1.6, 2026-12-04): a release without both runners would lose every person's mods.
    fail "the app carries $runners Parts runners of two: Coral's own pieces and the person's mods must run apart, and both ship"
fi

# The DMG isn't codesigned (no Developer ID identity in the keychain): the app inside is notarized and stapled, and
# Sparkle checks the DMG against its EdDSA signature. The app on the left, Applications on the right, over
# terminal/tools/dmg (Figma: Coral Terminal · First run › 1 · Install window; tools/dmg/make-background.swift draws it,
# and its positions must match the two below). Finder writes
# the layout, so the first run asks to let your terminal control Finder. The bounds add 28 pt for the title bar.
step "Building the DMG"
dmg="$out/CoralTerminal-$release.dmg"
staging="$work/dmg"
rw_dmg="$work/CoralTerminal-rw.dmg"
volume="$app_name"
rm -rf "$staging" "$rw_dmg"
mkdir -p "$staging/.background"
ditto "$app" "$staging/$app_name.app"
ln -s /Applications "$staging/Applications"
tiffutil -cathidpicheck "$terminal/tools/dmg/background.png" "$terminal/tools/dmg/background@2x.png" \
    -out "$staging/.background/background.tiff" 2>/dev/null
[[ ! -d "/Volumes/$volume" ]] || fail "/Volumes/$volume is already mounted; eject it first"
hdiutil create -volname "$volume" -srcfolder "$staging" -ov -format UDRW -fs HFS+ "$rw_dmg" -quiet
mount_dir="/Volumes/$volume"
hdiutil attach "$rw_dmg" -readwrite -noverify -noautoopen -quiet
osascript <<OSA || { hdiutil detach "$mount_dir" -quiet || true; fail "Finder couldn't lay out the DMG window (allow Automation for Finder)"; }
tell application "Finder"
    repeat 20 times
        if exists disk "$volume" then exit repeat
        delay 0.5
    end repeat
    tell disk "$volume"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {200, 120, 860, 548}
        set opts to the icon view options of container window
        set arrangement of opts to not arranged
        set icon size of opts to 128
        set text size of opts to 13
        set background picture of opts to file ".background:background.tiff"
        set position of item "$app_name.app" of container window to {165, 200}
        set position of item "Applications" of container window to {495, 200}
        update without registering applications
        delay 1
        close
    end tell
end tell
OSA
for _ in {1..20}; do [[ -f "$mount_dir/.DS_Store" ]] && break; sleep 0.5; done
[[ -f "$mount_dir/.DS_Store" ]] || { hdiutil detach "$mount_dir" -quiet || true; fail "Finder didn't save the DMG layout"; }
chmod -Rf go-w "$mount_dir" || true
sync
hdiutil detach "$mount_dir" -quiet
hdiutil convert "$rw_dmg" -format UDZO -imagekey zlib-level=9 -ov -o "$dmg" -quiet
rm -f "$rw_dmg"

# Signs the DMG with Coral Terminal's EdDSA key in the login keychain (account "coral-terminal").
step "Writing the Sparkle appcast"
generate_appcast="$derived/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast"
[[ -x "$generate_appcast" ]] || fail "generate_appcast not found at $generate_appcast"
appcast_dir="$work/appcast"
mkdir -p "$appcast_dir"
cp "$dmg" "$appcast_dir/"
# generate_appcast pairs an .html file with the archive of the same basename and embeds it as the notes.
notes --html > "$appcast_dir/$(basename "${dmg%.dmg}").html"
"$generate_appcast" --account "$sparkle_account" --download-url-prefix "$download_prefix" --embed-release-notes \
    --full-release-notes-url "https://usecoral.app/log#terminal-$version" -o "$out/appcast.xml" "$appcast_dir"
grep -q 'sparkle:edSignature' "$out/appcast.xml" || fail "appcast.xml has no EdDSA signature"
grep -q '<description>' "$out/appcast.xml" || fail "appcast.xml has no release notes (<description>)"
# The feed must verify with the key the app carries, or every installed copy refuses the update.
public_key="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$plist")"
[[ "$("$derived/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys" --account "$sparkle_account" -p)" == "$public_key" ]] \
    || fail "the keychain's \"$sparkle_account\" key isn't the one the app carries (SUPublicEDKey)"

step "Done: $app_name $version ($build)"
echo "   App:      $app"
echo "   DMG:      $dmg"
echo "   Appcast:  $out/appcast.xml"
echo
echo "Next, by hand (terminal/README-release.md):"
echo "   1. Upload CoralTerminal-$release.dmg to ${download_prefix}, never over an existing file"
echo "   2. Upload appcast.xml as terminal/appcast.xml (60 s cache), the only file that is ever overwritten"
