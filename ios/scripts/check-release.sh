#!/bin/bash
# What must not ship, read from the sources – a look into the finished binary does not find it: Swift keeps texts of up to 15 characters in the code itself.
#   1. The hooks of the tests stand inside #if DEBUG: the environment, the launch arguments and the variables of the app (<PREFIX>…).
#   2. Every API with a required reason that the code uses is named in the PrivacyInfo.xcprivacy of its bundle (App Store Connect refuses the build else).
#      The app's manifest answers for everything but the folders with a manifest of their own (an extension); code an extension shares with the app counts
#      for the app only – look at it by hand.
# Runs in ios/, on the Mac and on the PC (Git Bash): scripts/check-release.sh <PREFIX> [<more folders with sources> …]
# scripts/testflight.sh runs it before every archive. The same file in every app repository.
set -uo pipefail
cd "$(dirname "$0")/.."
prefix=${1:?the prefix of the variables of the app is missing (MATDO_ …)}; shift
failed=0

# every Swift file that ships: without the tests, what was built and packages that Xcode fetched
sources() {
  find "$@" \( -name build -o -name .build -o -name Tests -o -name UITests -o -name '*.xcodeproj' \) -prune -o -name '*.swift' -print
}

hooks=$(sources . "$@" | while IFS= read -r file; do
  awk -v file="$file" -v prefix="$prefix" '
    function debug(condition) { return condition ~ /(^|[^!A-Za-z0-9_])(DEBUG([^A-Za-z0-9_]|$)|targetEnvironment\(simulator\))/ }
    function guarded(  i) { for (i = 1; i <= depth; i++) if (on[i]) return 1; return 0 }
    { sub(/\r$/, "") }
    /^[ \t]*#if[ \t(]/ { depth++; on[depth] = debug($0); otherwise[depth] = ($0 ~ /#if[ \t]*!(DEBUG|targetEnvironment\(simulator\))[ \t]*$/); next }
    /^[ \t]*#elseif/ { on[depth] = debug($0); otherwise[depth] = 0; next }
    /^[ \t]*#else/ { on[depth] = otherwise[depth]; next }
    /^[ \t]*#endif/ { depth--; next }
    /^[ \t]*\/\// { next }
    guarded() { next }
    # a variable the simulator sets itself (the model it plays) is none of ours
    /environment\["SIMULATOR_/ { next }
    /ProcessInfo\.processInfo\.(environment|arguments)|CommandLine\.arguments/ || index($0, "\"" prefix) { print file ":" FNR ": " $0 }
  ' "$file"
done)
if [ -n "$hooks" ]; then
  echo "a hook of the tests outside #if DEBUG:" >&2
  echo "$hooks" >&2
  failed=1
fi

# <category> <what names it in the code>
reasons='NSPrivacyAccessedAPICategoryUserDefaults (UserDefaults|@AppStorage|@SceneStorage)
NSPrivacyAccessedAPICategoryFileTimestamp (creationDateKey|contentModificationDate|fileCreationDate|fileModificationDate|FileAttributeKey\.(creation|modification)Date|attributesOfItem|[^A-Za-z.](f|l)?stat\()
NSPrivacyAccessedAPICategorySystemBootTime (systemUptime|mach_absolute_time)
NSPrivacyAccessedAPICategoryDiskSpace (volumeAvailableCapacity|volumeTotalCapacity|systemFreeSize|\.systemSize|statfs\(|statvfs\()
NSPrivacyAccessedAPICategoryActiveKeyboards activeInputModes'
manifests=$(find . \( -name build -o -name .build -o -name '*.xcodeproj' \) -prune -o -name PrivacyInfo.xcprivacy -print)
[ -n "$manifests" ] || { echo "there is no PrivacyInfo.xcprivacy" >&2; failed=1; }
extensions=$(echo "$manifests" | sed 's#/PrivacyInfo.xcprivacy$##' | grep -vE '^\./(Resources|App)$')
# the files the app's own manifest answers for. A function: the bash of macOS (3.2) does not read a case inside $(…)
own() {
  sources . "$@" | while IFS= read -r file; do
    skip=
    for extension in $extensions; do case "$file" in "$extension"/*) skip=1 ;; esac; done
    [ -n "$skip" ] || echo "$file"
  done
}
while IFS= read -r manifest; do
  [ -n "$manifest" ] || continue
  folder=$(dirname "$manifest")
  case "$folder" in
    ./Resources|./App) files=$(own "$@") ;;
    *) files=$(sources "$folder") ;;
  esac
  [ -n "$files" ] || continue
  while read -r category pattern; do
    grep -q "$category" "$manifest" && continue
    used=$(echo "$files" | tr '\n' '\0' | xargs -0 grep -HnE "$pattern" 2>/dev/null | grep -vE '^[^:]*:[0-9]+:[[:space:]]*//' | head -3)
    [ -n "$used" ] || continue
    echo "$manifest does not name $category, but the code uses it:" >&2
    echo "$used" | cut -c1-200 >&2
    failed=1
  done <<< "$reasons"
done <<< "$manifests"

[ $failed = 0 ] && echo "nothing of the tests ships, every API with a required reason is named"
exit $failed
