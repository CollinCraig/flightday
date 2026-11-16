#!/bin/bash
# Deliberately gated: coordinator must send the exact grant before this is invoked.
set -euo pipefail
[[ "${FD_SLOT_GRANT:-}" == 'MacBook SLOT GO' ]] || { echo 'Await MacBook SLOT GO'; exit 2; }
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
ROOT=$(cd "$(dirname "$0")/.." && pwd)
RECEIPT="${FD_FOOTAGE_RECEIPT_DIR:-$ROOT/screenshots/footage-v2}"
wait_load() {
  # Optional deadline and consecutive readings, used for bounded post-boot settling.
  local timeout="${1:-0}" required="${2:-1}" label="${3:-ambient}"
  local deadline=$((SECONDS + timeout)) stable=0 load
  while :; do
    load=$(python3 -c 'import os; print(os.getloadavg()[0])')
    printf '%s\t%s\t%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$label" "$load" >> "$RECEIPT/load-checks.tsv"
    if python3 -c 'import sys; sys.exit(0 if float(sys.argv[1]) < 20 else 1)' "$load"; then
      stable=$((stable + 1))
      if (( stable >= required )); then return 0; fi
    else
      stable=0
    fi
    if (( timeout > 0 && SECONDS >= deadline )); then
      echo "STOP: $label did not settle below load 20 within $timeout seconds"
      return 1
    fi
    echo "Waiting for one-minute load < 20 ($label: $load; stable $stable/$required)"
    sleep 10
  done
}
# Only existing named devices on the exact runtime. No create/clone commands.
wait_load
SLOT_TMP=$(mktemp -d "${TMPDIR:-/tmp}/flightday-footage-v2.XXXXXX")
printf '%s\n' "$SLOT_TMP" > "$RECEIPT/snapshot-path.txt"
CURRENT_DEVICE=''
cleanup() {
  code=$?
  if [[ -n "$CURRENT_DEVICE" ]]; then xcrun simctl shutdown "$CURRENT_DEVICE" || true; fi
  du -sk "$SLOT_TMP" "$RECEIPT" > "$RECEIPT/allocated-kib-before-cleanup.txt"
  rm -rf "$SLOT_TMP"
  echo "Snapshot deleted; exit $code. Final receipt still needs visual/privacy and output verification."
}
trap cleanup EXIT
rsync -a --exclude build --exclude .build --exclude DerivedData "$ROOT" "$SLOT_TMP/"
ln -s "$ROOT/../omarchy-wall" "$SLOT_TMP/omarchy-wall"
SNAP="$SLOT_TMP/omarchy-wall-apple"
python3 "$ROOT/scripts/footage-v2.py" snapshot --source "$SNAP" --receipt "$RECEIPT" > "$RECEIPT/source-snapshot.sha256"
xcrun simctl list devices available --json > "$RECEIPT/devices-at-slot-start.json"
xcrun simctl list runtimes --json > "$RECEIPT/runtimes-at-slot-start.json"
python3 - "$RECEIPT" "$SNAP" <<'PY'
import json,os,pathlib,re,sys
p=pathlib.Path(sys.argv[1]);r=json.loads((p/'receipt.json').read_text())
project=(pathlib.Path(sys.argv[2])/'project.yml').read_text()
for field,key in [('app_version','MARKETING_VERSION'),('app_build','CURRENT_PROJECT_VERSION')]:
 match=re.search(r'^\s*'+key+r':\s*"([^"\n]+)"',project,re.M)
 if not match: raise SystemExit('Missing snapshot '+key)
 r[field]=match.group(1)
r['requested_scope']='four alarm stills only; no clip'

d=json.loads((p/'devices-at-slot-start.json').read_text())['devices']
runtimes=json.loads((p/'runtimes-at-slot-start.json').read_text())['runtimes']
rows=[]
for platform in r['platforms']:
 if platform['platform'] not in os.environ.get('FD_PLATFORM_FILTER','ios,ipad,tv,watch').split(','): continue
 osname=platform['expected_os'].split()[0]
 runtime=[x for x in runtimes if x.get('version')=='27.2' and x['name'].startswith(osname+' ') and x.get('isAvailable')]
 if len(runtime)!=1: raise SystemExit('Missing/ambiguous required runtime '+platform['expected_os'])
 devices=[x for x in d.get(runtime[0]['identifier'],[]) if x['name']==platform['device'] and x.get('isAvailable')]
 if not devices and platform.get('optional'):
  platform['status']='unavailable existing simulator; not created'
  continue
 if len(devices)!=1: raise SystemExit('Missing/ambiguous existing device '+platform['device'])
 device=devices[0];platform.update(udid=device['udid'],actual_os=runtime[0]['name'])
 rows.append('\t'.join([platform['platform'],platform['scheme'],device['udid']]))
r['source_snapshot_sha256']=(p/'source-snapshot.sha256').read_text().strip()
r['status']='snapshot-ready-awaiting-captures'
(p/'receipt.json').write_text(json.dumps(r,indent=2,ensure_ascii=False)+'\n')
(p/'selected-devices.tsv').write_text('\n'.join(rows)+'\n')
# Fail if another lane left a simulator booted; do not take over its session.
if any(x['state']=='Booted' for devices in d.values() for x in devices): raise SystemExit('A simulator is already booted; coordinate slot ownership')
PY
cd "$SNAP"
xcodegen generate > "$RECEIPT/xcodegen.log" 2>&1
while IFS=$'\t' read -r platform scheme udid; do
  CURRENT_DEVICE="$udid"
  wait_load
  xcrun simctl boot "$udid"
  xcrun simctl bootstatus "$udid" -b > "$RECEIPT/boot-$platform.log" 2>&1
  # Boot alone, then require about a minute of sustained low load, within 15 minutes.
  # No xcodebuild command starts unless this succeeds; failure triggers shutdown/cleanup.
  wait_load 900 7 "$platform-post-boot"
  mkdir -p "$RECEIPT/$platform"
  derived_platform="$platform"
  if [[ "$platform" == ipad ]]; then derived_platform=ios; fi
  if [[ "$platform" == watch42 ]]; then derived_platform=watch; fi
  export OW_DERIVED="$HOME/Library/Developer/FlightDayDD/$derived_platform"
  export TEST_RUNNER_CAP_DIR="$RECEIPT/$platform"
  export TEST_RUNNER_FD_CAPTURE_MODE=stills
  export TEST_RUNNER_FD_CAPTURE_DEVICE="$platform"
  export TEST_RUNNER_FD_CAPTURE_ASSERT_ALARM_LAYOUT="${FD_CAPTURE_ASSERT_ALARM_LAYOUT:-0}"
  export TEST_RUNNER_FD_CAPTURE_STILL_VERSION="${FD_CAPTURE_STILL_VERSION:-v2}"
  case "$platform" in
    ios|ipad) bundle=FlightDayCaptures; destination='iOS Simulator' ;;
    tv) bundle=FlightDayTVCaptures; destination='tvOS Simulator' ;;
    watch|watch42) bundle=FlightDayWatchCaptures; destination='watchOS Simulator' ;;
  esac
  command=(xcodebuild test -project FlightDay.xcodeproj -scheme "$scheme" -destination "platform=$destination,id=$udid" -configuration Debug ONLY_ACTIVE_ARCH=YES -derivedDataPath "$OW_DERIVED" -resultBundlePath "$RECEIPT/$platform.xcresult" -skipPackagePluginValidation -jobs 2 -parallel-testing-enabled NO -maximum-concurrent-test-simulator-destinations 1 "-only-testing:$bundle/FootageV2CaptureTests/testAlarmFootageV2")
  printf 'DEVELOPER_DIR=%q OW_DERIVED=%q TEST_RUNNER_CAP_DIR=%q TEST_RUNNER_FD_CAPTURE_MODE=stills ' "$DEVELOPER_DIR" "$OW_DERIVED" "$TEST_RUNNER_CAP_DIR" >> "$RECEIPT/capture-commands.txt"
  printf '%q ' "${command[@]}" >> "$RECEIPT/capture-commands.txt"; printf '\n' >> "$RECEIPT/capture-commands.txt"
  date -u '+%Y-%m-%dT%H:%M:%SZ' > "$RECEIPT/$platform/test-started-at.txt"
  "${command[@]}" > "$RECEIPT/$platform/xcodebuild.log" 2>&1
  date -u '+%Y-%m-%dT%H:%M:%SZ' > "$RECEIPT/$platform/test-ended-at.txt"
  xcrun simctl shutdown "$udid"
  CURRENT_DEVICE=''
done < "$RECEIPT/selected-devices.tsv"
mkdir -p "$RECEIPT/source-after"
python3 "$ROOT/scripts/footage-v2.py" snapshot --source "$SNAP" --receipt "$RECEIPT/source-after" > "$RECEIPT/source-after.sha256"
cmp "$RECEIPT/source-snapshot.sha256" "$RECEIPT/source-after.sha256" || { echo 'Source changed during capture; STOP'; exit 1; }
echo 'Captures finished. Inspect all four original stills before publishing. No site assets written yet.'
