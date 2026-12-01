# The F-Droid build (2026-11-17)

Waypoint has two Android builds, made from the same code (app/android/app/build.gradle.kts,
"store" flavours):
- **play** (the default): for Google Play. It can wake the phone through Google's push service
  (Firebase Cloud Messaging, started by hand for push only, no analytics) and uses Google Play
  services to offer passkeys on Android 13 and older.
- **fdroid**: no Google libraries at all. The phone wakes through a UnifiedPush app the person
  chooses (for example ntfy), or the check for news about every 15 minutes. Passkeys work on
  Android 14 and newer through the phone's own passkey provider; on older phones, sign-in is by
  password and the device key as before.

The only code that differs is WaypointFcm.kt (src/play has the real one, src/fdroid a stand-in
that does nothing) and the Firebase entries in src/play/AndroidManifest.xml.

## Building
- Play: `flutter build apk --release --dart-define=WAYPOINT_SERVER=<server>` (the default
  flavour), or with `--flavor play`.
- F-Droid: `flutter build apk --release --flavor fdroid --dart-define=WAYPOINT_SERVER=<server>`.
- Signing: a release build needs the release key (ADR 0011) or says what it is instead.
  F-Droid's build server sets `WAYPOINT_UNSIGNED=1` and signs with its own key; a build for the
  test phones sets `WAYPOINT_TEST_SIGNED=1` (debug key, never published).
- Kotlin unit tests: `./gradlew :app:testPlayDebugUnitTest` (and `testFdroidDebugUnitTest`).

## For the F-Droid listing (later, once the repository is public)
- F-Droid builds from source on its own servers: the recipe (metadata YAML in fdroiddata) must
  install Rust with the Android targets and the NDK version in build.gradle.kts, because the
  Rust core is compiled during the Gradle build.
- Reproducible builds let F-Droid ship our own signature; that needs a check that two builds
  of the same commit give identical APKs (not done yet).
- The photo-check models (app/assets/models) are pre-trained weight files under open licences
  (NudeNet AGPL-3.0, CLIP MIT), with NOTICE.md and the steps that rebuild them (tools/models/).
  Whether F-Droid accepts them as they are is to be asked on the F-Droid forum.
- Anti-features: none expected when the app talks only to free-software Waypoint servers.

## Prepared 2026-11-27
- The listing (title, descriptions, icon, changelog) is in `fastlane/metadata/android/en-US`,
  where F-Droid looks for it.
- A draft recipe is `docs/fdroid/org.waypoint.waypoint_app.yml`, with this computer's tool
  versions. Before submitting: tag the release `v1.0.0`, set the final server address (the
  collective's), and check the recipe with `fdroid lint` and a build in F-Droid's build container.
- Left: the reproducible-build check, and the question to F-Droid about the two models.
- 2026-11-27: two F-Droid builds of the same commit made one after the other on this computer
  hold identical files (1,299 entries, same checksums; only the signature differs). The second
  reused the cached Rust build, so this is not yet the full check: a clean build in F-Droid's
  build container is.
