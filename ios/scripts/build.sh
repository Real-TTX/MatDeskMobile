#!/bin/bash
# Runs on the Mac (in ios/ of MatDeskMobile): generates the Xcode project and builds or tests QuickDesk.
# MATKIT_LOCAL=1 builds with the checkout ../../MatKit (the folder beside this repository) instead of MatKit's tag (project.yml).
#   scripts/build.sh package     swift test of the desk host (Packages/DeskHost, on macOS)
#   scripts/build.sh build       the app and its broadcast extension for the simulator
#   scripts/build.sh test        the unit tests of the app in the simulator (TEST_ONLY=<Class>/<test>)
#   scripts/build.sh archive     the app as it ships, unsigned (Release, generic iOS device) - proves the extension builds for a device
#   scripts/build.sh testflight  signed and uploaded to TestFlight (scripts/testflight.sh, docs/RELEASE.md)
# SIM_UDID picks a simulator; else the newest iPhone Pro Max, shut down again when this run booted it (SIM_KEEP=1 keeps it).
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

app=QuickDesk

# the upload has its own script (signing keychain, lock across the repositories of the apps)
[ "${1:-}" = testflight ] && exec bash scripts/testflight.sh testflight

command -v xcodegen >/dev/null || { echo "xcodegen is missing (~/bin on the Mac mini)" >&2; exit 1; }
[ -f "Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" ] || { echo "the icon is missing: node tools/icon-system/render.mjs MatDesk <dir> (Matthix.Apps)" >&2; exit 1; }

export MATKIT_LOCAL=${MATKIT_LOCAL:-false}
if [ "$MATKIT_LOCAL" != false ]; then
  [ -f ../../MatKit/Package.swift ] || { echo "MATKIT_LOCAL: no MatKit in ../../MatKit" >&2; exit 1; }
  MATKIT_LOCAL=true
fi

simulator() {
  if [ -n "${SIM_UDID:-}" ]; then echo "$SIM_UDID"; return; fi
  local list runtime devices line
  list=$(xcrun simctl list devices available)
  runtime=$(echo "$list" | grep -E '^-- iOS [0-9.]+ --$' | tail -1)
  devices=$(echo "$list" | awk -v rt="$runtime" '/^-- /{on=($0==rt); next} on && /^ +iPhone/')
  line=$(echo "$devices" | grep -E "iPhone [0-9]+ Pro Max \\(" | head -1)
  [ -n "$line" ] || line=$(echo "$devices" | head -1)
  echo "$line" | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/'
}

shut_down_after() {
  if [ -z "${SIM_KEEP:-}" ] && ! xcrun simctl list devices | grep -qF "($1) (Booted)"; then
    trap "xcrun simctl shutdown $1 2>/dev/null || true" EXIT
  fi
}

pretty() {
  if command -v xcbeautify >/dev/null; then xcbeautify --quiet; else grep -E 'error:|warning: .*\.swift|\*\* .* \*\*|Test Case .* (passed|failed)|Executed [0-9]+ test' || true; fi
}

xcode() {
  set -o pipefail
  xcodebuild -project $app.xcodeproj -derivedDataPath build/dd "$@" 2>&1 | tee build/xcodebuild.log | pretty
}

# On the second disk a simulator process that opens the object files makes macOS ask on the screen (nobody answers over SSH): no debug symbols there
quiet_symbols=()
case "$PWD" in /Volumes/*) quiet_symbols=(GCC_GENERATE_DEBUGGING_SYMBOLS=NO) ;; esac

mkdir -p build
case "${1:-test}" in
  package)
    # QUICKDESK_LIVE_SERVER (e.g. https://desk.matcloud.info): LiveTests registers and attaches there too
    set +e
    (cd Packages/DeskHost && env QUICKDESK_LIVE_SERVER="${QUICKDESK_LIVE_SERVER:-}" swift test 2>&1) | tee build/swift-test.log | grep -E 'error:|Test Suite .* (passed|failed)|Executed|live desk id'
    status=${PIPESTATUS[0]}
    set -e
    exit "$status"
    ;;
  build)
    xcodegen generate --quiet
    udid=$(simulator)
    if [ -n "$udid" ]; then dest="id=$udid"; else dest="generic/platform=iOS Simulator"; fi
    xcode -scheme "$app" -destination "$dest" ${quiet_symbols[@]+"${quiet_symbols[@]}"} build
    ;;
  test)
    xcodegen generate --quiet
    udid=$(simulator)
    shut_down_after "$udid"
    xcode -scheme "$app" -destination "id=$udid" ${TEST_ONLY:+-only-testing:${app}Tests/$TEST_ONLY} -collect-test-diagnostics never ${quiet_symbols[@]+"${quiet_symbols[@]}"} test
    ;;
  archive)
    xcodegen generate --quiet
    rm -rf build/$app.xcarchive
    xcode -scheme "$app" -destination "generic/platform=iOS" -archivePath build/$app.xcarchive \
      CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO archive
    appdir="build/$app.xcarchive/Products/Applications/$app.app"
    [ -d "$appdir/PlugIns/QuickDeskBroadcast.appex" ] || { echo "the broadcast extension is not in the app" >&2; exit 1; }
    /usr/libexec/PlistBuddy -c 'Print :NSExtension:NSExtensionPointIdentifier' "$appdir/PlugIns/QuickDeskBroadcast.appex/Info.plist"
    du -sh "$appdir" "$appdir/PlugIns/QuickDeskBroadcast.appex"
    ;;
  *)
    echo "unknown: $1" >&2
    exit 2
    ;;
esac
