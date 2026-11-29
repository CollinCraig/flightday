#!/bin/sh
set -eu
cd "$(dirname "$0")"
case "${1:-public}" in
    public) if [ "$#" -gt 0 ]; then shift; fi ;;
    *) echo 'Usage: build.sh [public [Gradle options...]]' >&2; exit 2 ;;
esac
node ../web/tools/copy-demo-fixture.cjs
./gradlew --no-daemon --max-workers=1 --console=plain assemblePublicDebug "$@"
echo 'APK: app/build/outputs/apk/public/debug/'
