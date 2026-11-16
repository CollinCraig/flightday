# Apple contributor scripts

Run `xcodegen generate` from the Apple app directory. Every Xcode command must use
`DEVELOPER_DIR` (the build scripts default to `/Applications/Xcode.app/Contents/Developer`).
Generation prepares the canonical demo and recorded v3 fixture folders. Before invoking SwiftPM
directly, run `python3 scripts/link-demo-fixture.py` too. This also copies the canonical
space-anniversary dataset and original Quindar tone; `scripts/copy-theme-assets.py` can refresh just those assets. Run builds/tests only in an approved load slot.

Copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and set your development team.
`Config/Project.xcconfig` includes that optional ignored file. Bundle and shared-storage IDs are
preserved; contributor provisioning must support their capabilities.

Release scripts read `ASC_KEY_ID`, `ASC_ISSUER` (also `ASC_ISSUER_ID`), optional `ASC_APP_ID`,
and optional `ASC_KEY_PATH` from the environment. For private local defaults, copy
`scripts/release-config.example.json` to ignored `scripts/release.local.json`. Environment values win.
Without `ASC_KEY_PATH`, the standard App Store Connect private-key directory is used.
`APPLE_DEVELOPMENT_TEAM` overrides the local signing team for script-driven signed builds.
`python3 scripts/local_config.py --check` validates configuration without printing its values.

House capture endpoints use `OMARCHY_HA_URL` / `OMARCHY_WALLHUB_URL` from the same private
configuration or environment. Demo and onboarding captures never load household token files.

`scripts/build.sh mac-signed` performs a development-signed build without distribution.
`scripts/testflight.sh` is a separate release operation; its default remains upload. Do not run it
without explicit release authorization.

Exporters must omit local files and the generated DemoHouse and Tests/Fixtures/ha-v3 folders.
Ship the canonical repository-level `fixtures/demo-house`, the tracked
`FlightDayCore/Tests/FlightDayCoreTests/Fixtures/ha-v3`, and this preparation script. XcodeGen's
folder reference remains DemoHouse; no symlinks need to be followed or content edited during export.

The artifact release gate (`testflight_artifact.py`, called by `testflight.sh` and
`testflight-external.py`) requires privacy-guard's private JSON configuration at runtime.
Set `FLIGHTDAY_PRIVATE_TERMS` to its absolute path. This file
stays outside the public Apple tree and must never be exported. The format is
`{"version":1,"rules":[{"id":"names","pattern":"quuxfixture","flags":"gi"}]}`.
Missing, unreadable, empty or invalid rules fail closed before artifact inspection.
Public tests explicitly inject a temporary synthetic file through the same environment
variable; they need no real private configuration and have no skip-privacy mode.
