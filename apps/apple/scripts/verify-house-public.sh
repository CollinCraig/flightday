#!/bin/bash
# One coordinator-granted slot only. Six serial builds, then one unsigned Public iOS archive.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
for track in public house; do
  for platform in ios tv mac; do
    TRACK="$track" OW_DERIVED="$HOME/Library/Developer/FlightDayDD/$platform" bash scripts/build.sh "$platform"
    case "$platform" in ios) product='Release-iphonesimulator/FlightDay.app';; tv) product='Release-appletvsimulator/FlightDayTV.app';; mac) product='Release/Flight Day.app';; esac
    if [ "$track" = house ]; then product="${product/Release/House}"; fi
    python3 scripts/check-build-track.py "$HOME/Library/Developer/FlightDayDD/$platform/Build/Products/$product" --track "$track"
  done
done
TRACK=public xcodebuild -jobs 2 -project FlightDay.xcodeproj -scheme FlightDay \
  -destination 'generic/platform=iOS' -configuration Release \
  -derivedDataPath "$HOME/Library/Developer/FlightDayDD/ios" \
  -archivePath "$PWD/build/FE-A13/Public.xcarchive" \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS= CODE_SIGNING_ALLOWED=NO archive >build/FE-A13/public-archive.log 2>&1
python3 scripts/check-build-track.py build/FE-A13/Public.xcarchive --track public
