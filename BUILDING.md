# Building Waypoint

These steps work from a fresh copy of the repository on Linux, macOS or Windows. The Android app
and the server build separately.

## The server

You need Docker with Compose. From the repository folder:

```
docker build -f deploy/Dockerfile -t waypoint-server .
```

To run it for real, follow `docs/host-guide.md`, which uses `deploy/docker-compose.yml`.

Without Docker, with Rust 1.96:

```
cargo build --release --locked -p waypoint-server
```

## The Android app

### What to install

| Tool | Version | Notes |
|---|---|---|
| Flutter | 3.47.9 (stable) | brings Dart 3.13 |
| JDK | 17 | |
| Android SDK | platform 36, build-tools 36.0.0 | through Android Studio or `sdkmanager` |
| Android NDK | 28.2.13676358 | `sdkmanager "ndk;28.2.13676358"` |
| Rust | 1.96, through rustup | |
| C compiler for your computer | any recent | on Windows, the Visual Studio Build Tools |

Add the two Rust targets the app ships:

```
rustup target add aarch64-linux-android armv7-linux-androideabi
```

`flutter doctor` tells you what is still missing.

### Build a test version

```
cd app
flutter pub get
flutter build apk --debug --flavor fdroid
```

The APK is written to `app/build/app/outputs/flutter-apk/`. The build compiles the Rust core by
itself; the first build takes a long time.

There are two flavours (`docs/fdroid.md`):

- `fdroid` contains no Google libraries.
- `play` adds Google push and a passkey helper for Android 13 and older.

### Choosing a server

The server address is fixed at build time:

```
flutter build apk --debug --flavor fdroid --dart-define=WAYPOINT_SERVER=https://waypoint.example.org
```

It must be `https`, except `http://127.0.0.1` and `http://localhost` for testing. Without it the
app works on the phone alone: accounts, backup and the social features are off.

### Release builds

A release build is signed one of three ways, and stops if it is told none of them:

| You want | Do this |
|---|---|
| Your own release key | Put `app/android/key.properties` in place (`docs/adr/0011-release-signing.md`) |
| A test build signed with the debug key (never publish it) | set `WAYPOINT_TEST_SIGNED=1` |
| An unsigned build (what F-Droid does) | set `WAYPOINT_UNSIGNED=1` |

```
flutter build appbundle --release --flavor play --dart-define=WAYPOINT_SERVER=https://waypoint.example.org
flutter build apk --release --flavor fdroid --dart-define=WAYPOINT_SERVER=https://waypoint.example.org
```

Google push also needs `app/android/app/google-services.json` from your own Firebase project
(`docs/host-guide.md`). It is never committed.

If you build the app for your own server and want passkeys, tell the server your signing
certificate with `WAYPOINT_ANDROID_CERTS` (`docs/host-guide.md`).

## Tests

```
cargo fmt --all -- --check
cargo clippy --locked --workspace --all-targets -- -D warnings
cargo test --locked --workspace

cd app
flutter analyze
flutter test

cd android
./gradlew :app:testPlayDebugUnitTest :app:testFdroidDebugUnitTest
```

The Gradle wrapper script appears after the first `flutter build`. The server's cluster tests
start several servers at once and can time out on a slow or busy computer; run them again on
their own (`cargo test -p waypoint-server --test cluster`).

Check locked dependencies for known flaws with `node tools/osv-check.js` (it sends only package
names and versions), and licences and advisories with `cargo deny check`.
