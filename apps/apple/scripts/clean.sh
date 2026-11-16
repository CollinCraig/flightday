#!/bin/sh
# Remove what this project created on this Mac. Never touches anything else.
#   scripts/clean.sh               ./build (project DerivedData + archives), the package's .build, and Omarchy Wall in the simulators
#   scripts/clean.sh --erase-sims  …and also erase the four stock simulators it ran in (frees their data; they stay installed)
# Simulator runtimes and the simulators themselves came with Xcode, not this project, so they are left alone.
set -u
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
echo "before: $(df -h / | tail -1 | awk '{print $4}') free"
rm -rf build FlightDayCore/.build
SIMS="${OW_IPHONE:-iPhone 18 Pro}|${OW_IPAD:-iPad Pro 13-inch (M5)}|${OW_TV:-Apple TV 4K (4th generation) (at 1080p)}|${OW_WATCH:-Apple Watch Series 12 (46mm)}"
echo "$SIMS" | tr '|' '\n' | while read -r dev; do
  xcrun simctl shutdown "$dev" 2>/dev/null
  if [ "${1:-}" = "--erase-sims" ]; then
    xcrun simctl erase "$dev" 2>/dev/null && echo "erased $dev"
  else
    xcrun simctl boot "$dev" 2>/dev/null
    for id in com.collincraig.omarchywall com.collincraig.omarchywall.watchkitapp \
              com.collincraig.omarchywall.captures.xctrunner com.collincraig.omarchywall.watchkitapp.captures.xctrunner; do
      xcrun simctl uninstall "$dev" "$id" 2>/dev/null
    done
    xcrun simctl shutdown "$dev" 2>/dev/null
  fi
done
# The Mac app installed in /Applications (and its settings) is left alone — it is a real install, not a build product.
echo "after:  $(df -h / | tail -1 | awk '{print $4}') free"
