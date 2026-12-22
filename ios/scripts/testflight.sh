#!/bin/bash
# Runs on the Mac (from the PC: scripts/mac.sh archive | testflight): QuickDesk as it ships, in Release.
# One upload at a time on the Mac, for every app repository: the lock ~/.appstoreconnect/testflight.lock (a folder with the pid in it).
#   archive      an unsigned Release archive and a look at what it holds (the privacy manifests, one build number, no DEBUG hook):
#                needs no account – run it before an upload, and after a change of project.yml
#   testflight   the same signed (automatic signing through the API key of App Store Connect, no certificate by hand) and uploaded
#                to TestFlight; App Store Connect takes some 5–15 minutes before the build shows in TestFlight
# Needs once for testflight (docs/RELEASE.md):
#   - the Apple Developer Program; the app in App Store Connect with its bundle ID (info.schmoldt.quickdesk) and the identifier of the extension (info.schmoldt.quickdesk.broadcast),
#     both with the app group group.info.schmoldt.quickdesk (in the portal by hand: the API cannot assign app groups)
#   - a team key of the App Store Connect API (Users and Access → Integrations → App Store Connect API, role Admin: it makes the
#     certificates and registers the identifiers) as ~/.appstoreconnect/private_keys/AuthKey_<KEYID>.p8 – only there (chmod 600), never in the repo, a log or a chat
#   - ~/.appstoreconnect/matmobile.env with TEAM_ID=… and ASC_ISSUER_ID=… (ASC_KEY_ID only with two keys there): ids, no secret
# BUILD_NUMBER sets the build; else the time in UTC as <yyyymmdd>.<hhmm> without leading zeros (20261209.930) – rising with every upload.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
mode=${1:-testflight}
app=QuickDesk
asc=~/.appstoreconnect

case "$mode" in archive|testflight) ;; *) echo "unknown: $mode (archive or testflight)" >&2; exit 2 ;; esac
command -v xcodegen >/dev/null || { echo "xcodegen is missing: brew install xcodegen (or its release in ~/bin)" >&2; exit 1; }
icon=Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png
[ -f "$icon" ] || { echo "$icon is missing (CLAUDE.md: the icon of MatDesk)" >&2; exit 1; }

# one testflight at a time on this Mac – also across the repositories of the apps (they share the keychain of the builds and the key)
lock=$asc/testflight.lock
release_lock() { [ -n "${locked:-}" ] && rm -f "$lock/pid" "$lock/app" && rmdir "$lock" 2>/dev/null; true; }
take_lock() {
  mkdir -p "$asc"
  if ! mkdir "$lock" 2>/dev/null; then
    other=$(cat "$lock/pid" 2>/dev/null || true)
    if [ -n "$other" ] && kill -0 "$other" 2>/dev/null; then
      echo "another testflight runs on this Mac (pid $other, $(cat "$lock/app" 2>/dev/null)): wait for it" >&2; exit 1
    fi
    # left by a run that was killed: its keychain list is put back by the next run's build_keychain, its lock taken over
    echo "taking over the lock of a run that is gone (pid ${other:-?})" >&2
  fi
  echo $$ > "$lock/pid"; echo "$app" > "$lock/app"; locked=1
  trap release_lock EXIT
}

stamp=$(date -u +%Y%m%d%H%M)
build=${BUILD_NUMBER:-${stamp:0:8}.$((10#${stamp:8:4}))}

# xcodebuild into a log; on a failure its errors and its end
run() {
  local log=$1; shift
  if ! xcodebuild "$@" > "$log" 2>&1; then
    grep -E 'error:|\*\* .* FAILED \*\*|No profiles|No signing certificate|requires a provisioning profile' "$log" | sort -u | head -30 >&2 || true
    tail -15 "$log" >&2
    echo "failed – the whole output: $log" >&2
    exit 1
  fi
}

# Over SSH the login keychain is locked (nobody is signed in at the Mac) and Xcode keeps the certificates it makes in the default
# keychain: a keychain of the builds with a password of its own (made once, ~/.appstoreconnect/keychain-password – not the Mac's)
# is unlocked, first in the search list and the default while this runs; the list and the default of before come back at the end.
build_keychain() {
  local name=matmobile-build.keychain line
  kc=~/Library/Keychains/$name-db
  if [ ! -s "$asc/keychain-password" ]; then (umask 077; openssl rand -hex 24 > "$asc/keychain-password"); fi
  kc_pw=$(cat "$asc/keychain-password")
  [ -f "$kc" ] || security create-keychain -p "$kc_pw" "$name"
  security unlock-keychain -p "$kc_pw" "$kc"
  security set-keychain-settings -lut 7200 "$kc"
  old_default=$(security default-keychain -d user | sed -E 's/^ *"(.*)"$/\1/')
  old_list=()
  while read -r line; do
    line=$(echo "$line" | sed -E 's/^ *"(.*)"$/\1/')
    [ "$line" = "$kc" ] || old_list+=("$line")
  done < <(security list-keychains -d user)
  trap 'security default-keychain -d user -s "$old_default"; security list-keychains -d user -s "${old_list[@]}"; release_lock' EXIT
  security list-keychains -d user -s "$kc" "${old_list[@]}"
  security default-keychain -d user -s "$kc"
  # codesign may use the keys without asking (a question nobody sees over SSH is errSecInternalComponent)
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$kc_pw" "$kc" >/dev/null 2>&1 || true
}

bash scripts/check-release.sh QUICKDESK_
xcodegen generate --quiet
rm -rf build/$app.xcarchive build/export
mkdir -p build
archive=(-project $app.xcodeproj -scheme "$app" -configuration Release -destination 'generic/platform=iOS'
         -derivedDataPath build/dd-release -archivePath build/$app.xcarchive CURRENT_PROJECT_VERSION="$build")

if [ "$mode" = archive ]; then
  run build/archive.log archive "${archive[@]}" CODE_SIGNING_ALLOWED=NO
else
  # the folder of the key, readable by this account alone
  mkdir -p "$asc/private_keys" && chmod 700 "$asc" "$asc/private_keys"
  [ -f "$asc/matmobile.env" ] || { echo "missing $asc/matmobile.env (TEAM_ID=…, ASC_ISSUER_ID=…): docs/RELEASE.md" >&2; exit 1; }
  # shellcheck disable=SC1091
  source "$asc/matmobile.env"
  : "${TEAM_ID:?TEAM_ID is missing in $asc/matmobile.env}" "${ASC_ISSUER_ID:?ASC_ISSUER_ID is missing in $asc/matmobile.env}"
  if [ -z "${ASC_KEY_ID:-}" ]; then
    keys=$(ls "$asc"/private_keys/AuthKey_*.p8 "$asc"/AuthKey_*.p8 2>/dev/null || true)
    [ "$(echo "$keys" | grep -c .)" = 1 ] || { echo "put the key as $asc/private_keys/AuthKey_<KEYID>.p8 (with two, ASC_KEY_ID in matmobile.env)" >&2; exit 1; }
    ASC_KEY_ID=$(basename "$keys" .p8); ASC_KEY_ID=${ASC_KEY_ID#AuthKey_}
  fi
  key=$asc/private_keys/AuthKey_$ASC_KEY_ID.p8
  [ -f "$key" ] || key=$asc/AuthKey_$ASC_KEY_ID.p8
  [ -f "$key" ] || { echo "missing $asc/private_keys/AuthKey_$ASC_KEY_ID.p8" >&2; exit 1; }
  take_lock
  auth=(-allowProvisioningUpdates -authenticationKeyPath "$key" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
  build_keychain
  run build/archive.log archive "${archive[@]}" DEVELOPMENT_TEAM="$TEAM_ID" "${auth[@]}"
fi


# what ships: every bundle with its privacy manifest, one build number, none of the DEBUG hooks of the tests
main=build/$app.xcarchive/Products/Applications/$app.app
ext=$main/PlugIns/QuickDeskBroadcast.appex
[ -d "$ext" ] || { echo "the broadcast extension is not in the app" >&2; exit 1; }
bundles=("$main" "$ext")
hooks='QUICKDESK_[A-Z_]+|desk\.example\.invalid'
for bundle in "${bundles[@]}"; do
  [ -f "$bundle/PrivacyInfo.xcprivacy" ] || { echo "no PrivacyInfo.xcprivacy in $bundle" >&2; exit 1; }
  plutil -lint -s "$bundle/PrivacyInfo.xcprivacy"
  [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$bundle/Info.plist")" = "$build" ] || { echo "$bundle is not build $build" >&2; exit 1; }
done
for binary in "$main/$app" "${bundles[@]:1}"; do
  [ -d "$binary" ] && binary="$binary/$(basename "$binary" .appex)"
  # into a file: grep -q ends at the first find, strings dies of the closed pipe, and pipefail makes the find a "nothing found"
  strings -a "$binary" > build/strings.txt
  if grep -qE "$hooks" build/strings.txt; then
    echo "the Release binary $(basename "$binary") reads the test variables of $app: a DEBUG hook outside #if DEBUG" >&2; exit 1
  fi
done
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$main/Info.plist")

if [ "$mode" = archive ]; then
  echo "archive of $app $version ($build) is fine – unsigned, not uploaded"
  exit 0
fi

sed "s/TEAM_ID/$TEAM_ID/" scripts/ExportOptions.plist > build/ExportOptions.plist
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$kc_pw" "$kc" >/dev/null 2>&1 || true
run build/upload.log -exportArchive -archivePath build/$app.xcarchive -exportOptionsPlist build/ExportOptions.plist \
  -exportPath build/export "${auth[@]}"
grep -E 'Upload succeeded|Uploaded|EXPORT SUCCEEDED' build/upload.log | sort -u || true
echo "uploaded $app $version ($build) – in TestFlight once App Store Connect has processed it (some 5–15 minutes)"
