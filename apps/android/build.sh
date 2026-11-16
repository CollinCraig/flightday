#!/bin/sh
# Invoke inside the Omarchy gated Docker toolchain, never directly on the MacBook.
set -eu
case "$(uname -s)" in Linux) ;; *) echo 'Use the Omarchy Docker build through omarchy-heavy.' >&2; exit 1;; esac
cd "$(dirname "$0")"
node ../tools/copy-demo-fixture.cjs
flavor=${1:-public}
if [ "$#" -gt 0 ]; then shift; fi
case "$flavor" in public) task=assemblePublicDebug;; house) task=assembleHouseDebug;; *) echo 'Expected public or house' >&2;exit 1;; esac
./gradlew --no-daemon --max-workers=1 --console=plain "$task" "$@"
echo "APK: app/build/outputs/apk/$flavor/debug/"
