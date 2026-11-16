#!/bin/bash
# Build serially. Requires the coordinator's MacBook build slot.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
. ./scripts/build-track.sh
. ./scripts/local-config.sh
IPHONE="${OW_IPHONE:-iPhone 18 Pro}"
TV="${OW_TV:-Apple TV 4K (4th generation) (at 1080p)}"
WATCH="${OW_WATCH:-Apple Watch Series 12 (46mm)}"
python3 scripts/link-demo-fixture.py
# Regenerate so config, resources and source registration match project.yml.
xcodegen generate
mkdir -p build/logs
build() {
  local scheme="$1" dest="$2" derived="$3"; shift 3
  local log="build/logs/${scheme}-$(date +%Y%m%d-%H%M%S)-$$.log" result=0
  if xcodebuild -project FlightDay.xcodeproj -scheme "$scheme" -destination "$dest" -configuration "$FD_CONFIGURATION" "SWIFT_ACTIVE_COMPILATION_CONDITIONS=$FD_SWIFT_CONDITIONS" \
    -derivedDataPath "$derived" -skipPackagePluginValidation -jobs 2 -quiet "$@" build >"$log" 2>&1; then
    printf 'PASS %s; log: %s\n' "$scheme" "$log"
  else
    result=$?
    printf 'FAIL %s (%s); private log: %s\n' "$scheme" "$result" "$log" >&2
  fi
  return "$result"
}
case "${1:-all}" in
 ios) build FlightDay "platform=iOS Simulator,name=$IPHONE" "${OW_DERIVED:-./build/DerivedData/$TRACK}" ;;
 mac) build FlightDayMac "platform=macOS" "${OW_DERIVED:-./build/DerivedData/$TRACK}" CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= OMARCHY_APP_GROUP= OMARCHY_KEYCHAIN_GROUP= "CODE_SIGN_ENTITLEMENTS=$PWD/scripts/adhoc-mac.entitlements" ;;
 mac-signed)
  : "${APPLE_DEVELOPMENT_TEAM:?Configure Config/Local.xcconfig or APPLE_DEVELOPMENT_TEAM}"
  : "${ASC_KEY_ID:?Configure ASC_KEY_ID}" "${ASC_ISSUER:?Configure ASC_ISSUER}"
  KEY="${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8}"
  build FlightDayMac "platform=macOS" "${OW_DERIVED:-./build/DerivedDataSigned/$TRACK}" \
    "DEVELOPMENT_TEAM=$APPLE_DEVELOPMENT_TEAM" -allowProvisioningUpdates \
    -authenticationKeyPath "$KEY" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER" ;;
 tv) build FlightDayTV "platform=tvOS Simulator,name=$TV" "${OW_DERIVED:-./build/DerivedData/$TRACK}" ;;
 watch) build FlightDayWatch "platform=watchOS Simulator,name=$WATCH" "${OW_DERIVED:-./build/DerivedData/$TRACK}" ;;
 all) "$0" ios; "$0" mac; "$0" tv; "$0" watch ;;
 *) echo 'usage: build.sh ios|mac|mac-signed|tv|watch|all'; exit 2 ;;
esac
