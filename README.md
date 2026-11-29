# Flight Day

Flight Day is a free, open-source alarm clock, countdown and daily briefing app with optional home integrations. The [web dashboard](apps/web/), [Android wrapper](apps/android/) and [Apple apps](apps/apple/) share [synthetic demo data](fixtures/). The [Rust hub](hub/) caches space feeds for connected screens.

## Build and run

From the repository root on Linux, use Node.js 22 with npm, Python 3 and Rust 1.95.0 via rustup. Android also needs JDK 17 and an Android SDK with platform 36 and build tools 35.0.0 and 36.0.0. Set `JAVA_HOME` and `ANDROID_HOME` to their installation directories.

| Task | Command |
|---|---|
| Prepare web demo data | `node apps/web/tools/copy-demo-fixture.cjs` |
| Serve the web app | `python3 -m http.server 8000 --bind localhost --directory apps/web` then open `http://localhost:8000/?demo=1` |
| Run the hub | `cargo +1.95.0 run --locked --manifest-path hub/Cargo.toml --bin wallhub` |
| Build the Android debug APK | `bash apps/android/build.sh public` |
| Check contracts and fixtures | `sh tools/check-fixtures.sh` |
| Test the public web dashboard | `npm ci --prefix apps/web --ignore-scripts --no-audit --no-fund` then `npm test --prefix apps/web` |
| Test the hub | `cargo +1.95.0 test --locked --manifest-path hub/Cargo.toml` |

The APK is written to `apps/android/app/build/outputs/apk/public/debug/`. The hub uses a local data directory in the working directory. See the [hub guide](hub/README.md) for configuration and the [design notes](design/) and [contracts](contracts/) for the shared model. Keep credentials in local configuration.

Code is licensed under [Apache-2.0](LICENSE). The hub retains its [MIT or Apache-2.0](hub/README.md) choice. Third-party materials retain their own terms. See [NOTICE](NOTICE) and [TRADEMARKS](TRADEMARKS.md).
