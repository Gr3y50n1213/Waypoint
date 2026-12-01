# Waypoint for iPhone and iPad: instructions for the AI agent that builds it

This file is written for two readers:

- **You, the owner:** read "Before you start" below, then give the rest to your agent.
- **The agent:** everything from "Your mission" to the end is your brief. Follow it exactly.

## Before you start (owner)

You need:

1. A Mac with an Apple silicon chip and plenty of free disk space: Xcode, simulators and builds
   are large (keep at least 100 GB free to be comfortable).
2. Xcode from the Mac App Store. Apple only accepts uploads built with recent Xcode versions
   (Xcode 26 or newer since April 2026). Check Apple's current minimum before you begin:
   https://developer.apple.com/news/upcoming-requirements/
3. A real iPhone running iOS 26 or newer, to see the real Liquid Glass. The simulator does not
   show it accurately. An Apple Watch is not needed for this work.
4. An Apple ID. Paid membership (99 US dollars a year) is only needed to test on a phone for
   more than a week, to use Apple's push and passkey services, and to publish. See
   `docs/publishing/APP-STORES.md` (in the private copy of the repository).
5. This repository, cloned onto the Mac, and an AI coding agent (for example Claude Code)
   started inside it.

Read "Licence problem to solve before the App Store" below before you spend time on this. It
needs a decision from you, and probably a lawyer.

To start: open Terminal, go to the repository folder, start the agent, and send it this:

> Read docs/apple/APPLE-AGENT-PROMPT.md in full and follow it. Do the research step first and
> stop for my approval before you write app code or add any package.

---

## Your mission

Build the iOS and iPadOS version of Waypoint, a free, open-source (AGPL-3.0) fitness tracker and
social community, in the existing repository. The Android app is finished and in use. Your app
must be **the same product**: same screens, same order, same words, same data, same privacy,
and it must talk to the same server and to Android phones with no difference. Only the design
language, controls and motion differ, so that it feels native: **Apple's Human Interface
Guidelines with real Liquid Glass.**

## Read first, in this order

1. `CLAUDE.md`, `PLAN.md`, `UI-SPEC.md`, `AGENT-GUARDRAILS.md` (all of them, in full).
2. `docs/state.md`, `docs/plan-to-launch.md` (and `docs/work-order.md` if your copy has it).
3. `docs/adr/0005-platform-design-languages.md`, then every other ADR in `docs/adr/` that
   touches what you are about to build.
4. `docs/crypto-design.md`, `docs/sync.md`, `docs/api/account-protocol.md`,
   `docs/api/social-api.md`, `docs/what-the-server-sees.md`, `docs/threat-model.md`.
5. `docs/ui-glossary.md` (one word for one thing, on both platforms).
6. The wireframes in `docs/design/wireframes/`.

If any of these conflict with this file, stop, write the conflict in `docs/open-questions.md`,
and ask the owner.

If your tool has the `material-3-expressive-flutter` skill, load it and follow its iOS rules.
If it does not, the iOS rules are copied under "Design rules" below.

## Rules that never bend

1. **Security and privacy first.** Private data is readable only on the person's own devices.
   Anything that goes to a server is end-to-end encrypted, or coarse and not tied to a person.
2. **All cryptography, file parsing, statistics, sync and privacy hiding live in the Rust
   core** (`core/`, `ffi/`). Swift and Dart never implement them again. If the core lacks
   something, add it to the core with tests, and keep Android using the same code.
3. **Do not change any stored or sent format** (backup items, envelopes, signatures, ledger
   entries, API requests) without making Android handle both old and new, with tests on both.
4. **Keep Android untouched and green.** Before every commit that touches `core/`, `ffi/`,
   `server/` or shared Dart: `cargo test --workspace`, `flutter analyze`, `flutter test`.
5. No secrets, keys or tokens in the repository. No analytics or crash-reporting SDKs. No new
   network destinations without the owner's approval.
6. Never write a real location into code, tests, screenshots or docs. Use the simulated
   Paris coordinates (about 48.8566, 2.3522).
7. No emojis anywhere.
8. Never report something as working unless you ran it and saw it. Say plainly what you could
   not check on a real iPhone.

## How the app is built (what you reuse and what you write)

| Part | Where | On iOS |
|---|---|---|
| Screens and app logic | `app/lib/*.dart` | Reuse unchanged |
| Design wrappers | `app/lib/design/*.dart` | Add an iOS implementation behind the same wrapper names; screens never import platform styling directly |
| Core: crypto, files, stats, sync, privacy | `core/` (Rust) | Reuse unchanged; compile for iOS |
| Bridge: one function, `call(method, json) -> json` | `ffi/src/lib.rs`, `ffi/src/api.rs` | Add a C entry point for iOS (below) |
| Native services | `app/android/.../*.kt` | Rewrite in Swift under `app/ios/Runner/` |
| Server | `server/` | Reuse; small additions listed below |

### The Rust bridge on iOS

Android calls `org.waypoint.core.NativeCore.call(method, argsJson)` through JNI
(`ffi/src/lib.rs`, inside `#[cfg(target_os = "android")]`). For iOS add, in the same file under
`#[cfg(target_os = "ios")]`:

- `waypoint_call(method: *const c_char, args: *const c_char) -> *mut c_char`, which calls
  `crate::api::dispatch` and never lets a panic cross the boundary (`dispatch` already catches
  panics; keep it that way);
- `waypoint_free(ptr: *mut c_char)`, which frees what `waypoint_call` returned.

Add `staticlib` to the crate types, build for `aarch64-apple-ios` (device) and
`aarch64-apple-ios-sim` (simulator), pack them as an XCFramework, and add an Xcode build phase
that rebuilds it, the way the Gradle task in `app/android/app/build.gradle.kts` builds the
Android library. Test the core on both targets.

Swift must do what `MainActivity.kt` does for the core: add the database path and database key
to store calls itself, so Dart never sees the key, and refuse the two methods that export or
import the master key when they come from Dart.

### The platform contract (this is the compatibility surface)

Dart talks to the native side through these, and only these. Implement every one in Swift with
the same method names, argument names, result shapes and error codes.

- Method channel `org.waypoint/native` (Dart side: `app/lib/backend.dart`,
  `app/lib/post_media.dart`, `app/lib/design/wp_haptics.dart`, `app/lib/pin_picker.dart`).
- Method channel `org.waypoint/phone` (`app/lib/phone_link.dart`).
- Event channel `org.waypoint/scanner_events` and platform view `org.waypoint/scanner`
  (`app/lib/design/wp_scanner.dart`).

The source of truth for each method is the Dart caller plus the Kotlin handler
(`MainActivity.kt`, function `handle`). Before writing Swift, generate a table of every method,
its arguments, results and error codes from those two sides, save it as
`docs/apple/platform-contract.md`, and add a Dart test that fails if Dart calls a method the
table does not list.

Plain-language error codes: see `plainError` in `app/lib/backend.dart`.

### Android service to iOS equivalent

| Android file | What it does | iOS approach | Watch out for |
|---|---|---|---|
| `DbKey.kt`, `AccountStore.kt` | Database key and session, wrapped by the Android Keystore | Keychain, non-synchronising, `AfterFirstUnlockThisDeviceOnly`, wrapped by a Secure Enclave key where possible | Never put keys in iCloud Keychain or backups |
| `RecordingService.kt` | Foreground service that writes GPS into the crash-safe Rust journal | Core Location with the location background mode; write the journal from Swift through the bridge | Recording must survive the screen off, app switching and termination as far as iOS allows; test a 60-minute run |
| Live recording notification, `IntervalCoach.kt`, `VoiceCues.kt`, `Speaker.kt` | Spoken cues and controls during recording | Live Activity and Dynamic Island; AVSpeechSynthesizer with audio ducking | Keep the clock rules: the clock stops on pause |
| `SensorHub.kt`, `HeartRateSensor.kt` | Standard Bluetooth sensors | Core Bluetooth; parse bytes in `core/src/ble.rs` | Ask permission only when the person connects a sensor |
| `StepCadence.kt`, `IndoorStride.kt` | Step counter for indoor distance | Core Motion pedometer | |
| `HealthConnectBridge.kt`, `HealthWriteBack.kt`, `Health*.kt` | Health Connect import and write-back, only when turned on | HealthKit | App Store rules: say exactly why, never use health data for ads, never store it in iCloud |
| `HomeWidgets.kt`, `WaypointWidgets.kt`, `Widget*.kt` | Home-screen widgets from a small snapshot the app writes | WidgetKit in SwiftUI with an App Group; same numbers, same snapshot format | The widget never reads the database |
| `NewsWorker.kt`, `WaypointPush.kt`, `WaypointFcm.kt` | Wake the phone for news: push or a periodic check; notifications carry no content from the server | APNs wake plus background refresh | The server needs an APNs relay (below); the push carries nothing readable |
| `WaypointPasskeys.kt` | Passkeys with the PRF extension | AuthenticationServices platform passkeys with PRF (needs a recent iOS) | Needs the associated domain (below) |
| `WaypointRouting.kt` | Draws routes along paths on the phone with BRouter, a Java library | **No Java on iOS.** Options to bring to the owner: port the routing to Rust, find a licence-compatible on-device library, or ship without path-following at first and say so in the app | **Never send where the person plans to go to a server** (ADR 0010) |
| `QrScanner.kt` | QR codes for adding a device | AVFoundation platform view and the same event channel | |
| `PostMedia.kt`, `ProfilePhotos.kt` | Re-encode photos and video, remove all metadata | PHPickerViewController (no photo library permission), ImageIO, AVFoundation | Location and camera metadata must be gone; test it |
| `ContentCheck.kt`, `CheckViews.kt`, `ModelFiles.kt` | On-phone check for explicit and violent pictures (Rust runs the models) | Same Rust code | See the licence section: one model is AGPL |
| `ShareDelivery.kt`, `ShareFiles.kt` | Share sheet, save to files, Photos | UIActivityViewController | Shared files must apply privacy zones (the core does this) |
| `AppIcon.kt` | Chosen app icon | `setAlternateIconName` | |
| `LaunchTargets.kt` | Widgets and notifications open a screen; only the app's own may start or finish a recording | App Intents and URL handling with the same check | Any app can open a URL: never let a link alone start or stop a recording |
| `MainActivity.kt` | Everything else behind the channels, screen security, permissions | A Swift `PlatformBridge` split by area, files under about 400 lines | Hide secret screens from the app switcher snapshot and screen recording |

## Server additions iOS needs

Plan these, show the owner, and build them with tests (the server rules in
`AGENT-GUARDRAILS.md` section 4 apply):

1. `GET /.well-known/apple-app-site-association` with `webcredentials` for the app's team and
   bundle id, set by a server setting, so passkeys work. Look at how `assetlinks.json` is
   served in `server/src/passkeys.rs`. The passkey origin check already accepts the site's own
   `https://` origin, which is what Apple sends; verify this with a real device.
2. An APNs path in the push relay (`server/src/relay.rs`, `server/src/push.rs`): token-based
   authentication with a `.p8` key that the host keeps in `deploy/secrets/`, content-free
   background pushes, the same limits as the existing relay. Record what Apple can see in
   `docs/what-the-server-sees.md` and `docs/third-party-privacy.md`.
3. Nothing else changes. If you think it must, ask first.

## Design rules (iOS)

- Follow Apple's Human Interface Guidelines for the current iOS. The system supplies the look.
- **Liquid Glass belongs in the navigation layer only:** tab bar, navigation bars, toolbars,
  floating controls over content, sheets, popovers, menus, action sheets. Never on list rows,
  cards, tables, charts, maps, stat numbers or full-screen backgrounds.
- **Use real native controls** (UIKit or SwiftUI in platform views, or a package that wraps real
  native controls and passes the review in `AGENT-GUARDRAILS.md`). **Never imitate glass** with
  Flutter blurs or shaders.
- Do not stack glass on glass; group nearby glass so it blends (`GlassEffectContainer`).
- Tint only primary actions with the brand accent.
- Same five tabs in the same order (Feed, Maps, Record, Log, You), same sections and actions on
  every screen. Write a parity checklist per screen.
- Record's live view stays calm, high contrast and readable in sunlight; numbers never bounce.
- Respect Reduce Transparency, Increase Contrast, Reduce Motion and Dynamic Type (to the
  largest sizes). Minimum touch target 44 points, 64 on the Record control.
- Native navigation: large titles that collapse, swipe back, sheets with detents, context menus,
  system pickers, system haptics.
- The app's own icon set (Phosphor) stays where Apple has no equivalent; SF Symbols where it
  has one, chosen so both platforms mean the same thing.

## Licence problem to solve before the App Store

Waypoint is AGPL-3.0. Apple's App Store terms add restrictions on users that the GPL family does
not allow; that is why some GPL apps have been removed from the store. Two things are needed
before an App Store release, and **both need the owner's decision, ideally with a lawyer**:

1. **Your own code:** the copyright holders can add an "additional permission" (an App Store
   exception) to the licence. This is simple while one person owns all the code, and needs every
   contributor's agreement later. `CONTRIBUTING.md` should say that contributions are accepted
   under that permission.
2. **Third-party AGPL parts:** `app/assets/models/nudenet-320n.onnx` (NudeNet, built on
   Ultralytics YOLOv8) is AGPL-3.0 and not yours to relicense. For iOS, replace it with a model
   under a permissive licence, or get written permission, or ship iOS without that check and
   say so. Check every dependency for the same problem (`docs/dependencies.md`, `deny.toml`).

Report your findings before writing app code.

## How to work

1. **Research step (stop for approval).** Verify today's state of: Flutter's iOS 26+ support
   and the official `cupertino_ui` package; native-control packages (publisher, licence, source
   review for network or file access, iOS version needed); Apple's upload requirements; HealthKit,
   Live Activity, passkey PRF and APNs APIs. Record it in `docs/adr/` with dates and links, with
   your recommendation. Add no package and build no screen until the owner approves.
2. **Foundation:** iOS project settings (bundle id from the owner, deployment target, signing),
   the Rust XCFramework, the bridge, Keychain, and a smoke screen that calls the core. Prove the
   existing core tests pass on the simulator target.
3. **Platform contract** table and test, then native services in this order: storage and account,
   recording, sensors, sharing and files, notifications, passkeys, HealthKit, widgets and Live
   Activity, media, scanner.
4. **Design wrappers** in `app/lib/design/` with a gallery screen showing every wrapper in
   light, dark and large text, before the screens.
5. **Screens**, only through wrappers, following the shared wireframes, in the order Record, Log,
   activity detail, Feed, You, Maps.
6. **Privacy and store work:** `PrivacyInfo.xcprivacy`, usage descriptions in `Info.plist` in
   plain words, the export compliance answers (the owner's store guide), account
   deletion, report and block, community rules.
7. **Tests:** XCTest for the Swift services; the Flutter tests; a recording test on a real phone
   (screen off, 60 minutes); two-device tests with an Android phone: follow, post, message,
   club, backup restore from Android to iPhone and back.
8. **An independent security review** of all Swift code and every change to `core/`, `ffi/` and
   `server/` by a second agent that did not write it.

Work in small commits on a branch named `ios`. Keep `docs/state.md` current.

## Done means

- Every screen of the Android app exists with the same content and actions, checked against a
  parity list.
- A person can start on Android and continue on iPhone: sign in, restore the backup, read
  followers-only posts and messages, and add the device by QR code, in both directions.
- Recording is reliable with the screen off, and survives the app being killed as far as iOS
  allows, with nothing lost from the journal.
- No readable private data leaves the phone (re-run the checks in
  `docs/security-checklist.md` for iOS).
- Real Liquid Glass only, in the navigation layer only; accessibility settings honoured.
- All tests pass on both platforms, screenshots from a real iPhone and iPad, and a plain
  report of what could not be verified.

## Report to the owner

After each stage, in plain English: what changed, what you ran and saw, screenshots, what you
did not do, the risks, and any decision you need.
