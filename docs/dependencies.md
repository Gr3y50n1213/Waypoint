# Dependencies

Each dependency is recorded with license and reason (PLAN.md section 12, rule 6). The exact versions in use are in Cargo.lock and app/pubspec.lock; "planned" means not used yet.

| Dependency | License | Reason | Status |
|---|---|---|---|
| rusty-s3 =0.10.2 (server) | BSD-2-Clause | Signs S3 requests (presigned URLs) for off-site backup copies; sans-IO, RustCrypto HMAC-SHA256, no network code of its own. Pinned to a version three months old; 1.9 M downloads. If it went away: SigV4 by hand with `ring` HMAC against AWS's published test vectors. | in use (2026-11-07) |
| image-webp =0.2.4 (server) | MIT OR Apache-2.0 | Decodes public post photos once to fingerprint them when their post is hidden after reports, and new public photos to compare (photo_marks.rs, ADR 0030). Pure Rust, from the image-rs project; brings byteorder-lite and quick-error (MIT). Released 2025-08-27. Size and memory capped. If it went away: drop the feature (reports still work). | in use (2026-11-17) |
| zip =9.0.5 (app bridge, waypoint-ffi), deflate only | MIT | Reading the Strava archive straight from the file chosen (ffi/src/archive.rs). Pinned three weeks back: the crate releases several times a week. Brings crc32fast, indexmap, memchr, typed-path (MIT or Apache-2.0). Unpacked files are capped at 128 MB each | in use (2026-11-07) |
| flate2 =1.1.10, rust_backend (app bridge) | MIT OR Apache-2.0 | Gzip for the archive's .gpx.gz, .tcx.gz and .fit.gz files, and the ZIP's deflate; pure Rust through miniz_oxide (MIT, Zlib or Apache-2.0) and adler2 / simd-adler32, so it builds for Android with no C | in use (2026-11-07) |
| x25519-dalek 3.0 | BSD-3-Clause | Classical key exchange half of device pairing (`static_secrets` feature) | in use (core) |
| ml-kem 0.3.4 | Apache-2.0 OR MIT | ML-KEM-768 post-quantum half of device pairing and of identity keys (`getrandom`, `zeroize`; `hazmat` not enabled) | in use (core) |
| Google Sans Flex (variable TTF from github.com/google/fonts ofl/googlesansflex) | SIL OFL 1.1 | The app typeface; bundled in the app, never downloaded at run time | design assets |
| Phosphor Icons (phosphor-icons/core 2.1.1) | MIT | The app's icon set; in wireframes now, in the app through phosphor_flutter 2.1.0 (to vet when first used) | design assets |
| ed25519-dalek 3.0.0 | BSD-3-Clause | Classical half of identity signatures (`fast`, `zeroize`) | in use (core) |
| ml-dsa 0.1.2 | Apache-2.0 OR MIT | ML-DSA-65 post-quantum half of identity signatures (`alloc`, `zeroize`); never independently audited, always paired with Ed25519 (ADR 0002) | in use (core) |
| akd_core =0.13.0 (core), `vrf` feature only | MIT OR Apache-2.0 | The name-label VRF of the ledger (ECVRF-EDWARDS25519-SHA512-TAI, RFC 9381; `core/src/names.rs`). Meta's key transparency library, used by WhatsApp, audited by NCC Group in 2023 (release 0.9.0, all findings fixed on retest). Only prove and verify are used; the output is computed in `names.rs` and checked against the RFC 9381 test vector. Ships with `hex` only; its protobuf, regex and `which` crates are build-time tools that never reach the app. Uses curve25519-dalek 4 / ed25519-dalek 2, already in the build through opaque-ke. If it went away: RFC 9381 by hand on curve25519-dalek against the same vectors. | in use (2026-11-13) |
| curve25519-dalek 4.1 (core) | BSD-3-Clause | Clears the cofactor for the VRF output (RFC 9381 section 5.2); already in the build | in use (2026-11-13) |
| opaque-ke 4.0.1 | Apache-2.0 OR MIT | OPAQUE password login | in use (core) |
| argon2 0.5, hkdf 0.12, sha2 0.10, zeroize 1.9, getrandom 0.4 | MIT OR Apache-2.0 | Password stretching, key derivation, hashing, wiping secrets, OS randomness | in use (core) |
| reed-solomon-erasure | MIT | Erasure coding for the pool (Phase 5b) | planned |
| vsss-rs or sharks | Apache-2.0 OR MIT | Threshold secret sharing for trusted-contact recovery | undecided |

All listed licenses are compatible with AGPL-3.0 and are in the `deny.toml` allow-list.

## Added to waypoint-core (Phase 1 groundwork)
| Dependency | License | Reason | Status |
|---|---|---|---|
| quick-xml 0.42 | MIT | GPX/TCX XML parsing | in use |
| thiserror 2 | MIT OR Apache-2.0 | Error types | in use |
| time 0.3 | MIT OR Apache-2.0 | RFC 3339 timestamps | in use |

## Added for storage, crypto and FIT (Phase 1)
| Dependency | License | Reason | Status |
|---|---|---|---|
| fitparser 0.11 | MIT | FIT decoding (we write FIT ourselves) | in use |
| rusqlite 0.41 (bundled SQLite) | MIT / public domain | Local database | in use |
| chacha20poly1305 0.11 | Apache-2.0 OR MIT | XChaCha20-Poly1305 encryption (ADR 0002) | in use |
| getrandom 0.4 | MIT OR Apache-2.0 | OS randomness | in use |
| zeroize 1.9 | Apache-2.0 OR MIT | Wipe keys from memory | in use |
| serde 1, postcard 1 | MIT OR Apache-2.0 | Compact serialization of activities | in use |

## Added for the recorder (Phase 1)
| Dependency | License | Reason | Status |
|---|---|---|---|
| crc32fast 1 | MIT OR Apache-2.0 | Checksums on recording-journal records | in use |

## Added for offline maps (Phase 1)
| Dependency | License | Reason | Status |
|---|---|---|---|
| flutter_map 8.3.2 | BSD-3-Clause | Map widget, camera and layers | in use |
| vector_map_tiles 9.0.0-beta.9 | BSD-style (3-clause text) | Renders vector tiles; beta, needed for flutter_map 8 | in use, re-check for stable |
| vector_map_tiles_pmtiles 1.5.2 | MIT | Reads tiles from a local PMTiles file; Protomaps themes | in use |
| pmtiles (Dart) 1.3.0 | BSD-2-Clause | Reads the PMTiles header and directory | in use |
| vector_tile_renderer 6.1.0, vector_tile 2.0.1 | BSD-style, MIT | Decoding and drawing vector tiles | transitive |
| latlong2 | Apache-2.0 | Latitude/longitude types | in use |
| pmtiles (Rust) 0.26 | MIT OR Apache-2.0 | Reading and writing PMTiles in `tools/mapextract` | dev tool only |
| tokio 1 | MIT | Async runtime for `tools/mapextract` | dev tool only |
| reqwest 0.13 (native-tls) | MIT OR Apache-2.0 | HTTPS range requests in `tools/mapextract` (uses the OS TLS stack) | dev tool only |

Map data: OpenStreetMap contributors (ODbL), Protomaps basemap builds. Attribution is required wherever a map is shown.

## Server and account crypto (Phase 2, ADR 0006)
| Crate | Licence | Reason | Status |
|---|---|---|---|
| opaque-ke 4.0.1 | Apache-2.0 OR MIT | OPAQUE login: the server never sees the password. Stable release; the 4.1 pre-release is not used | in use (core) |
| argon2 0.5.3 | MIT OR Apache-2.0 | Password stretching inside OPAQUE (the generation opaque-ke 4.0.1 requires) | in use (core) |
| sha2 0.10.9, hkdf 0.12, rand_core 0.6 | MIT OR Apache-2.0 | Same generation as opaque-ke; key derivation for the key bundle | in use (core) |
| axum 0.8 | MIT | HTTP server | in use (server) |
| tokio 1 | MIT | Async runtime (also used by the dev tool) | in use (server) |
| base64 0.22 | MIT OR Apache-2.0 | Message encoding in the API | in use (server, ffi) |
| tower 0.5, http-body-util 0.1 | MIT | Test helpers only | dev only |

## Icons
The app uses the Material Icons font that ships with the Flutter SDK (Apache License 2.0). Icons are outline style and always sit next to a text label. No icons are copied from any other app.

## Photos and video in posts (2026-11-05)
| Dependency | Licence | Reason | Status |
|---|---|---|---|
| video_player 2.14.1 (flutter.dev, verified publisher) | BSD-3-Clause | Plays videos in the Feed and full screen; on Android it uses AndroidX Media3 ExoPlayer 1.9.2. Plays local files only (decrypted on the phone); makes no network calls of its own | in use (app) |
| androidx.media3: media3-transformer, media3-effect, media3-common 1.9.2 | Apache-2.0 | Cuts a video to the chosen minute and makes it 720p HEVC with the phone's own hardware encoder (H.264 where the phone has no HEVC encoder in hardware). Same version as the player. No network use | in use (app, Android) |
| androidx.work: work-runtime-ktx 2.10.0 | Apache-2.0 | Runs the news check while the app is closed (about every 15 minutes, or at once after a push). Only the app's own code makes network calls, and only to your server | in use (app, Android) |
| org.unifiedpush.android: connector 3.3.5 | Apache-2.0 | Lets a UnifiedPush app the person installed (for example ntfy) wake Waypoint when there is news, with no Google account. Talks only to that app on the phone; the wake-up carries no words | in use (app, Android) |
| com.google.firebase: firebase-messaging 24.1.0 (with the Google Play services parts it brings) | Apache-2.0 (Android SDK terms for Play services) | Instant wake-ups on phones without a UnifiedPush app, through Google's push service. Used only when the build has the owner's Firebase settings (android/app/google-services.json, not in git); without them Firebase never starts. Started by hand for push alone: auto-init, analytics and advertising ID collection are off in the manifest. Google sees only that a phone was woken; the message is empty | in use (app, Android), off until set up |
| ring 0.17 (server, already in the tree through rustls) | ISC-style and OpenSSL-style (see ring's LICENSE) | The push relay signs its Google sign-in (RS256 JWT) with the Firebase service-account key; no new code is added, ring was already built for TLS | in use (server relay) |
| BRouter routing core v1.7.10 (abrensch/brouter, commit 4d2639af), copied into app/android/brouter | MIT | Routes that follow real paths, worked out on the phone (ADR 0010). Plain Java; vetted 2026-11-06: no network, process, reflection or third-party imports; reads only the routing data and profile files it is given. Its profiles `trekking.brf`, `hiking-mountain.brf` and `lookups.dat` (app/android/app/src/main/assets/brouter) are copied unchanged from `misc/profiles2` at the same commit (checked 2026-12-01) | in use (app, Android) |
| BRouter routing data (segments4, rebuilt weekly from OpenStreetMap by brouter.de) | ODbL 1.0 (OpenStreetMap contributors) | The path data BRouter routes on, one file per 5 by 5 degree square; fetched by your server (WAYPOINT_ROUTING_SOURCE) and kept there, then by phones from their own server; credited with the map data | in use (data) |
| androidx.credentials 1.6.0 and credentials-play-services-auth 1.6.0 (Google, Android Jetpack) | Apache-2.0 | Passkeys through Android's Credential Manager, with the Google Play services provider for Android 13 and older (ADR 0012). Checked 2026-11-07: 1.6.0 is the newest stable release (1.7 is alpha); it shows the system passkey sheet and passes the WebAuthn JSON through | in use (app, Android) |
| androidx.health.connect:connect-client 1.1.0 (Google, Android Jetpack), with kotlinx-coroutines-android 1.7.3 | Apache-2.0 (both; it also brings Guava 31.1-android, Apache-2.0) | Reading workouts, heart rate, distance and routes that other apps (Samsung Health, Fitbit) keep in Health Connect (HealthConnectBridge.kt, docs/health-sync-plan.md). Checked 2026-11-07: 1.1.0 is the newest stable release (1.2 is alpha); its minimum is Android 8, so the app's minimum went from Android 7 to 8 (Health Connect itself runs on Android 9 and newer). Read only, on the phone; nothing it reads leaves the phone except inside an encrypted activity. Google Play needs a health permissions declaration before release (work order stage 9) | in use (app, Android) |
| androidx.glance:glance-appwidget 1.2.0 (Google, Android Jetpack), with the Compose compiler plugin 2.4.0 (JetBrains, build only) | Apache-2.0 (both; brings the Compose runtime, Apache-2.0) | Home-screen widgets that resize properly, with real text and Material 3 buttons (ADR 0015). Draws only what the app hands it (widget_snapshot.dart); no network. If it went away: RemoteViews layouts by hand. | in use (2026-11-07) |
| tokio-util 0.7 (server, io feature) | MIT | Streams large path data files to phones without loading them into memory | in use (server) |
| png 0.17.16 (server) | MIT OR Apache-2.0 | Reads open elevation tiles and writes the Terrain pictures the server draws outside the United States (stage 5) | in use (server) |
| Map data: EOxCloudless 2016 (Sentinel-2 cloudless, EOX IT Services GmbH) | CC BY 4.0 | Satellite outside the United States, fetched and kept by the server, credited in the app (later years are non-commercial and not used) | in use (data) |
| Map data: Terrain Tiles on AWS (Mapzen/Tilezen, Terrarium) | Open data, attribution required (sources listed in maps.md) | Elevation for Terrain outside the United States, drawn into hill shading and contours by the server | in use (data) |

Vetted: both are first-party (the Flutter team and Google's AndroidX). The phone's own system photo picker is used, so the app needs no permission to read the photo library. Video location, camera and date boxes are blanked by our own Rust code (`core::media::scrub_mp4`), tested, rather than trusted to the encoder.

## Material Symbols (sport icons), added 2026-11-12
- What: Google's Material Symbols, rounded, filled, weights 400 and 700 (npm `@material-symbols/svg-400` and `svg-700`, version 0.27.0), for the sport pictograms. Only the SVG paths are used; they are turned into the app's own fonts WaypointSport and WaypointSportBold by `tools/sport_icons.py`, together with ten sport icons drawn by us in the same style.
- Licence: Apache License 2.0 (text in `app/assets/fonts/MATERIAL-SYMBOLS-LICENSE.txt`, registered in the app's licence list). Compatible with the app's AGPL-3.0, F-Droid and self-hosting.
- Vetting: data only (SVG paths); no code from the package runs in the app or the build.
- Fallback: the icons live in one font and one Dart class (`wp_sport_icons.dart`); a different set means rebuilding the font.

## Exercise library, added 2026-11-12
- What: `core/data/exercises.json`, 207 strength, conditioning and mobility exercises (name, other names, muscles, equipment, kind of set, suggested rest, 2 to 4 how-to lines), built into the app by `core/src/exercises.rs`.
- Source and licence: written for Waypoint (not copied or adapted from any website, book, app or dataset), released as CC0 1.0 (public domain), so hosting clients and F-Droid carry no attribution or share-alike duty (ADR 0026, decision 1).
- Checked: written by one agent from a strict specification, then reviewed by an independent agent (wrong muscles, kinds, unclear or unsafe wording, copied phrasing, duplicates, gaps); its fixes were applied on 2026-11-12. Core tests check every entry's form.

## The automatic check for explicit photos, added 2026-11-16
- `tract-onnx` (=0.23.10, MIT or Apache-2.0, pure Rust, Sonos): runs the model on the phone,
  in the bridge only (`ffi/src/content_api.rs`), so the server build does not carry it.
- Model: NudeNet v3.4 `320n` (`app/assets/models/nudenet-320n.onnx`, 12 MB), from
  github.com/notAI-tech/NudeNet. The PyPI package `nudenet` 3.4.2 states MIT; the repository is
  listed as AGPL-3.0 (built on Ultralytics YOLOv8, AGPL-3.0). Waypoint is AGPL-3.0, so either is
  compatible; the stricter one is assumed, and the notice ships next to the model. The file is
  the published one with its input fixed to 1 × 3 × 320 × 320 and its stored intermediate
  shapes removed (`tools/models/fix_shapes.py`; sources, hashes and steps in `tools/models/README.md`), so tract can read it;
  the weights are unchanged.
- Measured (docs/design-content-check.md): 0 of 824 freely licensed sports photos flagged at the
  chosen thresholds.
- Violence model (added the same day): the image half of OpenAI CLIP ViT-B/32 (MIT), from the
  ONNX conversion Xenova/clip-vit-base-patch32 (`app/assets/models/clip-violence.onnx`, 96 MB,
  with `clip-violence.prompts.json`). Weights stored as 8-bit with a scale per column and turned
  back into ordinary numbers at load, so it is a quarter of the size with the same answers.
  Smaller CLIP models (TinyCLIP 40M/32, 39M/16, MIT) were tried and dropped: 6 and 9 of the 824
  sports photos flagged at the same threshold, against none for B/32. Runs only when posting or
  reporting (owner 2026-11-16).

## Android libraries for scanning codes
| Dependency | License | Reason | Status |
|---|---|---|---|
| AndroidX CameraX 1.4.1 (camera-core, camera2, lifecycle, view) | Apache-2.0 | Camera preview and frames for reading pairing codes | in use (app, Android) |
| ZXing core 3.5.3 (com.google.zxing:core) | Apache-2.0 | Reads and draws QR codes on the phone; no Google ML Kit | in use (app, Android) |
