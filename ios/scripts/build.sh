#!/bin/bash
# Runs on the Mac (in ios/ of MatDeskMobile): generates the Xcode project and builds or tests QuickDesk.
# MATKIT_LOCAL=1 builds with the checkout ../../MatKit (the folder beside this repository) instead of MatKit's tag (project.yml).
#   scripts/build.sh package     swift test of the desk host (Packages/DeskHost, on macOS)
#   scripts/build.sh build       the app and its broadcast extension for the simulator
#   scripts/build.sh test        the unit tests of the app in the simulator (TEST_ONLY="<Class>[/<test>] …": only these)
#   scripts/build.sh screenshots the screenshot tour through made-up states (QUICKDESK_DEMO, no server); PNGs in build/screenshots (SCREENSHOT_ONLY="<test> …" runs
#                                only these tests of ScreenshotTests, SCREENSHOT_CLASS=IPadScreenshotTests with SIM_UDID=<an iPad> the ones of the iPad)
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
  if command -v xcbeautify >/dev/null; then xcbeautify --quiet; else grep -E 'error:|\.swift:[0-9]+:[0-9]+: warning: |\*\* .* \*\*|Test Case .* (passed|failed)|Executed [0-9]+ test' || true; fi
}

xcode() {
  set -o pipefail
  local status=0
  xcodebuild -project $app.xcodeproj -derivedDataPath build/dd "$@" 2>&1 | tee build/xcodebuild.log | pretty || status=$?
  # no error and no failed test in it: a simulator that did not start, a package that could not be loaded … – the end of the log says it
  if [ $status != 0 ] && ! grep -qE 'error:|Test Case .* failed' build/xcodebuild.log; then
    echo "-- the end of build/xcodebuild.log:"
    tail -n 40 build/xcodebuild.log | cut -c1-400
  fi
  return $status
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
    only=""
    for one in ${TEST_ONLY:-}; do
      only="$only -only-testing:${app}Tests/$one"
    done
    xcode -scheme "$app" -destination "id=$udid" $only -collect-test-diagnostics never ${quiet_symbols[@]+"${quiet_symbols[@]}"} test
    ;;
  screenshots)
    xcodegen generate --quiet
    udid=$(simulator)
    shut_down_after "$udid"
    rm -rf build/screenshots build/screenshots.xcresult
    mkdir -p build/screenshots
    # SCREENSHOT_* goes to the tests (TEST_RUNNER_)
    for name in $(compgen -v | grep -E '^SCREENSHOT_'); do
      export "TEST_RUNNER_$name=${!name}"
    done
    only=""
    for one in ${SCREENSHOT_ONLY:-}; do
      case "$one" in
        -*) only="$only $one" ;;
        *) only="$only -only-testing:${app}UITests/${SCREENSHOT_CLASS:-ScreenshotTests}/$one" ;;
      esac
    done
    if [ -z "$only" ] && [ -n "${SCREENSHOT_CLASS:-}" ]; then
      only="-only-testing:${app}UITests/$SCREENSHOT_CLASS"
    fi
    # the runner in the simulator writes the pictures: onto the second disk it may not (macOS asks on the screen), so they take the way over /tmp
    shots=$(mktemp -d /tmp/quickdesk-shots.XXXXXX)
    ok=0
    TEST_RUNNER_SCREENSHOT_DIR="$shots" \
    TEST_RUNNER_SCREENSHOT_LANGUAGE="${SCREENSHOT_LANGUAGE:-de}" TEST_RUNNER_SCREENSHOT_LOCALE="${SCREENSHOT_LOCALE:-de_DE}" \
      xcode -scheme "${app}Screenshots" -destination "id=$udid" -resultBundlePath build/screenshots.xcresult \
        $only -collect-test-diagnostics never ${quiet_symbols[@]+"${quiet_symbols[@]}"} test || ok=$?
    cp -R "$shots/." build/screenshots/ && rm -rf "$shots"
    ls build/screenshots
    exit $ok
    ;;
  archive)
    bash scripts/testflight.sh archive
    ;;
  *)
    echo "unknown: $1" >&2
    exit 2
    ;;
esac
