#!/bin/bash
# The raw pictures of the App Store: UITests/StoreScreenshotTests on an iPhone Pro Max and an iPad Pro 13" of their own (made here, deleted afterwards), side by side, with a tidy
# status bar, in made-up states (QUICKDESK_DEMO, no server). Runs on the Mac, in ios/; the pictures land in build/store.
#   scripts/store-shots.sh build            builds the app and its tests once
#   scripts/store-shots.sh shoot de|en      takes the pictures in that language; STORE_ONLY="<test> …" only these, STORE_DEVICES=ipad only there; STORE_KEEP=1 keeps the simulators for the next run (a new one is busy with itself for minutes)
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
app=QuickDesk class=StoreScreenshotTests prefix=QUICKDESK_
mkdir -p build/store
if [ "$1" = build ]; then
  export MATKIT_LOCAL=${MATKIT_LOCAL:-false}
  xcodegen generate --quiet
  xcodebuild -project $app.xcodeproj -derivedDataPath build/dd -scheme ${app}Screenshots -destination "generic/platform=iOS Simulator" ARCHS=arm64 \
    GCC_GENERATE_DEBUGGING_SYMBOLS=NO build-for-testing > build/store-build.log 2>&1 || { grep -E 'error:' build/store-build.log | sort -u | head -20 >&2; tail -5 build/store-build.log >&2; exit 1; }
  echo built; exit 0
fi

language=$2 locale=de_DE
[ "$language" = en ] && locale=en_GB
# simulators lie on the internal disk; when it was full, pictures were lost and the simulator service hung for everybody (26.12.2026)
free=$(df -g /System/Volumes/Data | awk 'NR==2 { print $4 }')
[ "$free" -ge 6 ] || { echo "only $free GB free on the internal disk" >&2; exit 1; }
run=$(ls -t build/dd/Build/Products/${app}Screenshots*.xctestrun | head -1)
runtime=$(xcrun simctl list runtimes | grep -E '^iOS ' | tail -1 | sed -E 's/.* - (com\.apple[^ ]*).*/\1/')
type_of() { xcrun simctl list devicetypes | grep -E "$1" | tail -1 | sed -E 's/.*\((com\.apple[^)]*)\)$/\1/'; }
for name in $(compgen -v | grep -E "^$prefix"); do export "TEST_RUNNER_$name=${!name}"; done

lane() {
  local device=$1 type udid shots log ok=0 only=()
  if [ "$device" = iphone ]; then type=$(type_of '^iPhone [0-9]+ Pro Max \(com'); else type=$(type_of '^iPad Pro 13-inch \(M[0-9]+\) \(com'); fi
  udid=$(xcrun simctl list devices | grep -F "$app store $device (" | head -1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/' || true)
  [ -n "$udid" ] || udid=$(xcrun simctl create "$app store $device" "$type" "$runtime")
  xcrun simctl shutdown "$udid" 2>/dev/null || true
  # the status bar shows the date in the language of the device: set before its first real start
  xcrun simctl boot "$udid" && xcrun simctl bootstatus "$udid" > /dev/null
  xcrun simctl spawn "$udid" defaults write -g AppleLanguages -array "${locale/_/-}"
  xcrun simctl spawn "$udid" defaults write -g AppleLocale "$locale"
  xcrun simctl shutdown "$udid" && xcrun simctl boot "$udid" && xcrun simctl bootstatus "$udid" > /dev/null
  xcrun simctl status_bar "$udid" override --time 9:41 --batteryState discharging --batteryLevel 100 --operatorName "" --dataNetwork wifi --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4
  shots=$(mktemp -d /tmp/store-shots.XXXXXX) log=build/store-$device-$language.log
  if [ -n "${STORE_ONLY:-}" ]; then for one in $STORE_ONLY; do only+=("-only-testing:${app}UITests/$class/$one"); done; else only=("-only-testing:${app}UITests/$class"); fi
  TEST_RUNNER_SCREENSHOT_CLASS=$class TEST_RUNNER_SCREENSHOT_DIR="$shots" TEST_RUNNER_SCREENSHOT_LANGUAGE=$language TEST_RUNNER_SCREENSHOT_LOCALE=$locale \
    xcodebuild test-without-building -xctestrun "$run" -destination "id=$udid" "${only[@]}" -collect-test-diagnostics never > "$log" 2>&1 || ok=1
  echo "$device $language: $(grep -E 'Executed [0-9]+ test' "$log" | tail -1)"
  grep -E 'error: -' "$log" | cut -c1-260 | sort -u | head -8 || true
  cp "$shots"/* build/store/ 2>/dev/null || true
  rm -rf "$shots"
  xcrun simctl shutdown "$udid" 2>/dev/null || true
  [ -n "${STORE_KEEP:-}" ] || xcrun simctl delete "$udid"
  return $ok
}

ok=0 lanes=()
for device in ${STORE_DEVICES:-iphone ipad}; do lane "$device" & lanes+=($!); done
for one in "${lanes[@]}"; do wait "$one" || ok=1; done
ls build/store | tr '\n' ' '
exit $ok
