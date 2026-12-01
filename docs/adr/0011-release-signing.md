# ADR 0011: The permanent signing key

Status: **accepted 2026-11-06.** Builds stay on this computer's debug key for the test phones until the first public release, which will be on Google Play.

## Why it matters
Android only installs an update if it is signed with the same key as the installed app. So:
- **Today** every build (debug and release) is signed with the debug key made by this computer's Android tools. It is not secret and not backed up: if this computer dies, no update could be installed over the apps on the phones without removing them first.
- **The permanent key** signs every Waypoint release from now on. Whoever holds it can publish updates that phones accept, so it must be kept safe; whoever loses it can never update existing installs again (except through Google Play's upload-key reset, below).

## The one-time cost of switching
Moving the test phones from the debug key to the permanent key needs Waypoint to be uninstalled once on each phone, which **deletes what is only on that phone**. Before switching, each phone must be signed in and backed up (You, Backup health green), or its activities exported. The S20 FE's unfinished recording would need to be saved or discarded first.

## The plan (recommended)
1. **Make the key** on this computer with the Android tools: a 4096-bit RSA key valid for 30 years, in its own keystore file with a long random password.
2. **Keep it in two places you control**: your password manager (the password and the file as an attachment) and an offline copy (a USB stick in a safe place). Never in git, never in the cloud folder the repo syncs to.
3. **Builds read it from a file git ignores** (`app/android/key.properties`); without that file a release build stops with a clear message rather than quietly using the debug key.
4. **If Waypoint goes on Google Play**: use Play App Signing. Google then keeps the key that signs what phones install, and our key becomes an "upload key" that Google can replace if it is ever lost. F-Droid builds and signs apps itself; publishing the APK on your own site uses our key directly.
5. **Switch the test phones** after a backup, at a time you choose.

## Questions for the visionary
1. **Where will Waypoint be published?** Only your phones for now; Google Play; F-Droid; your own website. (It decides whether Play App Signing is used.)
2. **Who keeps the key?** You, with me making it on this computer and you saving it in your password manager (recommended); or you make it yourself with my step-by-step.
3. **When to switch the phones?** Now, after a backup of each phone; or at the first public release.

## Decided by the visionary (2026-11-06)
- **Now:** only the visionary's phones. The debug key stays for them, so nothing has to be reinstalled yet.
- **Later:** Google Play, once everything is done. So the plan is Play App Signing (Google keeps the final key; ours is an upload key Google can replace if it is lost).
- **Prepared now:** the build reads a release key from `app/android/key.properties` when that file exists (git ignores it), and makes the Play bundle (`flutter build appbundle`); `docs/google-play.md` lists what Google Play asks for. The key itself is made when the visionary is ready to publish, with them, so it never sits unprotected on this computer.

**2026-11-17 (security release check M3):** step 3 is now built. A release build with no
`key.properties` stops before it starts. A build for the test phones says so with
`WAYPOINT_TEST_SIGNED=1` and is signed with this computer's debug key; it must never be published.
The two passwords may stay out of `key.properties` and be given at build time
(`WAYPOINT_STORE_PASSWORD`, `WAYPOINT_KEY_PASSWORD`). Once the Play upload and app-signing
certificates exist, their SHA-256 go into `OFFICIAL_APP_CERTS` (server/src/passkeys.rs) and the
debug certificate leaves it; the test server keeps trusting the test phones through
`WAYPOINT_ANDROID_CERTS`.

**2026-11-27 (owner's go-ahead for production):** the upload key was made on this computer:
RSA 4096, alias `waypoint`, valid to 2057, certificate SHA-256
`DF:6A:F6:F3:BB:AF:D7:84:DC:97:40:59:93:BB:DA:64:13:1F:CE:95:19:D9:3E:05:B6:4E:78:02:29:48:61:B7`.
It and its password are kept outside the repository; `app/android/key.properties` names the key
and holds no password, which store builds are given at build time. The owner keeps a copy in
their password manager and offline (step 2). `WAYPOINT_TEST_SIGNED=1` now takes precedence over
the key, so builds for the test phones stay on the debug key and install over them. The
certificate is in `OFFICIAL_APP_CERTS` beside the debug one; Play's app signing certificate joins
it once Play shows it, and the debug one leaves before the public release.

**2026-12-01 (publication review):** the debug certificate has left `OFFICIAL_APP_CERTS`; test
builds signed with a debug key need that certificate listed in `WAYPOINT_ANDROID_CERTS`.
