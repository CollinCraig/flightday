#!/bin/sh
# Gated Omarchy SDK container only. Both flavors, exact current-tree house assets; never installs.
set -eu
: "${FD_HOUSE_BASELINE:?}"
: "${FD_RELEASE_VERSION:?}"
: "${FD_RELEASE_CODE:?}"
cd /work
mkdir -p receipts
node tools/copy-demo-fixture.cjs
python3 - <<'PY'
import hashlib,json
from pathlib import Path
files=[p for base in ['android','web','fixtures','tools'] for p in Path(base).rglob('*') if p.is_file() and not any(s in {'build','.gradle','.kotlin','__pycache__'} for s in p.parts)]
Path('receipts/source-hashes.json').write_text(json.dumps({str(p):hashlib.sha256(p.read_bytes()).hexdigest() for p in files},indent=2)+'\n')
PY
cd android
for pass in first second; do
 ./gradlew --no-daemon --max-workers=1 -Dorg.gradle.jvmargs=-Xmx1024m -Pkotlin.compiler.execution.strategy=in-process clean assembleHouseDebug assemblePublicDebug > "/work/receipts/build-$pass.log" 2>&1
 if [ "$pass" = first ]; then
  cp app/build/outputs/apk/house/debug/app-house-debug.apk /work/receipts/house-first.apk
  cp app/build/outputs/apk/public/debug/app-public-debug.apk /work/receipts/public-first.apk
 fi
done
cp app/build/outputs/apk/house/debug/app-house-debug.apk /work/receipts/house.apk
cp app/build/outputs/apk/public/debug/app-public-debug.apk /work/receipts/public.apk
FD_RELEASE_CURRENT=1 python3 /work/tools/check-android-flavors.py "$FD_HOUSE_BASELINE" /work/receipts/house.apk /work/receipts/public.apk /work/receipts
