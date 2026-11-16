#!/bin/sh
# Launch the ad-hoc Mac build (scripts/build.sh mac), capture its window into ./screenshots and quit it.
#   scripts/mac-shot.sh <shot-name> [omarchywall:// url] [wait-seconds]
# The house address and tokens are passed from ~/.config/omarchy-wall when present; they are never printed.
set -u
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
. ./scripts/local-config.sh
# The development-signed build (scripts/build.sh mac-signed) is preferred: an ad-hoc build waits for a consent prompt at
# launch that nobody can answer while the Mac is locked.
BIN="build/DerivedDataSigned/Build/Products/Debug/Flight Day.app/Contents/MacOS/Flight Day"
[ -x "$BIN" ] || BIN="build/DerivedData/Build/Products/Debug/Flight Day.app/Contents/MacOS/Flight Day"
[ -x "$BIN" ] || { echo "build first: scripts/build.sh mac-signed (or mac)"; exit 1; }
NAME="${1:-mac}"; URL="${2:-}"; WAIT="${3:-14}"
mkdir -p screenshots
pkill -f "Products/Debug/Flight Day.app/Contents/MacOS/Flight Day" 2>/dev/null
launch() {   # $1 = extra environment, e.g. "OW_SNAPSHOT=…"
  (
    export OMARCHY_CAPTURE_READ_ONLY=1
    if [ "${FD_ONBOARDING:-}" = 1 ]; then
      export FD_ONBOARDING_FAKE=1
      unset OMARCHY_HA_URL OMARCHY_HA_TOKEN OMARCHY_HA_TOKEN_FILE OMARCHY_WALLHUB_URL OMARCHY_WALLHUB_TOKEN OMARCHY_PREFS_TOKEN_FILE
    elif [ "${OW_USE_KEYCHAIN:-}" = 1 ]; then
      unset OMARCHY_HA_URL OMARCHY_HA_TOKEN OMARCHY_WALLHUB_URL OMARCHY_WALLHUB_TOKEN
    else
      export OMARCHY_HA_URL="${OMARCHY_HA_URL:-http://homeassistant.local:8123}" OMARCHY_WALLHUB_URL="${OMARCHY_WALLHUB_URL:-}"
      [ -r "$HOME/.config/omarchy-wall/ha.token" ] && export OMARCHY_HA_TOKEN="$(cat "$HOME/.config/omarchy-wall/ha.token")"
      [ -r "$HOME/.config/omarchy-wall/prefs.token" ] && export OMARCHY_WALLHUB_TOKEN="$(cat "$HOME/.config/omarchy-wall/prefs.token")"
    fi
    [ -n "$URL" ] && export OW_OPEN="$URL"
    for kv in ${OW_ENV:-} $1; do export "$kv"; done
    "$BIN" >/dev/null 2>&1 &
  )
}
wait_s() { n=0; while [ "$n" -lt "$1" ]; do sleep 1; n=$((n+1)); done; }

# With the display asleep or the Mac locked no window can be captured: render off screen instead (no globe in that picture).
if [ "${OW_OFFSCREEN:-}" = 1 ] || ioreg -n Root -d1 -a 2>/dev/null | grep -A1 CGSSessionScreenIsLocked | grep -q true; then
  rm -f "screenshots/$NAME.png"
  launch "OW_SNAPSHOT=$PWD/screenshots/$NAME.png OW_SNAPSHOT_WAIT=$WAIT OW_SNAPSHOT_SIZE=${OW_SIZE:-1440x900}"
  wait_s $((WAIT + 4))
  pkill -f "Products/Debug/Flight Day.app/Contents/MacOS/Flight Day" 2>/dev/null
  if [ -s "screenshots/$NAME.png" ]; then
    echo "screenshots/$NAME.png (off-screen render)"
    exit 0
  fi
  echo "no picture written"
  exit 1
fi

rm -f "screenshots/$NAME.png"
launch ""
wait_s "$WAIT"
mkdir -p build
cat > build/.win.swift <<'SWIFT'
import CoreGraphics
import Foundation
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
for w in list where (w[kCGWindowOwnerName as String] as? String) == "Flight Day" {
    let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
    if (b["Height"] as? Double ?? 0) > 300 { print(w[kCGWindowNumber as String] as? Int ?? 0); break }
}
SWIFT
WID=$(swift build/.win.swift 2>/dev/null)
if [ -n "$WID" ]; then screencapture -x -o -l "$WID" "screenshots/$NAME.png" && echo "screenshots/$NAME.png"; else echo "no window found"; fi
pkill -f "Products/Debug/Flight Day.app/Contents/MacOS/Flight Day" 2>/dev/null
if [ ! -s "screenshots/$NAME.png" ]; then echo "no picture written"; exit 1; fi
exit 0
