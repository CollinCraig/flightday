#!/bin/bash
# One future authorized serial batch: TV overlap + Watch clock polish.
set -euo pipefail
[[ "${FD_SLOT_GRANT:-}" == 'MacBook SLOT GO' ]] || { echo 'Await MacBook SLOT GO'; exit 2; }
ROOT=$(cd "$(dirname "$0")/.." && pwd)
export FD_FOOTAGE_RECEIPT_DIR="${FD_FOOTAGE_RECEIPT_DIR:-$ROOT/screenshots/tv-watch-alarm-$(date +%Y%m%d-%H%M%S)}"
mkdir -p "$FD_FOOTAGE_RECEIPT_DIR"
python3 - "$FD_FOOTAGE_RECEIPT_DIR" <<'PREPARE'
import json,pathlib,sys
p=pathlib.Path(sys.argv[1])/'receipt.json'
if p.exists(): raise SystemExit('Refusing to overwrite an earlier capture receipt')
p.write_text(json.dumps({'status':'pending authorized TV/Watch captures','platforms':[
 {'platform':'tv','scheme':'FlightDayCapturesTV','device':'Apple TV 4K (4th generation) (at 1080p)','expected_os':'tvOS 27.2'},
 {'platform':'watch','scheme':'FlightDayCapturesWatch','device':'Apple Watch Series 12 (46mm)','expected_os':'watchOS 27.2'},
 {'platform':'watch42','scheme':'FlightDayCapturesWatch','device':'Apple Watch Series 12 (42mm)','expected_os':'watchOS 27.2','optional':True}]},indent=2)+'\n')
PREPARE
export FD_PLATFORM_FILTER=tv,watch,watch42
export FD_CAPTURE_ASSERT_ALARM_LAYOUT=1
export FD_CAPTURE_STILL_VERSION=v3
exec "$ROOT/scripts/capture-footage-v2.sh"
