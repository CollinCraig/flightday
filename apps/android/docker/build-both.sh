#!/bin/sh
# Run only inside the Omarchy gated Docker job. FD_HOUSE_BASELINE is a mounted, private 1.9.0 APK.
set -eu
cd /work
mkdir -p /work/receipts /work/house-baseline
node tools/copy-demo-fixture.cjs
python3 - <<'PIN'
import hashlib,json
from pathlib import Path
files=[p for base in ['android','web','fixtures','tools'] for p in Path(base).rglob('*') if p.is_file() and not any(s in {'build','.gradle','.kotlin'} for s in p.parts)]
Path('/work/receipts/source-hashes.json').write_text(json.dumps({str(p):hashlib.sha256(p.read_bytes()).hexdigest() for p in files},indent=2)+'\n')
PIN
python3 - <<'PY'
import zipfile,os
from pathlib import Path
with zipfile.ZipFile(os.environ['FD_HOUSE_BASELINE']) as z:
 for n in z.namelist():
  if n.startswith('assets/web/') and not n.endswith('/'):
   p=Path('/work/house-baseline')/n[len('assets/web/'):];p.parent.mkdir(parents=True,exist_ok=True);p.write_bytes(z.read(n))
PY
cd android
./gradlew --no-daemon --max-workers=1 -Dorg.gradle.jvmargs=-Xmx1024m -Pkotlin.compiler.execution.strategy=in-process -PflightdayHouseWeb=/work/house-baseline clean assembleHouseDebug assemblePublicDebug testPublicDebugUnitTest > /work/receipts/build-first.log 2>&1
mkdir -p /work/receipts/native-unit
cp app/build/test-results/testPublicDebugUnitTest/*.xml /work/receipts/native-unit/
cp app/build/outputs/apk/house/debug/app-house-debug.apk /work/receipts/house-first.apk
cp app/build/outputs/apk/public/debug/app-public-debug.apk /work/receipts/public-first.apk
./gradlew --no-daemon --max-workers=1 -Dorg.gradle.jvmargs=-Xmx1024m -Pkotlin.compiler.execution.strategy=in-process -PflightdayHouseWeb=/work/house-baseline clean assembleHouseDebug assemblePublicDebug > /work/receipts/build-second.log 2>&1
cp app/build/outputs/apk/house/debug/app-house-debug.apk /work/receipts/house.apk
cp app/build/outputs/apk/public/debug/app-public-debug.apk /work/receipts/public.apk
python3 /work/tools/check-android-flavors.py "$FD_HOUSE_BASELINE" /work/receipts/house.apk /work/receipts/public.apk /work/receipts

# Negative control: the final-APK verifier must reject a forbidden ZIP entry.
python3 - <<'POISON'
import zipfile
with zipfile.ZipFile('app/build/outputs/apk/public/debug/app-public-debug.apk','a') as z:z.writestr('assets/web/synthetic.local.json','{}')
POISON
if ./gradlew --no-daemon --max-workers=1 -Dorg.gradle.jvmargs=-Xmx1024m -Pkotlin.compiler.execution.strategy=in-process verifyPublicDebugApk -x packagePublicDebug > /work/receipts/guard-negative.log 2>&1; then
 cp /work/receipts/public.apk app/build/outputs/apk/public/debug/app-public-debug.apk
 echo 'Private-file negative control unexpectedly passed' >&2;exit 1
fi
cp /work/receipts/public.apk app/build/outputs/apk/public/debug/app-public-debug.apk
python3 - <<'GUARD'
import json
from pathlib import Path
assert 'Private asset found in public APK' in Path('/work/receipts/guard-negative.log').read_text()
p=Path('/work/receipts/receipt.json');r=json.loads(p.read_text());r['checks']['privateAssetNegativeControlRejected']=True;p.write_text(json.dumps(r,indent=2)+'\n')
print('PASS public APK private-file negative control rejected')
GUARD
