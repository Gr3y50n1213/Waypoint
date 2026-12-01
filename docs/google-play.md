# Getting ready for Google Play

The visionary plans to publish Waypoint on Google Play once everything is done (ADR 0011). This lists what Google asks for and where Waypoint stands. Check each item against Google's current rules when the time comes: they change every year.

## Ready now
- **The Play bundle:** `flutter build appbundle --release --dart-define=WAYPOINT_SERVER=https://<your server>` makes the file Play wants (`build/app/outputs/bundle/release/app-release.aab`).
- **Signing setup:** the build reads the upload key from `app/android/key.properties` when it exists (git ignores it, and `*.jks` files). Without it, release builds use this computer's debug key, as the test phones need.
- **64-bit and 16 KB pages:** the app ships arm64 and armv7; the arm64 Rust library is 16 KB aligned (checked with `llvm-readelf -l`: LOAD alignment 0x4000), which Play requires for apps targeting Android 15 and later.
- **No background location permission:** location is used only while recording, through a foreground service that shows its notification. Play's review of background location does not apply.
- **Account deletion in the app:** You, Settings, Account, Delete account removes everything on the server (server S10), then asks whether to keep the activities on the phone; You, Settings, Delete data on this phone clears the phone (ADR 0019).
- **The privacy policy's text:** `app/assets/privacy_policy.md`, shown in the app (Privacy center, and where Health Connect asks why Waypoint wants its data). The same file becomes the web page in item 5.

## To do before the first upload
1. **A Google Play developer account** in the visionary's name (one-time fee, identity check). New personal accounts must run a closed test with at least 12 testers for 14 days before they can publish to everyone.
2. **The upload key** (ADR 0011): **made 2026-11-27**, kept outside the repository; keep two copies away from this computer. For reference, it was made with:
   ```
   keytool -genkeypair -v -keystore waypoint-upload.jks -keyalg RSA -keysize 4096 -validity 11000 -alias waypoint
   ```
   `app/android/key.properties` names it; the passwords are given at build time (BUILDING.md,
   "Release builds").
   Keep the .jks file and both passwords in the password manager and on an offline copy. Turn on **Play App Signing** when creating the app in the Play Console.
3. **Moving the test phones to the new key:** Waypoint must be uninstalled once on each (back up first: You, Backup health), because Android refuses an update signed with another key.
4. **The name:** check that "Waypoint" can be used (open question 2); the store listing needs a unique name.
5. **A privacy policy page** on the web (Play requires the link): what is kept on the phone, what the server stores (locked data it cannot read), push, account deletion. `docs/what-the-server-sees.md` is the starting point.
6. **A web page to ask for account deletion** without the app (Play requires one for apps with accounts).
7. **Play Console forms:** Data safety (location, activity and health data, photos; all locked before they leave the phone, nothing sold or used for ads), Health apps declaration (fitness tracking), content rating, target audience (not for children), no ads.
8. **Permission declarations:** the location foreground service (a short video of recording), Physical activity (cadence), and `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`, which Play allows only when the app would otherwise fail at its main job: recording long activities qualifies, but be ready to explain it, or drop the button and rely on the foreground service.
9. **Target API level:** Play asks for a recent Android version each year; check `targetSdk` (set by Flutter) against Google's rule at upload time.
10. **Store listing:** the texts and the 512 px icon are in `fastlane/metadata/android/en-US` (the same files F-Droid reads). Still to add: the feature picture (1024 by 500) and phone and tablet screenshots (taken with the simulated location, never a real place).
11. **Google push:** the Firebase project (docs/host-guide.md, "Google push") belongs in the same Google account.
12. **Passkeys keep working only if the server knows the Play key:** Google re-signs every app from Play with its own app signing key. Copy that key's SHA-256 fingerprint (Play Console, Test and release, App integrity, App signing) and the upload key's into `OFFICIAL_APP_CERTS` in `server/src/passkeys.rs` (or `WAYPOINT_ANDROID_CERTS` in deploy/.env until the next rebuild), so `/.well-known/assetlinks.json` lists them (ADR 0012).

## Checked on the first store builds (2026-11-27)
- The store build made the Play bundle and the F-Droid APKs; both are signed with the upload key
  (certificate SHA-256 DF:6A:F6:...:61:B7, ADR 0011).
- **No advertising ID:** neither build declares `AD_ID` or any Google advertising permission
  (review wave 5). The F-Droid APK holds no Firebase or Google Play services classes.
- **Size:** the bundle is 196 MB, mostly debug symbols and the R8 map that Play keeps for crash
  reports and never sends to phones. What an arm64 phone downloads is about 116 MB compressed
  (166 MB unpacked), under Play's 200 MB limit for the base module. The violence model (96 MB)
  is most of it; if the limit is ever reached, it moves to an install-time asset pack.
