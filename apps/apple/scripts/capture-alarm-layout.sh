#!/bin/bash
# One authorized serial XCTest batch: iPhone, iPad, Watch 46mm and existing Watch 42mm if available.
set -euo pipefail
[[ "${FD_SLOT_GRANT:-}" == 'MacBook SLOT GO' ]] || { echo 'Await MacBook SLOT GO'; exit 2; }
ROOT=$(cd "$(dirname "$0")/.." && pwd)
export FD_FOOTAGE_RECEIPT_DIR="${FD_FOOTAGE_RECEIPT_DIR:-$ROOT/screenshots/alarm-layout-$(date +%Y%m%d-%H%M%S)}"
mkdir -p "$FD_FOOTAGE_RECEIPT_DIR"
python3 - "$FD_FOOTAGE_RECEIPT_DIR" <<'PREPARE'
import json,pathlib,sys
p=pathlib.Path(sys.argv[1])/'receipt.json'
if p.exists(): raise SystemExit('Refusing to overwrite an earlier capture receipt')
p.write_text(json.dumps({'status':'pending authorized captures','platforms':[
 {'platform':'ios','scheme':'FlightDayCapturesiOS','device':'iPhone 18 Pro','expected_os':'iOS 27.2'},
 {'platform':'ipad','scheme':'FlightDayCapturesiOS','device':'iPad Pro 13-inch (M5)','expected_os':'iOS 27.2'},
 {'platform':'watch','scheme':'FlightDayCapturesWatch','device':'Apple Watch Series 12 (46mm)','expected_os':'watchOS 27.2'},
 {'platform':'watch42','scheme':'FlightDayCapturesWatch','device':'Apple Watch Series 12 (42mm)','expected_os':'watchOS 27.2','optional':True}]},indent=2)+'\n')
PREPARE
export FD_PLATFORM_FILTER=ios,ipad,watch,watch42
export FD_CAPTURE_ASSERT_ALARM_LAYOUT=1
export FD_CAPTURE_STILL_VERSION=v3
exec "$ROOT/scripts/capture-footage-v2.sh"
