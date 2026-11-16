#!/bin/bash
# Archive a platform and send it to TestFlight.
#   scripts/testflight.sh ios|mac|tv [upload|export]      (default: upload)
# "export" only produces the signed .ipa/.pkg under build/export/<platform> (useful before the app record exists).
# Signing and upload use the App Store Connect API key: ASC_KEY_ID, ASC_ISSUER and
# ~/.appstoreconnect/private_keys/AuthKey_<ASC_KEY_ID>.p8 (the key file is only passed to xcodebuild by path).
# The build number is the current time (YYYYMMDDHHMM) unless BUILD is set, so every upload is higher than the last.
set -eu
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
# Existing internal release calls remain House. Public release callers must opt in.
if [ "${FD_PUBLIC_BUILD:-0}" = 1 ]; then
  [ "${TRACK:-public}" = public ] || { echo 'Public release requires TRACK=public' >&2; exit 2; }
  TRACK=public
else
  TRACK="${TRACK:-house}"
fi
. ./scripts/build-track.sh
if [ "$TRACK" = public ]; then export FD_PUBLIC_BUILD=1; fi
. ./scripts/local-config.sh
TEAM_ID="$(python3 scripts/local_config.py --team)"
: "${TEAM_ID:?Configure Config/Local.xcconfig or APPLE_DEVELOPMENT_TEAM}"
KEY_ID="${ASC_KEY_ID:?Configure ASC_KEY_ID}"
ISSUER="${ASC_ISSUER:?Configure ASC_ISSUER}"
KEY="${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_$KEY_ID.p8}"
[ -f "$KEY" ] || { echo "missing API key file for $KEY_ID"; exit 1; }
case "${1:-}" in
  ios) SCHEME=FlightDay;    DEST="generic/platform=iOS" ;;
  mac) SCHEME=FlightDayMac; DEST="generic/platform=macOS" ;;
  tv)  SCHEME=FlightDayTV;  DEST="generic/platform=tvOS" ;;
  *) echo "usage: $0 ios|mac|tv [upload|export]"; exit 2 ;;
esac
MODE="${2:-upload}"
if [ "$TRACK" = house ]; then
  INTERNAL_ONLY="${FD_INTERNAL_ONLY:-1}"
  [ "$INTERNAL_ONLY" = 1 ] || { echo 'House track must remain internal-only' >&2; exit 2; }
else
  INTERNAL_ONLY="${FD_INTERNAL_ONLY:-0}"
fi
case "$INTERNAL_ONLY" in 0|1) ;; *) echo 'FD_INTERNAL_ONLY must be 0 or 1'; exit 2 ;; esac
if [ "$INTERNAL_ONLY" = 1 ] && [ "${FD_PUBLIC_BUILD:-0}" = 1 ]; then
  echo 'Internal-only house builds cannot use the public release path'; exit 2
fi
BUILD="${BUILD:-$(date +%Y%m%d%H%M)}"
ARCHIVE="build/archives/$TRACK/$1-$BUILD.xcarchive"
DERIVED="${OW_DERIVED:-./build/DerivedData/$TRACK}"
AUTH=(-allowProvisioningUpdates -authenticationKeyPath "$KEY" -authenticationKeyID "$KEY_ID" -authenticationKeyIssuerID "$ISSUER")
python3 scripts/link-demo-fixture.py
xcodegen generate
filter() { grep -E "error|warning: .*(provision|sign)|ARCHIVE|EXPORT|Upload|upload|succeeded|failed" | sed 's/\x1b\[[0-9;]*m//g' | cut -c1-400 | sort -u | head -30; }

echo "== archive $SCHEME build $BUILD"
set +e
# shellcheck disable=SC2086
xcodebuild -jobs 2 -project FlightDay.xcodeproj -scheme "$SCHEME" -destination "$DEST" -configuration "$FD_CONFIGURATION" "SWIFT_ACTIVE_COMPILATION_CONDITIONS=$FD_SWIFT_CONDITIONS" \
  -derivedDataPath "$DERIVED" -archivePath "$ARCHIVE" -skipPackagePluginValidation \
  CURRENT_PROJECT_VERSION="$BUILD" DEVELOPMENT_TEAM="$TEAM_ID" "${AUTH[@]}" archive 2>&1 | filter
ARCHIVE_RESULT=${PIPESTATUS[0]}
set -e
if [ "$ARCHIVE_RESULT" -ne 0 ] && [ "$1" != tv ]; then exit "$ARCHIVE_RESULT"; fi
if [ "$ARCHIVE_RESULT" -ne 0 ] && [ "$1" = tv ]; then
  # No Apple TV is registered with the team yet, so there is no development profile to archive with. Archive unsigned,
  # stamp the entitlements on ad hoc so the export knows which capabilities to ask for, and let the App Store export do the
  # real signing. If the export ever needs a capability switched on for an App ID (which the API key's role cannot do), the
  # retry below runs it with Xcode's signed-in account. Once an Apple TV is paired in Xcode the normal archive above succeeds
  # and this is skipped.
  echo "== tvOS: no registered device — unsigned archive + stamped entitlements"
  set +e
  xcodebuild -jobs 2 -project FlightDay.xcodeproj -scheme "$SCHEME" -destination "$DEST" -configuration "$FD_CONFIGURATION" "SWIFT_ACTIVE_COMPILATION_CONDITIONS=$FD_SWIFT_CONDITIONS" \
    -derivedDataPath "$DERIVED" -archivePath "$ARCHIVE" -skipPackagePluginValidation \
    CURRENT_PROJECT_VERSION="$BUILD" DEVELOPMENT_TEAM="$TEAM_ID" CODE_SIGNING_ALLOWED=NO archive 2>&1 | filter
  ARCHIVE_RESULT=${PIPESTATUS[0]}
  set -e
  [ "$ARCHIVE_RESULT" -eq 0 ] || exit "$ARCHIVE_RESULT"
  APP="$ARCHIVE/Products/Applications/FlightDayTV.app"
  stamp() {   # stamp <bundle id> <path>
    E="$(mktemp -t owent).plist"
    cat > "$E" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>application-identifier</key><string>$TEAM_ID.$1</string>
<key>com.apple.developer.team-identifier</key><string>$TEAM_ID</string>
<key>com.apple.security.application-groups</key><array><string>group.com.collincraig.omarchywall</string></array>
<key>keychain-access-groups</key><array><string>$TEAM_ID.com.collincraig.omarchywall</string></array>
</dict></plist>
P
    codesign -f -s - --entitlements "$E" "$2" >/dev/null 2>&1; rm -f "$E"
  }
  stamp com.collincraig.omarchywall.topshelf "$APP/PlugIns/FlightDayTopShelf.appex"
  stamp com.collincraig.omarchywall "$APP"
fi
[ -f "$ARCHIVE/Info.plist" ] || { echo "archive failed"; exit 1; }
python3 scripts/check-build-track.py "$ARCHIVE" --track "$TRACK"

# Public releases must pass the same content audit before any upload/export.
if [ "${FD_PUBLIC_BUILD:-0}" = 1 ]; then
  case "$1" in ios) REVIEW_PLATFORM=ios ;; mac) REVIEW_PLATFORM=macos ;; tv) REVIEW_PLATFORM=tvos ;; esac
  APPLE_DEVELOPMENT_TEAM="$TEAM_ID" python3 scripts/testflight_artifact.py \
    --artifact "$ARCHIVE" --platform "$REVIEW_PLATFORM" --build "$BUILD"
fi

mkdir -p "build/export/$1"
cat > "build/export/$1/ExportOptions.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>$MODE</string>
<key>teamID</key><string>$TEAM_ID</string>
<key>signingStyle</key><string>automatic</string>
<key>manageAppVersionAndBuildNumber</key><false/>
<key>uploadSymbols</key><true/>
<key>testFlightInternalTestingOnly</key><$([ "$INTERNAL_ONLY" = 1 ] && echo true || echo false)/>
</dict></plist>
P
echo "== $MODE"
# shellcheck disable=SC2086
EXPORT_LOG="$(mktemp -t flightday-export).log"
EXPORT_RESULT=0
xcodebuild -jobs 2 -exportArchive -archivePath "$ARCHIVE" -exportPath "build/export/$1" -exportOptionsPlist "build/export/$1/ExportOptions.plist" "${AUTH[@]}" >"$EXPORT_LOG" 2>&1 || EXPORT_RESULT=$?
OUT="$(filter < "$EXPORT_LOG")"
echo "$OUT"
case "$OUT" in *"EXPORT FAILED"*)
  # Typically a capability that has to be switched on for an App ID, which the API key's role may not do. Xcode's own account can.
  echo "== retry with Xcode's signed-in account"
  EXPORT_RESULT=0
  xcodebuild -jobs 2 -exportArchive -archivePath "$ARCHIVE" -exportPath "build/export/$1" -exportOptionsPlist "build/export/$1/ExportOptions.plist" -allowProvisioningUpdates >"$EXPORT_LOG" 2>&1 || EXPORT_RESULT=$?
  filter < "$EXPORT_LOG" ;;
esac
[ "$EXPORT_RESULT" -eq 0 ] || exit "$EXPORT_RESULT"
echo "== done $1 build $BUILD ($MODE)"
