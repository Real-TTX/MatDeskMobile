#!/bin/bash
# From the PC (Git Bash): copies ios/ of MatDeskMobile to the Mac (MAC_HOST, default mac-mini; MAC_DIR, default /Volumes/Data/Development/MatDeskMobile/ios: the
# second disk, the internal one is small) and runs scripts/build.sh there with the same arguments. MATKIT_LOCAL=1 copies the checkout of MatKit beside this
# repository there too and builds with it instead of MatKit's tag.
#   scripts/mac.sh package     the desk host (Packages/DeskHost) with swift test
#   scripts/mac.sh test        the unit tests of the app in the simulator (TEST_ONLY=<Class>/<test> for one)
#   scripts/mac.sh screenshots the screenshot tour (scripts/build.sh); scripts/mac.sh fetch-screenshots copies its pictures into build/screenshots here
#   scripts/mac.sh build | archive
#   scripts/mac.sh testflight  signed and uploaded to TestFlight (docs/RELEASE.md; one upload at a time on the Mac, for all app repositories)
set -euo pipefail
cd "$(dirname "$0")/.."
host=${MAC_HOST:-mac-mini}
dir=${MAC_DIR:-/Volumes/Data/Development/MatDeskMobile/ios}

if [ "${1:-}" = "fetch-screenshots" ]; then
  mkdir -p build/screenshots
  ssh "$host" "cd $dir/build/screenshots && tar -cf - *.png \$(find . -maxdepth 1 -name '*.txt')" | tar -xf - -C build/screenshots
  ls build/screenshots
  exit 0
fi

# the sources only (what the Mac builds is its own: build/, the .xcodeproj, .build); folders removed here go there too
tar --exclude=./.git --exclude=./build --exclude=.build --exclude='*.xcodeproj' --exclude=.DS_Store -czf - . \
  | ssh "$host" "mkdir -p $dir && cd $dir && rm -rf App Broadcast Resources Shared Tests UITests Packages scripts project.yml matkit-local.yml && tar -xzf -"

if [ -n "${MATKIT_LOCAL:-}" ] && [ "$MATKIT_LOCAL" != false ]; then
  [ -f ../../MatKit/Package.swift ] || { echo "MATKIT_LOCAL: no MatKit in ../../MatKit" >&2; exit 1; }
  tar -C ../../MatKit --exclude=./.git --exclude=./.build --exclude=./build -czf - . \
    | ssh "$host" "mkdir -p $dir/../../MatKit && cd $dir/../../MatKit && rm -rf Sources Tests Package.swift && tar -xzf -"
fi

env_vars=""
for name in $(compgen -v | grep -E '^(QUICKDESK_|SCREENSHOT_|SIM_UDID$|SIM_KEEP$|MATKIT_LOCAL$|TEST_ONLY$)'); do
  if [ -n "${!name:-}" ]; then
    env_vars+="$name=$(printf '%q' "${!name}") "
  fi
done

ssh "$host" "cd $dir && $env_vars bash scripts/build.sh $*"
