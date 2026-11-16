#!/bin/sh
# Run the app in a simulator through the capture UI test and save screenshots into ./screenshots.
#   scripts/capture.sh ios|ipad|tv|watch "<steps>" [omarchywall:// url]
# Steps are separated by ";" (see Apps/Captures/CaptureTests.swift), e.g.
#   scripts/capture.sh ipad "landscape;wait:14;shot:ipad-space-landscape" omarchywall://space
#   scripts/capture.sh ios  "wait:12;shot:briefing;swipeUp;wait:1;shot:briefing-2" omarchywall://briefing
# Optional env: OW_ENV="KEY=VALUE …" extra launch environment for the app (OW_… and OMARCHY_… keys).
# The house address and tokens are passed from ~/.config/omarchy-wall when present; they are never printed.
set -u
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
if [ "${FD_AGENT:-}" = 1 ]; then
  if [ "${TRACK:-house}" != house ]; then echo 'Agent production capture requires TRACK=house' >&2; exit 2; fi
  export TRACK=house
fi
. ./scripts/local-config.sh
# One granted slot, serial XCTest jobs. The reduced core batch is two scenarios on three platforms.
if [ "${1:-}" = demo-core ] || [ "${1:-}" = demo-all ]; then
  trap 'xcrun simctl shutdown all >/dev/null 2>&1' EXIT HUP INT TERM
  if [ "$1" = demo-core ]; then
    platforms="ios mac tv"
    export FD_DEMO_SCENARIOS="alarm-clock,clear"
    export FD_DEMO_BATCH=core
  else
    platforms="ios ipad mac tv watch"
  fi
  failed=0
  for platform in $platforms; do
    if ! FD_DEMO=1 FD_DEMO_MATRIX=1 "$0" "$platform"; then failed=1; fi
    xcrun simctl shutdown all >/dev/null 2>&1
    [ "$failed" -eq 0 ] || break
  done
  exit "$failed"
fi
case "${1:-}" in
  ios)   SCHEME=FlightDayCapturesiOS;   DEST="platform=iOS Simulator,name=${OW_IPHONE:-iPhone 18 Pro}" ;;
  ipad)  SCHEME=FlightDayCapturesiOS;   DEST="platform=iOS Simulator,name=${OW_IPAD:-iPad Pro 13-inch (M5)}" ;;
  tv)    SCHEME=FlightDayCapturesTV;    DEST="platform=tvOS Simulator,name=${OW_TV:-Apple TV 4K (4th generation) (at 1080p)}" ;;
  mac)   SCHEME=FlightDayCapturesMac; DEST="platform=macOS" ;;
  watch) SCHEME=FlightDayCapturesWatch; DEST="platform=watchOS Simulator,name=${OW_WATCH:-Apple Watch Series 12 (46mm)}" ;;
  *) echo "usage: $0 demo-core|demo-all OR ios|ipad|mac|tv|watch \"<steps>\" [url]"; exit 2 ;;
esac
[ -d FlightDay.xcodeproj ] || xcodegen generate
mkdir -p screenshots build
STAMP="build/.capture-$$"; touch "$STAMP"
if [ "${FD_DEMO_MATRIX:-}" = 1 ]; then
  demo_path="screenshots/demo/$1"
  if [ "${FD_DEMO_BATCH:-}" = core ]; then demo_path="screenshots/demo-core/$1"; fi
  mkdir -p "$demo_path"
  export TEST_RUNNER_CAP_DIR="$PWD/$demo_path"
  export TEST_RUNNER_FD_DEMO_SCENARIOS="${FD_DEMO_SCENARIOS:-}"
else
  export TEST_RUNNER_CAP_DIR="$PWD/screenshots"
fi
export TEST_RUNNER_OMARCHY_CAPTURE_READ_ONLY=1
export TEST_RUNNER_CAP_STEPS="${2:-wait:10;shot:capture}"
# "widgets" as the steps runs the widget placement test instead (iPhone / iPad): every size is added to the Home Screen
# from the system gallery and photographed. CAP_NAME = file prefix, CAP_WIDGETS = number of gallery pages (default 9).
ONLY=testCapture
if [ "${2:-}" = widgets ]; then ONLY=testPlaceWidgets; export TEST_RUNNER_CAP_NAME="${CAP_NAME:-widget-$1}"; [ -n "${CAP_WIDGETS:-}" ] && export TEST_RUNNER_CAP_WIDGETS="$CAP_WIDGETS"; fi
# "lockwidgets" places the Lock Screen widgets through the Lock Screen editor (iPhone). CAP_ROUND = 1 (circular),
# 2 (Next Launch + Wake & Launch rectangular) or 3 (Next Event + Wake Time rectangular); default all. A round only works
# on a Lock Screen with room left, so run rounds 2 and 3 on simulators whose Lock Screen is empty (OW_IPHONE=…).
if [ "${2:-}" = lockwidgets ]; then ONLY=testLockScreenWidgets; export TEST_RUNNER_CAP_NAME="${CAP_NAME:-lockwidget-$1}"; [ -n "${CAP_ROUND:-}" ] && export TEST_RUNNER_CAP_ROUND="$CAP_ROUND"; fi
[ -n "${3:-}" ] && export TEST_RUNNER_OW_OPEN="$3"
# Watch uses a separate page binding for its Crown pages.
if [ "$1" = watch ] && [ "${3:-}" = omarchywall://house ]; then export TEST_RUNNER_OW_PAGE=2; fi
export TEST_RUNNER_CAP_ARGS="${CAP_ARGS:-}"
if [ "${FD_DEMO:-}" = 1 ]; then
  export TEST_RUNNER_CAP_ARGS="-FDDemo YES -FDScenario ${FD_SCENARIO:-clear} -FDNow ${FD_NOW:-2026-11-16T06:41} -FDSpace ${FD_SPACE:-snapshot} ${CAP_ARGS:-}"
  unset TEST_RUNNER_OMARCHY_HA_URL TEST_RUNNER_OMARCHY_HA_TOKEN TEST_RUNNER_OMARCHY_WALLHUB_URL TEST_RUNNER_OMARCHY_WALLHUB_TOKEN
elif [ "${FD_PORTFOLIO:-}" = 1 ] || [ "${FD_GOODNIGHT:-}" = 1 ] || [ "${FD_ONBOARDING:-}" = 1 ] || [ "${FD_STANDALONE:-}" = 1 ] || [ "${FD_AGENT:-}" = 1 ]; then
  # Offline onboarding must never read household credential files.
  unset TEST_RUNNER_OMARCHY_HA_URL TEST_RUNNER_OMARCHY_HA_TOKEN TEST_RUNNER_OMARCHY_WALLHUB_URL TEST_RUNNER_OMARCHY_WALLHUB_TOKEN
elif [ "${OW_USE_KEYCHAIN:-}" = 1 ]; then
  # Retention checks must use the installed app's credentials, without silently provisioning from files.
  unset TEST_RUNNER_OMARCHY_HA_URL TEST_RUNNER_OMARCHY_HA_TOKEN TEST_RUNNER_OMARCHY_WALLHUB_URL TEST_RUNNER_OMARCHY_WALLHUB_TOKEN
else
  export TEST_RUNNER_OMARCHY_HA_URL="${OMARCHY_HA_URL:-http://homeassistant.local:8123}"
  export TEST_RUNNER_OMARCHY_WALLHUB_URL="${OMARCHY_WALLHUB_URL:-}"
  [ -r "$HOME/.config/omarchy-wall/ha.token" ] && export TEST_RUNNER_OMARCHY_HA_TOKEN="$(cat "$HOME/.config/omarchy-wall/ha.token")"
  [ -r "$HOME/.config/omarchy-wall/prefs.token" ] && export TEST_RUNNER_OMARCHY_WALLHUB_TOKEN="$(cat "$HOME/.config/omarchy-wall/prefs.token")"
fi
for kv in ${OW_ENV:-}; do export "TEST_RUNNER_$kv"; done
# CAP_TYPE=XXL (or XS, S, M, L, XL, XXXL, AX1…AX5) runs the app at that Dynamic Type size.
case "${CAP_TYPE:-}" in
  "") ;;
  AX*) export TEST_RUNNER_CAP_ARGS="$TEST_RUNNER_CAP_ARGS -UIPreferredContentSizeCategoryName UICTContentSizeCategoryAccessibility${CAP_TYPE#AX}" ;;
  *)   export TEST_RUNNER_CAP_ARGS="$TEST_RUNNER_CAP_ARGS -UIPreferredContentSizeCategoryName UICTContentSizeCategory$CAP_TYPE" ;;
esac
case "$SCHEME" in
  FlightDayCapturesiOS) TEST_BUNDLE=FlightDayCaptures ;;
  FlightDayCapturesTV) TEST_BUNDLE=FlightDayTVCaptures ;;
  FlightDayCapturesMac) TEST_BUNDLE=FlightDayMacCaptures ;;
  *) TEST_BUNDLE=FlightDayWatchCaptures ;;
esac
TEST_CLASS=CaptureTests
if [ "${FD_DEMO_MATRIX:-}" = 1 ] || [ "$SCHEME" = FlightDayCapturesMac ]; then
  TEST_CLASS=DemoCaptureTests; ONLY=testDemoScenarios
fi
if [ "${FD_DEMO_SMOKE:-}" = 1 ]; then
  TEST_CLASS=DemoCaptureTests; ONLY=testDemoSmoke
  mkdir -p "screenshots/demo-smoke/$1"
  export TEST_RUNNER_CAP_DIR="$PWD/screenshots/demo-smoke/$1"
fi
if [ "${FD_ONBOARDING:-}" = 1 ]; then
  TEST_CLASS=CaptureTests; ONLY=testOnboardingFrames
  if [ "$1" = tv ]; then TEST_CLASS=TelevisionOnboardingCaptureTests; ONLY=testPlatformSetup; fi
  export TEST_RUNNER_FD_ONBOARDING_CAPTURE_SCOPE="${FD_ONBOARDING_CAPTURE_SCOPE:-full}"
  mkdir -p "screenshots/onboarding/$1"
  export TEST_RUNNER_CAP_DIR="$PWD/screenshots/onboarding/$1"
  trap 'xcrun simctl shutdown all >/dev/null 2>&1' EXIT HUP INT TERM
fi
if [ "${FD_STANDALONE:-}" = 1 ]; then
  TEST_CLASS=CaptureTests; ONLY=testStandalone
  mkdir -p "screenshots/standalone/$1"
  export TEST_RUNNER_CAP_DIR="$PWD/screenshots/standalone/$1"
  trap 'xcrun simctl shutdown all >/dev/null 2>&1' EXIT HUP INT TERM
fi
if [ "${FD_AGENT:-}" = 1 ]; then
  TEST_CLASS=AgentControlCaptureTests; ONLY=testAgentCards
  if [ "$1" = ios ] && [ "${FD_AGENT_COMPONENT:-}" != 1 ]; then ONLY=testProductionAgentScreen; fi
  mkdir -p "screenshots/agent-control/$1"
  export TEST_RUNNER_CAP_DIR="$PWD/screenshots/agent-control/$1"
  if [ "${FD_AGENT_COMPONENT:-}" = 1 ]; then
    mkdir -p "screenshots/agent-control-components/$1"
    export TEST_RUNNER_CAP_DIR="$PWD/screenshots/agent-control-components/$1"
  fi
  trap 'xcrun simctl shutdown all >/dev/null 2>&1' EXIT HUP INT TERM
fi
if [ "${FD_WAKE_CAPTURE:-}" = 1 ]; then
  TEST_CLASS=WakeControlCaptureTests; ONLY=testWakeDelayQuietSheet
  if [ "$1" = tv ]; then TEST_CLASS=WakePhase2TVCaptureTests; ONLY=testPersonTVFocusAndNightSafety; fi
  if [ "${FD_WAKE_POLICY:-}" = 0 ]; then TEST_CLASS=WakePhase2TVCaptureTests; ONLY=testNonAlarmPairedScreenHidesWakeServiceControls; fi
fi
if [ "${FD_PORTFOLIO:-}" = 1 ]; then
  TEST_CLASS=PortfolioCaptureTests; ONLY=testPortfolio
  mkdir -p "screenshots/portfolio/$1/attempt-${FD_ATTEMPT:-1}"
  export TEST_RUNNER_CAP_DIR="$PWD/screenshots/portfolio/$1/attempt-${FD_ATTEMPT:-1}"
fi
if [ "${FD_GOODNIGHT:-}" = 1 ]; then
  TEST_CLASS=GoodnightCaptureTests; ONLY=testGoodnightRedesign
  mkdir -p "screenshots/goodnight/$1"
  export TEST_RUNNER_CAP_DIR="$PWD/screenshots/goodnight/$1"
  trap 'xcrun simctl shutdown all >/dev/null 2>&1' EXIT HUP INT TERM
fi
if [ "${FD_HOUSE_BOARD:-}" = 1 ]; then
  TEST_CLASS=DemoCaptureTests; ONLY=testHouseBoard
  export TEST_RUNNER_FD_HOUSE_SCENARIO="${FD_HOUSE_SCENARIO:-clear}"
  mkdir -p "screenshots/house-board/$1"
  export TEST_RUNNER_CAP_DIR="$PWD/screenshots/house-board/$1"
  if [ "$1" = ipad ]; then export TEST_RUNNER_FD_HOUSE_IPAD=1; export TEST_RUNNER_CAP_STEPS=landscape; fi
fi
capture_xcodebuild() {
  if [ "${FD_AGENT:-}" = 1 ]; then
    set -- "$@" "SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG FLIGHTDAY_HOUSE" FLIGHTDAY_BUILD_TRACK=house
  fi
  if [ "$SCHEME" = FlightDayCapturesMac ]; then
    xcodebuild "$@" CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= OMARCHY_APP_GROUP= OMARCHY_KEYCHAIN_GROUP= "CODE_SIGN_ENTITLEMENTS=$PWD/scripts/adhoc-mac.entitlements"
  else
    xcodebuild "$@"
  fi
}
RUN_LOG="build/capture-$1-$$.log"
# Separating XCTest's build and run avoids compiling while a freshly booted simulator
# initializes system services on the shared MacBook. Default behavior is unchanged.
CAPTURE_ACTION="${FD_CAPTURE_ACTION:-test}"
case "$CAPTURE_ACTION" in test|build-for-testing|test-without-building) ;; *) echo "Unsupported capture action"; exit 2 ;; esac
capture_xcodebuild "$CAPTURE_ACTION" -project FlightDay.xcodeproj -scheme "$SCHEME" -destination "$DEST" -configuration Debug \
  -derivedDataPath "${OW_DERIVED:-./build/DerivedData}" -skipPackagePluginValidation -quiet \
  -jobs 2 -parallel-testing-enabled NO -maximum-concurrent-test-simulator-destinations 1 \
  "-only-testing:$TEST_BUNDLE/$TEST_CLASS/$ONLY" >"$RUN_LOG" 2>&1
RESULT=$?
grep -E "error:|failed|Failing|nothing labelled|unknown step|TEST|BUILD" "$RUN_LOG" | head -${OW_LINES:-20}
if [ "$RESULT" -ne 0 ]; then
  rm -f "$STAMP"
  echo "== capture $1 failed ($RESULT); log: $RUN_LOG"
  exit "$RESULT"
fi
# A landscape iPad is captured sideways (the framebuffer stays portrait): turn this run's screenshots upright.
case "$TEST_RUNNER_CAP_STEPS" in *landscape*)
  find screenshots -name '*.png' -newer "$STAMP" | while read -r f; do
    [ "$(sips -g pixelWidth "$f" | awk '/pixelWidth/{print $2}')" -lt "$(sips -g pixelHeight "$f" | awk '/pixelHeight/{print $2}')" ] && sips -r 270 "$f" >/dev/null 2>&1
    python3 scripts/normalize-capture-metadata.py "$f" >/dev/null 2>&1
  done ;;
esac
find screenshots \( -name '*.png' -o -name '*.txt' \) -newer "$STAMP" | sort | sed 's/^/  /'
rm -f "$STAMP"
echo "== capture $1 done"
