# Apple contributor scripts

Run `xcodegen generate` from the Apple app directory. Every Xcode command must use
`DEVELOPER_DIR` (the build scripts default to `/Applications/Xcode.app/Contents/Developer`).
Generation prepares the canonical demo and recorded v3 fixture folders. Before invoking SwiftPM
directly, run `python3 scripts/link-demo-fixture.py` too. This also checks the bundled
space-anniversary dataset and original Quindar tone; `scripts/copy-theme-assets.py` checks just those assets.

Copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and set your development team.
`Config/Project.xcconfig` includes that optional ignored file. Bundle and shared-storage IDs are
preserved; contributor provisioning must support their capabilities.

Use `scripts/build.sh mac-signed` for a development-signed Mac build.
